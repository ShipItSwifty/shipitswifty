import Foundation
import MobileCore

/// Resolves reserved workflow interpolation tokens inside step `options` and `when`
/// values at run time.
///
/// Unlike composite-action `{{param.NAME}}` substitution (see ``CompositeAction``), these
/// tokens are produced by the workflow itself as it runs — chiefly the marketing version
/// and build number emitted by a `version` step — and fed into later steps. This lets a
/// release workflow tag with the freshly-bumped version without external glue:
///
/// ```yaml
/// - action: version
///   options: { bump: patch }
/// - action: git
///   when: "{{version_changed}}"
///   options: { operation: tag, tagName: "v{{version}}" }
/// ```
///
/// Recognized tokens:
/// - `{{version}}` — the marketing version (e.g. `1.2.3`).
/// - `{{build_number}}` — the build number (e.g. `42`).
/// - `{{version_changed}}` — `true`/`false`: whether any step so far changed the marketing version.
///
/// Resolution is scoped to **top-level workflow steps**; validation rejects these tokens inside a
/// custom action. A step that still holds a reserved token when it is about to run fails. Tokens are
/// recognized by an allowlist of names; any other `{{…}}` reference (including composite `{{param.X}}`) is
/// left untouched so it can be handled by its own mechanism or surface downstream.
struct WorkflowTokenResolver: Sendable {
    /// Reserved token names this resolver substitutes.
    static let reservedTokens: Set<String> = [
        "version", "build_number", "version_changed", "run_id", "coverage_path", "test_result_bundle", "test_output_directory",
        "test_report_path",
    ]

    /// Current token values, keyed by token name.
    private var values: [String: String]

    /// Creates a resolver with optional seed values (e.g. from the versioning source).
    init(values: [String: String] = [:]) {
        self.values = values
    }

    /// Reserved tokens anywhere in `value` that have no value yet.
    func unresolvedReferences(in value: JSONValue?) -> Set<String> {
        switch value {
        case .string(let string):
            var out: Set<String> = []
            forEachToken(in: string) { name in
                if Self.reservedTokens.contains(name), values[name] == nil {
                    out.insert(name)
                }
            }
            return out
        case .array(let items): return items.reduce(into: []) { $0.formUnion(unresolvedReferences(in: $1)) }
        case .object(let fields): return fields.values.reduce(into: []) { $0.formUnion(unresolvedReferences(in: $1)) }
        case .null, .bool, .int, .double, nil: return []
        }
    }

    /// Fails when `options` still hold a reserved token, which the action would take as literal text.
    func requireResolved(_ options: JSONValue?, step: String) throws {
        let missing = unresolvedReferences(in: options).sorted().map { "{{\($0)}}" }
        guard missing.isEmpty else {
            throw ShipItError.invalidConfiguration(
                reason: "Step \(step) uses \(missing.joined(separator: ", ")), which has no value. "
                    + "Add the step that provides it earlier in the workflow, or check that versioning.source can be read.")
        }
    }

    /// Forgets the version values after a step that may have changed the version failed.
    mutating func invalidateVersion() {
        for name in ["version", "build_number", "version_changed"] { values[name] = nil }
    }

    /// Updates the token map from a completed step's result envelope.
    ///
    /// Captures `version`, `buildNumber`, and `versionChanged` from a `version` step's
    /// payload (encoded camelCase by `runJSON`), including steps nested in a custom action.
    mutating func update(from envelope: ActionResultEnvelope) {
        guard case .object(let payload)? = envelope.payload else { return }
        if payload["composite"] != nil, let steps = payload["steps"]?.arrayValue {
            for step in steps {
                guard let step = step.objectValue, let action = step["action"]?.stringValue else { continue }
                update(
                    from: ActionResultEnvelope(
                        action: action, status: step["status"]?.stringValue ?? "success", payload: step["payload"]))
            }
            return
        }
        if envelope.action == SwiftTestAction.name || envelope.action == TestAction.name {
            if let path = payload["coveragePath"].flatMap(Self.scalarString) { values["coverage_path"] = path }
            if let path = payload["resultBundlePath"].flatMap(Self.scalarString) { values["test_result_bundle"] = path }
            if let path = payload["outputDirectory"].flatMap(Self.scalarString) {
                values["test_output_directory"] = path
                values["test_report_path"] = URL(fileURLWithPath: path).appendingPathComponent("report.json").path
            }
        }
        guard envelope.action == VersionAction.name else { return }
        if let v = payload["version"].flatMap(Self.scalarString) { values["version"] = v }
        if let b = payload["buildNumber"].flatMap(Self.scalarString) { values["build_number"] = b }
        // A build bump after a marketing bump must not hide that the version changed.
        if values["version_changed"] != "true", let c = payload["versionChanged"].flatMap(Self.scalarString) {
            values["version_changed"] = c
        }
    }

    mutating func setRunID(_ id: String) { values["run_id"] = id }

    // MARK: - Substitution

    /// Recursively walks `value`, replacing reserved tokens in string leaves.
    func substitute(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let s):
            return .string(substitute(in: s))
        case .array(let items):
            return .array(items.map { substitute($0) })
        case .object(let dict):
            var out: [String: JSONValue] = [:]
            for (k, v) in dict { out[k] = substitute(v) }
            return .object(out)
        case .null, .bool, .int, .double:
            return value
        }
    }

    /// Replaces reserved `{{token}}` references within a single string. Unknown or
    /// not-yet-resolved tokens are left literal; ``requireResolved(_:step:)`` rejects the latter.
    func substitute(in input: String) -> String {
        var result = ""
        var cursor = input.startIndex
        while cursor < input.endIndex {
            guard let openRange = input.range(of: "{{", range: cursor..<input.endIndex) else {
                result.append(contentsOf: input[cursor..<input.endIndex])
                break
            }
            result.append(contentsOf: input[cursor..<openRange.lowerBound])

            guard let closeRange = input.range(of: "}}", range: openRange.upperBound..<input.endIndex) else {
                // Unterminated — leave the rest as-is.
                result.append(contentsOf: input[openRange.lowerBound..<input.endIndex])
                break
            }

            let name = String(input[openRange.upperBound..<closeRange.lowerBound])
                .trimmingCharacters(in: .whitespaces)

            if let value = values[name] {
                result.append(value)
            } else {
                // Preserve the literal reference (unknown name or not yet resolved).
                result.append(contentsOf: input[openRange.lowerBound..<closeRange.upperBound])
            }
            cursor = closeRange.upperBound
        }
        return result
    }

    // MARK: - Conditions

    static func validCondition(_ condition: String, allowPending: Bool) -> Bool {
        let value = condition.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["true", "false", "1", "0", "yes", "no"].contains(value.lowercased())
            || (allowPending && value == "{{version_changed}}")
    }

    static func isTruthy(_ value: String) -> Bool {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes": return true
        default: return false
        }
    }

    // MARK: - Helpers

    private func forEachToken(in input: String, _ body: (String) -> Void) {
        var cursor = input.startIndex
        while let open = input.range(of: "{{", range: cursor..<input.endIndex) {
            guard let close = input.range(of: "}}", range: open.upperBound..<input.endIndex) else { break }
            let name = String(input[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
            body(name)
            cursor = close.upperBound
        }
    }

    private static func scalarString(_ value: JSONValue) -> String? {
        switch value {
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .null, .array, .object: return nil
        }
    }
}
