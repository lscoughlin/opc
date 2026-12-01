---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: access_control, mutual_tls, authorization
scope: Runtime identity and index access policy
primary_types:
  - IAuthorizationContext
  - IHttpRequestPolicy
related_docs:
  - ../usage/runtime-config.md
  - ../technical/http.md
invariants:
  - HTTP access requires a verified client certificate
  - one certificate URI subject alternative name matches the allow-list
  - authorization contexts retain one catalog generation
---

# Access policy

HTTP access uses mutual TLS. The listener requires a client certificate and
verifies its chain against the configured client CA. Request authorization
matches the certificate URI subject alternative names against the configured
identity allow-list. A request is authorized only when exactly one distinct
allowed URI matches. The request principal is that URI value.

The HTTP policy does not use common names, subject distinguished names,
forwarded identity headers, or peer addresses as identity. The HTTP facade does
not expose a peer address to request handlers. The HTTP runtime factory rejects
private-network and trusted-ingress policies until the transport can prove
those boundaries.

The HTTP policy exposes only indexes in the active catalog generation. A
denied index has a restricted empty document scope. Authorization contexts
retain the generation they observed. A detached response keeps its context
until the response ends. The runtime does not reload a generation in place.

Stdio uses the local process boundary and the identity `local-stdio`. It sees
the indexes in its configured catalog generation. It does not claim a client
certificate identity.

HTTP access records are JSON lines written to standard error. They contain the
request method, status, duration, response byte count, and remote address. The
request target, principal, user agent, and referer are omitted. Access-policy
counters distinguish authorized requests, missing certificates, identities
outside the allow-list, ambiguous identities, and unavailable catalogs.
Records and counters contain no query text or document content.
