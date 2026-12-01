#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
lock="$root/deps.lock"
mode=${1:-all}
fpc=${FPC:-fpc}
lazbuild=${LAZBUILD:-lazbuild}
expected_fpc=$(awk '/build_banner:/ { if (match($0, /version [^ ]+/)) { value=substr($0, RSTART+8, RLENGTH-8); print value; exit } }' "$lock")
expected_lazarus=$(awk '$0 == "lazarus:" { active=1; next } active && /^  version:/ { print $2; exit } active && /^[^ ]/ { exit }' "$lock")
if [ "$mode" = fpc ] || [ "$mode" = lazarus ] || [ "$mode" = all ]; then
  actual_fpc=$("$fpc" -h 2>&1 | sed -n '1{s/.* version \([^ ]*\) .*/\1/p;}')
  if [ -z "$expected_fpc" ] || [ "$actual_fpc" != "$expected_fpc" ]; then
    printf 'FPC version mismatch: required %s; found %s\n' "${expected_fpc:-unset}" "${actual_fpc:-unavailable}" >&2
    exit 1
  fi
  printf 'FPC %s matches deps.lock.\n' "$actual_fpc"
fi
if [ "$mode" = lazarus ] || [ "$mode" = all ]; then
  actual_lazarus=$("$lazbuild" --version 2>&1 | sed -n '1p')
  if [ -z "$expected_lazarus" ] || [ "$actual_lazarus" != "$expected_lazarus" ]; then
    printf 'Lazarus version mismatch: required %s; found %s\n' "${expected_lazarus:-unset}" "${actual_lazarus:-unavailable}" >&2
    exit 1
  fi
  printf 'Lazarus %s matches deps.lock.\n' "$actual_lazarus"
fi
if [ "$mode" != fpc ] && [ "$mode" != lazarus ] && [ "$mode" != all ]; then
  printf '%s\n' 'Usage: tools/check-toolchain.sh fpc|lazarus|all' >&2
  exit 64
fi
