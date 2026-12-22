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

### Keep fixture evidence when a real-tool test fails

The iOS fixture test failed once in CI with one of its two test plans missing, and passed on a
re-run. The cause is unknown: `withFixtureCopy` deletes the temporary project, including its test
evidence, so the CI artifact holds only the outer `swift test` run. On failure, copy the fixture's
evidence into the outer run's artifact directory before cleanup.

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

### Play track conflicts and uncertain commits (`google-play-store-mcp`)

`assignToTrack` sends a single release to `setTrack`. What that does to other draft, staged or
completed releases on the track is not verified, so start with stubbed fixtures for those states.

Wanted: an opt-in conflict check inside the same edit, and distinct errors for upload, track
assignment, commit and a lost commit response, with no automatic retry after an uncertain commit.
Then map them in `GooglePlayErrorBridge.swift`, report package, track and version code for
reconciliation, and extend the website's release troubleshooting guide.

## Deferred

Real but small or unproven. Pick one up when the trigger applies.

| Item | Current state | Trigger |
| --- | --- | --- |
| Reuse `FlutterBuilder` from `mobile-kits` | `Build` and `Archive` call `Flutter` directly and return conventional paths | Output and option parity verified on a real Flutter project |
| One React Native fallback classifier | `shouldFallbackFromReactNativeBuildCommand` is duplicated in `Build` and `Archive` | The next change that touches both |
| Process inspection in `MobileDevices` | `SimulatorLease` runs `ps` itself | Upstream work on device claims |
| Git and version-probe wrappers | `GitCLI` and `DoctorCommand` build commands by hand | A wrapper product exists for them |
| `flutter-setup` playbook and quickstart | No playbook or quickstart | Steps verified on a Flutter project |
| AI platform fallback | `autoDetectAIPlatform` answers iOS when it cannot tell | Aligning `ai`, `generate`, `doctor` and `ShipfileSuggester` detection |
| JSON encoding failures | `JSONFormatter.printResult` reports success with a null payload | Any result that can fail to encode |
