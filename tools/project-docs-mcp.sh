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
        elif [ "$requested" = opc-mcp ] && [ -x "$fallback" ]; then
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

MCP_FALLBACK="$ROOT/out/fpc/$host_target/Release/opc-mcp"
MCP=$(resolve_program "${OPC_MCP_BINARY:-${OPC_MCP:-}}" "$MCP_FALLBACK")
RUNTIME_CONFIG=${OPC_RUNTIME_CONFIG:-out/project-docs/runtime.json}
case "$RUNTIME_CONFIG" in
  /*) ;;
  *) RUNTIME_CONFIG="$ROOT/$RUNTIME_CONFIG" ;;
esac
[ -f "$RUNTIME_CONFIG" ] || {
  printf 'Project documentation runtime config is missing: %s\nRun task docs:prepare first.\n' \
    "$RUNTIME_CONFIG" >&2
  exit 1
}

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
export OPC_MODEL_ASSETS_MANIFEST_PATH="$ROOT/build/dependencies/model-assets.json"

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

exec "$MCP" --config "$RUNTIME_CONFIG" --transport stdio
