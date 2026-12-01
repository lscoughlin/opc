{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: yaml_subset
notes:
  - this converts one YAML mapping to the OPC JSON value subset
---
}
unit Opc.Ingest.Yaml;

{$mode delphi}{$H+}

interface

uses
  Opc.Core.Json;

function ParseYamlMapping(const AText: UTF8String): IOpcJsonValue;

implementation

uses
  Classes, Math, SysUtils, Opc.Core.Errors, Opc.Core.Utf8,
  Opc.Ingest.Yaml.Native, fpjson;

type
  TNodeStack = array of POpcYamlNode;
  TYamlConverter = class
  private
    FDocument: TOpcYamlDocument;
    FAliasCount: SizeUInt;
    FValueCount: QWord;
    FExpandedScalarBytes: QWord;
    FStack: TNodeStack;
    function BytesAsUtf8(ABytes: PByte; ALength: SizeUInt): UTF8String;
    function TagOf(ANode: POpcYamlNode): UTF8String;
    function ScalarValue(ANode: POpcYamlNode; ACountValue: Boolean): TJSONData;
    function ConvertNode(ANode: POpcYamlNode; ADepth: SizeUInt): TJSONData;
    procedure CheckTag(ANode: POpcYamlNode; const AExpected: UTF8String);
    procedure PushNode(ANode: POpcYamlNode);
    procedure PopNode;
  public
    constructor Create(ADocument: TOpcYamlDocument);
    function ConvertRoot: TJSONData;
  end;

function EqualAsciiFold(const AValue, AExpected: UTF8String): Boolean;
var
  I: SizeInt;
  A, B: AnsiChar;
begin
  if Length(AValue) <> Length(AExpected) then Exit(False);
  for I := 1 to Length(AValue) do begin
    A := AValue[I];
    B := AExpected[I];
    if A in ['A'..'Z'] then Inc(A, Ord('a') - Ord('A'));
    if B in ['A'..'Z'] then Inc(B, Ord('a') - Ord('A'));
    if A <> B then Exit(False);
  end;
  Result := True;
end;

function IsNullLexeme(const AValue: UTF8String): Boolean;
begin
  Result := (AValue = '') or (AValue = '~') or EqualAsciiFold(AValue, 'null');
end;

function IsBoolLexeme(const AValue: UTF8String; out AValueBool: Boolean): Boolean;
begin
  if EqualAsciiFold(AValue, 'true') then begin
    AValueBool := True;
    Exit(True);
  end;
  if EqualAsciiFold(AValue, 'false') then begin
    AValueBool := False;
    Exit(True);
  end;
  Result := False;
end;

function DigitsValid(const AValue: UTF8String; ABase: Integer): Boolean;
var
  I: SizeInt;
  C: AnsiChar;
  HasDigit, PreviousDigit: Boolean;
begin
  HasDigit := False;
  PreviousDigit := False;
  for I := 1 to Length(AValue) do begin
    C := AValue[I];
    if C = '_' then begin
      if not PreviousDigit or (I = Length(AValue)) then Exit(False);
      PreviousDigit := False;
      Continue;
    end;
    case ABase of
      8: Result := C in ['0'..'7'];
      10: Result := C in ['0'..'9'];
      16: Result := C in ['0'..'9', 'a'..'f', 'A'..'F'];
    else
      Result := False;
    end;
    if not Result then Exit(False);
    HasDigit := True;
    PreviousDigit := True;
  end;
  Result := HasDigit and PreviousDigit;
end;

function ParseInteger(const AValue: UTF8String; out AJson: UTF8String): Boolean;
var
  S, Digits: UTF8String;
  SignValue: Int64;
  Value: QWord;
  I, Digit: SizeInt;
  Base: Integer;
begin
  Result := False;
  AJson := '';
  if AValue = '' then Exit;
  S := AValue;
  SignValue := 1;
  if S[1] = '+' then Delete(S, 1, 1)
  else if S[1] = '-' then begin
    SignValue := -1;
    Delete(S, 1, 1);
  end;
  if S = '' then Exit;
  Base := 10;
  if (Length(S) > 2) and (Copy(S, 1, 2) = '0x') then begin
    Base := 16;
    Delete(S, 1, 2);
  end else if (Length(S) > 2) and (Copy(S, 1, 2) = '0o') then begin
    Base := 8;
    Delete(S, 1, 2);
  end;
  if (Base = 10) and (Length(S) > 1) and (S[1] = '0') then Exit;
  if not DigitsValid(S, Base) then Exit;
  Digits := StringReplace(S, '_', '', [rfReplaceAll]);
  Value := 0;
  for I := 1 to Length(Digits) do begin
    case Digits[I] of
      '0'..'9': Digit := Ord(Digits[I]) - Ord('0');
      'a'..'f': Digit := Ord(Digits[I]) - Ord('a') + 10;
      'A'..'F': Digit := Ord(Digits[I]) - Ord('A') + 10;
    else Exit;
    end;
    if Value > (High(QWord) - QWord(Digit)) div QWord(Base) then Exit;
    Value := Value * QWord(Base) + QWord(Digit);
  end;
  if SignValue < 0 then begin
    if Value > QWord(9007199254740991) then Exit;
    AJson := IntToStr(-Int64(Value));
  end else begin
    if Value > QWord(9007199254740991) then Exit;
    AJson := UIntToStr(Value);
  end;
  Result := True;
end;

function FloatLexeme(const AValue: UTF8String): Boolean;
var
  S, Digits: UTF8String;
  I, DigitsBefore, DigitsAfter, ExponentDigits: SizeInt;
  HasDot, HasExponent: Boolean;
begin
  Result := False;
  if AValue = '' then Exit;
  S := AValue;
  I := 1;
  if S[I] in ['+', '-'] then Inc(I);
  if I > Length(S) then Exit;
  DigitsBefore := 0;
  while (I <= Length(S)) and (S[I] in ['0'..'9', '_']) do begin
    if S[I] <> '_' then Inc(DigitsBefore);
    Inc(I);
  end;
  HasDot := (I <= Length(S)) and (S[I] = '.');
  DigitsAfter := 0;
  if HasDot then begin
    Inc(I);
    while (I <= Length(S)) and (S[I] in ['0'..'9', '_']) do begin
      if S[I] <> '_' then Inc(DigitsAfter);
      Inc(I);
    end;
  end;
  HasExponent := (I <= Length(S)) and (S[I] in ['e', 'E']);
  ExponentDigits := 0;
  if HasExponent then begin
    Inc(I);
    if (I <= Length(S)) and (S[I] in ['+', '-']) then Inc(I);
    while (I <= Length(S)) and (S[I] in ['0'..'9', '_']) do begin
      if S[I] <> '_' then Inc(ExponentDigits);
      Inc(I);
    end;
    if ExponentDigits = 0 then Exit;
  end;
  Digits := S;
  Digits := StringReplace(Digits, '.', '', [rfReplaceAll]);
  Digits := StringReplace(Digits, 'e', '', [rfReplaceAll, rfIgnoreCase]);
  Digits := StringReplace(Digits, '+', '', [rfReplaceAll]);
  Digits := StringReplace(Digits, '-', '', [rfReplaceAll]);
  Result := (I > Length(S)) and (DigitsBefore + DigitsAfter > 0) and
    (HasDot or HasExponent) and DigitsValid(Digits, 10);
end;

function FloatAsJson(const AValue: UTF8String; out AJson: UTF8String): Boolean;
var
  S: UTF8String;
  Settings: TFormatSettings;
  Number: Extended;
begin
  Result := False;
  AJson := '';
  if not FloatLexeme(AValue) then Exit;
  S := StringReplace(AValue, '_', '', [rfReplaceAll]);
  if (S <> '') and (S[1] = '+') then Delete(S, 1, 1);
  if (S <> '') and (S[1] = '.') then Insert('0', S, 1)
  else if (Length(S) > 1) and (S[1] = '-') and (S[2] = '.') then Insert('0', S, 2);
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  if not TryStrToFloat(string(S), Number, Settings) or IsNan(Number) or IsInfinite(Number) then Exit;
  if (Pos('.', S) > 0) or (Pos('e', S) > 0) or (Pos('E', S) > 0) then begin
    if (Pos('.', S) > 0) and ((S[Length(S)] = '.') or
       ((Pos('e', S) > 0) and (S[Pos('e', S) - 1] = '.')) or
       ((Pos('E', S) > 0) and (S[Pos('E', S) - 1] = '.'))) then
      Insert('0', S, Pos('.', S) + 1);
    AJson := S;
  end else
    Exit;
  Result := True;
end;

constructor TYamlConverter.Create(ADocument: TOpcYamlDocument);
begin
  inherited Create;
  FDocument := ADocument;
  FAliasCount := opc_yaml_document_alias_count(ADocument);
  if FAliasCount > 64 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'YAML alias limit exceeded');
  FValueCount := 0;
  FExpandedScalarBytes := 0;
end;

function TYamlConverter.BytesAsUtf8(ABytes: PByte; ALength: SizeUInt): UTF8String;
begin
  SetLength(Result, ALength);
  if ALength > 0 then Move(ABytes^, PAnsiChar(Result)^, ALength);
  RequireValidUtf8(Result, 'YAML scalar');
end;

function TYamlConverter.TagOf(ANode: POpcYamlNode): UTF8String;
var
  LengthValue: SizeUInt;
  Bytes: PByte;
begin
  Bytes := opc_yaml_node_tag(ANode, LengthValue);
  Result := BytesAsUtf8(Bytes, LengthValue);
end;

procedure TYamlConverter.CheckTag(ANode: POpcYamlNode; const AExpected: UTF8String);
var
  TagValue, ExpectedTag: UTF8String;
begin
  TagValue := TagOf(ANode);
  ExpectedTag := 'tag:yaml.org,2002:' + AExpected;
  if (TagValue <> '') and (TagValue <> ExpectedTag) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'YAML tag does not match its value type');
end;

function TYamlConverter.ScalarValue(ANode: POpcYamlNode;
  ACountValue: Boolean): TJSONData;
var
  LengthValue: SizeUInt;
  Bytes: PByte;
  Value, TagValue, NumberJson: UTF8String;
  IsPlain, IsQuoted, BooleanValue, IsNumber: Boolean;
  JsonNumber: TJSONData;
begin
  Bytes := opc_yaml_scalar_value(ANode, LengthValue);
  Value := BytesAsUtf8(Bytes, LengthValue);
  TagValue := TagOf(ANode);
  IsPlain := (opc_yaml_scalar_plain_implicit(ANode) <> 0) and (TagValue = '');
  IsQuoted := (opc_yaml_scalar_quoted_implicit(ANode) <> 0) and (TagValue = '');
  if ACountValue then begin
    Inc(FValueCount);
    if FValueCount > 100000 then
      raise EOpcCoreError.Create(cekInvalidArgument, 'YAML expanded value limit exceeded');
    if QWord(Length(Value)) > High(QWord) - FExpandedScalarBytes then
      raise EOpcCoreError.Create(cekArithmeticOverflow,
        'YAML expanded scalar byte count overflowed');
    Inc(FExpandedScalarBytes, QWord(Length(Value)));
    if FExpandedScalarBytes > 8 * 1024 * 1024 then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'YAML expanded scalar byte limit exceeded');
  end;
  if (TagValue <> '') and (TagValue <> 'tag:yaml.org,2002:str') and
     (TagValue <> 'tag:yaml.org,2002:null') and
     (TagValue <> 'tag:yaml.org,2002:bool') and
     (TagValue <> 'tag:yaml.org,2002:int') and
     (TagValue <> 'tag:yaml.org,2002:float') then
    raise EOpcCoreError.Create(cekInvalidArgument, 'YAML tag is not supported');
  if (TagValue = '') and (not IsPlain) and (not IsQuoted) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'YAML scalar has no supported implicit type');
  if IsPlain and ((EqualAsciiFold(Value, '.nan')) or
     (EqualAsciiFold(Value, '.inf')) or (EqualAsciiFold(Value, '+.inf')) or
     (EqualAsciiFold(Value, '-.inf'))) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Non-finite YAML numbers are not supported');
  if (TagValue = 'tag:yaml.org,2002:str') or IsQuoted or
     ((TagValue = '') and not IsPlain) then Exit(TJSONString.Create(Value));
  if (TagValue = 'tag:yaml.org,2002:null') or
     ((TagValue = '') and IsPlain and IsNullLexeme(Value)) then begin
    if (TagValue <> '') and not IsNullLexeme(Value) then
      raise EOpcCoreError.Create(cekInvalidArgument, 'Explicit YAML null tag has a non-null value');
    Exit(TJSONNull.Create);
  end;
  if (TagValue = 'tag:yaml.org,2002:bool') or
     ((TagValue = '') and IsPlain and IsBoolLexeme(Value, BooleanValue)) then begin
    if not IsBoolLexeme(Value, BooleanValue) then
      raise EOpcCoreError.Create(cekInvalidArgument, 'Explicit YAML Boolean tag has an invalid value');
    Exit(TJSONBoolean.Create(BooleanValue));
  end;
  if (TagValue = 'tag:yaml.org,2002:int') or
     ((TagValue = '') and IsPlain and ParseInteger(Value, NumberJson)) then begin
    if not ParseInteger(Value, NumberJson) then
      raise EOpcCoreError.Create(cekInvalidArgument, 'Explicit YAML integer tag has an invalid value');
    JsonNumber := ParseOpcJson(NumberJson).CloneData;
    Exit(JsonNumber);
  end;
  IsNumber := FloatAsJson(Value, NumberJson);
  if (TagValue = 'tag:yaml.org,2002:float') or
     ((TagValue = '') and IsPlain and IsNumber) then begin
    if not IsNumber then begin
      if EqualAsciiFold(Value, '.nan') or EqualAsciiFold(Value, '.inf') or
         EqualAsciiFold(Value, '+.inf') or EqualAsciiFold(Value, '-.inf') then
        raise EOpcCoreError.Create(cekInvalidArgument, 'Non-finite YAML numbers are not supported');
      raise EOpcCoreError.Create(cekInvalidArgument, 'Explicit YAML float tag has an invalid value');
    end;
    JsonNumber := ParseOpcJson(NumberJson).CloneData;
    Exit(JsonNumber);
  end;
  if TagValue <> '' then
    raise EOpcCoreError.Create(cekInvalidArgument, 'YAML tag does not match its value');
  Result := TJSONString.Create(Value);
end;

procedure TYamlConverter.PushNode(ANode: POpcYamlNode);
var
  I: SizeInt;
begin
  for I := 0 to High(FStack) do
    if FStack[I] = ANode then
      raise EOpcCoreError.Create(cekInvalidArgument, 'YAML aliases contain a cycle');
  SetLength(FStack, Length(FStack) + 1);
  FStack[High(FStack)] := ANode;
end;

procedure TYamlConverter.PopNode;
begin
  if Length(FStack) > 0 then SetLength(FStack, Length(FStack) - 1);
end;

function TYamlConverter.ConvertNode(ANode: POpcYamlNode; ADepth: SizeUInt): TJSONData;
var
  Kind: LongInt;
  Count, I: SizeUInt;
  Child: POpcYamlNode;
  ArrayValue: TJSONArray;
  ObjectValue: TJSONObject;
  KeyData, ValueData: TJSONData;
  KeyText: UTF8String;
  SeenKeys: TStringList;
begin
  Kind := opc_yaml_node_kind(ANode);
  if Kind = opcYamlScalar then Exit(ScalarValue(ANode, True));
  if (Kind <> opcYamlSequence) and (Kind <> opcYamlMapping) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'YAML node type is not supported');
  if ADepth >= 64 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'YAML collection depth limit exceeded');
  Inc(FValueCount);
  if FValueCount > 100000 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'YAML expanded value limit exceeded');
  if Kind = opcYamlSequence then CheckTag(ANode, 'seq')
  else CheckTag(ANode, 'map');
  PushNode(ANode);
  try
    if Kind = opcYamlSequence then begin
      ArrayValue := TJSONArray.Create;
      try
        Count := opc_yaml_sequence_count(ANode);
        if Count > 0 then
          for I := 0 to Count - 1 do begin
            Child := opc_yaml_sequence_item(ANode, I);
            ArrayValue.Add(ConvertNode(Child, ADepth + 1));
          end;
        Result := ArrayValue;
      except
        ArrayValue.Free;
        raise;
      end;
    end else begin
      ObjectValue := TJSONObject.Create;
      SeenKeys := TStringList.Create;
      try
        try
          SeenKeys.CaseSensitive := True;
          Count := opc_yaml_mapping_count(ANode);
          if Count > 0 then for I := 0 to Count - 1 do begin
            Child := opc_yaml_mapping_key(ANode, I);
            if opc_yaml_node_kind(Child) <> opcYamlScalar then
              raise EOpcCoreError.Create(cekInvalidArgument,
                'YAML mapping keys must be scalar strings; node kind ' +
                IntToStr(opc_yaml_node_kind(Child)));
            KeyData := ScalarValue(Child, False);
            try
              if KeyData.JSONType <> jtString then
                raise EOpcCoreError.Create(cekInvalidArgument,
                  'YAML mapping key is not a string: ' + string(KeyData.AsJSON));
              KeyText := UTF8String(KeyData.AsString);
            finally
              KeyData.Free;
            end;
            if SeenKeys.IndexOf(string(KeyText)) >= 0 then
              raise EOpcCoreError.Create(cekInvalidArgument, 'YAML mapping has a duplicate key');
            SeenKeys.Add(string(KeyText));
            ValueData := ConvertNode(opc_yaml_mapping_value(ANode, I), ADepth + 1);
            ObjectValue.Add(string(KeyText), ValueData);
          end;
          Result := ObjectValue;
        except
          ObjectValue.Free;
          raise;
        end;
      finally
        SeenKeys.Free;
      end;
    end;
  finally
    PopNode;
  end;
end;

function TYamlConverter.ConvertRoot: TJSONData;
begin
  Result := ConvertNode(opc_yaml_document_root(FDocument), 0);
  if Result.JSONType <> jtObject then begin
    Result.Free;
    raise EOpcCoreError.Create(cekInvalidArgument, 'YAML root value must be a mapping');
  end;
end;

function ParseYamlMapping(const AText: UTF8String): IOpcJsonValue;
var
  Document: TOpcYamlDocument;
  Status: LongInt;
  ErrorLine, ErrorColumn: SizeUInt;
  ErrorText: array[0..255] of AnsiChar;
  Converter: TYamlConverter;
  Data: TJSONData;
  Source: UTF8String;
begin
  RequireValidUtf8(AText, 'YAML input');
  Source := AText;
  FillChar(ErrorText, SizeOf(ErrorText), 0);
  Document := nil;
  if opc_yaml_parse(PByte(PAnsiChar(Source)), Length(Source), Document,
    Status, ErrorLine, ErrorColumn, @ErrorText[0], SizeOf(ErrorText)) = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      Format('Invalid YAML at %d:%d: %s', [ErrorLine, ErrorColumn, string(ErrorText)]));
  try
    Converter := TYamlConverter.Create(Document);
    try
      Data := Converter.ConvertRoot;
    finally
      Converter.Free;
    end;
  finally
    opc_yaml_document_free(Document);
  end;
  Result := OpcJsonValueFromOwned(Data);
end;

end.
