#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$(uname -s)" != Darwin ]; then
  printf '%s\n' 'Native library pins are recorded for arm64-darwin; this host has no verified binary pins.' >&2
  exit 2
fi
if [ -n "${SQLITE_PREFIX:-}" ]; then sqlite_prefix=$SQLITE_PREFIX
elif command -v brew >/dev/null 2>&1; then sqlite_prefix=$(brew --prefix sqlite)
else sqlite_prefix=/usr
fi
if [ -n "${LIBYAML_PREFIX:-}" ]; then yaml_prefix=$LIBYAML_PREFIX
elif command -v brew >/dev/null 2>&1; then yaml_prefix=$(brew --prefix libyaml)
else yaml_prefix=/usr
fi
if [ -n "${OPENSSL_PREFIX:-}" ]; then ssl_prefix=$OPENSSL_PREFIX
elif command -v brew >/dev/null 2>&1; then
  ssl_prefix=
  for formula in openssl@4 openssl@3 openssl; do
    candidate=$(brew --prefix "$formula" 2>/dev/null) || continue
    if [ -d "$candidate/lib" ]; then ssl_prefix=$candidate; break; fi
  done
  [ -n "$ssl_prefix" ] || ssl_prefix=/usr
else ssl_prefix=/usr
fi
native_hash() {
  section=$1
  subsection=$2
  awk -v section="$section" -v subsection="$subsection" '
    $0 == section ":" { top=1; next }
    top && $0 == "  " subsection ":" { block=1; next }
    block && /^  [^ ]/ { exit }
    block && $1 == "installed_library_sha256:" { print $2; exit }
  ' "$root/deps.lock"
}
verify() {
  file=$1
  expected=$2
  if [ -z "$expected" ] || [ ! -f "$file" ]; then
    printf 'Native library or locked digest is missing: %s\n' "$file" >&2
    return 1
  fi
  actual=$(shasum -a 256 "$file" | awk '{print $1}') || return 1
  if [ "$actual" != "$expected" ]; then
    printf 'Native library digest mismatch: %s\n' "$file" >&2
    return 1
  fi
  printf 'Native library matches lock: %s\n' "$file"
}
verify "$sqlite_prefix/lib/libsqlite3.dylib" "$(native_hash native sqlite)"
verify "$yaml_prefix/lib/libyaml.dylib" "$(native_hash native libyaml)"
present() {
  name=$1
  for version in 4 3; do
    file="$ssl_prefix/lib/$name.$version.dylib"
    if [ -f "$file" ]; then
      printf 'Native library is present, digest not pinned: %s\n' "$file"
      return 0
    fi
  done
  printf 'Native library is missing: %s/lib/%s.{4,3}.dylib\n' "$ssl_prefix" "$name" >&2
  return 1
}
present libssl
present libcrypto
