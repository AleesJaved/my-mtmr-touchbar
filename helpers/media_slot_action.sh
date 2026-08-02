#!/bin/bash
set -u

HELPER_DIR="${MTMR_HELPER_DIR:-$HOME/Library/Application Support/MTMR/clean-preset}"
CACHE_DIR="$HELPER_DIR/media-cache"
slot="${1:-}"
part="${2:-}"

[[ "$slot" =~ ^([1-9]|1[0-2])$ ]] || exit 2
[[ "$part" =~ ^(back|play|forward)$ ]] || exit 2

state_file="$CACHE_DIR/slot-$slot.state"
[[ -s "$state_file" ]] || exit 0
IFS=$'\t' read -r player window_index tab_index player_state media_kind media_title favicon_key < "$state_file" || exit 0
[[ "$player" =~ ^(spotify|music|quicktime|vlc|chrome|brave|arc|safari|zen)$ ]] || exit 0

# Do not let repeated touches create overlapping AppleScript or browser work.
lock_dir="$CACHE_DIR/action-$slot.lock"
if ! /bin/mkdir "$lock_dir" 2>/dev/null; then
  modified="$(/usr/bin/stat -f %m "$lock_dir" 2>/dev/null || printf '0')"
  now="$(/bin/date +%s)"
  if [[ "$modified" =~ ^[0-9]+$ ]] && (( now - modified > 8 )); then
    /bin/rmdir "$lock_dir" 2>/dev/null || exit 0
    /bin/mkdir "$lock_dir" 2>/dev/null || exit 0
  else
    exit 0
  fi
fi
trap '/bin/rmdir "$lock_dir" 2>/dev/null || true' EXIT INT TERM

case "$part" in
  play)
    action="toggle"
    optimistic_file="$CACHE_DIR/slot-$slot.optimistic"
    # Toggle from the authoritative cached row on every accepted tap.  The
    # in-process renderer may already have written the same desired state to
    # the optimistic file for instant animation, but reusing an older
    # optimistic value made a quick second tap display the opposite of what
    # the player actually did until the next scan.
    [[ "$player_state" == "playing" ]] && next_state="paused" || next_state="playing"
    temporary="$state_file.tmp.$$"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$player" "$window_index" "$tab_index" "$next_state" "$media_kind" \
      "$media_title" "${favicon_key:-}" > "$temporary"
    /bin/mv -f "$temporary" "$state_file"
    optimistic_until="$(( $(/bin/date +%s) + 3 ))"
    printf '%s\t%s\n' "$next_state" "$optimistic_until" > "$optimistic_file.tmp.$$"
    /bin/mv -f "$optimistic_file.tmp.$$" "$optimistic_file"
    ;;
  back)
    [[ "$media_kind" == "song" ]] && action="back" || action="seek-back"
    ;;
  forward)
    [[ "$media_kind" == "song" ]] && action="forward" || action="seek-forward"
    ;;
esac

action_succeeded=true
case "$player" in
  spotify|music|quicktime|vlc)
    "$HELPER_DIR/player_control.sh" "$player" "$action" >/dev/null 2>&1 || action_succeeded=false
    ;;
  chrome|brave|arc|safari)
    if [[ "$window_index" =~ ^[0-9]+$ && "$tab_index" =~ ^[0-9]+$ ]]; then
      /usr/bin/osascript "$HELPER_DIR/toggle_browser_media.applescript" \
        "$player" "$window_index" "$tab_index" "$action" >/dev/null 2>&1 || action_succeeded=false
    else
      action_succeeded=false
    fi
    ;;
  zen)
    request_dir="$CACHE_DIR/zen-requests"
    /bin/mkdir -p "$request_dir"
    request_file="$request_dir/request.$$.state"
    temporary="$request_file.tmp"
    printf 'zen\t%s\t0\t%s\n' "$window_index" "$action" > "$temporary"
    /bin/mv -f "$temporary" "$request_file"
    ;;
esac

if [[ "$action_succeeded" != true && "$part" == "play" ]]; then
  temporary="$state_file.tmp.$$"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$player" "$window_index" "$tab_index" "$player_state" "$media_kind" \
    "$media_title" "${favicon_key:-}" > "$temporary"
  /bin/mv -f "$temporary" "$state_file"
  printf '%s\t%s\n' "$player_state" "$(( $(/bin/date +%s) + 1 ))" \
    > "$optimistic_file.tmp.$$"
  /bin/mv -f "$optimistic_file.tmp.$$" "$optimistic_file"
  exit 1
fi
