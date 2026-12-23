# Release and developer experience follow-ups

Open work left after the store release hardening round (metadata direction and validation, Play
preview and artifact hand-off, screenshot clearing, evidence redaction, typed tool wrappers).
Each item was checked against `main` and the pinned package versions on 2026-12-22. Remove an item
when it ships, and delete this file when the list is empty.

## Known bugs

Not fixed yet.

- `shipit sign init` reports success when the clone, commit or push of the certificate repository failed.
- A key password that differs from the store password is ignored by PKCS12 keystores, yet `shipit generate` still
  writes it to `.env`.
- The signing integration tests change the real macOS keychain.
- `flutter build ipa` may exit 0 when the export fails. Not reproduced.
- The Flutter fixture no longer builds for iOS.

## Needs an upstream release first

### App Store metadata push (`app-store-connect-mcp`)

ShipIt now rejects empty or unreadable input before calling the kit, and logs a mismatch between the
synced and submitted versions. The kit still:

- reads locale files with `try?` after it has resolved or created the version;
- selects the version and app info with `limit=1`, not by state;
- resolves the version again in `submitForReview` instead of accepting the synced id.

Wanted: a sorted snapshot read before any remote call, selection by state, an accepted version id,
and errors that name the failed phase and what already completed. Then pass the synced id through,
cover the new errors in `mappingASCErrors`, and document recovery.

Whether `limit=1` picks the wrong version for an app with several versions is not verified.

## Deferred

Real but small or unproven. Pick one up when the trigger applies.

| Item | Current state | Trigger |
| --- | --- | --- |
| Play releases omitted from a track update | `play-store` stops at a draft, staged or halted release unless told to replace it. What `setTrack` does to the releases it omits is not verified against Google Play | A Play test app to verify against |
| Reuse `FlutterBuilder` from `mobile-kits` | `Build` and `Archive` call `Flutter` directly and return conventional paths | Output and option parity verified on a real Flutter project |
| Process inspection in `MobileDevices` | `SimulatorLease` runs `ps` itself | Upstream work on device claims |
