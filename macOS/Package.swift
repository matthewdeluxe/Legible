// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Legible",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Legible", targets: ["Legible"]),
        .executable(name: "legible-cli", targets: ["legible-cli"]),
    ],
    targets: [
        .target(name: "LegibleCore"),
        .executableTarget(name: "Legible", dependencies: ["LegibleCore"]),
        .executableTarget(name: "legible-cli", dependencies: ["LegibleCore"]),
    ]
)
