// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "HeyYoKey",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "HeyYoKey",
            path: "Sources/HeyYoKey",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("Network"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .testTarget(
            name: "HeyYoKeyTests",
            dependencies: ["HeyYoKey"],
            path: "Tests/HeyYoKeyTests"
        ),
    ]
)
