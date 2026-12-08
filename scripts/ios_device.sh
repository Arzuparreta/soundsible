#!/usr/bin/env bash
# Drive and observe Soundsible on a USB-connected iPhone, from Linux.
#
# Everything here goes through pymobiledevice3's no-root userspace tunnel, so it
# needs neither a Mac nor sudo. The procedure, the one-time setup and what is
# known not to work are in docs/internal/ios/DEVELOPMENT.md — read it first.
#
#   scripts/ios_device.sh doctor                 check tools, device, Developer Mode, DDI
#   scripts/ios_device.sh mount                  mount the Developer Disk Image (after every reboot)
#   scripts/ios_device.sh install <source>       sign with your Apple ID and install over USB
#                                                  <source>: path/to/Soundsible.ipa | run:<id> | branch:<name> | pr:<number>
#   scripts/ios_device.sh launch                 (re)start the app
#   scripts/ios_device.sh stop                   kill the app
#   scripts/ios_device.sh screenshot [out.png]   full PNG plus a 1/3-size copy (*-small.png) to read
#   scripts/ios_device.sh tap <x> <y>            fractions of the screen, 0..1 from the top left
#   scripts/ios_device.sh drag <x1> <y1> <x2> <y2> [seconds]
#   scripts/ios_device.sh button <home|lock|volume-up|volume-down>
#   scripts/ios_device.sh ui                     accessibility labels of the foreground app, in order
#   scripts/ios_device.sh logs [seconds] [--all] the app's own log (subsystem com.soundsible.player);
#                                                  --all: every line the Soundsible process writes
#   scripts/ios_device.sh crashes [--pull]       list the app's crash reports; --pull downloads them
#   scripts/ios_device.sh symbolicate <report.ips> [run:<id>]
#                                                crashed thread with the app's own frames named
#
# SOUNDSIBLE_IOS_BUNDLE overrides the installed bundle id (detected otherwise:
# SideStore and plumesign append the signing team, e.g. com.soundsible.player.ABCDE12345).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/soundsible-ios"
PLUMESIGN="${PLUMESIGN:-$HOME/AppImages/plumesign-linux-x86_64}"
SUBSYSTEM="com.soundsible.player"
mkdir -p "$CACHE"

die() { echo "ios_device: $*" >&2; exit 1; }

# pymobiledevice3 announces every tunnel fallback at INFO; keep warnings and errors.
pm3() {
  command -v pymobiledevice3 >/dev/null || die "pymobiledevice3 is missing: uv tool install --python 3.13 pymobiledevice3"
  pymobiledevice3 "$@" </dev/null 2> >(grep -v ' INFO ' >&2)
}

bundle_id() {
  if [ -n "${SOUNDSIBLE_IOS_BUNDLE:-}" ]; then echo "$SOUNDSIBLE_IOS_BUNDLE"; return; fi
  local id
  id="$(pm3 apps list | python3 -I -c '
import json, sys
ids = [k for k in json.load(sys.stdin) if k.startswith("com.soundsible.player")]
ids.sort(key=len, reverse=True)  # the re-signed one carries the team suffix
print(ids[0] if ids else "")')"
  [ -n "$id" ] || die "Soundsible is not installed on the device"
  echo "$id"
}

# Downloads a CI build into the cache and prints its directory. Keeping the
# dSYM next to the IPA, by run id, is what lets `symbolicate` find the symbols
# of the build that is actually on the phone.
fetch_run() {
  local run="$1" dir="$CACHE/runs/$1"
  if [ ! -f "$dir/ipa/Soundsible.ipa" ]; then
    rm -rf "$dir" && mkdir -p "$dir"
    gh run download "$run" --repo Arzuparreta/soundsible -n soundsible-ios-ipa -D "$dir/ipa" >&2 \
      || die "run $run has no soundsible-ios-ipa artifact (did its iOS job run?)"
    if gh run download "$run" --repo Arzuparreta/soundsible -n soundsible-ios-dsym -D "$dir/dsym-zip" >&2; then
      (cd "$dir" && mkdir -p symbols && unzip -qo dsym-zip/Soundsible-dSYM.zip -d symbols)
    else
      echo "ios_device: run $run has no dSYM artifact; crashes from it cannot be symbolicated" >&2
    fi
  fi
  echo "$dir"
}

latest_run_for_branch() {
  gh run list --repo Arzuparreta/soundsible --workflow ci.yml --branch "$1" --status success \
    --json databaseId --jq '.[0].databaseId' -L 1
}

cmd_doctor() {
  local ok=1
  for tool in pymobiledevice3 gh python3; do
    command -v "$tool" >/dev/null && echo "ok    $tool" || { echo "MISS  $tool"; ok=0; }
  done
  [ -x "$PLUMESIGN" ] && echo "ok    plumesign ($PLUMESIGN)" || echo "MISS  plumesign — only needed to install builds"
  command -v llvm-symbolizer >/dev/null && echo "ok    llvm-symbolizer" || echo "MISS  llvm-symbolizer — symbolicated frames will have no file:line"
  local udid
  udid="$(pm3 usbmux list | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["UniqueDeviceID"] if d else "")')"
  [ -n "$udid" ] && echo "ok    device $udid" || { echo "MISS  no device over USB (cable, Trust prompt, usbmuxd)"; exit 1; }
  echo "      Developer Mode: $(pm3 mounter query-developer-mode-status)"
  if pm3 mounter list | grep -q '"IsMounted": true'; then echo "ok    Developer Disk Image mounted"; else echo "MISS  Developer Disk Image — run: $0 mount"; ok=0; fi
  echo "      Soundsible: $(bundle_id 2>/dev/null || echo 'not installed')"
  [ "$ok" = 1 ]
}

cmd_install() {
  local source="${1:-}" ipa run=""
  case "$source" in
    run:*) run="${source#run:}" ;;
    branch:*) run="$(latest_run_for_branch "${source#branch:}")" ;;
    pr:*) run="$(latest_run_for_branch "$(gh pr view "${source#pr:}" --repo Arzuparreta/soundsible --json headRefName --jq .headRefName)")" ;;
    "") die "install needs an .ipa path, run:<id>, branch:<name> or pr:<number>" ;;
  esac
  if [ -n "$run" ]; then
    [ "$run" != "null" ] || die "no successful CI run with an iOS build found"
    ipa="$(fetch_run "$run")/ipa/Soundsible.ipa"
  else
    ipa="$source"
  fi
  [ -f "$ipa" ] || die "no IPA at $ipa"
  [ -x "$PLUMESIGN" ] || die "plumesign not found at $PLUMESIGN (set PLUMESIGN)"
  # plumesign insists on a terminal and asks which device to use; its --udid
  # flag fails to find a device that is plainly connected. `script` provides
  # the terminal and the carriage return picks the first (only) device.
  (sleep 8; printf '\r') | script -qfec "$PLUMESIGN sign -p '$ipa' --apple-id --register-and-install" /dev/null \
    | sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g' | grep -vE 'DEBUG|^> |^  ' | grep -E 'INFO|Error|error' || true
  if [ -n "$run" ]; then echo "$run" > "$CACHE/installed-run"; else rm -f "$CACHE/installed-run"; fi
}

cmd_screenshot() {
  local out="${1:-$CACHE/screenshot.png}"
  pm3 developer dvt screenshot "$out" >/dev/null
  if command -v magick >/dev/null; then
    magick "$out" -resize 33% "${out%.png}-small.png"
    echo "${out%.png}-small.png"
  fi
  echo "$out"
}

cmd_logs() {
  local seconds="${1:-20}" scope="${2:-}"
  if [ "$scope" = "--all" ]; then
    timeout "$seconds" pymobiledevice3 syslog live -pn Soundsible --label --no-debug </dev/null 2> >(grep -v ' INFO ' >&2) || true
  else
    timeout "$seconds" pymobiledevice3 syslog live -s "$SUBSYSTEM" </dev/null 2> >(grep -v ' INFO ' >&2) || true
  fi
}

cmd_crashes() {
  if [ "${1:-}" = "--pull" ]; then
    mkdir -p "$CACHE/crashes"
    pm3 crash pull "$CACHE/crashes" -m 'Soundsible' >/dev/null
    ls -1t "$CACHE/crashes"/Soundsible*.ips 2>/dev/null || echo "no Soundsible crash reports"
  else
    pm3 crash ls | grep -i soundsible || echo "no Soundsible crash reports on the device"
  fi
}

cmd_symbolicate() {
  local report="${1:-}" run="${2:-}"
  [ -f "$report" ] || die "symbolicate needs a pulled .ips file ($0 crashes --pull)"
  run="${run#run:}"
  [ -n "$run" ] || run="$(cat "$CACHE/installed-run" 2>/dev/null || true)"
  if [ -n "$run" ]; then
    python3 -I "$REPO_ROOT/scripts/ios_symbolicate.py" "$report" --symbols "$(fetch_run "$run")/symbols"
  else
    echo "ios_device: no CI run known for the installed build; app frames stay as offsets" >&2
    python3 -I "$REPO_ROOT/scripts/ios_symbolicate.py" "$report"
  fi
}

command="${1:-}"
shift || true
case "$command" in
  doctor) cmd_doctor ;;
  mount) pm3 mounter auto-mount ;;
  install) cmd_install "$@" ;;
  launch) pm3 developer dvt launch "$(bundle_id)" --kill-existing ;;
  stop) pm3 developer dvt pkill --bundle "$(bundle_id)" ;;
  screenshot) cmd_screenshot "$@" ;;
  tap) [ $# -eq 2 ] || die "tap <x> <y> (0..1)"; pm3 developer core-device hid tap "$1" "$2" ;;
  drag) [ $# -ge 4 ] || die "drag <x1> <y1> <x2> <y2> [seconds]"
        pm3 developer core-device hid drag "$1" "$2" "$3" "$4" --duration "${5:-0.3}" ;;
  button) [ $# -eq 1 ] || die "button <home|lock|volume-up|volume-down>"; pm3 developer core-device hid button "$1" ;;
  ui) pm3 developer accessibility list-items | python3 -I -c '
import json, sys
for item in json.load(sys.stdin):
    print(item.get("caption") or "")' ;;
  logs) cmd_logs "$@" ;;
  crashes) cmd_crashes "$@" ;;
  symbolicate) cmd_symbolicate "$@" ;;
  ""|-h|--help|help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) die "unknown command '$command' (see $0 --help)" ;;
esac
