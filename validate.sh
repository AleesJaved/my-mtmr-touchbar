#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
TEMP_DIR="$(mktemp -d /tmp/mtmr-clean-validate.XXXXXX)"
trap '/bin/rm -rf "$TEMP_DIR"' EXIT
JQ_BIN="$(command -v jq 2>/dev/null || true)"
[[ -n "$JQ_BIN" ]] || {
  printf 'jq is required. Install it with: brew install jq\n' >&2
  exit 1
}

/usr/bin/plutil -convert xml1 -o "$TEMP_DIR/items.plist" -- "$ROOT_DIR/items.json"

for profile in \
  'core|keyboard,display,volume' \
  'media|media' \
  'audio|audio' \
  'special|productivity,vpn' \
  'full|all'; do
  profile_name="${profile%%|*}"
  profile_features="${profile#*|}"
  /bin/bash "$ROOT_DIR/build_items.sh" "$profile_features" \
    "$ROOT_DIR/items.json" "$TEMP_DIR/$profile_name.json" >/dev/null
done
[[ "$("$JQ_BIN" length "$TEMP_DIR/core.json")" == 6 ]]
[[ "$("$JQ_BIN" length "$TEMP_DIR/media.json")" == 11 ]]
[[ "$("$JQ_BIN" length "$TEMP_DIR/audio.json")" == 1 ]]
[[ "$("$JQ_BIN" length "$TEMP_DIR/special.json")" == 2 ]]
"$JQ_BIN" -e --slurp '.[0] == .[1]' \
  "$ROOT_DIR/items.json" "$TEMP_DIR/full.json" >/dev/null || {
  printf 'The all-features generator output differs from items.json.\n' >&2
  exit 1
}
[[ "$("$JQ_BIN" '[.[] | select(.type == "group") | .items[] | select(.title? == "🔉" or .type == "volume")] | length' "$TEMP_DIR/media.json")" == 0 ]] || {
  printf 'Disabled audio and volume controls leaked into the media-only profile.\n' >&2
  exit 1
}

top_level_count="$("$JQ_BIN" 'length' "$ROOT_DIR/items.json")"
[[ "$top_level_count" == "21" ]] || {
  printf 'Expected the compact 21-item main bar, found %s items.\n' "$top_level_count" >&2
  exit 1
}
slider_layout_ok="$("$JQ_BIN" '
  ([.[] | select(.type == "brightness") | .width] == [1, 112]) and
  ([.[] | select(.type == "volume") | .width] == [112]) and
  ([.[] | select(.type == "brightness") | .align] == ["left", "left"]) and
  ([.[] | select(.type == "volume") | .align] == ["left"])
' "$ROOT_DIR/items.json")"
[[ "$slider_layout_ok" == "true" ]] || {
  printf 'The hidden keyboard and visible display/volume sliders must retain their routes and widths.\n' >&2
  exit 1
}
main_geometry_ok="$("$JQ_BIN" '
  (.[0].type == "staticButton" and .[0].width == 36) and
  (.[1].type == "brightness" and .[1].width == 1) and
  (.[2].type == "staticButton" and .[2].width == 36) and
  (.[3].type == "brightness" and .[3].width == 112) and
  (.[4].type == "staticButton" and .[4].width == 36) and
  (.[5].type == "volume" and .[5].width == 112) and
  (.[6].title == "▶ Start" and .[6].width == 112) and
  (.[7].title == "🔓" and .[7].width == 38) and
  ([.[8:12][] | .width] == [1, 1, 1, 1]) and
  (.[12].title == "↶10" and .[12].width == 42) and
  (.[13].title == "↷10" and .[13].width == 42) and
  (.[14].type == "previous" and .[14].width == 34) and
  (.[15].type == "staticButton" and .[15].title == "" and .[15].width == 3 and ((.[15].actions // []) | length) == 0) and
  (.[16].title == "__MPRIMARY__" and .[16].width == 34 and .[16].image.filePath != null) and
  (.[17].type == "next" and .[17].width == 34) and
  (.[18].type == "group" and .[18].width == 0 and .[18].align == "left") and
  (.[19].title == "__BUDS__" and .[19].width == 1) and
  (.[20].width == 1)
' "$ROOT_DIR/items.json")"
[[ "$main_geometry_ok" == "true" ]] || {
  printf 'The compact main-bar spacing contract has changed.\n' >&2
  exit 1
}
refresh_shell_count="$("$JQ_BIN" '[.. | objects | select(.type? == "shellScriptTitledButton")] | length' "$ROOT_DIR/items.json")"
[[ "$refresh_shell_count" == "0" ]] || {
  printf 'No Touch Bar item may launch a shell command on a refresh interval.\n' >&2
  exit 1
}

for script in "$ROOT_DIR/install.sh" "$ROOT_DIR/setup.sh" \
  "$ROOT_DIR/build_items.sh" "$ROOT_DIR/validate.sh" "$ROOT_DIR/helpers/"*.sh; do
  /bin/bash -n "$script"
  [[ -x "$script" ]] || { printf 'Script is not executable: %s\n' "$script" >&2; exit 1; }
done

for apple_script in "$ROOT_DIR/helpers/"*.applescript; do
  /usr/bin/osacompile -o "$TEMP_DIR/$(basename "$apple_script").scpt" "$apple_script"
done

for required in \
  audio_icon.sh vpn_icon.sh toggle_audio.sh toggle_xvpn.sh seek_media.sh \
  media_scan.sh \
  media_agent_cycle.sh media_slot_action.sh main_primary_action.sh \
  main_secondary_action.sh favicon_cache.sh \
  zen_favicon_lookup.sh \
  player_control.sh super_productivity_display.sh super_productivity_action.sh \
  zen_finalize_bridge.sh common.sh \
  toggle_buds_mode.sh set_buds_mode.sh buds_mode_worker.sh \
  media_sessions.applescript \
  toggle_browser_media.applescript brightness_bridge.c media_key.c \
  brightnessctl.c budsctl.m; do
  [[ -f "$ROOT_DIR/helpers/$required" ]] || { printf 'Missing helper: %s\n' "$required" >&2; exit 1; }
done

[[ -f "$ROOT_DIR/helpers/keyboard_brightnessctl.m" ]] || { printf 'Missing keyboard brightness source.\n' >&2; exit 1; }
[[ -f "$ROOT_DIR/helpers/media_agent.m" ]] || { printf 'Missing media-agent source.\n' >&2; exit 1; }
[[ -f "$ROOT_DIR/helpers/media_agent_info.plist" ]] || { printf 'Missing media-agent Info.plist.\n' >&2; exit 1; }
[[ -f "$ROOT_DIR/helpers/media_agent_entitlements.plist" ]] || { printf 'Missing media-agent entitlements.\n' >&2; exit 1; }
[[ -f "$ROOT_DIR/helpers/zen_native_host.m" ]] || { printf 'Missing Zen native-host source.\n' >&2; exit 1; }
[[ -f "$ROOT_DIR/zen-extension/manifest.json" ]] || { printf 'Missing Zen extension manifest.\n' >&2; exit 1; }
[[ -f "$ROOT_DIR/zen-extension/background.js" ]] || { printf 'Missing Zen extension background script.\n' >&2; exit 1; }
[[ -f "$ROOT_DIR/third_party/mac-brightnessctl-LICENSE.txt" ]] || { printf 'Missing third-party license.\n' >&2; exit 1; }

for icon in brightness-emoji.png keyboard-emoji.png playpause-emoji.png volume-emoji.png; do
  [[ -s "$ROOT_DIR/assets/$icon" ]] || { printf 'Missing icon: %s\n' "$icon" >&2; exit 1; }
done

while IFS= read -r reference; do
  filename="${reference##*/}"
  if [[ "$reference" == *"clean-preset/"* &&
        ! -f "$ROOT_DIR/helpers/$filename" && ! -f "$ROOT_DIR/assets/$filename" ]]; then
    printf 'items.json references a missing bundle file: %s\n' "$reference" >&2
    exit 1
  fi
done < <("$JQ_BIN" -r '.. | .filePath? // empty' "$ROOT_DIR/items.json")

while IFS= read -r value; do
  if [[ "$value" =~ clean-preset/([A-Za-z0-9_-]+\.sh) ]]; then
    referenced_script="${BASH_REMATCH[1]}"
    [[ -f "$ROOT_DIR/helpers/$referenced_script" ]] || {
      printf 'Action references a missing helper: %s\n' "$referenced_script" >&2
      exit 1
    }
  fi
done < <("$JQ_BIN" -r '.. | strings' "$ROOT_DIR/items.json")

group_refreshers="$("$JQ_BIN" '[.[] | select(.type == "group") | .items[] | select(.type == "shellScriptTitledButton")] | length' "$ROOT_DIR/items.json")"
[[ "$group_refreshers" == "0" ]] || {
  printf 'The media panel must not contain shell refresh items.\n' >&2
  exit 1
}
marker_count="$("$JQ_BIN" '[.[] | select(.type == "group") | .items[] | select((.title? // "") | startswith("__MPS_"))] | length' "$ROOT_DIR/items.json")"
[[ "$marker_count" == "48" ]] || {
  printf 'Expected 48 cached media-control markers, found %s.\n' "$marker_count" >&2
  exit 1
}
main_media_marker_count="$("$JQ_BIN" '[.[] | select((.title? // "") | startswith("__MSECONDARY_"))] | length' "$ROOT_DIR/items.json")"
[[ "$main_media_marker_count" == "4" ]] || {
  printf 'Expected four fixed main-bar media positions, found %s.\n' "$main_media_marker_count" >&2
  exit 1
}
main_primary_marker_count="$("$JQ_BIN" '[.[] | select(.title? == "__MPRIMARY__")] | length' "$ROOT_DIR/items.json")"
[[ "$main_primary_marker_count" == "1" ]] || {
  printf 'Expected one promoted-session media marker, found %s.\n' "$main_primary_marker_count" >&2
  exit 1
}
main_primary_fallback_count="$("$JQ_BIN" '[.[] | select(.title? == "__MPRIMARY_FALLBACK__")] | length' "$ROOT_DIR/items.json")"
[[ "$main_primary_fallback_count" == "0" ]] || {
  printf 'The separate primary fallback must not reintroduce an asymmetric stack gap.\n' >&2
  exit 1
}
main_primary_long_taps="$("$JQ_BIN" '[.[] | select(((.title? // "") | startswith("__MPRIMARY"))) | .actions[]? | select(.trigger == "longTap" and (.shellArguments[-1] == "io.local.mtmr.show-media-panel"))] | length' "$ROOT_DIR/items.json")"
[[ "$main_primary_long_taps" == "1" ]] || {
  printf 'The unified primary-session button must retain the media-panel hold action.\n' >&2
  exit 1
}
keyboard_slider_taps="$("$JQ_BIN" '[.[0].actions[]? | select(.trigger == "singleTap" and (.shellArguments[-1] == "io.local.mtmr.show-keyboard-slider"))] | length' "$ROOT_DIR/items.json")"
keyboard_slider_marker="$("$JQ_BIN" -r '.[0].title // ""' "$ROOT_DIR/items.json")"
[[ "$keyboard_slider_taps" == "1" && "$keyboard_slider_marker" == "__KBD__" ]] || {
  printf 'The keyboard icon must expose the hidden keyboard slider with one stable tap.\n' >&2
  exit 1
}
/usr/bin/grep -q 'keyboard-gesture.ready' "$ROOT_DIR/helpers/brightness_bridge.c" || {
  printf 'The continuous keyboard-brightness gesture hook is missing.\n' >&2
  exit 1
}
sound_audio_icon_count="$("$JQ_BIN" '[.[] | select(.type == "group") | .items[] | select(.title? == "🔉" and .width == 1)] | length' "$ROOT_DIR/items.json")"
[[ "$sound_audio_icon_count" == "1" ]] || {
  printf 'Expected one cached audio icon beside the sound-panel slider, found %s.\n' "$sound_audio_icon_count" >&2
  exit 1
}
buds_button_ok="$("$JQ_BIN" '
  [ .[] | select(.title? == "__BUDS__" and .width == 1) |
    .actions[]? | select(.trigger == "singleTap" and
      ((.shellArguments[-1] // "") | contains("toggle_buds_mode.sh"))) ] | length == 1
' "$ROOT_DIR/items.json")"
[[ "$buds_button_ok" == "true" ]] || {
  printf 'The cached Galaxy Buds mode button or its tap action is missing.\n' >&2
  exit 1
}
/usr/bin/grep -q 'buds-button.ready' "$ROOT_DIR/helpers/brightness_bridge.c" || {
  printf 'The cached Galaxy Buds renderer hook is missing.\n' >&2
  exit 1
}
/usr/bin/grep -q 'volume-sync.ready' "$ROOT_DIR/helpers/brightness_bridge.c" || {
  printf 'The event-driven output-volume slider synchronizer is missing.\n' >&2
  exit 1
}
/usr/bin/grep -q 'SCNetworkConnectionScheduleWithRunLoop' "$ROOT_DIR/helpers/brightness_bridge.c" || {
  printf 'The event-driven X-VPN status listener is missing.\n' >&2
  exit 1
}
/usr/bin/grep -q 'io.local.mtmr.xvpn-ui-toggle' "$ROOT_DIR/helpers/brightness_bridge.c" || {
  printf 'The one-shot X-VPN UI action listener is missing.\n' >&2
  exit 1
}
/usr/bin/grep -q 'io.local.mtmr.media-cache-changed' "$ROOT_DIR/helpers/media_agent.m" || {
  printf 'The media agent is not publishing event-driven cache updates.\n' >&2
  exit 1
}
/usr/bin/grep -q 'io.local.mtmr.media-cache-changed' "$ROOT_DIR/helpers/brightness_bridge.c" || {
  printf 'The Touch Bar renderer is not subscribed to media cache updates.\n' >&2
  exit 1
}
if /usr/bin/grep -R -q 'panel\.active' "$ROOT_DIR/helpers"; then
  printf 'The obsolete media heartbeat loop must not be reintroduced.\n' >&2
  exit 1
fi
/usr/bin/grep -q 'timeoutInterval = 1.0' "$ROOT_DIR/helpers/media_agent.m" || {
  printf 'The Super Productivity request must retain its bounded timeout.\n' >&2
  exit 1
}
/usr/bin/grep -q 'superProductivityFailureCount >= 3' "$ROOT_DIR/helpers/media_agent.m" || {
  printf 'Super Productivity API failures must clear stale task state.\n' >&2
  exit 1
}
/usr/bin/grep -q 'addPort:idlePort' "$ROOT_DIR/helpers/media_agent.m" || {
  printf 'The disabled background-agent profile must remain alive without polling.\n' >&2
  exit 1
}
for startup_key in LimitLoadToSessionType ThrottleInterval 'launchctl enable'; do
  /usr/bin/grep -q "$startup_key" "$ROOT_DIR/install.sh" || {
    printf 'Missing login-startup hardening: %s\n' "$startup_key" >&2
    exit 1
  }
done
/usr/bin/grep -q 'bootstrap_login_job' "$ROOT_DIR/install.sh" || {
  printf 'The installer must retry transient launchd bootstrap failures.\n' >&2
  exit 1
}
/usr/bin/grep -q 'wait_for_job_unload' "$ROOT_DIR/install.sh" || {
  printf 'The installer must wait for launchd teardown before reloading jobs.\n' >&2
  exit 1
}

if /usr/bin/grep -Eq 'KEYBOARD|DISPLAY|MEDIA|VOLUME|Audio:|VPN:|Setup|Other|\?' "$ROOT_DIR/items.json"; then
  printf 'Forbidden visible label found in items.json.\n' >&2
  exit 1
fi

audio_output="$(/bin/bash "$ROOT_DIR/helpers/audio_icon.sh")"
vpn_output="$(/bin/bash "$ROOT_DIR/helpers/vpn_icon.sh")"
[[ -z "$audio_output" || "$audio_output" == "🎧" || "$audio_output" == "🔊" ]] || exit 1
[[ "$vpn_output" == "🔒" || "$vpn_output" == "🔓" ]] || exit 1

/usr/bin/grep -q 'acquire_lock "$LOCK_DIR"' "$ROOT_DIR/helpers/toggle_xvpn.sh" || {
  printf 'The X-VPN toggle must retain its single-worker lock.\n' >&2
  exit 1
}
/usr/bin/grep -q 'nohup /bin/bash "$0" --worker' "$ROOT_DIR/helpers/toggle_xvpn.sh" || {
  printf 'The X-VPN Network Extension operation must remain asynchronous.\n' >&2
  exit 1
}
/usr/bin/grep -q 'pgrep -x "X-VPN"' "$ROOT_DIR/helpers/toggle_xvpn.sh" || {
  printf 'The X-VPN launch-if-closed check is missing.\n' >&2
  exit 1
}
if /usr/bin/grep -Eq 'xvpn_click|System Events|tell application "X-VPN"' \
    "$ROOT_DIR/helpers/toggle_xvpn.sh" "$ROOT_DIR/install.sh"; then
  printf 'X-VPN must not use UI or Accessibility automation.\n' >&2
  exit 1
fi
if /usr/bin/grep -q 'xvpn-ax-tree' "$ROOT_DIR/helpers/brightness_bridge.c"; then
  printf 'Temporary X-VPN Accessibility diagnostics must not ship.\n' >&2
  exit 1
fi

/usr/bin/xcrun clang -fsyntax-only -Wall -Wextra -Werror "$ROOT_DIR/helpers/brightnessctl.c"
/usr/bin/xcrun clang -fsyntax-only -Wall -Wextra -Werror "$ROOT_DIR/helpers/brightness_bridge.c"
/usr/bin/xcrun clang -fsyntax-only -Wall -Wextra -Werror "$ROOT_DIR/helpers/media_key.c"
/usr/bin/xcrun clang -fsyntax-only -Wall -Wextra -Werror -fobjc-arc "$ROOT_DIR/helpers/keyboard_brightnessctl.m"
/usr/bin/xcrun clang -fsyntax-only -Wall -Wextra -Werror -fobjc-arc "$ROOT_DIR/helpers/media_agent.m"
/usr/bin/xcrun clang -fsyntax-only -Wall -Wextra -Werror -fobjc-arc "$ROOT_DIR/helpers/zen_native_host.m"
/usr/bin/xcrun clang -fsyntax-only -Wall -Wextra -Werror -fobjc-arc "$ROOT_DIR/helpers/budsctl.m"
/usr/bin/plutil -lint "$ROOT_DIR/helpers/media_agent_info.plist" "$ROOT_DIR/helpers/media_agent_entitlements.plist" >/dev/null
"$JQ_BIN" empty "$ROOT_DIR/zen-extension/manifest.json"
if command -v node >/dev/null 2>&1; then
  node --check "$ROOT_DIR/zen-extension/background.js"
fi

printf 'Validation passed.\n'
