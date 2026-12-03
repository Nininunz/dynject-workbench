#import <AppKit/AppKit.h>
#import <dispatch/dispatch.h>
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
static atomic_bool sLogged;
static atomic_bool sColumnLogged;
static atomic_bool sPredictionLogged;
static atomic_bool sSuggestionsLogged;
static atomic_bool sHeightLogged;
static atomic_bool sCenterLogged;
static atomic_int sEffectiveColumns;
static CFAbsoluteTime sCenterUntil;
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

// gridBrowse is requested on Spotlight's UI thread. Cache its screen-fit result
// for the app-directory callback, which can arrive on a background thread.
static NSScreen *SDTargetScreen(void) {
    NSScreen *screen = NSApp.keyWindow.screen;
    if (!screen) {
        NSPoint pointer = [NSEvent mouseLocation];
        for (NSScreen *candidate in NSScreen.screens) {
            if (NSPointInRect(pointer, candidate.frame)) { screen = candidate; break; }
        }
    }
    return screen ?: NSScreen.mainScreen;
}

static NSInteger SDScreenColumnLimit(void) {
    NSScreen *screen = SDTargetScreen();
    double available = screen.visibleFrame.size.width - 96.0;
    if (!isfinite(available) || available <= 0) return 7;
    NSInteger limit = 7 + (NSInteger)floor((available - 844.0) / 108.0);
    return MAX(5, MIN(16, limit));
}

static double SDHeight(void) {
    double value = DTPrefDouble(sTweakID, @"heightPoints", 800.0);
    if (!isfinite(value)) value = 800.0;
    double requested = fmin(fmax(round(value / 40.0) * 40.0, 520.0), 1200.0);
    double visibleHeight = SDTargetScreen().visibleFrame.size.height;
    if (!isfinite(visibleHeight) || visibleHeight <= 0) return requested;
    // The Spotlight window adds its search field and padding around the grid.
    // Leave that room, plus a margin, so larger values stay on screen.
    double limit = floor((visibleHeight - 96.0) / 40.0) * 40.0;
    return fmin(requested, fmax(520.0, limit));
}

static double SDReadDouble(const SDGridBehavior *behavior, size_t offset) {
    double value;
    memcpy(&value, behavior->bytes + offset, sizeof(value));
    return value;
}

static void SDWriteDouble(SDGridBehavior *behavior, size_t offset, double value) {
    memcpy(behavior->bytes + offset, &value, sizeof(value));
}

// Spotlight remembers a dragged search-field origin and reuses it when the
// Apps drawer changes size. Center only the wide Apps window while it opens.
static void SDCenterAppsWindow(NSWindow *window) {
    if (!window || CFAbsoluteTimeGetCurrent() > sCenterUntil) return;
    NSRect frame = window.frame;
    if (frame.size.width < 600.0) return;
    NSScreen *screen = window.screen ?: SDTargetScreen();
    if (!screen) return;
    NSRect visible = screen.visibleFrame;
    NSPoint origin = NSMakePoint(round(NSMidX(visible) - frame.size.width / 2.0),
                                 round(NSMidY(visible) - frame.size.height / 2.0));
    if (fabs(frame.origin.x - origin.x) < 1.0 &&
        fabs(frame.origin.y - origin.y) < 1.0) return;
    [window setFrameOrigin:origin];
    if (!atomic_exchange(&sCenterLogged, true))
        DHLog(@"Centered Apps window %@ from %.0f,%.0f to %.0f,%.0f",
              NSStringFromClass(window.class), frame.origin.x, frame.origin.y,
              origin.x, origin.y);
}

static void SDCenterCurrentAppsWindow(void) {
    NSWindow *window = NSApp.keyWindow;
    if (!window || window.frame.size.width < 600.0) {
        for (NSWindow *candidate in NSApp.windows) {
            if (candidate.isVisible && candidate.frame.size.width >= 600.0) {
                window = candidate;
                break;
            }
        }
    }
    SDCenterAppsWindow(window);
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
    sCenterUntil = CFAbsoluteTimeGetCurrent() + 3.0;
    dispatch_async(dispatch_get_main_queue(), ^{ SDCenterCurrentAppsWindow(); });
    if (SDReadDouble(&behavior, 0x08) == 520.0 &&
        DTPrefBool(sTweakID, @"customHeight", YES)) {
        double height = SDHeight();
        SDWriteDouble(&behavior, 0x08, height);
        if (!atomic_exchange(&sHeightLogged, true))
            DHLog(@"Spotlight grid minimum height 520 -> %.0f", height);
    }
    if (!atomic_exchange(&sLogged, true))
        DHLog(@"Spotlight grid width %.0f -> %.0f (%ld requested, %ld fitted columns)",
              minimum, width, (long)requested, (long)columns);
    return behavior;
}

static id SDBuildAppSection(id self, SEL command, id title, id identifier, int style,
                            NSUInteger columns, id appIdentities) {
    if ([identifier isKindOfClass:[NSString class]] &&
        [identifier hasPrefix:@"com.apple.spotlight.zkw.apps.Suggestions"] &&
        !atomic_exchange(&sSuggestionsLogged, true))
        DHLog(@"Spotlight recommendations builder received %lu app identities", (unsigned long)[appIdentities count]);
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

static void SDPredictedApps(id self, SEL command, NSUInteger maximum, BOOL defaults, id reply) {
    if (DTPrefBool(sTweakID, @"enabled", YES) && maximum == 7 && !defaults) {
        NSUInteger target = (NSUInteger)SDColumns();
        if (!atomic_exchange(&sPredictionLogged, true))
            DHLog(@"AppDirectory prediction request maximum %lu -> %lu, default categories %d",
                  (unsigned long)maximum, (unsigned long)target, defaults);
        maximum = target;
    }
    DH_CALL_ORIG(sPredictionRequest, void (*)(id, SEL, NSUInteger, BOOL, id),
                 self, command, maximum, defaults, reply);
}

DH_CTOR("local.dynject.spotlightdrawer", "com.apple.Spotlight") {
    char build[64] = {0};
    size_t length = sizeof(build);
    if (sysctlbyname("kern.osversion", build, &length, NULL, 0) != 0 ||
        strcmp(build, "26B131") != 0) return;

    void *image = dlopen("/System/Library/PrivateFrameworks/SpotlightUIShared.framework/SpotlightUIShared", RTLD_NOW | RTLD_NOLOAD);
    if (!image) return;
    void *getter = dlsym(image, "$s17SpotlightUIShared21ResultPlatterBehaviorV10gridBrowseACvgZ");
    if (!getter) return;
    sGridBrowse = DHHookFunction(getter, (void *)SDGridBrowse, NULL);
    DHLog(@"Spotlight grid sizing hook installed: %d", sGridBrowse != NULL);
    if (sGridBrowse) {
        NSNotificationCenter *notifications = NSNotificationCenter.defaultCenter;
        for (NSNotificationName name in @[NSWindowDidMoveNotification, NSWindowDidResizeNotification]) {
            [notifications addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                if ([NSThread isMainThread]) SDCenterAppsWindow(note.object);
                else dispatch_async(dispatch_get_main_queue(), ^{ SDCenterAppsWindow(note.object); });
            }];
        }
    }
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
