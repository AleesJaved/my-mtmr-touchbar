#!/bin/bash
set -u

HELPER_DIR="${0%/*}"
[[ "$HELPER_DIR" == "$0" ]] && HELPER_DIR="."
# shellcheck disable=SC1091
source "$HELPER_DIR/common.sh"

LOCK_DIR="$HELPER_DIR/.vpn-toggle.lock"
STATE_FILE="$HELPER_DIR/vpn.state"

notify_renderer() {
  /usr/bin/notifyutil -p io.local.mtmr.status-changed >/dev/null 2>&1 || true
}

vpn_status() {
  /usr/sbin/scutil --nc status "$1" 2>/dev/null | /usr/bin/sed -n '1p'
}

state_from_status() {
  case "$1" in
    Connected*|Connecting*) printf 'CONNECTED\n' ;;
    Disconnected*|Disconnecting*) printf 'DISCONNECTED\n' ;;
    *) return 1 ;;
  esac
}

run_worker() {
  local desired_state="$1"
  local rollback_state="$2"
  local backend="${XVPN_BACKEND:-none}"
  local service="${XVPN_SERVICE:-}"
  local service_status=""
  local final_state=""
  local action_ok=false
  local attempt=0
  local app_was_closed=false

  trap 'release_lock "$LOCK_DIR"' EXIT HUP INT TERM

  if [[ "$backend" == "scutil" && -n "$service" ]]; then
    # Launch the normal X-VPN app once if the user has quit it. This runs in
    # the detached worker, after the Touch Bar cache has already flipped.
    if ! /usr/bin/pgrep -x "X-VPN" >/dev/null 2>&1; then
      app_was_closed=true
      /usr/bin/open -a "X-VPN" >/dev/null 2>&1 || true
      for ((attempt = 0; attempt < 40; attempt++)); do
        /usr/bin/pgrep -x "X-VPN" >/dev/null 2>&1 && break
        /bin/sleep 0.1
      done
      # The process appears before X-VPN's WebKit window is ready to accept
      # its Connect action. This bounded delay only occurs after a cold launch.
      /bin/sleep 2.75
    fi

    service_status="$(vpn_status "$service" || true)"
    if [[ "$desired_state" == "CONNECTED" && "$service_status" == Connected* ]] ||
       [[ "$desired_state" == "DISCONNECTED" && "$service_status" == Disconnected* ]]; then
      action_ok=true
    else
      if [[ "$desired_state" == "CONNECTED" ]]; then
        # X-VPN 77 registers a Network Extension, but a start with no private
        # provider options can remain in Connecting after the app is relaunched.
        # Reset that partial state, bring up X-VPN, then request the one verified
        # Connect-button action from MTMR's Accessibility-trusted process.
        if [[ "$service_status" == Connecting* ]]; then
          /usr/sbin/scutil --nc stop "$service" >/dev/null 2>&1 || true
          for ((attempt = 0; attempt < 20; attempt++)); do
            service_status="$(vpn_status "$service" || true)"
            [[ "$service_status" == Disconnected* ]] && break
            /bin/sleep 0.1
          done
        fi
        [[ "$app_was_closed" == true ]] || \
          /usr/bin/open -a "X-VPN" >/dev/null 2>&1 || true
        /bin/sleep 0.25
        /usr/bin/notifyutil -p io.local.mtmr.xvpn-ui-toggle >/dev/null 2>&1 || true
      else
        /usr/sbin/scutil --nc stop "$service" >/dev/null 2>&1 || true
      fi

      # Keep a bounded fifteen-second allowance for a slow network without
      # blocking MTMR or launching any work from the render path.
      for ((attempt = 0; attempt < 60; attempt++)); do
        service_status="$(vpn_status "$service" || true)"
        if [[ "$desired_state" == "CONNECTED" && "$service_status" == Connected* ]] ||
           [[ "$desired_state" == "DISCONNECTED" && "$service_status" == Disconnected* ]]; then
          action_ok=true
          break
        fi
        /bin/sleep 0.25
      done
    fi
  fi

  if [[ "$action_ok" == true ]]; then
    write_state "$STATE_FILE" "$desired_state"
  else
    service_status="${service_status:-$(vpn_status "$service" || true)}"
    final_state="$(state_from_status "$service_status" 2>/dev/null || true)"
    write_state "$STATE_FILE" "${final_state:-$rollback_state}"
    notify_failure "X-VPN did not reach the requested state."
  fi
  notify_renderer
  [[ "$action_ok" == true ]]
}

if [[ "${1:-}" == "--worker" ]]; then
  [[ $# == 3 ]] || exit 2
  run_worker "$2" "$3"
  exit $?
fi

# Only one transition may run at a time. A second tap during the sub-second
# X-VPN transition is ignored instead of spawning a competing process.
acquire_lock "$LOCK_DIR" || exit 0

current_state="$(read_state "$STATE_FILE" DISCONNECTED)"

if [[ "$current_state" == "CONNECTED" ]]; then
  desired_state="DISCONNECTED"
  rollback_state="CONNECTED"
else
  desired_state="CONNECTED"
  rollback_state="DISCONNECTED"
fi

# Flip the cached icon before the asynchronous Network Extension operation.
write_state "$STATE_FILE" "$desired_state"
notify_renderer

/usr/bin/nohup /bin/bash "$0" --worker "$desired_state" "$rollback_state" \
  >/dev/null 2>&1 &
worker_pid=$!
if /bin/kill -0 "$worker_pid" 2>/dev/null; then
  printf '%s\n' "$worker_pid" > "$LOCK_DIR/pid"
  exit 0
fi

write_state "$STATE_FILE" "$rollback_state"
notify_renderer
release_lock "$LOCK_DIR"
notify_failure "X-VPN worker could not start."
exit 1
