#!/bin/sh
# Renders every registered screen (Hourlatch/DevTools/SnapshotScenes.swift) with fresh synthetic
# demo data into PNG files, light and dark – for looking at the UI without touching the real database.
#
# Usage: scripts/snapshots.sh [scene-prefix,scene-prefix ...]
#   e.g. scripts/snapshots.sh menubar,main-today
#
# Environment overrides: PTT_SNAPSHOT_DERIVED_DATA, PTT_SNAPSHOT_WORKDIR, PTT_SNAPSHOT_OUT, PTT_SNAPSHOT_TIMEOUT.
# Uses its own database and backup folder under the work dir (recreated on every run); the app never starts
# capturing in this mode (no monitor, no permission prompts, no local AI).
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${PTT_SNAPSHOT_DERIVED_DATA:-/tmp/hourlatch/dd-snap}"
WORK="${PTT_SNAPSHOT_WORKDIR:-/tmp/hourlatch/ptt-demo}"
OUT="${PTT_SNAPSHOT_OUT:-/tmp/hourlatch/ptt-snapshots/screens}"
TIMEOUT="${PTT_SNAPSHOT_TIMEOUT:-90}"
SCENES="${1:-}"

case "$WORK" in
  ""|"/"|"$HOME"|"$HOME/") echo "Refusing work dir '$WORK'"; exit 1 ;;
esac
mkdir -p "$(dirname "$DERIVED")"

echo "Building (derived data: $DERIVED) …"
if ! xcodebuild -project "$ROOT/Hourlatch.xcodeproj" -scheme "Hourlatch" \
    -configuration Debug -derivedDataPath "$DERIVED" build >"$DERIVED.build.log" 2>&1; then
  grep -E "error:" "$DERIVED.build.log" | head -40 || true
  echo "Build failed – full log: $DERIVED.build.log"
  exit 1
fi

APP="$DERIVED/Build/Products/Debug/Hourlatch.app"
BIN="$APP/Contents/MacOS/Hourlatch"
[ -x "$BIN" ] || { echo "App binary not found: $BIN"; exit 1; }

# Fresh demo database and output folder on every run.
rm -rf "$WORK" "$OUT"
mkdir -p "$WORK" "$OUT"

echo "Rendering into $OUT …"
PTT_DATABASE_PATH="$WORK/demo.sqlite" \
PTT_BACKUP_DIR="$WORK/backups" \
PTT_DEMO_DATA=1 \
PTT_SNAPSHOT_DIR="$OUT" \
PTT_SNAPSHOT_SCENES="$SCENES" \
  "$BIN" &
PID=$!

# Wait for the app to quit by itself, at most $TIMEOUT seconds.
elapsed=0
while kill -0 "$PID" 2>/dev/null; do
  if [ "$elapsed" -ge "$TIMEOUT" ]; then
    echo "Timeout after ${TIMEOUT}s – stopping the app."
    kill "$PID" 2>/dev/null || true
    sleep 1
    kill -9 "$PID" 2>/dev/null || true
    exit 1
  fi
  sleep 1
  elapsed=$((elapsed + 1))
done

status=0
wait "$PID" || status=$?
count="$(find "$OUT" -name '*.png' | wc -l | tr -d ' ')"
echo "Done in ${elapsed}s: $count images in $OUT (exit code $status)"
exit "$status"
