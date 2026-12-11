// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Kadr",
    platforms: [.macOS(.v15)],
    targets: [
        // Pure logic without AppKit windows, so it can be checked by KadrLogicTests.
        .target(
            name: "KadrLogic",
            path: "Sources/KadrLogic",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Kadr",
            dependencies: ["KadrLogic"],
            path: "Sources/Kadr",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        // `swift run KadrLogicTests` — works with Command Line Tools only (no XCTest needed).
        .executableTarget(
            name: "KadrLogicTests",
            dependencies: ["KadrLogic"],
            path: "Sources/KadrLogicTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
