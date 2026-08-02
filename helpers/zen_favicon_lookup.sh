#!/bin/bash
set -u

HELPER_DIR="${MTMR_HELPER_DIR:-${0%/*}}"
[[ "$HELPER_DIR" == "$0" ]] && HELPER_DIR="."
CACHE_DIR="$HELPER_DIR/media-cache/zen-favicon-lookups"
lookup_key="${1:-}"
page_title="${2:-}"

[[ "$lookup_key" =~ ^[0-9a-f]{64}$ ]] || exit 2
(( ${#page_title} > 0 && ${#page_title} <= 160 )) || exit 2
/bin/mkdir -p "$CACHE_DIR"
source_file="$CACHE_DIR/$lookup_key.source"
failure_file="$CACHE_DIR/$lookup_key.failed"
key_lock="$CACHE_DIR/$lookup_key.lock"
worker_lock="$CACHE_DIR/worker.lock"
[[ -s "$source_file" ]] && exit 0

if [[ -e "$failure_file" ]]; then
  now="$(/bin/date +%s)"
  failed_at="$(/usr/bin/stat -f %m "$failure_file" 2>/dev/null || printf '0')"
  if [[ "$failed_at" =~ ^[0-9]+$ ]] && (( now - failed_at < 300 )); then
    exit 0
  fi
fi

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

acquire_directory_lock "$key_lock" || exit 0
if ! acquire_directory_lock "$worker_lock"; then
  release_directory_lock "$key_lock"
  exit 0
fi
trap 'release_directory_lock "$worker_lock"; release_directory_lock "$key_lock"' EXIT INT TERM

escaped_title="${page_title//\'/\'\'}"
profiles_root="$HOME/Library/Application Support/zen/Profiles"
favicon_source=""
for profile_directory in "$profiles_root"/*; do
  places_database="$profile_directory/places.sqlite"
  favicons_database="$profile_directory/favicons.sqlite"
  [[ -f "$places_database" && -f "$favicons_database" ]] || continue
  page_url="$(/usr/bin/sqlite3 -readonly "file:$places_database?immutable=1" \
    "SELECT url FROM moz_places WHERE title='$escaped_title' ORDER BY last_visit_date DESC LIMIT 1;" \
    2>/dev/null || true)"
  [[ "$page_url" == http://* || "$page_url" == https://* ]] || continue
  escaped_url="${page_url//\'/\'\'}"
  favicon_source="$(/usr/bin/sqlite3 -readonly "file:$favicons_database?immutable=1" \
    "SELECT i.icon_url FROM moz_pages_w_icons p JOIN moz_icons_to_pages x ON x.page_id=p.id JOIN moz_icons i ON i.id=x.icon_id WHERE p.page_url='$escaped_url' ORDER BY i.width DESC LIMIT 1;" \
    2>/dev/null || true)"
  if [[ "$favicon_source" != http://* && "$favicon_source" != https://* ]]; then
    favicon_source="$(printf '%s' "$page_url" | /usr/bin/sed -E 's#^(https?://[^/]+).*$#\1/favicon.ico#')"
  fi
  [[ "$favicon_source" == http://* || "$favicon_source" == https://* ]] && break
  favicon_source=""
done

if [[ -n "$favicon_source" ]]; then
  temporary="$source_file.tmp.$$"
  printf '%s\n' "$favicon_source" > "$temporary"
  /bin/mv -f "$temporary" "$source_file"
  /bin/chmod 600 "$source_file"
  /bin/rm -f "$failure_file"
else
  /usr/bin/touch "$failure_file"
fi
