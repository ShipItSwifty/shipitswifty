import GoogleAuthKit
import GooglePlayKit

extension ShipItError {
    /// Translates a ``GoogleAuthKit/GoogleAPIError`` from the external Google Play package into
    /// the matching ``ShipItError`` case so CLI exit-code mapping and error suggestions keep
    /// working unchanged.
    ///
    /// Public because the CLI layer builds the Google Play client itself, in `CLIHelpers`, and
    /// needs to surface a bad service-account key as a `ShipItError` too.
    public init(google error: GoogleAPIError) {
        switch error {
        case .apiError(let statusCode, let body):
            self = .apiError(statusCode: statusCode, body: body)
        case .jwtGenerationFailed(let underlying):
            self = .jwtGenerationFailed(underlying: underlying)
        case .uploadFailed(let asset, let reason):
            self = .uploadFailed(asset: asset, reason: reason)
        case .invalidConfiguration(let reason):
            self = .invalidConfiguration(reason: reason)
        case .decodingFailed(let path, let type, let underlying):
            // `apiDecodingFailed` names App Store Connect, so an unexpected response shape maps onto
            // apiError with the detail preserved in the body.
            self = .apiError(
                statusCode: 0,
                body: "Could not decode \(type) from '\(path)': \(underlying.localizedDescription)"
            )
        @unknown default:
            self = .apiError(statusCode: 0, body: error.localizedDescription)
        }
    }

    /// Translates any failure of a Google Play or Google authentication call.
    init(googleFailure error: any Error) {
        switch error {
        case let api as GoogleAPIError:
            self.init(google: api)
        case let unconfirmed as GooglePlayCommitUnconfirmedError:
            self = .uploadFailed(
                asset: "version code \(unconfirmed.versionCode) of \(unconfirmed.packageName) on track '\(unconfirmed.track)'",
                reason: "commit outcome unknown (edit \(unconfirmed.editID)): \(unconfirmed.underlying.localizedDescription)"
            )
        case let unconfirmed as GooglePlayEditCommitUnconfirmedError:
            self = .uploadFailed(
                asset: "changes to \(unconfirmed.packageName)",
                reason: "commit outcome unknown (edit \(unconfirmed.editID)): \(unconfirmed.underlying.localizedDescription)"
            )
        case let unfinished as GooglePlayUnfinishedReleaseError:
            var reason = unfinished.localizedDescription
            if case .invalidConfiguration(let detail) = unfinished.googleAPIError { reason = detail }
            self = .unfinishedPlayRelease(track: unfinished.track, reason: reason)
        case let service as any GoogleServiceError:
            self.init(unrecognizedGoogleFailure: service)
        default:
            self = .apiError(statusCode: 0, body: error.localizedDescription)
        }
    }

    /// A failure type this version does not know: classified by its root, reported in its own words,
    /// which can say more than the root does.
    private init(unrecognizedGoogleFailure error: any GoogleServiceError) {
        let message = error.localizedDescription
        guard let root = error.googleAPIError else {
            self = .apiError(statusCode: 0, body: message)
            return
        }
        switch root {
        case .apiError(let statusCode, _):
            self = .apiError(statusCode: statusCode, body: message)
        case .jwtGenerationFailed:
            self = .jwtGenerationFailed(underlying: error)
        case .uploadFailed(let asset, _):
            self = .uploadFailed(asset: asset, reason: message)
        case .invalidConfiguration:
            self = .invalidConfiguration(reason: message)
        case .decodingFailed:
            self = .apiError(statusCode: 0, body: message)
        @unknown default:
            self = .apiError(statusCode: 0, body: message)
        }
    }
}

/// Runs `body`, translating every error it throws into the matching ``ShipItError``, so the rest of
/// ShipItKit and the CLI only ever see `ShipItError`. A `ShipItError` or `CancellationError` passes
/// through unchanged. Wrap the Google-calling portion of an action.
func mappingGoogleErrors<T>(_ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch let error as ShipItError {
        throw error
    } catch let error as CancellationError {
        throw error
    } catch {
        throw ShipItError(googleFailure: error)
    }
}
