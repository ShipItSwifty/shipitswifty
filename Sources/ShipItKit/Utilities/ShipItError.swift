import Foundation

/// Top-level error type for all ShipItSwifty failures.
///
/// Every `Action` either throws `ShipItError` directly or wraps a domain-specific
/// error inside one of its cases. The CLI maps each case to a documented exit code (§7.2).
///
/// ## Exit Codes
/// - Build/Test/Archive/Lint (10–13)
/// - Code Signing (20)
/// - API / Upload (30)
/// - Screenshots (40)
/// - Metadata / Precheck / Archive Validation (50)
/// - Configuration / General (2)
public enum ShipItError: Error, Sendable {

    // MARK: - Build / Test / Archive / Lint (exit 10–13)

    /// `xcodebuild` exited with a non-zero code.
    case buildFailed(exitCode: Int, log: String)

    /// Test run exited non-zero or reported test failures.
    case testFailed(exitCode: Int, failureCount: Int, log: String)

    /// Archive or IPA export step failed.
    case archiveFailed(exitCode: Int, log: String)

    /// A lint or formatting check (`lint`, `swift-format`, `swiftlint`) reported violations or could not run.
    case lintFailed(exitCode: Int, log: String)

    // MARK: - Code Signing (exit 20)

    /// A required certificate or provisioning profile was not found.
    case signingResourceNotFound(description: String)

    /// Keychain operation failed.
    case keychainError(underlying: any Error)

    // MARK: - API / Upload (exit 30)

    /// A service API (App Store Connect, Google, GitHub) returned an unexpected HTTP status. A status
    /// of zero means no HTTP answer.
    case apiError(statusCode: Int, body: String)

    /// App Store Connect returned a response that could not be decoded.
    case apiDecodingFailed(path: String, type: String, underlying: any Error)

    /// JWT generation failed (bad key, missing fields, etc.).
    case jwtGenerationFailed(underlying: any Error)

    /// Asset upload to App Store Connect failed.
    case uploadFailed(asset: String, reason: String)

    // MARK: - Screenshots (exit 40)

    /// Simulator launch or screenshot capture failed.
    case screenshotCaptureFailed(device: String, locale: String, reason: String)

    // MARK: - Metadata / Precheck (exit 50)

    /// Metadata failed validation: `violations` are blocking, `warnings` are advisories that
    /// fail the run only when warnings are treated as failures.
    case precheckFailed(violations: [String], warnings: [String])

    /// Archive, IPA, or app bundle failed readiness validation for App Store upload.
    case validateArchiveFailed(issues: [String])

    // MARK: - Configuration / General (exit 2)

    /// Shipfile is missing, unreadable, or contains invalid YAML.
    case invalidConfiguration(reason: String)

    /// A Google Play upload stopped because `track` has a release that is not completed. Nothing was
    /// uploaded.
    case unfinishedPlayRelease(track: String, reason: String)

    /// An action name collision was detected during plugin registration.
    case duplicateAction(name: String)

    /// A required tool (e.g. `xcodebuild`, `xcrun`) was not found on `PATH`.
    case missingTool(name: String)
}

extension ShipItError {
    /// Work that `--dry-run` must never do was about to start.
    public static func dryRunRefused(_ operation: String) -> ShipItError {
        .invalidConfiguration(reason: "Refusing to \(operation) in a dry run. This command has no preview for this operation.")
    }
}

extension ShipItError: LocalizedError {
    /// A human-readable description of the error.
    public var errorDescription: String? {
        switch self {
        case .buildFailed(let exitCode, let log):
            return "Build failed with exit code \(exitCode).\n\(log)"
        case .testFailed(let exitCode, let failureCount, let log):
            return "Tests failed with \(failureCount) failure(s) (exit code \(exitCode)).\n\(log)"
        case .archiveFailed(let exitCode, let log):
            return "Archive failed with exit code \(exitCode).\n\(log)"
        case .lintFailed(let exitCode, let log):
            return "Lint failed with exit code \(exitCode).\n\(log)"
        case .signingResourceNotFound(let description):
            return "Signing resource not found: \(description)"
        case .keychainError(let underlying):
            return "Keychain error: \(underlying.localizedDescription)"
        case .apiError(let statusCode, let body):
            return "API error (\(statusCode)): \(body)"
        case .apiDecodingFailed(let path, let type, let underlying):
            return "App Store Connect response decoding failed for \(path) as \(type): \(underlying.localizedDescription)"
        case .jwtGenerationFailed(let underlying):
            return "JWT generation failed: \(underlying.localizedDescription)"
        case .uploadFailed(let asset, let reason):
            return "Upload failed for \(asset): \(reason)"
        case .screenshotCaptureFailed(let device, let locale, let reason):
            return "Screenshot capture failed on \(device) (\(locale)): \(reason)"
        case .precheckFailed(let violations, let warnings):
            if violations.isEmpty {
                return "Precheck failed on warnings (--fail-on-warnings):\n" + warnings.joined(separator: "\n")
            }
            return "Precheck failed with violations:\n" + violations.joined(separator: "\n")
        case .validateArchiveFailed(let issues):
            return "Archive validation failed:\n" + issues.joined(separator: "\n")
        case .invalidConfiguration(let reason), .unfinishedPlayRelease(_, let reason):
            return "Invalid configuration: \(reason)"
        case .duplicateAction(let name):
            return "Duplicate action registered: \(name)"
        case .missingTool(let name):
            return "Required tool not found: \(name)"
        }
    }

    /// The CLI exit code corresponding to this error.
    public var exitCode: Int32 {
        switch self {
        case .buildFailed: return 10
        case .testFailed: return 11
        case .archiveFailed: return 12
        case .lintFailed: return 13
        case .signingResourceNotFound, .keychainError: return 20
        case .apiError, .apiDecodingFailed, .jwtGenerationFailed, .uploadFailed: return 30
        case .screenshotCaptureFailed: return 40
        case .precheckFailed: return 50
        case .validateArchiveFailed: return 50
        case .invalidConfiguration, .unfinishedPlayRelease, .duplicateAction, .missingTool: return 2
        }
    }
}

extension ShipItError {
    public var diagnosticCode: String {
        switch self {
        case .buildFailed: return "BUILD_FAILED"
        case .testFailed: return "TEST_FAILED"
        case .archiveFailed: return "ARCHIVE_FAILED"
        case .lintFailed: return "LINT_FAILED"
        case .signingResourceNotFound: return "SIGNING_RESOURCE_NOT_FOUND"
        case .keychainError: return "KEYCHAIN_ERROR"
        case .apiError: return "API_ERROR"
        case .apiDecodingFailed: return "API_DECODING_FAILED"
        case .jwtGenerationFailed: return "JWT_GENERATION_FAILED"
        case .uploadFailed: return "UPLOAD_FAILED"
        case .screenshotCaptureFailed: return "SCREENSHOT_CAPTURE_FAILED"
        case .precheckFailed: return "PRECHECK_FAILED"
        case .validateArchiveFailed: return "VALIDATE_ARCHIVE_FAILED"
        case .invalidConfiguration: return "INVALID_CONFIGURATION"
        case .unfinishedPlayRelease: return "UNFINISHED_PLAY_RELEASE"
        case .duplicateAction: return "DUPLICATE_ACTION"
        case .missingTool: return "MISSING_TOOL"
        }
    }
}

extension ShipItError {
    /// What a caller can safely do after this failure.
    ///
    /// - `fix_then_retry`: the failed operation published nothing. Fix the cause and run again. Earlier steps, or earlier
    ///   parts of a multi-part push, may already have been applied.
    /// - `verify_remote_state_first`: a remote service may already have applied the change. Check it before retrying.
    public var retryPolicy: String {
        switch self {
        case .apiError, .apiDecodingFailed, .uploadFailed: return "verify_remote_state_first"
        case .buildFailed, .testFailed, .archiveFailed, .lintFailed, .signingResourceNotFound, .keychainError, .jwtGenerationFailed,
            .screenshotCaptureFailed, .precheckFailed, .validateArchiveFailed, .invalidConfiguration, .unfinishedPlayRelease,
            .duplicateAction, .missingTool:
            return "fix_then_retry"
        }
    }
}
