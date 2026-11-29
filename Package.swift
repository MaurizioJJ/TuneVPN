// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TuneVPN",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "TuneVPN", targets: ["TuneVPN"]),
        .executable(name: "tunevpn-helper", targets: ["TuneVPNHelper"]),
        .library(name: "TuneVPNCore", targets: ["TuneVPNCore"])
    ],
    targets: [
        .executableTarget(name: "TuneVPN", dependencies: ["TuneVPNCore"]),
        .executableTarget(name: "TuneVPNHelper", dependencies: ["TuneVPNCore"]),
        .target(name: "TuneVPNCore"),
        .testTarget(name: "TuneVPNCoreTests", dependencies: ["TuneVPNCore"])
    ]
)
