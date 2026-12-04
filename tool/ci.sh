#!/usr/bin/env bash
# CI entry point. Modes:
#   check — pub get + gen-l10n (when l10n.yaml exists) + analyze + test
#           for every package
#   build — everything in `check`, plus the desktop_app Windows release
#           build
#   build-macos — everything in `check`, plus the desktop_app macOS
#           release build (the macos/ runner is committed like windows/)
# The windows/ and macos/ runners are committed (custom icons included),
# so no bootstrap step is needed.
#
# Library packages run CI_CHECK_JOBS at a time (default 4) on Bash 4+
# outside Windows. Packages whose tests sleep on a short real timer stay
# serial, after that pool, so a busy runner does not eat the window.
# desktop_app is one of them. Bash 3.2 (stock macOS) and Windows stay
# fully serial.
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-check}"
if [ "$MODE" != "check" ] && [ "$MODE" != "build" ] && [ "$MODE" != "build-macos" ]; then
  echo "usage: $0 [check|build|build-macos]" >&2
  exit 2
fi
python3 tool/repository.py check
FAIL=0

# pub get shares one cache. Hold this only around that command so analyze
# and test still overlap. A dead pid means the previous run was killed.
PUB_LOCK="${TMPDIR:-/tmp}/neolink-flutter-pub.lock"
pub_get() {
  held=0
  release_pub_lock() {
    if [ "$held" -eq 1 ]; then
      rm -rf "$PUB_LOCK"
      held=0
    fi
  }
  trap release_pub_lock EXIT
  i=0
  while ! mkdir "$PUB_LOCK" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -gt 720 ]; then
      echo "timed out waiting for the flutter pub lock" >&2
      return 1
    fi
    owner="$(cat "$PUB_LOCK/pid" 2>/dev/null || true)"
    if [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; then
      rm -rf "$PUB_LOCK"
    fi
    sleep 0.25
  done
  held=1
  echo $$ >"$PUB_LOCK/pid"
  status=0
  flutter pub get || status=$?
  release_pub_lock
  trap - EXIT
  return "$status"
}

run_pkg() {
  echo "== $1 =="
  (
    cd "$1"
    pub_get
    if [ -f l10n.yaml ]; then flutter gen-l10n; fi
    flutter analyze
    flutter test
  )
}

run_logged() {
  {
    echo "== $1 =="
    cd "$1"
    pub_get
    if [ -f l10n.yaml ]; then flutter gen-l10n; fi
    flutter analyze
    flutter test
  } >"$2" 2>&1
}

timer_pkg() {
  case "$1" in
    apps/desktop_app|packages/ap_discovery_adapter|packages/ct_disc_adapter|packages/softap_transport)
      return 0
      ;;
  esac
  return 1
}

use_parallel=0
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) ;;
  *)
    if [ "${BASH_VERSINFO[0]}" -ge 4 ] && [ "${CI_CHECK_JOBS:-4}" -gt 1 ]; then
      use_parallel=1
    fi
    ;;
esac

if [ "$use_parallel" -eq 0 ]; then
  for p in packages/* packages/ble_universal/example apps/desktop_app; do
    run_pkg "$p" || FAIL=1
  done
else
  JOBS="${CI_CHECK_JOBS:-4}"
  parallel_pkgs=()
  serial_pkgs=()
  for p in packages/* packages/ble_universal/example apps/desktop_app; do
    if [ ! -d "$p" ]; then
      continue
    fi
    if timer_pkg "$p"; then
      serial_pkgs+=("$p")
    else
      parallel_pkgs+=("$p")
    fi
  done
  pids=()
  logs=()
  for p in "${parallel_pkgs[@]}"; do
    if [ "${#pids[@]}" -ge "$JOBS" ]; then
      wait "${pids[0]}" || FAIL=1
      cat "${logs[0]}"
      rm -f "${logs[0]}"
      pids=("${pids[@]:1}")
      logs=("${logs[@]:1}")
    fi
    log="$(mktemp)"
    echo "check $p"
    ( run_logged "$p" "$log" ) &
    pids+=("$!")
    logs+=("$log")
  done
  i=0
  while [ "$i" -lt "${#pids[@]}" ]; do
    wait "${pids[$i]}" || FAIL=1
    cat "${logs[$i]}"
    rm -f "${logs[$i]}"
    i=$((i + 1))
  done
  for p in "${serial_pkgs[@]}"; do
    run_pkg "$p" || FAIL=1
  done
fi

if [ "$MODE" = "build" ]; then
  echo "== apps/desktop_app: build windows (release) =="
  (cd apps/desktop_app && flutter build windows --release) || FAIL=1
fi
if [ "$MODE" = "build-macos" ]; then
  echo "== apps/desktop_app: build macos (release) =="
  (cd apps/desktop_app && flutter build macos --release) || FAIL=1
fi
exit $FAIL
