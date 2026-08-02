#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
FEATURES="${1:-all}"
INPUT_FILE="${2:-$ROOT_DIR/items.json}"
OUTPUT_FILE="${3:-}"

if [[ -z "$OUTPUT_FILE" ]]; then
  printf 'Usage: %s FEATURES [INPUT_JSON] OUTPUT_JSON\n' "$0" >&2
  exit 2
fi

JQ_BIN="$(command -v jq 2>/dev/null || true)"
if [[ -z "$JQ_BIN" ]]; then
  printf 'jq is required. Install it with: brew install jq\n' >&2
  exit 1
fi

ALL_FEATURES="keyboard,display,volume,productivity,vpn,media,audio,buds,zen"
[[ "$FEATURES" == "all" ]] && FEATURES="$ALL_FEATURES"
[[ "$FEATURES" == "none" ]] && FEATURES=""

normalized=""
IFS=',' read -r -a requested <<< "$FEATURES"
for feature in "${requested[@]}"; do
  feature="$(printf '%s' "$feature" | /usr/bin/tr '[:upper:]' '[:lower:]' | /usr/bin/xargs)"
  [[ -z "$feature" ]] && continue
  case ",$ALL_FEATURES," in
    *",$feature,"*) ;;
    *) printf 'Unknown feature: %s\n' "$feature" >&2; exit 2 ;;
  esac
  [[ ",$normalized," == *",$feature,"* ]] || normalized="${normalized:+$normalized,}$feature"
done

feature_enabled() {
  [[ ",$normalized," == *",$1,"* ]]
}

if feature_enabled buds && ! feature_enabled audio; then
  printf 'The buds feature requires the audio feature.\n' >&2
  exit 2
fi
if feature_enabled zen && ! feature_enabled media; then
  printf 'The zen feature requires the media feature.\n' >&2
  exit 2
fi

output_directory="$(dirname "$OUTPUT_FILE")"
/bin/mkdir -p "$output_directory"
temporary="$OUTPUT_FILE.tmp.$$"
trap '/bin/rm -f "$temporary"' EXIT

"$JQ_BIN" --arg selected ",$normalized," '
  def enabled($name): $selected | contains("," + $name + ",");
  [
    to_entries[] |
    .key as $index |
    .value |
    select(
      if $index <= 1 then enabled("keyboard")
      elif $index <= 3 then enabled("display")
      elif $index <= 5 then enabled("volume")
      elif $index == 6 then enabled("productivity")
      elif $index == 7 then enabled("vpn")
      elif $index <= 18 then enabled("media")
      elif $index == 19 then enabled("buds")
      elif $index == 20 then enabled("audio")
      else false
      end
    ) |
    if $index == 18 then
      .items |= [
        .[] |
        select((.title? != "🔉" or enabled("audio")) and
               (.type != "volume" or enabled("volume")))
      ]
    else . end
  ]
' "$INPUT_FILE" > "$temporary"

"$JQ_BIN" empty "$temporary"
/usr/bin/plutil -convert xml1 -o /dev/null -- "$temporary"
/bin/chmod 644 "$temporary"
/bin/mv "$temporary" "$OUTPUT_FILE"
trap - EXIT

printf '%s\n' "$normalized"
