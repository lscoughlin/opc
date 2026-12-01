#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
mode=${1:-check}
lock="$root/deps.lock"
expected_tree_hash() {
  section=$1
  case "$section" in
    native/*)
      child=${section#native/}
      awk -v child="$child" '
        $0 == "native:" { in_native=1; next }
        in_native && $0 == "  " child ":" { active=1; next }
        active && /^  [^ ]/ { exit }
        active && /^    tree_manifest_sha256:/ { print $2; exit }
      ' "$lock"
      ;;
    *)
      awk -v section="$section" '
        $0 == section ":" { active=1; next }
        active && $0 !~ /^  / { exit }
        active && /^  tree_manifest_sha256:/ { print $2; exit }
      ' "$lock"
      ;;
  esac
}
verify_tree() {
  section=$1
  folder=$2
  source_path=${3:-$root/third_party/$folder}
  expected=$(expected_tree_hash "$section")
  manifest="$root/build/dependencies/$folder.tree.json"
  if [ -z "$expected" ] || [ ! -d "$source_path" ] || [ ! -f "$manifest" ]; then
    printf '%s\n' "$folder: prepared tree or pinned manifest is missing" >&2
    return 1
  fi
  actual=$(python3 "$root/tools/hash-tree.py" "$source_path" --verify "$manifest") || return 1
  if [ "$actual" != "$expected" ]; then
    printf '%s\n' "$folder: manifest digest does not match deps.lock" >&2
    return 1
  fi
  printf '%s: prepared tree matches manifest %s\n' "$folder" "$actual"
}
stage_tree() {
  section=$1
  folder=$2
  supplied_source=${3:-}
  destination="$root/third_party/$folder"
  manifest="$root/build/dependencies/$folder.tree.json"
  if [ -n "$supplied_source" ]; then
    verify_tree "$section" "$folder" "$supplied_source" || return 1
    python3 "$root/tools/stage-tree.py" "$supplied_source" "$destination" "$manifest" || return 1
  fi
  verify_tree "$section" "$folder" "$destination"
}
verify_unicode_corpus() {
  corpus="$root/test/fixtures/unicode/NormalizationTest-18.0.0.txt"
  expected=$(awk '
    $0 == "    normalization_test:" { active=1; next }
    active && /^    [^ ]/ { exit }
    active && /^      sha256:/ { print $2; exit }
  ' "$lock")
  if [ ! -f "$corpus" ] || [ -z "$expected" ]; then
    printf '%s\n' 'Unicode 18 normalization corpus or pinned digest is missing.' >&2
    return 1
  fi
  actual=$(shasum -a 256 "$corpus" | awk '{print $1}')
  if [ "$actual" != "$expected" ]; then
    printf '%s\n' 'Unicode 18 normalization corpus digest does not match deps.lock.' >&2
    return 1
  fi
  printf 'Unicode normalization corpus matches manifest %s\n' "$actual"
}
case "$mode" in
  check)
    "$root/tools/check-notices.sh" || exit 1
    "$root/tools/check-toolchain.sh" all || exit 1
    missing=0
    verify_tree nodepusher nodepusher "$root/third_party/nodepusher" || missing=1
    verify_tree http http2components "$root/third_party/http2components" || missing=1
    verify_tree http_transitive mORMot2 "$root/third_party/mORMot2" || missing=1
    verify_tree native/onnxruntime onnxruntime "$root/third_party/onnxruntime" || missing=1
    verify_tree native/usearch usearch "$root/third_party/usearch" || missing=1
    verify_tree native/cmark cmark "$root/third_party/cmark" || missing=1
    verify_tree native/utf8proc utf8proc "$root/third_party/utf8proc" || missing=1
    verify_unicode_corpus || missing=1
    if [ "$missing" -eq 0 ] && "$root/tools/build-cmark.sh" && \
       CMARK_PREFIX="$root/out/cmark-build/prefix" "$root/tools/build-probes.sh" all; then
      printf '%s\n' 'All pinned source trees, notices, host libraries, and native probes pass.'
    else
      printf '%s\n' 'One or more source pins, host libraries, or native probes failed.' >&2
      missing=1
    fi
    exit "$missing"
    ;;
  prepare)
    "$root/tools/check-notices.sh" || exit 2
    stage_tree nodepusher nodepusher "${NODEPUSHER_SOURCE:-}" || exit 2
    stage_tree http http2components "${HTTP2COMPONENTS_SOURCE:-}" || exit 2
    stage_tree http_transitive mORMot2 "${MORMOT2_SOURCE:-}" || exit 2
    stage_tree native/onnxruntime onnxruntime "${ONNXRUNTIME_PREFIX:-}" || exit 2
    stage_tree native/usearch usearch "${USEARCH_PREFIX:-}" || exit 2
    stage_tree native/cmark cmark "${CMARK_SOURCE:-}" || exit 2
    stage_tree native/utf8proc utf8proc "${UTF8PROC_SOURCE:-}" || exit 2
    verify_unicode_corpus || exit 2
    "$root/tools/check-toolchain.sh" all || exit 2
    "$root/tools/check-native-host.sh" || exit 2
    "$root/tools/build-cmark.sh" || exit 2
    "$root/tools/build-probes.sh" all || exit 2
    printf '%s\n' 'Pinned local source trees passed their manifests; the native probes pass on this host.'
    printf '%s\n' 'No network access was used. Set source path variables to prepare trees from local files.'
    ;;
  *)
    printf '%s\n' 'Usage: tools/deps.sh check|prepare' >&2
    exit 64
    ;;
esac
