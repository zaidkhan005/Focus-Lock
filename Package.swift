// swift-tools-version:5.9
import PackageDescription

// FocusLock is a macOS-first project. The cross-platform core (FocusLockCore)
// and the command line client build and run on Linux too, so the policy,
// scheduler, deadline and storage logic can be tested in CI on any host.
// macOS-only targets are added only when the manifest is evaluated on macOS.

var products: [Product] = [
    .library(name: "FocusLockCore", targets: ["FocusLockCore"]),
    .executable(name: "focuslock-cli", targets: ["FocusLockCLI"]),
]

var targets: [Target] = [
    // Vendored SQLite amalgamation (public domain) from Vendor/SQLite.
    .target(
        name: "CSQLite",
        path: "Vendor/SQLite",
        publicHeadersPath: "include",
        cSettings: [
            .define("SQLITE_THREADSAFE", to: "1"),
            .define("SQLITE_OMIT_LOAD_EXTENSION", to: "1"),
            .define("SQLITE_DQS", to: "0"),
        ]
    ),
    .target(name: "FocusLockCore", dependencies: ["CSQLite"]),
    .executableTarget(name: "FocusLockCLI", dependencies: ["FocusLockCore"]),
    .testTarget(name: "FocusLockCoreTests", dependencies: ["FocusLockCore"]),
]

#if os(macOS)
// These targets use Apple frameworks (NetworkExtension, Security, SwiftUI,
// AppKit, ServiceManagement) and can only be built on macOS. They are compiled
// only there. See Platforms/README.md.
products += [
    .executable(name: "FocusLockApp", targets: ["FocusLockApp"]),
    .executable(name: "FocusLockDaemon", targets: ["FocusLockDaemon"]),
    .executable(name: "FocusLockFilter", targets: ["FocusLockFilter"]),
    .executable(name: "FocusLockDNSProxy", targets: ["FocusLockDNSProxy"]),
]
targets += [
    // Types shared by the daemon and the app over XPC, and the on-disk
    // policy file read by the network extensions.
    .target(
        name: "FocusLockXPC",
        dependencies: ["FocusLockCore"],
        path: "Platforms/macOS/Shared",
        linkerSettings: [
            .linkedFramework("Security"),
        ]
    ),
    .executableTarget(
        name: "FocusLockDaemon",
        dependencies: ["FocusLockCore", "FocusLockXPC"],
        path: "Platforms/macOS/Daemon",
        linkerSettings: [
            .linkedFramework("Security"),
            .linkedFramework("AppKit"),
            .linkedFramework("Network"),
            .linkedFramework("NetworkExtension"),
            // Endpoint Security is a C library (libEndpointSecurity.tbd),
            // not a framework: link it with -lEndpointSecurity.
            .linkedLibrary("EndpointSecurity"),
        ]
    ),
    // Network Extension content filter app extension. Packaged as a
    // .systemextension bundle by the macOS packaging script.
    .executableTarget(
        name: "FocusLockFilter",
        dependencies: ["FocusLockCore", "FocusLockXPC"],
        path: "Platforms/macOS/Filter",
        linkerSettings: [
            .linkedFramework("NetworkExtension"),
            .linkedFramework("Security"),
        ]
    ),
    // Network Extension DNS proxy app extension.
    .executableTarget(
        name: "FocusLockDNSProxy",
        dependencies: ["FocusLockCore", "FocusLockXPC"],
        path: "Platforms/macOS/DNSProxy",
        linkerSettings: [
            .linkedFramework("NetworkExtension"),
        ]
    ),
    .executableTarget(
        name: "FocusLockApp",
        dependencies: ["FocusLockCore", "FocusLockXPC"],
        path: "Platforms/macOS/App",
        linkerSettings: [
            .linkedFramework("SwiftUI"),
            .linkedFramework("AppKit"),
            .linkedFramework("Carbon"),
            .linkedFramework("NetworkExtension"),
            .linkedFramework("SystemExtensions"),
        ]
    ),
]
#endif

let package = Package(
    name: "FocusLock",
    platforms: [.macOS(.v13)],
    products: products,
    targets: targets
)
