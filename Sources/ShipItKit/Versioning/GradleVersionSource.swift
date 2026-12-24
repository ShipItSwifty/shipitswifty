import Foundation
import Logging

/// Reads and writes `versionName` and `versionCode` directly from a Gradle build file
/// (`build.gradle.kts` or `build.gradle`).
///
/// This backend is selected when `versioning.source` is `gradle` in the Shipfile.
/// It supports both Kotlin DSL (`versionName = "1.2.3"`) and Groovy DSL
/// (`versionName "1.2.3"` or `versionName = "1.2.3"`).
///
/// ## Supported patterns
/// ```kotlin
/// // Kotlin DSL (build.gradle.kts)
/// versionCode = 42
/// versionName = "1.2.3"
/// ```
/// ```groovy
/// // Groovy DSL (build.gradle)
/// versionCode 42
/// versionName "1.2.3"
/// ```
///
/// Only the literal is replaced; the rest of the line, comments included, stays as it is. The
/// first line that sets a key must set it to a literal. A missing key, or a value that comes from
/// a variable, a version catalog or an expression, throws instead of being overwritten.
struct GradleVersionSource: VersionFileSource {
    private let context: ActionContext
    private let logger = Logger.forType(subsystem: "ShipItSwifty", GradleVersionSource.self)

    init(context: ActionContext) {
        self.context = context
    }

    /// Path to the Gradle build file. Falls back to `app/build.gradle.kts` when
    /// `versioning.spec_path` is unset. Also tries `app/build.gradle` as a fallback.
    func filePath() throws -> String {
        if let explicit = context.config.versioningSpecPath {
            guard FileManager.default.fileExists(atPath: explicit) else {
                throw ShipItError.invalidConfiguration(
                    reason: "Gradle build file not found at '\(explicit)'. "
                        + "Check versioning.spec_path in Shipfile.yml."
                )
            }
            return explicit
        }

        let candidates = [
            "app/build.gradle.kts",
            "app/build.gradle",
        ]
        for candidate in candidates {
            if FileManager.default.fileExists(atPath: candidate) {
                return candidate
            }
        }
        throw ShipItError.invalidConfiguration(
            reason: "Could not find Gradle build file. Tried: \(candidates.joined(separator: ", ")). "
                + "Set versioning.spec_path in Shipfile.yml to specify the file."
        )
    }

    // MARK: - Read

    func readVersion() throws -> String {
        try read(.versionName)
    }

    func readBuildNumber() throws -> String {
        try read(.versionCode)
    }

    // MARK: - Write

    func writeVersion(_ version: String) throws {
        guard version.range(of: #"^[^"'\\$\r\n]+$"#, options: .regularExpression) != nil else {
            throw ShipItError.invalidConfiguration(
                reason: "'\(version)' cannot be written as a Gradle versionName. Remove quotes, backslashes, '$' and line breaks.")
        }
        try write(.versionName, value: version)
    }

    func writeBuildNumber(_ build: String) throws {
        guard !build.isEmpty, build.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw ShipItError.invalidConfiguration(reason: "Android versionCode must be a whole number, got '\(build)'.")
        }
        try write(.versionCode, value: build)
    }

    // MARK: - Private

    private enum Key: String {
        case versionName, versionCode

        /// Three groups: everything before the literal, the literal, and everything after it.
        var literalPattern: String {
            let literal = self == .versionCode ? #"()(\d+)()"# : #"(["'])([^"'\\$]+)(\2)"#
            return #"^(\s*"# + rawValue + #"(?:\s*=\s*|\s+|\s*\(\s*))"# + literal
                + #"(\s*\)?\s*;?\s*(?://.*|/\*.*\*/\s*)?)$"#
        }

        /// A line that sets this key, whatever the value. `versionNameSuffix` does not set `versionName`.
        var assignmentPattern: String { #"^\s*"# + rawValue + #"(?:\s*=(?!=)|\s*\(|\s+[^\s=])"# }
    }

    /// The first line that sets `key`, split around its literal value.
    private func locate(
        _ key: Key, in text: VersionFileText, path: String
    ) throws -> (index: Int, before: String, value: String, after: String) {
        guard
            let index = text.lines.firstIndex(where: {
                $0.range(of: key.assignmentPattern, options: .regularExpression) != nil
            })
        else {
            throw ShipItError.invalidConfiguration(
                reason: "Could not find '\(key.rawValue)' in '\(path)'. "
                    + "Ensure \(key.rawValue) is set directly in the defaultConfig block."
            )
        }
        let line = text.lines[index]
        let expression = try NSRegularExpression(pattern: key.literalPattern)
        guard let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else {
            throw ShipItError.invalidConfiguration(
                reason: "'\(key.rawValue)' at \(path):\(index + 1) is not a literal value, so ShipIt cannot read or change it: "
                    + "'\(line.trimmingCharacters(in: .whitespaces))'. Set a literal there, or point versioning.source and "
                    + "versioning.spec_path at the file that holds the value."
            )
        }
        let groups = (1...5).map { group in
            Range(match.range(at: group), in: line).map { String(line[$0]) } ?? ""
        }
        return (index, groups[0] + groups[1], groups[2], groups[3] + groups[4])
    }

    private func read(_ key: Key) throws -> String {
        let path = try filePath()
        return try locate(key, in: VersionFileText(contentsOfFile: path), path: path).value
    }

    private func write(_ key: Key, value: String) throws {
        let path = try filePath()
        var text = try VersionFileText(contentsOfFile: path)
        let target = try locate(key, in: text, path: path)
        text.lines[target.index] = target.before + value + target.after
        try text.write(toFile: path)
        logger.info("Set \(key.rawValue) to '\(value)' in '\(path)'")
    }
}
