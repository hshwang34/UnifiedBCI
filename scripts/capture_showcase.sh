#!/usr/bin/env bash
# Captures the case-study screenshots from the showcase project that
# scripts/seed_showcase.sh builds. Each group runs the Debug app on a fresh copy of the
# project (so captures that record or evaluate never add to the seeded data) and lets the
# app render its own windows (-BCISnapshotDir). Raw captures land in
# build/showcase/capture/<group>/; tools pick and number them afterwards.
#
#   scripts/capture_showcase.sh                 # every group
#   scripts/capture_showcase.sh recordings eval # only those groups
#
# Groups that use the Demo source (connect, record, run, livetest, *-dark live ones) open
# the participant cue window full-screen for a few minutes; don't click it.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
SEED="$ROOT/build/showcase/Larkspur-fist-imagery.bciproj"
CAP="$ROOT/build/showcase/capture"
WORK="$ROOT/build/showcase/work"
BUNDLE="$ROOT/build/DerivedData-showcase/Build/Products/Debug/BCIWorkspace.app"
APP="$BUNDLE/Contents/MacOS/BCIWorkspace"
# Launched in the background (`open -g`): the Mac stays usable, and keystrokes meant for
# another app can't land here (a stray Return once opened a modal panel and hung the run).
# showcase_active.m makes the background windows draw active.
# (`open --stdout/--stderr` fails with -10810 here, so the app's output isn't logged.)
# Captures happen "on" Wednesday 24 June 2026 (see seed_showcase.sh); anything a capture
# itself creates (a reproduction, a Demo recording) is dated that day.
CLOCK="$ROOT/build/showcase/libshowcase_clock.dylib"
AGENT_DIR=""
launch() { local log=$1; shift; echo "open $*" > "$log"
  open -W -n -g -a "$BUNDLE" --env SHOWCASE_ACTIVE=1 --env SHOWCASE_NOW=2026-06-24T10:30:00-07:00 --env DYLD_INSERT_LIBRARIES="$CLOCK" ${AGENT_DIR:+--env BCI_CONTROL_DIR="$AGENT_DIR/control"} --args "$@"; }
SIZE=1440x900
[[ -d "$SEED" ]] || { echo "run scripts/seed_showcase.sh first" >&2; exit 1; }
[[ -x "$APP" ]] || { echo "Debug app missing; run scripts/seed_showcase.sh first" >&2; exit 1; }
if pgrep -x BCIWorkspace >/dev/null; then echo "Quit BCI Workspace first." >&2; exit 1; fi
mkdir -p "$CAP" "$WORK"

# capture <group> <appearance> [args...]: open a fresh copy of the seed project.
capture() {
  local group=$1 look=$2; shift 2
  local copy="$WORK/$group/Larkspur-fist-imagery.bciproj" out="$CAP/$group"
  mkdir -p "$WORK/$group"
  [[ -e "$copy" ]] && mv "$copy" "$WORK/$group/old-$(date +%s).bciproj"
  [[ -e "$out" ]] && mv "$out" "$CAP/.old-$group-$(date +%s)"
  cp -R "$SEED" "$copy"
  echo "==> $group ($look)"
  launch "$CAP/$group.log" -BCIOpenProject "$copy" -BCISnapshotDir "$out" -BCIWindowSize "$SIZE" \
    -BCIAppearance "$look" -BCICueOnPrimary YES -BCIQuitWhenDone YES "$@" \
    || echo "   $group exited non-zero; see $CAP/$group.log" >&2
}

# no-project runs (intro, welcome, offscreen renders)
bare() {
  local group=$1 look=$2; shift 2
  local out="$CAP/$group"
  [[ -e "$out" ]] && mv "$out" "$CAP/.old-$group-$(date +%s)"
  echo "==> $group ($look)"
  launch "$CAP/$group.log" -BCIAppearance "$look" -BCIQuitWhenDone YES "$@" \
    || echo "   $group exited non-zero; see $CAP/$group.log" >&2
}

clang -dynamiclib -arch arm64 -O2 -framework Foundation -o "$CLOCK" scripts/showcase/showcase_clock.c scripts/showcase/showcase_active.m
GROUPS_WANTED=("$@")
on() { [[ ${#GROUPS_WANTED[@]} -eq 0 ]] && return 0; local g; for g in "${GROUPS_WANTED[@]}"; do [[ $g == "$1" ]] && return 0; done; return 1; }

on intro      && bare intro light -BCIResetFirstRun YES -BCIIntroTour YES -BCISnapshotDir "$CAP/intro"
on offscreen  && bare offscreen light -BCIOffscreenSnapshotDir "$CAP/offscreen"
on picker     && capture picker light -BCIGuidePicker YES
on recordings && capture recordings light -BCIRecording S002 -BCIRecordingTab quality \
                   -BCIQualityTrace YES -BCITraceStart 40 -BCIGuideGoal train
on montage    && capture montage light -BCIRecording S002 -BCIRecordingTab channels
on eval       && capture eval light -BCIRecording S002 -BCIAutoEvaluate 1 -BCISnapshotProgress YES
on freeze     && capture freeze light -BCIRecording S002 -BCIAutoEvaluate 1 -BCIFreezeAndReplay YES
on banner     && capture banner light -BCIRecording S002 -BCIAutoEvaluate 1 -BCIFailingWorker YES
on protocols  && capture protocols light -BCIProtocolEditor YES
on showme     && capture showme light -BCIGuideGoal train -BCIGuideShowMe YES -BCIReduceMotion YES
for t in qualityChecks:recordings heldOutAccuracy:results chanceAndBaseline:results freeze:results; do
  topic=${t%%:*}; section=${t##*:}
  on "help-$topic" || on help && capture "help-$topic" light -BCIRecording S002 -BCIHelpTopic "$topic" -BCISection "$section"
done
on connect    && capture connect light -BCIConnectSheet YES -BCIConnectSource demo
on record     && capture record light -BCIConnectSource demo -BCILiveRecordSeconds 30
on run        && capture run light -BCIConnectSource demo -BCIStartRun 3
on livetest   && capture livetest light -BCIConnectSource demo -BCILiveTest 3

# Agent control (brief 008). A real `bci` drives the app: an evaluation, then a request the
# person must answer. The control directory is isolated (and short: a socket path has a
# length limit), so saved settings and a normal launch's socket are never touched.
agent_capture() {
  local group=$1 look=$2 copy="$WORK/$1/Larkspur-fist-imagery.bciproj" rec
  AGENT_DIR="$(mktemp -d /tmp/bci-showcase-XXXXXX)"
  rec=$(grep -l '"S002"' "$SEED"/recordings/*/recording.json | head -1)
  [[ -n "$rec" ]] || { echo "no S002 recording in the seed" >&2; exit 1; }
  rec=$(basename "$(dirname "$rec")")
  (
    export BCI_CONTROL_DIR="$AGENT_DIR/control" BCI_APP_PATH="$BUNDLE"
    bci="$BUNDLE/Contents/Helpers/bci"
    # The launch arguments open the project and take their own shots first.
    for _ in $(seq 1 240); do [[ -S "$BCI_CONTROL_DIR/control.sock" ]] && break; sleep 0.25; done
    sleep 25
    "$bci" evaluate run --project "$copy" --recording "$rec" || true
    "$bci" operator request --project "$copy" --message "Is the cap fitted and the participant seated?" || true
  ) >"$CAP/$group-bci.log" 2>&1 &
  local driver=$!
  capture "$group" "$look" -BCIRecording S002 -BCIAgentControlEnabled YES -BCIAgentSnapshots YES
  wait "$driver" || true
  AGENT_DIR=""
}
on agent-card && bare agent-card light -BCIShowAgentCard YES -BCISnapshotDir "$CAP/agent-card"
on agent      && agent_capture agent light

# Dark-mode set
on dark-welcome    && bare dark-welcome dark -BCISnapshotDir "$CAP/dark-welcome"
on dark-recordings && capture dark-recordings dark -BCIRecording S002 -BCIRecordingTab quality -BCIQualityTrace YES -BCITraceStart 40
on dark-eval       && capture dark-eval dark -BCIRecording S002 -BCIAutoEvaluate 1 -BCIFreezeAndReplay YES
on dark-record     && capture dark-record dark -BCIConnectSource demo -BCILiveRecordSeconds 15
on dark-agent      && agent_capture dark-agent dark
on dark-livetest   && capture dark-livetest dark -BCIConnectSource demo -BCILiveTest 3
echo "Raw captures in $CAP"
