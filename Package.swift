// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NetSwitch", platforms: [.macOS(.v13)],
    products: [.executable(name: "NetSwitch", targets: ["NetSwitch"])],
    targets: [
        .target(name: "NetSwitchCore"),
        .executableTarget(name: "NetSwitch", dependencies: ["NetSwitchCore"])
    ]
)
