import MobileDevices

extension DeviceClaimStore {
    /// The start of every owner label ShipIt writes, by which it knows its own claims.
    static let shipItOwner = "shipit"

    /// The claim that keeps ShipIt off `deviceID`, or `nil` when ``acquire(platform:deviceID:deviceName:owner:holderPID:now:)``
    /// may take the device.
    ///
    /// The store retires any expired or abandoned claim. ShipIt lets it do that only for a claim of a ShipIt run whose
    /// process is gone. Another tool's claim always stands, because what that tool started may still be running.
    func blockingClaim(forDevice deviceID: String) -> DeviceClaim? {
        allIncludingExpired().first { claim in
            claim.deviceID == deviceID && !(claim.owner?.hasPrefix(Self.shipItOwner) == true && isAbandoned(claim))
        }
    }
}
