#if os(macOS)
import AppStoreConnectKit
import Foundation
import Testing
import SwiftyShell
import TestCommons

@testable import ShipItKit

@Suite("MetadataAction", .serialized)
struct MetadataActionTests {

    @Test("MetadataAction pull writes localized metadata files")
    func pullWritesMetadataFiles() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let (client, stub) = try makeClient(responses: [
            .json([
                "data": [
                    [
                        "id": "app-1",
                        "attributes": ["bundleId": "com.example.app", "name": "Example"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "version-1",
                        "attributes": ["versionString": "1.2.3", "appVersionState": "PREPARE_FOR_SUBMISSION"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "app-info-1",
                        "attributes": ["state": "PREPARE_FOR_SUBMISSION"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "loc-1",
                        "attributes": [
                            "locale": "en-US",
                            "name": "Example App",
                            "subtitle": "Ship faster",
                        ],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "version-loc-1",
                        "attributes": [
                            "locale": "en-US",
                            "description": "Long description",
                            "keywords": "swift,ios,shipit",
                            "whatsNew": "Fresh release notes",
                        ],
                    ]
                ]
            ]),
        ])
        defer { stub.invalidate() }

        let context = ActionContext(
            shell: .init(),
            logger: .forType(subsystem: "ShipItSwiftyTests", MetadataAction.self),
            config: ResolvedConfig(bundleID: "com.example.app", metadataDirectory: tempDirectory.path),
            appStoreConnect: client,
            platform: .ios
        )

        let result = try await MetadataAction().run(with: .init(pull: true, directory: tempDirectory.path), context: context)

        #expect(result.operation == "pull")
        #expect(result.localesProcessed == 1)
        #expect(try String(contentsOf: tempDirectory.appendingPathComponent("en-US/name.txt"), encoding: .utf8) == "Example App")
        #expect(try String(contentsOf: tempDirectory.appendingPathComponent("en-US/subtitle.txt"), encoding: .utf8) == "Ship faster")
        #expect(
            try String(contentsOf: tempDirectory.appendingPathComponent("en-US/description.txt"), encoding: .utf8) == "Long description")
        #expect(try String(contentsOf: tempDirectory.appendingPathComponent("en-US/keywords.txt"), encoding: .utf8) == "swift,ios,shipit")
        #expect(
            try String(contentsOf: tempDirectory.appendingPathComponent("en-US/release_notes.txt"), encoding: .utf8)
                == "Fresh release notes")
    }

    @Test("MetadataAction push updates existing locale metadata")
    func pushUpdatesExistingLocale() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let localeDirectory = tempDirectory.appendingPathComponent("en-US")
        try FileManager.default.createDirectory(at: localeDirectory, withIntermediateDirectories: true)
        try "New Name".write(to: localeDirectory.appendingPathComponent("name.txt"), atomically: true, encoding: .utf8)
        try "New Subtitle".write(to: localeDirectory.appendingPathComponent("subtitle.txt"), atomically: true, encoding: .utf8)
        try "New Description".write(to: localeDirectory.appendingPathComponent("description.txt"), atomically: true, encoding: .utf8)
        try "swift,release".write(to: localeDirectory.appendingPathComponent("keywords.txt"), atomically: true, encoding: .utf8)
        try "Bug fixes".write(to: localeDirectory.appendingPathComponent("release_notes.txt"), atomically: true, encoding: .utf8)

        let (client, stub) = try makeClient(responses: [
            .json([
                "data": [
                    [
                        "id": "app-1",
                        "attributes": ["bundleId": "com.example.app", "name": "Example"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "version-1",
                        "attributes": ["versionString": "1.2.3", "appVersionState": "PREPARE_FOR_SUBMISSION"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "app-info-1",
                        "attributes": ["state": "PREPARE_FOR_SUBMISSION"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "loc-1",
                        "attributes": ["locale": "en-US", "name": "Old", "subtitle": "Old"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    "id": "loc-1",
                    "attributes": ["locale": "en-US", "name": "New Name", "subtitle": "New Subtitle"],
                ]
            ]),
            .json(["data": []]),
            .json([
                "data": [
                    "id": "version-loc-1",
                    "attributes": [
                        "locale": "en-US",
                        "description": "New Description",
                        "keywords": "swift,release",
                        "whatsNew": "Bug fixes",
                    ],
                ]
            ]),
        ])
        defer { stub.invalidate() }

        let context = ActionContext(
            shell: .init(),
            logger: .forType(subsystem: "ShipItSwiftyTests", MetadataAction.self),
            config: ResolvedConfig(bundleID: "com.example.app", metadataDirectory: tempDirectory.path),
            appStoreConnect: client,
            platform: .ios
        )

        let result = try await MetadataAction().run(with: .init(push: true, directory: tempDirectory.path), context: context)

        #expect(result.operation == "push")
        #expect(result.localesProcessed == 1)
    }

    @Test("MetadataAction creates missing app info localization")
    func pushCreatesMissingAppInfoLocalization() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let localeDirectory = tempDirectory.appendingPathComponent("fr-FR")
        try FileManager.default.createDirectory(at: localeDirectory, withIntermediateDirectories: true)
        try "Nom".write(to: localeDirectory.appendingPathComponent("name.txt"), atomically: true, encoding: .utf8)
        try "Sous-titre".write(to: localeDirectory.appendingPathComponent("subtitle.txt"), atomically: true, encoding: .utf8)

        let (client, stub) = try makeClient(responses: [
            .json([
                "data": [
                    [
                        "id": "app-1",
                        "attributes": ["bundleId": "com.example.app", "name": "Example"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "version-1",
                        "attributes": ["versionString": "1.2.3", "appVersionState": "PREPARE_FOR_SUBMISSION"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "app-info-1",
                        "attributes": ["state": "PREPARE_FOR_SUBMISSION"],
                    ]
                ]
            ]),
            .json(["data": []]),
            .json([
                "data": [
                    "id": "loc-new",
                    "attributes": ["locale": "fr-FR", "name": "Nom", "subtitle": "Sous-titre"],
                ]
            ]),
        ])
        defer { stub.invalidate() }

        let context = ActionContext(
            shell: .init(),
            logger: .forType(subsystem: "ShipItSwiftyTests", MetadataAction.self),
            config: ResolvedConfig(bundleID: "com.example.app", metadataDirectory: tempDirectory.path),
            appStoreConnect: client,
            platform: .ios
        )

        let result = try await MetadataAction().run(with: .init(push: true, directory: tempDirectory.path), context: context)

        #expect(result.operation == "push")
        #expect(result.localesProcessed == 1)
    }

    @Test("MetadataAction can submit pushed metadata for review")
    func pushSubmitsForReview() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let localeDirectory = tempDirectory.appendingPathComponent("en-US")
        try FileManager.default.createDirectory(at: localeDirectory, withIntermediateDirectories: true)
        try "Release Name".write(to: localeDirectory.appendingPathComponent("name.txt"), atomically: true, encoding: .utf8)
        try "Ready to ship".write(to: localeDirectory.appendingPathComponent("description.txt"), atomically: true, encoding: .utf8)

        let (client, stub) = try makeClient(responses: [
            .json([
                "data": [
                    [
                        "id": "app-1",
                        "attributes": ["bundleId": "com.example.app", "name": "Example"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "version-1",
                        "attributes": ["versionString": "1.2.3", "appVersionState": "PREPARE_FOR_SUBMISSION"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "app-info-1",
                        "attributes": ["state": "PREPARE_FOR_SUBMISSION"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    [
                        "id": "info-loc-1",
                        "attributes": ["locale": "en-US", "name": "Old"],
                    ]
                ]
            ]),
            .json([
                "data": [
                    "id": "info-loc-1",
                    "attributes": ["locale": "en-US", "name": "Release Name"],
                ]
            ]),
            .json(["data": []]),
            .json([
                "data": [
                    "id": "version-loc-1",
                    "attributes": ["locale": "en-US", "description": "Ready to ship"],
                ]
            ]),
            // The synced version, read by id before it is submitted.
            .json(["data": ["id": "version-1", "attributes": ["appVersionState": "PREPARE_FOR_SUBMISSION"]]]),
            // Draft submissions, none.
            .json(["data": []]),
            .json([
                "data": [
                    "id": "version-1",
                    "attributes": ["versionString": "1.2.3", "appVersionState": "PREPARE_FOR_SUBMISSION"],
                ]
            ]),
            // New submission, its version item, then the submit.
            .json(["data": ["id": "review-1"]]),
            .json(["data": ["id": "item-1"]]),
            .json(["data": ["id": "review-1"]]),
        ])
        defer { stub.invalidate() }

        let context = ActionContext(
            shell: .init(),
            logger: .forType(subsystem: "ShipItSwiftyTests", MetadataAction.self),
            config: ResolvedConfig(
                bundleID: "com.example.app",
                metadataDirectory: tempDirectory.path,
                submitForReview: true,
                automaticRelease: false,
                phasedRelease: false
            ),
            appStoreConnect: client,
            platform: .ios
        )

        let result = try await MetadataAction().run(
            with: .init(push: true, directory: tempDirectory.path, submitForReview: true),
            context: context
        )

        #expect(result.operation == "push")
        #expect(result.localesProcessed == 1)
        #expect(stub.requests.filter { $0.url?.path == "/v1/apps" }.count == 1)
        #expect(stub.requests.last?.url?.path == "/v1/reviewSubmissions/review-1")
        #expect(stub.requests.last?.httpMethod == "PATCH")
    }

    @Test("MetadataAction rejects contradictory direction before any request")
    func rejectsContradictoryDirection() async throws {
        let (client, stub) = try makeClient(responses: [])
        defer { stub.invalidate() }
        let context = ActionContext(
            shell: .init(),
            logger: .forType(subsystem: "ShipItSwiftyTests", MetadataAction.self),
            config: ResolvedConfig(bundleID: "com.example.app"),
            appStoreConnect: client,
            platform: .ios
        )

        for options in [
            MetadataAction.Options(pull: false),
            MetadataAction.Options(pull: true, push: true),
            MetadataAction.Options(pull: false, push: false),
        ] {
            await #expect(throws: ShipItError.self) {
                _ = try await MetadataAction().run(with: options, context: context)
            }
        }
        #expect(stub.requests.isEmpty)
    }

    private func pushContext(client: AppStoreConnectClient, directory: URL, submit: Bool = false) -> ActionContext {
        ActionContext(
            shell: .init(),
            logger: .forType(subsystem: "ShipItSwiftyTests", MetadataAction.self),
            config: ResolvedConfig(bundleID: "com.example.app", metadataDirectory: directory.path, submitForReview: submit),
            appStoreConnect: client,
            platform: .ios
        )
    }

    private func write(_ text: String, to file: String, locale: String, in root: URL) throws {
        let directory = root.appendingPathComponent(locale)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: directory.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    @Test("MetadataAction push rejects unusable input before any request")
    func pushRejectsUnusableInput() async throws {
        let (client, stub) = try makeClient(responses: [])
        defer { stub.invalidate() }

        let empty = try TemporaryDirectory()
        defer { try? empty.remove() }

        let fileAsDirectory = try TemporaryDirectory()
        defer { try? fileAsDirectory.remove() }
        let filePath = fileAsDirectory.url.appendingPathComponent("metadata")
        try "x".write(to: filePath, atomically: true, encoding: .utf8)

        let invalidSecond = try TemporaryDirectory()
        defer { try? invalidSecond.remove() }
        try write("Name", to: "name.txt", locale: "en-US", in: invalidSecond.url)
        try write("Nom", to: "name.txt", locale: "fr-FR", in: invalidSecond.url)
        try FileManager.default.createDirectory(
            at: invalidSecond.url.appendingPathComponent("fr-FR/description.txt"), withIntermediateDirectories: true)

        let allEmpty = try TemporaryDirectory()
        defer { try? allEmpty.remove() }
        try write("  \n", to: "name.txt", locale: "en-US", in: allEmpty.url)

        let directories = [empty.url, filePath, invalidSecond.url, allEmpty.url]
        for directory in directories {
            await #expect(throws: ShipItError.self) {
                _ = try await MetadataAction().run(
                    with: .init(push: true, directory: directory.path),
                    context: pushContext(client: client, directory: directory))
            }
        }

        do {
            _ = try await MetadataAction().run(
                with: .init(push: true, directory: invalidSecond.url.path),
                context: pushContext(client: client, directory: invalidSecond.url))
            Issue.record("Expected push to throw")
        } catch let error as ShipItError {
            #expect(error.localizedDescription.contains("fr-FR/description.txt"))
            #expect(!error.localizedDescription.contains("Nom"))
        }
        #expect(stub.requests.isEmpty)
    }

    @Test("MetadataAction push rejects a file with an unfilled variable before any request")
    func pushRejectsUnfilledVariable() async throws {
        let (client, stub) = try makeClient(responses: [])
        defer { stub.invalidate() }
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write("Name", to: "name.txt", locale: "en-US", in: scratch.url)
        try write("Neu: ${NOTES}", to: "release_notes.txt", locale: "de-DE", in: scratch.url)

        let error = await #expect(throws: ShipItError.self) {
            _ = try await MetadataAction().run(
                with: .init(push: true, directory: scratch.url.path), context: pushContext(client: client, directory: scratch.url))
        }
        let message = try #require(error).localizedDescription
        #expect(message.contains("de-DE/release_notes.txt"))
        #expect(message.contains("NOTES"))
        #expect(!message.contains("Neu"))
        #expect(stub.requests.isEmpty)
    }

    @Test("MetadataAction push result reports version without submission")
    func pushResultWithoutSubmission() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write("Nom", to: "name.txt", locale: "fr-FR", in: scratch.url)

        let (client, stub) = try makeClient(responses: [
            .json(["data": [["id": "app-1", "attributes": ["bundleId": "com.example.app", "name": "Example"]]]]),
            .json(["data": [["id": "version-1", "attributes": ["versionString": "1.2.3", "appVersionState": "PREPARE_FOR_SUBMISSION"]]]]),
            .json(["data": [["id": "app-info-1", "attributes": ["state": "PREPARE_FOR_SUBMISSION"]]]]),
            .json(["data": []]),
            .json(["data": ["id": "loc-new", "attributes": ["locale": "fr-FR", "name": "Nom"]]]),
        ])
        defer { stub.invalidate() }

        let result = try await MetadataAction().run(
            with: .init(push: true, directory: scratch.url.path),
            context: pushContext(client: client, directory: scratch.url))

        #expect(result.appStoreVersionID == "version-1")
        #expect(result.submittedForReview == false)
        #expect(result.reviewSubmissionID == nil)
    }

    @Test("MetadataAction push result reports submission")
    func pushResultWithSubmission() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write("Release Name", to: "name.txt", locale: "en-US", in: scratch.url)

        let (client, stub) = try makeClient(responses: submissionResponses(finalResponse: .json(["data": ["id": "review-1"]])))
        defer { stub.invalidate() }

        let result = try await MetadataAction().run(
            with: .init(push: true, directory: scratch.url.path, submitForReview: true),
            context: pushContext(client: client, directory: scratch.url, submit: true))

        #expect(result.appStoreVersionID == "version-1")
        #expect(result.submittedForReview)
        #expect(result.reviewSubmissionID == "review-1")
        // The synced version is submitted by id; versions are listed once, for the push.
        #expect(stub.requests.filter { $0.url?.path == "/v1/apps/app-1/appStoreVersions" }.count == 1)
        #expect(stub.requests.contains { $0.httpMethod == "GET" && $0.url?.path == "/v1/appStoreVersions/version-1" })
    }

    @Test("MetadataAction names the synced version's state when it cannot be submitted")
    func pushedVersionNotSubmittable() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write("Release Name", to: "name.txt", locale: "en-US", in: scratch.url)

        let waiting = StubResponse.json([
            "data": ["id": "version-1", "attributes": ["appVersionState": "WAITING_FOR_REVIEW"]]
        ])
        let (client, stub) = try makeClient(
            responses: submissionResponses(syncedVersion: waiting, finalResponse: .json(["data": ["id": "review-1"]])))
        defer { stub.invalidate() }

        let error = try #require(
            await #expect(throws: ShipItError.self) {
                _ = try await MetadataAction().run(
                    with: .init(push: true, directory: scratch.url.path, submitForReview: true),
                    context: pushContext(client: client, directory: scratch.url, submit: true))
            })
        #expect(error.exitCode == 2)
        #expect(error.localizedDescription.contains("WAITING_FOR_REVIEW"))
        #expect(stub.requests.last?.httpMethod == "GET")
    }

    @Test("MetadataAction keeps the version reader's own error")
    func versionReaderError() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write("Release Name", to: "name.txt", locale: "en-US", in: scratch.url)
        // No versions yet, so the push asks ShipIt for one. An xcconfig source with no path fails on any machine,
        // unlike the default source, which searches the working directory for an Info.plist.
        let (client, stub) = try makeClient(responses: [
            .json(["data": [["id": "app-1", "attributes": ["bundleId": "com.example.app"]]]]),
            .json(["data": []]),
        ])
        defer { stub.invalidate() }
        let context = ActionContext(
            shell: ActionContext.mock(executor: MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 1) }).shell,
            logger: .forType(subsystem: "ShipItSwiftyTests", MetadataAction.self),
            config: ResolvedConfig(bundleID: "com.example.app", versioningSource: "xcconfig"),
            appStoreConnect: client,
            platform: .ios
        )

        let direct = try #require(
            await #expect(throws: (any Error).self) { _ = try await VersionBumper(context: context).readVersion() })
        let error = try #require(
            await #expect(throws: ShipItError.self) {
                _ = try await MetadataAction().run(
                    with: .init(push: true, directory: scratch.url.path), context: context)
            })
        #expect(direct is ShipItError)
        #expect(error.localizedDescription == direct.localizedDescription)
    }

    @Test("MetadataAction push surfaces a submission API error after a successful sync")
    func pushSubmissionFailureSurfaces() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write("Release Name", to: "name.txt", locale: "en-US", in: scratch.url)

        let (client, stub) = try makeClient(
            responses: submissionResponses(finalResponse: .error(statusCode: 409, body: "{\"errors\":[]}")))
        defer { stub.invalidate() }

        let error = try #require(
            await #expect(throws: ShipItError.self) {
                _ = try await MetadataAction().run(
                    with: .init(push: true, directory: scratch.url.path, submitForReview: true),
                    context: pushContext(client: client, directory: scratch.url, submit: true))
            })
        guard case .apiError(409, let message) = error else {
            Issue.record("unexpected \(error)")
            return
        }
        #expect(error.exitCode == 30)
        #expect(message.contains("Failed to submit the review submission."))
        #expect(message.contains("created review submission review-1"))
        #expect(stub.requests.last?.url?.path == "/v1/reviewSubmissions/review-1")
    }

    private static let submittableVersion = StubResponse.json([
        "data": ["id": "version-1", "attributes": ["appVersionState": "PREPARE_FOR_SUBMISSION"]]
    ])

    private func submissionResponses(
        syncedVersion: StubResponse = submittableVersion, finalResponse: StubResponse
    ) -> [StubResponse] {
        [
            .json(["data": [["id": "app-1", "attributes": ["bundleId": "com.example.app", "name": "Example"]]]]),
            .json(["data": [["id": "version-1", "attributes": ["versionString": "1.2.3", "appVersionState": "PREPARE_FOR_SUBMISSION"]]]]),
            .json(["data": [["id": "app-info-1", "attributes": ["state": "PREPARE_FOR_SUBMISSION"]]]]),
            .json(["data": [["id": "info-loc-1", "attributes": ["locale": "en-US", "name": "Old"]]]]),
            .json(["data": ["id": "info-loc-1", "attributes": ["locale": "en-US", "name": "Release Name"]]]),
            syncedVersion,
            // Draft submissions, none.
            .json(["data": []]),
            .json(["data": ["id": "version-1", "attributes": ["versionString": "1.2.3", "appVersionState": "PREPARE_FOR_SUBMISSION"]]]),
            .json(["data": ["id": "review-1"]]),
            .json(["data": ["id": "item-1"]]),
            finalResponse,
        ]
    }
}

#endif
