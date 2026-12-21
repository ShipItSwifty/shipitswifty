import Foundation
import MobileCore
import XcodeBuildKit

/// A concrete simulator listed by `xcodebuild -showdestinations`: one that has an identifier and an OS version.
struct DiscoveredSimulator: Sendable, Hashable {
    let platform: XcodeBuildDestinationPlatform
    let name: String
    let os: String
    let udid: String

    /// The `-destination` value for this simulator: platform and identifier only.
    ///
    /// The identifier alone selects one simulator. `arch` and `variant` are left out so the value stays the
    /// `platform=…,id=…` form reports, evidence and device claims already key on.
    var specifier: XcodeBuildDestinationSpecifier { .id(platform: platform, id: udid) }
}

/// How ShipIt chooses one `xcodebuild` destination from the rows `-showdestinations` lists.
///
/// One device can appear in several rows. Xcode lists the Mac once per variant (native, Mac Catalyst,
/// Designed for iPad, DriverKit) under one identifier, and where Rosetta destinations are shown it lists a
/// device once per architecture. Generic rows (`Any iOS Simulator Device`, `Any Mac`) name no device at all.
/// Selection therefore keeps only concrete simulator rows, collapses rows that share an identifier, and
/// refuses a request that still matches more than one simulator rather than letting `xcodebuild` pick the
/// first. ShipIt never chooses a macOS or physical-device destination on its own: those come from the
/// `destinations` option verbatim.
enum XcodeDestinationSelection {
    /// The concrete simulators of `platform` in `destinations`, one per identifier, in listed order.
    ///
    /// Generic rows, rows without an identifier and rows without an OS version (placeholders a cold
    /// CoreSimulator reports) are dropped.
    static func simulators(
        in destinations: [XcodeBuildDestination],
        platform: XcodeBuildDestinationPlatform
    ) -> [DiscoveredSimulator] {
        var seen = Set<String>()
        return destinations.compactMap { destination in
            guard
                destination.platform == platform,
                destination.platform.isSimulator,
                !destination.isGeneric,
                let udid = destination.udid,
                let os = destination.os,
                seen.insert(udid).inserted
            else { return nil }
            return DiscoveredSimulator(platform: destination.platform, name: destination.name, os: os, udid: udid)
        }
    }

    /// Whether `destinations` lists simulator placeholders but no concrete simulator.
    ///
    /// That is what a CoreSimulator that has not loaded its devices yet reports; asking again after listing
    /// the devices usually returns them. A list with no simulator row at all is a final answer.
    static func listsOnlySimulatorPlaceholders(_ destinations: [XcodeBuildDestination]) -> Bool {
        let simulatorRows = destinations.filter(\.platform.isSimulator)
        return !simulatorRows.isEmpty && simulatorRows.allSatisfy { $0.isGeneric || $0.os == nil }
    }

    /// The iPhone simulators in `destinations`, best first: newest OS, then Pro models, then name, then identifier.
    static func rankedIPhoneSimulators(in destinations: [XcodeBuildDestination]) -> [DiscoveredSimulator] {
        simulators(in: destinations, platform: .iOSSimulator)
            .filter { $0.name.contains("iPhone") }
            .sorted { lhs, rhs in
                if lhs.os != rhs.os {
                    return lhs.os.compare(rhs.os, options: .numeric) == .orderedDescending
                }
                let lhsPro = lhs.name.contains("Pro")
                let rhsPro = rhs.name.contains("Pro")
                if lhsPro != rhsPro { return lhsPro }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.udid < rhs.udid
            }
    }

    /// The `key=value` pairs of a `-destination` value. `generic/platform=…` is reported under `generic/platform`.
    static func components(of destination: String) -> [String: String] {
        var parts: [String: String] = [:]
        for segment in destination.split(separator: ",") {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let separator = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<separator])
            let value = String(trimmed[trimmed.index(after: separator)...])
            parts[key] = value
        }
        return parts
    }

    /// Whether a `-destination` value targets a simulator platform, concrete or generic.
    static func isSimulatorDestination(_ destination: String) -> Bool {
        let parts = components(of: destination)
        guard let platform = parts["platform"] ?? parts["generic/platform"] else { return false }
        return XcodeBuildDestinationPlatform(platform).isSimulator
    }

    /// The identifier of the one simulator a `-destination` value names.
    ///
    /// - Returns: The `id` the value carries; otherwise the identifier of the single listed simulator that
    ///   matches its platform, `name`, `OS` (`latest` picks the newest listed) and `arch`; `nil` when the value
    ///   is not a concrete simulator destination or no listed simulator matches.
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` when it matches more than one simulator.
    static func simulatorUDID(
        for destination: String,
        in destinations: [XcodeBuildDestination]
    ) throws -> String? {
        let requested = components(of: destination)
        guard let platformName = requested["platform"] else { return nil }
        let platform = XcodeBuildDestinationPlatform(platformName)
        guard platform.isSimulator else { return nil }
        if let id = requested["id"] { return id }

        let rows = destinations.filter { row in
            (requested["name"] == nil || row.name == requested["name"])
                && (requested["arch"] == nil || row.arch == nil || row.arch == requested["arch"])
        }
        var matches = simulators(in: rows, platform: platform)
        if let os = requested["OS"] {
            if os == "latest" {
                let newest = matches.map(\.os).max { $0.compare($1, options: .numeric) == .orderedAscending }
                matches = matches.filter { $0.os == newest }
            } else {
                matches = matches.filter { $0.os == os }
            }
        }
        guard matches.count <= 1 else {
            let listed = matches.map { "\($0.name) (OS \($0.os), id \($0.udid))" }.joined(separator: ", ")
            throw ShipItError.invalidConfiguration(
                reason:
                    "Ambiguous simulator destination '\(destination)' matches \(matches.count) simulators: \(listed). Add OS=<version> or use id=<udid>."
            )
        }
        return matches.first?.udid
    }

    /// The ``ShipItError`` a failed `xcodebuild -showdestinations` run surfaces as.
    ///
    /// A non-zero exit that listed no destination usually means the scheme, project or workspace is wrong, or
    /// Xcode itself is not usable; it becomes ``ShipItError/invalidConfiguration(reason:)`` carrying the
    /// exit status and the end of `xcodebuild`'s output. A missing `xcodebuild` becomes
    /// ``ShipItError/missingTool(name:)``. Other errors are returned unchanged.
    static func discoveryError(_ error: any Error, scheme: String) -> any Error {
        switch error {
        case MobileKitError.commandFailed(_, let exitCode, let output):
            let tail = output.split(separator: "\n", omittingEmptySubsequences: true).suffix(20).joined(separator: "\n")
            let detail = tail.isEmpty ? "" : "\n\(tail)"
            return ShipItError.invalidConfiguration(
                reason:
                    "Could not list destinations for scheme '\(scheme)': `xcodebuild -showdestinations` exited \(exitCode) and listed none.\(detail)"
            )
        case MobileKitError.timedOut(let operation, let seconds):
            return ShipItError.invalidConfiguration(
                reason:
                    "Could not list destinations for scheme '\(scheme)': \(operation) did not finish within \(Int(seconds))s."
            )
        case MobileKitError.toolNotFound(let tool):
            return ShipItError.missingTool(name: tool)
        default:
            return error
        }
    }
}
