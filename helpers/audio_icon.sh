#!/bin/bash

# MTMR reads this file and executes its contents with `bash -c`, so $0 is the
# shell rather than this file. Use the installed cache path explicitly.
HELPER_DIR="$HOME/Library/Application Support/MTMR/clean-preset"
state=""
availability=""
if [[ -r "$HELPER_DIR/audio.state" ]]; then
  IFS= read -r state < "$HELPER_DIR/audio.state" || true
fi
if [[ -r "$HELPER_DIR/earbuds.state" ]]; then
  IFS= read -r availability < "$HELPER_DIR/earbuds.state" || true
fi

# When the saved earbuds are available, the icon names the destination of the
# next tap. The control collapses entirely while those earbuds are disconnected.
if [[ "$availability" == "UNAVAILABLE" ]]; then
  exit 0
elif [[ "$state" == "EARBUDS" ]]; then
  printf '🎧\n'
else
  printf '🔊\n'
fi
