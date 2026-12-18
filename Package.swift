// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LockIt",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
    ],
    targets: [
        .target(name: "ScreenTimeExchange"),
        .executableTarget(
            name: "LockIt",
            dependencies: ["ScreenTimeExchange", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
    ]
)
