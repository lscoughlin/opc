#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
for notice in \
  build/dependencies/notices/NodePusher-LICENSE \
  build/dependencies/notices/http2components-LICENSE \
  build/dependencies/notices/mORMot2-LICENCE.md \
  build/dependencies/notices/openssl-LICENSE.txt \
  build/dependencies/notices/sqlite-blessing.txt \
  build/dependencies/notices/libyaml-LICENSE \
  build/dependencies/notices/cmark-COPYING \
  build/dependencies/notices/onnxruntime-LICENSE \
  build/dependencies/notices/USearch-LICENSE \
  build/dependencies/notices/utf8proc-LICENSE.md \
  build/dependencies/notices/model-Apache-2.0.txt; do
  if [ ! -s "$root/$notice" ]; then
    printf 'Required license notice is missing: %s\n' "$notice" >&2
    exit 1
  fi
done
printf '%s\n' 'All dependency license notices are present.'
