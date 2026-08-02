#!/bin/bash
set -u

HELPER_DIR="${MTMR_HELPER_DIR:-$HOME/Library/Application Support/MTMR/clean-preset}"
delta="${1:-}"
case "$delta" in
  -10|10) ;;
  *) exit 2 ;;
esac

# Read the frontmost bundle identifier from LaunchServices without an
# Accessibility/UI query. This happens once, only after a tap.
front_bundle="${2:-}"
if [[ -z "$front_bundle" ]]; then
  front_asn="$(/usr/bin/lsappinfo front 2>/dev/null || true)"
  front_bundle="$(/usr/bin/lsappinfo info -only bundleid "$front_asn" 2>/dev/null \
    | /usr/bin/sed -n 's/.*"CFBundleIdentifier"="\([^"]*\)".*/\1/p')"
fi

if [[ "$delta" == "-10" ]]; then
  browser_action="seek-back"
else
  browser_action="seek-forward"
fi

# Chromium and Safari expose their active tab through AppleScript. Execute the
# media-element seek directly instead of relying on site-specific J/L keys.
browser_key=""
case "$front_bundle" in
  com.google.Chrome|com.google.Chrome.canary|org.chromium.Chromium|com.microsoft.edgemac)
    browser_key="chrome"
    ;;
  com.brave.Browser)
    browser_key="brave"
    ;;
  company.thebrowser.Browser)
    browser_key="arc"
    ;;
  com.apple.Safari)
    browser_key="safari"
    ;;
esac
if [[ -n "$browser_key" ]]; then
  /usr/bin/osascript \
    "$HELPER_DIR/toggle_browser_media.applescript" \
    "$browser_key" 0 0 "$browser_action" >/dev/null 2>&1 || true
  exit 0
fi

# Zen's installed extension can target the active tab directly, even while the
# custom media panel is closed. The native host consumes this tiny request on
# its next heartbeat; no Accessibility keystroke or UI scan is involved.
if [[ "$front_bundle" == "app.zen-browser.zen" ]]; then
  request_dir="$HELPER_DIR/media-cache/zen-requests"
  /bin/mkdir -p "$request_dir"
  target_tab=""
  fallback_tab=""
  for state_file in "$HELPER_DIR/media-cache"/slot-{1..12}.state; do
    [[ -s "$state_file" ]] || continue
    IFS=$'\t' read -r player window_index tab_index player_state media_kind media_title favicon_key < "$state_file" || continue
    [[ "$player" == "zen" && "$window_index" =~ ^[0-9]+$ ]] || continue
    [[ -z "$fallback_tab" ]] && fallback_tab="$window_index"
    if [[ "$player_state" == "playing" ]]; then
      target_tab="$window_index"
      break
    fi
  done
  target_tab="${target_tab:-${fallback_tab:-active}}"
  request_file="$request_dir/request.$$.state"
  temporary="$request_file.tmp"
  printf 'zen\t%s\t0\t%s\n' "$target_tab" "$browser_action" > "$temporary"
  /bin/mv -f "$temporary" "$request_file"
  exit 0
fi

# This runs only after a tap. MTMR launches it as an independent process.
/usr/bin/osascript - "$delta" "$front_bundle" <<'APPLESCRIPT'
on clampPosition(valueToClamp)
    if valueToClamp < 0 then return 0
    return valueToClamp
end clampPosition

on browserShortcut(seekAmount)
    tell application "System Events"
        if seekAmount < 0 then
            keystroke "j"
        else
            keystroke "l"
        end if
    end tell
end browserShortcut

on run argv
    set seekAmount to (item 1 of argv) as integer
    set frontBundle to item 2 of argv

    if frontBundle is "com.spotify.client" then
        tell application "Spotify"
            set player position to my clampPosition((player position) + seekAmount)
        end tell
        return
    end if

    if frontBundle is "com.apple.Music" then
        tell application "Music"
            set player position to my clampPosition((player position) + seekAmount)
        end tell
        return
    end if

    if frontBundle is "com.apple.QuickTimePlayerX" then
        tell application "QuickTime Player"
            if (count documents) is 0 then return
            set current time of document 1 to my clampPosition((current time of document 1) + seekAmount)
        end tell
        return
    end if

    if frontBundle is "org.videolan.vlc" then
        tell application "VLC"
            set current time to my clampPosition((current time) + seekAmount)
        end tell
        return
    end if

    if frontBundle is "org.mozilla.firefox" then
        my browserShortcut(seekAmount)
    end if
end run
APPLESCRIPT
