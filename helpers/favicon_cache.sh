#!/bin/bash
set -u

HELPER_DIR="${MTMR_HELPER_DIR:-${0%/*}}"
[[ "$HELPER_DIR" == "$0" ]] && HELPER_DIR="."
CACHE_DIR="$HELPER_DIR/media-cache/favicons"
key="${1:-}"
source_value="${2:-}"

[[ "$key" =~ ^[0-9a-f]{64}$ ]] || exit 2
(( ${#source_value} > 0 && ${#source_value} <= 262144 )) || exit 2

/bin/mkdir -p "$CACHE_DIR"
ready_file="$CACHE_DIR/$key.png"
failure_file="$CACHE_DIR/$key.failed"
key_lock="$CACHE_DIR/$key.lock"
[[ -s "$ready_file" ]] && exit 0

acquire_directory_lock() {
  local lock_directory="$1"
  local owner_pid=""
  if /bin/mkdir "$lock_directory" 2>/dev/null; then
    printf '%s\n' "$$" > "$lock_directory/pid"
    return 0
  fi
  [[ -r "$lock_directory/pid" ]] && IFS= read -r owner_pid < "$lock_directory/pid" || true
  if [[ "$owner_pid" =~ ^[0-9]+$ ]] && /bin/kill -0 "$owner_pid" 2>/dev/null; then
    return 1
  fi
  /bin/rm -f "$lock_directory/pid" 2>/dev/null || true
  /bin/rmdir "$lock_directory" 2>/dev/null || return 1
  /bin/mkdir "$lock_directory" 2>/dev/null || return 1
  printf '%s\n' "$$" > "$lock_directory/pid"
}

release_directory_lock() {
  local lock_directory="$1"
  /bin/rm -f "$lock_directory/pid" 2>/dev/null || true
  /bin/rmdir "$lock_directory" 2>/dev/null || true
}

if [[ -e "$failure_file" ]]; then
  now="$(/bin/date +%s)"
  failed_at="$(/usr/bin/stat -f %m "$failure_file" 2>/dev/null || printf '0')"
  if [[ "$failed_at" =~ ^[0-9]+$ ]] && (( now - failed_at < 3600 )); then
    exit 0
  fi
fi

acquire_directory_lock "$key_lock" || exit 0
worker_lock=""
work_directory=""
cleanup() {
  [[ -n "$work_directory" && -d "$work_directory" ]] && /bin/rm -rf "$work_directory"
  [[ -n "$worker_lock" ]] && release_directory_lock "$worker_lock"
  release_directory_lock "$key_lock"
}
trap cleanup EXIT INT TERM

# Bound conversion to two workers even when many new tabs appear together.
for worker_number in 1 2; do
  candidate_lock="$CACHE_DIR/worker-$worker_number.lock"
  if acquire_directory_lock "$candidate_lock"; then
    worker_lock="$candidate_lock"
    break
  fi
done
[[ -n "$worker_lock" ]] || exit 0

work_directory="$(/usr/bin/mktemp -d "/tmp/mtmr-favicon.$key.XXXXXX")" || exit 1
input_file="$work_directory/input"
output_file="$work_directory/output.png"

case "$source_value" in
  data:image/*\;base64,*)
    payload="${source_value#*,}"
    printf '%s' "$payload" | /usr/bin/base64 -D > "$input_file" 2>/dev/null || exit 1
    ;;
  http://*|https://*)
    /usr/bin/curl --fail --location --silent --show-error \
      --connect-timeout 1 --max-time 3 --max-filesize 1048576 \
      --output "$input_file" -- "$source_value" >/dev/null 2>&1 || {
        /usr/bin/touch "$failure_file"
        exit 1
      }
    ;;
  *)
    /usr/bin/touch "$failure_file"
    exit 1
    ;;
esac

input_size="$(/usr/bin/stat -f %z "$input_file" 2>/dev/null || printf '0')"
if [[ ! "$input_size" =~ ^[0-9]+$ ]] || (( input_size < 1 || input_size > 1048576 )); then
  /usr/bin/touch "$failure_file"
  exit 1
fi

if ! /usr/bin/sips -s format png -z 28 28 "$input_file" \
    --out "$output_file" >/dev/null 2>&1 || [[ ! -s "$output_file" ]]; then
  /usr/bin/touch "$failure_file"
  exit 1
fi

/bin/mv -f "$output_file" "$ready_file"
/bin/chmod 600 "$ready_file"
/bin/rm -f "$failure_file"
