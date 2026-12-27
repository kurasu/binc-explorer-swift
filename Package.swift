// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "binc-explorer-swift",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "BincExplorer", targets: ["BincExplorer"])],
    dependencies: [.package(path: "../binc-swift")],
    targets: [
        // Everything that draws nothing
        .target(name: "ExplorerCore", dependencies: [.product(name: "Binc", package: "binc-swift"), .product(name: "BincSync", package: "binc-swift")]),
        // The windows
        .target(name: "ExplorerUI", dependencies: ["ExplorerCore", .product(name: "Binc", package: "binc-swift"), .product(name: "BincSync", package: "binc-swift")]),
        .executableTarget(name: "BincExplorer", dependencies: ["ExplorerUI"]),
        .testTarget(name: "ExplorerTests", dependencies: ["ExplorerCore", "ExplorerUI", .product(name: "Binc", package: "binc-swift"), .product(name: "BincSync", package: "binc-swift")]),
    ]
)
