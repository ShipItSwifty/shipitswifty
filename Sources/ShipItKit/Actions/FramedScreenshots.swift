import Foundation

/// File-system bookkeeping for the `frame` action.
///
/// fastlane's `frame_screenshots` writes `<name>_framed.png` next to every `<name>.png` it frames
/// and never touches the originals, so the action reads the tree before and after the run to find
/// what the run produced.
enum FramedScreenshots {
    /// The suffix fastlane appends to a framed screenshot's name.
    static let framedSuffix = "_framed"

    /// Resolves `path` to an absolute, standardized directory.
    ///
    /// A relative path is resolved against `workingDirectory`, falling back to the process's current
    /// directory, so the path handed to fastlane does not depend on where fastlane starts.
    static func absoluteDirectory(_ path: String, workingDirectory: String?) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        let base = workingDirectory ?? FileManager.default.currentDirectoryPath
        return URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: base, isDirectory: true))
            .standardizedFileURL.path
    }

    /// Whether `relativePath` is a framed screenshot written by fastlane.
    static func isFramed(_ relativePath: String) -> Bool {
        relativePath.lowercased().hasSuffix("\(framedSuffix).png")
    }

    /// Whether `relativePath` is a PNG that `frame_screenshots` would frame.
    static func isSourceScreenshot(_ relativePath: String) -> Bool {
        relativePath.lowercased().hasSuffix(".png") && !isFramed(relativePath)
    }

    /// The number of unframed PNG screenshots anywhere under `directory`.
    static func sourceScreenshotCount(in directory: String) -> Int {
        relativeFiles(in: directory).filter(isSourceScreenshot).count
    }

    /// The modification date of every framed screenshot under `directory`, keyed by its path
    /// relative to `directory`.
    static func framedSnapshot(in directory: String) -> [String: Date] {
        var snapshot: [String: Date] = [:]
        for relativePath in relativeFiles(in: directory) where isFramed(relativePath) {
            let fullPath = (directory as NSString).appendingPathComponent(relativePath)
            let attributes = try? FileManager.default.attributesOfItem(atPath: fullPath)
            snapshot[relativePath] = (attributes?[.modificationDate] as? Date) ?? .distantPast
        }
        return snapshot
    }

    /// The framed screenshots in `after` that are new or were rewritten since `before`, sorted.
    static func refreshed(before: [String: Date], after: [String: Date]) -> [String] {
        after.filter { path, date in before[path] != date }.map(\.key).sorted()
    }

    /// Copies each of `relativePaths` from `source` to `destination`, keeping the sub-directories,
    /// and replacing a file already there.
    static func copy(_ relativePaths: [String], from source: String, to destination: String) throws {
        let fileManager = FileManager.default
        for relativePath in relativePaths {
            let sourcePath = (source as NSString).appendingPathComponent(relativePath)
            let destinationPath = (destination as NSString).appendingPathComponent(relativePath)
            let parent = (destinationPath as NSString).deletingLastPathComponent
            try fileManager.createDirectory(atPath: parent, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: destinationPath) {
                try fileManager.removeItem(atPath: destinationPath)
            }
            try fileManager.copyItem(atPath: sourcePath, toPath: destinationPath)
        }
    }

    private static func relativeFiles(in directory: String) -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: directory) else { return [] }
        return enumerator.compactMap { $0 as? String }
    }
}
