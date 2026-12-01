{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: unicode_special_lowercase
notes:
  - this contains default lowercase mappings from Unicode 18.0.0 SpecialCasing
---
}
unit Opc.Text.SpecialCasing;

{$mode delphi}{$H+}

interface

type
  TOpcCodePointMapping = record
    CodePoint: Cardinal;
    Count: Byte;
    Values: array[0..2] of Cardinal;
  end;

function TryGetSpecialLowercase(ACodePoint: Cardinal;
  out AMapping: TOpcCodePointMapping): Boolean;

implementation

const
  LowercaseMappings: array[0..103] of TOpcCodePointMapping = (
    (CodePoint: $DF; Count: 1; Values: ($DF, $0, $0)),
    (CodePoint: $130; Count: 2; Values: ($69, $307, $0)),
    (CodePoint: $149; Count: 1; Values: ($149, $0, $0)),
    (CodePoint: $1F0; Count: 1; Values: ($1F0, $0, $0)),
    (CodePoint: $390; Count: 1; Values: ($390, $0, $0)),
    (CodePoint: $3B0; Count: 1; Values: ($3B0, $0, $0)),
    (CodePoint: $587; Count: 1; Values: ($587, $0, $0)),
    (CodePoint: $1E96; Count: 1; Values: ($1E96, $0, $0)),
    (CodePoint: $1E97; Count: 1; Values: ($1E97, $0, $0)),
    (CodePoint: $1E98; Count: 1; Values: ($1E98, $0, $0)),
    (CodePoint: $1E99; Count: 1; Values: ($1E99, $0, $0)),
    (CodePoint: $1E9A; Count: 1; Values: ($1E9A, $0, $0)),
    (CodePoint: $1F50; Count: 1; Values: ($1F50, $0, $0)),
    (CodePoint: $1F52; Count: 1; Values: ($1F52, $0, $0)),
    (CodePoint: $1F54; Count: 1; Values: ($1F54, $0, $0)),
    (CodePoint: $1F56; Count: 1; Values: ($1F56, $0, $0)),
    (CodePoint: $1F80; Count: 1; Values: ($1F80, $0, $0)),
    (CodePoint: $1F81; Count: 1; Values: ($1F81, $0, $0)),
    (CodePoint: $1F82; Count: 1; Values: ($1F82, $0, $0)),
    (CodePoint: $1F83; Count: 1; Values: ($1F83, $0, $0)),
    (CodePoint: $1F84; Count: 1; Values: ($1F84, $0, $0)),
    (CodePoint: $1F85; Count: 1; Values: ($1F85, $0, $0)),
    (CodePoint: $1F86; Count: 1; Values: ($1F86, $0, $0)),
    (CodePoint: $1F87; Count: 1; Values: ($1F87, $0, $0)),
    (CodePoint: $1F88; Count: 1; Values: ($1F80, $0, $0)),
    (CodePoint: $1F89; Count: 1; Values: ($1F81, $0, $0)),
    (CodePoint: $1F8A; Count: 1; Values: ($1F82, $0, $0)),
    (CodePoint: $1F8B; Count: 1; Values: ($1F83, $0, $0)),
    (CodePoint: $1F8C; Count: 1; Values: ($1F84, $0, $0)),
    (CodePoint: $1F8D; Count: 1; Values: ($1F85, $0, $0)),
    (CodePoint: $1F8E; Count: 1; Values: ($1F86, $0, $0)),
    (CodePoint: $1F8F; Count: 1; Values: ($1F87, $0, $0)),
    (CodePoint: $1F90; Count: 1; Values: ($1F90, $0, $0)),
    (CodePoint: $1F91; Count: 1; Values: ($1F91, $0, $0)),
    (CodePoint: $1F92; Count: 1; Values: ($1F92, $0, $0)),
    (CodePoint: $1F93; Count: 1; Values: ($1F93, $0, $0)),
    (CodePoint: $1F94; Count: 1; Values: ($1F94, $0, $0)),
    (CodePoint: $1F95; Count: 1; Values: ($1F95, $0, $0)),
    (CodePoint: $1F96; Count: 1; Values: ($1F96, $0, $0)),
    (CodePoint: $1F97; Count: 1; Values: ($1F97, $0, $0)),
    (CodePoint: $1F98; Count: 1; Values: ($1F90, $0, $0)),
    (CodePoint: $1F99; Count: 1; Values: ($1F91, $0, $0)),
    (CodePoint: $1F9A; Count: 1; Values: ($1F92, $0, $0)),
    (CodePoint: $1F9B; Count: 1; Values: ($1F93, $0, $0)),
    (CodePoint: $1F9C; Count: 1; Values: ($1F94, $0, $0)),
    (CodePoint: $1F9D; Count: 1; Values: ($1F95, $0, $0)),
    (CodePoint: $1F9E; Count: 1; Values: ($1F96, $0, $0)),
    (CodePoint: $1F9F; Count: 1; Values: ($1F97, $0, $0)),
    (CodePoint: $1FA0; Count: 1; Values: ($1FA0, $0, $0)),
    (CodePoint: $1FA1; Count: 1; Values: ($1FA1, $0, $0)),
    (CodePoint: $1FA2; Count: 1; Values: ($1FA2, $0, $0)),
    (CodePoint: $1FA3; Count: 1; Values: ($1FA3, $0, $0)),
    (CodePoint: $1FA4; Count: 1; Values: ($1FA4, $0, $0)),
    (CodePoint: $1FA5; Count: 1; Values: ($1FA5, $0, $0)),
    (CodePoint: $1FA6; Count: 1; Values: ($1FA6, $0, $0)),
    (CodePoint: $1FA7; Count: 1; Values: ($1FA7, $0, $0)),
    (CodePoint: $1FA8; Count: 1; Values: ($1FA0, $0, $0)),
    (CodePoint: $1FA9; Count: 1; Values: ($1FA1, $0, $0)),
    (CodePoint: $1FAA; Count: 1; Values: ($1FA2, $0, $0)),
    (CodePoint: $1FAB; Count: 1; Values: ($1FA3, $0, $0)),
    (CodePoint: $1FAC; Count: 1; Values: ($1FA4, $0, $0)),
    (CodePoint: $1FAD; Count: 1; Values: ($1FA5, $0, $0)),
    (CodePoint: $1FAE; Count: 1; Values: ($1FA6, $0, $0)),
    (CodePoint: $1FAF; Count: 1; Values: ($1FA7, $0, $0)),
    (CodePoint: $1FB2; Count: 1; Values: ($1FB2, $0, $0)),
    (CodePoint: $1FB3; Count: 1; Values: ($1FB3, $0, $0)),
    (CodePoint: $1FB4; Count: 1; Values: ($1FB4, $0, $0)),
    (CodePoint: $1FB6; Count: 1; Values: ($1FB6, $0, $0)),
    (CodePoint: $1FB7; Count: 1; Values: ($1FB7, $0, $0)),
    (CodePoint: $1FBC; Count: 1; Values: ($1FB3, $0, $0)),
    (CodePoint: $1FC2; Count: 1; Values: ($1FC2, $0, $0)),
    (CodePoint: $1FC3; Count: 1; Values: ($1FC3, $0, $0)),
    (CodePoint: $1FC4; Count: 1; Values: ($1FC4, $0, $0)),
    (CodePoint: $1FC6; Count: 1; Values: ($1FC6, $0, $0)),
    (CodePoint: $1FC7; Count: 1; Values: ($1FC7, $0, $0)),
    (CodePoint: $1FCC; Count: 1; Values: ($1FC3, $0, $0)),
    (CodePoint: $1FD2; Count: 1; Values: ($1FD2, $0, $0)),
    (CodePoint: $1FD3; Count: 1; Values: ($1FD3, $0, $0)),
    (CodePoint: $1FD6; Count: 1; Values: ($1FD6, $0, $0)),
    (CodePoint: $1FD7; Count: 1; Values: ($1FD7, $0, $0)),
    (CodePoint: $1FE2; Count: 1; Values: ($1FE2, $0, $0)),
    (CodePoint: $1FE3; Count: 1; Values: ($1FE3, $0, $0)),
    (CodePoint: $1FE4; Count: 1; Values: ($1FE4, $0, $0)),
    (CodePoint: $1FE6; Count: 1; Values: ($1FE6, $0, $0)),
    (CodePoint: $1FE7; Count: 1; Values: ($1FE7, $0, $0)),
    (CodePoint: $1FF2; Count: 1; Values: ($1FF2, $0, $0)),
    (CodePoint: $1FF3; Count: 1; Values: ($1FF3, $0, $0)),
    (CodePoint: $1FF4; Count: 1; Values: ($1FF4, $0, $0)),
    (CodePoint: $1FF6; Count: 1; Values: ($1FF6, $0, $0)),
    (CodePoint: $1FF7; Count: 1; Values: ($1FF7, $0, $0)),
    (CodePoint: $1FFC; Count: 1; Values: ($1FF3, $0, $0)),
    (CodePoint: $FB00; Count: 1; Values: ($FB00, $0, $0)),
    (CodePoint: $FB01; Count: 1; Values: ($FB01, $0, $0)),
    (CodePoint: $FB02; Count: 1; Values: ($FB02, $0, $0)),
    (CodePoint: $FB03; Count: 1; Values: ($FB03, $0, $0)),
    (CodePoint: $FB04; Count: 1; Values: ($FB04, $0, $0)),
    (CodePoint: $FB05; Count: 1; Values: ($FB05, $0, $0)),
    (CodePoint: $FB06; Count: 1; Values: ($FB06, $0, $0)),
    (CodePoint: $FB13; Count: 1; Values: ($FB13, $0, $0)),
    (CodePoint: $FB14; Count: 1; Values: ($FB14, $0, $0)),
    (CodePoint: $FB15; Count: 1; Values: ($FB15, $0, $0)),
    (CodePoint: $FB16; Count: 1; Values: ($FB16, $0, $0)),
    (CodePoint: $FB17; Count: 1; Values: ($FB17, $0, $0)),
    (CodePoint: $1DF95; Count: 1; Values: ($1DF95, $0, $0))
  );

function TryGetSpecialLowercase(ACodePoint: Cardinal;
  out AMapping: TOpcCodePointMapping): Boolean;
var
  LowIndex, HighIndex, Middle: SizeInt;
begin
  LowIndex := 0;
  HighIndex := High(LowercaseMappings);
  while LowIndex <= HighIndex do begin
    Middle := LowIndex + ((HighIndex - LowIndex) div 2);
    if ACodePoint < LowercaseMappings[Middle].CodePoint then
      HighIndex := Middle - 1
    else if ACodePoint > LowercaseMappings[Middle].CodePoint then
      LowIndex := Middle + 1
    else begin
      AMapping := LowercaseMappings[Middle];
      Exit(True);
    end;
  end;
  AMapping.Count := 0;
  Result := False;
end;

end.
