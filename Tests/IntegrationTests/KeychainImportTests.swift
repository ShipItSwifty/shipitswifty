#if os(macOS)
import AppStoreConnectKit
import Foundation
import Logging
import ShipItKit
import SwiftyShell
import Testing

/// Drives ``KeychainHelper`` against the real `security` tool, using a generated certificate and a keychain that
/// exists only for the test. Opt in with `SHIPIT_E2E_KEYCHAIN=1`.
@Suite("Keychain certificate import")
struct KeychainImportTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SHIPIT_E2E_KEYCHAIN"] != nil))
    func importsIntoThrowawayKeychain() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("shipit-keychain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let shell = ShellContext(workingDirectory: scratch.path)
        func run(_ executable: String, _ arguments: [String]) async throws {
            _ = try await Command(executable, arguments: arguments).run(in: shell)
        }
        try await run(
            "/usr/bin/openssl",
            [
                "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "cert.pem", "-days", "1",
                "-subj", "/CN=ShipIt Test Identity", "-addext", "extendedKeyUsage=codeSigning",
            ])
        try await run(
            "/usr/bin/openssl",
            ["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "id.p12", "-passout", "pass:fixture"])

        let keychain = scratch.appendingPathComponent("test.keychain-db").path
        try await run("security", ["create-keychain", "-p", "keychain-fixture", keychain])
        let context = ActionContext(
            shell: shell, logger: Logger(label: "test"), config: ResolvedConfig(platform: .ios),
            appStoreConnect: AppStoreConnectClient(keyID: "KEY", issuerID: "ISSUER", privateKeyData: Data()), platform: .ios)
        do {
            try await KeychainHelper().unlockKeychain(name: keychain, password: "keychain-fixture", context: context)
            try await KeychainHelper().installCertificate(
                p12Path: scratch.appendingPathComponent("id.p12").path, password: "fixture", keychainName: keychain,
                keychainPassword: "keychain-fixture", context: context)
            try await run("security", ["find-key", keychain])
        } catch {
            try? await run("security", ["delete-keychain", keychain])
            throw error
        }
        try await run("security", ["delete-keychain", keychain])
    }
}
#endif
