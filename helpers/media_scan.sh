#!/bin/bash
set -u

HELPER_DIR="${MTMR_HELPER_DIR:-$HOME/Library/Application Support/MTMR/clean-preset}"
CACHE_DIR="$HELPER_DIR/media-cache"
LOCK_DIR="$CACHE_DIR/scan.lock"
MAX_SLOTS=12

/bin/mkdir -p "$CACHE_DIR"
if ! /bin/mkdir "$LOCK_DIR" 2>/dev/null; then
  old_pid=""
  [[ -r "$LOCK_DIR/pid" ]] && IFS= read -r old_pid < "$LOCK_DIR/pid"
  if [[ "$old_pid" =~ ^[0-9]+$ ]] && /bin/kill -0 "$old_pid" 2>/dev/null; then
    exit 0
  fi
  /bin/rm -f "$LOCK_DIR/pid" 2>/dev/null || true
  /bin/rmdir "$LOCK_DIR" 2>/dev/null || exit 0
  /bin/mkdir "$LOCK_DIR" 2>/dev/null || exit 0
fi
printf '%s\n' "$$" > "$LOCK_DIR/pid"
cleanup() {
  /bin/rm -f "$CACHE_DIR/scan.$$" 2>/dev/null || true
  /bin/rm -f "$LOCK_DIR/pid" 2>/dev/null || true
  /bin/rmdir "$LOCK_DIR" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

scan_file="$CACHE_DIR/scan.$$"
: > "$scan_file"
zen_sessions="$CACHE_DIR/zen-sessions.tsv"
if [[ -s "$zen_sessions" ]]; then
  now="$(/bin/date +%s)"
  modified="$(/usr/bin/stat -f %m "$zen_sessions" 2>/dev/null || printf '0')"
  if [[ "$modified" =~ ^[0-9]+$ ]] && (( now - modified <= 10 )); then
    /bin/cat "$zen_sessions" >> "$scan_file"
  fi
fi
if [[ -n "${MTMR_MEDIA_SCAN_INPUT:-}" && -r "${MTMR_MEDIA_SCAN_INPUT:-}" ]]; then
  /bin/cat "$MTMR_MEDIA_SCAN_INPUT" >> "$scan_file"
else
  /usr/bin/osascript "$HELPER_DIR/media_sessions.applescript" >> "$scan_file" 2>/dev/null || true
fi

now="$(/bin/date +%s)"
declare -a slot_used
entry_grace=false
panel_opened="$CACHE_DIR/panel.opened"
if [[ -r "$panel_opened" ]]; then
  opened_at=""
  IFS= read -r opened_at < "$panel_opened" || true
  if [[ "$opened_at" =~ ^[0-9]+$ ]] && (( now - opened_at <= 4 )); then
    entry_grace=true
  fi
fi

clear_slot() {
  local slot_to_clear="$1"
  local path=""
  local temporary=""
  for suffix in state key seen optimistic; do
    path="$CACHE_DIR/slot-$slot_to_clear.$suffix"
    temporary="$path.tmp.$$"
    : > "$temporary"
    /bin/mv -f "$temporary" "$path"
  done
}

# Migrate existing slots to stable identity metadata, and expire a session only
# after it has been absent for five seconds. A single slow browser probe can no
# longer collapse and then rebuild every row in the panel.
for slot in {1..12}; do
  state_file="$CACHE_DIR/slot-$slot.state"
  key_file="$CACHE_DIR/slot-$slot.key"
  seen_file="$CACHE_DIR/slot-$slot.seen"
  [[ -s "$state_file" ]] || continue

  existing_key=""
  seen_at=""
  [[ -r "$key_file" ]] && IFS= read -r existing_key < "$key_file" || true
  [[ -r "$seen_file" ]] && IFS= read -r seen_at < "$seen_file" || true
  if [[ -z "$existing_key" ]]; then
    IFS=$'\t' read -r old_player old_window old_tab old_state old_kind old_title < "$state_file" || true
    if [[ -n "${old_player:-}" ]]; then
      existing_key="$old_player:$old_window:$old_tab"
      printf '%s\n' "$existing_key" > "$key_file.tmp.$$"
      /bin/mv -f "$key_file.tmp.$$" "$key_file"
    fi
  fi
  if [[ ! "$seen_at" =~ ^[0-9]+$ ]]; then
    seen_at="$now"
    printf '%s\n' "$seen_at" > "$seen_file.tmp.$$"
    /bin/mv -f "$seen_file.tmp.$$" "$seen_file"
  elif [[ "$entry_grace" != true ]] && (( now - seen_at > 5 )); then
    clear_slot "$slot"
  fi
done

while IFS=$'\t' read -r player window_index tab_index player_state media_kind media_title favicon_source; do
  case "$player" in
    spotify|music|quicktime|vlc)
      window_index=0
      tab_index=0
      ;;
    chrome|brave|arc|safari|zen)
      [[ "$window_index" =~ ^[0-9]+$ && "$tab_index" =~ ^[0-9]+$ ]] || continue
      ;;
    *) continue ;;
  esac
  [[ "$player_state" == "playing" || "$player_state" == "paused" ]] || continue
  [[ "$media_kind" == "song" || "$media_kind" == "podcast" || "$media_kind" == "video" ]] || media_kind="video"
  media_title="${media_title//$'\t'/ }"
  media_title="${media_title//$'\r'/ }"
  media_title="${media_title//$'\n'/ }"
  media_title="${media_title:0:160}"

  if [[ "$player" == "zen" && -z "$favicon_source" ]]; then
    lookup_key="$(printf '%s' "$media_title" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}')"
    lookup_source="$CACHE_DIR/zen-favicon-lookups/$lookup_key.source"
    lookup_failure="$CACHE_DIR/zen-favicon-lookups/$lookup_key.failed"
    if [[ -s "$lookup_source" ]]; then
      IFS= read -r favicon_source < "$lookup_source" || favicon_source=""
    else
      start_lookup=true
      if [[ -e "$lookup_failure" ]]; then
        lookup_failed_at="$(/usr/bin/stat -f %m "$lookup_failure" 2>/dev/null || printf '0')"
        if [[ "$lookup_failed_at" =~ ^[0-9]+$ ]] && (( now - lookup_failed_at < 300 )); then
          start_lookup=false
        fi
      fi
      if [[ "$start_lookup" == true ]]; then
        "$HELPER_DIR/zen_favicon_lookup.sh" "$lookup_key" "$media_title" \
          </dev/null >/dev/null 2>&1 &
      fi
    fi
  fi

  favicon_key=""
  case "$player:$favicon_source" in
    chrome:http://*|chrome:https://*|chrome:data:image/*|brave:http://*|brave:https://*|brave:data:image/*|arc:http://*|arc:https://*|arc:data:image/*|safari:http://*|safari:https://*|safari:data:image/*|zen:http://*|zen:https://*|zen:data:image/*)
      favicon_key="$(printf '%s' "$favicon_source" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}')"
      favicon_file="$CACHE_DIR/favicons/$favicon_key.png"
      favicon_failure="$CACHE_DIR/favicons/$favicon_key.failed"
      start_favicon_worker=true
      if [[ -e "$favicon_failure" ]]; then
        failed_at="$(/usr/bin/stat -f %m "$favicon_failure" 2>/dev/null || printf '0')"
        if [[ "$failed_at" =~ ^[0-9]+$ ]] && (( now - failed_at < 3600 )); then
          start_favicon_worker=false
        fi
      fi
      if [[ ! -s "$favicon_file" && "$start_favicon_worker" == true ]]; then
        "$HELPER_DIR/favicon_cache.sh" "$favicon_key" "$favicon_source" \
          </dev/null >/dev/null 2>&1 &
      fi
      ;;
  esac

  session_key="$player:$window_index:$tab_index"
  resolved_slot=0
  for candidate_slot in {1..12}; do
    [[ "${slot_used[$candidate_slot]:-0}" == "1" ]] && continue
    key_file="$CACHE_DIR/slot-$candidate_slot.key"
    candidate_key=""
    [[ -r "$key_file" ]] && IFS= read -r candidate_key < "$key_file" || true
    if [[ "$candidate_key" == "$session_key" ]]; then
      resolved_slot="$candidate_slot"
      break
    fi
  done
  if (( resolved_slot == 0 )); then
    for candidate_slot in {1..12}; do
      [[ "${slot_used[$candidate_slot]:-0}" == "1" ]] && continue
      if [[ ! -s "$CACHE_DIR/slot-$candidate_slot.state" ]]; then
        resolved_slot="$candidate_slot"
        break
      fi
    done
  fi
  (( resolved_slot > 0 )) || continue
  slot_used[$resolved_slot]=1

  # Do not replace a working icon with the generic browser image while a new
  # favicon is still downloading/converting.  The next scan adopts the new
  # key only after its PNG exists.
  if [[ -n "$favicon_key" && ! -s "$CACHE_DIR/favicons/$favicon_key.png" ]]; then
    previous_favicon_key=""
    if [[ -s "$CACHE_DIR/slot-$resolved_slot.state" ]]; then
      IFS=$'\t' read -r _ _ _ _ _ _ previous_favicon_key \
        < "$CACHE_DIR/slot-$resolved_slot.state" || true
    fi
    if [[ "$previous_favicon_key" =~ ^[0-9a-f]{64}$ &&
          -s "$CACHE_DIR/favicons/$previous_favicon_key.png" ]]; then
      favicon_key="$previous_favicon_key"
    else
      favicon_key=""
    fi
  fi

  state_file="$CACHE_DIR/slot-$resolved_slot.state"
  temporary="$state_file.tmp.$$"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$player" "$window_index" "$tab_index" "$player_state" "$media_kind" \
    "$media_title" "$favicon_key" > "$temporary"
  /bin/mv -f "$temporary" "$state_file"
  key_file="$CACHE_DIR/slot-$resolved_slot.key"
  printf '%s\n' "$session_key" > "$key_file.tmp.$$"
  /bin/mv -f "$key_file.tmp.$$" "$key_file"
  seen_file="$CACHE_DIR/slot-$resolved_slot.seen"
  printf '%s\n' "$now" > "$seen_file.tmp.$$"
  /bin/mv -f "$seen_file.tmp.$$" "$seen_file"
done < "$scan_file"
