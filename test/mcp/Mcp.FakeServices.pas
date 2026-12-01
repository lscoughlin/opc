{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: mcp_test_services
notes:
  - these services turn protocol fixtures into typed service records
---
}
unit Mcp.FakeServices;
{$mode delphi}{$H+}{$interfaces com}
interface
uses Classes, SysUtils, fpjson, Opc.Core.Types, Opc.Core.Interfaces, Opc.Core.Cancellation;
type
  TMcpFixtureServices = class(TInterfacedObject, IRetrievalService, IDocumentService)
  private
    FTranscript: TJSONObject;
    function Output(const Tool, Name: string): TJSONObject;
  public
    CallCount: Integer;
    ReturnEmptySearch, InvalidOutput, WaitForCancellation: Boolean;
    LargeText: UTF8String;
    IgnoreCancellationMilliseconds: QWord;
    constructor Create(const FileName: string);
    destructor Destroy; override;
    function Search(const Request: TSearchRequest; const Auth: IAuthorizationContext;
      const Cancellation: IOpcCancellationToken): TSearchResult;
    function ListIndexes(const Auth: IAuthorizationContext;
      const Cancellation: IOpcCancellationToken): TIndexSummaryArray;
    function GetChunk(const Index, Digest, ID: UTF8String; const Auth: IAuthorizationContext;
      const Cancellation: IOpcCancellationToken): TSearchHit;
    function FetchDocument(const Index, Name: UTF8String; const Digest: TOpcOptionalString;
      const Auth: IAuthorizationContext; const Cancellation: IOpcCancellationToken): TDocumentResult;
    function FetchRootDocument(const Index: UTF8String; const Digest: TOpcOptionalString;
      const Auth: IAuthorizationContext; const Cancellation: IOpcCancellationToken): TDocumentResult;
    function FrontMatter(const Index, Name: UTF8String; const Digest: TOpcOptionalString;
      const Auth: IAuthorizationContext; const Cancellation: IOpcCancellationToken): TFrontMatterResult;
  end;
function LoadTestJson(const Path: string): TJSONData;
var FixtureServicesDestroyed: LongInt = 0;
implementation
uses Opc.Core.Json, Opc.Core.Errors;
function LoadTestJson(const Path: string): TJSONData;
var S: TStringList; J: IOpcJsonValue;
begin
  S := TStringList.Create;
  try S.LoadFromFile(Path); J := ParseOpcJson(S.Text); Result := J.CloneData;
  finally S.Free; end;
end;
function Optional(V: TJSONData): TOpcOptionalString;
begin
  if (V = nil) or (V.JSONType = jtNull) then Result := TOpcOptionalString.None
  else Result := TOpcOptionalString.Some(V.AsString);
end;
function OptionalNumber(V: TJSONData): TOpcOptionalInt64;
begin
  if (V = nil) or (V.JSONType = jtNull) then Result := TOpcOptionalInt64.None
  else Result := TOpcOptionalInt64.Some(V.AsInt64);
end;
function Strings(V: TJSONData): TOpcStringArray;
var I: SizeInt;
begin
  Result := nil; if V = nil then Exit;
  SetLength(Result,V.Count);
  for I := 0 to V.Count - 1 do Result[I] := V.Items[I].AsString;
end;
function Status(const S: string): TOpcFrontMatterStatus;
begin
  if S = 'present' then Result := fmsPresent
  else if S = 'invalid' then Result := fmsInvalid else Result := fmsAbsent;
end;
function Refs(V: TJSONData): TDocumentReferenceArray;
var I: SizeInt; O: TJSONObject; K: string;
begin
  Result := nil; if V = nil then Exit;
  SetLength(Result,V.Count);
  for I := 0 to V.Count - 1 do begin
    O := TJSONObject(V.Items[I]); K := O.Get('kind','');
    if K = 'related_doc' then Result[I].Kind := drkRelatedDoc
    else if K = 'root_default' then Result[I].Kind := drkRootDefault
    else Result[I].Kind := drkMarkdownLink;
    Result[I].Name := O.Get('name',''); Result[I].LabelText := Optional(O.Find('label'));
    Result[I].Anchor := Optional(O.Find('anchor')); Result[I].ExternalUri := Optional(O.Find('external_uri'));
    Result[I].Available := O.Get('available',False);
  end;
end;
function Hit(O: TJSONObject): TSearchHit;
begin
  Result := Default(TSearchHit);
  Result.IndexName := O.Get('index',''); Result.BundleDigest := O.Get('bundle_digest','');
  Result.ChunkID := Optional(O.Find('chunk_id')); Result.SourceID := O.Get('source_id','');
  Result.Name := O.Get('name',''); Result.Text := O.Get('text','');
  Result.HeadingPath := Strings(O.Find('heading_path'));
  Result.LineStart := OptionalNumber(O.Find('line_start')); Result.LineEnd := OptionalNumber(O.Find('line_end'));
  Result.CanonicalUri := Optional(O.Find('canonical_uri')); Result.References := Refs(O.Find('references'));
  Result.FrontMatterStatus := Status(O.Get('front_matter_status','absent'));
  if O.Find('front_matter') <> nil then Result.FrontMatter := OpcJsonValueCopyOf(O.Find('front_matter'));
  Result.Truncated := O.Get('truncated',False);
  Result.HasScore := (O.Find('score') <> nil) and (O.Find('score').JSONType <> jtNull);
  if Result.HasScore then Result.Score := O.Find('score').AsFloat;
  Result.ScoreKind := skRrf;
end;
function Doc(O: TJSONObject): TDocumentResult;
begin
  Result := Default(TDocumentResult);
  Result.IndexName := O.Get('index',''); Result.BundleDigest := O.Get('bundle_digest','');
  Result.Document.Name := O.Get('name',''); Result.Document.SourceID := O.Get('source_id','');
  Result.Document.Text := O.Get('text',''); Result.Document.ByteCount := Length(Result.Document.Text);
  Result.Document.CanonicalUri := Optional(O.Find('canonical_uri'));
  Result.Document.FrontMatterStatus := Status(O.Get('front_matter_status',''));
  Result.Document.FrontMatter := OpcJsonValueCopyOf(O.Find('front_matter'));
  Result.Document.References := Refs(O.Find('references'));
end;
constructor TMcpFixtureServices.Create(const FileName: string);
begin inherited Create; FTranscript := TJSONObject(LoadTestJson(FileName)); end;
destructor TMcpFixtureServices.Destroy;
begin FTranscript.Free; InterlockedIncrement(FixtureServicesDestroyed); inherited Destroy; end;
function TMcpFixtureServices.Output(const Tool, Name: string): TJSONObject;
var Frames: TJSONArray; I: SizeInt; F, R, P, A: TJSONObject;
begin
  Frames := TJSONArray(FTranscript.Find('frames'));
  for I := 0 to Frames.Count - 1 do begin
    F := TJSONObject(Frames.Items[I]); R := TJSONObject(F.Find('request'));
    if R.Get('method','') <> 'tools/call' then Continue;
    P := TJSONObject(R.Find('params'));
    A := TJSONObject(P.Find('arguments'));
    if (P.Get('name','') = Tool) and ((Name = '') or (A.Get('name','') = Name)) then
      Exit(TJSONObject(TJSONObject(F.Find('response')).FindPath('result.structuredContent')));
  end;
  raise Exception.Create('Missing typed service fixture');
end;
function TMcpFixtureServices.Search(const Request: TSearchRequest; const Auth: IAuthorizationContext;
  const Cancellation: IOpcCancellationToken): TSearchResult;
var O: TJSONObject; A: TJSONData; I: SizeInt;
begin
  InterlockedIncrement(CallCount);
  if IgnoreCancellationMilliseconds>0 then Sleep(IgnoreCancellationMilliseconds);
  while WaitForCancellation do begin Cancellation.ThrowIfCancelled; Sleep(1); end;
  O := Output('search',''); Result := Default(TSearchResult);
  Result.IndexName := O.Get('index',''); Result.BundleDigest := O.Get('bundle_digest','');
  Result.EffectiveMode := emHybrid;
  if ReturnEmptySearch then Exit;
  A := O.Find('hits'); SetLength(Result.Hits,A.Count);
  for I := 0 to A.Count - 1 do Result.Hits[I] := Hit(TJSONObject(A.Items[I]));
  if InvalidOutput then Result.BundleDigest := 'invalid';
end;
function TMcpFixtureServices.ListIndexes(const Auth: IAuthorizationContext;
  const Cancellation: IOpcCancellationToken): TIndexSummaryArray;
var O: TJSONObject;
begin
  InterlockedIncrement(CallCount);
  O := TJSONObject(Output('list_indexes','').Find('indexes').Items[0]);
  Result := nil; SetLength(Result,1);
  Result[0].Name := O.Get('index',''); Result[0].Description := Optional(O.Find('description'));
  Result[0].CorpusRevision := O.Get('revision',''); Result[0].BundleDigest := O.Get('bundle_digest','');
  Result[0].PackagedDocumentCount := O.Get('document_count',0); Result[0].ChunkCount := O.Get('chunk_count',0);
  Result[0].AvailableModes := Strings(O.Find('available_modes'));
end;
function TMcpFixtureServices.GetChunk(const Index, Digest, ID: UTF8String;
  const Auth: IAuthorizationContext; const Cancellation: IOpcCancellationToken): TSearchHit;
begin InterlockedIncrement(CallCount); Result := Hit(Output('get_chunk','')); end;
function TMcpFixtureServices.FetchDocument(const Index, Name: UTF8String;
  const Digest: TOpcOptionalString; const Auth: IAuthorizationContext;
  const Cancellation: IOpcCancellationToken): TDocumentResult;
begin
  InterlockedIncrement(CallCount);
  if Name = 'missing.md' then
    raise EOpcServiceError.Create(secDocumentNotFound,'The document does not exist in this bundle.');
  Result := Doc(Output('fetch_document',Name));
  if LargeText <> '' then Result.Document.Text := LargeText;
end;
function TMcpFixtureServices.FetchRootDocument(const Index: UTF8String;
  const Digest: TOpcOptionalString; const Auth: IAuthorizationContext;
  const Cancellation: IOpcCancellationToken): TDocumentResult;
begin InterlockedIncrement(CallCount); Result := Doc(Output('fetch_root_document','')); end;
function TMcpFixtureServices.FrontMatter(const Index, Name: UTF8String;
  const Digest: TOpcOptionalString; const Auth: IAuthorizationContext;
  const Cancellation: IOpcCancellationToken): TFrontMatterResult;
var O: TJSONObject;
begin
  InterlockedIncrement(CallCount);
  if Name = 'invalid.md' then raise EOpcServiceError.Create(secFrontMatterInvalid,
    'The front matter is invalid.','invalid','The YAML flow sequence is incomplete.');
  O := Output('front_matter',Name); Result := Default(TFrontMatterResult);
  Result.IndexName := O.Get('index',''); Result.BundleDigest := O.Get('bundle_digest','');
  Result.Name := O.Get('name',''); Result.Status := Status(O.Get('status',''));
  Result.Value := OpcJsonValueCopyOf(O.Find('front_matter'));
end;
end.
