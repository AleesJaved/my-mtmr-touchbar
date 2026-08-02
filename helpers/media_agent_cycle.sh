#!/bin/bash
set -u

HELPER_DIR="${1:-$HOME/Library/Application Support/MTMR/clean-preset}"
"$HELPER_DIR/media_scan.sh" >/dev/null 2>&1
