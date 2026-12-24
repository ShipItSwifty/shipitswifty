import Foundation

/// A version source backed by one text file.
protocol VersionFileSource: Sendable {
    /// The file that holds the version, after checking that it is configured and exists.
    func filePath() throws -> String
    func readVersion() throws -> String
    func readBuildNumber() throws -> String
    func writeVersion(_ version: String) throws
    func writeBuildNumber(_ build: String) throws
}

/// The lines of a text file with each line's own ending, so an edit changes nothing else.
struct VersionFileText: Sendable {
    /// Line contents, without line endings.
    var lines: [String] = []
    private var endings: [String] = []

    init(_ content: String) {
        var line = String.UnicodeScalarView()
        for scalar in content.unicodeScalars {
            guard scalar == "\n" else {
                line.append(scalar)
                continue
            }
            let hasCarriageReturn = line.last == "\r"
            if hasCarriageReturn { line.removeLast() }
            lines.append(String(line))
            endings.append(hasCarriageReturn ? "\r\n" : "\n")
            line = .init()
        }
        lines.append(String(line))
        endings.append("")
    }

    init(contentsOfFile path: String) throws {
        self.init(try String(contentsOfFile: path, encoding: .utf8))
    }

    func write(toFile path: String) throws {
        let content = zip(lines, endings).map { $0 + $1 }.joined()
        try content.write(toFile: path, atomically: true, encoding: .utf8)
    }
}
