// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DeviceBatteryBar",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .target(
            name: "BatteryHistory",
            path: "Sources/BatteryHistory",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "DeviceBatteryBar",
            dependencies: ["BatteryHistory"],
            path: "Sources/DeviceBatteryBar"
        ),
        .testTarget(
            name: "BatteryHistoryTests",
            dependencies: ["BatteryHistory"],
            path: "Tests/BatteryHistoryTests"
        )
    ]
)
