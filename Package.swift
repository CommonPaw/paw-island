// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PawIsland",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "Vendor/SwiftTerm"),
        .package(url: "https://github.com/CommonPaw/paw-kit.git", branch: "main"),
    ],
    targets: [
        .executableTarget(
            name: "PawIsland",
            dependencies: [
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "PawKit", package: "paw-kit"),
            ],
            path: "Sources/PawIsland",
            linkerSettings: [.linkedFramework("IOBluetooth"), .linkedFramework("IOKit")]
        )
    ],
    swiftLanguageModes: [.v5]
)
