{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: json_codec
notes:
  - this provides immutable JSON values and canonical identity encoding
---
}
unit Opc.Core.Json;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Classes, SysUtils, fpjson, jsonparser;

type
  IOpcJsonValue = interface
    ['{7E83820D-5B74-44B9-B746-2F6E413D3C45}']
    function CloneData: TJSONData;
    function ToJsonUtf8: UTF8String;
    function ToCanonicalUtf8: UTF8String;
    function IsObject: Boolean;
  end;

function OpcJsonValueFromOwned(AData: TJSONData): IOpcJsonValue;
function OpcJsonValueCopyOf(AData: TJSONData): IOpcJsonValue;
function ParseOpcJson(const AText: UTF8String): IOpcJsonValue;
function CanonicalJsonUtf8(AData: TJSONData): UTF8String;

implementation

uses
  Math, Opc.Core.Errors, Opc.Core.Utf8;

type
  TOpcImmutableJsonValue = class(TInterfacedObject, IOpcJsonValue)
  private
    FData: TJSONData;
  public
    constructor CreateOwned(AData: TJSONData);
    destructor Destroy; override;
    function CloneData: TJSONData;
    function ToJsonUtf8: UTF8String;
    function ToCanonicalUtf8: UTF8String;
    function IsObject: Boolean;
  end;

  TStrictJsonReader = record
    Text: UTF8String;
    Position: SizeInt;
    procedure SkipWhitespace;
    procedure RequireChar(AChar: AnsiChar);
    function ReadString: UTF8String;
    function ReadHex4: Cardinal;
    procedure ParseNumber;
    function BuildValue(ADepth: SizeInt): TJSONData;
    function BuildArray(ADepth: SizeInt): TJSONData;
    function BuildObject(ADepth: SizeInt): TJSONData;
    function BuildNumber: TJSONData;
  end;

constructor TOpcImmutableJsonValue.CreateOwned(AData: TJSONData);
begin
  inherited Create;
  if AData = nil then
    raise EOpcCoreError.Create(cekInvalidArgument, 'JSON data is nil');
  FData := AData;
end;

destructor TOpcImmutableJsonValue.Destroy;
begin
  FreeAndNil(FData);
  inherited Destroy;
end;

function TOpcImmutableJsonValue.CloneData: TJSONData;
begin
  Result := FData.Clone;
end;

function TOpcImmutableJsonValue.ToJsonUtf8: UTF8String;
begin
  Result := UTF8String(FData.AsJSON);
end;

function TOpcImmutableJsonValue.ToCanonicalUtf8: UTF8String;
begin
  Result := CanonicalJsonUtf8(FData);
end;

function TOpcImmutableJsonValue.IsObject: Boolean;
begin
  Result := FData.JSONType = jtObject;
end;

function OpcJsonValueFromOwned(AData: TJSONData): IOpcJsonValue;
begin
  Result := TOpcImmutableJsonValue.CreateOwned(AData);
end;

function OpcJsonValueCopyOf(AData: TJSONData): IOpcJsonValue;
begin
  if AData = nil then
    raise EOpcCoreError.Create(cekInvalidArgument, 'JSON data is nil');
  Result := OpcJsonValueFromOwned(AData.Clone);
end;

function ParseOpcJson(const AText: UTF8String): IOpcJsonValue;
var
  Data: TJSONData;
  Reader: TStrictJsonReader;
begin
  RequireValidUtf8(AText, 'JSON text');
  Reader.Text := AText;
  Reader.Position := 1;
  try
    Data := Reader.BuildValue(1);
    Reader.SkipWhitespace;
    if Reader.Position <= Length(Reader.Text) then begin
      Data.Free;
      raise EOpcCoreError.Create(cekInvalidJson, 'JSON text has trailing data');
    end;
  except
    on E: Exception do
      if E is EOpcCoreError then raise
      else
      raise EOpcCoreError.Create(cekInvalidJson, 'Invalid JSON: ' + E.Message);
  end;
  Result := OpcJsonValueFromOwned(Data);
end;

procedure TStrictJsonReader.SkipWhitespace;
begin
  while Position <= Length(Text) do begin
    case Text[Position] of
      #9, #10, #13, ' ': Inc(Position);
    else
      Exit;
    end;
  end;
end;

procedure TStrictJsonReader.RequireChar(AChar: AnsiChar);
begin
  if (Position > Length(Text)) or (Text[Position] <> AChar) then
    raise EOpcCoreError.Create(cekInvalidJson, 'JSON syntax error');
  Inc(Position);
end;

function TStrictJsonReader.ReadHex4: Cardinal;
var
  I, Value: SizeInt;
  C: AnsiChar;
begin
  Result := 0;
  for I := 1 to 4 do begin
    if Position > Length(Text) then
      raise EOpcCoreError.Create(cekInvalidJson, 'Incomplete JSON Unicode escape');
    C := Text[Position];
    Inc(Position);
    case C of
      '0'..'9': Value := Ord(C) - Ord('0');
      'a'..'f': Value := Ord(C) - Ord('a') + 10;
      'A'..'F': Value := Ord(C) - Ord('A') + 10;
    else
      raise EOpcCoreError.Create(cekInvalidJson, 'Invalid JSON Unicode escape');
    end;
    Result := (Result shl 4) or Cardinal(Value);
  end;
end;

procedure AppendCodePoint(var AValue: UTF8String; ACodePoint: Cardinal);
begin
  if ACodePoint <= $7F then
    AValue := AValue + AnsiChar(ACodePoint)
  else if ACodePoint <= $7FF then begin
    AValue := AValue + AnsiChar($C0 or (ACodePoint shr 6));
    AValue := AValue + AnsiChar($80 or (ACodePoint and $3F));
  end else if ACodePoint <= $FFFF then begin
    AValue := AValue + AnsiChar($E0 or (ACodePoint shr 12));
    AValue := AValue + AnsiChar($80 or ((ACodePoint shr 6) and $3F));
    AValue := AValue + AnsiChar($80 or (ACodePoint and $3F));
  end else begin
    AValue := AValue + AnsiChar($F0 or (ACodePoint shr 18));
    AValue := AValue + AnsiChar($80 or ((ACodePoint shr 12) and $3F));
    AValue := AValue + AnsiChar($80 or ((ACodePoint shr 6) and $3F));
    AValue := AValue + AnsiChar($80 or (ACodePoint and $3F));
  end;
end;

function TStrictJsonReader.ReadString: UTF8String;
var
  CodePoint, LowSurrogate: Cardinal;
  C: AnsiChar;
begin
  RequireChar('"');
  Result := '';
  while Position <= Length(Text) do begin
    C := Text[Position];
    Inc(Position);
    if C = '"' then Exit;
    if C = '\' then begin
      if Position > Length(Text) then
        raise EOpcCoreError.Create(cekInvalidJson, 'Incomplete JSON escape');
      C := Text[Position];
      Inc(Position);
      case C of
        '"', '\', '/': Result := Result + C;
        'b': Result := Result + #8;
        'f': Result := Result + #12;
        'n': Result := Result + #10;
        'r': Result := Result + #13;
        't': Result := Result + #9;
        'u': begin
          CodePoint := ReadHex4;
          if (CodePoint >= $D800) and (CodePoint <= $DBFF) then begin
            if (Position + 1 > Length(Text)) or (Text[Position] <> '\') or
               (Text[Position + 1] <> 'u') then
              raise EOpcCoreError.Create(cekInvalidJson, 'Unpaired high surrogate in JSON string');
            Inc(Position, 2);
            LowSurrogate := ReadHex4;
            if (LowSurrogate < $DC00) or (LowSurrogate > $DFFF) then
              raise EOpcCoreError.Create(cekInvalidJson, 'Invalid low surrogate in JSON string');
            CodePoint := $10000 + ((CodePoint - $D800) shl 10) + (LowSurrogate - $DC00);
          end else if (CodePoint >= $DC00) and (CodePoint <= $DFFF) then
            raise EOpcCoreError.Create(cekInvalidJson, 'Unpaired low surrogate in JSON string');
          AppendCodePoint(Result, CodePoint);
        end;
      else
        raise EOpcCoreError.Create(cekInvalidJson, 'Invalid JSON escape');
      end;
      Continue;
    end;
    if Ord(C) < $20 then
      raise EOpcCoreError.Create(cekInvalidJson, 'Unescaped control character in JSON string');
    Result := Result + C;
  end;
  raise EOpcCoreError.Create(cekInvalidJson, 'Unterminated JSON string');
end;

procedure TStrictJsonReader.ParseNumber;
begin
  if Text[Position] = '-' then Inc(Position);
  if Position > Length(Text) then
    raise EOpcCoreError.Create(cekInvalidJson, 'Incomplete JSON number');
  if Text[Position] = '0' then begin
    Inc(Position);
    if (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) then
      raise EOpcCoreError.Create(cekInvalidJson, 'Leading zero in JSON number');
  end else if Text[Position] in ['1'..'9'] then begin
    repeat Inc(Position) until (Position > Length(Text)) or not (Text[Position] in ['0'..'9']);
  end else
    raise EOpcCoreError.Create(cekInvalidJson, 'Invalid JSON number');
  if (Position <= Length(Text)) and (Text[Position] = '.') then begin
    Inc(Position);
    if (Position > Length(Text)) or not (Text[Position] in ['0'..'9']) then
      raise EOpcCoreError.Create(cekInvalidJson, 'Invalid JSON fraction');
    repeat Inc(Position) until (Position > Length(Text)) or not (Text[Position] in ['0'..'9']);
  end;
  if (Position <= Length(Text)) and (Text[Position] in ['e', 'E']) then begin
    Inc(Position);
    if (Position <= Length(Text)) and (Text[Position] in ['+', '-']) then Inc(Position);
    if (Position > Length(Text)) or not (Text[Position] in ['0'..'9']) then
      raise EOpcCoreError.Create(cekInvalidJson, 'Invalid JSON exponent');
    repeat Inc(Position) until (Position > Length(Text)) or not (Text[Position] in ['0'..'9']);
  end;
end;

function TStrictJsonReader.BuildNumber: TJSONData;
var
  StartAt: SizeInt;
  NumberText: UTF8String;
begin
  StartAt := Position;
  ParseNumber;
  NumberText := Copy(Text, StartAt, Position - StartAt);
  try
    Result := GetJSON(NumberText, True);
    if (Result is TJSONFloatNumber) and
       (IsNan(Result.AsFloat) or IsInfinite(Result.AsFloat)) then begin
      Result.Free;
      raise EOpcCoreError.Create(cekInvalidJson, 'JSON number is not finite');
    end;
  except
    on E: Exception do
      if E is EOpcCoreError then raise
      else
      raise EOpcCoreError.Create(cekInvalidJson, 'JSON number is outside the supported range');
  end;
end;

function TStrictJsonReader.BuildArray(ADepth: SizeInt): TJSONData;
var
  ArrayData: TJSONArray;
begin
  if ADepth > 64 then
    raise EOpcCoreError.Create(cekInvalidJson, 'JSON nesting exceeds 64 levels');
  RequireChar('[');
  ArrayData := TJSONArray.Create;
  Result := ArrayData;
  try
    SkipWhitespace;
    if (Position <= Length(Text)) and (Text[Position] = ']') then begin
      Inc(Position);
      Exit;
    end;
    while True do begin
      ArrayData.Add(BuildValue(ADepth + 1));
      SkipWhitespace;
      if (Position <= Length(Text)) and (Text[Position] = ']') then begin
        Inc(Position);
        Exit;
      end;
      RequireChar(',');
    end;
  except
    ArrayData.Free;
    raise;
  end;
end;

function TStrictJsonReader.BuildObject(ADepth: SizeInt): TJSONData;
var
  Key: UTF8String;
  ObjectData: TJSONObject;
  Value: TJSONData;
begin
  if ADepth > 64 then
    raise EOpcCoreError.Create(cekInvalidJson, 'JSON nesting exceeds 64 levels');
  RequireChar('{');
  ObjectData := TJSONObject.Create;
  Result := ObjectData;
  try
    SkipWhitespace;
    if (Position <= Length(Text)) and (Text[Position] = '}') then begin
      Inc(Position);
      Exit;
    end;
    while True do begin
      if (Position > Length(Text)) or (Text[Position] <> '"') then
        raise EOpcCoreError.Create(cekInvalidJson, 'JSON object key must be a string');
      Key := ReadString;
      if ObjectData.Count >= 1024 then
        raise EOpcCoreError.Create(cekInvalidJson, 'JSON object exceeds 1024 members');
      if ObjectData.IndexOfName(Key) >= 0 then
        raise EOpcCoreError.Create(cekInvalidJson, 'Duplicate JSON object key');
      SkipWhitespace;
      RequireChar(':');
      Value := BuildValue(ADepth + 1);
      ObjectData.Add(Key, Value);
      SkipWhitespace;
      if (Position <= Length(Text)) and (Text[Position] = '}') then begin
        Inc(Position);
        Exit;
      end;
      RequireChar(',');
      SkipWhitespace;
    end;
  except
    ObjectData.Free;
    raise;
  end;
end;

function TStrictJsonReader.BuildValue(ADepth: SizeInt): TJSONData;
begin
  SkipWhitespace;
  if Position > Length(Text) then
    raise EOpcCoreError.Create(cekInvalidJson, 'Missing JSON value');
  case Text[Position] of
    '"': Result := TJSONString.Create(ReadString);
    '{': Result := BuildObject(ADepth);
    '[': Result := BuildArray(ADepth);
    't': begin
      if Copy(Text, Position, 4) <> 'true' then
        raise EOpcCoreError.Create(cekInvalidJson, 'Invalid JSON literal');
      Inc(Position, 4);
      Result := TJSONBoolean.Create(True);
    end;
    'f': begin
      if Copy(Text, Position, 5) <> 'false' then
        raise EOpcCoreError.Create(cekInvalidJson, 'Invalid JSON literal');
      Inc(Position, 5);
      Result := TJSONBoolean.Create(False);
    end;
    'n': begin
      if Copy(Text, Position, 4) <> 'null' then
        raise EOpcCoreError.Create(cekInvalidJson, 'Invalid JSON literal');
      Inc(Position, 4);
      Result := TJSONNull.Create;
    end;
    '-', '0'..'9': Result := BuildNumber;
  else
    raise EOpcCoreError.Create(cekInvalidJson, 'Invalid JSON value');
  end;
end;

function EscapeJsonString(const AValue: UTF8String): UTF8String;
var
  I: SizeInt;
  B: Byte;
begin
  RequireValidUtf8(AValue, 'JSON string');
  Result := '"';
  for I := 1 to Length(AValue) do begin
    B := Byte(Ord(AValue[I]));
    case B of
      $22: Result := Result + '\"';
      $5C: Result := Result + '\\';
      $08: Result := Result + '\b';
      $09: Result := Result + '\t';
      $0A: Result := Result + '\n';
      $0C: Result := Result + '\f';
      $0D: Result := Result + '\r';
      0..7, $0B, $0E..$1F:
        Result := Result + '\u00' + LowerCase(IntToHex(B, 2));
    else
      Result := Result + AValue[I];
    end;
  end;
  Result := Result + '"';
end;

function CompareUtf16(const ALeft, ARight: UTF8String): Integer;
var
  LeftUnits, RightUnits: TUInt16Array;
  I, Limit: SizeInt;
begin
  LeftUnits := Utf8ToUtf16Units(ALeft);
  RightUnits := Utf8ToUtf16Units(ARight);
  Limit := Length(LeftUnits);
  if Length(RightUnits) < Limit then Limit := Length(RightUnits);
  for I := 0 to Limit - 1 do
    if LeftUnits[I] <> RightUnits[I] then begin
      if LeftUnits[I] < RightUnits[I] then Exit(-1) else Exit(1);
    end;
  if Length(LeftUnits) < Length(RightUnits) then Result := -1
  else if Length(LeftUnits) > Length(RightUnits) then Result := 1
  else Result := 0;
end;

procedure SortUtf16(var AValues: array of UTF8String);
var
  I, J: SizeInt;
  Value: UTF8String;
begin
  for I := 1 to High(AValues) do begin
    Value := AValues[I];
    J := I;
    while (J > 0) and (CompareUtf16(AValues[J - 1], Value) > 0) do begin
      AValues[J] := AValues[J - 1];
      Dec(J);
    end;
    AValues[J] := Value;
  end;
end;

function JSONIntegerText(AData: TJSONData): UTF8String;
var
  Value: Int64;
  UnsignedValue: QWord;
begin
  if AData is TJSONFloatNumber then
    raise EOpcCoreError.Create(cekUnsupportedCanonicalValue, 'Canonical JSON numbers must be integers');
  if AData is TJSONQWordNumber then begin
    UnsignedValue := AData.AsQWord;
    if UnsignedValue > QWord(9007199254740991) then
      raise EOpcCoreError.Create(cekUnsupportedCanonicalValue, 'Integer is outside the I-JSON safe range');
    Exit(UTF8String(UIntToStr(UnsignedValue)));
  end;
  Value := AData.AsInt64;
  if (Value < -9007199254740991) or (Value > 9007199254740991) then
    raise EOpcCoreError.Create(cekUnsupportedCanonicalValue, 'Integer is outside the I-JSON safe range');
  Result := UTF8String(IntToStr(Value));
end;

procedure AppendCanonical(AData: TJSONData; var AResult: UTF8String; ADepth: SizeInt);
var
  I: SizeInt;
  Names: array of UTF8String;
  Name: UTF8String;
  ObjectData: TJSONObject;
  ArrayData: TJSONArray;
begin
  if ADepth > 64 then
    raise EOpcCoreError.Create(cekUnsupportedCanonicalValue, 'Canonical JSON nesting exceeds 64 levels');
  case AData.JSONType of
    jtNull: AResult := AResult + 'null';
    jtBoolean:
      if AData.AsBoolean then AResult := AResult + 'true' else AResult := AResult + 'false';
    jtNumber: AResult := AResult + JSONIntegerText(AData);
    jtString: AResult := AResult + EscapeJsonString(UTF8String(AData.AsString));
    jtArray: begin
      ArrayData := TJSONArray(AData);
      AResult := AResult + '[';
      for I := 0 to ArrayData.Count - 1 do begin
        if I > 0 then AResult := AResult + ',';
        AppendCanonical(ArrayData.Items[I], AResult, ADepth + 1);
      end;
      AResult := AResult + ']';
    end;
    jtObject: begin
      ObjectData := TJSONObject(AData);
      Names := nil;
      SetLength(Names, ObjectData.Count);
      for I := 0 to ObjectData.Count - 1 do Names[I] := UTF8String(ObjectData.Names[I]);
      SortUtf16(Names);
      for I := 1 to High(Names) do
        if Names[I - 1] = Names[I] then
          raise EOpcCoreError.Create(cekUnsupportedCanonicalValue, 'Canonical JSON has duplicate object keys');
      AResult := AResult + '{';
      for I := 0 to High(Names) do begin
        if I > 0 then AResult := AResult + ',';
        Name := Names[I];
        AResult := AResult + EscapeJsonString(Name) + ':';
        AppendCanonical(ObjectData.Elements[Name], AResult, ADepth + 1);
      end;
      AResult := AResult + '}';
    end;
  else
    raise EOpcCoreError.Create(cekUnsupportedCanonicalValue, 'Unsupported JSON value type');
  end;
end;

function CanonicalJsonUtf8(AData: TJSONData): UTF8String;
begin
  if AData = nil then
    raise EOpcCoreError.Create(cekInvalidArgument, 'JSON data is nil');
  Result := '';
  AppendCanonical(AData, Result, 0);
end;

end.
