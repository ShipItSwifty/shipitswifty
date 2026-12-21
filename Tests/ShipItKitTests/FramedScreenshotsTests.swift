import Foundation
import TestCommons
import Testing

@testable import ShipItKit

@Suite("FramedScreenshots")
struct FramedScreenshotsTests {
    private static let longAgo = Date(timeIntervalSince1970: 1_000_000)

    private static func write(_ relativePath: String, in scratch: TemporaryDirectory) throws {
        _ = try scratch.write(Data("png".utf8), named: relativePath)
    }

    private static func age(_ relativePath: String, in scratch: TemporaryDirectory) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: longAgo],
            ofItemAtPath: scratch.url.appendingPathComponent(relativePath).path
        )
    }

    @Test("A relative directory resolves against the working directory")
    func relativeDirectory() {
        #expect(
            FramedScreenshots.absoluteDirectory("./shots/../screenshots", workingDirectory: "/work/app")
                == "/work/app/screenshots")
        #expect(
            FramedScreenshots.absoluteDirectory("screenshots", workingDirectory: "/work/app/")
                == "/work/app/screenshots")
    }

    @Test("An absolute directory is standardized and kept")
    func absoluteDirectory() {
        #expect(FramedScreenshots.absoluteDirectory("/shots/a/../b", workingDirectory: "/work") == "/shots/b")
    }

    @Test("Without a working directory a relative path resolves against the current directory")
    func currentDirectoryFallback() {
        let resolved = FramedScreenshots.absoluteDirectory("screenshots", workingDirectory: nil)
        #expect(resolved.hasPrefix("/"))
        #expect(resolved.hasSuffix("/screenshots"))
    }

    @Test("Framed and source screenshots are told apart by name")
    func classification() {
        #expect(FramedScreenshots.isFramed("en-US/iPhone/home_framed.png"))
        #expect(FramedScreenshots.isFramed("home_framed.PNG"))
        #expect(!FramedScreenshots.isFramed("home.png"))
        #expect(FramedScreenshots.isSourceScreenshot("en-US/home.png"))
        #expect(FramedScreenshots.isSourceScreenshot("home.PNG"))
        #expect(!FramedScreenshots.isSourceScreenshot("home_framed.png"))
        #expect(!FramedScreenshots.isSourceScreenshot("home.jpg"))
        #expect(!FramedScreenshots.isSourceScreenshot("Framefile.json"))
    }

    @Test("Source screenshots are counted recursively and framed files are not")
    func sourceCount() throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try Self.write("en-US/iPhone/home.png", in: scratch)
        try Self.write("en-US/iPhone/home_framed.png", in: scratch)
        try Self.write("fr-FR/iPhone/home.png", in: scratch)
        try Self.write("fr-FR/iPhone/notes.txt", in: scratch)

        #expect(FramedScreenshots.sourceScreenshotCount(in: scratch.url.path) == 2)
        #expect(FramedScreenshots.sourceScreenshotCount(in: scratch.url.appendingPathComponent("missing").path) == 0)
    }

    @Test("Only framed files that are new or rewritten count as refreshed")
    func refreshed() throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try Self.write("a/old_framed.png", in: scratch)
        try Self.write("a/stale_framed.png", in: scratch)
        try Self.age("a/old_framed.png", in: scratch)
        try Self.age("a/stale_framed.png", in: scratch)
        let before = FramedScreenshots.framedSnapshot(in: scratch.url.path)
        #expect(Set(before.keys) == ["a/old_framed.png", "a/stale_framed.png"])

        try Self.write("a/stale_framed.png", in: scratch)
        try Self.write("b/new_framed.png", in: scratch)
        let after = FramedScreenshots.framedSnapshot(in: scratch.url.path)

        #expect(FramedScreenshots.refreshed(before: before, after: after) == ["a/stale_framed.png", "b/new_framed.png"])
    }

    @Test("Copy keeps sub-directories, replaces an existing file and leaves the source")
    func copy() throws {
        let source = try TemporaryDirectory()
        let destination = try TemporaryDirectory()
        defer {
            try? source.remove()
            try? destination.remove()
        }
        _ = try source.write(Data("new".utf8), named: "en-US/iPhone/home_framed.png")
        _ = try destination.write(Data("old".utf8), named: "en-US/iPhone/home_framed.png")

        try FramedScreenshots.copy(["en-US/iPhone/home_framed.png"], from: source.url.path, to: destination.url.path)

        let copied = try Data(contentsOf: destination.url.appendingPathComponent("en-US/iPhone/home_framed.png"))
        #expect(String(decoding: copied, as: UTF8.self) == "new")
        #expect(FileManager.default.fileExists(atPath: source.url.appendingPathComponent("en-US/iPhone/home_framed.png").path))
    }
}
