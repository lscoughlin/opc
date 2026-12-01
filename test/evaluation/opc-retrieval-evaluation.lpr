{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: retrieval_evaluation
notes:
  - runs judged retrieval cases against a verified runtime catalog
  - reports warm latency and top ten quality metrics as JSON lines
---
}
program opc_retrieval_evaluation;

{$mode delphi}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  BaseUnix, Classes, Math, SysUtils, fpjson, jsonparser,
  Opc.Core.Interfaces, Opc.Core.Types, Opc.Retrieval.Service,
  Opc.Retrieval.Scope,
  Opc.Retrieval.Documents, Opc.Runtime.Catalog, Opc.Runtime.Config,
  Opc.Runtime.Lifecycle;

type
  TEvaluationAuthorization = class(TInterfacedObject,
    IAuthorizationContext)
    function Identity: UTF8String;
    function CanReadIndex(const AIndexName: UTF8String): Boolean;
    function DocumentScope(const AIndexName: UTF8String): TDocumentScope;
  end;

  TQWordArray = array of QWord;
  TConcurrentWorker = class(TThread)
  private
    FService: IRetrievalService;
    FAuthorization: IAuthorizationContext;
    FRequest: TSearchRequest;
    FElapsedMicros: QWord;
    FErrorMessage: UTF8String;
    FSucceeded: Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(const AService: IRetrievalService;
      const AAuthorization: IAuthorizationContext;
      const ARequest: TSearchRequest);
    property ElapsedMicros: QWord read FElapsedMicros;
    property ErrorMessage: UTF8String read FErrorMessage;
    property Succeeded: Boolean read FSucceeded;
  end;

function gettimeofday(var ATime: TTimeVal; AZone: Pointer): cint;
  cdecl; external name 'gettimeofday';

function NowMicros: QWord;
var
  Value: TTimeVal;
begin
  if gettimeofday(Value, nil) <> 0 then
    raise Exception.Create('The high-resolution timer failed');
  Result := QWord(Value.tv_sec) * 1000000 + QWord(Value.tv_usec);
end;

constructor TConcurrentWorker.Create(const AService: IRetrievalService;
  const AAuthorization: IAuthorizationContext;
  const ARequest: TSearchRequest);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FService := AService;
  FAuthorization := AAuthorization;
  FRequest := ARequest;
end;

procedure TConcurrentWorker.Execute;
var
  Started: QWord;
  Value: TSearchResult;
begin
  Started := NowMicros;
  try
    Value := FService.Search(FRequest, FAuthorization, nil);
    FElapsedMicros := NowMicros - Started;
    FSucceeded := True;
  except
    on E: Exception do begin
      FElapsedMicros := NowMicros - Started;
      FErrorMessage := UTF8String(E.ClassName + ': ' + E.Message);
    end;
  end;
end;

function TEvaluationAuthorization.Identity: UTF8String;
begin
  Result := 'evaluation';
end;

function TEvaluationAuthorization.CanReadIndex(
  const AIndexName: UTF8String): Boolean;
begin
  Result := True;
end;

function TEvaluationAuthorization.DocumentScope(
  const AIndexName: UTF8String): TDocumentScope;
begin
  Result := Default(TDocumentScope);
end;

function ReadUtf8File(const APath: string): UTF8String;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then Stream.ReadBuffer(Result[1], Length(Result));
  finally
    Stream.Free;
  end;
end;

function ModeFromString(const AValue: string): TOpcSearchMode;
begin
  if AValue = 'text' then Exit(smText);
  if AValue = 'vector' then Exit(smVector);
  if AValue = 'hybrid' then Exit(smHybrid);
  raise Exception.Create('Unknown evaluation search mode: ' + AValue);
end;

function IsRelevant(const AName: UTF8String; ARelevant: TJSONArray): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to ARelevant.Count - 1 do
    if ARelevant.Strings[I] = string(AName) then Exit(True);
  Result := False;
end;

procedure SortQWords(var AValues: TQWordArray);
var
  I, J: SizeInt;
  V: QWord;
begin
  for I := 1 to High(AValues) do begin
    V := AValues[I];
    J := I - 1;
    while (J >= 0) and (AValues[J] > V) do begin
      AValues[J + 1] := AValues[J];
      Dec(J);
    end;
    AValues[J + 1] := V;
  end;
end;

function QuantileMs(const AValues: TQWordArray; ANumerator,
  ADenominator: QWord): Double;
var
  Sorted: TQWordArray;
  At: SizeInt;
begin
  if Length(AValues) = 0 then Exit(0);
  Sorted := Copy(AValues);
  SortQWords(Sorted);
  At := SizeInt((QWord(Length(Sorted)) * ANumerator +
    ADenominator - 1) div ADenominator) - 1;
  Result := Sorted[At] / 1000.0;
end;

procedure AddNames(AValue: TJSONArray; const AResult: TSearchResult);
var
  I: SizeInt;
begin
  for I := 0 to High(AResult.Hits) do AValue.Add(string(AResult.Hits[I].Name));
end;

procedure EvaluateAnnRecall(const AExactGeneration, AAnnGeneration:
  ICatalogGeneration; const AIndexName, AQuery: UTF8String;
  const APathPrefix: TOpcOptionalString);
var
  ExactReader, AnnReader: IBundleReader;
  ExactEmbedder, AnnEmbedder: IEmbedder;
  ExactIndex, AnnIndex: IVectorIndex;
  Effective: TEffectiveDocumentScope;
  PassageScope: TPassageScope;
  ExactVector, AnnVector: TSingleVector;
  ExactCandidates, AnnCandidates: TVectorCandidateArray;
  ExactIDs, AnnIDs: TJSONArray;
  I, J, Matches: SizeInt;
  Output: TJSONObject;
  AuthorizationScope: TDocumentScope;
begin
  ExactReader := AExactGeneration.Reader(AIndexName);
  AnnReader := AAnnGeneration.Reader(AIndexName);
  AuthorizationScope := Default(TDocumentScope);
  Effective := IntersectDocumentScope(AuthorizationScope, APathPrefix);
  PassageScope := BuildPassageScope(ExactReader, Effective, 100000);
  ExactEmbedder := AExactGeneration.EmbedderForIndex(AIndexName);
  AnnEmbedder := AAnnGeneration.EmbedderForIndex(AIndexName);
  ExactIndex := AExactGeneration.VectorIndex(AIndexName);
  AnnIndex := AAnnGeneration.VectorIndex(AIndexName);
  ExactVector := ExactEmbedder.EmbedQuery(AQuery, nil);
  AnnVector := AnnEmbedder.EmbedQuery(AQuery, nil);
  ExactCandidates := ExactIndex.SearchNearest(ExactVector, PassageScope, 10, nil);
  AnnCandidates := AnnIndex.SearchNearest(AnnVector, PassageScope, 10, nil);
  Matches := 0;
  ExactIDs := TJSONArray.Create;
  AnnIDs := TJSONArray.Create;
  for I := 0 to High(ExactCandidates) do begin
    ExactIDs.Add(Int64(ExactCandidates[I].PassageID));
    for J := 0 to High(AnnCandidates) do
      if ExactCandidates[I].PassageID = AnnCandidates[J].PassageID then begin
        Inc(Matches);
        Break;
      end;
  end;
  for I := 0 to High(AnnCandidates) do
    AnnIDs.Add(Int64(AnnCandidates[I].PassageID));
  Output := TJSONObject.Create;
  try
    Output.Add('record', 'ann_recall');
    Output.Add('query', string(AQuery));
    if Length(ExactCandidates) = 0 then Output.Add('recall_at_10', 1.0)
    else Output.Add('recall_at_10', Matches / Length(ExactCandidates));
    Output.Add('exact_passage_ids', ExactIDs);
    Output.Add('ann_passage_ids', AnnIDs);
    WriteLn(Output.AsJSON);
  finally
    Output.Free;
  end;
end;

procedure EvaluateCase(const AService: IRetrievalService;
  const AAuthorization: IAuthorizationContext; const AIndexName: UTF8String;
  ACase: TJSONObject; const AExactGeneration, AAnnGeneration:
  ICatalogGeneration;
  AWarmups, ARepeats: SizeInt);
var
  ID, Query: UTF8String;
  Relevant, Modes: TJSONArray;
  PrefixData: TJSONData;
  Request: TSearchRequest;
  ModeIndex, RunIndex, I: SizeInt;
  ModeName: string;
  Timings: TQWordArray;
  Started, Elapsed: QWord;
  Value: TSearchResult;
  FoundRelevant, DistinctChunks, SeenDocuments: TStringList;
  DCG, IdealDCG, Recall, Diversity, DocumentDiversity: Double;
  Output: TJSONObject;
  Names: TJSONArray;
begin
  ID := UTF8String(ACase.Get('id', 'unknown'));
  Query := UTF8String(ACase.Get('query', ''));
  Relevant := ACase.Arrays['relevant'];
  Modes := ACase.Arrays['modes'];
  PrefixData := ACase.Find('path_prefix');
  Request := DefaultSearchRequest;
  Request.IndexName := UTF8String(ACase.Get('index', string(AIndexName)));
  Request.Query := Query;
  Request.TopN := 10;
  if (PrefixData <> nil) and (PrefixData.JSONType = jtString) then
    Request.PathPrefix := TOpcOptionalString.Some(UTF8String(PrefixData.AsString));
  for ModeIndex := 0 to Modes.Count - 1 do begin
    ModeName := Modes.Strings[ModeIndex];
    Request.Mode := ModeFromString(ModeName);
    for RunIndex := 1 to AWarmups do
      AService.Search(Request, AAuthorization, nil);
    SetLength(Timings, ARepeats);
    for RunIndex := 0 to ARepeats - 1 do begin
      Started := NowMicros;
      Value := AService.Search(Request, AAuthorization, nil);
      Elapsed := NowMicros - Started;
      Timings[RunIndex] := Elapsed;
    end;

    FoundRelevant := TStringList.Create;
    DistinctChunks := TStringList.Create;
    SeenDocuments := TStringList.Create;
    try
      FoundRelevant.Sorted := True;
      FoundRelevant.Duplicates := dupIgnore;
      DistinctChunks.Sorted := True;
      DistinctChunks.Duplicates := dupIgnore;
      SeenDocuments.Sorted := True;
      SeenDocuments.Duplicates := dupIgnore;
      DCG := 0;
      for I := 0 to High(Value.Hits) do begin
        if SeenDocuments.IndexOf(string(Value.Hits[I].Name)) < 0 then begin
          SeenDocuments.Add(string(Value.Hits[I].Name));
          if IsRelevant(Value.Hits[I].Name, Relevant) then begin
            FoundRelevant.Add(string(Value.Hits[I].Name));
            DCG := DCG + 1.0 / (Ln(I + 2) / Ln(2));
          end;
        end;
        if Value.Hits[I].ChunkID.HasValue then
          DistinctChunks.Add(string(Value.Hits[I].ChunkID.Value));
      end;
      IdealDCG := 0;
      for I := 0 to Relevant.Count - 1 do
        IdealDCG := IdealDCG + 1.0 / (Ln(I + 2) / Ln(2));
      if Relevant.Count = 0 then Recall := 0
      else Recall := FoundRelevant.Count / Relevant.Count;
      if IdealDCG = 0 then DCG := 0 else DCG := DCG / IdealDCG;
      if Length(Value.Hits) = 0 then Diversity := 0
      else Diversity := DistinctChunks.Count / Length(Value.Hits);
      if Length(Value.Hits) = 0 then DocumentDiversity := 0
      else DocumentDiversity := SeenDocuments.Count / Length(Value.Hits);

      Output := TJSONObject.Create;
      try
        Output.Add('case_id', string(ID));
        Output.Add('mode', ModeName);
        Output.Add('warmups', AWarmups);
        Output.Add('repeats', ARepeats);
        Output.Add('p50_ms', QuantileMs(Timings, 50, 100));
        Output.Add('p95_ms', QuantileMs(Timings, 95, 100));
        Output.Add('recall_at_10', Recall);
        Output.Add('ndcg_at_10', DCG);
        Output.Add('chunk_diversity_at_10', Diversity);
        Output.Add('document_diversity_at_10', DocumentDiversity);
        Names := TJSONArray.Create;
        AddNames(Names, Value);
        Output.Add('result_names', Names);
        WriteLn(Output.AsJSON);
      finally
        Output.Free;
      end;
      if (AAnnGeneration <> nil) and (Request.Mode in [smVector, smHybrid]) then
        EvaluateAnnRecall(AExactGeneration, AAnnGeneration, Request.IndexName,
          Request.Query, Request.PathPrefix);
    finally
      FoundRelevant.Free;
      DistinctChunks.Free;
      SeenDocuments.Free;
    end;
  end;
end;

procedure EvaluateConcurrency(const AService: IRetrievalService;
  const AAuthorization: IAuthorizationContext; const AIndexName: UTF8String;
  ARounds: SizeInt);
const WORKER_COUNT = 4;
var
  RoundIndex, WorkerIndex, Successes: SizeInt;
  Workers: array[0..WORKER_COUNT - 1] of TConcurrentWorker;
  Request: TSearchRequest;
  Started, LastWallMicros: QWord;
  Timings: TQWordArray;
  Errors, OutputErrors: TJSONArray;
  Output: TJSONObject;
begin
  Request := DefaultSearchRequest;
  Request.IndexName := AIndexName;
  Request.Query := 'deterministic package verification';
  Request.TopN := 5;
  Request.Mode := smHybrid;
  Timings := nil;
  Successes := 0;
  Errors := TJSONArray.Create;
  try
    for RoundIndex := 0 to ARounds - 1 do begin
      Started := NowMicros;
      for WorkerIndex := 0 to WORKER_COUNT - 1 do begin
        Workers[WorkerIndex] := TConcurrentWorker.Create(AService,
          AAuthorization, Request);
        Workers[WorkerIndex].Start;
      end;
      for WorkerIndex := 0 to WORKER_COUNT - 1 do begin
        Workers[WorkerIndex].WaitFor;
        if Workers[WorkerIndex].Succeeded then begin
          SetLength(Timings, Successes + 1);
          Timings[Successes] := Workers[WorkerIndex].ElapsedMicros;
          Inc(Successes);
        end;
        if Workers[WorkerIndex].ErrorMessage <> '' then
          Errors.Add(string(Workers[WorkerIndex].ErrorMessage));
        Workers[WorkerIndex].Free;
      end;
      LastWallMicros := NowMicros - Started;
    end;
    Output := TJSONObject.Create;
    try
      Output.Add('record', 'concurrency');
      Output.Add('workers', WORKER_COUNT);
      Output.Add('rounds', ARounds);
      Output.Add('requests', ARounds * WORKER_COUNT);
      Output.Add('successful_requests', Successes);
      Output.Add('request_p50_ms', QuantileMs(Timings, 50, 100));
      Output.Add('request_p95_ms', QuantileMs(Timings, 95, 100));
      Output.Add('last_round_wall_ms', LastWallMicros / 1000.0);
      Output.Add('error_count', Errors.Count);
      OutputErrors := Errors;
      Errors := nil;
      Output.Add('errors', OutputErrors);
      WriteLn(Output.AsJSON);
    finally
      Output.Free;
    end;
  finally
    Errors.Free;
  end;
end;

procedure Run;
var
  ConfigPath, QueryPath: string;
  Warmups, Repeats, I: SizeInt;
  Config: TRuntimeConfig;
  QueryRoot: TJSONData;
  QueryObject: TJSONObject;
  Queries: TJSONArray;
  Lifecycle: IRuntimeLifecycle;
  Authorization: IAuthorizationContext;
  DocumentService: IDocumentService;
  Service: IRetrievalService;
  StartupStart, StartupMs: QWord;
  OperationStart: QWord;
  OperationTotal: QWord;
  OperationResult: TDocumentResult;
  FrontMatterResult: TFrontMatterResult;
  StartupOnly: Boolean;
  AnnConfigPath: string;
  AnnConfig: TRuntimeConfig;
  AnnLifecycle: IRuntimeLifecycle;
begin
  ConfigPath := '';
  QueryPath := 'test/evaluation/queries.json';
  Warmups := 2;
  Repeats := 20;
  StartupOnly := False;
  AnnConfigPath := '';
  I := 1;
  while I <= ParamCount do begin
    if ParamStr(I) = '--config' then begin Inc(I); ConfigPath := ParamStr(I); end
    else if ParamStr(I) = '--queries' then begin Inc(I); QueryPath := ParamStr(I); end
    else if ParamStr(I) = '--warmups' then begin Inc(I); Warmups := StrToInt(ParamStr(I)); end
    else if ParamStr(I) = '--repeats' then begin Inc(I); Repeats := StrToInt(ParamStr(I)); end
    else if ParamStr(I) = '--startup-only' then StartupOnly := True
    else if ParamStr(I) = '--ann-config' then begin Inc(I); AnnConfigPath := ParamStr(I); end
    else raise Exception.Create('Unknown option: ' + ParamStr(I));
    Inc(I);
  end;
  if ConfigPath = '' then
    raise Exception.Create('--config PATH is required');
  if (Warmups < 0) or (Warmups > 100) or (Repeats < 1) or (Repeats > 10000) then
    raise Exception.Create('Warmup or repeat count is outside the supported range');

  Config := LoadRuntimeConfig(UTF8String(ConfigPath));
  StartupStart := NowMicros;
  Lifecycle := CreateRuntimeLifecycle(Config, CreateDefaultRuntimeResourceFactory);
  StartupMs := NowMicros - StartupStart;
  WriteLn('{"record":"startup","catalog_and_model_load_ms":',
    StartupMs / 1000.0:0:3, '}');
  if StartupOnly then begin
    Lifecycle.Shutdown;
    Lifecycle := nil;
    Exit;
  end;
  AnnLifecycle := nil;
  if AnnConfigPath <> '' then begin
    AnnConfig := LoadRuntimeConfig(UTF8String(AnnConfigPath));
    StartupStart := NowMicros;
    AnnLifecycle := CreateRuntimeLifecycle(AnnConfig,
      CreateDefaultRuntimeResourceFactory);
    StartupMs := NowMicros - StartupStart;
    WriteLn('{"record":"ann_catalog_startup","catalog_and_model_load_ms":',
      StartupMs / 1000.0:0:3, '}');
  end;
  Authorization := TEvaluationAuthorization.Create;
  Service := CreateRetrievalService(Lifecycle, Config);
  DocumentService := TDocumentService.Create(Lifecycle);
  OperationTotal := 0;
  OperationStart := NowMicros;
  for I := 1 to Repeats do
    OperationResult := DocumentService.FetchRootDocument(Config.Indexes[0].Name,
      TOpcOptionalString.None, Authorization, nil);
  OperationTotal := NowMicros - OperationStart;
  WriteLn('{"record":"operation","name":"root_document","repeats":',
    Repeats, ',"total_ms":', OperationTotal / 1000.0:0:3, ',"mean_ms":',
    OperationTotal / Repeats / 1000.0:0:3, '}');
  OperationStart := NowMicros;
  for I := 1 to Repeats do
    FrontMatterResult := DocumentService.FrontMatter(Config.Indexes[0].Name,
      'long.md', TOpcOptionalString.None, Authorization, nil);
  OperationTotal := NowMicros - OperationStart;
  WriteLn('{"record":"operation","name":"frontmatter_metadata","repeats":',
    Repeats, ',"total_ms":', OperationTotal / 1000.0:0:3, ',"mean_ms":',
    OperationTotal / Repeats / 1000.0:0:3, '}');
  QueryRoot := GetJSON(ReadUtf8File(QueryPath));
  try
    if (QueryRoot.JSONType <> jtObject) then
      raise Exception.Create('Evaluation input must be an object');
    QueryObject := TJSONObject(QueryRoot);
    if QueryObject.Get('schema_version', '') <> 'opc.retrieval-evaluation/1' then
      raise Exception.Create('Evaluation input schema version is unsupported');
    Queries := QueryObject.Arrays['queries'];
    for I := 0 to Queries.Count - 1 do
      if AnnLifecycle = nil then
        EvaluateCase(Service, Authorization, Config.Indexes[0].Name,
          Queries.Objects[I], Lifecycle.CurrentGeneration, nil,
          Warmups, Repeats)
      else
        EvaluateCase(Service, Authorization, Config.Indexes[0].Name,
          Queries.Objects[I], Lifecycle.CurrentGeneration,
          AnnLifecycle.CurrentGeneration, Warmups, Repeats);
    EvaluateConcurrency(Service, Authorization, Config.Indexes[0].Name, 10);
  finally
    QueryRoot.Free;
    Service := nil;
    DocumentService := nil;
    Authorization := nil;
    Lifecycle.Shutdown;
    Lifecycle := nil;
    if AnnLifecycle <> nil then AnnLifecycle.Shutdown;
    AnnLifecycle := nil;
  end;
end;

begin
  try
    Run;
  except
    on E: Exception do begin
      WriteLn(StdErr, E.ClassName, ': ', E.Message);
      Halt(1);
    end;
  end;
end.
