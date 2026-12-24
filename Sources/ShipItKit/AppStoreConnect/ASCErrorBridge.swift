import AppStoreConnectKit
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension ShipItError {
    /// Translates an error from the external App Store Connect package into the matching
    /// ``ShipItError`` case, so CLI exit codes and error suggestions follow from what went wrong.
    ///
    /// An error wrapped around an ``AppStoreConnectKit/ASCError`` picks the case by its cause and
    /// keeps its own message, which can name the failed step and what was already completed. One
    /// without such a cause, or with a cause added in a later release of the package, becomes
    /// ``apiError(statusCode:body:)`` with status `0`.
    ///
    /// A build that was uploaded but not found afterwards is always ``uploadFailed(asset:reason:)``: its cause only
    /// says why the lookup failed, and must not make a second upload look safe.
    init(asc error: any AppStoreConnectError) {
        let message = error.localizedDescription
        if let uploaded = error as? ASCUploadedBuildError {
            self = .uploadFailed(asset: "build \(uploaded.version) (\(uploaded.buildNumber))", reason: message)
            return
        }
        let isWrapped = !(error is ASCError)
        switch error.ascError {
        case .apiError(let statusCode, let body):
            self = .apiError(statusCode: statusCode, body: isWrapped ? message : body)
        case .decodingFailed(let path, let type, let underlying):
            self = .apiDecodingFailed(path: path, type: type, underlying: isWrapped ? error : underlying)
        case .jwtGenerationFailed(let underlying):
            self = .jwtGenerationFailed(underlying: isWrapped ? error : underlying)
        case .uploadFailed(let asset, let reason):
            self = .uploadFailed(asset: asset, reason: isWrapped ? message : reason)
        case .invalidConfiguration(let reason):
            self = .invalidConfiguration(reason: isWrapped ? message : reason)
        case nil:
            self = .apiError(statusCode: 0, body: message)
        @unknown default:
            self = .apiError(statusCode: 0, body: message)
        }
    }
}

/// Runs `body`, translating whatever it throws into a ``ShipItError``. Wrap the App Store
/// Connect–calling portion of an action so the rest of ShipItKit and the CLI only ever see
/// `ShipItError`.
///
/// A ``ShipItError`` thrown inside, and cancellation, pass through unchanged. An error the package
/// does not define, such as a transport failure, becomes ``ShipItError/apiError(statusCode:body:)``
/// with status `0`.
func mappingASCErrors<T>(_ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch let error as ShipItError {
        throw error
    } catch let error as CancellationError {
        throw error
    } catch let error as URLError where error.code == .cancelled {
        throw error
    } catch let error as any AppStoreConnectError {
        throw ShipItError(asc: error)
    } catch {
        throw ShipItError.apiError(statusCode: 0, body: error.localizedDescription)
    }
}
