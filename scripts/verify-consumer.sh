#!/usr/bin/env bash
# Builds and runs a package outside this repository that depends on ShipItKit, to catch anything that only
# works because of this package's own manifest or test settings.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/Sources/Consumer"

cat >"$scratch/Package.swift" <<MANIFEST
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Consumer",
    platforms: [.macOS(.v26)],
    dependencies: [.package(name: "ShipItSwifty", path: "$root")],
    targets: [
        .executableTarget(name: "Consumer", dependencies: [.product(name: "ShipItKit", package: "ShipItSwifty")])
    ]
)
MANIFEST

cat >"$scratch/Sources/Consumer/main.swift" <<'SOURCE'
import ShipItKit

let names = builtInActionDescriptors().map(\.name)
precondition(names.contains("build"), "ShipItKit registered no build action")
print("ShipItKit consumer: \(names.count) actions")
SOURCE

swift run --package-path "$scratch" Consumer
