# Release Checklist

Use this checklist for each public release. Replace `<version>` with the semantic version being released, for example `0.2.0`.

## Before Tagging

- Confirm the `<version>` tag is correct. (`shipit --version` is stamped from the tag by the
  release workflow; the literal in `Sources/CLI/ShipItCLI.swift` is only a dev fallback.)
- Confirm the repository is clean with `git status --short`.
- Confirm there are no conflicting tags or existing release drafts. The publish job refuses to replace an existing release.
- Confirm `shipitswifty/shipitswifty` is public.
- Confirm `maniramezan/SwiftyShell` is public or otherwise fetchable by SwiftPM consumers.
- For a tagged ShipItKit release, confirm each dependency resolves from a version tag.
  Resolve and build a separate Swift package that depends on the candidate version and imports
  `ShipItKit`. A successful build from the ShipItSwifty checkout alone does not verify this.
- Run release build and blocking tests:

```bash
swift build -c release
swift test --enable-code-coverage --skip IntegrationTests
swift test --filter FlutterFixtureIntegrationTests
swift test --filter ReactNativeFixtureIntegrationTests
swift test --filter KMPFixtureIntegrationTests
.build/release/shipit --version
```

Optional real-toolchain e2e smoke checks:

```bash
SHIPIT_E2E=1 swift test --filter FlutterE2ETests
SHIPIT_E2E=1 swift test --filter ReactNativeE2ETests
```

- Confirm the Android quickstart commands still parse via `swift test --filter DocumentationCommandTests`.
- Smoke-test representative AndroidCLI commands without mutating the local SDK or devices:

```bash
.build/release/shipit android-cli info
.build/release/shipit android-cli skills list --long
```

## Tagging

ShipItSwifty uses plain semantic-version tags:

```bash
git tag <version>
git push origin <version>
```

## After Tagging

- The release workflow publishes the GitHub Release. The Homebrew tap then picks up the
  release on its own schedule. To update the tap immediately, dispatch **Update Formula**
  in `ShipItSwifty/homebrew-tap` with the new version. See [the Homebrew checklist](homebrew.md#update-the-tap).
- Verify stable Homebrew install:

```bash
brew tap shipitswifty/tap
brew install shipit
brew test shipitswifty/tap/shipit
shipit --version
gh release download <version> --repo shipitswifty/shipitswifty --pattern 'shipit-*.tar.gz' --pattern 'shipit-*-checksums.txt'
shasum -a 256 --check "shipit-<version>-checksums.txt"
gh attestation verify "shipit-<version>-macos-universal.tar.gz" --repo shipitswifty/shipitswifty
gh attestation verify "shipit-<version>-linux-static.tar.gz" --repo shipitswifty/shipitswifty
```

- Verify the GitHub Action downloads this release. `actions/test` fetches
  `shipit-<version>-macos-universal.tar.gz` / `shipit-<version>-linux-static.tar.gz` and
  `shipit-<version>-checksums.txt` by those exact names (`actions/test/scripts/install-shipit.sh`), so a renamed asset
  breaks every pinned user. Run the dogfood workflow's test jobs pinned to the new tag (a throwaway workflow in a
  scratch repo is enough) and confirm the "Install ShipIt" step logs `Downloading ShipIt <version>`, not a source build:

```yaml
- uses: ShipItSwifty/shipitswifty/actions/test@<version>
```

- Replace the `@<version>` placeholder in `actions/test/README.md` examples with the released version if it still shows
  a placeholder.
