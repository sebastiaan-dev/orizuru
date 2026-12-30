// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Orizuru",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown", from: "0.6.0"),
        .package(url: "https://github.com/mgriebling/SwiftMath", from: "1.8.1"),
    ],
    targets: [
        .target(name: "OrizuruCore"),
        .executableTarget(
            name: "Orizuru",
            dependencies: [
                "OrizuruCore",
                .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "SwiftMath", package: "SwiftMath"),
            ]
        ),
        .executableTarget(name: "OrizuruBridge", dependencies: ["OrizuruCore"]),
        .target(name: "TestPapers", path: "Tests/TestPapers"),
        .testTarget(name: "OrizuruCoreTests", dependencies: ["OrizuruCore", "TestPapers"]),
        .testTarget(name: "OrizuruUITests", dependencies: ["OrizuruCore", "TestPapers"]),
    ]
)
