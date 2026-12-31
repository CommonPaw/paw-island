// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PawIsland",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "Vendor/SwiftTerm")],
    targets: [
        .executableTarget(
            name: "PawIsland",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/PawIsland",
            linkerSettings: [.linkedFramework("IOBluetooth"), .linkedFramework("IOKit")]
        )
    ],
    swiftLanguageModes: [.v5]
)
