#!/bin/sh
# Builds and tests ONE TrackerKit module in isolation (only TrackerCore + the module + its tests),
# so that parallel work on other modules cannot break the build.
# Usage: scripts/test-module.sh TrackerStorage [extra swift test args]
set -eu

MODULE="${1:?usage: test-module.sh <Module> [swift test args]}"
shift
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/TrackerKit"
WORK="${TMPDIR:-/tmp}/ttk-isolated/$MODULE"

rm -rf "$WORK/pkg"
mkdir -p "$WORK/pkg/Sources" "$WORK/pkg/Tests"
ln -s "$KIT/Sources/TrackerCore" "$WORK/pkg/Sources/TrackerCore"
ln -s "$KIT/Sources/$MODULE" "$WORK/pkg/Sources/$MODULE"
if [ -d "$KIT/Tests/${MODULE}Tests" ]; then
  ln -s "$KIT/Tests/${MODULE}Tests" "$WORK/pkg/Tests/${MODULE}Tests"
fi

MODE=""
case "$MODULE" in
  TrackerSystem|TrackerIntelligence) MODE=', swiftSettings: [.swiftLanguageMode(.v5)]' ;;
esac

cat > "$WORK/pkg/Package.swift" <<EOF
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "Isolated$MODULE",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "TrackerCore"),
        .target(name: "$MODULE", dependencies: ["TrackerCore"]$MODE),
        .testTarget(name: "${MODULE}Tests", dependencies: ["$MODULE"]),
    ]
)
EOF

cd "$WORK/pkg"
swift test --scratch-path "$WORK/build" "$@"
