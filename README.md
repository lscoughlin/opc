# OPC

OPC builds immutable knowledge bundles and serves them through six MCP tools.
`opc-pack` builds and verifies bundles. `opc-mcp` serves them through stdio or
mutual-TLS HTTP. The runtime reads packaged documents and local model assets.

Bundle creation, verification, runtime configuration, and serving require no
Python. The optional [Taskfile](Taskfile.yaml) coordinates setup, checks,
bundle commands, packaging, and service startup. Compilation uses Make.

The [documentation index](doc/README.md) groups functional, technical, and
usage documents. The [usage guide](doc/usage/usage.md) describes client access
to an installed service. The [source checkout workflow](doc/technical/source-workflow.md)
contains the build and six-tool test example.
The [project documentation service](doc/technical/project-docs.md) serves
`doc/` as the `opc-docs` corpus through the project `.mcp.json` entry.
The [architecture](doc/technical/architecture.md) describes component boundaries and
request lifetime. [Build setup](doc/technical/build.md), [runtime operation](doc/usage/runtime.md),
and [deployment](doc/usage/deployment.md) describe the required local assets.

The current verified host is arm64 macOS. Linux verification and live HTTP
checks remain release gates. Test evidence and limits are in
[integration checks](doc/technical/integration.md) and [retrieval evaluation](doc/technical/evaluation.md).

Copyright 2026 Liam Seamus Coughlin.

The license is the GNU Lesser General Public License v2.1 only, with the
Independent Modules exception. Its SPDX identifier is
`LGPL-2.1-only WITH Independent-modules-exception`.
The full text is in [LICENSE](LICENSE). Third-party notices are in
[build/dependencies/notices](build/dependencies/notices/).
