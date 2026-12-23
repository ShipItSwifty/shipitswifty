import Foundation
import SwiftyShell
import TestCommons
import Testing

@testable import ShipItCLI

@Suite("KeystoreTool")
struct KeystoreToolTests {
    private let storePassword = "example store password"
    private let keyPassword = "example-key-password"

    /// Records every command it receives.
    private func makeTool() -> (tool: KeystoreTool, commands: @Sendable () -> [Command]) {
        let storage = TestValueBox<[Command]>([])
        let executor = MockExecutor { command, _ in
            storage.withValue { $0.append(command) }
            return ShellOutput(stdout: "Alias name: release\n", stderr: "", exitCode: 0)
        }
        let tool = KeystoreTool(shell: ShellContext(executor: executor), executablePath: "/opt/jdk/bin/keytool")
        return (tool, { storage.get() })
    }

    @Test("listing passes the password through the environment, not argv")
    func listingArguments() async throws {
        let (tool, commands) = makeTool()

        let output = try await tool.listing(keystorePath: "keys.jks", storePassword: storePassword)

        let command = try #require(commands().first)
        #expect(output == "Alias name: release\n")
        #expect(command.executableName == "/opt/jdk/bin/keytool")
        #expect(
            command.arguments == ["-list", "-v", "-keystore", "keys.jks", "-storepass:env", "SHIPIT_KEYTOOL_STORE_PASSWORD"])
        #expect(command.environmentOverrides == ["SHIPIT_KEYTOOL_STORE_PASSWORD": storePassword])
        #expect(!command.description.contains(storePassword))
    }

    @Test("key generation passes both passwords through the environment, not argv")
    func generateKeyPairArguments() async throws {
        let (tool, commands) = makeTool()

        try await tool.generateKeyPair(
            keystorePath: "keys.jks",
            alias: "release",
            validityDays: 10_000,
            storePassword: storePassword,
            keyPassword: keyPassword,
            distinguishedName: "CN=Example"
        )

        let command = try #require(commands().first)
        #expect(
            command.arguments == [
                "-genkeypair", "-v", "-keystore", "keys.jks", "-alias", "release", "-keyalg", "RSA", "-keysize", "2048",
                "-validity", "10000", "-storepass:env", "SHIPIT_KEYTOOL_STORE_PASSWORD", "-keypass:env",
                "SHIPIT_KEYTOOL_KEY_PASSWORD", "-dname", "CN=Example",
            ])
        #expect(
            command.environmentOverrides == [
                "SHIPIT_KEYTOOL_STORE_PASSWORD": storePassword, "SHIPIT_KEYTOOL_KEY_PASSWORD": keyPassword,
            ])
        #expect(!command.description.contains(storePassword))
        #expect(!command.description.contains(keyPassword))
    }

    @Test("a failing keytool run reports no password in any rendering of its error")
    func failureCarriesNoPassword() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let script = scratch.url.appendingPathComponent("keytool").path
        try "#!/bin/sh\necho 'keytool error: example failure'\nexit 1\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        let tool = KeystoreTool(shell: ShellContext(), executablePath: script)

        let error = try await #require(throws: ShellError.self) {
            try await tool.generateKeyPair(
                keystorePath: "keys.jks",
                alias: "release",
                validityDays: 1,
                storePassword: storePassword,
                keyPassword: keyPassword,
                distinguishedName: "CN=Example"
            )
        }

        for rendering in [error.localizedDescription, "\(error)", String(reflecting: error)] {
            #expect(!rendering.contains(storePassword))
            #expect(!rendering.contains(keyPassword))
        }
    }

    @Test("JAVA_HOME wins over the search path, which is used when it has no keytool")
    func locate() {
        let environment = ["JAVA_HOME": "/opt/jdk"]
        let searchPaths = ["/first/bin", "/second/bin"]

        func locate(_ environment: [String: String], executables: Set<String>) -> String? {
            KeystoreTool.locate(environment: environment, searchPaths: searchPaths, isExecutable: executables.contains)
        }

        #expect(locate(environment, executables: ["/opt/jdk/bin/keytool", "/first/bin/keytool"]) == "/opt/jdk/bin/keytool")
        #expect(locate(environment, executables: ["/second/bin/keytool"]) == "/second/bin/keytool")
        #expect(locate([:], executables: ["/opt/jdk/bin/keytool", "/first/bin/keytool"]) == "/first/bin/keytool")
        #expect(locate(environment, executables: []) == nil)
    }
}
