#if os(macOS)
import MobileCore
import Testing

@testable import ShipItCLI

@Suite("Validate metadata output")
struct ValidateMetadataOutputTests {
    private func issues(_ payload: JSONValue) -> [JSONValue] {
        payload.objectValue?["issues"]?.arrayValue ?? []
    }

    private func severities(_ payload: JSONValue) -> [String?] {
        issues(payload).map { $0.objectValue?["severity"]?.stringValue }
    }

    @Test("failure with only warnings lists the warnings and failOnWarnings")
    func failureWithOnlyWarnings() {
        let payload = validateMetadataPayload(
            violations: [], warnings: ["[en-US] release_notes.txt is empty"], failOnWarnings: true)

        #expect(severities(payload) == ["warning"])
        #expect(issues(payload).first?.objectValue?["code"] == .string("METADATA_WARNING"))
        #expect(payload.objectValue?["failOnWarnings"] == .bool(true))
        #expect(payload.objectValue?["mode"] == .string("metadata"))
    }

    @Test("failure with both lists violations before warnings")
    func failureWithBoth() {
        let payload = validateMetadataPayload(
            violations: ["[en-US] Promotional text exceeds 170 characters (171)"],
            warnings: ["[en-US] release_notes.txt is empty"],
            failOnWarnings: true)

        #expect(severities(payload) == ["error", "warning"])
        #expect(issues(payload).first?.objectValue?["code"] == .string("METADATA_VIOLATION"))
    }

    @Test("success with warnings keeps the warnings")
    func successWithWarnings() {
        let payload = validateMetadataPayload(
            violations: [], warnings: ["[en-US] release_notes.txt is empty"], failOnWarnings: false)

        #expect(severities(payload) == ["warning"])
        #expect(payload.objectValue?["failOnWarnings"] == .bool(false))
    }
}
#endif
