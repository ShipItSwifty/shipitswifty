import Foundation

/// Copies a fixture directory to a unique temp location, invokes `body` with the
/// copy's URL, then deletes the copy on exit.
///
/// Each real-build test (xcodebuild, Gradle) that runs against a shared fixture
/// directory must use this helper so concurrent test runs don't conflict on
/// derived data, Gradle project locks, or build output directories.
///
/// When `evidenceDirectory` is set (CI sets `SHIPIT_FIXTURE_EVIDENCE_DIR`), the
/// copy's test evidence is saved there before the copy is deleted. It is saved
/// for passing tests too: a failed `#expect` does not throw, so the helper cannot
/// tell the two apart.
///
/// Usage:
/// ```swift
/// try await withFixtureCopy(of: FixturePaths.iosSample) { tmpDir in
///     let result = try await CLI.run("archive", workingDirectory: tmpDir, ...)
/// }
/// ```
func withFixtureCopy(
    of fixture: URL,
    evidenceDirectory: URL? = ProcessInfo.processInfo.environment["SHIPIT_FIXTURE_EVIDENCE_DIR"]
        .map { URL(fileURLWithPath: $0) },
    body: (URL) async throws -> Void
) async throws {
    let name = "ShipItTest-\(UUID().uuidString)"
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    defer {
        if let evidenceDirectory {
            saveEvidence(
                of: tmp,
                to: evidenceDirectory.appendingPathComponent("\(fixture.lastPathComponent)-\(name)")
            )
        }
        try? FileManager.default.removeItem(at: tmp)
    }
    try FileManager.default.copyItem(at: fixture, to: tmp)
    try await body(tmp)
}

/// Copies the directories ShipIt writes test evidence to. Losing evidence must
/// not fail a test, so a copy error is only printed.
private func saveEvidence(of project: URL, to destination: URL) {
    for path in ["build/cli-output", "build/test-runs", "build/workflow-artifacts"] {
        let source = project.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: source.path) else { continue }
        do {
            let target = destination.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: target)
            try removeTestProducts(in: target)
        } catch {
            print("Could not save fixture evidence from \(source.path): \(error)")
        }
    }
}

/// Compiled test bundles are large and say nothing about why a run failed.
private func removeTestProducts(in directory: URL) throws {
    let paths = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
    for path in paths where path.hasSuffix(".xctestproducts") {
        try FileManager.default.removeItem(at: directory.appendingPathComponent(path))
    }
}

/// Copies a Shipfile into `directory` (typically a fixture copy) and returns the
/// destination URL.
///
/// ShipIt derives the project root from the Shipfile's own directory. When a test
/// runs a real build against a temp fixture copy, the Shipfile must live inside that
/// copy — otherwise the build runs in the original Shipfile's directory (e.g. a shared
/// `Shipfiles/` folder) which is not a buildable project. The copy uses a unique name
/// so it never collides with a Shipfile already present in the fixture.
func copiedShipfile(_ source: URL, into directory: URL) throws -> URL {
    let destination = directory.appendingPathComponent("Shipfile-\(UUID().uuidString).yml")
    try FileManager.default.copyItem(at: source, to: destination)
    return destination
}
