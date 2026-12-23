# Release and developer experience follow-ups

Open work left after the store release hardening round (metadata direction and validation, Play
preview and artifact hand-off, screenshot clearing, evidence redaction, typed tool wrappers).
Each item was checked against `main` and the pinned package versions on 2026-12-22. Remove an item
when it ships, and delete this file when the list is empty.

## Ready to do in this repository

### Typed LLVM coverage commands

`TestResults/SwiftPMCoverage.swift` builds `llvm-profdata merge` and `llvm-cov export` arguments by
hand. The pinned `cli-wrappers` 0.3.0 has both (`LLVMProfdataKit`, `LLVMCov.export`), so this breaks
hard rule 2 with no upstream blocker.

- Add the two products to `ShipItKit` and replace the private `llvm(_:_:shell:)` helper.
- Keep `xcrun` on macOS and direct tools on Linux, multiple test products (`-object`), and coverage
  captured before any rerun.
- Assert that the argv is unchanged, then update `agent-skills/verify-linux`.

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

### Play track conflicts (`google-play-store-mcp`)

The kit has an off-by-default check for a draft, staged or halted release on the track
(`rejectUnfinishedReleases`). ShipIt does not expose it yet: it needs a `play-store` option and
Shipfile key. What `setTrack` does to the releases it omits is still not verified against Google Play.

## Deferred

Real but small or unproven. Pick one up when the trigger applies.

| Item | Current state | Trigger |
| --- | --- | --- |
| Reuse `FlutterBuilder` from `mobile-kits` | `Build` and `Archive` call `Flutter` directly and return conventional paths | Output and option parity verified on a real Flutter project |
| Process inspection in `MobileDevices` | `SimulatorLease` runs `ps` itself | Upstream work on device claims |
| Git and version-probe wrappers | `GitCLI` and `DoctorCommand` build commands by hand | A wrapper product exists for them |
| `flutter-setup` playbook and quickstart | No playbook or quickstart | Steps verified on a Flutter project |
| AI platform fallback | `autoDetectAIPlatform` answers iOS when it cannot tell | Aligning `ai`, `generate`, `doctor` and `ShipfileSuggester` detection |
