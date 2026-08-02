#!/bin/bash
set -u

HELPER_DIR="${0%/*}"
[[ "$HELPER_DIR" == "$0" ]] && HELPER_DIR="."
# shellcheck disable=SC1091
source "$HELPER_DIR/common.sh"

desired="${1:-}"
[[ "$desired" =~ ^(ANC|OFF|AMBIENT)$ ]] || exit 2
[[ "$(read_state "$HELPER_DIR/earbuds.state" UNAVAILABLE)" == "AVAILABLE" ]] || exit 0
[[ -n "${BUDS_ADDRESS:-}" && -x "$HELPER_DIR/budsctl" ]] || exit 0

LOCK_DIR="$HELPER_DIR/.buds-mode.lock"
acquire_lock "$LOCK_DIR" || exit 0
previous="$(read_state "$HELPER_DIR/buds.state" ANC)"
write_state "$HELPER_DIR/buds.state" "$desired"

"$HELPER_DIR/buds_mode_worker.sh" "$previous" "$desired" >/dev/null 2>&1 &
worker_pid=$!
printf '%s\n' "$worker_pid" > "$LOCK_DIR/pid"
exit 0
