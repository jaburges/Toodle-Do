import Darwin
import Foundation
import ToodleVault

#if os(macOS)
private func saveCapability(_ data: Data, to path: String) throws {
    let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw VaultError.unavailable }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
        try file.write(contentsOf: data)
        try file.close()
    } catch {
        unlink(path)
        throw error
    }
}

private func loadCapability(_ path: String) throws -> Data {
    let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw VaultError.unavailable }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var metadata = stat()
    guard fstat(fd, &metadata) == 0, metadata.st_uid == geteuid(),
          metadata.st_mode & S_IFMT == S_IFREG, metadata.st_mode & 0o077 == 0,
          metadata.st_size == 32, let bytes = try file.read(upToCount: 32), bytes.count == 32
    else { throw VaultError.denied }
    return bytes
}

private func run(_ args: [String]) throws {
    let store = KeychainVaultStore(bridgeService: "ToodleVault.bridge.v1")
    switch args.first {
    case "pair" where args.count == 4:
        let pair = try BridgeIdentity.pair(at: URL(fileURLWithPath: args[1]), agentID: args[2], store: store)
        do {
            try saveCapability(pair.capability, to: args[3])
        } catch {
            try? BridgeIdentity.forget(pair.capability, store: store)
            throw error
        }
        try FileHandle.standardError.write(contentsOf: Data("Confirm: \(pair.request.confirmation)\n".utf8))
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(pair.request) + Data([10]))
    case "serve" where args.count == 3:
        var session = try BridgeSession(
            at: URL(fileURLWithPath: args[1]), capability: loadCapability(args[2]), store: store
        )
        try session.serve(input: .standardInput, output: .standardOutput)
    case "forget" where args.count == 2:
        try BridgeIdentity.forget(loadCapability(args[1]), store: store)
        guard unlink(args[1]) == 0 else { throw VaultError.unavailable }
    default:
        let usage = """
        Usage: toodle-vault-mcp pair VAULT AGENT_ID LAUNCH_FILE
               toodle-vault-mcp serve VAULT LAUNCH_FILE
               toodle-vault-mcp forget LAUNCH_FILE

        """
        try FileHandle.standardError.write(contentsOf: Data(usage.utf8))
        exit(64)
    }
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("Vault bridge unavailable or access denied.\n".utf8))
    exit(1)
}
#else
#error("The standalone MCP executable requires macOS; link the ToodleVault library on iOS.")
#endif
