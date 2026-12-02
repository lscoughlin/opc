---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: build
scope: compiler, project, and dependency setup
notes:
  - native library binary hashes are pinned for arm64-darwin
  - package support follows the verified platform artifact pins
---

# Build setup

The required compiler is Free Pascal Compiler 3.2.4-rc2. Its banner date is
2026-08-26. The Lazarus build tool is version 4.0. The command line build
requires FPC. The Lazarus targets also require Lazarus and use the selected
FPC executable.

The `BUILD_MODE` value selects Debug or Release. The FPCUnit runner checks the
selected mode. Direct FPC and Lazarus builds use the same compiler settings.
Their output paths include the compiler target and build mode.

The dependency pins, source tree digests, native library digests, and build
flags are in `deps.lock`. Tracked file manifests are in
`build/dependencies/`. License notices are in
`build/dependencies/notices/`. The staged source trees are local cache data
under `third_party/`. The ordinary build targets do not fetch files.

The pinned Pascal source trees are http2components 0.35.0 at commit
`38287543d0ad037ece3b1146f5571a546c5de0d8` and mORMot2 at revision
`b2b195da1e0580058672a88620ef71bb47283eb1`. Their source tree manifests
match the tracked digests. The build uses the common, server, and OpenSSL
provider units of http2components. Two unit tests write temporary
certificates with the `openssl` command and load the OpenSSL libraries.
`OPENSSL_LIBPATH` names the library directory when the system loader path
does not contain it.

The cmark source subset is version 0.31.2 at commit
`eec0eeba6d31189fd828314576494566d539b1e3`. The ONNX Runtime headers are
from version 1.24.4 at commit
`2d924974ef147392ced8409d36bd6d2e7fcc8a74`. The USearch C API source subset
is version 2.21.0 at commit
`fd6279af6bc205baab1e0ad48651cc0f875cdb7d`. Each source tree matches its
tracked manifest.

SQLite 3.54.1 and LibYAML 0.2.7 use exact local arm64-darwin library
digests. The OpenSSL libraries have no pinned digest. The host check
requires only that `libssl` and `libcrypto` of version 4 or 3 exist. Their source archive digests and license identifiers are
also in `deps.lock`. Native host checks reject other platforms or changed
library files. Linux native library checks are not yet verified.

The macOS package input pins are in
`build/dependencies/platform-libraries.json`. The verified package target is
`aarch64-darwin`. It includes SQLite, OpenSSL, ONNX Runtime, USearch, and the
ONNX bridge. The package generator rejects `x86_64-darwin` and Linux because
those targets have no verified ONNX Runtime library and SHA-256 pin. The local
bridge and USearch binaries report macOS 27.0 as their minimum operating
system. The package has been checked on macOS 27.0.1. No compatibility with an
earlier macOS release is claimed. Several native static objects also report
macOS 27.0, while the Pascal linker command targets macOS 11. The linked
package has not been checked on an earlier macOS version.

The SQLite FTS5, LibYAML, utf8proc, ONNX Runtime C API, USearch C API, and
cmark source-position probes pass on the current host. The Unicode probe
checks all 20,171 rows in the Unicode 18 normalization corpus. The probes
check success and failure cleanup paths. The cmark and utf8proc static
libraries are built from their pinned local source subsets. The ONNX Runtime
probe uses the staged 1.24.4 library and official headers. The USearch probe
builds its C API library from the staged release sources.

## Build targets

| Command | Result |
| --- | --- |
| `make build` | The `opc-pack` and `opc-mcp` executables build in Debug mode. |
| `make build BUILD_MODE=Release` | The `opc-pack` and `opc-mcp` executables build in Release mode. |
| `make test` | The FPCUnit runner checks the build mode and registered unit tests. |
| `make build-lazarus` | Headless Lazarus builds both projects in Debug mode with the pinned FPC. The command exits with 0. |
| `make build-lazarus BUILD_MODE=Release` | Headless Lazarus builds both projects in Release mode with the pinned FPC. The command exits with 0. |
| `make test-lazarus` | The Lazarus FPCUnit runner checks the build mode and registered unit tests. |
| `make test-contracts` | The local contract checker checks the schemas, fixtures, and protocol transcripts. |
| `make test-contracts-full` | The full contract checker uses the pinned Python validator in the prepared environment. |
| `make check-source` | The source checker checks Pascal headers and document rules. |
| `make check-tooling` | Twenty tooling unit tests check source rules, toolchain pins, safe source staging, and package metadata. |
| `make check-toolchain` | The command checks the FPC banner against `deps.lock`. |
| `make probe-native` | The command checks pinned host libraries and native API and Unicode probes. |
| `make deps-check` | The command checks source manifests, license notices, host libraries, tool versions, and native probes. |
| `make deps` | The command stages supplied local source trees, checks them, and builds the native probes. It does not access the network. |

`make deps` accepts local source paths through `HTTP2COMPONENTS_SOURCE`,
`MORMOT2_SOURCE`, `ONNXRUNTIME_PREFIX`, `USEARCH_PREFIX`, `CMARK_SOURCE`, and
`UTF8PROC_SOURCE`, and `NODEPUSHER_SOURCE`.
Each supplied tree must match its tracked manifest before the staged cache
changes. An unset path uses the matching local cache. There is no automatic
download step.

`opc-pack build --config PATH` builds every configured corpus. The
`--corpus NAME` option selects one corpus. The `--output PATH` option selects
an output directory when one corpus is selected. Existing output directories
remain unchanged and prevent publication. Builds use a sibling staging
directory and publish only after bundle verification.

`opc-pack verify --bundle PATH` verifies one bundle. The bundle path can also
follow `verify` without the `--bundle` option. `opc-pack inspect --bundle
PATH` performs the same verification and reports bundle identity, root
selection, model requirements, record counts, unresolved local links, and
reader compatibility. The pack builder uses bounded source retention and
embedding batches. Model and tokenizer assets remain external inputs.

`opc-mcp` provides the configured MCP service. Its standard output carries
protocol messages; diagnostics use standard error.

The package generator writes separate builder and runtime profile directories.
Each directory contains launchers, native libraries, model and runtime
dependency data, license notices, documentation, an inventory, and SHA-256
checksums. The runtime profile contains no deployment corpus or model weight
files.
Those files remain separate read-only deployment inputs. Linux packages are
not available until a platform ONNX Runtime binary and digest have been
verified.

The package tool accepts `builder` or `runtime`, a platform target, a compiled
build directory, and a new output directory. The output directory must not
exist. Its command form is
`python3 tools/package-artifact.py PROFILE --target TARGET --build-dir BUILD_DIR --output NEW_DIRECTORY`.
The inventory covers package files after the platform load paths are made
relative to the package.

## Build tools and language boundary

The application and bundle operations are implemented in Object Pascal.
Installed `opc-pack` and `opc-mcp` packages require no Python. The native
`opc-pack runtime-config` command creates a verified bundle mapping.

The remaining Python files in `tools/` have build or check responsibilities:

| File | Responsibility |
| --- | --- |
| `stage-tree.py` | Prepared dependency source staging |
| `hash-tree.py` | Dependency tree manifests and checks |
| `model-assets.py` | Development model staging and digest checks |
| `generate-mcp-assets.py` | Pascal source generation from tool schemas |
| `package-artifact.py` | Release artifact assembly, library relocation, and checksums |
| `check-source-rules.py` | Pascal source and documentation checks |

Python clients and measurement runners are in `test/`. They are test harness
components and are not installed with either executable. The
[Taskfile guide](tasks.md) describes setup, check, bundle, package, and service
coordination. Compilation remains in the Makefile.


## NodePusher

The builder uses [NodePusher 0.3.0](https://github.com/lscoughlin/NodePusher/releases/tag/v0.3.0)
at commit `2fcaab7db286fa4f959b062329c44abfe7e52282`. This was the latest
published release checked on 2026-12-01. The release source tree is pinned
in `deps.lock` and `build/dependencies/nodepusher.tree.json`. Its Apache-2.0
notice is in `build/dependencies/notices/NodePusher-LICENSE`.

`NODEPUSHER_SOURCE` selects an exported copy of that release for local
staging. The staging tool verifies its tree manifest. Direct FPC and Lazarus
builder/test paths include `third_party/nodepusher/src`. Runtime configuration
output uses NodePusher's streaming JSON API with two-space indentation.
The writer emits tokens directly to its string sink without a temporary
`TJSONData` tree. Bundle canonical serialization and MCP byte accounting use
their existing format-specific writers.
