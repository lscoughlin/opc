# Unicode fixtures

The fixture set records versioned NFC behavior and Unicode property examples.
The official Unicode 18.0.0 normalization corpus is stored in
`NormalizationTest-18.0.0.txt`. Its immutable repository commit, blob ID,
byte length, and SHA-256 digest are in `expected-results.json`.

The C probe passed all 20,171 NFC rows and explicit-length cases with
utf8proc 2.12.0, which reports Unicode 18.0.0. These results cover the native
probe. They do not report Pascal adapter coverage.

NFC uses canonical composition. Compatibility decomposition, case folding,
and accent removal are separate behaviors and are outside this NFC probe.
CRLF and CR conversion to LF occurs before NFC in the fixture expectation.


`SpecialCasing-18.0.0.txt` and `DerivedCoreProperties-18.0.0.txt` are exact
Unicode 18.0.0 copies from the same pinned Unicode tools commit. The Unicode
adapter uses default special lowercase mappings and the `Final_Sigma` context
rule. It uses `Cased` and `Case_Ignorable` properties. Case folding remains a
separate operation.
