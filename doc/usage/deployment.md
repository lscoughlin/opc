---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: deployment, runtime_package
scope: Installed OPC runtime deployment
related_docs:
  - runtime-config.md
  - runtime.md
  - ../functional/access.md
invariants:
  - Runtime bundles and model assets are external read-only inputs
  - Each runtime index pins one immutable bundle directory and digest
---

# Deployment

An OPC runtime installation contains `opc-mcp` and its runtime libraries. The
installed launcher locates packaged libraries without a source checkout or a
Homebrew directory. SQLite and OpenSSL are included in the verified macOS
package. The package inventory and `SHA256SUMS` identify its files.

A deployment supplies a bundle directory and, for semantic search, a model
asset directory. The bundle is opened read-only. Model assets are external to
the runtime package and are checked against the configured digests. The model
directory contains `model_quantized.onnx` and `vocab.txt`. The package's model
asset manifest identifies the expected files. Text-only deployments can use
an empty model list when `text_only_allowed` readiness is configured.

Runtime configuration paths can be absolute or relative to the configuration
file directory. The configuration selects each logical index, bundle path,
expected bundle digest, model mapping, transport, and access policy. The
[configuration guide](runtime-config.md) describes these settings. The
examples in `examples/runtime/` show stdio and mutual TLS configurations.
These paths are relative to the package's `share/opc/` directory, or to the
repository root in a source checkout. The example bundle digest is a sample
value. A deployment uses the digest of its selected bundle.

## HTTP deployment

HTTP access uses mutual TLS. The client certificate authority validates each
client certificate. The certificate must identify one distinct allowed URI
subject alternative name. The HTTP configuration also
contains an Origin policy. The HTTP listener, configuration, bundle, model
assets, and TLS files use read-only mounts in the container example.

The Compose example is in `examples/deployment/compose.yaml`. Its deployment
configuration is `examples/deployment/runtime.json`, a local copy of
`examples/runtime/http-mtls.json` with the selected bundle digest, paths, and
TLS settings. Its bundle, model, and TLS paths refer to deployment inputs in
the same directory. The container
recipe expects a prepared Linux runtime package at
`examples/deployment/runtime-package/`. It also requires an approved immutable
Linux base image passed through `BASE_IMAGE`. The recipe has not been built or
run.

## Platform status

The verified runtime package targets `aarch64-darwin` and was smoke-tested on
macOS 27.0.1. The bridge and USearch libraries report macOS 27.0 as their
minimum operating system. The package has not been tested on an earlier macOS
release.

Linux release packaging and execution remain unverified. The required Linux
ONNX Runtime binary and library pins are not available in this environment.
The Linux host is inaccessible because its Docker socket and Rancher control
endpoint return permission errors. No verified Linux container result is
available. The verified macOS package does not establish Linux compatibility
or earlier macOS compatibility.

## Version replacement and rollback

A bundle directory remains unchanged while a runtime process uses it. A new
bundle has a new directory and manifest digest. Runtime configuration selects
both values. A replacement process verifies its configured resources before
it becomes ready. A routing change selects the replacement after readiness
and an authenticated `list_indexes` response reports the expected digest.
The prior process can then drain and stop.

Rollback selects the earlier configuration, bundle directory, and digest in a
replacement process. The runtime executable remains the same when the bundle
format and embedding profile are compatible. Replicas that serve the same
catalog use matching bundle paths, digests, and model mappings.
