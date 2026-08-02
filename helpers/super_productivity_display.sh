#!/bin/bash
set -u

state_file="$HOME/Library/Application Support/MTMR/clean-preset/super-productivity.state"
if [[ -s "$state_file" ]]; then
  now="$(/bin/date +%s)"
  modified="$(/usr/bin/stat -f %m "$state_file" 2>/dev/null || printf '0')"
  if [[ "$modified" =~ ^[0-9]+$ ]] && (( now - modified <= 5 )); then
    IFS=$'\t' read -r state title task_id < "$state_file" || true
    if [[ "$state" == "ACTIVE" && -n "${title:-}" ]]; then
      title="${title:0:22}"
      (( ${#title} >= 22 )) && title="${title:0:21}…"
      printf '◉ %s\n' "$title"
      exit 0
    fi
  fi
fi
printf '▶ Start\n'
