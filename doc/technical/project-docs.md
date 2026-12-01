---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: project_documentation, corpus, mcp, integration_test
scope: Project documentation bundle and local MCP service
related_docs:
  - tasks.md
  - build.md
  - integration.md
  - ../usage/usage.md
---

# Project documentation service

The project has an MCP corpus named `opc-docs`. Its source is the complete
Markdown tree under `doc/`. The corpus includes the root documentation index
and the functional, technical, and usage documents. It excludes project
source code, dependency trees, and generated build outputs.

`config/project-docs.build.json` defines document selection, model identity,
and exact vector search. Document names are relative to `doc/`, so the root
is `README.md` and the usage index is `usage/README.md`. Front matter
references resolve relative to each document. Links outside the documentation
tree do not add source code to the bundle.

## Preparation

The source build and pinned MiniLM assets are prepared before bundle
creation. The [build guide](build.md) describes these inputs. The following
task builds and verifies a new documentation bundle and creates its runtime
configuration:

```sh
task docs:prepare
```

The default executables are the host's prepared Release `opc-pack` and
`opc-mcp` under `out/fpc/`. `OPC_PACK` and `OPC_MCP` task variables can select
other prepared executables. The task does not compile the project or download
model assets.

Each successful preparation uses a new immutable bundle directory under
`out/project-docs/`. The active configuration is
`out/project-docs/runtime.json`. It contains absolute bundle and model paths
and the verified bundle digest. The active configuration changes only after
the new bundle passes verification and configuration generation. Existing
bundles remain available to running processes.

The preparation command uses native `opc-pack` operations. It requires no
Python. A change to `doc/` takes effect after a new preparation and a restart
of the documentation MCP process. Server startup does not rebuild the corpus.

## Project MCP entry

The project `.mcp.json` registers `opc-docs` as a stdio server. Its command is
`/bin/sh tools/project-docs-mcp.sh`, with the repository root as the client
working directory. The launcher selects the prepared runtime configuration
and starts `opc-mcp`. The client must support project `.mcp.json` settings.
A client reads the new entry when it reloads the project configuration.

The equivalent direct task is:

```sh
task docs:serve
```

The MCP client owns the process and its standard input and output. Diagnostics
remain on standard error. An absent runtime configuration causes a startup
error with the preparation task name.

`list_indexes` reports index `opc-docs`. A root document request uses
`{"index":"opc-docs"}`. A directory request can use
`{"index":"opc-docs","name":"/usage/"}`. Search supports text, vector,
and hybrid modes. Its results refer to the exact documentation snapshot in
the selected bundle.

## Integration test

`test/integration/test_project_docs.py` builds a temporary bundle from the
real documentation tree, verifies it, and starts the native MCP process through
the project `.mcp.json` entry with a temporary runtime configuration.
The test compares published document counts and returned text with the
source files. It checks the root and all three directory indexes, front
matter, search, and chunk retrieval for both supported MCP revisions.

```sh
task test:docs
```

The test requires prepared native executables and model assets. Python is
used only by the test client. The test output directory is separate from the
active project corpus, so the test does not change the project's selected
bundle or runtime configuration.
