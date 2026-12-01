#!/usr/bin/env bash
# Builds the case-study showcase project: real PhysioNet EEGMMIDB subjects S001-S006 in
# one project, then drives the Debug app (App/LaunchArguments.swift) so every result,
# frozen model, protocol run and live test is produced by the product's own code.
# Nothing is written into a project by hand. Re-runnable: the project is rebuilt from
# scratch each time.
#
# Needs: scripts/bootstrap.sh run once, and the raw EDFs (runs 4, 8, 12 of S001-S006,
# from https://physionet.org/files/eegmmidb/1.0.0/) in build/datasets/eegmmidb/. The
# converter checks every file's SHA-256 before reading it.
#
#   scripts/seed_showcase.sh                  # convert + evaluate + Demo runs
#   SHOWCASE_SKIP_LIVE=1 scripts/seed_showcase.sh   # recorded-data steps only
#   SHOWCASE_LIVE_ONLY=1 scripts/seed_showcase.sh   # only the Demo steps, into the existing project
#
# The project lands in build/showcase/ (gitignored); its path is printed at the end.
#
# Dates: each step runs the app with its wall clock moved to a weekday in June 2026
# (scripts/showcase/showcase_clock.c, Debug only), so the cohort reads as a month of lab
# work rather than one evening. Records are still written by the app itself; only the
# wall-clock "now" is shifted. Monotonic timing (stream health, gaps, cue timing) is real.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD

NAME="${SHOWCASE_NAME:-Larkspur Lab · fist imagery cohort}"
SUBJECTS="S001,S002,S003,S004,S005,S006"
RAW="$ROOT/build/datasets/eegmmidb"
OUT_DIR="$ROOT/build/showcase"
PROJECT="$OUT_DIR/Larkspur-fist-imagery.bciproj"
DERIVED="$ROOT/build/DerivedData-showcase"
LOGS="$OUT_DIR/logs"
mkdir -p "$OUT_DIR" "$LOGS"

if pgrep -x BCIWorkspace >/dev/null; then
  echo "BCI Workspace is running; quit it first (a project is never opened twice)." >&2
  exit 1
fi

CLOCK="$OUT_DIR/libshowcase_clock.dylib"
clang -dynamiclib -arch arm64 -O2 -framework Foundation -o "$CLOCK" scripts/showcase/showcase_clock.c scripts/showcase/showcase_active.m

if [[ -z "${SHOWCASE_LIVE_ONLY:-}" ]]; then
  echo "==> Converting $SUBJECTS"
  # Imported on Monday 1 June 2026, 09:40 PDT.
  (cd worker && uv run python tools/convert_eegmmidb.py --raw-dir "$RAW" --out "$PROJECT" \
    --subjects "$SUBJECTS" --name "$NAME" --created 2026-06-01T16:40:00.000Z)
fi

echo "==> Building the Debug app"
xcodegen generate --quiet
xcodebuild -project BCIWorkspace.xcodeproj -scheme BCIWorkspace -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" build -quiet
APP="$DERIVED/Build/Products/Debug/BCIWorkspace.app/Contents/MacOS/BCIWorkspace"

# One app run per step; each opens the project, does its step through the product code
# and quits. -BCISnapshotDir is set (to a scratch folder) only because some steps stage
# their work around snapshots.
# run <label> <local time, PDT> [args...]
run() {
  local label=$1 when=$2; shift 2
  echo "==> $label ($when)"
  SHOWCASE_NOW="$when-07:00" DYLD_INSERT_LIBRARIES="$CLOCK" "$APP" -BCIOpenProject "$PROJECT" -BCICueOnPrimary YES -BCIQuitWhenDone YES -BCISnapshotDir "$LOGS/snaps-$label" \
    "$@" > "$LOGS/$label.log" 2>&1 || {
      echo "step $label failed; see $LOGS/$label.log" >&2; exit 1; }
}

# Recorded data: one subject evaluated per working day. On 10 June S001 is evaluated
# again with the same seed (a reproduction of the 2 June result), frozen for live use and
# replayed (parity view).
if [[ -z "${SHOWCASE_LIVE_ONLY:-}" ]]; then
  run eval-S001 2026-06-02T10:20:00 -BCIRecording S001 -BCIAutoEvaluate 1
  run eval-S002 2026-06-03T14:05:00 -BCIRecording S002 -BCIAutoEvaluate 1
  run eval-S003 2026-06-04T11:30:00 -BCIRecording S003 -BCIAutoEvaluate 1
  run eval-S004 2026-06-05T09:50:00 -BCIRecording S004 -BCIAutoEvaluate 1
  run eval-S005 2026-06-08T15:15:00 -BCIRecording S005 -BCIAutoEvaluate 1
  run eval-S006 2026-06-09T10:45:00 -BCIRecording S006 -BCIAutoEvaluate 1
  run freeze-S001 2026-06-10T13:25:00 -BCIRecording S001 -BCIAutoEvaluate 1 -BCIFreezeAndReplay YES
  run protocol-version 2026-06-12T16:10:00 -BCIProtocolEditor YES
fi

if [[ -z "${SHOWCASE_SKIP_LIVE:-}" ]]; then
  # The Demo source streams the bundled example EEG through the full live path; the
  # stored recordings keep source kind "playback" (decision #42).
  run demo-recording 2026-06-16T10:05:00 -BCIConnectSource demo -BCILiveRecordSeconds 90
  run demo-protocol 2026-06-18T13:40:00 -BCIConnectSource demo -BCIStartRun 6
  run demo-live-test 2026-06-23T14:15:00 -BCIConnectSource demo -BCILiveTest 6
fi

echo
echo "Showcase project: $PROJECT"
echo "Recordings: $(ls "$PROJECT/recordings" | wc -l | tr -d ' ')  Results: $(ls "$PROJECT/results" | wc -l | tr -d ' ')  Pipelines: $(ls "$PROJECT/pipelines" | wc -l | tr -d ' ')"
