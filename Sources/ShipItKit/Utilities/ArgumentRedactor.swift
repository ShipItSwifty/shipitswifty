import Foundation

/// Masks secret values in a recorded copy of a command's arguments.
///
/// Only the copy written to evidence is redacted; the arguments a command actually runs with are never
/// changed. `redact(_:)` returns the same number of arguments in the same order and replaces only the
/// sensitive values with ``placeholder``.
public struct ArgumentRedactor: Sendable {
    /// What replaces a redacted value.
    public static let placeholder = "[REDACTED]"

    private static let minimumSecretLength = 4

    private static let sensitiveNames = [
        "password", "passwd", "secret", "token", "apikey", "api_key", "api-key", "privatekey", "private_key", "private-key",
        "credential",
    ]

    private static let sensitiveFlags = ["-authenticationkeyid", "-authenticationkeyissuerid"]

    private let secrets: [String]

    /// - Parameter secrets: Known secret values. Values shorter than four characters are ignored.
    public init(secrets: [String] = []) {
        self.secrets = Array(Set(secrets.filter { $0.count >= Self.minimumSecretLength }))
            .sorted { $0.count > $1.count }
    }

    /// Collects the secret values a resolved configuration holds.
    public init(config: ResolvedConfig) {
        self.init(
            secrets: [
                config.codeSigningP12Password, config.vaultPassword, config.androidKeystorePassword,
                config.androidKeyPassword, config.slackWebhookUrl,
            ].compactMap { $0 })
    }

    /// Returns `arguments` with sensitive values replaced, preserving count and order.
    public func redact(_ arguments: [String]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(arguments.count)
        var maskNext = false
        for argument in arguments {
            if maskNext, !argument.hasPrefix("-") {
                result.append(Self.placeholder)
                maskNext = false
                continue
            }
            maskNext = false
            var value = redactKnownSecrets(argument)
            value = Self.redactURLUserInfo(value)
            if let equals = value.firstIndex(of: "="), Self.isSensitiveName(String(value[..<equals])) {
                value = String(value[...equals]) + Self.placeholder
            } else if value.hasPrefix("-"), Self.isSensitiveFlag(value) {
                maskNext = true
            }
            result.append(value)
        }
        return result
    }

    private func redactKnownSecrets(_ argument: String) -> String {
        secrets.reduce(argument) { $0.replacingOccurrences(of: $1, with: Self.placeholder) }
    }

    private static func isSensitiveName(_ name: String) -> Bool {
        guard !name.contains("/") else { return false }
        let lowered = name.lowercased()
        return sensitiveNames.contains { lowered.contains($0) }
    }

    private static func isSensitiveFlag(_ argument: String) -> Bool {
        guard !argument.contains("=") else { return false }
        let name = argument.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? argument
        let lowered = name.lowercased()
        return sensitiveFlags.contains(lowered) || sensitiveNames.contains { lowered.contains($0) }
    }

    private static func redactURLUserInfo(_ argument: String) -> String {
        guard argument.contains("://"),
            let expression = try? NSRegularExpression(pattern: "(://)[^/\\s@]*:[^/\\s@]*@")
        else { return argument }
        let range = NSRange(argument.startIndex..., in: argument)
        return expression.stringByReplacingMatches(in: argument, range: range, withTemplate: "$1")
    }
}
