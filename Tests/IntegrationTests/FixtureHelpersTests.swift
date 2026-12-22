import Foundation
import TestCommons
import Testing

@Suite("Fixture copy evidence")
struct FixtureHelpersTests {
    @Test("Test evidence outlives the fixture copy, even when the body throws")
    func keepsEvidence() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let fixture = scratch.url.appendingPathComponent("sample")
        let evidence = scratch.url.appendingPathComponent("evidence")
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        var copy: URL?

        await #expect(throws: CocoaError.self) {
            try await withFixtureCopy(of: fixture, evidenceDirectory: evidence) { project in
                copy = project
                let run = project.appendingPathComponent("build/test-runs/run-1")
                try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
                try Data("log".utf8).write(to: run.appendingPathComponent("stdout.log"))
                try FileManager.default.createDirectory(
                    at: run.appendingPathComponent("tests.xctestproducts"), withIntermediateDirectories: true)
                throw CocoaError(.fileNoSuchFile)
            }
        }

        let project = try #require(copy)
        #expect(!FileManager.default.fileExists(atPath: project.path))
        let saved = evidence.appendingPathComponent(
            "sample-\(project.lastPathComponent)/build/test-runs/run-1/stdout.log")
        #expect(try String(contentsOf: saved, encoding: .utf8) == "log")
        let products = saved.deletingLastPathComponent().appendingPathComponent("tests.xctestproducts")
        #expect(!FileManager.default.fileExists(atPath: products.path))
    }
}
