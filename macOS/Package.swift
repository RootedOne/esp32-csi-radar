// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CSIRadar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "CSIRadar",
            targets: ["CSIRadar"]
        ),
        .executable(
            name: "CSIRadarApp",
            targets: ["CSIRadarApp"]
        ),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "CSIRadar",
            dependencies: [],
            path: "CSIRadar",
            exclude: ["App"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-w"])
            ]
        ),
        .executableTarget(
            name: "CSIRadarApp",
            dependencies: ["CSIRadar"],
            path: "CSIRadar/App",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-w"])
            ]
        ),
        .testTarget(
            name: "CSIRadarTests",
            dependencies: ["CSIRadar"],
            path: "CSIRadarTests",
            swiftSettings: [
                .unsafeFlags([
                    "-external-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing#/Library/Developer/CommandLineTools/usr/bin/swift-plugin-server"
                ])
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-w"])
            ]
        ),
    ]
)
