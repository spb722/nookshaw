#!/bin/bash
# Capture the current UI using the built app; see current-screenshots/README.md.
set -euo pipefail

# id | output name | launch arguments, separated by ; (spaces within values are literal).
# @PNG is a scratch output, @FILES the sample root, @MEETINGS the fixture JSON.
# Keep unavailable hooks here too: an empty argument list prints "missing flag".
SCREENS=$(cat <<'TABLE'
01|search-panel-empty|-debugQuery;@EMPTY
02|search-panel-results|-debugQuery;payment error;-debugSelect;shot_payment_error
03|search-window|-debugWindow;search;-debugQuery;meeting notes
03-category|search-window-category|-debugWindow;search;-debugQuery;tag:invoice;-debugSeedTags;Invoice=screenshots/shot_payment_error.png,docs/Scan 2026-09-14.pdf,docs/Annual notes 2026.pdf&Receipt=screenshots/shot_flight_booking.png,docs/Groceries.txt&Meeting notes=docs/Meeting notes.rtf,screenshots/shot_chat_meeting.png;-aiEnabled;YES;-aiProvider;local
03-filters|search-window-filters|-debugWindow;search;-debugQuery;tag:invoice;-debugSearchFilters;folder=docs&sort=name&group=on;-debugSeedTags;Invoice=screenshots/shot_payment_error.png,docs/Scan 2026-09-14.pdf,docs/Annual notes 2026.pdf&Receipt=screenshots/shot_flight_booking.png,docs/Groceries.txt&Meeting notes=docs/Meeting notes.rtf,screenshots/shot_chat_meeting.png;-aiEnabled;YES;-aiProvider;local
04|onboarding-welcome|-debugWindow;onboarding:welcome
05|onboarding-folders|-debugWindow;onboarding:folders;-debugChoices;add:@FILES;-codeLocations;@FILES
06|onboarding-code|-debugWindow;onboarding:code;-codeLocations;@FILES
07|onboarding-shortcut|-debugWindow;onboarding:shortcut;-codeLocations;@FILES
08|onboarding-ready|-debugWindow;onboarding:ready;-codeLocations;@FILES
09|settings-general|-debugWindow;settings:general
10|settings-folders|-debugWindow;settings:folders
11|settings-add-folders|-debugWindow;settings:add;-debugChoices;add:@FILES
12|settings-code|-debugWindow;settings:code
13|settings-storage|-debugWindow;settings:storage
14|settings-keyboard-lock|-debugWindow;settings:keyboardLock
15|settings-shelf|-debugWindow;settings:shelf
16|settings-meetings|-debugWindow;settings:meetings
17|settings-clipboard|-debugWindow;settings:clipboard
18|settings-ai|-debugWindow;settings:ai
18-categories|settings-ai-categories|-debugWindow;ai;-debugSeedTags;Invoice=screenshots/shot_payment_error.png,docs/Scan 2026-09-14.pdf,docs/Annual notes 2026.pdf&Receipt=screenshots/shot_flight_booking.png,docs/Groceries.txt&Meeting notes=docs/Meeting notes.rtf,screenshots/shot_chat_meeting.png;-aiEnabled;YES;-aiProvider;local
19|settings-duplicates|-debugWindow;settings:duplicates
21|menubar-icon|-debugIcon;@PNG;-debugQuitAfter;3
22|menu-top|-debugMenuView;@PNG;-debugMenuViewAfter;1;-debugQuitAfter;3
23|menu-meetings|-debugMeetingsMenu;@PNG;-debugQuitAfter;3
24-on|menubar-countdown-on|-debugCountdown;@PNG
24-off|menubar-countdown-off|-debugCountdown;@PNG
24-long|menubar-countdown-long|-debugCountdown;@PNG
24-indexing|menubar-countdown-indexing|-debugCountdown;@PNG
24-paused|menubar-countdown-paused|-debugCountdown;@PNG
24-update|menubar-countdown-update|-debugCountdown;@PNG
25|meetings-window|-debugWindow;meetings
26|meeting-details-prep|-debugPrep;standup
26-results|meeting-details-prep-results|-debugPrep;standup;-debugPrepText;meeting notes
27|clipboard-window|-debugWindow;clipboard;-debugClipboardSeed;12
28|clipboard-clear-confirm|-debugWindow;clipboard:clear;-debugClipboardSeed;12
29|clipboard-paste-hint|-debugWindow;clipboard:paste;-debugClipboardSeed;12
30-normal|keyboard-lock-overlay-normal|-debugLockOverlay;@PNG;-debugQuitAfter;3
30-black|keyboard-lock-overlay-black|-debugLockOverlay;@PNG;-debugQuitAfter;3
31|keyboard-lock-guide|-debugLockGuide;@PNG;-debugQuitAfter;3
32|drop-shelf|-debugShelf;@PNG;-debugQuitAfter;5
33|duplicates|-debugDuplicates;fixture
34|duplicates-confirm|-debugWindow;duplicates:confirm
35|ai-ask|-debugWindow;ai:ask;-debugAISample;YES;-aiEnabled;YES;-aiProvider;local
36|ai-summarize|-debugWindow;ai:summarize;-debugAISample;YES;-aiEnabled;YES;-aiProvider;local
37|ai-check|-debugWindow;ai:check;-debugAISample;YES;-aiEnabled;YES;-aiProvider;local
38|ai-categorize-batch|-debugWindow;ai:batch;-debugAISample;YES;-debugAIBatchPauseAfter;5;-aiEnabled;YES;-aiProvider;local
39|ai-rename-review|-debugWindow;ai:rename;-debugAISample;YES;-aiEnabled;YES;-aiProvider;local
40|ai-cloud-disclosure|-debugWindow;ai:disclosure
41|ai-power-warning|-debugWindow;ai:power
kit|design-kit|-debugWindow;kit
confirm-destructive|dialog|-debugConfirm;destructive
confirm-cloud|dialog|-debugConfirm;cloud
confirm-warning|dialog|-debugConfirm;warning
confirm-info|dialog|-debugConfirm;info
TABLE
)

usage() {
  cat <<'HELP'
Usage: scripts/snapshot-ui.sh [--light|--dark|--both] [--build] [screen ids…]
Default: both appearances, all screens. Examples: 01 02 03 09 21, 24-on, 30-black, kit, confirm-cloud.
SNAPSHOT_TIMEOUT sets the timeout per screen and appearance in seconds (default 120).
Sample inputs: .dev/shots/files; logs and scratch stores: .dev/shots/runs/<id>/.
HELP
}

cd "$(dirname "$0")/.."
REPO=$(pwd -P)
appearances=(light dark)
build=false
requested=()
for arg in "$@"; do
  case "$arg" in
    --light) appearances=(light) ;;
    --dark) appearances=(dark) ;;
    --both) appearances=(light dark) ;;
    --build) build=true ;;
    --help|-h) usage; exit 0 ;;
    --*) printf 'Unknown option: %s\n' "$arg" >&2; usage >&2; exit 2 ;;
    *) requested+=("$arg") ;;
  esac
done
timeout=${SNAPSHOT_TIMEOUT:-120}
if [[ ! "$timeout" =~ ^[1-9][0-9]*$ ]]; then
  echo 'SNAPSHOT_TIMEOUT must be a positive integer' >&2
  exit 2
fi
if [[ ${#requested[@]} -eq 0 ]]; then
  while IFS='|' read -r id _; do requested+=("$id"); done <<< "$SCREENS"
fi
# Validate the whole selection before launching anything.
for id in "${requested[@]}"; do
  if ! awk -F '|' -v id="$id" '$1 == id { found=1 } END { exit !found }' <<< "$SCREENS"; then
    printf 'Unknown screen id: %s\n' "$id" >&2
    exit 2
  fi
done

export DEVELOPER_DIR="${DEVELOPER_DIR-/Users/sachinpb/Downloads/Xcode.app/Contents/Developer}"
if "$build"; then ./build.sh; fi
APP="$REPO/build.noindex/Nookshaw.app"
EXE="$APP/Contents/MacOS/Nookshaw"
if [[ ! -x "$EXE" ]]; then
  echo 'Built app missing. Run ./build.sh with DEVELOPER_DIR, or pass --build.' >&2
  exit 1
fi
FILES="$REPO/.dev/shots/files"
MODELS="$REPO/.dev/shots/models"
MEETINGS="$REPO/scripts/testbed/meetings/main.json"
needs_index() { [[ "$1" == 02 || "$1" == 03 || "$1" == 03-* || "$1" == 18-categories || "$1" == 26 || "$1" == 26-results ]]; }
mkdir -p .dev/shots/runs design-reference/redesign-screenshots
LOCK="$REPO/.dev/shots/snapshot.lock"
# Stable per checkout, so parallel worktrees do not share settings or leak PID suites.
SUITE="com.nookshaw.snapshots.$(printf '%s' "$REPO" | cksum | awk '{print $1}')"
locked=false
app_pid=
launcher_pid=
clear_defaults() {
  defaults delete "$SUITE" >/dev/null 2>&1 || true
  rm -f "$HOME/Library/Preferences/$SUITE.plist"
}
stop_app() {
  if [[ -n "$app_pid" ]] && kill -0 "$app_pid" 2>/dev/null; then
    # Never signal another checkout's app or an installed copy.
    if [[ "$(ps -o comm= -p "$app_pid")" == "$EXE" ]]; then
      kill "$app_pid" 2>/dev/null || true
      for ((i=0; i<20; i++)); do
        kill -0 "$app_pid" 2>/dev/null || break
        sleep 0.1
      done
      kill -0 "$app_pid" 2>/dev/null && kill -KILL "$app_pid" 2>/dev/null || true
    fi
  fi
  if [[ -n "$launcher_pid" ]]; then
    kill "$launcher_pid" 2>/dev/null || true
    wait "$launcher_pid" 2>/dev/null || true
  fi
  app_pid=
  launcher_pid=
}
cleanup() {
  if "$locked"; then
    stop_app
    clear_defaults
    rm -f "$LOCK/pid"
    rmdir "$LOCK"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if ! mkdir "$LOCK" 2>/dev/null; then
  # Allow a concurrent owner to write its PID after mkdir, including old bare locks.
  if [[ ! -f "$LOCK/pid" ]]; then sleep 1; fi
  owner=$(cat "$LOCK/pid" 2>/dev/null || true)
  if [[ "$owner" =~ ^[1-9][0-9]*$ ]] && kill -0 "$owner" 2>/dev/null; then
    echo "Another snapshot run (PID $owner) holds $LOCK" >&2
    exit 1
  fi
  echo "Recovering stale snapshot lock: $LOCK" >&2
  rm -f "$LOCK/pid"
  if ! rmdir "$LOCK" 2>/dev/null || ! mkdir "$LOCK" 2>/dev/null; then
    echo "Could not recover $LOCK; another run may have acquired it." >&2
    exit 1
  fi
fi
locked=true
printf '%s\n' "$$" > "$LOCK/pid"
for pid in $(pgrep -x Nookshaw || true); do
  if [[ "$(ps -o comm= -p "$pid")" == "$EXE" ]]; then
    echo 'This checkout’s app is already running; quit it before capturing.' >&2
    exit 1
  fi
done

# The app only ever receives this scratch path, never the installed model folder.
# Refuse symlinks that could turn scratch writes into writes to installed models.
mkdir -p "$MODELS"
if [[ "$(cd "$MODELS" && pwd -P)" != "$MODELS" ]]; then
  echo "Scratch models must be a real directory inside this checkout: $MODELS" >&2
  exit 1
fi
for file in embeddinggemma-2-Q8_0.gguf mmproj-embeddinggemma-2-Q8_0.gguf; do
  if [[ -L "$MODELS/$file" ]]; then
    echo "Remove the model symlink before capturing: $MODELS/$file" >&2
    exit 1
  fi
done
for id in "${requested[@]}"; do
  if needs_index "$id"; then
    if [[ ! -d "$FILES" ]]; then
      echo 'Sample files missing; see Re-capturing the screens in the README.' >&2
      exit 1
    fi
    # Exact pinned sizes from NookshawKit/ModelFiles.swift; no partial downloads.
    source_models="$HOME/Library/Application Support/Nookshaw/Models"
    for entry in 'embeddinggemma-2-Q8_0.gguf|309855456' 'mmproj-embeddinggemma-2-Q8_0.gguf|554821024'; do
      IFS='|' read -r file bytes <<< "$entry"
      if [[ "$(stat -f '%z' "$MODELS/$file" 2>/dev/null || true)" != "$bytes" ]]; then
        if [[ "$(stat -Lf '%z' "$source_models/$file" 2>/dev/null || true)" != "$bytes" ]]; then
          echo "Complete installed model required for $id: $source_models/$file ($bytes bytes)" >&2
          exit 1
        fi
      fi
    done
    # Clone each missing/invalid file once. Never follow a destination symlink.
    for entry in 'embeddinggemma-2-Q8_0.gguf|309855456' 'mmproj-embeddinggemma-2-Q8_0.gguf|554821024'; do
      IFS='|' read -r file bytes <<< "$entry"
      if [[ "$(stat -f '%z' "$MODELS/$file" 2>/dev/null || true)" != "$bytes" ]]; then
        cp -cL "$source_models/$file" "$MODELS/$file"
      fi
    done
    break
  fi
done

# dev-run uses open(1), which returns before the app exits. Its isolated launch log
# identifies the exact child to wait for, including hooks that only write sidecar PNGs.
launch() {
  local expected=$1
  shift
  local started=$capture_started launch_status=0
  local roots=
  if needs_index "$id"; then roots=$FILES; fi
  clear_defaults
  : > "$run/index/app.log"
  ROOTS="$roots" INDEX="$run/index" MODELS="$MODELS" APP="$APP" SUITE="$SUITE" \
    scripts/dev-run.sh -forceAppearance "$appearance" -debugOffscreen YES -debugQuit YES \
      -shelfDirectory "$run/shelf" -clipboardDirectory "$run/clipboard" -aiDirectory "$run/ai" \
      -duplicatesDebugDirectory "$run/duplicates" \
      -controlSocket "$run/control.sock" \
      -debugMeetings "$MEETINGS" -debugNow 2026-10-20T09:55:00Z -debugTimeZone UTC \
      -meetingCountdownOn YES -meetingCountdownWindow 15 "$@" > "$run/stdout.txt" 2>&1 &
  launcher_pid=$!
  while (( SECONDS - started < timeout )); do
    if [[ -z "$app_pid" ]]; then
      app_pid=$(sed -nE 's/.*launch pid ([0-9]+):.*/\1/p' "$run/index/app.log" | head -1)
    fi
    if [[ -n "$app_pid" ]] && ! kill -0 "$app_pid" 2>/dev/null; then
      wait "$launcher_pid" || launch_status=$?
      launcher_pid=
      app_pid=
      clear_defaults
      if [[ $launch_status -eq 0 && -s "$expected" ]] && sips -g pixelWidth "$expected" >/dev/null 2>&1; then
        return 0
      fi
      echo "Capture failed: $id ($appearance); see $run/index/app.log and $run/stdout.txt" >&2
      return 1
    fi
    if [[ -z "$app_pid" ]] && ! kill -0 "$launcher_pid" 2>/dev/null; then
      if ! wait "$launcher_pid"; then
        launcher_pid=
        echo "Launch failed: $id ($appearance); see $run/stdout.txt" >&2
        return 1
      fi
    fi
    sleep 0.2
  done
  echo "Capture timed out after ${timeout}s: $id ($appearance); see $run/index/app.log" >&2
  stop_app
  return 1
}

failed=0
captured=0
missing=0
for id in "${requested[@]}"; do
  row=$(awk -F '|' -v id="$id" '$1 == id' <<< "$SCREENS")
  IFS='|' read -r _ name flags <<< "$row"
  if [[ -z "$flags" ]]; then
    printf 'missing flag: %s\n' "$id"
    missing=$((missing + 1))
    continue
  fi
  run="$REPO/.dev/shots/runs/$id"
  mkdir -p "$run/index"
  # A made-up speed check (as fast as the M4 Pro behind the fixed costs), so `nook estimate` doesn't time one with
  # Vision on a fresh index (where it can hang) and no screen depends on this Mac's real index.
  if ! grep -q '"speed"' "$run/index/costs.json" 2>/dev/null; then
    printf '{"speed":{"embedding":1,"ocr":1},"tallies":{}}\n' > "$run/index/costs.json"
  fi
  for appearance in "${appearances[@]}"; do
    capture_started=$SECONDS
    # Fixture hooks append items. Reset only our scratch stores, keeping the costly
    # sample search index, so repeated runs and both appearances have the same data.
    rm -rf "$run/clipboard" "$run/shelf" "$run/shelf-fixtures" "$run/ai" "$run/duplicates"
    output="$REPO/design-reference/redesign-screenshots/$appearance/$id-$name.png"
    # Variants already include their suffix in the id; retain reference filenames.
    case "$id" in 03-*|18-*|24-*|26-*|30-*) output="${output%/*}/${id%%-*}-$name.png" ;; esac
    mkdir -p "$(dirname "$output")"
    rm -f "$output"
    png="$run/capture.png"
    rm -f "$run"/capture*.png
    case "$id" in
      24-*|30-*) expected="$run/capture-${id#*-}.png" ;;
      26-results) expected="$run/capture-edited.png" ;;   # -debugPrepText's second snapshot
      *) expected="$png" ;;
    esac
    # Seed search-dependent indexes with the same app/helper before querying them.
    if needs_index "$id" && [[ ! -f "$run/index/.snapshot-ready" ]]; then
      printf 'Indexing sample files: %s\n' "$id"
      rm -f "$run/warmup-5-panel.png"
      if ! launch "$run/warmup-5-panel.png" -debugWaitForIndex YES -debugQuery '' -debugSnapshot "$run/warmup.png"; then
        failed=$((failed + 1))
        continue
      fi
      touch "$run/index/.snapshot-ready"
    fi
    args=()
    IFS=';' read -r -a tokens <<< "$flags"
    for token in "${tokens[@]}"; do
      token=${token//@PNG/$png}
      token=${token//@FILES/$FILES}
      token=${token//@MEETINGS/$MEETINGS}
      token=${token//@EMPTY/}
      args+=("$token")
    done
    printf 'Capturing %s (%s)\n' "$id" "$appearance"
    if launch "$expected" -debugSnapshot "$png" "${args[@]}"; then
      cp "$expected" "$output"
      captured=$((captured + 1))
    else
      failed=$((failed + 1))
    fi
  done
done
printf 'Captured: %s; missing flags: %s; failed captures: %s\n' "$captured" "$missing" "$failed"
[[ $failed -eq 0 ]]
