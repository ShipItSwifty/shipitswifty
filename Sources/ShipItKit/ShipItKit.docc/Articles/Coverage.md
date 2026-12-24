# Coverage

Read and summarise native iOS and Android coverage artifacts with ``CoverageAction``.

## Overview

ShipItKit does **not** generate coverage data itself — it wraps and normalises the artifacts your platform toolchain already produces:

- **iOS** — `.xcresult` bundles created by `xcodebuild test -enableCodeCoverage YES`.
- **Android** — JaCoCo XML reports created by Gradle's `jacocoTestReport` task.

Both produce identical ``CoverageAction/Result`` shapes, so downstream tooling (PR comment bots, dashboards, CI gates) only has to learn one schema.

## CLI quick reference

On iOS pass the bundle to read. In a workflow, a `coverage` step after a `test` step reads that step's bundle.
Bundles left in `build/` by earlier runs are never picked automatically.

```bash
shipit coverage --xcresult build/Tests.xcresult  # first-party default
shipit coverage --xcresult build/Tests.xcresult --first-party-only --targets  # per-target summary
shipit coverage --xcresult build/Tests.xcresult --files  # per-file breakdown
shipit coverage --xcresult build/Tests.xcresult --format json  # machine-readable
shipit coverage --xcresult build/Tests.xcresult --format markdown  # PR comment / CI summary
shipit coverage --xcresult build/Tests.xcresult --summary  # single overall line
shipit coverage --platform android                          # Android (JaCoCo XML)
shipit coverage --platform android \
                --report ./app/build/reports/jacoco/test/jacocoTestReport.xml
shipit coverage --xcresult build/Tests.xcresult --include-target MyFeatureKit  # explicit include
shipit coverage --xcresult build/Tests.xcresult --exclude-target GoogleSignIn  # explicit exclude
shipit coverage --xcresult build/Tests.xcresult --sort name --limit 10  # alphabetical, capped
```

## First-party filtering

By default, ``CoverageAction`` filters to **first-party targets only** so vendored frameworks, Swift-package dependencies, and test bundles don't dilute the headline number. Override with `--include-target` / `--exclude-target` (CLI) or `includeTargets` / `excludeTargets` (Swift) when you want to broaden or pin the set.

## Output formats

| Format | Use case |
|---|---|
| `text` (default) | Terminal-friendly summary |
| `markdown` | Drop into a PR comment or CI step summary |
| `json` | Stable shape for dashboards, gates, agents |

JSON example (truncated):

```json
{
  "action": "coverage",
  "status": "success",
  "payload": {
    "overallLineCoverage": 78.4,
    "platform": "ios",
    "runner": "xcodebuild",
    "modules": [
      { "name": "MyAppKit", "lineCoverage": 84.1, "lines": 4210, "covered": 3540 },
      { "name": "MyApp",    "lineCoverage": 67.2, "lines": 1880, "covered": 1264 }
    ]
  }
}
```

## Programmatic use

```swift
// iOS
let result = try await CoverageAction().run(
    with: .init(firstPartyOnly: true, format: .text, xcresultPath: "./build/Tests.xcresult"),
    context: context
)
print("Overall: \(result.overallLineCoverage)%")

// Android — explicit report path
let result = try await CoverageAction().run(
    with: .init(reportPath: "./app/build/reports/jacoco/test/jacocoTestReport.xml"),
    context: androidContext
)
for module in result.modules {
    print("\(module.name): \(module.lineCoverage)%")
}
```

## CI integration

Coverage is most useful when wired into your PR feedback loop:

```bash
shipit test --code-coverage --result-bundle-path build/Tests.xcresult
shipit coverage --xcresult build/Tests.xcresult --format markdown >> "$GITHUB_STEP_SUMMARY"
shipit coverage --xcresult build/Tests.xcresult --format json --summary
```

For a hard CI gate:

```bash
THRESHOLD=70
ACTUAL=$(shipit coverage --xcresult build/Tests.xcresult --format json --summary | jq '.payload.overallLineCoverage')
if (( $(echo "$ACTUAL < $THRESHOLD" | bc -l) )); then
  echo "Coverage $ACTUAL% below threshold $THRESHOLD%" >&2
  exit 1
fi
```

## Saved reports and portable formats

`shipit coverage --input-format <format> --report <path>` reads a saved report without a Shipfile:

| Format | Source | Reported `runner` |
|---|---|---|
| `swift` | SwiftPM LLVM JSON | `swift-test` |
| `lcov` | LCOV from `flutter test --coverage` or Jest | `--runner flutter-test` or `jest`; otherwise `unknown` |
| `jacoco`, `kover` | JaCoCo-compatible XML (including Kover) | `gradle` |

Results carry a typed `platform` (`TestPlatform`) and the `runner` whose format they are. A SwiftPM or LCOV
file does not say where the tests ran, so its platform is `unknown`. `--source-root` restricts what counts,
`--exclude-previews` drops SwiftUI preview regions, and `--minimum-coverage` fails below a percentage. Zero
executable lines fail a gate rather than passing it. Reports from different runs are never summed.

SwiftPM writes no coverage file when a test fails. ``SwiftTestAction`` recomputes it from the raw profiles right
after the first attempt, so a flaky first attempt still yields full-suite coverage, not the rerun's subset.
Kotlin/Native and JavaScript coverage are unavailable through these formats.

## See also

- ``CoverageAction``
- ``CoverageTarget``
- ``CoverageFile``
- ``CoverageFormat``
- ``CoverageSort``
- <doc:CIIntegration>
- <doc:OutputFormats>
