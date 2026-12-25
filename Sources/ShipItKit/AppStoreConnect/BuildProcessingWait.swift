#if os(macOS)
import AppStoreConnectKit
import Foundation
import Logging

/// Waits for Apple to process an uploaded build, which it must do before the build can be distributed or submitted.
struct BuildProcessingWait: Sendable {
    let attempts: Int
    let delay: Duration

    /// Checks every 30 seconds for up to 30 minutes.
    static let standard = BuildProcessingWait(attempts: 60, delay: .seconds(30))

    /// The longest this waits.
    var limit: Duration { delay * attempts }

    /// - Returns: `true` when the build is processed, `false` when Apple had not finished in time.
    /// - Throws: ``ShipItError/uploadFailed(asset:reason:)`` when Apple rejected the build.
    func callAsFunction(buildID: String, client: AppStoreConnectClient, logger: Logger) async throws -> Bool {
        logger.info("Waiting up to \(limit) for Apple to process build \(buildID)")
        return try await withProgressLog("waiting for Apple to process build \(buildID)", logger: logger) {
            try await check(buildID: buildID, client: client, logger: logger)
        }
    }

    private func check(buildID: String, client: AppStoreConnectClient, logger: Logger) async throws -> Bool {
        for attempt in 1...attempts {
            logger.debug("Checking build processing status (attempt \(attempt)/\(attempts))")

            let build: ASCResponse<ASCBuild> = try await mappingASCErrors {
                try await client.get("/v1/builds/\(buildID)")
            }

            let state = build.data.attributes?.processingState
            switch state {
            case "VALID":
                logger.info("Build \(buildID) processing complete")
                return true
            case "INVALID", "FAILED":
                throw ShipItError.uploadFailed(
                    asset: buildID,
                    reason: "Apple could not process the build (state \(state ?? "")). Check the email Apple sent for details.")
            default:
                logger.debug("Build state: \(state ?? "unknown"); waiting \(delay)")
                try await Task.sleep(for: delay)
            }
        }

        logger.warning("Timed out waiting for build processing after \(limit)")
        return false
    }
}
#endif
