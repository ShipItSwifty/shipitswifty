#if os(macOS)
import Testing

@testable import ShipItKit

@Suite("Action platform restrictions")
struct ActionPlatformRestrictionTests {
    @Test("Validation on any host restricts the same actions the runtime registry does")
    func restrictionsMatchRegistry() {
        let registered = Dictionary(
            uniqueKeysWithValues: builtInActionDescriptors().compactMap { action in action.platforms.map { (action.name, $0) } }
        ).filter { $0.value.count == 1 }
        #expect(platformRestrictions == registered)
    }
}
#endif
