// swift-tools-version: 6.4
import PackageDescription
let package = Package(
    name: "VirtualConductor",
    platforms: [.macOS("27.0")],
    products: [.executable(name: "VirtualConductor", targets: ["VirtualConductor"]), .executable(name: "FollowingReplay", targets: ["FollowingReplay"])],
    dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21")],
    targets: [
        .executableTarget(name: "FollowingReplay", dependencies: ["ConductorCore"]),
        .target(name: "ConductorCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        .executableTarget(name: "VirtualConductor", dependencies: ["ConductorCore", "ZIPFoundation"], resources: [.copy("Resources/MuseScore")]),
        .testTarget(name: "ConductorCoreTests", dependencies: ["ConductorCore", "VirtualConductor", "ZIPFoundation"], resources: [.copy("Fixtures")])
    ],
    swiftLanguageModes: [.v5]
)
