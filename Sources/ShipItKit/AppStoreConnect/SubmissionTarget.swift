#if os(macOS)
import AppStoreConnectKit
import Foundation

/// The App Store version that a review submission is for, checked against the version of the build it submits.
enum SubmissionTarget: Equatable, Sendable {
    /// This version, by its App Store Connect ID.
    case existing(id: String)
    /// A new version, since every version the app has is released or replaced.
    case new

    /// Submittable states in the order `AppStoreReleaseService` picks a version by.
    private static let submittable = [
        "PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY",
    ]

    /// States that do not stand in the way of a new version.
    private static let finished: Set<String> = [
        "READY_FOR_DISTRIBUTION", "READY_FOR_SALE", "PREORDER_READY_FOR_SALE", "REPLACED_WITH_NEW_VERSION", "REMOVED_FROM_SALE",
        "DEVELOPER_REMOVED_FROM_SALE", "NOT_APPLICABLE",
    ]

    /// Finds the version a build of `version` would be submitted with. Changes nothing.
    ///
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` when that version is another one than the build's, which App
    ///   Store Connect refuses, or when the app has a version that is neither submittable nor finished.
    static func find(forBuildOf version: String, bundleID: String, client: AppStoreConnectClient) async throws -> SubmissionTarget {
        let versions = try await mappingASCErrors {
            try await client.appStoreVersions(appID: client.appID(bundleID: bundleID), platform: "IOS", limit: .max).data
        }
        let newestFirst = versions.sorted { ($0.attributes?.createdDate ?? "", $0.id) > ($1.attributes?.createdDate ?? "", $1.id) }
        let target = submittable.lazy.compactMap { state in newestFirst.first { $0.state == state } }.first
        guard let target else {
            let blocking = newestFirst.filter { !finished.contains($0.state ?? "") }
            guard blocking.isEmpty else {
                let states = blocking.map { "\($0.attributes?.versionString ?? $0.id) is \($0.state ?? "in an unknown state")" }
                throw ShipItError.invalidConfiguration(
                    reason:
                        "Version \(version) cannot be submitted for App Review: \(states.joined(separator: ", ")), and a new version cannot be created until that one is released or withdrawn."
                )
            }
            return .new
        }
        let expected = target.attributes?.versionString
        guard let expected, isSame(expected, version) else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "The build is version \(version), but the App Store version waiting for submission is \(expected ?? target.id). Build version \(expected ?? "that version"), or change the version in App Store Connect."
            )
        }
        return .existing(id: target.id)
    }

    /// Attaches the build to this version, which is created if needed, and submits it for App Review.
    ///
    /// - Returns: The review submission's ID.
    func submit(
        buildID: String, version: String, bundleID: String, automaticRelease: Bool, phasedRelease: Bool, client: AppStoreConnectClient
    ) async throws -> String {
        let service = AppStoreReleaseService(client: client)
        return try await mappingASCErrors {
            switch self {
            case .existing(let id):
                try await service.submitForReview(
                    bundleID: bundleID, appStoreVersionID: id, automaticRelease: automaticRelease, phasedRelease: phasedRelease,
                    build: .attach(buildID: buildID)
                ).reviewSubmissionID
            case .new:
                try await service.submitForReview(
                    bundleID: bundleID, automaticRelease: automaticRelease, phasedRelease: phasedRelease,
                    build: .attach(buildID: buildID), resolveVersionString: { version }
                ).reviewSubmissionID
            }
        }
    }

    /// Whether App Store Connect treats two version strings as one: it drops leading zeros and trailing `.0` components.
    static func isSame(_ first: String, _ second: String) -> Bool {
        func components(_ text: String) -> [Substring] {
            var parts = text.split(separator: ".", omittingEmptySubsequences: false).map { part in
                guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return part }
                let significant = part.drop { $0 == "0" }
                return significant.isEmpty ? "0" : significant
            }
            while parts.count > 1, parts.last == "0" { parts.removeLast() }
            return parts
        }
        return components(first) == components(second)
    }
}
#endif
