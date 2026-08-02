#!/bin/bash
set -u

profiles_root="$HOME/Library/Application Support/zen/Profiles"
[[ -d "$profiles_root" ]] || exit 0
JQ_BIN=""
for candidate in /usr/bin/jq /opt/homebrew/bin/jq /usr/local/bin/jq; do
  if [[ -x "$candidate" ]]; then JQ_BIN="$candidate"; break; fi
done
[[ -n "$JQ_BIN" ]] || exit 0

for profile in "$profiles_root"/*; do
  [[ -d "$profile" ]] || continue
  user_js="$profile/user.js"
  extensions_json="$profile/extensions.json"
  [[ -f "$user_js" && -f "$extensions_json" ]] || continue
  "$JQ_BIN" -e '.addons[] | select(.id == "mtmr-zen-media@local" and .active == true)' \
    "$extensions_json" >/dev/null 2>&1 || continue
  /usr/bin/grep -q 'MTMR Zen Media Bridge' "$user_js" || continue

  temporary="$user_js.mtmr.$$"
  /usr/bin/awk '
    /MTMR Zen Media Bridge/ { bridge = 1; print; next }
    bridge && /user_pref\("extensions\.autoDisableScopes", 0\);/ { next }
    { print }
  ' "$user_js" > "$temporary"
  /bin/mv "$temporary" "$user_js"
  /bin/chmod 600 "$user_js"
done
