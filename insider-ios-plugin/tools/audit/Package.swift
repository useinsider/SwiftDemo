// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "InsiderPushAudit",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "InsiderPushAudit",
            path: "Sources/InsiderPushAudit"
        )
    ]
)
