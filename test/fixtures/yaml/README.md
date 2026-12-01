# YAML fixtures

These files describe accepted and rejected YAML inputs for the version 1
contract. The expected-results file lists the result for each group. The
fixtures do not report parser or integration test results.

Valid inputs use one top-level mapping and JSON-compatible values. Invalid
inputs cover tag, key, document, alias, cycle, and size rules. The date-like
plain scalar remains a string. The empty mapping is a valid value.

Nesting depth counts the root mapping as level 1. Each nested mapping or
sequence adds one level. Scalar values add no level. Expanded-value counts
include the root mapping, nested collections, and scalar values. They exclude
mapping keys. Each alias use expands and counts its target values. Alias uses
also count toward the separate limit of 64.

The expanded scalar byte total has an 8 MiB maximum. It counts scalar values
after alias expansion and excludes mapping keys. A generated test uses a 3 MiB
anchored scalar with repeated aliases to cross this limit without a large
fixture file.
