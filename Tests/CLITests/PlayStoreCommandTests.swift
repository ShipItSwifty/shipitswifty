import ArgumentParser
import Foundation
import MobileCore
import Testing

@testable import ShipItCLI
@testable import ShipItKit

@Suite("PlayStoreCommand")
struct PlayStoreCommandTests {

    @Test("parseReleaseNotes returns nil without entries")
    func noEntries() throws {
        #expect(try PlayStoreCommand.parseReleaseNotes([]) == nil)
    }

    @Test("parseReleaseNotes keeps valid pairs and splits on the first equals sign")
    func validPairs() throws {
        let notes = try PlayStoreCommand.parseReleaseNotes(["en-US=Fixes a=b", "fr-FR=Corrections"])
        #expect(notes == ["en-US": "Fixes a=b", "fr-FR": "Corrections"])
    }

    @Test("parseReleaseNotes rejects a repeated language instead of trapping")
    func duplicateLanguage() {
        let error = #expect(throws: ShipItError.self) {
            _ = try PlayStoreCommand.parseReleaseNotes(["en-US=a", "en-US=b"])
        }
        #expect(error?.exitCode == 2)
        #expect(error?.errorDescription?.contains("en-US") == true)
    }

    @Test("parseReleaseNotes rejects an entry without an equals sign")
    func missingEquals() {
        #expect(throws: ShipItError.self) {
            _ = try PlayStoreCommand.parseReleaseNotes(["en-US"])
        }
    }

    @Test("parseReleaseNotes rejects a blank language")
    func blankLanguage() {
        #expect(throws: ShipItError.self) {
            _ = try PlayStoreCommand.parseReleaseNotes(["=text"])
        }
        #expect(throws: ShipItError.self) {
            _ = try PlayStoreCommand.parseReleaseNotes(["  =text"])
        }
    }

    @Test("flags parse into the command")
    func flagParsing() throws {
        let command = try PlayStoreCommand.parse([
            "--track", "internal", "--rollout", "0.5", "--aab", "app.aab",
            "--notes", "en-US=a", "fr-FR=b",
        ])
        #expect(command.track == "internal")
        #expect(command.rollout == 0.5)
        #expect(command.aab == "app.aab")
        #expect(command.notes == ["en-US=a", "fr-FR=b"])
    }

    @Test("dry run message names the artifact state, source, track and rollout")
    func dryRunMessage() {
        let plan = PlayStoreAction.Plan(
            packageName: "com.example.app",
            track: "internal",
            rolloutFraction: 0.5,
            releaseStatus: .inProgress,
            artifactPath: "/work/app/build/outputs/bundle/release/app-release.aab",
            artifactKind: .aab,
            artifactSource: .conventional,
            artifactExists: false,
            releaseNotesLocales: [],
            releaseName: nil
        )
        let message = PlayStoreCommand.dryRunMessage(for: plan)
        #expect(message.contains("/work/app/build/outputs/bundle/release/app-release.aab"))
        #expect(message.contains("not found"))
        #expect(message.contains("conventional"))
        #expect(message.contains("internal"))
        #expect(message.contains("50% staged rollout"))
    }

    @Test("dry run message says full rollout when no fraction is set")
    func dryRunFullRollout() {
        let plan = PlayStoreAction.Plan(
            packageName: "com.example.app",
            track: "production",
            rolloutFraction: nil,
            releaseStatus: .completed,
            artifactPath: "/work/app.aab",
            artifactKind: .aab,
            artifactSource: .explicit,
            artifactExists: true,
            releaseNotesLocales: ["en-US"],
            releaseName: nil
        )
        #expect(PlayStoreCommand.dryRunMessage(for: plan).contains("full rollout"))
        #expect(PlayStoreCommand.dryRunMessage(for: plan).contains("found"))
    }

    @Test("dry run payload carries every plan field")
    func dryRunPayload() throws {
        let plan = PlayStoreAction.Plan(
            packageName: "com.example.app",
            track: "beta",
            rolloutFraction: 0.1,
            releaseStatus: .inProgress,
            artifactPath: "/work/app.apk",
            artifactKind: .apk,
            artifactSource: .explicit,
            artifactExists: true,
            releaseNotesLocales: ["en-US"],
            releaseName: "1.0 (1)"
        )
        let payload = try PlayStoreCommand.dryRunPayload(for: plan)
        #expect(payload["track"] == .string("beta"))
        #expect(payload["releaseStatus"] == .string("inProgress"))
        #expect(payload["artifactKind"] == .string("apk"))
        #expect(payload["artifactExists"] == .bool(true))
        #expect(payload["rolloutFraction"] == .double(0.1))
    }
}
