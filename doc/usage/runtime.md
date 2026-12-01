---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_operation
scope: Runtime startup, health, shutdown, and replacement
related_docs:
  - runtime-config.md
  - ../technical/catalog.md
  - ../functional/access.md
  - usage.md
---

# Runtime operation

The `opc-mcp` program starts from a runtime configuration file. The file
selects stdio, HTTP, or both transports. The optional `--transport` argument
selects one configured transport. The optional `--listen host:port` argument
overrides the HTTP bind address and port. An IPv6 address uses the form
`[::1]:8443`. The configuration must be valid before a command-line override
applies. The [runtime configuration guide](runtime-config.md) describes the
file and its limits.

Startup verifies configured bundles, model assets, and native dependencies.
The catalog becomes available only after all required resources pass
verification. The stderr message `Runtime is ready.` reports successful
startup. Stdio uses stdout for MCP protocol frames. HTTP does not write a
protocol stream to stdout.

HTTP requires mutual TLS. The client certificate identity must match the
configured URI subject alternative name allow-list. Private-network and
trusted-ingress access modes are not supported by the HTTP listener. They
cause startup to fail. The [access guide](../functional/access.md) describes
identity policy.

## Health endpoints

The HTTP listener provides MCP, liveness, and readiness on the same port. Each
route requires a successful TLS client certificate handshake and an
authorized identity.

| Request | Success result |
| --- | --- |
| `POST /mcp` | MCP JSON or bounded SSE response |
| `DELETE /mcp` | Legacy session deletion |
| `GET /live` | HTTP 200 while the runtime is live |
| `GET /ready` | HTTP 200 when the configured readiness policy is satisfied |

An unavailable lifecycle returns HTTP 503 with `{"status":"unavailable"}`.
An authorized health request returns HTTP 200 with `{"status":"ok"}` when
its health condition succeeds. A denied identity receives HTTP 403. A health
request with a method other than GET receives HTTP 405 after identity
validation. Health responses use `cache-control: no-store` and do not include
bundle paths or model details.

## Limits and shutdown

The runtime configuration sets request, inference, handler, response, queue,
and deadline limits. The input JSON limit is 1 MiB, the query limit is 8 KiB,
and the encoded response limit is 8 MiB. The stdio output queue is 16 MiB,
and a stalled write has a five-second bound. The configuration guide lists
the allowed settings.

SIGTERM and SIGINT start a bounded shutdown. The runtime stops new requests,
cancels active work, and waits for retained request state. Stdio EOF starts
the same bounded drain. With transport `both`, stdio EOF also stops HTTP. An
HTTP-only process remains active until a termination signal. A pipe write
failure ends the stdio request without a successful response.

Operator diagnostics go to stderr. HTTP access records contain the method,
protocol, status, duration, response byte count, and remote address. They omit
the request target, query text, user agent, referer, and principal fields.

## Exit codes

The client or service manager receives the process exit code.

| Exit code | Meaning |
| --- | --- |
| 0 | Normal completion, help, or version output |
| 64 | Invalid options or configuration |
| 70 | Stdio queue or worker state failure |
| 74 | Stdio input/output failure or write stall |
| 78 | Runtime asset verification or startup failure |
| 124 | A bounded drain did not complete |

## Bundle replacement

A running process keeps its selected catalog generation until shutdown. A
bundle directory stays immutable while readers use it. A replacement process
verifies its new bundle and model selections before it becomes ready. Replicas
that serve identical content use the same bundle digest. The runtime does not
reload the catalog or replace bundle files in place.

Rollback uses a replacement process with the earlier configuration and
retained bundle directory. Read-only bundle and model mounts, or equivalent
ownership controls, preserve the verified inputs during use. A privileged
writer that changes these files during runtime is outside the deployment
contract.
