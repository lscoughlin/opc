#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
onnx_prefix=${ONNXRUNTIME_PREFIX:-$root/third_party/onnxruntime}
out="$root/out/native-bridges"
mkdir -p "$out"
platform=$(uname -s)
case "$platform" in
  Darwin) output="$out/libopc_onnx_bridge.dylib"; shared_flag=-dynamiclib; extra_flags= ;;
  Linux) output="$out/libopc_onnx_bridge.so"; shared_flag=-shared; extra_flags='-pthread -ldl' ;;
  *) printf '%s\n' "ONNX bridge build does not support $platform." >&2; exit 1 ;;
esac
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -fPIC \
  -I"$root/native/embed" -I"$onnx_prefix/include" \
  $extra_flags "$shared_flag" "$root/native/embed/opc_onnx_bridge.c" \
  -o "$output"
printf 'Built ONNX bridge: %s\n' "$output"
