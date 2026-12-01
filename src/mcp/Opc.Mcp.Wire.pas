{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: mcp_wire
notes:
  - this bounds JSON output and retains the request ID token
---
}
unit Opc.Mcp.Wire;
{$mode delphi}{$H+}
interface
uses fpjson;
function BoundedJson(AValue: TJSONData; AMaximumBytes: SizeInt): UTF8String;
function MemberToken(const AValidatedJson, AMember: UTF8String): UTF8String;
function RequestIDToken(const AValidatedJson: UTF8String): UTF8String;
function IDTokenKey(const AToken: UTF8String): UTF8String;
implementation
uses Classes, SysUtils, Opc.Core.Errors, Opc.Core.Json, Opc.Core.Json.Writer;
function BoundedJson(AValue: TJSONData; AMaximumBytes: SizeInt): UTF8String;
begin
  Result := Opc.Core.Json.Writer.BoundedJson(AValue, AMaximumBytes);
end;

function MemberToken(const AValidatedJson, AMember: UTF8String): UTF8String;
var P, StartAt, Level: SizeInt; Quoted, Escape: Boolean; Key: IOpcJsonValue;
  Data: TJSONData;
  procedure SkipSpace;
  begin
    while (P <= Length(AValidatedJson)) and (AValidatedJson[P] in [#9,#10,#13,' ']) do Inc(P);
  end;
  procedure SkipValue;
  begin
    Level := 0; Quoted := False; Escape := False;
    while P <= Length(AValidatedJson) do begin
      if Quoted then begin
        if Escape then Escape := False
        else if AValidatedJson[P] = '\' then Escape := True
        else if AValidatedJson[P] = '"' then Quoted := False;
      end else begin
        case AValidatedJson[P] of
          '"': Quoted := True;
          '{','[': Inc(Level);
          '}',']': if Level = 0 then Exit else Dec(Level);
          ',': if Level = 0 then Exit;
        end;
      end;
      Inc(P);
    end;
  end;
begin
  Result := 'null';
  P := 1; SkipSpace; Inc(P);
  while P <= Length(AValidatedJson) do begin
    SkipSpace;
    if AValidatedJson[P] = '}' then Exit;
    StartAt := P; Inc(P); Escape := False;
    while P <= Length(AValidatedJson) do begin
      if Escape then Escape := False
      else if AValidatedJson[P] = '\' then Escape := True
      else if AValidatedJson[P] = '"' then Break;
      Inc(P);
    end;
    Inc(P);
    Key := ParseOpcJson(Copy(AValidatedJson, StartAt, P - StartAt));
    Data := Key.CloneData;
    try
      SkipSpace; Inc(P); SkipSpace; StartAt := P;
      SkipValue;
      if Data.AsString = AMember then Exit(Trim(Copy(AValidatedJson, StartAt, P - StartAt)));
    finally Data.Free; end;
    if (P <= Length(AValidatedJson)) and (AValidatedJson[P] = ',') then Inc(P);
  end;
end;
function RequestIDToken(const AValidatedJson: UTF8String): UTF8String;
begin
  Result := MemberToken(AValidatedJson, 'id');
end;
function IDTokenKey(const AToken: UTF8String): UTF8String;
var S, Digits, Sign: UTF8String; E, DotAt, P: SizeInt; J: IOpcJsonValue; D: TJSONData;
begin
  S := AToken;
  if (S <> '') and (S[1] = '"') then begin
    J := ParseOpcJson(S); D := J.CloneData;
    try Result := 's:' + UTF8String(D.AsString); finally D.Free; end;
    Exit;
  end;
  Sign := '';
  if (S <> '') and (S[1] = '-') then begin Sign := '-'; Delete(S,1,1); end;
  P := Pos('e',LowerCase(S)); E := 0;
  if P > 0 then begin E := StrToInt(Copy(S,P+1,MaxInt)); SetLength(S,P-1); end;
  DotAt := Pos('.',S);
  if DotAt > 0 then begin Dec(E,Length(S)-DotAt); Delete(S,DotAt,1); end;
  Digits := S;
  while (Length(Digits)>1) and (Digits[1]='0') do Delete(Digits,1,1);
  if Digits = '0' then Exit('n:0');
  while (Length(Digits)>1) and (Digits[Length(Digits)]='0') do begin
    SetLength(Digits,Length(Digits)-1); Inc(E);
  end;
  Result := 'n:' + Sign + Digits + 'e' + IntToStr(E);
end;
end.
