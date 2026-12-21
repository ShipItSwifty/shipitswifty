import Foundation
import MobileCore
import Testing
import XcodeBuildKit

@testable import ShipItKit

/// Pure selection over `xcodebuild -showdestinations` rows. The fixtures follow the shape Xcode 27.3 prints;
/// identifiers and device names are fictional.
@Suite("XcodeDestinationSelection")
struct XcodeDestinationSelectionTests {

    /// The Mac listed once per variant under one identifier, the generic rows, and simulators.
    static let xcodeListing = """
        \tDestinations compatible with the "ExampleApp" scheme:
        \t\t{ platform:macOS, arch:arm64, id:MAC-1, name:My Mac }
        \t\t{ platform:macOS, arch:arm64, variant:Mac Catalyst, id:MAC-1, name:My Mac }
        \t\t{ platform:macOS, arch:arm64, variant:Designed for [iPad,iPhone], id:MAC-1, name:My Mac }
        \t\t{ platform:iOS, arch:arm64, id:DEVICE-1, name:Example Phone }
        \t\t{ platform:iOS, id:dvtdevice-DVTiPhonePlaceholder-iphoneos:placeholder, name:Any iOS Device }
        \t\t{ platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder-iphonesimulator:placeholder, name:Any iOS Simulator Device }
        \t\t{ platform:macOS, name:Any Mac }
        \t\t{ platform:macOS, variant:Mac Catalyst, name:Any Mac }
        \t\t{ platform:iOS Simulator, arch:arm64, id:SIM-PAD, OS:27.3, name:iPad Air 11-inch (M4) }
        \t\t{ platform:iOS Simulator, arch:arm64, id:SIM-17, OS:27.3, name:iPhone 17 }
        \t\t{ platform:iOS Simulator, arch:arm64, id:SIM-PRO, OS:27.3, name:iPhone 18 Pro }
        \t\t{ platform:iOS Simulator, arch:x86_64, id:SIM-PRO, OS:27.3, name:iPhone 18 Pro }
        \t\t{ platform:iOS Simulator, arch:arm64, id:SIM-OLD, OS:26.4, name:iPhone 18 Pro }
        \t\t{ platform:tvOS Simulator, arch:arm64, id:SIM-TV, OS:27.3, name:Apple TV }
        """

    static var rows: [XcodeBuildDestination] { XcodeBuildDestination.parse(xcodeListing) }

    @Test("Concrete simulators collapse rows that share an identifier and skip generic, Mac and device rows")
    func simulatorsCollapseDuplicateArchitectures() {
        let simulators = XcodeDestinationSelection.simulators(in: Self.rows, platform: .iOSSimulator)
        #expect(simulators.map(\.udid) == ["SIM-PAD", "SIM-17", "SIM-PRO", "SIM-OLD"])
    }

    @Test("A chosen simulator is passed by platform and identifier only, without arch or variant")
    func simulatorSpecifierIsIDOnly() throws {
        let simulator = try #require(XcodeDestinationSelection.rankedIPhoneSimulators(in: Self.rows).first)
        #expect(simulator.specifier.value == "platform=iOS Simulator,id=SIM-PRO")
    }

    @Test("iPhone simulators rank newest OS first, then Pro models, then name, then identifier")
    func iPhoneRanking() {
        let rows = XcodeBuildDestination.parse(
            """
            { platform:iOS Simulator, arch:arm64, id:SIM-B, OS:27.3, name:iPhone 17 }
            { platform:iOS Simulator, arch:arm64, id:SIM-A, OS:27.3, name:iPhone 17 }
            { platform:iOS Simulator, arch:arm64, id:SIM-E, OS:27.3, name:iPhone Air }
            { platform:iOS Simulator, arch:arm64, id:SIM-C, OS:26.10, name:iPhone 18 Pro }
            { platform:iOS Simulator, arch:arm64, id:SIM-D, OS:26.9, name:iPhone 18 Pro }
            { platform:iOS Simulator, arch:arm64, id:SIM-F, OS:27.3, name:iPhone 18 Pro Max }
            """)
        let ranked = XcodeDestinationSelection.rankedIPhoneSimulators(in: rows).map(\.udid)
        #expect(ranked == ["SIM-F", "SIM-A", "SIM-B", "SIM-E", "SIM-C", "SIM-D"])
    }

    @Test("A list with only generic rows has no iPhone simulator")
    func genericRowsAreNeverSelected() {
        let rows = XcodeBuildDestination.parse(
            """
            { platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder-iphonesimulator:placeholder, name:Any iOS Simulator Device }
            { platform:macOS, name:Any Mac }
            { platform:macOS, arch:arm64, id:MAC-1, name:My Mac }
            """)
        #expect(XcodeDestinationSelection.rankedIPhoneSimulators(in: rows).isEmpty)
        #expect(XcodeDestinationSelection.listsOnlySimulatorPlaceholders(rows))
    }

    @Test("Placeholder detection: real simulators, or no simulator row at all, are a final answer")
    func placeholderDetection() {
        #expect(!XcodeDestinationSelection.listsOnlySimulatorPlaceholders(Self.rows))
        let macOnly = XcodeBuildDestination.parse("{ platform:macOS, arch:arm64, id:MAC-1, name:My Mac }")
        #expect(!XcodeDestinationSelection.listsOnlySimulatorPlaceholders(macOnly))
        #expect(!XcodeDestinationSelection.listsOnlySimulatorPlaceholders([]))
    }

    @Test("A named simulator listed once per architecture resolves to its one identifier")
    func namedSimulatorWithDuplicateArchitectures() throws {
        let udid = try XcodeDestinationSelection.simulatorUDID(
            for: "platform=iOS Simulator,name=iPhone 18 Pro,OS=27.3", in: Self.rows)
        #expect(udid == "SIM-PRO")
    }

    @Test("A requested arch narrows the rows it matches")
    func requestedArchitecture() throws {
        let udid = try XcodeDestinationSelection.simulatorUDID(
            for: "platform=iOS Simulator,arch=x86_64,name=iPhone 18 Pro", in: Self.rows)
        #expect(udid == "SIM-PRO")
    }

    @Test("OS=latest picks the newest listed runtime")
    func latestOS() throws {
        let udid = try XcodeDestinationSelection.simulatorUDID(
            for: "platform=iOS Simulator,name=iPhone 18 Pro,OS=latest", in: Self.rows)
        #expect(udid == "SIM-PRO")
    }

    @Test("A name that matches simulators on two runtimes is ambiguous")
    func ambiguousName() {
        #expect {
            _ = try XcodeDestinationSelection.simulatorUDID(for: "platform=iOS Simulator,name=iPhone 18 Pro", in: Self.rows)
        } throws: { error in
            guard case ShipItError.invalidConfiguration(let reason) = error else { return false }
            return reason.contains("Ambiguous simulator destination") && reason.contains("SIM-PRO") && reason.contains("SIM-OLD")
        }
    }

    @Test("No matching simulator, a non-simulator platform, or an explicit id need no match")
    func nonMatchingRequests() throws {
        #expect(try XcodeDestinationSelection.simulatorUDID(for: "platform=iOS Simulator,name=iPhone 99", in: Self.rows) == nil)
        #expect(try XcodeDestinationSelection.simulatorUDID(for: "platform=macOS,arch=arm64", in: Self.rows) == nil)
        #expect(try XcodeDestinationSelection.simulatorUDID(for: "generic/platform=iOS Simulator", in: Self.rows) == nil)
        #expect(try XcodeDestinationSelection.simulatorUDID(for: "platform=iOS Simulator,id=SIM-X", in: []) == "SIM-X")
        #expect(try XcodeDestinationSelection.simulatorUDID(for: "platform=tvOS Simulator,name=Apple TV", in: Self.rows) == "SIM-TV")
    }

    @Test("Simulator destinations are recognised by platform, concrete or generic")
    func simulatorDestinationClassification() {
        #expect(XcodeDestinationSelection.isSimulatorDestination("platform=iOS Simulator,id=SIM-1"))
        #expect(XcodeDestinationSelection.isSimulatorDestination("generic/platform=iOS Simulator"))
        #expect(XcodeDestinationSelection.isSimulatorDestination("platform=visionOS Simulator,name=Apple Vision Pro"))
        #expect(!XcodeDestinationSelection.isSimulatorDestination("platform=iOS,id=DEVICE-1"))
        #expect(!XcodeDestinationSelection.isSimulatorDestination("platform=macOS,arch=arm64,variant=Mac Catalyst"))
        #expect(!XcodeDestinationSelection.isSimulatorDestination("id=SIM-1"))
    }

    @Test("A failed discovery becomes invalidConfiguration with the exit status and xcodebuild's output")
    func commandFailureMapping() {
        let failure = MobileKitError.commandFailed(
            command: ["xcodebuild", "-scheme", "ExampleApp", "-quiet", "-showdestinations"],
            exitCode: 65,
            output: "xcodebuild: error: The project named \"ExampleApp\" does not contain a scheme named \"ExampleApp\"."
        )
        let mapped = XcodeDestinationSelection.discoveryError(failure, scheme: "ExampleApp")
        guard case ShipItError.invalidConfiguration(let reason) = mapped else {
            Issue.record("Expected invalidConfiguration, got \(mapped)")
            return
        }
        #expect(reason.contains("Could not list destinations for scheme 'ExampleApp'"))
        #expect(reason.contains("exited 65"))
        #expect(reason.contains("does not contain a scheme named"))
    }

    @Test("A missing xcodebuild becomes missingTool; other errors pass through")
    func otherErrorMapping() {
        let missing = XcodeDestinationSelection.discoveryError(MobileKitError.toolNotFound("xcodebuild"), scheme: "ExampleApp")
        guard case ShipItError.missingTool(let name) = missing else {
            Issue.record("Expected missingTool, got \(missing)")
            return
        }
        #expect(name == "xcodebuild")
        let other = XcodeDestinationSelection.discoveryError(CancellationError(), scheme: "ExampleApp")
        #expect(other is CancellationError)
    }
}
