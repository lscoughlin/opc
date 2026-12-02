#!/bin/sh
set -eu
name=${1:-}
case "$name" in
  sqlite)
    if [ -n "${SQLITE_LIBRARY_PATH:-}" ]; then path=$SQLITE_LIBRARY_PATH
    else
      prefix=${SQLITE_PREFIX:-}
      if [ -z "$prefix" ] && command -v brew >/dev/null 2>&1; then
        prefix=$(brew --prefix sqlite)
      fi
      if [ -z "$prefix" ]; then
        printf '%s\n' 'Set SQLITE_LIBRARY_PATH or SQLITE_PREFIX.' >&2
        exit 2
      fi
      case "$(uname -s)" in
        Darwin) path="$prefix/lib/libsqlite3.dylib" ;;
        Linux) path="$prefix/lib/libsqlite3.so" ;;
        *) printf '%s\n' "Unsupported host: $(uname -s)" >&2; exit 2 ;;
      esac
    fi
    ;;
  usearch)
    if [ -n "${USEARCH_LIBRARY_PATH:-}" ]; then path=$USEARCH_LIBRARY_PATH
    else
      case "$(uname -s)" in
        Darwin) path="$(dirname -- "$0")/../out/usearch-build/libusearch.dylib" ;;
        Linux) path="$(dirname -- "$0")/../out/usearch-build/libusearch.so" ;;
        *) printf '%s\n' "Unsupported host: $(uname -s)" >&2; exit 2 ;;
      esac
    fi
    directory=$(CDPATH= cd -P -- "$(dirname -- "$path")" && pwd)
    printf '%s/%s\n' "$directory" "$(basename -- "$path")"
    exit 0
    ;;
  openssl)
    if [ -n "${OPENSSL_LIBPATH:-}" ]; then printf '%s\n' "$OPENSSL_LIBPATH"; exit 0; fi
    prefix=${OPENSSL_PREFIX:-}
    if [ -z "$prefix" ] && command -v brew >/dev/null 2>&1; then
      for formula in openssl@4 openssl@3 openssl; do
        candidate=$(brew --prefix "$formula" 2>/dev/null) || continue
        if [ -d "$candidate/lib" ]; then prefix=$candidate; break; fi
      done
    fi
    if [ -z "$prefix" ] || [ ! -d "$prefix/lib" ]; then
      printf '%s\n' 'Set OPENSSL_LIBPATH or OPENSSL_PREFIX.' >&2
      exit 1
    fi
    printf '%s/lib\n' "$prefix"
    exit 0
    ;;
  *) printf '%s\n' 'Usage: tools/native-library-path.sh sqlite|usearch|openssl' >&2; exit 64 ;;
esac
if [ ! -f "$path" ]; then
  printf 'SQLite library is missing: %s\n' "$path" >&2
  exit 1
fi
directory=$(CDPATH= cd -P -- "$(dirname -- "$path")" && pwd)
printf '%s/%s\n' "$directory" "$(basename -- "$path")"
