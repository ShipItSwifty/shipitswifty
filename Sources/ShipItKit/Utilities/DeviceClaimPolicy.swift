import Crypto
import Foundation
import MobileDevices

#if canImport(Darwin)
import Darwin
#endif

/// The owner label of a device claim that a ShipIt run holds: `shipit pid 4711 host 1f0c…`.
///
/// Claims may live in a directory that several hosts or containers share, where a pid means something only to the
/// host that wrote it. The label therefore says which host that was.
struct ClaimOwner: Equatable, Sendable {
    /// The process that holds the claim. `nil` in the label of an older ShipIt.
    let pid: Int32?
    /// Where `pid` is valid. `nil` when it is not known.
    let host: String?

    init(pid: Int32, host: String? = Self.currentHost) {
        self.pid = pid
        self.host = host
    }

    /// Reads a label, or returns `nil` when ShipIt did not write it.
    init?(label: String) {
        // Older versions wrote `shipit` for Android and `shipit pid N` for simulators.
        guard let match = label.wholeMatch(of: /shipit(?: pid ([0-9]+)(?: host ([0-9a-f]{12}))?)?/) else { return nil }
        pid = match.output.1.flatMap { Int32($0) }
        host = match.output.2.map(String.init)
    }

    var label: String { "shipit" + (pid.map { " pid \($0)" } ?? "") + (host.map { " host \($0)" } ?? "") }

    /// Identifies the pids this process can see: the Mac, or the running Linux kernel and pid namespace, so two
    /// containers on one machine differ. Hashed, because the label is shown to whoever is refused the device.
    static let currentHost: String? = {
        #if canImport(Darwin)
        var id = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        let status = withUnsafeMutableBytes(of: &id) { bytes in
            bytes.bindMemory(to: UInt8.self).baseAddress.map { gethostuuid($0, &wait) } ?? -1
        }
        guard status == 0 else { return nil }
        let identity = UUID(uuid: id).uuidString
        #else
        guard let boot = try? String(contentsOfFile: "/proc/sys/kernel/random/boot_id", encoding: .utf8),
            let namespace = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/ns/pid")
        else { return nil }
        let identity = boot + namespace
        #endif
        return SHA256.hash(data: Data(identity.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }()
}

extension DeviceClaimStore {
    /// The claim that keeps ShipIt off `deviceID`, or `nil` when ``acquire(platform:deviceID:deviceName:owner:holderPID:now:)``
    /// may take the device.
    ///
    /// The store retires any expired or abandoned claim. ShipIt lets it do that only for a claim of a ShipIt run that
    /// expired, or whose process is gone from this host. Another tool's claim always stands, because what that tool
    /// started may still be running.
    func blockingClaim(forDevice deviceID: String) -> DeviceClaim? {
        allIncludingExpired().first { claim in
            guard claim.deviceID == deviceID else { return false }
            guard let owner = claim.owner.flatMap(ClaimOwner.init(label:)) else { return true }
            let isOfThisHost = owner.host != nil && owner.host == ClaimOwner.currentHost
            return !(claim.isExpired() || isOfThisHost && isAbandoned(claim))
        }
    }
}
