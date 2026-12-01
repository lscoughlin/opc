{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: mcp_text_rendering
notes:
  - structured content keeps the complete typed result
  - this provides a bounded text view for clients
---
}
unit Opc.Mcp.Render;
{$mode delphi}{$H+}
interface
uses fpjson;
function RenderToolText(Value: TJSONObject; IsError: Boolean): UTF8String;
implementation
uses SysUtils;
const TEXT_LIMIT = 8192;
function Prefix(const S: UTF8String; Maximum: SizeInt): UTF8String;
var N: SizeInt;
begin
  N := Length(S);
  if N > Maximum then N := Maximum;
  if N < Length(S) then
    while (N > 0) and ((Byte(S[N+1]) and $C0) = $80) do Dec(N);
  Result := Copy(S,1,N);
end;
function RenderToolText(Value: TJSONObject; IsError: Boolean): UTF8String;
var A: TJSONData; O: TJSONObject; I: SizeInt; More: Boolean;
  procedure Add(const S: UTF8String);
  var Remaining: SizeInt;
  begin
    Remaining := TEXT_LIMIT - Length(Result);
    if Length(S) > Remaining then More := True;
    Result := Result + Prefix(S,Remaining);
  end;
begin
  Result := ''; More := False;
  if IsError then Add(Value.Get('code','error') + ': ' + Value.Get('message',''))
  else if Value.Find('hits') <> nil then begin
    A := Value.Find('hits');
    Add(IntToStr(A.Count) + ' search results.' + #10);
    for I := 0 to A.Count - 1 do begin
      O := TJSONObject(A.Items[I]);
      Add(O.Get('name','') + ' [' + O.Get('chunk_id','navigation') + ']' + #10);
      Add(Prefix(O.Get('text',''),1024) + #10);
    end;
  end else if Value.Find('text') <> nil then begin
    Add(Value.Get('name','') + #10); Add(Value.Get('text',''));
  end else if Value.Find('indexes') <> nil then begin
    A := Value.Find('indexes'); Add(IntToStr(A.Count) + ' available indexes.' + #10);
    for I := 0 to A.Count - 1 do begin
      O := TJSONObject(A.Items[I]); Add(O.Get('index','') + ' [' + O.Get('bundle_digest','') + ']' + #10);
    end;
  end else begin
    Add(Value.Get('name','') + ': ' + Value.Get('status','') + #10);
    A := Value.Find('front_matter');
    if A <> nil then Add(A.AsJSON);
  end;
  if More then Result := Prefix(Result,TEXT_LIMIT-80) + #10 +
    'Text view is limited. The complete result is in structuredContent.';
end;
end.
