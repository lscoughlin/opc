---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_configuration
scope: Runtime index, model, transport, and resource settings
related_docs:
  - ../technical/bundles.md
  - ../technical/embedding.md
  - ../technical/http.md
invariants:
  - Runtime index names are unique without regard to case
  - Bundle and model paths resolve from the configuration directory
  - Runtime mappings declare fixed input and output budgets
---

# Runtime configuration

Runtime configuration uses the closed opc.runtime/1 JSON schema. The parser
rejects duplicate JSON keys, unknown fields, invalid values, duplicate index
names, and duplicate model digest pairs.
The configuration file is at most 1 MiB. Each runtime mapping and policy list
contains at most 1,024 entries.

Each index has a logical name, a bundle directory, an expected bundle digest,
and an optional description. The allowed field defaults to true. A disallowed
index remains in the configuration but is unavailable to requests. At least
one index must be allowed.

Each model mapping associates one model digest and tokenizer digest with a
mounted asset directory. Bundle manifests declare these digests. Runtime model
assets remain external files and are checked when the catalog loads. The
configuration contains no download location.

Relative bundle, model, certificate, key, and CA paths resolve from the
directory that contains the runtime configuration. Absolute paths remain
absolute. Path resolution does not create files.

The transport is stdio, http, or both. HTTP and combined transports require an
HTTP listener section. The listener section defines its bind address, port,
request-handler limit, body limit, header limit, and Origin policy. The HTTP
body limit is 1 MiB. An allow-list Origin policy requires at least one valid
HTTP or HTTPS origin.

The private_network, mutual_tls, and trusted_ingress access modes are distinct
policies. Mutual TLS requires HTTP TLS paths for the server certificate,
private key, and client CA. It also requires a nonempty identity allow-list.
The HTTP transport matches these values against verified client-certificate
URI subject alternative names. Trusted ingress requires at least one CIDR and
a nonempty identity-header name. The listener integration determines whether
a policy can be enforced by its transport.

The input JSON limit is 1 MiB, the query limit is 8,192 bytes, and the response
JSON limit is 8 MiB. Concurrent request and inference limits are each between
1 and 1,024. The detached SSE limit is between 0 and 1,024. A nonzero detached
SSE limit requires a queue of at least 8,388,640 bytes.

Semantic readiness is either required or text_only_allowed. Required readiness
needs at least one model mapping. Text-only readiness permits an empty model
mapping list. A model asset is ready only when the catalog verifies the model
and tokenizer files against the configured digests.


## Native configuration generation

`opc-pack runtime-config --bundle PATH --model-directory PATH` verifies the
bundle and writes a complete stdio configuration to stdout. The output pins
the verified manifest digest and model hashes. Paths resolve from the command's
working directory and become absolute in the output. `--text-only` replaces
the model-directory option when no model mapping is required. This native
command requires no Python. Manually maintained configuration files remain
valid inputs to `opc-mcp`.
