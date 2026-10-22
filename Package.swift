// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "dashy",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "dashy", targets: ["DashyApp"]),
        .executable(name: "dashy-cli", targets: ["DashyCLI"]),
        .library(name: "DashyCore", targets: ["DashyCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
    ],
    targets: [
        .target(name: "DashyCore"),
        .executableTarget(
            name: "DashyApp",
            dependencies: [
                "DashyCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ]
        ),
        .executableTarget(name: "DashyCLI", dependencies: ["DashyCore"], path: "Sources/dashy-cli"),
        .testTarget(name: "DashyCoreTests", dependencies: ["DashyCore"]),
    ]
)
