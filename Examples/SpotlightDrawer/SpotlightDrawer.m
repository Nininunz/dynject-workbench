#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <math.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <string.h>
#import <sys/sysctl.h>

#import "DynjectHook.h"
#import "DynjectTweak.h"

// macOS 27.2.1 (26B131): ResultPlatterBehavior.gridBrowse is the Apps grid's
// sizing policy. Its minSize begins at byte 0 and preferredSize at byte 0x30.
// Swift returns this value indirectly through x8 on arm64. Keep its exact
// 0xe1-byte value layout so the original fills the caller's return buffer.
typedef struct { unsigned char bytes[0xe1]; } SDGridBehavior;
_Static_assert(sizeof(SDGridBehavior) == 0xe1, "grid behavior ABI changed");

static DHFunctionHook *sGridBrowse;
static DHHook *sAppSectionBuilder;
static DHHook *sPredictionRequest;
static atomic_bool sPredictionLogged;
static DHHook *sWindowMouseDragged;
static atomic_bool sLogged;
static atomic_bool sColumnLogged;
static atomic_bool sDragLogged;
static atomic_int sEffectiveColumns;
static NSString *const sTweakID = @"local.dynject.spotlightdrawer";

static NSInteger SDRequestedColumns(void) {
    double value = DTPrefDouble(sTweakID, @"columns", 10.0);
    if (!isfinite(value)) value = 10.0;
    return (NSInteger)fmin(fmax(round(value), 5.0), 16.0);
}

static NSInteger SDColumns(void) {
    NSInteger effective = atomic_load(&sEffectiveColumns);
    return effective >= 5 ? effective : SDRequestedColumns();
}

// Use the same display-fitted count for drawer width and app sections.
static NSInteger SDScreenColumnLimit(void) {
    NSScreen *screen = NSApp.keyWindow.screen;
    if (!screen) {
        NSPoint pointer = [NSEvent mouseLocation];
        for (NSScreen *candidate in NSScreen.screens) {
            if (NSPointInRect(pointer, candidate.frame)) { screen = candidate; break; }
        }
    }
    if (!screen) screen = NSScreen.mainScreen;
    double available = screen.visibleFrame.size.width - 96.0;
    if (!isfinite(available) || available <= 0) return 7;
    NSInteger limit = 7 + (NSInteger)floor((available - 844.0) / 108.0);
    return MAX(5, MIN(16, limit));
}

static double SDReadDouble(const SDGridBehavior *behavior, size_t offset) {
    double value;
    memcpy(&value, behavior->bytes + offset, sizeof(value));
    return value;
}

static void SDWriteDouble(SDGridBehavior *behavior, size_t offset, double value) {
    memcpy(behavior->bytes + offset, &value, sizeof(value));
}

static SDGridBehavior SDGridBrowse(void) {
    SDGridBehavior behavior = DH_CALL_FUNCTION_ORIG(sGridBrowse, SDGridBehavior (*)(void));
    if (!DTPrefBool(sTweakID, @"enabled", YES)) return behavior;

    // This policy is only known for 26B131. If Apple changes it, leave it alone.
    double minimum = SDReadDouble(&behavior, 0);
    double preferred = SDReadDouble(&behavior, 0x30);
    if (minimum != 844.0 || preferred != 844.0) return behavior;

    NSInteger requested = SDRequestedColumns();
    NSInteger columns = MIN(requested, SDScreenColumnLimit());
    atomic_store(&sEffectiveColumns, (int)columns);
    double width = minimum + (columns - 7.0) * 108.0;
    SDWriteDouble(&behavior, 0, width);
    SDWriteDouble(&behavior, 0x30, width);
    if (!atomic_exchange(&sLogged, true))
        DHLog(@"Spotlight grid width %.0f -> %.0f (%ld requested, %ld fitted columns)",
              minimum, width, (long)requested, (long)columns);
    return behavior;
}

static id SDBuildAppSection(id self, SEL command, id title, id identifier, int style,
                            NSUInteger columns, id appIdentities) {
    if (DTPrefBool(sTweakID, @"enabled", YES) && columns == 7) {
        NSInteger target = SDColumns();
        if (!atomic_exchange(&sColumnLogged, true))
            DHLog(@"Spotlight app section %@ columns %lu -> %ld", identifier,
                  (unsigned long)columns, (long)target);
        columns = (NSUInteger)target;
    }
    return DH_CALL_ORIG(sAppSectionBuilder, id (*)(id, SEL, id, id, int, NSUInteger, id),
                        self, command, title, identifier, style, columns, appIdentities);
}

// The recommended row asks the app-prediction service for seven apps. Ask for
// one per column instead; the reply can arrive on a background thread, so the
// count comes from the cached display-fitted value.
static void SDPredictedApps(id self, SEL command, NSUInteger maximum, BOOL defaults, id reply) {
    if (DTPrefBool(sTweakID, @"enabled", YES) && maximum == 7 && !defaults) {
        NSUInteger target = (NSUInteger)SDColumns();
        if (!atomic_exchange(&sPredictionLogged, true))
            DHLog(@"AppDirectory prediction request maximum %lu -> %lu", (unsigned long)maximum, (unsigned long)target);
        maximum = target;
    }
    DH_CALL_ORIG(sPredictionRequest, void (*)(id, SEL, NSUInteger, BOOL, id),
                 self, command, maximum, defaults, reply);
}

// Spotlight moves its own window from mouse-dragged events. Dropping them
// leaves the window where macOS puts it; clicks still work.
static void SDWindowMouseDragged(id self, SEL command, NSEvent *event) {
    if (DTPrefBool(sTweakID, @"lockPosition", YES)) {
        if (!atomic_exchange(&sDragLogged, true)) DHLog(@"Spotlight window drag ignored");
        return;
    }
    DH_CALL_ORIG(sWindowMouseDragged, void (*)(id, SEL, NSEvent *), self, command, event);
}

// The Reset Window Position button stores the time it was pressed. A press
// newer than the last one handled removes the saved position from the app's
// own preferences; the app reads them each time it shows the window, so the
// next showing is back where macOS puts it. No restart is needed.
static void SDHandleReset(void) {
    double pressed = DTPrefDouble(sTweakID, @"resetPosition", 0);
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (!isfinite(pressed) || pressed <= [defaults doubleForKey:@"SDResetPositionHandled"]) return;
    [defaults setDouble:pressed forKey:@"SDResetPositionHandled"];
    [defaults removeObjectForKey:@"userHasMovedWindow"];
    [defaults removeObjectForKey:@"lastWindowPosition"];
    DHLog(@"Spotlight window position reset");
}

// With Siri AI turned on, macOS disables Spotlight.app and Siri AI
// (com.apple.campo) hosts the Apps drawer with the same frameworks.
DH_CTOR("local.dynject.spotlightdrawer", "com.apple.Spotlight", "com.apple.campo") {
    char build[64] = {0};
    size_t length = sizeof(build);
    if (sysctlbyname("kern.osversion", build, &length, NULL, 0) != 0 ||
        strcmp(build, "26B131") != 0) return;

    Class window = DHClass("SpotlightUIInternal.FluidWindow");
    if (window) sWindowMouseDragged = DHHookMessage(window, @selector(mouseDragged:),
                                                    (IMP)SDWindowMouseDragged, NULL);
    DHLog(@"Spotlight window drag hook installed: %d", sWindowMouseDragged != NULL);
    // Forget a position saved by an earlier drag, before the app reads it.
    if (sWindowMouseDragged && DTPrefBool(sTweakID, @"lockPosition", YES)) {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        if ([defaults boolForKey:@"userHasMovedWindow"]) {
            [defaults removeObjectForKey:@"userHasMovedWindow"];
            [defaults removeObjectForKey:@"lastWindowPosition"];
            DHLog(@"Spotlight saved window position cleared");
        }
    }

    SDHandleReset();
    DTPrefObserve(sTweakID, nil, ^{ SDHandleReset(); });

    void *image = dlopen("/System/Library/PrivateFrameworks/SpotlightUIShared.framework/SpotlightUIShared", RTLD_NOW | RTLD_NOLOAD);
    if (!image) return;
    void *getter = dlsym(image, "$s17SpotlightUIShared21ResultPlatterBehaviorV10gridBrowseACvgZ");
    if (!getter) return;
    sGridBrowse = DHHookFunction(getter, (void *)SDGridBrowse, NULL);
    DHLog(@"Spotlight grid sizing hook installed: %d", sGridBrowse != NULL);
    Class builder = DHClass("SPUISAppBrowseSectionBuilder");
    if (builder) sAppSectionBuilder = DHHookMessage(object_getClass(builder),
        @selector(appSectionWithTitle:identifier:style:numberOfColumns:appIdentities:),
        (IMP)SDBuildAppSection, NULL);
    DHLog(@"Spotlight app section builder hook installed: %d", sAppSectionBuilder != NULL);
    Class directory = DHClass("ATXAppDirectoryClient");
    if (directory) sPredictionRequest = DHHookMessage(directory,
        @selector(predictedAppsAndRecentAppsWithMaxNumberOfPredictedApps:shouldUseDefaultCategories:reply:),
        (IMP)SDPredictedApps, NULL);
    DHLog(@"Spotlight prediction request hook installed: %d", sPredictionRequest != NULL);
}
