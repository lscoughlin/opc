{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: document_publication
notes:
  - publication preserves complete source text and typed front matter
  - document references resolve only inside the packaged catalog
---
}
unit Opc.Ingest.Publication;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Types, Opc.Ingest.Config, Opc.Ingest.Discovery;

type
  TPublishedDocumentArray = array of TDocument;
  TPublishedChunkArray = array of TChunk;
  TPublicationDiagnostic = record
    Name: UTF8String;
    Code: UTF8String;
    MessageText: UTF8String;
  end;
  TPublicationDiagnosticArray = array of TPublicationDiagnostic;
  TPublicationResult = record
    Documents: TPublishedDocumentArray;
    Chunks: TPublishedChunkArray;
    RootName: TOpcOptionalString;
    Diagnostics: TPublicationDiagnosticArray;
  end;

function BuildPublication(const ASources, ARootSources: TDiscoveredSourceArray;
  const ACorpus: TBuildCorpus; const AConfig: TBuildConfig;
  AMaximumRetainedBytes: QWord = 536870912): TPublicationResult;

implementation

uses
  SysUtils, fpjson, Opc.Core.Errors, Opc.Core.Interfaces, Opc.Core.Json, Opc.Core.Utf8, Opc.Core.Json.Writer, Opc.Core.ResultJson,
  Opc.Ingest.Documents, Opc.Ingest.FrontMatter, Opc.Ingest.Markdown,
  Opc.Ingest.MarkdownLinks, Opc.Ingest.Resolver;

const
  MARKDOWN_CHUNK_POLICY = 'md-1';
  WHOLE_FILE_CHUNK_POLICY = 'whole-file/1';
  MARKDOWN_MEDIA_TYPE = 'text/markdown; charset=utf-8';
  RESPONSE_RESERVE_BYTES = 65536 + 1024;

type
  TSourceWork = record
    Source: TDiscoveredSource;
  end;
  TSourceWorkArray = array of TSourceWork;
  TChunkGroupArray = array of TPublishedChunkArray;

function BytesAsUtf8(const ABytes: TBytes): UTF8String;
var
  I: SizeInt;
begin
  Result := '';
  SetLength(Result, Length(ABytes));
  for I := 0 to High(ABytes) do Result[I + 1] := AnsiChar(ABytes[I]);
  RequireValidUtf8(Result, 'Published document');
end;

function HasSuffix(const AValue, ASuffix: UTF8String): Boolean;
begin
  Result := (Length(AValue) >= Length(ASuffix)) and
    (Copy(AValue, Length(AValue) - Length(ASuffix) + 1, MaxInt) = ASuffix);
end;

function IsMarkdown(const AName: UTF8String): Boolean;
begin
  Result := HasSuffix(AName, '.md') or HasSuffix(AName, '.markdown');
end;

function IsYaml(const AName: UTF8String): Boolean;
begin
  Result := HasSuffix(AName, '.yaml') or HasSuffix(AName, '.yml');
end;

function IsLlmText(const AName: UTF8String): Boolean;
begin
  Result := (AName = 'llm.txt') or HasSuffix(AName, '/llm.txt');
end;

procedure AppendDiagnostic(var ADiagnostics: TPublicationDiagnosticArray;
  const AName, ACode, AMessage: UTF8String);
var
  Count: SizeInt;
begin
  Count := Length(ADiagnostics);
  SetLength(ADiagnostics, Count + 1);
  ADiagnostics[Count].Name := AName;
  ADiagnostics[Count].Code := ACode;
  ADiagnostics[Count].MessageText := AMessage;
end;

procedure AppendDocument(var ADocuments: TPublishedDocumentArray;
  const ADocument: TDocument);
var
  Count: SizeInt;
begin
  Count := Length(ADocuments);
  SetLength(ADocuments, Count + 1);
  ADocuments[Count] := ADocument;
end;

procedure AppendChunk(var AChunks: TPublishedChunkArray; const AChunk: TChunk);
var
  Count: SizeInt;
begin
  Count := Length(AChunks);
  SetLength(AChunks, Count + 1);
  AChunks[Count] := AChunk;
end;

procedure AppendReference(var AReferences: TDocumentReferenceArray;
  const AReference: TDocumentReference);
var
  Count, I: SizeInt;
  Existing: TDocumentReference;
  Same: Boolean;
begin
  for I := 0 to High(AReferences) do begin
    Existing := AReferences[I];
    Same := (Existing.Kind = AReference.Kind) and
      (Existing.Name = AReference.Name) and
      (Existing.OriginalTarget = AReference.OriginalTarget) and
      (Existing.OriginSourceID = AReference.OriginSourceID) and
      (Existing.Available = AReference.Available) and
      (Existing.OriginChunkID.HasValue = AReference.OriginChunkID.HasValue) and
      (Existing.TargetSourceID.HasValue = AReference.TargetSourceID.HasValue) and
      (Existing.LabelText.HasValue = AReference.LabelText.HasValue) and
      (Existing.Anchor.HasValue = AReference.Anchor.HasValue) and
      (Existing.ExternalUri.HasValue = AReference.ExternalUri.HasValue) and
      (Existing.AvailabilityReason.HasValue = AReference.AvailabilityReason.HasValue);
    if Same and Existing.OriginChunkID.HasValue then
      Same := Existing.OriginChunkID.Value = AReference.OriginChunkID.Value;
    if Same and Existing.TargetSourceID.HasValue then
      Same := Existing.TargetSourceID.Value = AReference.TargetSourceID.Value;
    if Same and Existing.LabelText.HasValue then
      Same := Existing.LabelText.Value = AReference.LabelText.Value;
    if Same and Existing.Anchor.HasValue then
      Same := Existing.Anchor.Value = AReference.Anchor.Value;
    if Same and Existing.ExternalUri.HasValue then
      Same := Existing.ExternalUri.Value = AReference.ExternalUri.Value;
    if Same and Existing.AvailabilityReason.HasValue then
      Same := Existing.AvailabilityReason.Value = AReference.AvailabilityReason.Value;
    if Same then Exit;
  end;
  Count := Length(AReferences);
  SetLength(AReferences, Count + 1);
  AReferences[Count] := AReference;
end;

procedure AppendWork(var AWork: TSourceWorkArray; const ASource: TDiscoveredSource);
var
  Count: SizeInt;
begin
  Count := Length(AWork);
  SetLength(AWork, Count + 1);
  AWork[Count].Source := ASource;
end;

procedure AddSourceSet(var AWork: TSourceWorkArray;
  const ASources: TDiscoveredSourceArray; ARootPriority: Boolean);
var
  I, J: SizeInt;
  Found: Boolean;
begin
  for I := 0 to High(ASources) do begin
    Found := False;
    for J := 0 to High(AWork) do
      if AWork[J].Source.Name = ASources[I].Name then begin
        Found := True;
        if AWork[J].Source.ContentSha256 <> ASources[I].ContentSha256 then
          raise EOpcCoreError.Create(cekInvalidArgument,
            'Root publication source conflicts with a discovered document');
        if not ARootPriority then AWork[J].Source := ASources[I];
        Break;
      end;
    if not Found then AppendWork(AWork, ASources[I]);
  end;
end;

procedure SortWork(var AWork: TSourceWorkArray);
var
  I, J: SizeInt;
  Item: TSourceWork;
begin
  for I := 1 to High(AWork) do begin
    Item := AWork[I];
    J := I;
    while (J > 0) and (AWork[J - 1].Source.Name > Item.Source.Name) do begin
      AWork[J] := AWork[J - 1];
      Dec(J);
    end;
    AWork[J] := Item;
  end;
end;

function BuildDocument(const ASource: TDiscoveredSource;
  const ACorpus: TBuildCorpus; out AChunks: TPublishedChunkArray): TDocument;
var
  Whole: TIngestedWholeDocument;
  MarkdownChunks: TIngestChunkArray;
  Status: TOpcFrontMatterStatus;
  FrontMatter: IOpcJsonValue;
  Body: UTF8String;
  Diagnostic: TOpcOptionalString;
  I: SizeInt;
begin
  Result := Default(TDocument);
  AChunks := nil;
  if IsMarkdown(ASource.Name) then begin
    if ASource.Searchable then
      ChunkMarkdown(ASource.SourceID, MARKDOWN_CHUNK_POLICY,
        ASource.NormalizedText, MarkdownChunks, Status, FrontMatter, Diagnostic)
    else
      ParseDocumentFrontMatter(ASource.NormalizedText, Status, FrontMatter,
        Body, Diagnostic);
    Result.SourceID := ASource.SourceID;
    Result.ContentSha256 := ASource.ContentSha256;
    Result.Name := ASource.Name;
    Result.CanonicalUri := TOpcOptionalString.None;
    Result.Revision := ACorpus.Revision;
    Result.MediaType := MARKDOWN_MEDIA_TYPE;
    Result.Text := BytesAsUtf8(ASource.RawBytes);
    Result.ByteCount := Length(ASource.RawBytes);
    Result.Searchable := ASource.Searchable;
    Result.FrontMatterStatus := Status;
    Result.FrontMatter := FrontMatter;
    Result.FrontMatterDiagnostic := Diagnostic;
    if ASource.Searchable then begin
      SetLength(AChunks, Length(MarkdownChunks));
      for I := 0 to High(MarkdownChunks) do AChunks[I] := MarkdownChunks[I];
    end;
  end else if IsYaml(ASource.Name) then begin
    Whole := IngestYamlDocument(ASource.Name, ACorpus.Revision,
      WHOLE_FILE_CHUNK_POLICY, ASource.RawBytes, ASource.Searchable);
    Result := Whole.Document;
    if ASource.Searchable then AChunks := Whole.Chunks;
  end else begin
    Whole := IngestPlainTextDocument(ASource.Name, ACorpus.Revision,
      WHOLE_FILE_CHUNK_POLICY, ASource.RawBytes, ASource.Searchable);
    Result := Whole.Document;
    if ASource.Searchable then AChunks := Whole.Chunks;
  end;
end;

function ChunkForLine(const AChunks: TPublishedChunkArray;
  ALine: QWord): TOpcOptionalString;
var
  I: SizeInt;
begin
  for I := 0 to High(AChunks) do
    if (ALine >= AChunks[I].LineStart) and (ALine <= AChunks[I].LineEnd) then
      Exit(TOpcOptionalString.Some(AChunks[I].ChunkID));
  Result := TOpcOptionalString.None;
end;

function RelatedValues(const ADocument: TDocument): TJSONData;
var
  Data: TJSONData;
  Obj: TJSONObject;
  A, B: TJSONData;
begin
  Result := nil;
  if (ADocument.FrontMatterStatus <> fmsPresent) or
     (ADocument.FrontMatter = nil) then Exit;
  Data := ADocument.FrontMatter.CloneData;
  try
    if Data.JSONType <> jtObject then
      raise EOpcCoreError.Create(cekInvariantViolation,
        'Valid front matter is not a mapping');
    Obj := TJSONObject(Data);
    A := Obj.Find('related_docs');
    B := Obj.Find('related docs');
    if (A <> nil) and (B <> nil) then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'Front matter cannot define both related_docs keys');
    if A <> nil then Result := A.Clone
    else if B <> nil then Result := B.Clone;
  finally
    Data.Free;
  end;
end;

function IsExternalTarget(const AValue: UTF8String): Boolean;
var
  I: SizeInt;
begin
  Result := False;
  if (Length(AValue) < 2) or
     not (AValue[1] in ['A'..'Z', 'a'..'z']) then Exit;
  I := 2;
  while I <= Length(AValue) do begin
    if AValue[I] = ':' then Exit(True);
    if not (AValue[I] in ['A'..'Z', 'a'..'z', '0'..'9', '+', '.', '-']) then Exit;
    Inc(I);
  end;
end;

procedure AddRelatedReferences(var ADocument: TDocument;
  const AResolver: IDocumentResolver; const ACorpus: TBuildCorpus;
  const AConfig: TBuildConfig; AEnforceStrict: Boolean;
  var ADiagnostics: TPublicationDiagnosticArray);
var
  Related, Item: TJSONData;
  Values: TJSONArray;
  I: SizeInt;
  RawName, Target: UTF8String;
  Reference: TDocumentReference;
begin
  Related := RelatedValues(ADocument);
  if Related = nil then Exit;
  try
    if Related.JSONType <> jtArray then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'Front matter related document field must be a list of strings');
    Values := TJSONArray(Related);
    for I := 0 to Values.Count - 1 do begin
      Item := Values.Items[I];
      if Item.JSONType <> jtString then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'Front matter related document entries must be strings');
      RawName := UTF8String(Item.AsString);
      if RawName = '' then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'Front matter related document entries must not be empty');
      if IsExternalTarget(RawName) then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'Front matter related document entries must be local names');
      if ACorpus.RelatedDocsBase = 'repository_root' then begin
        if (RawName <> '') and (RawName[1] <> '/') then Target := '/' + RawName
        else Target := RawName;
      end else Target := RawName;
      Reference := AResolver.ResolveLinkTarget(ADocument.Name, Target);
      if Reference.ExternalUri.HasValue then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'Front matter related document entries must be local names');
      Reference.Kind := drkRelatedDoc;
      Reference.OriginalTarget := RawName;
      Reference.LabelText := TOpcOptionalString.None;
      Reference.OriginChunkID := TOpcOptionalString.None;
      AppendReference(ADocument.References, Reference);
      if not Reference.Available then begin
        AppendDiagnostic(ADiagnostics, ADocument.Name,
          'unresolved_related_document', RawName);
        if AEnforceStrict and (AConfig.UnresolvedReferences = 'error') then
          raise EOpcCoreError.Create(cekInvalidArgument,
            'An unresolved related document is forbidden by policy');
      end;
    end;
  finally
    Related.Free;
  end;
end;

function FetchResponseBytes(const ADocument: TDocument): QWord;
var
  Value: TJSONObject;
  DocumentResult: TDocumentResult;
begin
  DocumentResult.IndexName := StringOfChar('x', 64);
  DocumentResult.BundleDigest := StringOfChar('a', 64);
  DocumentResult.Document := ADocument;
  Value := DocumentValue(DocumentResult);
  try
    Result := JsonEncodedSize(Value) + RESPONSE_RESERVE_BYTES;
  finally
    Value.Free;
  end;
end;

procedure CheckDocumentLimits(const ADocument: TDocument; const AConfig: TBuildConfig);
begin
  if ADocument.ByteCount > AConfig.Limits.MaximumDocumentBytes then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'A published document exceeds the 4 MiB document limit');
  if FetchResponseBytes(ADocument) > AConfig.Limits.MaximumResponseJsonBytes then
    raise EOpcServiceError.Create(secResponseTooLarge,
      'A published document and its references exceed the response limit');
end;

procedure AddMarkdownReferences(var ADocuments: TPublishedDocumentArray;
  const AChunkGroups: TChunkGroupArray; const AResolver: IDocumentResolver;
  const ACorpus: TBuildCorpus; const AConfig: TBuildConfig;
  AEnforceStrict: Boolean;
  var ADiagnostics: TPublicationDiagnosticArray);
var
  I, J: SizeInt;
  Links: TExtractedMarkdownLinkArray;
  Link: TExtractedMarkdownLink;
  Reference: TDocumentReference;
begin
  for I := 0 to High(ADocuments) do begin
    if not (IsMarkdown(ADocuments[I].Name) or
      IsLlmText(ADocuments[I].Name)) then Continue;
    Links := ExtractMarkdownLinks(ADocuments[I].Text);
    for J := 0 to High(Links) do begin
      Link := Links[J];
      Reference := AResolver.ResolveLinkTarget(ADocuments[I].Name, Link.Target);
      Reference.LabelText := TOpcOptionalString.Some(Link.LabelText);
      Reference.OriginChunkID := ChunkForLine(AChunkGroups[I], Link.Line);
      AppendReference(ADocuments[I].References, Reference);
      if not Reference.Available and not Reference.ExternalUri.HasValue then begin
        AppendDiagnostic(ADiagnostics, ADocuments[I].Name,
          'unresolved_markdown_link', Link.Target);
        if AEnforceStrict and (AConfig.UnresolvedReferences = 'error') then
          raise EOpcCoreError.Create(cekInvalidArgument,
            'An unresolved local Markdown link is forbidden by policy');
      end;
    end;
    AddRelatedReferences(ADocuments[I], AResolver, ACorpus, AConfig,
      AEnforceStrict,
      ADiagnostics);
  end;
  for I := 0 to High(ADocuments) do begin
    if IsMarkdown(ADocuments[I].Name) or IsLlmText(ADocuments[I].Name) then Continue;
    AddRelatedReferences(ADocuments[I], AResolver, ACorpus, AConfig,
      AEnforceStrict,
      ADiagnostics);
  end;
end;

function HasSourceID(const AValues: TOpcStringArray;
  const ASourceID: UTF8String): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to High(AValues) do
    if AValues[I] = ASourceID then Exit(True);
  Result := False;
end;

procedure AddSourceID(var AValues: TOpcStringArray;
  const ASourceID: UTF8String);
var
  Count: SizeInt;
begin
  if (ASourceID = '') or HasSourceID(AValues, ASourceID) then Exit;
  Count := Length(AValues);
  SetLength(AValues, Count + 1);
  AValues[Count] := ASourceID;
end;

function DocumentIndexBySourceID(const ADocuments: TPublishedDocumentArray;
  const ASourceID: UTF8String): SizeInt;
var
  I: SizeInt;
begin
  for I := 0 to High(ADocuments) do
    if ADocuments[I].SourceID = ASourceID then Exit(I);
  Result := -1;
end;

function DocumentIndexByName(const ADocuments: TPublishedDocumentArray;
  const AName: UTF8String): SizeInt;
var
  I: SizeInt;
begin
  for I := 0 to High(ADocuments) do
    if ADocuments[I].Name = AName then Exit(I);
  Result := -1;
end;

procedure ApplyTransitiveClosure(var ADocuments: TPublishedDocumentArray;
  var AChunks: TPublishedChunkArray; var ADiagnostics: TPublicationDiagnosticArray;
  const AAliases: TBuildAliasArray);
var
  Visited: TOpcStringArray;
  KeptDocuments: TPublishedDocumentArray;
  KeptChunks: TPublishedChunkArray;
  KeptDiagnostics: TPublicationDiagnosticArray;
  I, J, Cursor, Index: SizeInt;
  Reference: TDocumentReference;
  TargetID: UTF8String;
  Keep: Boolean;
begin
  Visited := nil;
  { Search-selected documents and both root candidates seed the link closure. }
  for I := 0 to High(ADocuments) do
    if ADocuments[I].Searchable or (ADocuments[I].Name = 'README.md') or
       (ADocuments[I].Name = 'llm.txt') then
      AddSourceID(Visited, ADocuments[I].SourceID);
  { Explicit aliases must keep their real target available to direct fetches. }
  for I := 0 to High(AAliases) do begin
    Index := DocumentIndexByName(ADocuments, AAliases[I].Target);
    if Index >= 0 then AddSourceID(Visited, ADocuments[Index].SourceID);
  end;

  Cursor := 0;
  while Cursor < Length(Visited) do begin
    Index := DocumentIndexBySourceID(ADocuments, Visited[Cursor]);
    if Index >= 0 then
      for J := 0 to High(ADocuments[Index].References) do begin
        Reference := ADocuments[Index].References[J];
        if not Reference.Available or not Reference.TargetSourceID.HasValue then Continue;
        TargetID := Reference.TargetSourceID.Value;
        AddSourceID(Visited, TargetID);
      end;
    Inc(Cursor);
  end;

  KeptDocuments := nil;
  for I := 0 to High(ADocuments) do
    if HasSourceID(Visited, ADocuments[I].SourceID) then
      AppendDocument(KeptDocuments, ADocuments[I]);
  KeptChunks := nil;
  for I := 0 to High(AChunks) do
    if HasSourceID(Visited, AChunks[I].SourceID) then
      AppendChunk(KeptChunks, AChunks[I]);
  KeptDiagnostics := nil;
  for I := 0 to High(ADiagnostics) do begin
    Keep := ADiagnostics[I].Name = '';
    Index := DocumentIndexByName(ADocuments, ADiagnostics[I].Name);
    if Index >= 0 then Keep := HasSourceID(Visited, ADocuments[Index].SourceID);
    if Keep then begin
      SetLength(KeptDiagnostics, Length(KeptDiagnostics) + 1);
      KeptDiagnostics[High(KeptDiagnostics)] := ADiagnostics[I];
    end;
  end;
  ADocuments := KeptDocuments;
  AChunks := KeptChunks;
  ADiagnostics := KeptDiagnostics;
end;

procedure EnforceStrictReferences(const ADocuments: TPublishedDocumentArray;
  const AConfig: TBuildConfig);
var
  I, J: SizeInt;
  Reference: TDocumentReference;
begin
  if AConfig.UnresolvedReferences <> 'error' then Exit;
  for I := 0 to High(ADocuments) do
    for J := 0 to High(ADocuments[I].References) do begin
      Reference := ADocuments[I].References[J];
      if not Reference.Available and not Reference.ExternalUri.HasValue then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'An unresolved local document reference is forbidden by policy');
    end;
end;

function BuildPublication(const ASources, ARootSources: TDiscoveredSourceArray;
  const ACorpus: TBuildCorpus; const AConfig: TBuildConfig;
  AMaximumRetainedBytes: QWord): TPublicationResult;
var
  Work: TSourceWorkArray;
  ChunkGroups: TChunkGroupArray;
  ChunkSet: TPublishedChunkArray;
  SourceResolver: IDocumentResolver;
  Source: TDiscoveredSource;
  Document: TDocument;
  I, J: SizeInt;
  RetainedBytes, AddedBytes: QWord;
  RootName: TResolvedDocumentName;
begin
  Result.Documents := nil;
  Result.Chunks := nil;
  Result.Diagnostics := nil;
  Result.RootName := TOpcOptionalString.None;
  RetainedBytes := 0;
  Work := nil;
  ChunkGroups := nil;
  { Root candidates receive lower priority than explicit searchable sources. }
  AddSourceSet(Work, ASources, False);
  AddSourceSet(Work, ARootSources, True);
  SortWork(Work);
  SetLength(ChunkGroups, Length(Work));
  for I := 0 to High(Work) do begin
    Source := Work[I].Source;
    Document := BuildDocument(Source, ACorpus, ChunkSet);
    AddedBytes := QWord(Length(Document.Text)) + 512;
    for J := 0 to High(ChunkSet) do
      Inc(AddedBytes, QWord(Length(ChunkSet[J].Text)) + 256);
    for J := 0 to High(Document.References) do
      Inc(AddedBytes, QWord(Length(Document.References[J].OriginalTarget)) + 256);
    if (AddedBytes > AMaximumRetainedBytes) or
       (RetainedBytes > AMaximumRetainedBytes - AddedBytes) then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'Published documents exceed the builder memory budget');
    Inc(RetainedBytes, AddedBytes);
    AppendDocument(Result.Documents, Document);
    ChunkGroups[I] := ChunkSet;
    for J := 0 to High(ChunkSet) do AppendChunk(Result.Chunks, ChunkSet[J]);
  end;
  SourceResolver := TNavigationResolver.Create(Result.Documents, ACorpus.Aliases);
  try
    try
      RootName := SourceResolver.ResolveRootName;
      Result.RootName := TOpcOptionalString.Some(RootName.Name);
    except
      on E: EOpcServiceError do begin
        if E.Code <> secRootDocumentNotFound then raise;
        AppendDiagnostic(Result.Diagnostics, '', 'root_document_missing',
          'Neither README.md nor llm.txt is published at the corpus root');
        if AConfig.RequireRootDocument then
          raise EOpcCoreError.Create(cekInvalidArgument,
            'A root document is required but neither root candidate exists');
      end;
    end;
    AddMarkdownReferences(Result.Documents, ChunkGroups, SourceResolver,
      ACorpus, AConfig, ACorpus.LinkedDocuments <> 'transitive',
      Result.Diagnostics);
    if ACorpus.LinkedDocuments = 'transitive' then
      ApplyTransitiveClosure(Result.Documents, Result.Chunks,
        Result.Diagnostics, ACorpus.Aliases);
    EnforceStrictReferences(Result.Documents, AConfig);
    AddedBytes := 0;
    for I := 0 to High(Result.Documents) do begin
      Inc(AddedBytes, QWord(Length(Result.Documents[I].Text)) + 512);
      for J := 0 to High(Result.Documents[I].References) do
        Inc(AddedBytes, QWord(Length(Result.Documents[I].References[J].Name)) +
          Length(Result.Documents[I].References[J].OriginalTarget) + 256);
    end;
    for I := 0 to High(Result.Chunks) do
      Inc(AddedBytes, QWord(Length(Result.Chunks[I].Text)) + 256);
    if AddedBytes > AMaximumRetainedBytes then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'Published documents and references exceed the builder memory budget');
    for I := 0 to High(Result.Documents) do
      CheckDocumentLimits(Result.Documents[I], AConfig);
  finally
    SourceResolver := nil;
  end;
end;

end.
