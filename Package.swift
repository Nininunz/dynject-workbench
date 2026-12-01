// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DynjectWorkbench",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "DynjectWorkbench", targets: ["DynjectWorkbench"]),
        .executable(name: "dw", targets: ["dw"]),
        .executable(name: "DynjectEngineInstallVM", targets: ["DynjectEngineInstallVM"]),
        .executable(name: "DynjectEngineInstall", targets: ["DynjectEngineInstall"]),
        .executable(name: "DynjectRepositoryVMTrial", targets: ["DynjectRepositoryVMTrial"]),
        .library(name: "DynjectCore", targets: ["DynjectCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(name: "DynjectCore"),
        .executableTarget(name: "DynjectWorkbench", dependencies: ["DynjectCore", "DynjectSettingsUI", .product(name: "Sparkle", package: "Sparkle")],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        // SwiftUI controls for tweak settings, shared by Workbench and SettingsLoader's System Settings pages.
        .target(name: "DynjectSettingsUI", dependencies: ["DynjectCore"]),
        // Live privileged trial against /opt/dynject. Run only with the owner's approval.
        .executableTarget(name: "DynjectLiveTrial", dependencies: ["DynjectCore"]),
        // `dw` CLI for tweak development: install, enable/disable per app, relaunch, logs.
        .executableTarget(name: "dw", dependencies: ["DynjectCore"]),
        // Root-only engine transaction exercised in the disposable Dynject Test guest.
        .executableTarget(name: "DynjectEngineInstallVM", dependencies: ["DynjectCore"]),
        // Fixed-path host helper. Built and tested in the VM; deployment requires explicit review.
        .executableTarget(name: "DynjectEngineInstall", dependencies: ["DynjectCore"]),
        // Guest-only repository download and fixture install trial; never bundled in Workbench.
        .executableTarget(name: "DynjectRepositoryVMTrial", dependencies: ["DynjectCore"]),
        // Header-only SDK for tweak authors (TweakSDK/include/DynjectTweak.h).
        .target(name: "DynjectTweakSDK", path: "TweakSDK", publicHeadersPath: "include",
                cSettings: [.unsafeFlags(["-fobjc-arc"])]),
        // Swift classes for DynjectHook's Swift class-lookup tests.
        .target(name: "DynjectHookSwiftFixtures", path: "Tests/DynjectHookSwiftFixtures"),
        // Objective-C tests for DynjectHook (TweakSDK/DynjectHook.{h,m}).
        .testTarget(
            name: "DynjectHookTests",
            dependencies: ["DynjectTweakSDK", "DynjectHookSwiftFixtures"],
            cSettings: [.unsafeFlags(["-fobjc-arc"])]
        ),
        // Tests of the app target's launch-argument handling (AppEnvironment).
        .testTarget(name: "DynjectWorkbenchTests", dependencies: ["DynjectWorkbench"]),
        .testTarget(
            name: "DynjectCoreTests",
            dependencies: ["DynjectCore", "DynjectTweakSDK"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
