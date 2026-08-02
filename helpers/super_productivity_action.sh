#!/bin/bash
set -u

state_file="$HOME/Library/Application Support/MTMR/clean-preset/super-productivity.state"
state="IDLE"
[[ -s "$state_file" ]] && IFS=$'\t' read -r state title task_id < "$state_file" || true
if [[ "$state" == "ACTIVE" ]]; then
  /usr/bin/open -a "Super Productivity"
else
  # Super Productivity uses its last selected task for this official URI action.
  /usr/bin/open "superproductivity://task-toggle-start"
fi
