---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: usage, client, installed_runtime
scope: End-user access to published OPC bundles
related_docs:
  - runtime.md
  - runtime-config.md
  - deployment.md
  - ../functional/documents.md
  - ../functional/retrieval.md
---

# Usage

OPC gives an MCP client access to published documents and search results.
A user connects through a local `opc-mcp` process or an existing HTTP service.
The client presents six tools for search and document access. Normal use needs
no compiler, source checkout, Taskfile, or Python interpreter.

## Local service

A local installation contains the runtime package, a published bundle, and a
runtime configuration. Vector and hybrid search also need the model assets
declared by that bundle. The package supplier or service operator provides
these files and their selected paths. [Deployment](deployment.md) describes
the package contents and supported platform limits.

The example below assumes the runtime package is at `/opt/opc/` and the
prepared configuration is at `/etc/opc/runtime.json`. These paths represent
installation choices. The configuration selects the bundle directory, bundle
digest, model directory, and resource limits.

A local MCP client can start the service with this configuration:

```json
{
  "mcpServers": {
    "opc": {
      "command": "/opt/opc/bin/opc-mcp",
      "args": ["--config", "/etc/opc/runtime.json", "--transport", "stdio"]
    }
  }
}
```

The client configuration format can vary. Its command is the installed
`bin/opc-mcp` launcher, and its arguments select the runtime configuration and
stdio transport. The launcher locates the package libraries. The client
starts the process and exchanges MCP messages through standard input and
output. A successful startup writes `Runtime is ready.` to standard error.

## HTTP service

An existing HTTP service supplies an MCP endpoint such as
`https://opc.example:8443/mcp`. Its operator supplies the endpoint address,
server trust information, and a client certificate and private key. The
client must support mutual TLS. Its certificate identity must be allowed by
the service. The client also verifies the server certificate and hostname.

The same six tools are available through stdio and HTTP. The MCP client
handles protocol messages and any HTTP session state.

## Documents and search

`list_indexes` reports the permitted indexes, their bundle digests, and the
available search modes. Later requests use an index name from that result.
The following examples assume the published index is named `manual` and
contains `README.md` and `guides/README.md`.

| Tool | Example arguments | Result |
| --- | --- | --- |
| `list_indexes` | `{}` | Available indexes, versions, counts, and search modes |
| `fetch_root_document` | `{"index":"manual"}` | Complete root document |
| `fetch_document` | `{"index":"manual","name":"/guides/"}` | Complete directory default document |
| `front_matter` | `{"index":"manual","name":"README.md"}` | Parsed document metadata and its status |
| `search` | `{"index":"manual","query":"rollback","mode":"hybrid","top_n":5}` | Ranked passages with source references |
| `get_chunk` | `{"index":"manual","bundle_digest":"DIGEST","chunk_id":"CHUNK_ID"}` | The selected complete chunk |

`DIGEST` and `CHUNK_ID` represent values from an earlier result. They are not
literal request values. A search hit supplies both values for `get_chunk`.
The digest identifies the selected bundle version.

Text search matches words. Vector search uses the bundle's model to compare
meaning. Hybrid search combines both results. The index reports which modes
are available. Text-only operation supports text search and document access
without a model mapping.

Search results include the document name, heading path, line range, chunk ID,
and bundle digest. These fields identify the source of an answer. A later
`get_chunk` request returns the selected chunk. `fetch_document` returns the
whole document when more context is needed.

A path query such as `/guides/` selects its directory default. `README.md`
has priority over `llm.txt`. `/` selects the root default. Local references
marked as available identify further documents. External URLs are reference
metadata; OPC does not retrieve their content.

## Unavailable results

Missing documents, denied access, an outdated bundle digest, unavailable
vector search, and oversized responses produce explicit errors. The service
does not silently shorten a whole document to meet its response limit.
An unavailable vector mode can require a model configuration change by the
operator. A text query can use the reported text mode when it is available.

The [document guide](../functional/documents.md) describes document and
metadata results. The [retrieval guide](../functional/retrieval.md) describes
search scope and ranking. [Runtime operation](runtime.md) describes startup
errors and shutdown. [Runtime configuration](runtime-config.md) describes the
settings available to the operator.
