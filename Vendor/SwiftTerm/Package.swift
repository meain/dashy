// swift-tools-version:6.0
// SwiftTerm 1.99.1 (MIT), vendored without its build-info plugin and docc-plugin dependency.
// Those made every `swift build` recompile three plugins (~2s). The generated
// SwiftTermBuildInfo.swift / SwiftTermTerminfo.swift are checked in instead.
import PackageDescription

let package = Package(
    name: "SwiftTerm",
    platforms: [.macOS(.v13)],
    products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
    targets: [
        .target(
            name: "SwiftTerm",
            path: "Sources/SwiftTerm",
            exclude: ["Documentation.docc"]
        )
    ],
    swiftLanguageModes: [.v6]
)
