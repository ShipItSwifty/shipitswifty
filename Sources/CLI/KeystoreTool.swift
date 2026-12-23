import Foundation
import JavaCLIKit
import Logging
import ShipItKit
import SwiftyShell

/// Runs the JDK's `keytool` for `shipit generate`.
///
/// Passwords reach `keytool` through its environment (`-storepass:env`, `-keypass:env`), so they are
/// never part of the argv that `ps`, shell errors and command descriptions show.
struct KeystoreTool: Sendable {
    static let storePasswordVariable = "SHIPIT_KEYTOOL_STORE_PASSWORD"
    static let keyPasswordVariable = "SHIPIT_KEYTOOL_KEY_PASSWORD"

    private static let timeout = Duration.seconds(120)
    private static let logger = Logger.forType(subsystem: "ShipItSwifty", KeystoreTool.self)

    let shell: ShellContext
    let executablePath: String

    /// `JAVA_HOME/bin/keytool` when it can be executed, else the first `keytool` on the search path.
    static func locate(
        environment: [String: String],
        searchPaths: [String],
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        let javaHome = environment["JAVA_HOME"].map { "\($0)/bin/keytool" }
        let candidates = (javaHome.map { [$0] } ?? []) + searchPaths.map { "\($0)/keytool" }
        return candidates.first(where: isExecutable)
    }

    /// The output of `keytool -list -v`, which names every alias in the keystore.
    func listing(keystorePath: String, storePassword: String) async throws -> String {
        let command = KeytoolCLI(context: shell, executablePath: executablePath)
            .list(keystorePath: keystorePath, storePassword: .environmentVariable(Self.storePasswordVariable), verbose: true)
            .env(Self.storePasswordVariable, storePassword)
            .timeout(Self.timeout)
        return try await run("list") { try await command.run() }.stdout
    }

    /// Creates a 2048-bit RSA key pair with a self-signed certificate.
    func generateKeyPair(
        keystorePath: String,
        alias: String,
        validityDays: Int,
        storePassword: String,
        keyPassword: String,
        distinguishedName: String
    ) async throws {
        let command = KeytoolCLI(context: shell, executablePath: executablePath)
            .generateKeyPair(
                keystorePath: keystorePath,
                alias: alias,
                keyAlgorithm: "RSA",
                keySize: 2048,
                validityDays: validityDays,
                storePassword: .environmentVariable(Self.storePasswordVariable),
                keyPassword: .environmentVariable(Self.keyPasswordVariable),
                distinguishedName: distinguishedName,
                verbose: true
            )
            .env(Self.storePasswordVariable, storePassword)
            .env(Self.keyPasswordVariable, keyPassword)
            .timeout(Self.timeout)
        _ = try await run("genkeypair") { try await command.run() }
    }

    /// Logs around a `keytool` run. The error itself is not logged: it carries the command line, and
    /// with it the certificate's names.
    private func run(_ operation: String, _ body: () async throws -> ShellOutput) async throws -> ShellOutput {
        Self.logger.info("Running keytool", metadata: ["operation": "\(operation)"])
        do {
            let output = try await body()
            Self.logger.info("keytool finished", metadata: ["operation": "\(operation)"])
            return output
        } catch let error as ShellError {
            if case .exitFailure(_, let output) = error {
                Self.logger.error("keytool failed", metadata: ["operation": "\(operation)", "exitCode": "\(output.exitCode)"])
            } else {
                Self.logger.error("keytool did not finish", metadata: ["operation": "\(operation)"])
            }
            throw error
        }
    }
}
