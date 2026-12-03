// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Judesk",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Judesk", targets: ["Judesk"])],
    targets: [
        .executableTarget(name: "Judesk"),
        .testTarget(name: "JudeskTests", dependencies: ["Judesk"])
    ]
)
