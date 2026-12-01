---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: stdio_transport
scope: bounded standard-input and standard-output transport
primary_types:
  - TStdioOptions
  - TStdioState
  - TMcpDispatcher
related_docs:
  - mcp.md
invariants:
  - one loop performs all output writes
  - workers retain the dispatcher until their calls end
  - successful frames are complete newline-delimited JSON messages
---

# Standard input and output

The stdio adapter receives JSON-RPC messages on standard input and writes one
JSON-RPC message per line on standard output. Diagnostics use standard error.
The adapter accepts partial reads, multiple frames in one read, UTF-8 sequences
split across reads, and escaped newlines inside JSON strings. An unfinished
final line is processed at EOF when it has content. Malformed JSON produces a
protocol error.

The default input frame limit is 1048576 bytes. An oversized frame produces one
error. Remaining bytes from that frame are discarded through its next newline.
The next frame can then be processed. This rule bounds memory when a client
sends a long line without a delimiter.

## Calls and cancellation

Initialization, discovery, tool lists, ping, and notifications run in the input
loop. This preserves the order of initialization and its following notification.
Tool execution runs in a bounded set of workers. The default worker limit is
16. Responses can arrive in a different order from requests. Their IDs identify
the matching calls.

A pending request receives its cancellation token before its worker starts.
A cancellation notification therefore applies to both pending work and active
service execution. Duplicate active IDs and excess work receive explicit
protocol errors. Cancellation notifications remain available when the worker
limit is reached.

Each worker retains the transport state. That state owns the dispatcher,
authorization context, and MCP session. The last worker releases those objects
after its call ends. A shutdown deadline can return control to the caller while
a service that does not honor cancellation still holds its state reference.
The executable can then terminate without freeing objects still used by that
worker.

## Output and shutdown

Only the input/output loop writes standard output. Workers place complete
response frames in a bounded queue. Partial writes retain the current frame
and byte offset. Bytes from different responses cannot mix.

The default queue limit is 16777216 bytes. Each worker can also retain one
bounded response while it waits for queue space. A full control-response queue
causes an explicit transport failure. The adapter never reports successful
delivery after it discards a final response.

File descriptors use nonblocking operations during the call. The adapter
restores their prior flags before return. A closed output pipe or an output
stall produces status 74 and a diagnostic on standard error. The default
output inactivity limit is 5000 ms.

EOF starts a 5000 ms drain period. Normal work can finish and its responses can
be written during that period. When the period ends, the adapter cancels
remaining work and allows a further 500 ms for cancellation results. A drain
timeout returns status 124. A clean drain returns status 0.

## Test process

The test executable `opc-stdio-fixture` injects typed fixture services into the
same adapter used for service integration. It is separate from `opc-mcp` and
has no production catalog access. The independent Python client checks both
protocol transcripts, all six tools, partial and invalid frames, UTF-8 input,
queued cancellation, duplicate IDs, admission limits, complete large results,
EOF, blocked output, and closed output.
