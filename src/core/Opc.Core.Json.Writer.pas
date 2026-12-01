{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: bounded_json_writer
notes:
  - encoding and byte counts use the same JSON escaping rules
  - measurement does not retain an encoded output buffer
---
}
unit Opc.Core.Json.Writer;
{$mode delphi}{$H+}
interface
uses fpjson;
function BoundedJson(AValue: TJSONData; AMaximumBytes: SizeInt): UTF8String;
function JsonEncodedSize(AValue: TJSONData; AMaximumBytes: SizeInt = High(SizeInt)): QWord;
implementation
uses Classes, SysUtils, Opc.Core.Errors;
type
  TBoundedWriter = class
  private
    FStream: TMemoryStream;
    FLimit, FCount: SizeInt;
    FCountOnly: Boolean;
    procedure Put(const S: UTF8String);
    procedure PutString(const S: UTF8String);
    procedure PutValue(V: TJSONData);
  public
    constructor Create(ALimit: SizeInt; ACountOnly: Boolean = False);
    destructor Destroy; override;
    function Encode(V: TJSONData): UTF8String;
    function Measure(V: TJSONData): QWord;
  end;
constructor TBoundedWriter.Create(ALimit: SizeInt; ACountOnly: Boolean);
begin
  inherited Create;
  if ALimit < 0 then raise EOpcCoreError.Create(cekInvalidArgument, 'JSON byte limit is negative');
  FLimit := ALimit;
  FCountOnly := ACountOnly;
  if not FCountOnly then FStream := TMemoryStream.Create;
end;
destructor TBoundedWriter.Destroy;
begin
  FStream.Free;
  inherited Destroy;
end;
procedure TBoundedWriter.Put(const S: UTF8String);
begin
  if (Length(S) > FLimit) or (FCount > FLimit - Length(S)) then
    raise EOpcServiceError.Create(secResponseTooLarge, 'The response exceeds the byte limit.');
  Inc(FCount, Length(S));
  if not FCountOnly and (S <> '') then FStream.WriteBuffer(S[1], Length(S));
end;
procedure TBoundedWriter.PutString(const S: UTF8String);
var I, StartAt: SizeInt; E: UTF8String;
begin
  Put('"');
  StartAt := 1;
  for I := 1 to Length(S) do begin
    E := '';
    case S[I] of
      '"': E := '\"';
      '\': E := '\\';
      #0..#31: E := '\u00' + LowerCase(IntToHex(Ord(S[I]), 2));
    end;
    if E <> '' then begin
      Put(Copy(S, StartAt, I - StartAt));
      Put(E);
      StartAt := I + 1;
    end;
  end;
  Put(Copy(S, StartAt, Length(S) - StartAt + 1));
  Put('"');
end;
procedure TBoundedWriter.PutValue(V: TJSONData);
var I: SizeInt;
begin
  case V.JSONType of
    jtString: PutString(V.AsString);
    jtObject, jtArray: begin
      if V.JSONType = jtObject then Put('{') else Put('[');
      for I := 0 to V.Count - 1 do begin
        if I > 0 then Put(',');
        if V.JSONType = jtObject then begin
          PutString(TJSONObject(V).Names[I]);
          Put(':');
        end;
        PutValue(V.Items[I]);
      end;
      if V.JSONType = jtObject then Put('}') else Put(']');
    end;
  else Put(V.AsJSON);
  end;
end;
function TBoundedWriter.Encode(V: TJSONData): UTF8String;
begin
  PutValue(V);
  SetLength(Result, FStream.Size);
  if FStream.Size > 0 then Move(FStream.Memory^, Result[1], FStream.Size);
end;
function BoundedJson(AValue: TJSONData; AMaximumBytes: SizeInt): UTF8String;
var W: TBoundedWriter;
begin
  W := TBoundedWriter.Create(AMaximumBytes);
  try Result := W.Encode(AValue); finally W.Free; end;
end;

function TBoundedWriter.Measure(V: TJSONData): QWord;
begin
  PutValue(V);
  Result := QWord(FCount);
end;
function JsonEncodedSize(AValue: TJSONData; AMaximumBytes: SizeInt): QWord;
var W: TBoundedWriter;
begin
  W := TBoundedWriter.Create(AMaximumBytes, True);
  try Result := W.Measure(AValue); finally W.Free; end;
end;
end.
