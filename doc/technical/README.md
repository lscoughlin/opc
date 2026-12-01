---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: documentation, technical
scope: technical documentation index
related_docs:
  - ../README.md
---

# Technical documentation

Technical documents describe component boundaries, data formats, storage,
and protocol contracts. They also cover source builds, task coordination,
bundle production, and development checks.
The [documentation index](../README.md) lists all documentation groups.

| Document | Subject |
| --- | --- |
| [Architecture](architecture.md) | Components, dependencies, and request lifetime |
| [Core](core.md) | Shared types and interfaces |
| [Contracts](contracts.md) | Identities, versions, limits, and validation rules |
| [Ingestion](ingestion.md) | Source discovery, parsing, and passage creation |
| [Bundle builder](pack.md) | Native bundle creation and publication |
| [Bundle format](bundle-format.md) | Payload files and manifest fields |
| [Bundle verification](bundles.md) | Integrity checks and immutable readers |
| [Storage](storage.md) | SQLite records and lexical search |
| [Vectors](vector.md) | Vector storage and search |
| [Embedding](embedding.md) | Model profiles, tokenization, and inference |
| [Catalog](catalog.md) | Verified bundle and model lifetime |
| [MCP](mcp.md) | Protocol messages and tool dispatch |
| [Stdio](stdio.md) | Standard input and output transport |
| [HTTP](http.md) | HTTP transport, sessions, and Origin rules |
| [Build setup](build.md) | Compiler, dependencies, and build commands |
| [Task coordination](tasks.md) | Setup, check, bundle, package, and service tasks |
| [Source checkout workflow](source-workflow.md) | Source build, bundle creation, and six-tool test client |
| [Project documentation service](project-docs.md) | Documentation corpus, project MCP entry, and integration test |
| [Integration checks](integration.md) | Process checks and verification limits |
| [Retrieval evaluation](evaluation.md) | Measured results and reproduction commands |
