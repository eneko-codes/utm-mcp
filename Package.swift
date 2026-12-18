// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "utm-mcp",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "UTMMCPCore"),
        .executableTarget(
            name: "utm-mcp",
            dependencies: ["UTMMCPCore"],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Resources/Info.plist",
                ])
            ]
        ),
        .testTarget(name: "UTMMCPCoreTests", dependencies: ["UTMMCPCore"]),
    ]
)
