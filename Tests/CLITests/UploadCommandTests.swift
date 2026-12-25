#if os(macOS)
import AppStoreConnectKit
import Foundation
import Logging
import MobileCore
import SwiftyShell
import Testing

@testable import ShipItCLI
@testable import ShipItKit

@Suite("UploadCommand")
struct UploadCommandTests {
    @Test("An upload dry run reports whether and how it submits for review")
    func uploadDryRunReportsSubmission() async throws {
        func preview(_ arguments: [String], _ config: ResolvedConfig) async throws -> (message: String, payload: [String: JSONValue]) {
            let context = ActionContext(
                shell: ShellContext(), logger: Logger(label: "test"), config: config,
                appStoreConnect: AppStoreConnectClient(keyID: "KEY", issuerID: "issuer", privateKeyData: Data()), platform: .ios)
            let options = try UploadCommand.parse(["--ipa", "/missing/App.ipa"] + arguments).makeOptions()
            let plan = try await UploadAction.plan(options: options, context: context)
            return (UploadCommand.dryRunMessage(for: plan), try UploadCommand.dryRunPayload(for: plan))
        }
        let config = ResolvedConfig(bundleID: "com.example.app", platform: .ios)

        let submitting = try await preview(["--submit-for-review", "--phased-release"], config)
        #expect(submitting.payload["ipa"] == .string("/missing/App.ipa"))
        #expect(submitting.payload["ipaExists"] == .bool(false))
        #expect(submitting.payload["submitForReview"] == .bool(true))
        #expect(submitting.payload["phasedRelease"] == .bool(true))
        #expect(submitting.payload["automaticRelease"] == .bool(false))
        #expect(submitting.message.contains("submit"))
        #expect(submitting.message.contains("phased"))
        #expect(submitting.message.contains("by hand"))

        let upload = try await preview([], config)
        #expect(upload.payload["submitForReview"] == .bool(false))
        #expect(upload.message == "Would upload '/missing/App.ipa' (not found)")

        let inherited = try await preview(
            [],
            ResolvedConfig(
                bundleID: "com.example.app", submitForReview: true, automaticRelease: true, phasedRelease: true, platform: .ios))
        #expect(inherited.payload["submitForReview"] == .bool(true))
        #expect(inherited.payload["phasedRelease"] == .bool(true))
        #expect(inherited.payload["automaticRelease"] == .bool(true))

        let unsubmitted = try await preview([], ResolvedConfig(bundleID: "com.example.app", phasedRelease: true, platform: .ios))
        #expect(unsubmitted.payload["phasedRelease"] == .bool(false), "nothing is released without a submission")

        await #expect(throws: ShipItError.self) { try await preview([], ResolvedConfig(platform: .ios)) }
    }
}
#endif
