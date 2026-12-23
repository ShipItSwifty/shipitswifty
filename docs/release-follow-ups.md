# Release and developer experience follow-ups

Open work left after the store release hardening round (metadata direction and validation, Play
preview and artifact hand-off, screenshot clearing, evidence redaction, typed tool wrappers).
Each item was checked against `main` and the pinned package versions on 2026-12-22. Remove an item
when it ships, and delete this file when the list is empty.

## Deferred

Real but small or unproven. Pick one up when the trigger applies.

| Item | Current state | Trigger |
| --- | --- | --- |
| Play releases omitted from a track update | `play-store` stops at a draft, staged or halted release unless told to replace it. What `setTrack` does to the releases it omits is not verified against Google Play | A Play test app to verify against |
| Reuse `FlutterBuilder` from `mobile-kits` | `Build` and `Archive` call `Flutter` directly and return conventional paths | Output and option parity verified on a real Flutter project |
| Process inspection in `MobileDevices` | `SimulatorLease` runs `ps` itself | Upstream work on device claims |
| Git and version-probe wrappers | `GitCLI` and `DoctorCommand` build commands by hand | A wrapper product exists for them |
| `flutter-setup` playbook and quickstart | No playbook or quickstart | Steps verified on a Flutter project |
| AI platform fallback | `autoDetectAIPlatform` answers iOS when it cannot tell | Aligning `ai`, `generate`, `doctor` and `ShipfileSuggester` detection |
