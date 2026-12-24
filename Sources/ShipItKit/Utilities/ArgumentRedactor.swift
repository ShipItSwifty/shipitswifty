import Foundation
import MobileCore
import SwiftyShell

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
        let keys = [config.ascPrivateKeyData, config.googlePlayServiceAccountData]
            .compactMap { $0.flatMap { String(data: $0, encoding: .utf8) } }
        self.init(
            secrets: [
                config.codeSigningP12Password, config.vaultPassword, config.androidKeystorePassword,
                config.androidKeyPassword, config.slackWebhookUrl,
            ].compactMap { $0 } + keys)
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

    /// Masks everything ``sanitize(_:)`` does and every remaining URL.
    public func message(_ text: String) -> String {
        let masked = sanitize(text)
        return masked.replacingOccurrences(of: #"https?://[^\s"']+"#, with: Self.placeholder, options: .regularExpression)
    }

    /// Masks known secrets, URL credentials, webhook URLs, private keys, bearer tokens and `name=value` pairs with a
    /// sensitive name. Other URLs are kept so that an error still says what failed.
    public func sanitize(_ text: String) -> String {
        var masked = Self.redactURLUserInfo(redactKnownSecrets(text))
        for (pattern, template) in Self.textPatterns {
            masked = masked.replacingOccurrences(of: pattern, with: template, options: [.regularExpression, .caseInsensitive])
        }
        return masked
    }

    /// `value` with ``sanitize(_:)`` applied to every string in it.
    public func sanitize(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text): return .string(sanitize(text))
        case .array(let items): return .array(items.map { sanitize($0) })
        case .object(let fields): return .object(fields.mapValues { sanitize($0) })
        default: return value
        }
    }

    /// A description of `error` that is safe to print or store. A shell failure names the tool and how it ended,
    /// never the command line.
    public func describe(_ error: any Error) -> String {
        guard let shellError = error as? ShellError else { return sanitize(error.localizedDescription) }
        switch shellError {
        case .exitFailure(let command, let output):
            return "\(Self.tool(command.description)) exited with status \(output.exitCode)"
        case .timeout(let command, let duration, _):
            return "\(Self.tool(command.description)) timed out after \(duration)"
        case .canceled(let command, _):
            return "\(Self.tool(command.description)) was canceled"
        default:
            return "A shell command could not be run"
        }
    }

    private static func tool(_ commandLine: String) -> String {
        let first = commandLine.split(separator: " ").first.map(String.init) ?? "command"
        return (first as NSString).lastPathComponent
    }

    private static let textPatterns = [
        (#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(-----END [A-Z ]*PRIVATE KEY-----|$)"#, placeholder),
        (#"https://(hooks\.slack\.com|discord(app)?\.com/api/webhooks|[a-z0-9.-]*webhook\.office\.com)[^\s"']*"#, placeholder),
        (#"(bearer\s+)[a-z0-9._~+/=-]{8,}"#, "$1\(placeholder)"),
        (#"((password|passwd|secret|token|apikey|api[_-]key|private[_-]?key|credential)[a-z0-9_.-]*=)[^\s"'&]+"#, "$1\(placeholder)"),
    ]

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
        // `user:password@` in any URL, and a bare `token@` in a web URL.
        guard argument.contains("://"),
            let expression = try? NSRegularExpression(pattern: "(://)[^/\\s@]*:[^/\\s@]*@|(?<=https://)[^/\\s@]+@|(?<=http://)[^/\\s@]+@")
        else { return argument }
        let range = NSRange(argument.startIndex..., in: argument)
        return expression.stringByReplacingMatches(in: argument, range: range, withTemplate: "$1")
    }
}
