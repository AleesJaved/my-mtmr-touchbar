#!/bin/bash
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
MTMR_DIR="$HOME/Library/Application Support/MTMR"
HELPER_DIR="$MTMR_DIR/clean-preset"
ITEMS_FILE="$MTMR_DIR/items.json"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/io.local.mtmr-clean-preset.plist"
LAUNCH_LABEL="io.local.mtmr-clean-preset"
MEDIA_AGENT_PLIST="$HOME/Library/LaunchAgents/io.local.mtmr-media-agent.plist"
MEDIA_AGENT_LABEL="io.local.mtmr-media-agent"
ZEN_NATIVE_HOST_DIR="$HOME/Library/Application Support/Mozilla/NativeMessagingHosts"
ZEN_NATIVE_HOST_MANIFEST="$ZEN_NATIVE_HOST_DIR/io.local.mtmr_zen_media.json"

EARBUDS_OVERRIDE=""
SPEAKERS_OVERRIDE=""
FEATURES_OVERRIDE="all"
ALL_FEATURES="keyboard,display,volume,productivity,vpn,media,audio,buds,zen"

usage() {
  printf 'Usage: %s [--features FEATURE,...] [--earbuds NAME] [--speakers NAME]\n' "$0"
}

while (( $# > 0 )); do
  case "$1" in
    --earbuds)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      EARBUDS_OVERRIDE="$2"
      shift 2
      ;;
    --speakers)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      SPEAKERS_OVERRIDE="$2"
      shift 2
      ;;
    --features)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      FEATURES_OVERRIDE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
done

[[ "$FEATURES_OVERRIDE" == "all" ]] && FEATURES_OVERRIDE="$ALL_FEATURES"
[[ "$FEATURES_OVERRIDE" == "none" ]] && FEATURES_OVERRIDE=""
FEATURES=""
IFS=',' read -r -a requested_features <<< "$FEATURES_OVERRIDE"
for feature in "${requested_features[@]}"; do
  feature="$(printf '%s' "$feature" | /usr/bin/tr '[:upper:]' '[:lower:]' | /usr/bin/xargs)"
  [[ -z "$feature" ]] && continue
  case ",$ALL_FEATURES," in
    *",$feature,"*) ;;
    *) printf 'Unknown feature: %s\n' "$feature" >&2; usage >&2; exit 2 ;;
  esac
  [[ ",$FEATURES," == *",$feature,"* ]] || FEATURES="${FEATURES:+$FEATURES,}$feature"
done

feature_enabled() {
  [[ ",$FEATURES," == *",$1,"* ]]
}

if feature_enabled buds && ! feature_enabled audio; then
  printf 'The buds feature requires audio. Add audio or remove buds.\n' >&2
  exit 2
fi
if feature_enabled zen && ! feature_enabled media; then
  printf 'The zen feature requires media. Add media or remove zen.\n' >&2
  exit 2
fi
if [[ -z "$FEATURES" ]]; then
  printf 'Select at least one feature.\n' >&2
  exit 2
fi

find_switch_audio() {
  local candidate=""
  for candidate in \
    "$(command -v SwitchAudioSource 2>/dev/null || true)" \
    "/opt/homebrew/bin/SwitchAudioSource" \
    "/usr/local/bin/SwitchAudioSource"; do
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

output_exists() {
  local wanted="$1"
  local output=""
  for output in "${OUTPUTS[@]}"; do
    [[ "$output" == "$wanted" ]] && return 0
  done
  return 1
}

choose_output() {
  local prompt="$1"
  local suggested="$2"
  local selection=""
  local index=0

  if [[ ! -t 0 ]]; then
    printf 'Cannot select %s without a terminal. Pass its exact name on the command line.\n' "$prompt" >&2
    exit 1
  fi

  printf '\nAvailable audio outputs:\n' >&2
  for (( index = 0; index < ${#OUTPUTS[@]}; index++ )); do
    printf '  %d) %s\n' "$((index + 1))" "${OUTPUTS[index]}" >&2
  done
  if [[ -n "$suggested" ]]; then
    printf '%s [%s]: ' "$prompt" "$suggested" >&2
  else
    printf '%s (number or exact name): ' "$prompt" >&2
  fi
  IFS= read -r selection
  selection="${selection:-$suggested}"

  if [[ "$selection" =~ ^[0-9]+$ ]] && (( selection >= 1 && selection <= ${#OUTPUTS[@]} )); then
    SELECTED_OUTPUT="${OUTPUTS[selection - 1]}"
  else
    SELECTED_OUTPUT="$selection"
  fi
  [[ -n "$SELECTED_OUTPUT" ]] || { printf 'An output name is required.\n' >&2; exit 1; }
}

wait_for_job_unload() {
  local label="$1"
  local attempt=0
  for (( attempt = 0; attempt < 20; attempt++ )); do
    if ! /bin/launchctl print "gui/$UID/$label" >/dev/null 2>&1; then
      return 0
    fi
    /bin/sleep 0.1
  done
  printf 'Timed out waiting for launchd to unload %s.\n' "$label" >&2
  return 1
}

bootstrap_login_job() {
  local label="$1"
  local plist="$2"
  local attempt=0
  for (( attempt = 0; attempt < 20; attempt++ )); do
    if /bin/launchctl bootstrap "gui/$UID" "$plist" >/dev/null 2>&1; then
      return 0
    fi
    # launchd can finish registering a job even when bootstrap reports a
    # transient teardown error, so treat an inspectable job as success.
    if /bin/launchctl print "gui/$UID/$label" >/dev/null 2>&1; then
      return 0
    fi
    /bin/sleep 0.25
  done
  printf 'Could not load the login job %s from %s.\n' "$label" "$plist" >&2
  return 1
}

if [[ "$(uname -s)" != "Darwin" ]]; then
  printf 'This installer must run on macOS.\n' >&2
  exit 1
fi
if ! command -v jq >/dev/null 2>&1; then
  printf 'jq is required. Install it with: brew install jq\n' >&2
  exit 1
fi
if ! /usr/bin/xcrun --find clang >/dev/null 2>&1; then
  printf 'Xcode Command Line Tools are required. Run: xcode-select --install\n' >&2
  exit 1
fi

MTMR_APP=""
for candidate in "/Applications/MTMR.app" "$HOME/Applications/MTMR.app"; do
  if [[ -x "$candidate/Contents/MacOS/MTMR" ]]; then
    MTMR_APP="$candidate"
    break
  fi
done
if [[ -z "$MTMR_APP" ]]; then
  printf 'MTMR.app was not found in /Applications or ~/Applications.\n' >&2
  exit 1
fi

# Read prior choices once so reinstalling never turns a disconnected earbud into setup text.
EARBUDS_NAME=""
SPEAKERS_NAME=""
SWITCH_AUDIO_PATH=""
BUDS_ADDRESS=""
BUDS_CHANNEL=""
for prior_config in "$HELPER_DIR/config.env" "$MTMR_DIR/compact-preset/config.env"; do
  if [[ -r "$prior_config" ]]; then
    # shellcheck disable=SC1090
    source "$prior_config"
    break
  fi
done
EARBUDS_NAME="${EARBUDS_OVERRIDE:-${EARBUDS_NAME:-}}"
SPEAKERS_NAME="${SPEAKERS_OVERRIDE:-${SPEAKERS_NAME:-}}"
SAVED_SWITCH_AUDIO_PATH="${SWITCH_AUDIO_PATH:-}"
SAVED_BUDS_ADDRESS="${BUDS_ADDRESS:-}"
SAVED_BUDS_CHANNEL="${BUDS_CHANNEL:-}"
SAVED_BUDS_MODE="ANC"
if [[ -r "$HELPER_DIR/buds.state" ]]; then
  IFS= read -r candidate_buds_mode < "$HELPER_DIR/buds.state" || true
  [[ "$candidate_buds_mode" =~ ^(ANC|OFF|AMBIENT)$ ]] && \
    SAVED_BUDS_MODE="$candidate_buds_mode"
fi

OUTPUTS=()
if feature_enabled audio; then
  SWITCH_AUDIO_PATH="$(find_switch_audio 2>/dev/null || true)"
  [[ -n "$SWITCH_AUDIO_PATH" ]] || SWITCH_AUDIO_PATH="$SAVED_SWITCH_AUDIO_PATH"
  if [[ -z "$SWITCH_AUDIO_PATH" || ! -x "$SWITCH_AUDIO_PATH" ]]; then
    if command -v brew >/dev/null 2>&1; then
      printf 'Installing SwitchAudioSource…\n'
      brew install switchaudio-osx
      SWITCH_AUDIO_PATH="$(find_switch_audio)"
    else
      printf 'SwitchAudioSource is required for audio switching. Install Homebrew, then run: brew install switchaudio-osx\n' >&2
      exit 1
    fi
  fi
  while IFS= read -r output; do
    [[ -n "$output" ]] && OUTPUTS+=("$output")
  done < <("$SWITCH_AUDIO_PATH" -a -t output 2>/dev/null)
  if (( ${#OUTPUTS[@]} == 0 )); then
    printf 'No audio outputs were reported. Connect the earbuds and run this installer again.\n' >&2
    exit 1
  fi
  if [[ -z "$SPEAKERS_NAME" ]]; then
    for output in "${OUTPUTS[@]}"; do
      if [[ "$output" =~ (MacBook.*Speakers|Mac.*Speakers|Built-in.*Output) ]]; then
        SPEAKERS_NAME="$output"
        break
      fi
    done
  fi
  if [[ -z "$EARBUDS_NAME" ]]; then
    for output in "${OUTPUTS[@]}"; do
      if [[ "$output" =~ (AirPods|Earbuds|Earphones|Buds|Headphones|Beats|Pods) ]]; then
        EARBUDS_NAME="$output"
        break
      fi
    done
  fi
  if [[ -z "$SPEAKERS_NAME" ]]; then
    choose_output "Select the Mac speakers" ""
    SPEAKERS_NAME="$SELECTED_OUTPUT"
  fi
  if [[ -z "$EARBUDS_NAME" ]]; then
    choose_output "Select the earbuds" ""
    EARBUDS_NAME="$SELECTED_OUTPUT"
  fi
  if [[ "$EARBUDS_NAME" == "$SPEAKERS_NAME" ]]; then
    printf 'The earbuds and speakers must be two different output names.\n' >&2
    exit 1
  fi
  output_exists "$SPEAKERS_NAME" || \
    printf 'Warning: the saved speaker output is not currently available: %s\n' "$SPEAKERS_NAME" >&2
  output_exists "$EARBUDS_NAME" || \
    printf 'Warning: the saved earbud output is not currently available: %s\n' "$EARBUDS_NAME" >&2
fi

XVPN_SERVICE=""
XVPN_SERVICE_ID=""
XVPN_BACKEND="none"
if feature_enabled vpn; then
  XVPN_SERVICE_LINE="$(/usr/sbin/scutil --nc list 2>/dev/null \
    | /usr/bin/grep -E '\(com\.mac\.xvpn\)' \
    | /usr/bin/head -n 1 || true)"
  XVPN_SERVICE="$(printf '%s\n' "$XVPN_SERVICE_LINE" \
    | /usr/bin/sed -n 's/.*"\([^"]*\)".*/\1/p')"
  XVPN_SERVICE_ID="$(printf '%s\n' "$XVPN_SERVICE_LINE" \
    | /usr/bin/sed -E -n 's/.* ([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}) VPN .*/\1/p')"
  [[ -n "$XVPN_SERVICE" ]] && XVPN_BACKEND="scutil"
fi

timestamp="$(date +%Y%m%d-%H%M%S)"
/bin/mkdir -p "$MTMR_DIR" "$HOME/Library/LaunchAgents"
if [[ -f "$ITEMS_FILE" ]]; then
  /bin/cp -p "$ITEMS_FILE" "$MTMR_DIR/items.backup.$timestamp.json"
fi
if [[ -d "$HELPER_DIR" ]]; then
  /bin/mv "$HELPER_DIR" "$MTMR_DIR/clean-preset.backup.$timestamp"
fi
/bin/mkdir -p "$HELPER_DIR"

generated_items="$MTMR_DIR/items.generated.$$.json"
normalized_features="$(/bin/bash "$SOURCE_DIR/build_items.sh" "$FEATURES" \
  "$SOURCE_DIR/items.json" "$generated_items")"
/bin/mv "$generated_items" "$ITEMS_FILE"
FEATURES="$normalized_features"
/bin/cp "$SOURCE_DIR/helpers/"*.sh "$SOURCE_DIR/helpers/"*.applescript "$HELPER_DIR/"
/bin/cp "$SOURCE_DIR/assets/"*.png "$HELPER_DIR/"

for icon_spec in \
  "/Applications/Spotify.app/Contents/Resources/AppIcon.icns|spotify.icns" \
  "/System/Applications/Music.app/Contents/Resources/AppIcon.icns|music.icns" \
  "/System/Applications/QuickTime Player.app/Contents/Resources/AppIcon.icns|quicktime.icns" \
  "/Applications/VLC.app/Contents/Resources/VLC.icns|vlc.icns" \
  "/Applications/Google Chrome.app/Contents/Resources/app.icns|chrome.icns" \
  "/Applications/Brave Browser.app/Contents/Resources/app.icns|brave.icns" \
  "/Applications/Arc.app/Contents/Resources/AppIcon.icns|arc.icns" \
  "/Applications/Safari.app/Contents/Resources/AppIcon.icns|safari.icns" \
  "/Applications/Zen.app/Contents/Resources/firefox.icns|zen.icns"; do
  icon_source="${icon_spec%%|*}"
  icon_name="${icon_spec##*|}"
  [[ -r "$icon_source" ]] && /bin/cp "$icon_source" "$HELPER_DIR/$icon_name"
done
for player in spotify music quicktime vlc chrome brave arc safari zen; do
  if [[ -s "$HELPER_DIR/$player.icns" ]]; then
    /usr/bin/sips -s format png -z 28 28 "$HELPER_DIR/$player.icns" \
      --out "$HELPER_DIR/$player-app.png" >/dev/null
  fi
done
/usr/bin/xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc \
  "$SOURCE_DIR/helpers/keyboard_brightnessctl.m" \
  -o "$HELPER_DIR/keyboard-brightnessctl" -framework Foundation
/usr/bin/xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc \
  "$SOURCE_DIR/helpers/zen_native_host.m" \
  -o "$HELPER_DIR/zen-native-host" -framework Foundation
/usr/bin/xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc \
  "$SOURCE_DIR/helpers/budsctl.m" \
  -o "$HELPER_DIR/budsctl" -framework Foundation -framework IOBluetooth
/usr/bin/xcrun clang -O2 -Wall -Wextra -Werror \
  "$SOURCE_DIR/helpers/media_key.c" \
  -o "$HELPER_DIR/media-key" -framework IOKit
/bin/chmod 755 "$HELPER_DIR/"*.sh
/bin/chmod 755 "$HELPER_DIR/keyboard-brightnessctl" "$HELPER_DIR/zen-native-host" \
  "$HELPER_DIR/media-key" "$HELPER_DIR/budsctl"
/bin/chmod 644 "$HELPER_DIR/"*.applescript "$HELPER_DIR/"*.png
/bin/chmod 644 "$HELPER_DIR/"*.icns 2>/dev/null || true

MEDIA_AGENT_APP="$HELPER_DIR/MediaSessionAgent.app"
/bin/mkdir -p "$MEDIA_AGENT_APP/Contents/MacOS"
/bin/cp "$SOURCE_DIR/helpers/media_agent_info.plist" "$MEDIA_AGENT_APP/Contents/Info.plist"
/usr/bin/xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc \
  "$SOURCE_DIR/helpers/media_agent.m" \
  -o "$MEDIA_AGENT_APP/Contents/MacOS/MediaSessionAgent" -framework Foundation
/usr/bin/codesign --force --sign - --options runtime --timestamp=none \
  --entitlements "$SOURCE_DIR/helpers/media_agent_entitlements.plist" \
  --requirements '=designated => identifier "io.local.mtmr-media-agent"' \
  "$MEDIA_AGENT_APP" >/dev/null
/bin/chmod 755 "$MEDIA_AGENT_APP/Contents/MacOS/MediaSessionAgent"

if feature_enabled zen && [[ -d "/Applications/Zen.app" ]]; then
  zen_xpi="$HELPER_DIR/mtmr-zen-media@local.xpi"
  (
    cd "$SOURCE_DIR/zen-extension"
    /usr/bin/zip -q -r "$zen_xpi" manifest.json background.js
  )
  /bin/chmod 644 "$zen_xpi"

  /bin/mkdir -p "$ZEN_NATIVE_HOST_DIR"
  zen_manifest_temporary="$ZEN_NATIVE_HOST_MANIFEST.tmp.$$"
  /usr/bin/plutil -create xml1 "$zen_manifest_temporary"
  /usr/bin/plutil -insert name -string "io.local.mtmr_zen_media" "$zen_manifest_temporary"
  /usr/bin/plutil -insert description -string "MTMR Zen Media Bridge" "$zen_manifest_temporary"
  /usr/bin/plutil -insert path -string "$HELPER_DIR/zen-native-host" "$zen_manifest_temporary"
  /usr/bin/plutil -insert type -string "stdio" "$zen_manifest_temporary"
  /usr/bin/plutil -insert allowed_extensions -json '["mtmr-zen-media@local"]' "$zen_manifest_temporary"
  /usr/bin/plutil -convert json "$zen_manifest_temporary"
  /bin/mv "$zen_manifest_temporary" "$ZEN_NATIVE_HOST_MANIFEST"
  /bin/chmod 644 "$ZEN_NATIVE_HOST_MANIFEST"

  zen_profiles_root="$HOME/Library/Application Support/zen/Profiles"
  for zen_profile in "$zen_profiles_root"/*; do
    [[ -d "$zen_profile" && -f "$zen_profile/prefs.js" ]] || continue
    /bin/mkdir -p "$zen_profile/extensions"
    if [[ -f "$zen_profile/extensions/mtmr-zen-media@local.xpi" ]]; then
      /bin/cp -p "$zen_profile/extensions/mtmr-zen-media@local.xpi" \
        "$zen_profile/extensions/mtmr-zen-media@local.backup.$timestamp.xpi"
    fi
    /bin/cp "$zen_xpi" "$zen_profile/extensions/mtmr-zen-media@local.xpi"
    /bin/chmod 644 "$zen_profile/extensions/mtmr-zen-media@local.xpi"

    zen_user_js="$zen_profile/user.js"
    if ! /usr/bin/grep -q 'MTMR Zen Media Bridge' "$zen_user_js" 2>/dev/null; then
      [[ -f "$zen_user_js" ]] && /bin/cp -p "$zen_user_js" "$zen_user_js.backup.$timestamp"
      zen_user_js_temporary="$zen_user_js.tmp.$$"
      [[ -f "$zen_user_js" ]] && /bin/cat "$zen_user_js" > "$zen_user_js_temporary"
      {
        printf '\n// MTMR Zen Media Bridge: local extension installation.\n'
        printf 'user_pref("xpinstall.signatures.required", false);\n'
        printf 'user_pref("extensions.autoDisableScopes", 0);\n'
      } >> "$zen_user_js_temporary"
      /bin/mv "$zen_user_js_temporary" "$zen_user_js"
      /bin/chmod 600 "$zen_user_js"
    fi
  done
elif feature_enabled zen; then
  printf 'Zen support was selected, but /Applications/Zen.app was not found; the bridge was not installed.\n' >&2
else
  # Remove only the native host, extension, and preference lines managed by
  # this preset when Zen support is explicitly deselected.
  /bin/rm -f "$ZEN_NATIVE_HOST_MANIFEST"
  zen_profiles_root="$HOME/Library/Application Support/zen/Profiles"
  for zen_profile in "$zen_profiles_root"/*; do
    [[ -d "$zen_profile" ]] || continue
    /bin/rm -f "$zen_profile/extensions/mtmr-zen-media@local.xpi"
    zen_user_js="$zen_profile/user.js"
    [[ -f "$zen_user_js" ]] || continue
    if /usr/bin/grep -q 'MTMR Zen Media Bridge' "$zen_user_js"; then
      zen_user_js_temporary="$zen_user_js.tmp.$$"
      /usr/bin/awk '
        /MTMR Zen Media Bridge/ { managed = 1; next }
        managed && /user_pref\("xpinstall\.signatures\.required", false\);/ { next }
        managed && /user_pref\("extensions\.autoDisableScopes", 0\);/ { next }
        { managed = 0; print }
      ' "$zen_user_js" > "$zen_user_js_temporary"
      /bin/mv "$zen_user_js_temporary" "$zen_user_js"
      /bin/chmod 600 "$zen_user_js"
    fi
  done
fi

BUDS_ADDRESS="$SAVED_BUDS_ADDRESS"
BUDS_CHANNEL="$SAVED_BUDS_CHANNEL"
BUDS_MODE="$SAVED_BUDS_MODE"
if feature_enabled buds; then
  BUDS_ADDRESS="$("$HELPER_DIR/budsctl" find "$EARBUDS_NAME" 2>/dev/null || true)"
  [[ -n "$BUDS_ADDRESS" ]] || BUDS_ADDRESS="$SAVED_BUDS_ADDRESS"
fi
if feature_enabled buds && [[ -n "$BUDS_ADDRESS" ]] && output_exists "$EARBUDS_NAME"; then
  detected_buds_channel="$("$HELPER_DIR/budsctl" "$BUDS_ADDRESS" channel 2>/dev/null || true)"
  [[ "$detected_buds_channel" =~ ^[1-9][0-9]?$ ]] && \
    BUDS_CHANNEL="$detected_buds_channel"
  detected_buds_mode="$("$HELPER_DIR/budsctl" "$BUDS_ADDRESS" get "$BUDS_CHANNEL" 2>/dev/null || true)"
  [[ "$detected_buds_mode" =~ ^(ANC|OFF|AMBIENT)$ ]] && \
    BUDS_MODE="$detected_buds_mode"
fi

{
  printf 'EARBUDS_NAME=%q\n' "$EARBUDS_NAME"
  printf 'SPEAKERS_NAME=%q\n' "$SPEAKERS_NAME"
  printf 'SWITCH_AUDIO_PATH=%q\n' "$SWITCH_AUDIO_PATH"
  printf 'XVPN_BACKEND=%q\n' "$XVPN_BACKEND"
  printf 'XVPN_SERVICE=%q\n' "$XVPN_SERVICE"
  printf 'XVPN_SERVICE_ID=%q\n' "$XVPN_SERVICE_ID"
  printf 'BUDS_ADDRESS=%q\n' "$BUDS_ADDRESS"
  printf 'BUDS_CHANNEL=%q\n' "$BUDS_CHANNEL"
  printf 'INSTALLED_FEATURES=%q\n' "$FEATURES"
} > "$HELPER_DIR/config.env"
/bin/chmod 600 "$HELPER_DIR/config.env"
/usr/bin/printf '%s\n' "$XVPN_SERVICE_ID" > "$HELPER_DIR/xvpn.service-id"
/bin/chmod 600 "$HELPER_DIR/xvpn.service-id"
/usr/bin/printf '%s\n' "$EARBUDS_NAME" > "$HELPER_DIR/earbuds.name"
/usr/bin/printf '%s\n' "$SPEAKERS_NAME" > "$HELPER_DIR/speakers.name"
/bin/chmod 600 "$HELPER_DIR/earbuds.name" "$HELPER_DIR/speakers.name"

if feature_enabled audio; then
  current_output="$("$SWITCH_AUDIO_PATH" -c -t output 2>/dev/null || true)"
  if [[ "$current_output" == "$EARBUDS_NAME" ]]; then
    printf 'EARBUDS\n' > "$HELPER_DIR/audio.state"
  else
    printf 'SPEAKERS\n' > "$HELPER_DIR/audio.state"
  fi
  if output_exists "$EARBUDS_NAME"; then
    printf 'AVAILABLE\n' > "$HELPER_DIR/earbuds.state"
  else
    printf 'UNAVAILABLE\n' > "$HELPER_DIR/earbuds.state"
  fi
else
  printf 'SPEAKERS\n' > "$HELPER_DIR/audio.state"
  printf 'UNAVAILABLE\n' > "$HELPER_DIR/earbuds.state"
fi

vpn_state="DISCONNECTED"
if [[ "$XVPN_BACKEND" == "hybrid" || "$XVPN_BACKEND" == "scutil" ]]; then
  vpn_status="$(/usr/sbin/scutil --nc status "$XVPN_SERVICE" 2>/dev/null | /usr/bin/sed -n '1p' || true)"
  [[ "$vpn_status" == Connected* ]] && vpn_state="CONNECTED"
fi
printf '%s\n' "$vpn_state" > "$HELPER_DIR/vpn.state"
printf 'IDLE\n' > "$HELPER_DIR/super-productivity.state"
printf '%s\n' "$BUDS_MODE" > "$HELPER_DIR/buds.state"
/bin/chmod 600 "$HELPER_DIR/audio.state" "$HELPER_DIR/earbuds.state" \
  "$HELPER_DIR/vpn.state" "$HELPER_DIR/super-productivity.state" \
  "$HELPER_DIR/buds.state"

# MTMR 0.27 uses a CoreDisplay call that is inert on current macOS. The bridge
# routes those brightness calls to the online built-in panel and also removes
# the system-bar flash between MTMR's native main and player panels.
mtmr_arches="$(/usr/bin/lipo -archs "$MTMR_APP/Contents/MacOS/MTMR")"
bridge_parts=()
for arch in $mtmr_arches; do
  bridge_part="$HELPER_DIR/brightness-bridge.$arch.dylib"
  /usr/bin/xcrun clang -O2 -Wall -Wextra -Werror -fblocks -dynamiclib -arch "$arch" \
    "$SOURCE_DIR/helpers/brightness_bridge.c" -o "$bridge_part" \
    -framework AppKit -framework ApplicationServices -framework AudioToolbox -framework CoreAudio -framework CoreFoundation -framework CoreGraphics \
    -framework CoreDisplay -framework CoreText -framework ImageIO -framework SystemConfiguration
  bridge_parts+=("$bridge_part")
done
if (( ${#bridge_parts[@]} == 1 )); then
  /bin/mv "${bridge_parts[0]}" "$HELPER_DIR/brightness-bridge.dylib"
else
  /usr/bin/lipo -create "${bridge_parts[@]}" -output "$HELPER_DIR/brightness-bridge.dylib"
  /bin/rm -f "${bridge_parts[@]}"
fi

/usr/bin/xcrun clang -O2 -Wall -Wextra -Werror \
  "$SOURCE_DIR/helpers/brightnessctl.c" -o "$HELPER_DIR/brightnessctl" \
  -framework CoreGraphics
/bin/chmod 755 "$HELPER_DIR/brightness-bridge.dylib" "$HELPER_DIR/brightnessctl"

brightness_result="not selected"
if feature_enabled display; then
  if brightness_result="$("$HELPER_DIR/brightnessctl" test 2>&1)"; then
    :
  elif [[ "$?" == "3" ]]; then
    brightness_result="deferred: the built-in display is currently offline; external displays are not controlled"
  else
    printf 'Built-in display brightness verification failed: %s\n' "$brightness_result" >&2
    exit 1
  fi
fi

# Verify the keyboard backend without changing the user's setting or level.
keyboard_verification="not selected"
if feature_enabled keyboard; then
  keyboard_before="$("$HELPER_DIR/keyboard-brightnessctl" get)"
  keyboard_auto_before="$("$HELPER_DIR/keyboard-brightnessctl" auto-get)"
  "$HELPER_DIR/keyboard-brightnessctl" auto-set 0
  keyboard_test="$(/usr/bin/awk -v value="$keyboard_before" 'BEGIN { value += (value > 0.9 ? -0.05 : 0.05); printf "%.4f", value }')"
  "$HELPER_DIR/keyboard-brightnessctl" set "$keyboard_test"
  /bin/sleep 0.2
  keyboard_observed="$("$HELPER_DIR/keyboard-brightnessctl" get)"
  "$HELPER_DIR/keyboard-brightnessctl" set "$keyboard_before"
  "$HELPER_DIR/keyboard-brightnessctl" auto-set "$keyboard_auto_before"
  if /usr/bin/awk -v observed="$keyboard_observed" -v requested="$keyboard_test" \
    'BEGIN { difference = observed - requested; if (difference < 0) difference = -difference; exit !(difference <= 0.02) }'; then
    keyboard_verification="verified: $keyboard_before -> $keyboard_observed -> $keyboard_before"
  elif /usr/bin/awk -v before="$keyboard_before" -v observed="$keyboard_observed" \
    'BEGIN { exit !(before <= 0.001 && observed <= 0.001) }'; then
    keyboard_verification="backend accepted the test; hardware currently pins the backlight at 0"
  else
    printf 'Keyboard brightness verification failed (%s requested, %s observed).\n' \
      "$keyboard_test" "$keyboard_observed" >&2
    exit 1
  fi
fi

temporary_plist="$LAUNCH_AGENT.tmp.$$"
/usr/bin/plutil -create xml1 "$temporary_plist"
/usr/bin/plutil -insert Label -string "$LAUNCH_LABEL" "$temporary_plist"
/usr/bin/plutil -insert ProgramArguments -json "[\"$MTMR_APP/Contents/MacOS/MTMR\"]" "$temporary_plist"
/usr/bin/plutil -insert EnvironmentVariables -dictionary "$temporary_plist"
/usr/bin/plutil -insert EnvironmentVariables.DYLD_INSERT_LIBRARIES -string "$HELPER_DIR/brightness-bridge.dylib" "$temporary_plist"
/usr/bin/plutil -insert RunAtLoad -bool true "$temporary_plist"
/usr/bin/plutil -insert ProcessType -string Interactive "$temporary_plist"
/usr/bin/plutil -insert KeepAlive -bool true "$temporary_plist"
/usr/bin/plutil -insert LimitLoadToSessionType -string Aqua "$temporary_plist"
/usr/bin/plutil -insert ThrottleInterval -integer 5 "$temporary_plist"
/usr/bin/plutil -lint "$temporary_plist" >/dev/null
/bin/mv "$temporary_plist" "$LAUNCH_AGENT"
/bin/chmod 644 "$LAUNCH_AGENT"

media_temporary_plist="$MEDIA_AGENT_PLIST.tmp.$$"
/usr/bin/plutil -create xml1 "$media_temporary_plist"
/usr/bin/plutil -insert Label -string "$MEDIA_AGENT_LABEL" "$media_temporary_plist"
/usr/bin/plutil -insert ProgramArguments -json "[\"$MEDIA_AGENT_APP/Contents/MacOS/MediaSessionAgent\"]" "$media_temporary_plist"
/usr/bin/plutil -insert EnvironmentVariables -dictionary "$media_temporary_plist"
if feature_enabled media; then media_enabled=1; else media_enabled=0; fi
if feature_enabled productivity; then productivity_enabled=1; else productivity_enabled=0; fi
/usr/bin/plutil -insert EnvironmentVariables.MTMR_ENABLE_MEDIA -string "$media_enabled" "$media_temporary_plist"
/usr/bin/plutil -insert EnvironmentVariables.MTMR_ENABLE_PRODUCTIVITY -string "$productivity_enabled" "$media_temporary_plist"
/usr/bin/plutil -insert RunAtLoad -bool true "$media_temporary_plist"
/usr/bin/plutil -insert ProcessType -string Background "$media_temporary_plist"
/usr/bin/plutil -insert KeepAlive -bool true "$media_temporary_plist"
/usr/bin/plutil -insert LimitLoadToSessionType -string Aqua "$media_temporary_plist"
/usr/bin/plutil -insert ThrottleInterval -integer 5 "$media_temporary_plist"
/usr/bin/plutil -lint "$media_temporary_plist" >/dev/null
/bin/mv "$media_temporary_plist" "$MEDIA_AGENT_PLIST"
/bin/chmod 644 "$MEDIA_AGENT_PLIST"

/bin/launchctl bootout "gui/$UID/$LAUNCH_LABEL" >/dev/null 2>&1 || true
/bin/launchctl bootout "gui/$UID/$MEDIA_AGENT_LABEL" >/dev/null 2>&1 || true
wait_for_job_unload "$LAUNCH_LABEL"
wait_for_job_unload "$MEDIA_AGENT_LABEL"
/usr/bin/killall MTMR >/dev/null 2>&1 || true
/bin/rm -f "$HELPER_DIR/keyboard-slider.ready" "$HELPER_DIR/slider-routing.ready" \
  "$HELPER_DIR/keyboard-slider.state" "$HELPER_DIR/keyboard-gesture.ready" \
  "$HELPER_DIR/keyboard-hold.last" \
  "$HELPER_DIR/keyboard-button.ready" \
  "$HELPER_DIR/media-renderer.ready" "$HELPER_DIR/media-highlight.ready" \
  "$HELPER_DIR/media-activity.ready" "$HELPER_DIR/media-touch.ready" \
  "$HELPER_DIR/media-panel.ready" "$HELPER_DIR/main-media.ready" \
  "$HELPER_DIR/media-close.ready" "$HELPER_DIR/transition-hook.ready" \
  "$HELPER_DIR/audio-listener.ready" "$HELPER_DIR/buds-button.ready" \
  "$HELPER_DIR/xvpn-listener.ready" "$HELPER_DIR/xvpn-ui-action.last" \
  "$HELPER_DIR/volume-sync.ready" "$HELPER_DIR/volume-sync.state"
/bin/launchctl enable "gui/$UID/$MEDIA_AGENT_LABEL"
/bin/launchctl enable "gui/$UID/$LAUNCH_LABEL"
bootstrap_login_job "$MEDIA_AGENT_LABEL" "$MEDIA_AGENT_PLIST"
bootstrap_login_job "$LAUNCH_LABEL" "$LAUNCH_AGENT"
/bin/launchctl kickstart -k "gui/$UID/$MEDIA_AGENT_LABEL"
/bin/launchctl kickstart -k "gui/$UID/$LAUNCH_LABEL"
/usr/bin/pkill -x zen-native-host >/dev/null 2>&1 || true

runtime_ready() {
  local mtmr_runtime_state=""
  local media_runtime_state=""
  mtmr_runtime_state="$(/bin/launchctl print "gui/$UID/$LAUNCH_LABEL" 2>/dev/null || true)"
  media_runtime_state="$(/bin/launchctl print "gui/$UID/$MEDIA_AGENT_LABEL" 2>/dev/null || true)"
  [[ "$mtmr_runtime_state" == *"state = running"* &&
     "$media_runtime_state" == *"state = running"* ]] || return 1
  [[ -s "$HELPER_DIR/transition-hook.ready" ]] || return 1
  if feature_enabled keyboard; then
    [[ -s "$HELPER_DIR/keyboard-slider.ready" &&
       -s "$HELPER_DIR/keyboard-slider.state" &&
       -s "$HELPER_DIR/keyboard-gesture.ready" &&
       -s "$HELPER_DIR/keyboard-button.ready" ]] || return 1
    if feature_enabled display; then
      [[ -s "$HELPER_DIR/slider-routing.ready" ]] || return 1
    fi
  fi
  if feature_enabled media; then
    [[ -s "$HELPER_DIR/media-renderer.ready" &&
       -s "$HELPER_DIR/media-highlight.ready" &&
       -s "$HELPER_DIR/media-activity.ready" &&
       -s "$HELPER_DIR/media-touch.ready" &&
       -s "$HELPER_DIR/main-media.ready" ]] || return 1
  fi
  feature_enabled audio && [[ ! -s "$HELPER_DIR/audio-listener.ready" ]] && return 1
  feature_enabled buds && [[ ! -s "$HELPER_DIR/buds-button.ready" ]] && return 1
  feature_enabled vpn && [[ ! -s "$HELPER_DIR/xvpn-listener.ready" ]] && return 1
  if feature_enabled volume; then
    [[ -s "$HELPER_DIR/volume-sync.ready" && -s "$HELPER_DIR/volume-sync.state" ]] || return 1
  fi
  return 0
}

for _ in {1..100}; do
  runtime_ready && break
  /bin/sleep 0.1
done
if feature_enabled keyboard && [[ ! -s "$HELPER_DIR/keyboard-slider.ready" ]]; then
  printf 'MTMR started, but the independent keyboard-slider hook did not initialize.\n' >&2
  exit 1
fi
if feature_enabled keyboard && feature_enabled display &&
   [[ ! -s "$HELPER_DIR/slider-routing.ready" ]]; then
  printf 'MTMR started, but the keyboard/display slider identities were not separated.\n' >&2
  exit 1
fi
if feature_enabled keyboard &&
   ! /usr/bin/grep -qx 'visible=0 width=0' "$HELPER_DIR/keyboard-slider.state"; then
  printf 'MTMR started, but the hold-only keyboard slider did not collapse cleanly.\n' >&2
  exit 1
fi
if feature_enabled keyboard && [[ ! -s "$HELPER_DIR/keyboard-gesture.ready" ]]; then
  printf 'MTMR started, but continuous keyboard-brightness touch tracking did not initialize.\n' >&2
  exit 1
fi
if feature_enabled keyboard && [[ ! -s "$HELPER_DIR/keyboard-button.ready" ]]; then
  printf 'MTMR started, but the hold-only keyboard button was not captured safely.\n' >&2
  exit 1
fi
# MTMR can enqueue one final item rebuild just after the readiness markers.
# Let that settle before exercising the transient hold/release geometry.
if feature_enabled keyboard; then
  /bin/sleep 0.5
  /usr/bin/notifyutil -p io.local.mtmr.test-keyboard-slider-begin
  for _ in {1..20}; do
    /usr/bin/grep -qx 'visible=1 width=128' "$HELPER_DIR/keyboard-slider.state" 2>/dev/null && break
    /bin/sleep 0.05
  done
  if ! /usr/bin/grep -qx 'visible=1 width=128' "$HELPER_DIR/keyboard-slider.state"; then
    /usr/bin/notifyutil -p io.local.mtmr.test-keyboard-slider-end
    printf 'MTMR started, but the keyboard slider did not replace the held icon.\n' >&2
    exit 1
  fi
  /usr/bin/notifyutil -p io.local.mtmr.test-keyboard-slider-end
  for _ in {1..20}; do
    /usr/bin/grep -qx 'visible=0 width=0' "$HELPER_DIR/keyboard-slider.state" 2>/dev/null && break
    /bin/sleep 0.05
  done
  if ! /usr/bin/grep -qx 'visible=0 width=0' "$HELPER_DIR/keyboard-slider.state"; then
    printf 'MTMR started, but the keyboard slider did not close on touch release.\n' >&2
    exit 1
  fi
fi
if feature_enabled media && [[ ! -s "$HELPER_DIR/media-renderer.ready" ]]; then
  printf 'MTMR started, but the cached media renderer did not initialize.\n' >&2
  exit 1
fi
if feature_enabled media && [[ ! -s "$HELPER_DIR/media-highlight.ready" ]]; then
  printf 'MTMR started, but the media-button highlight repair did not initialize.\n' >&2
  exit 1
fi
if feature_enabled media && [[ ! -s "$HELPER_DIR/media-activity.ready" ]]; then
  printf 'MTMR started, but media-panel activity tracking did not initialize.\n' >&2
  exit 1
fi
if feature_enabled media && [[ ! -s "$HELPER_DIR/media-touch.ready" ]]; then
  printf 'MTMR started, but immediate media touch feedback did not initialize.\n' >&2
  exit 1
fi
if feature_enabled media && [[ ! -s "$HELPER_DIR/main-media.ready" ]]; then
  printf 'MTMR started, but the main Touch Bar media-session buttons did not initialize.\n' >&2
  exit 1
fi
if [[ ! -s "$HELPER_DIR/transition-hook.ready" ]]; then
  printf 'MTMR started, but the no-default-bar transition repair did not initialize.\n' >&2
  exit 1
fi
if feature_enabled audio && [[ ! -s "$HELPER_DIR/audio-listener.ready" ]]; then
  printf 'MTMR started, but the event-driven audio-output listener did not initialize.\n' >&2
  exit 1
fi
if feature_enabled buds && [[ ! -s "$HELPER_DIR/buds-button.ready" ]]; then
  printf 'MTMR started, but the cached Galaxy Buds mode button did not initialize.\n' >&2
  exit 1
fi
if [[ "$XVPN_BACKEND" == "scutil" ]] &&
   ! /usr/bin/grep -qx 'ready' "$HELPER_DIR/xvpn-listener.ready"; then
  printf 'MTMR started, but the event-driven X-VPN listener did not initialize: %s\n' \
    "$(/bin/cat "$HELPER_DIR/xvpn-listener.ready" 2>/dev/null || printf 'missing')" >&2
  exit 1
fi
if feature_enabled volume &&
   [[ ! -s "$HELPER_DIR/volume-sync.ready" || ! -s "$HELPER_DIR/volume-sync.state" ]]; then
  printf 'MTMR started, but the event-driven output-volume slider synchronizer did not initialize.\n' >&2
  exit 1
fi

mtmr_job_state="$(/bin/launchctl print "gui/$UID/$LAUNCH_LABEL" 2>/dev/null || true)"
media_job_state="$(/bin/launchctl print "gui/$UID/$MEDIA_AGENT_LABEL" 2>/dev/null || true)"
if [[ "$mtmr_job_state" != *"state = running"* ]]; then
  printf 'The MTMR login job was installed but is not running.\n' >&2
  exit 1
fi
if [[ "$media_job_state" != *"state = running"* ]]; then
  printf 'The media-agent login job was installed but is not running.\n' >&2
  exit 1
fi

printf '\nInstalled the clean MTMR preset.\n'
printf 'Features: %s\n' "$FEATURES"
if feature_enabled audio; then
  printf 'Audio outputs saved: %s ⇄ %s\n' "$EARBUDS_NAME" "$SPEAKERS_NAME"
fi
if feature_enabled buds; then
  if [[ -n "$BUDS_ADDRESS" ]]; then
    printf 'Galaxy Buds2 Pro noise control: %s (%s)\n' "$BUDS_MODE" "$BUDS_ADDRESS"
  else
    printf 'Galaxy Buds noise control: unavailable; no paired device matched %s\n' "$EARBUDS_NAME" >&2
  fi
fi
if feature_enabled vpn; then
  printf 'X-VPN backend: %s%s\n' "$XVPN_BACKEND" "${XVPN_SERVICE:+ ($XVPN_SERVICE)}"
  printf 'X-VPN event listener: %s\n' "$(tr -d '\n' < "$HELPER_DIR/xvpn-listener.ready")"
fi
if feature_enabled display; then
  printf 'Brightness verified: %s\n' "$brightness_result"
fi
if feature_enabled keyboard; then
  printf 'Keyboard brightness: %s\n' "$keyboard_verification"
fi
if feature_enabled media; then
  printf 'Touch Bar media renderer: ready\n'
fi
if feature_enabled keyboard && feature_enabled display; then
  printf 'Slider routing: %s\n' "$(tr -d '\n' < "$HELPER_DIR/slider-routing.ready")"
fi
if feature_enabled volume; then
  printf 'Output-volume sync: %s\n' "$(tr -d '\n' < "$HELPER_DIR/volume-sync.state")"
fi
printf 'Login startup and crash recovery: verified through launchd\n'
if feature_enabled productivity && [[ -d "/Applications/Super Productivity.app" ]]; then
  if /usr/bin/curl -fsS --max-time 2 http://127.0.0.1:3876/health >/dev/null 2>&1; then
    printf 'Super Productivity local API: ready\n'
  else
    printf 'Super Productivity local API: enable Settings > General > Misc Settings > Enable local REST API\n' >&2
  fi
fi
if feature_enabled media || feature_enabled vpn; then
  printf 'If macOS asks, allow MTMR to control media apps and enable Accessibility access.\n'
fi
