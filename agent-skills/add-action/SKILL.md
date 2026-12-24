---
name: add-action
description: Add a new ShipItKit Action or change an existing action's Options/Result in ShipItSwifty, keeping the schema catalog, docs, AI-session guidance, CLI, and tests in sync. Use for any change under Sources/ShipItKit/Actions/ that adds, removes, or renames an option, result field, or action.
---

# Add or change a ShipItKit action

`shipit schema` and `shipit ai session` are generated from code that is **not** derived from the
action's `Options` type, so an action change is incomplete until every surface below agrees.

## 1. Implement

- One action per file: `Sources/ShipItKit/Actions/<Name>.swift`, conforming to `Action`.
- `Options: Codable & Sendable` without `CodingKeys`: the decoder converts snake_case keys, and explicit
  snake_case `CodingKeys` never match it, so the option is silently ignored. Spell acronyms the converted way
  (`app_id` → `appId`, `device_udids` → `deviceUdids`). `ActionOptionDecodingTests` checks every option. Every field
  optional unless truly required, with defaults resolved from `context.config` inside `run`.
- `Result: Codable & Sendable`.
- Behaviour comes only from `Options` and `ActionContext` — no globals, no `ProcessInfo` reads in
  the action (resolve environment in `ConfigResolver`).
- Shell work goes through SwiftyShell via the tool wrappers (`context.gradle()`,
  `XcodeBuild(context:)`, `Adb(context:)`, …). If a flag or subcommand is missing, add it to the
  wrapper first, in [`cli-wrappers`](https://github.com/ShipItSwifty/cli-wrappers) (see its `tool-wrapper` skill), instead of hand-building strings.
- ASC calls go through `AppStoreConnectClient`; wrap with `mappingASCErrors { }`. Google Play
  calls wrap with `mappingGoogleErrors { }`.
- DocC comment on the action with a `## Usage` section.

## 2. Register and expose

- Register it in `builtInActionDescriptors()` (`Sources/ShipItKit/Actions/BuiltInActions.swift`) with
  `optionSchema: BuiltInSchemaCatalog.optionSchema(for: <Name>.name)` and, if it has cross-field
  rules, `validationRules:` (see `Sources/ShipItKit/Actions/ActionValidationRules.swift`).
  Unregistered actions are invisible to `shipit run` workflows and `shipit validate yml`.
- Add the Shipfile schema entry in `Sources/ShipItKit/Config/Shipfile.swift`.
- CLI: `Sources/CLI/Commands/<Name>Command.swift` (one command per file) if it is user-invocable.

## 3. Sync every contract surface (same change)

| Surface | What to update |
|---|---|
| `Sources/ShipItKit/Introspection/BuiltInSchemaCatalog.swift` | The action's `actionSchemas()` entry and its `*Options()` helper — every option, with description, default, and example |
| `Sources/ShipItKit/Introspection/AISessionBuilder.swift` | `buildAgentPrompt` / `buildNextAction` / `buildNextQuestion` if agents should use or configure it |
| Generated workflows | `ShipfileSuggester` and `GenerateCommand` if `shipit generate` should emit it |
| `python3 scripts/generate-action-contracts.py` | Run after adding an action or changing a `Result`. It rewrites `Introspection/ActionOutputs.swift` and `docs/action-results.md`; CI fails if they differ |
| `Sources/ShipItKit/Introspection/ActionCapabilities.swift` | The action's possible effects and credential families; an unlisted action reports `unknown` |
| `platformRestrictions` in `BuiltInActions.swift` | A single-platform action, matching its descriptor's `platforms` |
| `docs/features.md` | Feature table row(s) |
| `docs/configuration-reference.md` | Option table if it is Shipfile-configurable |
| Website CLI reference (`ShipItSwifty/website`, `reference/cli-commands.mdx`) | New or renamed CLI surface |
| `docs/agent-index.md` | "Recommending Shipfile changes" if agents should suggest it differently |
| `docs/architecture.md` | Exit-code table if you add or change a `ShipItError` case (also `CLIHelpers.errorSuggestions`) |

### Preview parity and side effects

- A command's `--dry-run` output must come from the same ShipItKit function the action runs, not a
  parallel computation in the CLI, so the preview cannot drift from execution.
- An action that writes to a remote service or deletes files must validate its inputs before its
  first side effect.
- A user-visible change needs a follow-up in the website repository (`ShipItSwifty/website`).

## 4. Test

- `Tests/ShipItKitTests/<Name>ActionTests.swift` with Swift Testing (`@Test`, `#expect`, `#require`).
- Use `makeCaptureExecutor` + `makeTestActionContext` from `Tests/ShipItKitTests/TestSupport.swift`
  and assert the exact commands issued.
- Mock realistic exit codes (a failing `gradlew` exits 1, `xcodebuild` 65), not exit 0 plus failure text.
- Keep Android / config / parsing tests outside `#if os(macOS)` so the Linux CI job runs them.
- Add a schema test if the catalog entry has non-trivial structure (see `IntrospectionTests`).

## 5. Verify

```bash
swift build
swift test --filter ShipItKitTests
swift test --filter CLITests
```

On Linux without a toolchain, use the `verify-linux` skill. Report explicitly which parts
(macOS-only code paths) were not compiled or run.
