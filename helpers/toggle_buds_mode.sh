#!/bin/bash
set -u

HELPER_DIR="${0%/*}"
[[ "$HELPER_DIR" == "$0" ]] && HELPER_DIR="."
# shellcheck disable=SC1091
source "$HELPER_DIR/common.sh"

current="$(read_state "$HELPER_DIR/buds.state" ANC)"
case "$current" in
  ANC) next="OFF" ;;
  OFF) next="AMBIENT" ;;
  *) next="ANC" ;;
esac
exec "$HELPER_DIR/set_buds_mode.sh" "$next"
