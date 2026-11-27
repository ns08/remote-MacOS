// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RemoteTargetMacDaemon",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "RemoteTargetMacDaemon",
            path: "Sources/RemoteTargetMacDaemon"
        )
    ]
)
