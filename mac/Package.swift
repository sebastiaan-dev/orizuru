// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Cairn",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown", from: "0.6.0"),
        .package(url: "https://github.com/mgriebling/SwiftMath", from: "1.8.1"),
    ],
    targets: [
        .target(name: "CairnCore"),
        .executableTarget(
            name: "Cairn",
            dependencies: [
                "CairnCore",
                .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "SwiftMath", package: "SwiftMath"),
            ]
        ),
        .executableTarget(name: "CairnBridge", dependencies: ["CairnCore"]),
        .target(name: "TestPapers", path: "Tests/TestPapers"),
        .testTarget(name: "CairnCoreTests", dependencies: ["CairnCore", "TestPapers"]),
        .testTarget(name: "CairnUITests", dependencies: ["CairnCore", "TestPapers"]),
    ]
)
