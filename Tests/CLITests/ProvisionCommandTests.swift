#if os(macOS)
import AppStoreConnectKit
import ArgumentParser
import Foundation
import MobileCore
import TestCommons
import Testing

@testable import ShipItCLI
@testable import ShipItKit

@Suite("ProvisionCommand")
struct ProvisionCommandTests {
    /// Runs the command on a throwaway project. App Store Connect access is refused in a dry run, so a run that
    /// returns normally never tried to contact it.
    private func run(_ arguments: [String]) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let shipfile = scratch.url.appendingPathComponent("Shipfile.yml")
        try Data("platform: ios\napp:\n  scheme: ExampleApp\n  bundle_id: com.example.app\n".utf8).write(to: shipfile)
        try await ProvisionCommand.parse(arguments + ["--shipfile", shipfile.path, "--output", "json"]).run()
    }

    @Test(
        "--dry-run previews every operation without contacting App Store Connect",
        arguments: [
            ["--operation", "register-devices", "--device-udids", "UDID-1"], ["--operation", "create-app-id"],
            ["--operation", "list-devices"], ["--operation", "list-bundle-ids"],
        ])
    func dryRunDoesNotExecute(arguments: [String]) async throws {
        try await run(arguments + ["--dry-run"])
    }

    @Test("--dry-run still rejects a registration without UDIDs")
    func dryRunValidates() async throws {
        await #expect(throws: ExitCode(2)) { try await run(["--operation", "register-devices", "--dry-run"]) }
    }

    @Test("The preview names what would be registered or created")
    func previewContents() throws {
        let config = ResolvedConfig(bundleID: "com.example.app")
        let devices = try ProvisionAction.plan(
            options: .init(operation: .registerDevices, deviceUdids: ["UDID-1", "UDID-2"], deviceNames: ["Example Phone"]), config: config)
        let payload = try ProvisionCommand.dryRunPayload(for: devices)["devices"]?.arrayValue?.compactMap(\.objectValue)
        #expect(payload?.map { $0["udid"]?.stringValue } == ["UDID-1", "UDID-2"])
        #expect(payload?.map { $0["name"]?.stringValue } == ["Example Phone", "UDID-2"])
        #expect(ProvisionCommand.dryRunMessage(for: devices).contains("2 device(s)"))

        let appID = try ProvisionAction.plan(options: .init(operation: .createAppId), config: config)
        #expect(ProvisionCommand.dryRunMessage(for: appID).contains("com.example.app"))
    }
}

@Suite("Dry-run backstop")
struct DryRunBackstopTests {
    private func dryRunContext(_ body: (ActionContext) async throws -> Void) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let shipfile = scratch.url.appendingPathComponent("Shipfile.yml")
        try Data("platform: ios\napp:\n  scheme: ExampleApp\n  bundle_id: com.example.app\n".utf8).write(to: shipfile)
        let config = try await ConfigResolver(environment: Environment(env: [:]))
            .resolve(cliOptions: CLIOptions(dryRun: true), shipfilePath: shipfile.path)
        try await body(try await buildActionContext(config: config))
    }

    @Test("A command without a preview branch cannot reach App Store Connect")
    func storeRequestsAreRefused() async throws {
        try await dryRunContext { context in
            let error = await #expect(throws: ShipItError.self) {
                _ = try await ProvisionAction().run(with: .init(operation: .createAppId), context: context)
            }
            #expect(error?.errorDescription?.contains("dry run") == true)
            #expect(context.ascCredentials == nil)
        }
    }

    @Test("Registered actions refuse to run, also after a workflow override copied the configuration")
    func descriptorsRefuse() async throws {
        try await dryRunContext { context in
            let copies = [context, context.withConfig(context.config.overriding(buildVariant: "debug")), context.withGradleProjectDir("x")]
            for copy in copies {
                let git = try #require(builtInActionDescriptors().first { $0.name == "git" })
                let error = await #expect(throws: ShipItError.self) {
                    _ = try await git.runJSON(.object(["operation": .string("push")]), copy)
                }
                #expect(error?.errorDescription?.contains("dry run") == true)
            }
        }
    }
}
#endif
