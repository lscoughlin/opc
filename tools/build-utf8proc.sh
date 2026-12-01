#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
source=${UTF8PROC_SOURCE:-$root/third_party/utf8proc}
out="$root/out/utf8proc-build"
prefix="$out/prefix"
mkdir -p "$out/obj" "$prefix/include" "$prefix/lib"
"${CC:-cc}" -std=c99 -O2 -fPIC -I"$source" \
  -c "$source/utf8proc.c" -o "$out/obj/utf8proc.o"
"${CC:-cc}" -std=c99 -O2 -fPIC -I"$source" -I"$root/native/text" \
  -c "$root/native/text/opc_utf8proc_bridge.c" -o "$out/obj/opc_utf8proc_bridge.o"
"${AR:-ar}" rcs "$out/libutf8proc.a" \
  "$out/obj/utf8proc.o" "$out/obj/opc_utf8proc_bridge.o"
cp "$source/utf8proc.h" "$prefix/include/utf8proc.h"
cp "$out/libutf8proc.a" "$prefix/lib/libutf8proc.a"
"${CC:-cc}" -std=c99 -O2 -I"$source" \
  "$root/native/probes/unicode_properties.c" "$out/libutf8proc.a" \
  -o "$out/unicode_properties_probe"
"${CC:-cc}" -std=c99 -O2 -I"$source" \
  "$root/native/probes/unicode_nfc.c" "$out/libutf8proc.a" \
  -o "$out/unicode_nfc_probe"
"$out/unicode_properties_probe"
"$out/unicode_nfc_probe" "$root/test/fixtures/unicode/NormalizationTest-18.0.0.txt"
