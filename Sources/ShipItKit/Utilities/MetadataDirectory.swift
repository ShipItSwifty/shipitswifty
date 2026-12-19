import Foundation

/// The state of one metadata text file in a locale directory.
public enum MetadataFieldState: Sendable, Equatable {
    /// The file does not exist.
    case absent

    /// The file exists and holds only whitespace.
    case empty

    /// The file's trimmed text.
    case value(String)

    /// The file exists but cannot be used, such as invalid UTF-8 or a directory in its place.
    case unreadable(reason: String)
}

/// A store metadata field stored as `<field>.txt` in each locale directory.
public enum MetadataField: String, Sendable, CaseIterable {
    case name
    case subtitle
    case description
    case keywords
    case releaseNotes = "release_notes"
    case promotionalText = "promotional_text"

    /// The file name that holds this field.
    public var fileName: String { "\(rawValue).txt" }
}

/// One locale directory and the state of each of its metadata fields.
public struct MetadataLocaleSnapshot: Sendable, Equatable {
    /// The locale directory name, such as `en-US`.
    public let locale: String

    /// The state of every field, keyed by field.
    public let fields: [MetadataField: MetadataFieldState]

    /// Creates a snapshot for a locale.
    public init(locale: String, fields: [MetadataField: MetadataFieldState]) {
        self.locale = locale
        self.fields = fields
    }

    /// The state of one field. A field missing from `fields` is `absent`.
    public func state(of field: MetadataField) -> MetadataFieldState {
        fields[field] ?? .absent
    }
}

/// A read-only view of a metadata directory, shared by validation and push guards.
public struct MetadataDirectorySnapshot: Sendable, Equatable {
    /// Locales sorted by code.
    public let locales: [MetadataLocaleSnapshot]

    /// Creates a snapshot from locales.
    public init(locales: [MetadataLocaleSnapshot]) {
        self.locales = locales
    }

    /// Reads every locale directory directly inside `directory`.
    ///
    /// Locale directories are the immediate subdirectories whose names do not start with `.`.
    /// Field text is trimmed of whitespace and newlines.
    ///
    /// - Throws: `ShipItError.invalidConfiguration` when `directory` is missing, is a file, or
    ///   cannot be listed.
    public static func read(directory: String) throws -> MetadataDirectorySnapshot {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory, isDirectory: &isDirectory) else {
            throw ShipItError.invalidConfiguration(reason: "Metadata directory not found: \(directory)")
        }
        guard isDirectory.boolValue else {
            throw ShipItError.invalidConfiguration(reason: "Metadata path is not a directory: \(directory)")
        }

        let entries: [String]
        do {
            entries = try fileManager.contentsOfDirectory(atPath: directory)
        } catch {
            throw ShipItError.invalidConfiguration(
                reason: "Metadata directory cannot be read: \(directory) (\(error.localizedDescription))")
        }

        let base = URL(fileURLWithPath: directory, isDirectory: true)
        var locales: [MetadataLocaleSnapshot] = []
        for entry in entries.sorted() where !entry.hasPrefix(".") {
            let localeURL = base.appendingPathComponent(entry, isDirectory: true)
            var isLocaleDirectory: ObjCBool = false
            guard
                fileManager.fileExists(atPath: localeURL.path, isDirectory: &isLocaleDirectory),
                isLocaleDirectory.boolValue
            else { continue }

            var fields: [MetadataField: MetadataFieldState] = [:]
            for field in MetadataField.allCases {
                fields[field] = readField(at: localeURL.appendingPathComponent(field.fileName))
            }
            locales.append(MetadataLocaleSnapshot(locale: entry, fields: fields))
        }
        return MetadataDirectorySnapshot(locales: locales)
    }

    private static func readField(at url: URL) -> MetadataFieldState {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return .absent
        }
        if isDirectory.boolValue {
            return .unreadable(reason: "\(url.lastPathComponent) is a directory, not a file")
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return .unreadable(reason: "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return .unreadable(reason: "\(url.lastPathComponent) is not valid UTF-8")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? .empty : .value(trimmed)
    }
}
