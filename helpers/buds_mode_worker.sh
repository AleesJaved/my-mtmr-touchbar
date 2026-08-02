#!/bin/bash
set -u

HELPER_DIR="${0%/*}"
[[ "$HELPER_DIR" == "$0" ]] && HELPER_DIR="."
# shellcheck disable=SC1091
source "$HELPER_DIR/common.sh"

previous="${1:-ANC}"
desired="${2:-ANC}"
[[ "$previous" =~ ^(ANC|OFF|AMBIENT)$ ]] || previous="ANC"
[[ "$desired" =~ ^(ANC|OFF|AMBIENT)$ ]] || exit 2
case "$desired" in
  ANC) protocol_mode="anc" ;;
  OFF) protocol_mode="off" ;;
  AMBIENT) protocol_mode="ambient" ;;
esac
LOCK_DIR="$HELPER_DIR/.buds-mode.lock"
trap 'release_lock "$LOCK_DIR"' EXIT HUP INT TERM

buds_args=("${BUDS_ADDRESS:-}" set "$protocol_mode")
if [[ "${BUDS_CHANNEL:-}" =~ ^[1-9][0-9]?$ ]]; then
  buds_args+=("$BUDS_CHANNEL")
fi
actual="$("$HELPER_DIR/budsctl" "${buds_args[@]}" 2>/dev/null || true)"
if [[ "$actual" =~ ^(ANC|OFF|AMBIENT)$ ]]; then
  write_state "$HELPER_DIR/buds.state" "$actual"
else
  write_state "$HELPER_DIR/buds.state" "$previous"
  notify_failure "Galaxy Buds noise-control change failed. Check that the Buds2 Pro are connected."
fi
/usr/bin/notifyutil -p io.local.mtmr.status-changed >/dev/null 2>&1 || true
