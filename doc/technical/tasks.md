---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: task_coordination
scope: setup, verification, bundle operations, packaging, and service tasks
related_docs:
  - build.md
  - source-workflow.md
  - ../usage/deployment.md
---

# Task coordination

The root `Taskfile.yaml` coordinates operations outside compilation. The
`Makefile` remains the compiler build definition. The Taskfile uses format 3
and was checked with go-task 3.54.0. `task --list` lists the available tasks.
Task is optional; each native command also works directly.

| Task | Operation |
| --- | --- |
| `setup:dependencies` | Local dependency staging and checks through `make deps` |
| `setup:models` | Development model staging from `MODEL_SOURCE` |
| `check` | Source, full contract, and tooling checks in sequence |
| `check:source` | Pascal source and documentation rules |
| `check:contracts` | Full JSON Schema validation |
| `check:tooling` | Build setup and source-check tests |
| `test:unit` | Native unit tests through `make test` |
| `test:lazarus` | Native unit tests through `make test-lazarus` |
| `test:integration` | Independent process harness with selected native executables |
| `test:docs` | Real documentation bundle and MCP tool checks |
| `docs:prepare` | New documentation bundle and verified runtime configuration |
| `docs:serve` | Project documentation service over stdio |
| `bundle:build` | Native bundle build from `BUILD_CONFIG` to a new `BUNDLE` path |
| `bundle:verify` | Native verification of `BUNDLE` |
| `bundle:inspect` | Native inspection of `BUNDLE` |
| `bundle:prepare` | Native build followed by native verification |
| `bundle:config` | Native stdio configuration for `BUNDLE` and `MODEL_DIRECTORY` |
| `bundle:config-text` | Native stdio configuration without a model mapping |
| `package:builder` | Release assembly from `BUILD_DIR` into a new `PACKAGE_DIR` |
| `package:runtime` | Runtime release assembly with the same directory inputs |
| `serve:stdio` | Native stdio service with `RUNTIME_CONFIG` |
| `serve:http` | Native HTTP service with an existing mutual-TLS configuration |

`OPC_PACK` and `OPC_MCP` select executables as Task command-line variables.
Their defaults are `opc-pack` and `opc-mcp` on PATH. Task does not compile them
implicitly before a bundle or service operation. Library and model paths use
the same environment and configuration rules as direct executable calls.

The project documentation tasks also accept the host's prepared Release
executables under `out/fpc/` when no executable override is supplied. The
[project documentation guide](project-docs.md) describes these tasks and the
project MCP entry.

The following example uses prepared release executables and a new output
path. The build configuration selects one corpus. Paths with spaces remain
single command arguments. The native tasks require no Python.

```sh
export OPC_SQLITE_LIBRARY_PATH="$(tools/native-library-path.sh sqlite)"
task bundle:prepare OPC_PACK=out/fpc/aarch64-darwin/Release/opc-pack \
  BUILD_CONFIG=examples/demo/build.json BUNDLE=out/task-demo-bundle
task bundle:config OPC_PACK=out/fpc/aarch64-darwin/Release/opc-pack \
  BUNDLE=out/task-demo-bundle MODEL_DIRECTORY=assets/models/all-MiniLM-L6-v2 \
  > out/task-demo-runtime.json
task serve:stdio OPC_MCP=out/fpc/aarch64-darwin/Release/opc-mcp \
  RUNTIME_CONFIG=out/task-demo-runtime.json
```

The configuration tasks write only JSON to stdout. Task command diagnostics
remain separate from that stream. `INFERENCE_LIMIT` selects the model
admission limit for `bundle:config`; its default is two. `bundle:config-text`
selects explicit text-only readiness.

`BUILD_MODE` selects Debug or Release for native test tasks. `PYTHON` selects
the prepared interpreter for build setup and test tasks. Full schema checks
require the test environment's `jsonschema` dependency. Release assembly is
a build operation; installed packages contain no Python scripts and require
no Python interpreter. No task uploads artifacts, creates tags, or publishes
a release.
