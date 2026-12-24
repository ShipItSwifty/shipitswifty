#if os(macOS)
import Foundation
import Logging
import SecurityKit
import SwiftyShell

/// Wraps macOS `security` CLI commands for keychain management.
///
/// Used by `SignAction` to create temporary CI keychains, install certificates,
/// and clean up after a build run.
///
/// ## Usage
/// ```swift
/// let keychain = KeychainHelper()
/// try await keychain.createTemporaryKeychain(name: "shipit-ci", context: context)
/// try await keychain.installCertificate(p12Path: "./cert.p12", context: context)
/// try await keychain.cleanupTemporaryKeychain(context: context)
/// ```
public struct KeychainHelper: Sendable {
    /// Name of the temporary keychain created in CI mode.
    public static let temporaryKeychainName = "shipit-ci.keychain"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", KeychainHelper.self)

    /// Creates a `KeychainHelper`.
    public init() {}

    /// Creates a temporary keychain for use in CI.
    ///
    /// - Parameters:
    ///   - name: Name of the keychain to create. Defaults to `shipit-ci.keychain`.
    ///   - password: Password for the keychain. Auto-generated if not provided.
    ///   - context: Shell execution context.
    /// - Returns: The keychain password, which ``installCertificate(p12Path:password:keychainName:keychainPassword:context:)``
    ///   needs to grant `codesign` access to imported keys.
    @discardableResult
    public func createTemporaryKeychain(
        name: String = temporaryKeychainName,
        password: String? = nil,
        context: ActionContext
    ) async throws -> String {
        let keychainPassword = password ?? generatePassword()
        logger.info("Creating temporary keychain: \(name)")

        // Throws ShipItError.keychainError on failure via do-catch below.
        do {
            _ = try await SecurityCLI(context: context.shell)
                .createKeychain(name, password: .plain(keychainPassword))
                .run()
        } catch {
            throw Self.failure("create keychain", error, secret: keychainPassword)
        }

        // Set keychain settings: no auto-lock, no timeout.
        // Non-fatal — log a warning if this fails.
        do {
            _ = try await SecurityCLI(context: context.shell)
                .setKeychainSettings(name, lockOnSleep: true, lockAfterTimeout: true, timeout: 21600)
                .run()
        } catch {
            logger.warning("Failed to set keychain settings: \(error.localizedDescription)")
        }

        // Add to the keychain search list, keeping the keychains already on it.
        // Non-fatal — log a warning if this fails.
        do {
            let existing = await searchList(excluding: name, context: context)
            _ = try await SecurityCLI(context: context.shell)
                .setKeychainSearchList([name] + existing, domain: .user)
                .run()
        } catch {
            logger.warning("Failed to add keychain to search list: \(error.localizedDescription)")
        }

        // Unlock the keychain
        try await unlockKeychain(name: name, password: keychainPassword, context: context)

        logger.info("Temporary keychain created and unlocked: \(name)")
        return keychainPassword
    }

    /// Installs a `.p12` certificate into the specified keychain.
    ///
    /// - Parameters:
    ///   - p12Path: Path to the `.p12` certificate file.
    ///   - password: The `.p12` passphrase.
    ///   - keychainName: Destination keychain. Defaults to the temporary keychain.
    ///   - keychainPassword: Password of the destination keychain. When present, `codesign` is granted access to the
    ///     imported key without prompting, and failing to grant it is an error. Leave it `nil` for a keychain whose
    ///     password ShipIt does not know, such as the login keychain.
    ///   - context: Shell execution context.
    public func installCertificate(
        p12Path: String,
        password: String,
        keychainName: String = temporaryKeychainName,
        keychainPassword: String? = nil,
        context: ActionContext
    ) async throws {
        logger.info("Installing certificate from: \(p12Path)")

        do {
            _ = try await SecurityCLI(context: context.shell)
                .importItems(
                    p12Path,
                    keychain: keychainName,
                    passphrase: password,
                    trustedApplications: ["/usr/bin/codesign", "/usr/bin/security"]
                )
                .run()
        } catch {
            throw Self.failure("import certificate", error, secret: password)
        }

        // Allow codesign to access the key without prompting.
        if let keychainPassword {
            do {
                _ = try await SecurityCLI(context: context.shell)
                    .setKeyPartitionList(
                        keychainName,
                        partitionIDs: ["apple-tool:", "apple:"],
                        password: keychainPassword,
                        matching: [.canSign]
                    )
                    .run()
            } catch {
                throw Self.failure("set key partition list", error, secret: keychainPassword)
            }
        }

        logger.info("Certificate installed successfully")
    }

    /// Installs a provisioning profile to the standard profiles directory.
    ///
    /// - Parameters:
    ///   - profilePath: Path to the `.mobileprovision` file.
    ///   - context: Shell execution context (not used for file copy, but kept for consistency).
    public func installProvisioningProfile(
        profilePath: String,
        context: ActionContext
    ) async throws {
        logger.info("Installing provisioning profile: \(profilePath)")

        let profilesDir = NSHomeDirectory() + "/Library/MobileDevice/Provisioning Profiles"
        try FileManager.default.createDirectory(
            atPath: profilesDir,
            withIntermediateDirectories: true,
            attributes: nil
        )

        let profileURL = URL(fileURLWithPath: profilePath)
        let destPath = profilesDir + "/" + profileURL.lastPathComponent
        // A profile installed by an earlier run is replaced.
        try Data(contentsOf: profileURL).write(to: URL(fileURLWithPath: destPath), options: .atomic)

        logger.info("Provisioning profile installed to: \(destPath)")
    }

    /// Unlocks a keychain.
    ///
    /// - Parameters:
    ///   - name: Keychain name.
    ///   - password: Keychain password.
    ///   - context: Shell execution context.
    public func unlockKeychain(name: String, password: String, context: ActionContext) async throws {
        do {
            _ = try await SecurityCLI(context: context.shell)
                .unlockKeychain(name, password: .plain(password))
                .run()
        } catch {
            throw Self.failure("unlock keychain", error, secret: password)
        }
    }

    /// Deletes the temporary CI keychain and removes it from the search list.
    ///
    /// Safe to call even if `createTemporaryKeychain` was not called.
    ///
    /// - Parameter context: Shell execution context.
    public func cleanupTemporaryKeychain(context: ActionContext) async throws {
        let name = Self.temporaryKeychainName
        logger.info("Cleaning up temporary keychain: \(name)")

        // Non-fatal — keychain may not exist when cleanup runs.
        do {
            _ = try await SecurityCLI(context: context.shell)
                .deleteKeychain(name)
                .run()
        } catch {
            logger.debug("delete-keychain returned non-zero (may not exist): \(error.localizedDescription)")
        }

        // Take the temporary keychain off the search list and keep every other entry.
        // Non-fatal — log a warning if this fails.
        do {
            _ = try await SecurityCLI(context: context.shell)
                .setKeychainSearchList(await searchList(excluding: name, context: context), domain: .user)
                .run()
        } catch {
            logger.warning("Failed to restore keychain search list: \(error.localizedDescription)")
        }

        logger.info("Temporary keychain cleanup complete")
    }

    // MARK: - Private

    /// The user's keychain search list without `name`, or the login keychain when it cannot be read.
    private func searchList(excluding name: String, context: ActionContext) async -> [String] {
        let output = try? await SecurityCLI(context: context.shell).listKeychains(domain: .user).run()
        let entries = (output?.stdout ?? "")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            .filter { !$0.isEmpty && !($0 as NSString).lastPathComponent.hasPrefix(name) }
        return entries.isEmpty ? ["login.keychain-db"] : entries
    }

    /// A keychain error that names the operation without the command line, which holds passwords.
    private static func failure(_ operation: String, _ error: any Error, secret: String) -> any Error {
        if error is CancellationError { return error }
        let redactor = ArgumentRedactor(secrets: [secret])
        var detail = redactor.describe(error)
        if case ShellError.exitFailure(_, let output) = error, !output.stderr.isEmpty {
            detail += ": " + redactor.message(output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return ShipItError.keychainError(
            underlying: ShipItError.invalidConfiguration(reason: "Failed to \(operation): \(detail)"))
    }

    private func generatePassword() -> String {
        let chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        return String((0..<32).compactMap { _ in chars.randomElement() })
    }
}
#endif
