// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ToodleVault",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ToodleVault", targets: ["ToodleVault"]),
        .executable(name: "toodle-vault-mcp", targets: ["VaultMCP"]),
    ],
    targets: [
        .target(name: "ToodleVault"),
        .executableTarget(name: "VaultMCP", dependencies: ["ToodleVault"]),
        .testTarget(name: "ToodleVaultTests", dependencies: ["ToodleVault"]),
    ]
)
