# Start

The [same-document anchor](#start) resolves to this source.
The [query target](guide.md?view=1#details) keeps its anchor and ignores its query.
The [directory default](./) resolves to this directory README.
The [middle page](middle.md#step) links to a fetch-only target.
The [external mail](mailto:reader@example.invalid) stays external.
The [missing page](not-published.md) is unresolved.
The image ![chart](chart.svg) is not a document link.
The [root reference][root] uses a reference definition.

[root]: ../README.md#fixture "Root fixture"

```markdown
[ignored](also-missing.md)
```
