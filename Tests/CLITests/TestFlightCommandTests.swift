#if os(macOS)
import MobileCore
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

    @Test("A dry run names everything the step would do, including Shipfile defaults")
    func dryRun() throws {
        let config = ResolvedConfig(distributeExternal: true, testFlightGroups: ["Public Beta"], platform: .ios)
        let preview = try TestFlightCommand.parse(["--ipa", "App.ipa", "--changelog", "Fixes"]).dryRunPreview(config: config)
        #expect(
            preview.message
                == "Would upload 'App.ipa' to TestFlight, set What to Test, submit it for beta app review, distribute it to: Public Beta")
        #expect(preview.payload["distributeExternal"] == .bool(true))
        #expect(preview.payload["changelog"] == .string("Fixes"))
    }
}
#endif
