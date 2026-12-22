import Testing

@testable import ShipItKit

@Suite("React Native command fallback")
struct ReactNativeCommandFallbackTests {
    @Test(
        "A missing build command falls back to the native tools",
        arguments: [
            "error: Unknown command 'build-ios'",
            "error: unknown command 'build-android'",
            "react-native depends on @react-native-community/cli for cli commands.",
            "\"build-ios\" is not a recognized command",
        ])
    func missingCommand(log: String) {
        #expect(shouldFallbackFromReactNativeBuildCommand(log: log))
    }

    @Test("A build that failed for another reason does not")
    func ordinaryFailure() {
        #expect(!shouldFallbackFromReactNativeBuildCommand(log: "** BUILD FAILED **\nerror: no such module 'Sample'"))
    }
}
