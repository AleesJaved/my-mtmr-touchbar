#!/bin/bash
set -u

HELPER_DIR="${0%/*}"
[[ "$HELPER_DIR" == "$0" ]] && HELPER_DIR="."
mapping_file="$HELPER_DIR/media-cache/main-primary.slot"
slot=""
[[ -r "$mapping_file" ]] && IFS= read -r slot < "$mapping_file" || true
if [[ ! "$slot" =~ ^([1-9]|1[0-2])$ ]] ||
   [[ ! -s "$HELPER_DIR/media-cache/slot-$slot.state" ]]; then
  exec "$HELPER_DIR/media-key" 16
fi

exec "$HELPER_DIR/media_slot_action.sh" "$slot" play
