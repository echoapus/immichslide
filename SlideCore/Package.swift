// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SlideCore",
    platforms: [.tvOS("26.0"), .macOS("26.0")],
    products: [.library(name: "SlideCore", targets: ["SlideCore"])],
    targets: [
        .target(name: "SlideCore"),
        .testTarget(name: "SlideCoreTests", dependencies: ["SlideCore"]),
    ]
)
