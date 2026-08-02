#!/bin/bash

# MTMR reads this file and executes its contents with `bash -c`, so $0 is the
# shell rather than this file. Use the installed cache path explicitly.
HELPER_DIR="$HOME/Library/Application Support/MTMR/clean-preset"
state=""
if [[ -r "$HELPER_DIR/vpn.state" ]]; then
  IFS= read -r state < "$HELPER_DIR/vpn.state" || true
fi

# The icon shows the current VPN state.
if [[ "$state" == "CONNECTED" ]]; then
  printf '🔒\n'
else
  printf '🔓\n'
fi
