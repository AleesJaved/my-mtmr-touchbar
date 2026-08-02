#!/bin/bash
set -u

HELPER_DIR="${0%/*}"
[[ "$HELPER_DIR" == "$0" ]] && HELPER_DIR="."
# shellcheck disable=SC1091
source "$HELPER_DIR/common.sh"

LOCK_DIR="$HELPER_DIR/.audio-toggle.lock"
STATE_FILE="$HELPER_DIR/audio.state"
acquire_lock "$LOCK_DIR" || exit 0
trap 'release_lock "$LOCK_DIR"' EXIT HUP INT TERM

current_state="$(read_state "$STATE_FILE" SPEAKERS)"
if [[ "$current_state" == "EARBUDS" ]]; then
  desired_state="SPEAKERS"
  rollback_state="EARBUDS"
  target_name="${SPEAKERS_NAME:-}"
else
  desired_state="EARBUDS"
  rollback_state="SPEAKERS"
  target_name="${EARBUDS_NAME:-}"
fi

# Update the display cache before starting any CoreAudio/Bluetooth work.
write_state "$STATE_FILE" "$desired_state"

switch_audio="$(find_switch_audio 2>/dev/null || true)"
if [[ -z "$switch_audio" || -z "$target_name" ]]; then
  write_state "$STATE_FILE" "$rollback_state"
  notify_failure "Audio switch is not configured. Run the preset installer again."
  exit 1
fi

"$switch_audio" -t output -s "$target_name" >/dev/null 2>&1 &
switch_pid=$!

# Bound a stuck Bluetooth/CoreAudio request without spawning another toggle.
elapsed=0
while /bin/kill -0 "$switch_pid" 2>/dev/null; do
  if (( elapsed >= 120 )); then
    /bin/kill "$switch_pid" 2>/dev/null || true
    wait "$switch_pid" 2>/dev/null || true
    write_state "$STATE_FILE" "$rollback_state"
    [[ "$desired_state" == "EARBUDS" ]] && \
      write_state "$HELPER_DIR/earbuds.state" "UNAVAILABLE"
    notify_failure "Audio switch timed out. Check that the destination is available."
    exit 1
  fi
  /bin/sleep 0.1
  ((elapsed += 1))
done

if ! wait "$switch_pid"; then
  write_state "$STATE_FILE" "$rollback_state"
  [[ "$desired_state" == "EARBUDS" ]] && \
    write_state "$HELPER_DIR/earbuds.state" "UNAVAILABLE"
  notify_failure "Audio switch failed. Check that the destination is available."
  exit 1
fi

[[ "$desired_state" == "EARBUDS" ]] && \
  write_state "$HELPER_DIR/earbuds.state" "AVAILABLE"
