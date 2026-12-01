#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ -n "${LIBYAML_PREFIX:-}" ]; then yaml_prefix=$LIBYAML_PREFIX
elif command -v brew >/dev/null 2>&1; then yaml_prefix=$(brew --prefix libyaml)
else yaml_prefix=/usr
fi
out="$root/out/native-bridges"
mkdir -p "$out"
cp -f "$yaml_prefix/lib/libyaml.a" "$out/libyaml.a"
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -fPIC \
  -I"$yaml_prefix/include" -I"$root/native/ingest" \
  -c "$root/native/ingest/opc_libyaml_bridge.c" -o "$out/opc_libyaml_bridge.o"
"${AR:-ar}" rcs "$out/libopc_yaml_bridge.a" "$out/opc_libyaml_bridge.o"
printf 'Built LibYAML bridge: %s\n' "$out/libopc_yaml_bridge.a"
