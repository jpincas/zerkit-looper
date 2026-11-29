#!/usr/bin/env bash
# Drive the Mac build from the Spark over SSH (the same set-up as Topophile's scripts/mac.sh).
# The Spark has the repository; the Mac has a disposable rsync mirror of it (~/src/zerkit-looper,
# never edited there) and builds and runs it.
#
# Two apps: Zerkit Dev (build/Zerkit-Dev.app), what build/run/snapshot/logs/quit work on, with its
# own settings and log; and Zerkit (/Applications/Zerkit.app), Jon's, changed only by `install`.
#
#   scripts/mac.sh check                is the Mac reachable, logged in, with a working toolchain?
#   scripts/mac.sh sync                 copy the repository to the Mac
#   scripts/mac.sh build                sync + build Zerkit Dev on the Mac
#   scripts/mac.sh run                  build + (re)launch Zerkit Dev on the Mac's screen
#   scripts/mac.sh snapshot [out.png] [-- app args]   build, launch, save a PNG of the window here, quit
#   scripts/mac.sh test                 build and run the headless Swift tests on the Mac
#   scripts/mac.sh logs [-f]            print (or follow) the Dev log
#   scripts/mac.sh quit                 quit Zerkit Dev
#   scripts/mac.sh install              release build of HEAD into /Applications/Zerkit.app (only when Jon asks)
#
# Env: MAC_HOST (default macbook), MAC_DIR (default src/zerkit-looper, relative to ~ on the Mac)
set -euo pipefail
HOST="${MAC_HOST:-macbook}"
DIR="${MAC_DIR:-src/zerkit-looper}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$DIR/mac/build/Zerkit-Dev.app"
LOG='~/Library/Logs/Zerkit-Dev.log'
SNAP=/tmp/zerkit-snapshot.png

on_mac() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$HOST" "$@"; }
sync() {
  rsync -az --delete \
    --exclude .git --exclude .claude/ --exclude 'mac/.build/' --exclude 'mac/build/' --exclude 'mac/core/build*/' \
    --exclude 'circuit/build/' --exclude 'circuit/incoming/' --exclude docs/ --exclude node_modules/ --exclude .venv/ \
    "$ROOT/" "$HOST:$DIR/"
}
commit() { local c; c="$(git -C "$ROOT" rev-parse --short HEAD)"; [[ -n "$(git -C "$ROOT" status --porcelain)" ]] && c+="-dirty"; echo "$c"; }
build_number() { git -C "$ROOT" rev-list --count "$1"; }
build() {
  sync
  on_mac "cd $DIR/mac && mkdir -p .build && COMMIT=$(commit) BUILD=$(build_number HEAD) ./build.sh > .build/build.log 2>&1 \
    || { grep -E -A4 'error' .build/build.log | head -80; exit 1; }; tail -1 .build/build.log"
}
quit_app() { on_mac 'pkill -x Zerkit-Dev || true; sleep 0.5'; }

case "${1:-}" in
  check)
    on_mac 'echo "host:    $(hostname) ($(sw_vers -productVersion), $(uname -m))"
            echo "console: $(stat -f %Su /dev/console) (GUI apps need someone logged in here)"
            echo "swiftc:  $(swiftc --version 2>&1 | sed -nE "s/.*Swift version ([0-9.]+).*/\1/p" | head -1)"
            echo "tools:   $(xcode-select -p)"' ;;
  sync) sync ;;
  build) build ;;
  run)
    build; quit_app
    on_mac "open -n $APP"
    echo "launched on $HOST" ;;
  snapshot)
    shift
    out="$ROOT/docs/screenshots/mac.png"
    if [[ $# -gt 0 && "$1" != "--" ]]; then out="$1"; shift; fi
    [[ "${1:-}" == "--" ]] && shift
    [[ -n "${NOBUILD:-}" ]] || build
    quit_app
    on_mac "rm -f $SNAP; : > $LOG; open -n -W $APP --args --snapshot=$SNAP --quit $*"
    scp -q "$HOST:$SNAP" "$out"
    on_mac "tail -n 40 $LOG"
    echo "saved $out" ;;
  test)
    sync
    on_mac "cd $DIR/mac && mkdir -p .build && ./build.sh test > .build/test-build.log 2>&1 || { grep -E -A4 'error' .build/test-build.log | head -80; exit 1; }"
    on_mac "cd $DIR/mac && .build/tests/ZerkitTests ${2:+--only='$2'}" ;;
  logs)
    if [[ "${2:-}" == -f ]]; then on_mac "tail -n 100 -f $LOG"; else on_mac "tail -n 100 $LOG"; fi ;;
  quit) quit_app ;;
  install)
    ref="${REF:-HEAD}"; c="$(git -C "$ROOT" rev-parse --short "$ref")"
    tmp="$(mktemp -d)"; git -C "$ROOT" archive "$ref" | tar -x -C "$tmp"
    rsync -az --delete --exclude 'mac/.build/' --exclude 'mac/build/' "$tmp/" "$HOST:src/zerkit-install/"; rm -rf "$tmp"
    on_mac "cd src/zerkit-install/mac && FLAVOR=release COMMIT=$c BUILD=$(build_number "$ref") ./build.sh" | tail -1
    on_mac "set -e; pkill -x Zerkit && sleep 1 || true
      rm -rf /Applications/Zerkit.app; ditto src/zerkit-install/mac/build/Zerkit.app /Applications/Zerkit.app
      open /Applications/Zerkit.app"
    echo "installed Zerkit $c in /Applications and launched it on $HOST" ;;
  *) sed -n '2,20p' "$0"; exit 1 ;;
esac
