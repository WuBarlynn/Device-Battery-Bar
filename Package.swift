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
        .target(
            name: "DeviceBatteryCore",
            dependencies: ["BatteryHistory"],
            path: "Sources/DeviceBatteryCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "DeviceBatteryBar",
            dependencies: ["BatteryHistory", "DeviceBatteryCore"],
            path: "Sources/DeviceBatteryBar"
        ),
        .testTarget(
            name: "BatteryHistoryTests",
            dependencies: ["BatteryHistory"],
            path: "Tests/BatteryHistoryTests"
        ),
        .testTarget(
            name: "DeviceBatteryCoreTests",
            dependencies: ["DeviceBatteryCore", "BatteryHistory"],
            path: "Tests/DeviceBatteryCoreTests"
        )
    ]
)
