#if os(macOS)
import Foundation
import Logging

/// Validates App Store metadata against App Store guidelines before submission.
///
/// Checks the length of every store text field, reports unreadable files and missing locale
/// directories as violations, and reports empty release notes and name wording advisories as
/// warnings. Set `failOnWarnings` to fail on warnings as well.
///
/// ## Usage
/// ```swift
/// let result = try await PrecheckAction().run(
///     with: .init(directory: "./metadata"),
///     context: context
/// )
/// if result.violations.isEmpty {
///     print("All checks passed!")
/// }
/// ```
public struct PrecheckAction: Action {
    public static let name = "precheck"
    public static let description = "Validate metadata against App Store guidelines before submission"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", PrecheckAction.self)

    /// Maximum lengths for App Store metadata fields.
    private enum FieldLimits {
        static let name = 30
        static let subtitle = 30
        static let description = 4000
        static let keywords = 100
        static let promotionalText = 170
        static let whatsNew = 4000
    }

    /// Creates a `PrecheckAction`.
    public init() {}

    /// Configuration for the precheck action.
    public struct Options: Codable, Sendable {
        /// Local directory containing metadata files.
        public var directory: String?

        /// Whether to fail on warnings (default: only fail on errors).
        public var failOnWarnings: Bool?

        /// Creates `Options` for the precheck action.
        public init(directory: String? = nil, failOnWarnings: Bool? = nil) {
            self.directory = directory
            self.failOnWarnings = failOnWarnings
        }
    }

    /// Result of a precheck run.
    public struct Result: Codable, Sendable {
        /// Validation violations found.
        public let violations: [String]

        /// Warnings (non-fatal issues).
        public let warnings: [String]

        /// Whether the metadata passed all checks.
        public var passed: Bool { violations.isEmpty }

        /// Creates a `Result`.
        public init(violations: [String] = [], warnings: [String] = []) {
            self.violations = violations
            self.warnings = warnings
        }
    }

    public func run(with options: Options, context: ActionContext) async throws -> Result {
        let directory = options.directory ?? context.config.metadataDirectory
        let failOnWarnings = options.failOnWarnings ?? false

        logger.info("Precheck: validating metadata in '\(directory)'")

        let snapshot = try MetadataDirectorySnapshot.read(directory: directory)

        var violations: [String] = []
        var warnings: [String] = []

        if snapshot.locales.isEmpty {
            violations.append("No locale directories found in '\(directory)'")
        }

        for localeSnapshot in snapshot.locales {
            let locale = localeSnapshot.locale

            for field in MetadataField.allCases {
                let state = localeSnapshot.state(of: field)
                switch state {
                case .absent:
                    continue
                case .unreadable(let reason):
                    violations.append("[\(locale)] \(reason)")
                case .empty:
                    if field == .releaseNotes {
                        warnings.append("[\(locale)] release_notes.txt is empty")
                    }
                case .value(let text):
                    let limit = Self.limit(for: field)
                    if text.count > limit {
                        violations.append(
                            "[\(locale)] \(Self.overLimitLabel(for: field)) \(Self.overLimitVerb(for: field)) \(limit) characters (\(text.count))"
                        )
                    }
                    if let reason = MetadataAction.unfilledVariables(in: text) {
                        violations.append("[\(locale)] \(field.fileName) \(reason)")
                    }
                    if field == .name {
                        warnings.append(contentsOf: Self.advisoryWarnings(forName: text, locale: locale))
                    }
                }
            }
        }

        if !violations.isEmpty || (failOnWarnings && !warnings.isEmpty) {
            logger.warning(
                "Precheck failed: \(violations.count) violation(s), \(warnings.count) warning(s), failOnWarnings=\(failOnWarnings)"
            )
            throw ShipItError.precheckFailed(violations: violations, warnings: warnings)
        }

        if !warnings.isEmpty {
            logger.warning("Precheck warnings: \(warnings.joined(separator: "; "))")
        }

        logger.info("Precheck passed for \(snapshot.locales.count) locale(s)")
        return Result(violations: violations, warnings: warnings)
    }

    // MARK: - Helpers

    private static func limit(for field: MetadataField) -> Int {
        switch field {
        case .name: return FieldLimits.name
        case .subtitle: return FieldLimits.subtitle
        case .description: return FieldLimits.description
        case .keywords: return FieldLimits.keywords
        case .releaseNotes: return FieldLimits.whatsNew
        case .promotionalText: return FieldLimits.promotionalText
        }
    }

    private static func overLimitLabel(for field: MetadataField) -> String {
        switch field {
        case .name: return "App name"
        case .subtitle: return "Subtitle"
        case .description: return "Description"
        case .keywords: return "Keywords"
        case .releaseNotes: return "What's New"
        case .promotionalText: return "Promotional text"
        }
    }

    private static func overLimitVerb(for field: MetadataField) -> String {
        field == .keywords ? "exceed" : "exceeds"
    }

    /// Wording advisories for the app name, matched on word boundaries so "Freedom" does not match "free".
    private static func advisoryWarnings(forName name: String, locale: String) -> [String] {
        let advisoryTerms = ["free", "best", "#1", "most popular", "top rated"]
        var warnings: [String] = []
        for term in advisoryTerms {
            let pattern = "(?<![\\p{L}\\p{N}_])" + NSRegularExpression.escapedPattern(for: term) + "(?![\\p{L}\\p{N}_])"
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let range = NSRange(name.startIndex..., in: name)
            if expression.firstMatch(in: name, options: [], range: range) != nil {
                warnings.append("[\(locale)] name contains potentially forbidden word: '\(term)'")
            }
        }
        return warnings
    }
}
#endif
