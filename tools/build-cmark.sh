#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
source=${CMARK_SOURCE:-$root/third_party/cmark}
out="$root/out/cmark-build"
prefix="$out/prefix"
obj="$out/obj"
mkdir -p "$prefix/include" "$prefix/lib" "$obj" "$out/generated"
cat > "$out/generated/cmark_version.h" <<'EOF'
#ifndef CMARK_VERSION_H
#define CMARK_VERSION_H
#define CMARK_VERSION ((0 << 16) | (31 << 8) | 2)
#define CMARK_VERSION_STRING "0.31.2"
#endif
EOF
cat > "$out/generated/cmark_export.h" <<'EOF'
#ifndef CMARK_EXPORT_H
#define CMARK_EXPORT_H
#define CMARK_EXPORT
#define CMARK_NO_EXPORT
#endif
EOF
flags='-std=c99 -O3 -DNDEBUG -Wall -Wextra -pedantic -Wstrict-prototypes -fPIC -fvisibility=hidden -DCMARK_STATIC_DEFINE'
for name in blocks buffer cmark cmark_ctype commonmark houdini_href_e houdini_html_e houdini_html_u html inlines iterator latex man node references render scanners utf8 xml; do
  # Intentional word splitting applies the recorded compiler flags.
  # shellcheck disable=SC2086
  "${CC:-cc}" $flags -I"$source/src" -I"$out/generated" -c "$source/src/$name.c" -o "$obj/$name.o"
done
archive_tmp="$prefix/lib/libcmark.a.$$.tmp"
trap 'rm -f "$archive_tmp"' EXIT HUP INT TERM
"${AR:-ar}" rcs "$archive_tmp" "$obj"/*.o
mv -f "$archive_tmp" "$prefix/lib/libcmark.a"
cp "$source/src/cmark.h" "$prefix/include/cmark.h"
cp "$out/generated/cmark_version.h" "$prefix/include/cmark_version.h"
cp "$out/generated/cmark_export.h" "$prefix/include/cmark_export.h"
# Intentional word splitting applies the recorded probe compiler flags.
# shellcheck disable=SC2086
"${CC:-cc}" -std=c99 -O2 -DNDEBUG -DCMARK_STATIC_DEFINE \
  -I"$prefix/include" "$root/native/probes/cmark_sourcepos.c" \
  -L"$prefix/lib" -lcmark -o "$out/cmark-sourcepos"
"$out/cmark-sourcepos"
printf 'Built and checked cmark 0.31.2 at %s.\n' "$prefix"
