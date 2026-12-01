{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: service_result_json
notes:
  - this converts service records to tool result objects
---
}
unit Opc.Core.ResultJson;
{$mode delphi}{$H+}
interface
uses fpjson, Opc.Core.Types, Opc.Core.Errors;
function SearchValue(const AValue: TSearchResult): TJSONObject;
function ChunkValue(const AValue: TSearchHit): TJSONObject;
function DocumentValue(const AValue: TDocumentResult): TJSONObject;
function FrontMatterValue(const AValue: TFrontMatterResult): TJSONObject;
function IndexesValue(const AValue: TIndexSummaryArray): TJSONObject;
function ErrorValue(AError: EOpcServiceError): TJSONObject;
implementation
uses SysUtils, Opc.Core.Json;

function OptionalText(const V: TOpcOptionalString): TJSONData;
begin
  if V.HasValue then Result := TJSONString.Create(V.Value)
  else Result := TJSONNull.Create;
end;
function OptionalInt(const V: TOpcOptionalInt64): TJSONData;
begin
  if V.HasValue then Result := TJSONInt64Number.Create(V.Value)
  else Result := TJSONNull.Create;
end;
function Strings(const V: TOpcStringArray): TJSONArray;
var I: SizeInt;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(V) do Result.Add(V[I]);
end;
function FrontMatterJson(const V: IOpcJsonValue; Status: TOpcFrontMatterStatus): TJSONData;
begin
  if V <> nil then Result := V.CloneData
  else if Status = fmsAbsent then Result := TJSONObject.Create
  else Result := TJSONNull.Create;
end;
function StatusName(V: TOpcFrontMatterStatus): UTF8String;
begin
  case V of
    fmsPresent: Result := 'present';
    fmsAbsent: Result := 'absent';
    fmsInvalid: Result := 'invalid';
  end;
end;
function ReferenceValues(const V: TDocumentReferenceArray): TJSONArray;
var I: SizeInt; O: TJSONObject; Kind: UTF8String;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(V) do begin
    case V[I].Kind of
      drkMarkdownLink: Kind := 'markdown_link';
      drkRelatedDoc: Kind := 'related_doc';
      drkRootDefault: Kind := 'root_default';
    end;
    O := TJSONObject.Create;
    Result.Add(O);
    O.Add('kind', Kind);
    O.Add('name', V[I].Name);
    O.Add('label', OptionalText(V[I].LabelText));
    O.Add('anchor', OptionalText(V[I].Anchor));
    O.Add('available', V[I].Available);
    O.Add('external_uri', OptionalText(V[I].ExternalUri));
  end;
end;
function ChunkValue(const AValue: TSearchHit): TJSONObject;
begin
  Result := TJSONObject.Create;
  with AValue do begin
    Result.Add('index', IndexName);
    Result.Add('bundle_digest', BundleDigest);
    Result.Add('chunk_id', OptionalText(ChunkID));
    Result.Add('source_id', SourceID);
    Result.Add('name', Name);
    Result.Add('text', Text);
    Result.Add('heading_path', Strings(HeadingPath));
    Result.Add('line_start', OptionalInt(LineStart));
    Result.Add('line_end', OptionalInt(LineEnd));
    Result.Add('canonical_uri', OptionalText(CanonicalUri));
    Result.Add('references', ReferenceValues(AValue.References));
  end;
end;
function SearchValue(const AValue: TSearchResult): TJSONObject;
const Modes: array[TOpcEffectiveMode] of string = ('text','vector','hybrid','navigation');
  Scores: array[TOpcScoreKind] of string = ('text','vector','rrf','navigation');
var Hits, Warnings: TJSONArray; O: TJSONObject; I: SizeInt;
begin
  Result := TJSONObject.Create;
  Result.Add('index', AValue.IndexName);
  Result.Add('bundle_digest', AValue.BundleDigest);
  Result.Add('effective_mode', Modes[AValue.EffectiveMode]);
  Hits := TJSONArray.Create;
  Result.Add('hits', Hits);
  for I := 0 to High(AValue.Hits) do begin
    O := ChunkValue(AValue.Hits[I]);
    Hits.Add(O);
    with AValue.Hits[I] do begin
      O.Add('truncated', Truncated);
      O.Add('front_matter_status', StatusName(FrontMatterStatus));
      O.Add('front_matter', FrontMatterJson(AValue.Hits[I].FrontMatter, FrontMatterStatus));
      if HasScore then O.Add('score', Score) else O.Add('score', TJSONNull.Create);
      O.Add('score_kind', Scores[ScoreKind]);
    end;
  end;
  Warnings := TJSONArray.Create;
  Result.Add('warnings', Warnings);
  for I := 0 to High(AValue.Warnings) do
    Warnings.Add(TJSONObject.Create(['code', AValue.Warnings[I].Code,
      'message', AValue.Warnings[I].Message]));
end;
function DocumentValue(const AValue: TDocumentResult): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('index', AValue.IndexName);
  Result.Add('bundle_digest', AValue.BundleDigest);
  with AValue.Document do begin
    Result.Add('name', Name);
    Result.Add('text', Text);
    Result.Add('front_matter_status', StatusName(FrontMatterStatus));
    Result.Add('front_matter', FrontMatterJson(AValue.Document.FrontMatter, FrontMatterStatus));
    Result.Add('references', ReferenceValues(AValue.Document.References));
    Result.Add('source_id', SourceID);
    Result.Add('canonical_uri', OptionalText(CanonicalUri));
  end;
end;
function FrontMatterValue(const AValue: TFrontMatterResult): TJSONObject;
begin
  if AValue.Status = fmsInvalid then
    raise EOpcServiceError.Create(secFrontMatterInvalid, 'The front matter is invalid.',
      'invalid', AValue.Diagnostic.Value);
  Result := TJSONObject.Create;
  Result.Add('index', AValue.IndexName);
  Result.Add('bundle_digest', AValue.BundleDigest);
  Result.Add('name', AValue.Name);
  Result.Add('status', StatusName(AValue.Status));
  Result.Add('front_matter', FrontMatterJson(AValue.Value, AValue.Status));
end;
function IndexesValue(const AValue: TIndexSummaryArray): TJSONObject;
var A: TJSONArray; O: TJSONObject; I: SizeInt;
begin
  Result := TJSONObject.Create;
  A := TJSONArray.Create;
  Result.Add('indexes', A);
  for I := 0 to High(AValue) do begin
    O := TJSONObject.Create;
    A.Add(O);
    with AValue[I] do begin
      O.Add('index', Name);
      O.Add('description', OptionalText(Description));
      O.Add('revision', CorpusRevision);
      O.Add('bundle_digest', BundleDigest);
      O.Add('document_count', PackagedDocumentCount);
      O.Add('chunk_count', ChunkCount);
      O.Add('available_modes', Strings(AvailableModes));
    end;
  end;
end;
function ErrorValue(AError: EOpcServiceError): TJSONObject;
var Details: TJSONObject;
begin
  Result := TJSONObject.Create(['code', OpcServiceErrorCodeName(AError.Code),
    'message', AError.Message]);
  if AError.HasStatus or AError.HasDiagnostic then begin
    Details := TJSONObject.Create;
    Result.Add('details', Details);
    if AError.HasStatus then Details.Add('status', AError.Status);
    if AError.HasDiagnostic then Details.Add('diagnostic', AError.Diagnostic);
  end;
end;
end.
