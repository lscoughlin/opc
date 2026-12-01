{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: bundle_builder_tests
notes:
  - failures before publication leave the final output path absent
  - unsupported profiles fail before filesystem staging
---
}
unit Pack.Builder.Test;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TPackBuilderTests = class(TTestCase)
  published
    procedure TestUnsupportedProfileDoesNotCreateOutputOrStage;
    procedure TestExistingOutputIsPreserved;
    procedure TestCatalogFailureRemovesOnlyOwnedStage;
    procedure TestRealModelPublicationFaultMatrix;
    procedure TestPassageQueueBackpressureAndAbort;
    procedure TestPassageQueuePropagatesEmptyProducerError;
    procedure TestRealModelPassageBatchFailureCleanup;
  end;

implementation

uses
  Classes, SysUtils, BaseUnix, SyncObjs, Opc.Core.Errors, Opc.Core.Types,
  Opc.Embed.Profile, Opc.Ingest.Config, Opc.Pack.Builder,
  Opc.Pack.PassageQueue, Opc.Store.SQLite.API, Core.TestDoubles;

type
  TFailCheckpoint = class(TInterfacedObject, IBuildFaultInjector)
  private
    FCheckpoint: UTF8String;
  public
    constructor Create(const ACheckpoint: UTF8String);
    procedure Checkpoint(const AName: UTF8String);
  end;

  TQueuePushThread = class(TThread)
  private
    FQueue: TPassageWorkQueue;
    FStarted, FFinished: TEvent;
    FResult: Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(AQueue: TPassageWorkQueue);
    destructor Destroy; override;
    property Started: TEvent read FStarted;
    property Finished: TEvent read FFinished;
    property ResultValue: Boolean read FResult;
  end;

constructor TQueuePushThread.Create(AQueue: TPassageWorkQueue);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FQueue := AQueue;
  FStarted := TEvent.Create(nil, True, False, '');
  FFinished := TEvent.Create(nil, True, False, '');
end;

destructor TQueuePushThread.Destroy;
begin
  FStarted.Free;
  FFinished.Free;
  inherited Destroy;
end;

procedure TQueuePushThread.Execute;
var Item: TPassageWorkItem;
begin
  Item := Default(TPassageWorkItem);
  FStarted.SetEvent;
  FResult := FQueue.Push(Item);
  FFinished.SetEvent;
end;

constructor TFailCheckpoint.Create(const ACheckpoint: UTF8String);
begin
  inherited Create;
  FCheckpoint := ACheckpoint;
end;

procedure TFailCheckpoint.Checkpoint(const AName: UTF8String);
begin
  if AName = FCheckpoint then
    raise EInOutError.Create('injected disk-full failure');
end;

function LoadFixtureConfig: TBuildConfig;
begin
  Result := LoadBuildConfig('test/fixtures/contracts/config/build-v1.json');
end;

function PhysicalPath(const APath: UTF8String): UTF8String;
begin
  Result := APath;
  {$IFDEF DARWIN}
  if Copy(Result, 1, 5) = '/var/' then Result := '/private' + Result;
  if Copy(Result, 1, 5) = '/tmp/' then Result := '/private' + Result;
  {$ENDIF}
end;

procedure ConfigureTemporaryCorpus(var AConfig: TBuildConfig;
  var ACorpus: TBuildCorpus; const ARoot, AOutput: UTF8String;
  ASupportedProfile: Boolean);
begin
  ACorpus := AConfig.Corpora[0];
  ACorpus.Discovery.SourceRoots[0].Path := PhysicalPath(ARoot);
  ACorpus.OutputDirectory := AOutput;
  if ASupportedProfile then begin
    AConfig.EmbeddingProfiles[0].ID := 'minilm-pinned';
    AConfig.EmbeddingProfiles[0].Embedding := MiniLmEmbeddingProfile;
    AConfig.EmbeddingProfiles[0].ModelFile :=
      ExpandFileName('assets/models/all-MiniLM-L6-v2/model_quantized.onnx');
    AConfig.EmbeddingProfiles[0].TokenizerFile :=
      ExpandFileName('assets/models/all-MiniLM-L6-v2/vocab.txt');
    ACorpus.EmbeddingProfileID := 'minilm-pinned';
  end;
end;

function SQLitePath: UTF8String;
begin
  Result := UTF8String(GetEnvironmentVariable('OPC_SQLITE_LIBRARY_PATH'));
  if Result = '' then Result := UTF8String(GetEnvironmentVariable('SQLITE_LIBRARY_PATH'));
  if Result = '' then Result := '/usr/lib/libsqlite3.dylib';
end;

function HasStage(const AOutput: UTF8String): Boolean;
var
  Search: TSearchRec;
begin
  Result := FindFirst(string(AOutput) + '.stage-*', faAnyFile, Search) = 0;
  if Result then FindClose(Search);
end;

procedure TPackBuilderTests.TestUnsupportedProfileDoesNotCreateOutputOrStage;
var
  Temp: TTemporaryArtifact;
  Config: TBuildConfig;
  Corpus: TBuildCorpus;
  Options: TPackBuildOptions;
  Output: UTF8String;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('repo/guide.md', '# Guide'#10);
    ForceDirectories(Temp.Directory + '/out');
    Config := LoadFixtureConfig;
    Output := UTF8String(Temp.Directory + '/out/manual');
    ConfigureTemporaryCorpus(Config, Corpus,
      UTF8String(Temp.Directory + '/repo'), Output, False);
    Options := Default(TPackBuildOptions);
    Options.OutputDirectory := PhysicalPath(Output);
    try
      BuildCorpusBundle(Config, Corpus, Options, nil);
    except
      on E: EOpcServiceError do begin
        AssertEquals('unsupported embedding has a typed error',
          Ord(secSemanticUnavailable), Ord(E.Code));
        AssertFalse('unsupported profile created no final directory',
          DirectoryExists(string(Output)));
        AssertFalse('unsupported profile created no stage', HasStage(Output));
        Exit;
      end;
    end;
    Fail('unsupported embedding profile was accepted');
  finally
    Temp.Free;
  end;
end;

procedure TPackBuilderTests.TestExistingOutputIsPreserved;
var
  Temp: TTemporaryArtifact;
  Config: TBuildConfig;
  Corpus: TBuildCorpus;
  Options: TPackBuildOptions;
  LibraryValue: ISQLiteLibrary;
  Output: UTF8String;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('repo/guide.md', '# Guide'#10);
    ForceDirectories(Temp.Directory + '/out/manual');
    Temp.WriteUtf8('out/manual/keep.txt', 'completed bundle');
    Config := LoadFixtureConfig;
    Output := UTF8String(Temp.Directory + '/out/manual');
    ConfigureTemporaryCorpus(Config, Corpus,
      UTF8String(Temp.Directory + '/repo'), Output, True);
    Options := Default(TPackBuildOptions);
    Options.OutputDirectory := PhysicalPath(Output);
    LibraryValue := LoadSQLiteLibrary(SQLitePath);
    try
      BuildCorpusBundle(Config, Corpus, Options, LibraryValue);
    except
      on E: EOpcCoreError do begin
        AssertEquals('existing bundle content is preserved', 'completed bundle',
          string(Temp.ReadUtf8('out/manual/keep.txt')));
        AssertFalse('existing output did not create a sibling stage', HasStage(Output));
        Exit;
      end;
    end;
    Fail('builder replaced an existing bundle output');
  finally
    Temp.Free;
  end;
end;

procedure TPackBuilderTests.TestCatalogFailureRemovesOnlyOwnedStage;
var
  Temp: TTemporaryArtifact;
  Config: TBuildConfig;
  Corpus: TBuildCorpus;
  Options: TPackBuildOptions;
  LibraryValue: ISQLiteLibrary;
  Hook: IBuildFaultInjector;
  Output: UTF8String;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('repo/guide.md', '# Guide'#10'text'#10);
    Temp.WriteUtf8('repo/readme.txt', 'plain text'#10);
    ForceDirectories(Temp.Directory + '/out');
    Config := LoadFixtureConfig;
    Output := UTF8String(Temp.Directory + '/out/manual');
    ConfigureTemporaryCorpus(Config, Corpus,
      UTF8String(Temp.Directory + '/repo'), Output, True);
    Options := Default(TPackBuildOptions);
    Options.OutputDirectory := PhysicalPath(Output);
    Hook := TFailCheckpoint.Create('after-catalog-write');
    Options.FaultInjector := Hook;
    LibraryValue := LoadSQLiteLibrary(SQLitePath);
    try
      BuildCorpusBundle(Config, Corpus, Options, LibraryValue);
    except
      on E: EInOutError do begin
        AssertEquals('failure comes from the injected disk-full point',
          'injected disk-full failure', E.Message);
        AssertFalse('failed build created no final directory',
          DirectoryExists(string(Output)));
        AssertFalse('owned staging directory was removed', HasStage(Output));
        Exit;
      end;
    end;
    Fail('injected catalog failure did not stop the build');
  finally
    Temp.Free;
  end;
end;

procedure TPackBuilderTests.TestRealModelPublicationFaultMatrix;
const
  CHECKPOINTS: array[0..7] of UTF8String = (
    'stage-created', 'database-created', 'after-catalog-write',
    'before-native-embedder', 'matrix-created', 'before-matrix-finalize',
    'manifest-written', 'before-publish');
var
  Temp: TTemporaryArtifact;
  Config: TBuildConfig;
  Corpus: TBuildCorpus;
  Options: TPackBuildOptions;
  LibraryValue: ISQLiteLibrary;
  Hook: IBuildFaultInjector;
  Output: UTF8String;
  I: SizeInt;
begin
  if GetEnvironmentVariable('OPC_RUN_PACK_FAULT_MATRIX') <> '1' then Exit;
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('repo/guide.md', '# Guide'#10'Text for one real passage.'#10);
    Temp.WriteUtf8('repo/plain.txt', 'Fetchable plain text.'#10);
    ForceDirectories(Temp.Directory + '/out/completed');
    Temp.WriteUtf8('out/completed/keep.txt', 'completed bundle');
    Config := LoadFixtureConfig;
    Output := UTF8String(Temp.Directory + '/out/seed');
    ConfigureTemporaryCorpus(Config, Corpus,
      UTF8String(Temp.Directory + '/repo'), Output, True);
    { The fault matrix targets builder/publication checkpoints. Keep its profile
      exact so failures do not depend on an optional ANN runtime. }
    Corpus.SearchProfile := spExact;
    LibraryValue := LoadSQLiteLibrary(SQLitePath);
    for I := Low(CHECKPOINTS) to High(CHECKPOINTS) do begin
      Output := UTF8String(Temp.Directory + '/out/fault-' + IntToStr(I));
      Options := Default(TPackBuildOptions);
      Options.OutputDirectory := PhysicalPath(Output);
      Hook := TFailCheckpoint.Create(CHECKPOINTS[I]);
      Options.FaultInjector := Hook;
      try
        BuildCorpusBundle(Config, Corpus, Options, LibraryValue);
      except
        on E: EInOutError do begin
          AssertEquals('expected checkpoint raised its fault',
            'injected disk-full failure', E.Message);
          AssertFalse('failed publication has no final path',
            DirectoryExists(string(Output)));
          AssertFalse('failed publication removed its owned stage',
            HasStage(Output));
          AssertEquals('completed sibling remains unchanged',
            'completed bundle', string(Temp.ReadUtf8('out/completed/keep.txt')));
          Continue;
        end;
      end;
      Fail('publication fault checkpoint did not stop the build: ' +
        string(CHECKPOINTS[I]));
    end;
  finally
    Temp.Free;
  end;
end;

procedure TPackBuilderTests.TestPassageQueueBackpressureAndAbort;
var
  Queue: TPassageWorkQueue;
  Item: TPassageWorkItem;
  Producer: TQueuePushThread;
begin
  Queue := TPassageWorkQueue.Create;
  Producer := nil;
  try
    Item := Default(TPassageWorkItem);
    AssertTrue('first batch enters queue', Queue.Push(Item));
    AssertTrue('second batch fills queue', Queue.Push(Item));
    Producer := TQueuePushThread.Create(Queue);
    Producer.Start;
    AssertEquals('producer starts', Ord(wrSignaled),
      Ord(Producer.Started.WaitFor(1000)));
    AssertEquals('producer waits while the queue is full', Ord(wrTimeout),
      Ord(Producer.Finished.WaitFor(20)));
    Queue.Abort;
    Producer.WaitFor;
    AssertEquals('abort releases blocked producer', Ord(wrSignaled),
      Ord(Producer.Finished.WaitFor(0)));
    AssertFalse('aborted push is rejected', Producer.ResultValue);
  finally
    FreeAndNil(Producer);
    Queue.Free;
  end;
end;

procedure TPackBuilderTests.TestPassageQueuePropagatesEmptyProducerError;
var
  Queue: TPassageWorkQueue;
  Raised: Boolean;
begin
  Queue := TPassageWorkQueue.Create;
  try
    Queue.Fail(secResourceLimitExceeded, '');
    Raised := False;
    try
      Queue.RaiseProducerError;
    except
      on E: EOpcServiceError do begin
        Raised := True;
        AssertEquals('empty producer error retains its code',
          Ord(secResourceLimitExceeded), Ord(E.Code));
      end;
    end;
    AssertTrue('empty producer error is propagated', Raised);
  finally
    Queue.Free;
  end;
end;

procedure TPackBuilderTests.TestRealModelPassageBatchFailureCleanup;
const
  CHECKPOINTS: array[0..1] of UTF8String = (
    'before-passage-embed', 'after-first-vector-row-before-sqlite');
var
  Temp: TTemporaryArtifact;
  Config: TBuildConfig;
  Corpus: TBuildCorpus;
  Options: TPackBuildOptions;
  LibraryValue: ISQLiteLibrary;
  Hook: IBuildFaultInjector;
  Output, LongText: UTF8String;
  I, J, Offset: SizeInt;
begin
  if GetEnvironmentVariable('OPC_RUN_PACK_FAULT_MATRIX') <> '1' then Exit;
  Temp := TTemporaryArtifact.Create;
  try
    LongText := StringOfChar(' ', 100000);
    for I := 0 to 19999 do begin
      Offset := I * 5 + 1;
      LongText[Offset] := 'w';
      LongText[Offset + 1] := 'o';
      LongText[Offset + 2] := 'r';
      LongText[Offset + 3] := 'd';
    end;
    Temp.WriteUtf8('repo/guide.md', '# Guide'#10 + LongText + #10);
    Temp.WriteUtf8('repo/plain.txt', 'plain text source'#10);
    Config := LoadFixtureConfig;
    ConfigureTemporaryCorpus(Config, Corpus,
      UTF8String(Temp.Directory + '/repo'), '', True);
    Corpus.SearchProfile := spExact;
    LibraryValue := LoadSQLiteLibrary(SQLitePath);
    for J := Low(CHECKPOINTS) to High(CHECKPOINTS) do begin
      Output := UTF8String(Temp.Directory + '/out/batch-fault-' + IntToStr(J));
      ForceDirectories(Temp.Directory + '/out');
      Options := Default(TPackBuildOptions);
      Options.OutputDirectory := PhysicalPath(Output);
      Hook := TFailCheckpoint.Create(CHECKPOINTS[J]);
      Options.FaultInjector := Hook;
      try
        BuildCorpusBundle(Config, Corpus, Options, LibraryValue);
      except
        on E: EInOutError do begin
          AssertEquals('batch checkpoint raised its injected error',
            'injected disk-full failure', E.Message);
          AssertFalse('consumer failure did not publish a final directory',
            DirectoryExists(string(Output)));
          AssertFalse('consumer failure drained producer and removed stage',
            HasStage(Output));
          Continue;
        end;
      end;
      Fail('passage batch fault checkpoint did not stop build: ' +
        string(CHECKPOINTS[J]));
    end;
  finally
    Temp.Free;
  end;
end;

initialization
  RegisterTest(TPackBuilderTests);

end.
