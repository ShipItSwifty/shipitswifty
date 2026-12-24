# Homebrew Release Checklist

> Maintainer-only release checklist. Not mirrored in DocC.

Use this checklist when publishing `shipit` to the Homebrew tap.

## Prerequisites

- `shipitswifty/shipitswifty` is public.
- `maniramezan/SwiftyShell` is public or otherwise fetchable by SwiftPM consumers.
- A tap repository exists, for example `shipitswifty/homebrew-tap`.
- Choose a plain semantic version (for example `0.7.0`) and the commit to release.

## Pre-Tag Validation

Run the release build and blocking test suite before tagging:

```bash
swift build -c release
swift test --enable-code-coverage --skip IntegrationTests
swift test --filter FlutterFixtureIntegrationTests
swift test --filter ReactNativeFixtureIntegrationTests
.build/release/shipit --help
```

The checked-in development version is not the pending tag: the release workflow stamps the tag
into `ShipItCLI.swift` in its isolated checkout, then asserts both packaged binaries report that
exact version before publishing them.

Optional real-toolchain e2e smoke checks before tagging:

```bash
SHIPIT_E2E=1 swift test --filter FlutterE2ETests
SHIPIT_E2E=1 swift test --filter ReactNativeE2ETests
```

## Tag the Release

ShipItSwifty uses plain semantic-version tags, not `v`-prefixed tags:

```bash
git tag <version>
git push origin <version>
```

Alternatively, manually run the **Release** workflow on the desired branch or ref and enter
the version. For a new version, the workflow builds the selected commit and creates its tag
when publishing, after both builds succeed. For an existing tag without a release, it builds that tag's commit
regardless of the selected branch. All jobs and release notes use the same resolved commit.

## Update the Tap

The [Homebrew tap repository](https://github.com/ShipItSwifty/homebrew-tap) owns the formula
and updates it from the published macOS and Linux release archives. Its **Update Formula**
workflow checks upstream releases every six hours and uses the tap repository's GitHub token.

After the release assets are available, run the tap workflow manually to update Homebrew
without waiting for the next scheduled run:

```bash
VERSION=0.8.0
gh workflow run update-formula.yml --repo ShipItSwifty/homebrew-tap --field version="$VERSION"
gh run list --repo ShipItSwifty/homebrew-tap --workflow update-formula.yml --limit 3
```

Check that the run succeeds and that the formula points at the new release. If the workflow
fails, follow the manual update instructions in the
[tap's maintainer guide](https://github.com/ShipItSwifty/homebrew-tap/blob/main/AGENTS.md).

## Verify the Published Formula

```bash
brew tap shipitswifty/tap
brew update
brew install shipitswifty/tap/shipit
brew test shipitswifty/tap/shipit
shipit --version
```

If ShipIt is already installed, use `brew upgrade shipitswifty/tap/shipit` in place of the
install command. Compare the reported version with the new release.
