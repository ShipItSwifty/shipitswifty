#if os(macOS)
import AppStoreConnectKit
import Foundation
import Logging
import MobileCore
import SwiftyShell
import Testing

@testable import ShipItCLI
@testable import ShipItKit

@Suite("TestFlightCommand")
struct TestFlightCommandTests {
    @Test("Flags reach the action, and absent ones leave the Shipfile's values in charge")
    func options() throws {
        let given = try TestFlightCommand.parse(["--groups", "Public Beta", "--changelog", "Fixes", "--distribute-external"]).makeOptions()
        #expect(given.distributeExternal == true)
        #expect(given.changelog == "Fixes")
        #expect(given.groups == ["Public Beta"])

        let absent = try TestFlightCommand.parse([]).makeOptions()
        #expect(absent.distributeExternal == nil)
        #expect(absent.changelog == nil)
        #expect(absent.groups == nil)
    }

    @Test("A dry run names everything the step would do, and refuses what a run would")
    func dryRun() async throws {
        let config = ResolvedConfig(
            bundleID: "com.example.app", distributeExternal: true, testFlightGroups: ["Public Beta"], platform: .ios)
        let context = ActionContext(
            shell: ShellContext(), logger: Logger(label: "test"), config: config,
            appStoreConnect: AppStoreConnectClient(keyID: "KEY", issuerID: "issuer", privateKeyData: Data()), platform: .ios)

        let options = try TestFlightCommand.parse(["--ipa", "/missing/App.ipa", "--changelog", "Fixes"]).makeOptions()
        let plan = try await TestFlightAction.plan(options: options, context: context)
        #expect(
            TestFlightCommand.dryRunMessage(for: plan)
                == "Would upload '/missing/App.ipa' (not found) to TestFlight, set What to Test, submit it for beta app review, distribute it to: Public Beta"
        )
        let payload = try TestFlightCommand.dryRunPayload(for: plan)
        #expect(payload["distributeExternal"] == .bool(true))
        #expect(payload["changelog"] == .string("Fixes"))
        #expect(payload["ipaExists"] == .bool(false))

        let refused = try TestFlightCommand.parse(["--groups", "Public Beta", "--skip-waiting"]).makeOptions()
        await #expect(throws: ShipItError.self) { try await TestFlightAction.plan(options: refused, context: context) }
    }
}
#endif
