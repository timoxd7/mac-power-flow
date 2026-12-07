// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PowerFlow",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CSMC", path: "Sources/CSMC", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation"), .linkedLibrary("IOReport")]),
        .executableTarget(name: "PowerFlow", dependencies: ["CSMC"], path: "Sources/PowerFlow"),
    ],
    swiftLanguageModes: [.v5]
)
