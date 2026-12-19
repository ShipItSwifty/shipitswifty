import Foundation
import TestCommons
import Testing

@testable import ShipItKit

@Suite("MetadataDirectorySnapshot")
struct MetadataDirectoryTests {
    @Test("locales are sorted by code regardless of creation order")
    func localesSorted() throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        for locale in ["fr-FR", "en-US", "de-DE"] {
            _ = try scratch.write(Data("Example".utf8), named: "\(locale)/name.txt")
        }

        let snapshot = try MetadataDirectorySnapshot.read(directory: scratch.url.path)

        #expect(snapshot.locales.map(\.locale) == ["de-DE", "en-US", "fr-FR"])
    }

    @Test("hidden entries and plain files are skipped")
    func hiddenEntriesSkipped() throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        _ = try scratch.write(Data("Example".utf8), named: "en-US/name.txt")
        _ = try scratch.write(Data("x".utf8), named: ".hidden/name.txt")
        _ = try scratch.write(Data("x".utf8), named: "README.md")

        let snapshot = try MetadataDirectorySnapshot.read(directory: scratch.url.path)

        #expect(snapshot.locales.map(\.locale) == ["en-US"])
    }

    @Test("a path that is a file throws invalidConfiguration")
    func fileAsDirectoryThrows() throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let file = try scratch.write(Data("x".utf8), named: "metadata")

        #expect(throws: ShipItError.self) {
            try MetadataDirectorySnapshot.read(directory: file.path)
        }
    }

    @Test("a missing directory throws invalidConfiguration")
    func missingDirectoryThrows() throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }

        #expect(throws: ShipItError.self) {
            try MetadataDirectorySnapshot.read(directory: scratch.url.appendingPathComponent("nope").path)
        }
    }

    @Test("invalid UTF-8 is unreadable")
    func invalidUTF8Unreadable() throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        _ = try scratch.write(Data([0xFF, 0xFE, 0xFD]), named: "en-US/name.txt")

        let snapshot = try MetadataDirectorySnapshot.read(directory: scratch.url.path)

        let state = try #require(snapshot.locales.first).state(of: .name)
        guard case .unreadable = state else {
            Issue.record("Expected unreadable, got \(state)")
            return
        }
    }

    @Test("a directory in place of a file is unreadable")
    func directoryInPlaceOfFileUnreadable() throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try FileManager.default.createDirectory(
            at: scratch.url.appendingPathComponent("en-US/subtitle.txt"), withIntermediateDirectories: true)

        let snapshot = try MetadataDirectorySnapshot.read(directory: scratch.url.path)

        let state = try #require(snapshot.locales.first).state(of: .subtitle)
        guard case .unreadable = state else {
            Issue.record("Expected unreadable, got \(state)")
            return
        }
    }

    @Test("absent, empty and valued fields are distinguished and trimmed")
    func absentEmptyValue() throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        _ = try scratch.write(Data("  \n".utf8), named: "en-US/release_notes.txt")
        _ = try scratch.write(Data("  Example App \n".utf8), named: "en-US/name.txt")

        let locale = try #require(try MetadataDirectorySnapshot.read(directory: scratch.url.path).locales.first)

        #expect(locale.state(of: .releaseNotes) == .empty)
        #expect(locale.state(of: .name) == .value("Example App"))
        #expect(locale.state(of: .subtitle) == .absent)
        #expect(locale.state(of: .promotionalText) == .absent)
    }
}
