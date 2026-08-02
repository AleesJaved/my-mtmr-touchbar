#!/bin/bash

HELPER_DIR="${0%/*}"
[[ "$HELPER_DIR" == "$0" ]] && HELPER_DIR="."
CONFIG_FILE="$HELPER_DIR/config.env"

if [[ -r "$CONFIG_FILE" ]]; then
  # Written by install.sh with shell-safe %q values.
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
fi

read_state() {
  local state_file="$1"
  local fallback="$2"
  local value=""

  if [[ -r "$state_file" ]]; then
    IFS= read -r value < "$state_file" || true
  fi
  case "$value" in
    EARBUDS|SPEAKERS|CONNECTED|DISCONNECTED|AVAILABLE|UNAVAILABLE|ANC|OFF|AMBIENT) printf '%s\n' "$value" ;;
    *) printf '%s\n' "$fallback" ;;
  esac
}

write_state() {
  local state_file="$1"
  local value="$2"
  local temporary="${state_file}.tmp.$$"

  printf '%s\n' "$value" > "$temporary" && /bin/mv -f "$temporary" "$state_file"
}

acquire_lock() {
  local lock_dir="$1"
  local old_pid=""

  if /bin/mkdir "$lock_dir" 2>/dev/null; then
    printf '%s\n' "$$" > "$lock_dir/pid"
    return 0
  fi

  if [[ -r "$lock_dir/pid" ]]; then
    IFS= read -r old_pid < "$lock_dir/pid" || true
  fi
  if [[ "$old_pid" =~ ^[0-9]+$ ]] && /bin/kill -0 "$old_pid" 2>/dev/null; then
    return 1
  fi

  /bin/rm -f "$lock_dir/pid" 2>/dev/null || true
  /bin/rmdir "$lock_dir" 2>/dev/null || return 1
  /bin/mkdir "$lock_dir" 2>/dev/null || return 1
  printf '%s\n' "$$" > "$lock_dir/pid"
}

release_lock() {
  local lock_dir="$1"
  /bin/rm -f "$lock_dir/pid" 2>/dev/null || true
  /bin/rmdir "$lock_dir" 2>/dev/null || true
}

notify_failure() {
  local message="$1"
  /usr/bin/osascript - "$message" >/dev/null 2>&1 <<'APPLESCRIPT' || true
on run argv
  display notification (item 1 of argv) with title "MTMR"
end run
APPLESCRIPT
}

find_switch_audio() {
  local candidate=""
  for candidate in \
    "${SWITCH_AUDIO_PATH:-}" \
    "/opt/homebrew/bin/SwitchAudioSource" \
    "/usr/local/bin/SwitchAudioSource"; do
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}
