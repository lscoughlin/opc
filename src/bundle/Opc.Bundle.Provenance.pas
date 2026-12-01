{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: bundle_provenance
notes:
  - this validates and encodes provenance records
---
}
unit Opc.Bundle.Provenance;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses SysUtils, Opc.Core.Types;

type
  TBundleProvenanceSource = record
    Name, SourceID, SourceSha256, Revision, MediaType: UTF8String;
    ByteLength: QWord;
    CanonicalUri, License: TOpcOptionalString;
  end;
  TBundleProvenanceSourceArray = array of TBundleProvenanceSource;
  TBundleProvenanceData = record
    SchemaVersion, IdentityPolicy: UTF8String;
    Sources: TBundleProvenanceSourceArray;
  end;

function ParseBundleProvenance(const AText: UTF8String): TBundleProvenanceData;
procedure ValidateBundleProvenance(const AData: TBundleProvenanceData);
function SerializeBundleProvenance(const AData: TBundleProvenanceData): UTF8String;

implementation

uses fpjson, Opc.Core.Json, Opc.Core.Errors, Opc.Core.Paths;

procedure Bad(const AMessage: string);
begin
  raise EOpcServiceError.Create(secBundleCorrupt, AMessage);
end;

function GetField(AData: TJSONData; const AName: string): TJSONData;
begin
  if (AData = nil) or (AData.JSONType <> jtObject) then Bad('Expected provenance object');
  Result := TJSONObject(AData).Find(AName);
  if Result = nil then Bad('Missing provenance field: ' + AName);
end;

procedure CheckKeys(AData: TJSONObject; const AAllowed: array of string);
var I, J: Integer; Found: Boolean;
begin
  for I := 0 to AData.Count - 1 do begin
    Found := False;
    for J := Low(AAllowed) to High(AAllowed) do
      if AData.Names[I] = AAllowed[J] then Found := True;
    if not Found then Bad('Unknown provenance field: ' + AData.Names[I]);
  end;
end;

function GetString(AData: TJSONData; const AName: string): UTF8String;
var V: TJSONData;
begin
  V := GetField(AData, AName);
  if V.JSONType <> jtString then Bad('Invalid provenance string: ' + AName);
  Result := UTF8String(V.AsString);
end;

function GetNumber(AData: TJSONData; const AName: string): QWord;
var V: TJSONData;
begin
  V := GetField(AData, AName);
  if (V.JSONType <> jtNumber) or (V is TJSONFloatNumber) or (V.AsInt64 < 0) or
     (V.AsInt64 > 9007199254740991) or (V.AsFloat <> V.AsInt64) then Bad('Invalid provenance integer: ' + AName);
  Result := QWord(V.AsInt64);
end;

function GetOptional(AData: TJSONData; const AName: string): TOpcOptionalString;
var V: TJSONData;
begin
  V := GetField(AData, AName);
  if V.JSONType = jtNull then Exit(TOpcOptionalString.None);
  if V.JSONType <> jtString then Bad('Invalid nullable provenance string: ' + AName);
  Result := TOpcOptionalString.Some(UTF8String(V.AsString));
end;

function IsDigest(const S: UTF8String): Boolean;
var I: Integer;
begin
  Result := Length(S) = 64;
  for I := 1 to Length(S) do
    if not (S[I] in ['0'..'9','a'..'f']) then Exit(False);
end;

procedure ValidateBundleProvenance(const AData: TBundleProvenanceData);
var I, J: Integer; S: TBundleProvenanceSource;
begin
  if AData.SchemaVersion <> 'opc.provenance/1' then Bad('Unsupported provenance schema version');
  if AData.IdentityPolicy <> 'opc.source/1' then Bad('Unsupported provenance identity policy');
  for I := 0 to High(AData.Sources) do begin
    S := AData.Sources[I];
    try RequireCanonicalDocumentName(S.Name);
    except on E:Exception do Bad('Invalid provenance name: '+E.Message) end;
    if not IsDigest(S.SourceID) or not IsDigest(S.SourceSha256) then Bad('Invalid provenance digest');
    if S.MediaType = '' then Bad('Empty provenance media type');
    if S.ByteLength > 9007199254740991 then Bad('Provenance byte length exceeds the safe JSON range');
    if S.CanonicalUri.HasValue and (S.CanonicalUri.Value = '') then Bad('Invalid canonical URI');
    for J := 0 to I - 1 do
      if AData.Sources[J].Name = S.Name then Bad('Duplicate provenance source name');
  end;
end;

function ParseBundleProvenance(const AText: UTF8String): TBundleProvenanceData;
var V: IOpcJsonValue; R, S: TJSONObject; A: TJSONArray; I: Integer;
begin
  try
    V := ParseOpcJson(AText);
    if not V.IsObject then Bad('Provenance root must be an object');
    R := TJSONObject(V.CloneData);
    try
      CheckKeys(R, ['schema_version','identity_policy','sources']);
      Result.SchemaVersion := GetString(R, 'schema_version');
      Result.IdentityPolicy := GetString(R, 'identity_policy');
      if GetField(R, 'sources').JSONType <> jtArray then Bad('Invalid provenance sources array');
      A := TJSONArray(GetField(R, 'sources')); SetLength(Result.Sources, A.Count);
      for I := 0 to A.Count - 1 do begin
        if A[I].JSONType <> jtObject then Bad('Invalid provenance source record');
        S := TJSONObject(A[I]);
        CheckKeys(S, ['name','source_id','source_sha256','revision','media_type','byte_length','canonical_uri','license']);
        Result.Sources[I].Name := GetString(S, 'name');
        Result.Sources[I].SourceID := GetString(S, 'source_id');
        Result.Sources[I].SourceSha256 := GetString(S, 'source_sha256');
        Result.Sources[I].Revision := GetString(S, 'revision');
        Result.Sources[I].MediaType := GetString(S, 'media_type');
        Result.Sources[I].ByteLength := GetNumber(S, 'byte_length');
        Result.Sources[I].CanonicalUri := GetOptional(S, 'canonical_uri');
        Result.Sources[I].License := GetOptional(S, 'license');
      end;
    finally R.Free end;
    ValidateBundleProvenance(Result);
  except
    on E: EOpcServiceError do raise;
    on E: Exception do Bad('Invalid provenance JSON: ' + E.Message);
  end;
end;

function SerializeBundleProvenance(const AData: TBundleProvenanceData): UTF8String;
var R, S: TJSONObject; A: TJSONArray; I: Integer;
begin
  ValidateBundleProvenance(AData);
  R := TJSONObject.Create;
  try
    R.Add('schema_version', AData.SchemaVersion); R.Add('identity_policy', AData.IdentityPolicy);
    A := TJSONArray.Create;
    for I := 0 to High(AData.Sources) do begin
      S := TJSONObject.Create;
      S.Add('name', AData.Sources[I].Name); S.Add('source_id', AData.Sources[I].SourceID);
      S.Add('source_sha256', AData.Sources[I].SourceSha256); S.Add('revision', AData.Sources[I].Revision);
      S.Add('media_type', AData.Sources[I].MediaType); S.Add('byte_length', Int64(AData.Sources[I].ByteLength));
      if AData.Sources[I].CanonicalUri.HasValue then S.Add('canonical_uri', AData.Sources[I].CanonicalUri.Value) else S.Add('canonical_uri', TJSONNull.Create);
      if AData.Sources[I].License.HasValue then S.Add('license', AData.Sources[I].License.Value) else S.Add('license', TJSONNull.Create);
      A.Add(S);
    end;
    R.Add('sources', A);
    Result := UTF8String(R.AsJSON);
  finally R.Free end;
end;

end.
