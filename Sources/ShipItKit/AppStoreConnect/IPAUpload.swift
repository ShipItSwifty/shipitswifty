#if os(macOS)
import AppStoreConnectKit
import AppStoreConnectUploadKit
import Foundation
import Logging
import PlutilKit
import SwiftyShell

/// How long an upload waits for App Store Connect to list the build it received.
struct BuildListingWait: Sendable {
    let attempts: Int
    let delaySeconds: UInt64

    /// Checks every 15 seconds for up to 30 minutes. A build is usually listed within a few minutes, but Apple gives no limit.
    static let standard = BuildListingWait(attempts: 120, delaySeconds: 15)
}

/// An IPA on its way to App Store Connect.
struct IPAUpload: Sendable {
    let url: URL
    /// The app's configured bundle ID, which the IPA must have.
    let bundleID: String
    let credentials: ASCCredentials
    let listingWait: BuildListingWait
    let context: ActionContext
    let logger: Logger

    /// The IPA's version, after a check that it is this app's.
    func readVersion() async throws -> String? {
        try await IPAInfo(url: url, context: context, logger: logger).version(ofApp: bundleID)
    }

    /// Uploads the IPA and, with `resolveBuildID`, waits until App Store Connect lists the build.
    func callAsFunction(resolveBuildID: Bool = true) async throws -> IPAUploadService.Result {
        logger.info("Uploading \(url.path)")
        return try await withProgressLog("uploading \(url.lastPathComponent) and waiting for App Store Connect to list it", logger: logger)
        {
            try await mappingASCErrors {
                try await IPAUploadService(
                    client: context.appStoreConnect, pollMaxAttempts: listingWait.attempts, pollDelaySeconds: listingWait.delaySeconds
                ).uploadIPA(
                    at: url, bundleID: bundleID, credentials: credentials, shell: context.shell, resolveBuildID: resolveBuildID)
            }
        }
    }
}

/// What an IPA says about itself. Reads the file only.
struct IPAInfo: Sendable {
    let url: URL
    let context: ActionContext
    let logger: Logger

    /// Reads the IPA's `CFBundleShortVersionString`.
    ///
    /// - Returns: `nil` when the IPA does not say.
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` when the IPA is another app's.
    func version(ofApp bundleID: String) async throws -> String? {
        if let found = try await infoValue("CFBundleIdentifier"), found.caseInsensitiveCompare(bundleID) != .orderedSame {
            throw ShipItError.invalidConfiguration(
                reason: "\(url.lastPathComponent) is \(found), but app.bundle_id is \(bundleID). Nothing was uploaded.")
        }
        return try await infoValue("CFBundleShortVersionString")
    }

    /// A string from the `Info.plist` of the IPA's app, or `nil` when it cannot be read.
    ///
    /// `unzip`'s `*` also matches `/`, so the excluded pattern leaves out watch apps, extensions and App Clips. No tool
    /// wrapper covers `unzip` yet; the arguments are those `IPAUploadService` uses.
    private func infoValue(_ key: String) async throws -> String? {
        do {
            let output = try await Command("unzip")
                .args(["-p", url.path, "Payload/*.app/Info.plist", "-x", "Payload/*/*/Info.plist"])
                .pipe(to: Plutil(context: context.shell).extractRaw(key, expectedType: .string, path: "-").command())
                .run(in: context.shell)
            let value = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        } catch let error as CancellationError {
            throw error
        } catch {
            logger.warning("Could not read \(key) from \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }
}
#endif
