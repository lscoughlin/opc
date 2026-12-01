#!/bin/sh
set -eu
mode=${1:-all}
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
out="$root/out/native-probes"
mkdir -p "$out"
"$root/tools/check-native-host.sh"
if [ -n "${SQLITE_PREFIX:-}" ]; then sqlite_prefix=$SQLITE_PREFIX
elif command -v brew >/dev/null 2>&1; then sqlite_prefix=$(brew --prefix sqlite)
else sqlite_prefix=/usr
fi
if [ -n "${LIBYAML_PREFIX:-}" ]; then yaml_prefix=$LIBYAML_PREFIX
elif command -v brew >/dev/null 2>&1; then yaml_prefix=$(brew --prefix libyaml)
else yaml_prefix=/usr
fi
missing=0

"${CC:-clang}" -std=c11 -Wall -Wextra -Werror \
  -I"$sqlite_prefix/include" "$root/native/probes/sqlite_fts5.c" \
  -L"$sqlite_prefix/lib" -lsqlite3 -o "$out/sqlite-fts5"
"${CC:-clang}" -std=c11 -Wall -Wextra -Werror \
  -I"$yaml_prefix/include" "$root/native/probes/libyaml_mapping.c" \
  -L"$yaml_prefix/lib" -lyaml -o "$out/libyaml-mapping"
"$out/sqlite-fts5"
"$out/libyaml-mapping"
if [ -d "${UTF8PROC_SOURCE:-$root/third_party/utf8proc}" ]; then
  "$root/tools/build-utf8proc.sh"
else
  printf '%s\n' 'utf8proc source is missing; Unicode probes cannot run.' >&2
  exit 1
fi

if [ "$mode" = core ]; then exit 0; fi
if [ "$mode" != prepared ] && [ "$mode" != all ] && [ "$mode" != onnx ] && [ "$mode" != usearch ]; then
  printf '%s\n' 'Usage: tools/build-probes.sh [core|prepared|onnx|usearch|all]' >&2
  exit 64
fi

if [ "$mode" = prepared ] || [ "$mode" = all ] || [ "$mode" = onnx ]; then
  onnx_prefix=${ONNXRUNTIME_PREFIX:-$root/third_party/onnxruntime}
  if [ -f "$onnx_prefix/include/onnxruntime_c_api.h" ] &&
     { [ -f "$onnx_prefix/lib/libonnxruntime.dylib" ] || [ -f "$onnx_prefix/lib/libonnxruntime.so" ]; }; then
    "${CC:-clang}" -std=c11 -Wall -Wextra -Werror \
      -I"$onnx_prefix/include" "$root/native/probes/onnx_api.c" \
      -L"$onnx_prefix/lib" -lonnxruntime \
      -Wl,-rpath,"$onnx_prefix/lib" -o "$out/onnx-api-c"
    "$out/onnx-api-c"
  else
    printf '%s\n' 'ONNX Runtime probe failed: its pinned header and library are not prepared.' >&2
    missing=1
  fi
fi

if [ "$mode" = prepared ] || [ "$mode" = all ] || [ "$mode" = usearch ]; then
  usearch_prefix=${USEARCH_PREFIX:-$root/third_party/usearch}
  usearch_out="$root/out/usearch-build"
  mkdir -p "$usearch_out"
  if [ -f "$usearch_prefix/c/usearch.h" ] &&
     [ -f "$usearch_prefix/c/lib.cpp" ] &&
     [ -f "$usearch_prefix/include/usearch/index_dense.hpp" ]; then
    platform=$(uname -s)
    case "$platform" in
      Darwin) library="$usearch_out/libusearch.dylib"; shared_flag=-dynamiclib ;;
      Linux) library="$usearch_out/libusearch.so"; shared_flag=-shared ;;
      *) printf '%s\n' "USearch probe failed: unsupported host $platform." >&2; missing=1; library=; shared_flag= ;;
    esac
    if [ -n "$library" ]; then
      "${CXX:-c++}" -std=c++17 -O2 -DNDEBUG -fPIC \
        -DUSEARCH_USE_SIMSIMD=0 -DUSEARCH_USE_FP16LIB=0 \
        -I"$usearch_prefix/include" -I"$usearch_prefix/c" \
        "$shared_flag" "$usearch_prefix/c/lib.cpp" -o "$library"
      "${CC:-cc}" -std=c11 -Wall -Wextra -Werror \
        -I"$usearch_prefix/c" "$root/native/probes/usearch_api.c" \
        -L"$usearch_out" -lusearch -Wl,-rpath,"$usearch_out" -o "$out/usearch-api"
      "$out/usearch-api"
    fi
  else
    printf '%s\n' 'USearch probe failed: its pinned source and headers are not prepared.' >&2
    missing=1
  fi
fi

if [ "$mode" = all ]; then
  if [ -z "${CMARK_PREFIX:-}" ] && [ -d "$root/third_party/cmark/src" ]; then
    "$root/tools/build-cmark.sh"
    CMARK_PREFIX="$root/out/cmark-build/prefix"
  fi
  if [ -n "${CMARK_PREFIX:-}" ]; then
    "${CC:-cc}" -std=c11 -Wall -Wextra -Werror \
      -I"$CMARK_PREFIX/include" "$root/native/probes/cmark_sourcepos.c" \
      -L"$CMARK_PREFIX/lib" -lcmark -o "$out/cmark-sourcepos"
    "$out/cmark-sourcepos"
  else
    printf '%s\n' 'cmark probe failed: CMARK_PREFIX is not set.' >&2
    missing=1
  fi
fi
exit "$missing"
