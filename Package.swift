// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RavenMac",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "RavenKit"),
        .executableTarget(
            name: "RavenMac",
            dependencies: ["RavenKit"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "RavenKitTests", dependencies: ["RavenKit"]),
    ]
)
