#!/bin/bash
set -u

HELPER_DIR="${0%/*}"
[[ "$HELPER_DIR" == "$0" ]] && HELPER_DIR="."
position="${1:-}"
[[ "$position" =~ ^[1-4]$ ]] || exit 2
mapping_file="$HELPER_DIR/media-cache/main-secondary-$position.slot"
slot=""
[[ -r "$mapping_file" ]] && IFS= read -r slot < "$mapping_file" || true
[[ "$slot" =~ ^([1-9]|1[0-2])$ ]] || exit 0
[[ -s "$HELPER_DIR/media-cache/slot-$slot.state" ]] || exit 0

exec "$HELPER_DIR/media_slot_action.sh" "$slot" play
