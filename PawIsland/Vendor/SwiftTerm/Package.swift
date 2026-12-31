// swift-tools-version:6.0
// Trimmed manifest of SwiftTerm v1.21.0 (library only, no extra dependencies, no Metal shader).
import PackageDescription

let package = Package(
    name: "SwiftTerm",
    platforms: [.macOS(.v13)],
    products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
    targets: [.target(name: "SwiftTerm", path: "Sources/SwiftTerm", exclude: ["Mac/README.md"])],
    swiftLanguageModes: [.v5]
)
