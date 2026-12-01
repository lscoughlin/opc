{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: token_source_spans
notes:
  - offsets are zero-based half-open byte positions in NFC UTF-8 text
---
}
unit Opc.Text.TokenSpans;

{$mode delphi}{$H+}

interface

type
  TTokenSourceSpan = record
    StartByte: QWord;
    EndByte: QWord;
  end;
  TTokenSourceSpanArray = array of TTokenSourceSpan;

implementation

end.
