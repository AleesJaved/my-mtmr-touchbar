#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"

if (( $# > 0 )); then
  case "$1" in
    --all)
      exec /bin/bash "$ROOT_DIR/install.sh" --features all "${@:2}"
      ;;
    --features)
      [[ $# -ge 2 ]] || { printf 'Usage: %s --features FEATURE,...\n' "$0" >&2; exit 2; }
      exec /bin/bash "$ROOT_DIR/install.sh" "$@"
      ;;
    -h|--help)
      printf 'Usage: %s [--all | --features FEATURE,...]\n' "$0"
      printf 'Features: keyboard, display, volume, productivity, vpn, media, audio, buds, zen\n'
      exit 0
      ;;
    *)
      printf 'Unknown option: %s\n' "$1" >&2
      exit 2
      ;;
  esac
fi

if [[ ! -t 0 || ! -r /dev/tty ]]; then
  printf 'Interactive setup needs a terminal. Use %s --all or --features FEATURE,...\n' "$0" >&2
  exit 1
fi

printf '\nMTMR Clean Preset setup\n'
printf 'Choose what you want on your Touch Bar. You can rerun this later.\n\n'

features=""
ask_feature() {
  local key="$1"
  local description="$2"
  local default_answer="$3"
  local prompt="[y/N]"
  local answer=""
  [[ "$default_answer" == "yes" ]] && prompt="[Y/n]"
  printf '  %-58s %s ' "$description" "$prompt" > /dev/tty
  IFS= read -r answer < /dev/tty
  answer="${answer:-$default_answer}"
  if [[ "$answer" =~ ^([Yy]|[Yy][Ee][Ss])$ ]]; then
    features="${features:+$features,}$key"
    return 0
  fi
  return 1
}

ask_feature keyboard 'Keyboard-backlight control' yes || true
ask_feature display 'Built-in MacBook display brightness' yes || true
ask_feature volume 'System output-volume slider' yes || true
ask_feature media 'Media keys, per-session controls and browser favicons' yes && media_selected=yes || media_selected=no
if [[ "$media_selected" == yes && -d /Applications/Zen.app ]]; then
  ask_feature zen 'Zen per-tab media bridge' yes || true
fi
ask_feature audio 'Speaker/earbud output switcher' no && audio_selected=yes || audio_selected=no
if [[ "$audio_selected" == yes ]]; then
  ask_feature buds 'Galaxy Buds2 Pro noise controls' no || true
fi
ask_feature vpn 'X-VPN connection button' no || true
ask_feature productivity 'Super Productivity current-task button' no || true

if [[ -z "$features" ]]; then
  printf '\nSelect at least one feature. Nothing was installed.\n' >&2
  exit 1
fi

printf '\nSelected: %s\n' "$features"
printf 'Install this configuration? [Y/n] ' > /dev/tty
IFS= read -r confirmation < /dev/tty
if [[ -n "$confirmation" && ! "$confirmation" =~ ^([Yy]|[Yy][Ee][Ss])$ ]]; then
  printf 'Cancelled.\n'
  exit 0
fi

exec /bin/bash "$ROOT_DIR/install.sh" --features "$features"
