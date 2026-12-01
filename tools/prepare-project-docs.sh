#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
ROOT=$(CDPATH= cd -P "$SCRIPT_DIR/.." && pwd)
cd "$ROOT"

host_os=$(uname -s | tr '[:upper:]' '[:lower:]')
host_cpu=$(uname -m)
if [ "$host_os" = darwin ] && { [ "$host_cpu" = arm64 ] || [ "$host_cpu" = aarch64 ]; }; then
  host_cpu=aarch64
fi
host_target="$host_cpu-$host_os"

resolve_program() {
  requested=$1
  fallback=$2
  if [ -n "$requested" ]; then
    case "$requested" in
      */*)
        case "$requested" in
          /*) resolved=$requested ;;
          *) resolved="$ROOT/$requested" ;;
        esac
        [ -x "$resolved" ] || {
          printf 'Executable is not available: %s\n' "$resolved" >&2
          exit 1
        }
        printf '%s\n' "$resolved"
        ;;
      *)
        if resolved=$(command -v "$requested" 2>/dev/null); then
          printf '%s\n' "$resolved"
        elif { [ "$requested" = opc-pack ] || [ "$requested" = opc-mcp ]; } && [ -x "$fallback" ]; then
          printf '%s\n' "$fallback"
        else
          printf 'Executable is not available on PATH: %s\n' "$requested" >&2
          exit 1
        fi
        ;;
    esac
  elif [ -x "$fallback" ]; then
    printf '%s\n' "$fallback"
  else
    printf 'Prepared Release executable is missing: %s\n' "$fallback" >&2
    exit 1
  fi
}

PACK_FALLBACK="$ROOT/out/fpc/$host_target/Release/opc-pack"
PACK=$(resolve_program "${OPC_PACK_BINARY:-${OPC_PACK:-}}" "$PACK_FALLBACK")
MODEL_DIRECTORY=${OPC_MODEL_DIRECTORY:-assets/models/all-MiniLM-L6-v2}
case "$MODEL_DIRECTORY" in
  /*) ;;
  *) MODEL_DIRECTORY="$ROOT/$MODEL_DIRECTORY" ;;
esac
[ -f "$MODEL_DIRECTORY/model_quantized.onnx" ] || {
  printf 'ONNX model is missing: %s/model_quantized.onnx\n' "$MODEL_DIRECTORY" >&2
  exit 1
}
[ -f "$MODEL_DIRECTORY/vocab.txt" ] || {
  printf 'WordPiece vocabulary is missing: %s/vocab.txt\n' "$MODEL_DIRECTORY" >&2
  exit 1
}

if [ -z "${OPC_ONNXRUNTIME_LIBRARY_PATH:-}" ]; then
  case "$host_os" in
    darwin) OPC_ONNXRUNTIME_LIBRARY_PATH="$ROOT/third_party/onnxruntime/lib/libonnxruntime.1.24.4.dylib" ;;
    linux) OPC_ONNXRUNTIME_LIBRARY_PATH="$ROOT/third_party/onnxruntime/lib/libonnxruntime.so.1.24.4" ;;
    *) printf 'Unsupported host: %s\n' "$host_os" >&2; exit 2 ;;
  esac
fi
[ -f "$OPC_ONNXRUNTIME_LIBRARY_PATH" ] || {
  printf 'Pinned ONNX Runtime is missing: %s\n' "$OPC_ONNXRUNTIME_LIBRARY_PATH" >&2
  exit 1
}
export OPC_ONNXRUNTIME_LIBRARY_PATH
export OPC_MODEL_ASSETS_MANIFEST_PATH="$ROOT/build/dependencies/model-assets.json"

if [ -z "${OPC_SQLITE_LIBRARY_PATH:-}" ]; then
  SQLITE_LIBRARY_PATH=${SQLITE_LIBRARY_PATH:-}
  export SQLITE_LIBRARY_PATH
  OPC_SQLITE_LIBRARY_PATH=$("$ROOT/tools/native-library-path.sh" sqlite)
fi
[ -f "$OPC_SQLITE_LIBRARY_PATH" ] || {
  printf 'SQLite library is missing: %s\n' "$OPC_SQLITE_LIBRARY_PATH" >&2
  exit 1
}
export OPC_SQLITE_LIBRARY_PATH

BASE="$ROOT/out/project-docs"
BUNDLES="$BASE/bundles"
mkdir -p "$BUNDLES"
stamp=$(date -u '+%Y%m%dT%H%M%SZ')
BUNDLE="$BUNDLES/bundle-$stamp-$$"
RUNTIME="$BASE/runtime.json"
TEMP_RUNTIME=$(mktemp "$BASE/.runtime.json.XXXXXX")
cleanup() {
  rm -f "$TEMP_RUNTIME"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

"$PACK" build --config config/project-docs.build.json --output "$BUNDLE"
"$PACK" verify --bundle "$BUNDLE"
"$PACK" runtime-config --bundle "$BUNDLE" \
  --model-directory "$MODEL_DIRECTORY" \
  --inference-limit "${OPC_INFERENCE_LIMIT:-2}" > "$TEMP_RUNTIME"
mv -f "$TEMP_RUNTIME" "$RUNTIME"
TEMP_RUNTIME=''
trap - EXIT HUP INT TERM
printf 'Prepared bundle: %s\nRuntime config: %s\n' "$BUNDLE" "$RUNTIME"
