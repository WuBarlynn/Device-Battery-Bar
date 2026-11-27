// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DeviceBatteryBar",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "DeviceBatteryBar",
            path: "Sources/DeviceBatteryBar",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        )
    ]
)
