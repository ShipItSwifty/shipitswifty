#if os(macOS)
import Foundation
import MobileCore
import SwiftyShell
import Testing
import TestCommons

@testable import ShipItKit

@Suite("PrecheckAction")
struct PrecheckActionTests {
    private func makeContext() -> ActionContext {
        ActionContext.mock(executor: MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) })
    }

    private func write(_ text: String, _ name: String, in scratch: TemporaryDirectory) throws {
        _ = try scratch.write(Data(text.utf8), named: name)
    }

    private func capturePrecheckError(
        _ options: PrecheckAction.Options
    ) async throws -> (violations: [String], warnings: [String]) {
        do {
            _ = try await PrecheckAction().run(with: options, context: makeContext())
        } catch ShipItError.precheckFailed(let violations, let warnings) {
            return (violations, warnings)
        }
        Issue.record("Expected precheckFailed")
        return ([], [])
    }

    @Test("promotional text at 170 characters passes and 171 fails")
    func promotionalTextBoundary() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write(String(repeating: "a", count: 170), "en-US/promotional_text.txt", in: scratch)

        let result = try await PrecheckAction().run(
            with: .init(directory: scratch.url.path), context: makeContext())
        #expect(result.violations.isEmpty)

        try write(String(repeating: "a", count: 171), "en-US/promotional_text.txt", in: scratch)
        let failure = try await capturePrecheckError(.init(directory: scratch.url.path))
        #expect(failure.violations == ["[en-US] Promotional text exceeds 170 characters (171)"])
    }

    @Test("empty release notes pass with a warning and fail with failOnWarnings")
    func emptyNotesWarning() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write("", "en-US/release_notes.txt", in: scratch)

        let result = try await PrecheckAction().run(
            with: .init(directory: scratch.url.path), context: makeContext())
        #expect(result.warnings == ["[en-US] release_notes.txt is empty"])

        let failure = try await capturePrecheckError(.init(directory: scratch.url.path, failOnWarnings: true))
        #expect(failure.violations.isEmpty)
        #expect(failure.warnings == ["[en-US] release_notes.txt is empty"])
        #expect(ShipItError.precheckFailed(violations: [], warnings: failure.warnings).exitCode == 50)
    }

    @Test("invalid UTF-8 is a violation")
    func invalidUTF8Violation() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        _ = try scratch.write(Data([0xFF, 0xFE]), named: "en-US/description.txt")

        let failure = try await capturePrecheckError(.init(directory: scratch.url.path))

        #expect(failure.violations == ["[en-US] description.txt is not valid UTF-8"])
    }

    @Test("an unfilled variable is a violation, as push refuses it")
    func unfilledVariable() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write("Now with ${FEATURE}, for $5 {off}", "en-US/description.txt", in: scratch)

        let failure = try await capturePrecheckError(.init(directory: scratch.url.path))

        #expect(failure.violations.count == 1)
        #expect(failure.violations.first?.contains("description.txt") == true)
        #expect(failure.violations.first?.contains("FEATURE") == true)
    }

    @Test("a directory with no locales is a violation")
    func noLocalesViolation() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }

        let failure = try await capturePrecheckError(.init(directory: scratch.url.path))

        #expect(failure.violations.count == 1)
        #expect(failure.violations.first?.hasPrefix("No locale directories found") == true)
    }

    @Test("wording advisories match whole words only and are warnings")
    func wordingAdvisories() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write("Freedom", "en-US/name.txt", in: scratch)
        try write("Free Game", "fr-FR/name.txt", in: scratch)

        let result = try await PrecheckAction().run(
            with: .init(directory: scratch.url.path), context: makeContext())

        #expect(result.violations.isEmpty)
        #expect(result.warnings == ["[fr-FR] name contains potentially forbidden word: 'free'"])
    }

    @Test("output order is locales sorted then fields in declared order")
    func stableOrder() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        for locale in ["fr-FR", "en-US"] {
            try write(String(repeating: "a", count: 31), "\(locale)/name.txt", in: scratch)
            try write(String(repeating: "a", count: 31), "\(locale)/subtitle.txt", in: scratch)
            try write(String(repeating: "a", count: 171), "\(locale)/promotional_text.txt", in: scratch)
        }

        let failure = try await capturePrecheckError(.init(directory: scratch.url.path))

        #expect(
            failure.violations == [
                "[en-US] App name exceeds 30 characters (31)",
                "[en-US] Subtitle exceeds 30 characters (31)",
                "[en-US] Promotional text exceeds 170 characters (171)",
                "[fr-FR] App name exceeds 30 characters (31)",
                "[fr-FR] Subtitle exceeds 30 characters (31)",
                "[fr-FR] Promotional text exceeds 170 characters (171)",
            ])
    }

    @Test("the precheck descriptor honors fail_on_warnings")
    func descriptorFailOnWarnings() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write("", "en-US/release_notes.txt", in: scratch)
        let descriptor = PrecheckAction.descriptor(for: PrecheckAction())
        let options: JSONValue = .object([
            "directory": .string(scratch.url.path),
            "fail_on_warnings": .bool(true),
        ])

        await #expect(throws: ShipItError.self) {
            _ = try await descriptor.runJSON(options, makeContext())
        }
    }

    @Test("the error description names warnings when there are no violations")
    func errorDescriptionNamesWarnings() {
        let error = ShipItError.precheckFailed(violations: [], warnings: ["[en-US] release_notes.txt is empty"])

        #expect(error.errorDescription?.contains("warnings") == true)
        #expect(error.errorDescription?.contains("release_notes.txt is empty") == true)
    }
}
#endif
