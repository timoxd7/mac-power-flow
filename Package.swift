// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PowerFlow",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CSMC", path: "Sources/CSMC", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "PowerFlow", dependencies: ["CSMC"], path: "Sources/PowerFlow"),
    ],
    swiftLanguageModes: [.v5]
)
