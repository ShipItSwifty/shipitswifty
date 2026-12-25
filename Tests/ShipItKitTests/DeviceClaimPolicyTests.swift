import Foundation
import MobileDevices
import TestCommons
import Testing

@testable import ShipItKit

@Suite("Which device claims ShipIt takes over")
struct DeviceClaimPolicyTests {
    /// Higher than any pid the system hands out, so no process has it.
    private static let dead: Int32 = 2_000_000_000

    private func isBlocked(owner: String?, pid: Int32 = dead, age: TimeInterval = 0) throws -> Bool {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let store = DeviceClaimStore(directory: scratch.url, ttl: 3600)
        _ = try store.acquire(platform: .android, deviceID: "D", owner: owner, holderPID: pid, now: Date(timeIntervalSinceNow: -age))
        return store.blockingClaim(forDevice: "D") != nil
    }

    @Test("A claim of a gone ShipIt run on this host is taken over, and that of a running one is not")
    func sameHost() throws {
        #expect(try !isBlocked(owner: ClaimOwner(pid: Self.dead).label))
        let alive = ProcessInfo.processInfo.processIdentifier
        #expect(try isBlocked(owner: ClaimOwner(pid: alive).label, pid: alive))
    }

    @Test("A ShipIt claim of another host stands until it expires, although its pid means nothing here")
    func otherHost() throws {
        let owner = ClaimOwner(pid: Self.dead, host: "0123456789ab").label
        #expect(try isBlocked(owner: owner))
        #expect(try !isBlocked(owner: owner, age: 7200))
    }

    @Test("A claim of an older ShipIt, which names no host, stands until it expires", arguments: ["shipit", "shipit pid 2000000000"])
    func olderLabel(owner: String) throws {
        #expect(try isBlocked(owner: owner))
        #expect(try !isBlocked(owner: owner, age: 7200))
    }

    @Test(
        "A label that only starts like ShipIt's belongs to another tool, expired or not",
        arguments: ["shipit-companion", "shipit pid x", "shipit pid 1 host 0123456789ab extra", "shipitter", nil])
    func otherTools(owner: String?) throws {
        #expect(try isBlocked(owner: owner))
        #expect(try isBlocked(owner: owner, age: 7200))
    }

    @Test("The host is known, stays the same, and is not readable from the label")
    func hostIdentity() throws {
        let host = try #require(ClaimOwner.currentHost)
        #expect(host == ClaimOwner.currentHost)
        #expect(host.count == 12)
        #expect(ClaimOwner(label: ClaimOwner(pid: 7).label) == ClaimOwner(pid: 7))
    }
}
