// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Rasat",
    platforms: [.macOS(.v15)],
    targets: [
        .target(
            name: "CProbe",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]
        ),
        .target(
            name: "RasatCore",
            dependencies: ["CProbe"],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("DiskArbitration"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .executableTarget(name: "Rasat", dependencies: ["RasatCore"]),
        .testTarget(name: "RasatCoreTests", dependencies: ["RasatCore"]),
    ],
    swiftLanguageModes: [.v6]
)
