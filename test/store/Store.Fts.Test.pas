{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_fts_tests
notes:
  - this tests literal FTS queries, heading weights, scope, and stable ties
---
}
unit Store.Fts.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}
{$codepage utf8}

interface

uses
  fpcunit, testregistry;

type
  TStoreFtsTests = class(TTestCase)
  published
    procedure TestHeadingWeightAndStableRanking;
    procedure TestScopeFiltersBeforeTopK;
    procedure TestPlainTextOperatorsAndMetacharacters;
    procedure TestMissingScopeRowsAreRejected;
    procedure TestRestrictedScopeCrossesSqliteParameterBatches;
    procedure TestLongFtsCancellationPreservesTypedErrors;
    procedure TestReaderConstructorClosesAfterValidationFailure;
  end;

implementation

uses
  Classes, SysUtils, Core.TestDoubles, Store.TestDoubles, Opc.Core.Cancellation,
  Opc.Core.Errors,
  Opc.Core.Hash, Opc.Core.Interfaces, Opc.Core.Types, Opc.Store.SQLite.API,
  Opc.Store.SQLite.Reader, Opc.Store.SQLite.Writer;

type
  TProgressCancellation = class(TInterfacedObject, IOpcCancellationToken)
  private
    FTriggerCheck: Integer;
    FChecks: Integer;
    FErrorCode: TOpcServiceErrorCode;
  public
    constructor Create(ATriggerCheck: Integer; AErrorCode: TOpcServiceErrorCode);
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
    function CheckCount: Integer;
  end;

  TSQLiteSearchThread = class(TThread)
  private
    FIndex: ITextIndex;
    FCancellation: IOpcCancellationToken;
    FScope: TPassageScope;
    FErrorCode: TOpcServiceErrorCode;
    FResultCount: Integer;
  protected
    procedure Execute; override;
  public
    constructor Create(const AIndex: ITextIndex;
      const ACancellation: IOpcCancellationToken);
    property ErrorCode: TOpcServiceErrorCode read FErrorCode;
    property ResultCount: Integer read FResultCount;
  end;

  TThrowingProgressToken = class(TInterfacedObject, IOpcCancellationToken)
  private
    FChecks: Integer;
  public
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
  end;

  TThrowOnNthCheckCancellation = class(TInterfacedObject, IOpcCancellationToken)
  private
    FTriggerCheck: Integer;
    FChecks: Integer;
  public
    constructor Create(ATriggerCheck: Integer);
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
  end;

constructor TProgressCancellation.Create(ATriggerCheck: Integer;
  AErrorCode: TOpcServiceErrorCode);
begin
  inherited Create;
  FTriggerCheck := ATriggerCheck;
  FChecks := 0;
  FErrorCode := AErrorCode;
end;

function TProgressCancellation.IsCancelled: Boolean;
begin
  Result := InterlockedIncrement(FChecks) >= FTriggerCheck;
end;

function TProgressCancellation.CheckCount: Integer;
begin
  Result := InterlockedCompareExchange(FChecks, 0, 0);
end;

procedure TProgressCancellation.ThrowIfCancelled;
begin
  if not IsCancelled then Exit;
  if FErrorCode = secCancelled then raise EOpcCancelled.Create;
  raise EOpcServiceError.Create(FErrorCode, 'Test request deadline reached');
end;

constructor TSQLiteSearchThread.Create(const AIndex: ITextIndex;
  const ACancellation: IOpcCancellationToken);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FIndex := AIndex;
  FCancellation := ACancellation;
  FScope.IsRestricted := False;
  FScope.PassageIDs := nil;
  FErrorCode := secInternalError;
  FResultCount := -1;
end;

procedure TSQLiteSearchThread.Execute;
var
  Candidates: TTextCandidateArray;
begin
  try
    Candidates := FIndex.SearchCandidates('coffee', FScope, 1, FCancellation);
    FResultCount := Length(Candidates);
  except
    on E: EOpcServiceError do FErrorCode := E.Code;
  end;
end;

function TThrowingProgressToken.IsCancelled: Boolean;
begin
  Inc(FChecks);
  if FChecks >= 3 then raise Exception.Create('test callback fault');
  Result := False;
end;

procedure TThrowingProgressToken.ThrowIfCancelled;
begin
  if IsCancelled then raise EOpcCancelled.Create;
end;

constructor TThrowOnNthCheckCancellation.Create(ATriggerCheck: Integer);
begin
  inherited Create;
  FTriggerCheck := ATriggerCheck;
  FChecks := 0;
end;

function TThrowOnNthCheckCancellation.IsCancelled: Boolean;
begin
  Result := False;
end;

procedure TThrowOnNthCheckCancellation.ThrowIfCancelled;
begin
  Inc(FChecks);
  if FChecks >= FTriggerCheck then raise EOpcCancelled.Create;
end;

function OpenSample(Artifact: TTemporaryArtifact; const SqlLib: ISQLiteLibrary;
  out Document: TDocument; out Chunks: TTestChunkArray;
  out Passages: TPassageArray): TSQLiteStoreReader;
var
  Path: UTF8String;
begin
  Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'fts.sqlite');
  BuildSampleStore(SqlLib, Path, Document, Chunks, Passages);
  Result := TSQLiteStoreReader.Create(SqlLib, Path);
end;

procedure TStoreFtsTests.TestHeadingWeightAndStableRanking;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Reader: TSQLiteStoreReader;
  Document: TDocument;
  Chunks: TTestChunkArray;
  Passages: TPassageArray;
  Index: ITextIndex;
  Scope: TPassageScope;
  Candidates: TTextCandidateArray;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Reader := OpenSample(Artifact, SqlLib, Document, Chunks, Passages);
    try
      Index := Reader.TextIndex;
      Scope.IsRestricted := False;
      Scope.PassageIDs := nil;
      Candidates := Index.SearchCandidates('coffee', Scope, 10, nil);
      AssertEquals(2, Length(Candidates));
      AssertEquals('A heading match ranks above a body match',
        QWord(Passages[0].PassageID), QWord(Candidates[0].PassageID));
      AssertTrue('Public scores use higher-is-better order', Candidates[0].Score > Candidates[1].Score);
      AssertEquals(QWord(1), Candidates[0].Rank);
      AssertEquals(QWord(2), Candidates[1].Rank);
    finally
      Reader.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStoreFtsTests.TestScopeFiltersBeforeTopK;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Reader: TSQLiteStoreReader;
  Document: TDocument;
  Chunks: TTestChunkArray;
  Passages: TPassageArray;
  Index: ITextIndex;
  Scope: TPassageScope;
  Candidates: TTextCandidateArray;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Reader := OpenSample(Artifact, SqlLib, Document, Chunks, Passages);
    try
      Index := Reader.TextIndex;
      Scope.IsRestricted := True;
      SetLength(Scope.PassageIDs, 1);
      Scope.PassageIDs[0] := Passages[1].PassageID;
      Candidates := Index.SearchCandidates('coffee', Scope, 1, nil);
      AssertEquals(1, Length(Candidates));
      AssertEquals(QWord(Passages[1].PassageID), QWord(Candidates[0].PassageID));
    finally
      Reader.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStoreFtsTests.TestPlainTextOperatorsAndMetacharacters;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Reader: TSQLiteStoreReader;
  Document: TDocument;
  Chunks: TTestChunkArray;
  Passages: TPassageArray;
  Index: ITextIndex;
  Scope: TPassageScope;
  Candidates: TTextCandidateArray;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Reader := OpenSample(Artifact, SqlLib, Document, Chunks, Passages);
    try
      Index := Reader.TextIndex;
      Scope.IsRestricted := False;
      Scope.PassageIDs := nil;
      Candidates := Index.SearchCandidates('coffee AND guide', Scope, 10, nil);
      AssertEquals(1, Length(Candidates));
      AssertEquals(QWord(Passages[1].PassageID), QWord(Candidates[0].PassageID));
      Candidates := Index.SearchCandidates('Tea-red NEAR "quoted"', Scope, 10, nil);
      AssertEquals(1, Length(Candidates));
      AssertEquals(QWord(Passages[1].PassageID), QWord(Candidates[0].PassageID));
    finally
      Reader.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStoreFtsTests.TestMissingScopeRowsAreRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Reader: TSQLiteStoreReader;
  Document: TDocument;
  Chunks: TTestChunkArray;
  Passages: TPassageArray;
  Index: ITextIndex;
  Scope: TPassageScope;
  Raised: Boolean;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Reader := OpenSample(Artifact, SqlLib, Document, Chunks, Passages);
    try
      Index := Reader.TextIndex;
      Scope.IsRestricted := True;
      SetLength(Scope.PassageIDs, 1);
      Scope.PassageIDs[0] := 999999;
      Raised := False;
      try
        Index.SearchCandidates('coffee', Scope, 10, nil);
      except
        on E: EOpcServiceError do Raised := E.Code = secInvalidArguments;
      end;
      AssertTrue('A missing passage row cannot enter a search scope', Raised);
    finally
      Reader.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStoreFtsTests.TestRestrictedScopeCrossesSqliteParameterBatches;
const
  CPassageCount = 2401;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Writer: TSQLiteStoreWriter;
  Reader: TSQLiteStoreReader;
  Document: TDocument;
  Chunk: TChunk;
  Passage: TPassage;
  Scope, AllScope: TPassageScope;
  Candidates, Expected: TTextCandidateArray;
  Index: ITextIndex;
  Path: UTF8String;
  I: SizeInt;
  Token: IOpcCancellationToken;
  Raised: Boolean;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'large-scope.sqlite');
    Document := SampleDocument;
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    try
      Writer.WriteSource(Document);
      Scope.PassageIDs := nil;
      SetLength(Scope.PassageIDs, CPassageCount);
      Scope.IsRestricted := True;
      for I := 0 to CPassageCount - 1 do begin
        Chunk.SourceID := Document.SourceID;
        Chunk.Ordinal := I;
        Chunk.HeadingPath := nil;
        Chunk.LineStart := 1;
        Chunk.LineEnd := 1;
        Chunk.Text := 'section ' + UTF8String(IntToStr(I));
        Passage.Text := 'coffee';
        Chunk.ChunkID := ComputeChunkID(Document.SourceID, 'scope-test-v1',
          Chunk.HeadingPath, Chunk.LineStart, Chunk.Ordinal, Chunk.Text);
        Chunk.FrontMatterStatus := fmsAbsent;
        Chunk.FrontMatter := nil;
        Writer.WriteChunk(Chunk);
        Passage.ChunkID := Chunk.ChunkID;
        Passage.Ordinal := 0;
        Passage.LineStart := 1;
        Passage.LineEnd := 1;
        Passage.PassageID := ComputePassageID(Passage.ChunkID,
          Passage.Ordinal, Passage.Text);
        Passage.VectorRow := TOpcOptionalInt64.None;
        Scope.PassageIDs[I] := Passage.PassageID;
        Writer.WritePassage(Passage);
      end;
      Writer.FinalizeStore;
    finally
      Writer.Free;
    end;
    Reader := TSQLiteStoreReader.Create(SqlLib, Path);
    try
      Index := Reader.TextIndex;
      AllScope.IsRestricted := False;
      AllScope.PassageIDs := nil;
      Expected := Index.SearchCandidates('coffee', AllScope, 3, nil);
      Candidates := Index.SearchCandidates('coffee', Scope, 3, nil);
      AssertEquals(3, Length(Candidates));
      for I := 0 to High(Expected) do
        AssertEquals('restricted multi-batch top-k matches global ranking',
          QWord(Expected[I].PassageID), QWord(Candidates[I].PassageID));

      Token := TThrowOnNthCheckCancellation.Create(10);
      Raised := False;
      try
        Index.SearchCandidates('no-such-term', Scope, 1, Token);
      except
        on E: EOpcCancelled do Raised := True;
      end;
      AssertTrue('cancellation checks run between scope IDs', Raised);

      Token := TThrowOnNthCheckCancellation.Create(17);
      Raised := False;
      try
        Index.SearchCandidates('no-such-term', Scope, 1, Token);
      except
        on E: EOpcCancelled do Raised := True;
      end;
      AssertTrue('cancellation checks run between scope batches', Raised);
    finally
      Reader.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStoreFtsTests.TestReaderConstructorClosesAfterValidationFailure;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Path: UTF8String;
  Database: ISQLiteDatabase;
  Reader: TSQLiteStoreReader;
  Raised: Boolean;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'invalid-reader.sqlite');
    Database := OpenSQLiteDatabase(SqlLib, Path,
      SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_FULLMUTEX);
    Database.Execute('CREATE TABLE unrelated(value INTEGER)');
    Database.Close;
    Database := nil;
    Raised := False;
    try
      Reader := TSQLiteStoreReader.Create(SqlLib, Path);
      Reader.Free;
    except
      on E: EOpcCoreError do Raised := True;
    end;
    AssertTrue('invalid schema fails reader construction', Raised);
    Database := OpenSQLiteDatabase(SqlLib, Path,
      SQLITE_OPEN_READWRITE or SQLITE_OPEN_FULLMUTEX);
    Database.Execute('CREATE TABLE reopened(value INTEGER)');
    Database.Close;
    Database := nil;
  finally
    Database := nil;
    Artifact.Free;
  end;
end;

procedure TStoreFtsTests.TestLongFtsCancellationPreservesTypedErrors;
const
  CPassageCount = 12000;
  CCancelAtCheck = 15;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Writer: TSQLiteStoreWriter;
  Reader: TSQLiteStoreReader;
  Document: TDocument;
  Chunk: TChunk;
  Passage: TPassage;
  Scope: TPassageScope;
  Index: ITextIndex;
  Path: UTF8String;
  I: SizeInt;
  Token: IOpcCancellationToken;
  CancelRaised, DeadlineRaised, CallbackFailureRaised: Boolean;
  CancelObject: TProgressCancellation;
  SearchThread: TSQLiteSearchThread;
  Candidates: TTextCandidateArray;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'cancel-search.sqlite');
    Document := SampleDocument;
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    try
      Writer.WriteSource(Document);
      for I := 0 to CPassageCount - 1 do begin
        Chunk.SourceID := Document.SourceID;
        Chunk.Ordinal := I;
        Chunk.HeadingPath := nil;
        Chunk.LineStart := 1;
        Chunk.LineEnd := 1;
        Chunk.Text := 'coffee section ' + UTF8String(IntToStr(I));
        Chunk.ChunkID := ComputeChunkID(Document.SourceID, 'cancel-test-v1',
          Chunk.HeadingPath, Chunk.LineStart, Chunk.Ordinal, Chunk.Text);
        Chunk.FrontMatterStatus := fmsAbsent;
        Chunk.FrontMatter := nil;
        Writer.WriteChunk(Chunk);
        Passage.ChunkID := Chunk.ChunkID;
        Passage.Ordinal := 0;
        Passage.LineStart := 1;
        Passage.LineEnd := 1;
        Passage.Text := Chunk.Text;
        Passage.PassageID := ComputePassageID(Passage.ChunkID,
          Passage.Ordinal, Passage.Text);
        Passage.VectorRow := TOpcOptionalInt64.None;
        Writer.WritePassage(Passage);
      end;
      Writer.FinalizeStore;
    finally
      Writer.Free;
    end;
    Reader := TSQLiteStoreReader.Create(SqlLib, Path);
    try
      Index := Reader.TextIndex;
      Scope.IsRestricted := False;
      Scope.PassageIDs := nil;
      CancelObject := TProgressCancellation.Create(CCancelAtCheck, secCancelled);
      Token := CancelObject;
      CancelRaised := False;
      try
        Index.SearchCandidates('coffee', Scope, 1, Token);
      except
        on E: EOpcCancelled do CancelRaised := True;
      end;
      AssertTrue('SQLite progress interruption preserves cancellation', CancelRaised);

      CancelObject := TProgressCancellation.Create(CCancelAtCheck, secDeadlineExceeded);
      Token := CancelObject;
      DeadlineRaised := False;
      try
        Index.SearchCandidates('coffee', Scope, 1, Token);
      except
        on E: EOpcServiceError do DeadlineRaised := E.Code = secDeadlineExceeded;
      end;
      AssertTrue('SQLite progress interruption preserves deadline errors', DeadlineRaised);

      Token := TThrowingProgressToken.Create;
      CallbackFailureRaised := False;
      try
        Index.SearchCandidates('coffee', Scope, 1, Token);
      except
        on E: EOpcServiceError do
          CallbackFailureRaised := E.Code = secInternalError;
      end;
      AssertTrue('callback exceptions are mapped after returning from SQLite',
        CallbackFailureRaised);

      CancelObject := TProgressCancellation.Create(CCancelAtCheck, secCancelled);
      Token := CancelObject;
      SearchThread := TSQLiteSearchThread.Create(Index, Token);
      try
        SearchThread.Start;
        I := 0;
        while (CancelObject.CheckCount < 2) and (I < 1000) do begin
          Sleep(1);
          Inc(I);
        end;
        AssertTrue('concurrent cancellation reached the SQLite progress callback',
          CancelObject.CheckCount >= 2);
        Candidates := Index.SearchCandidates('coffee', Scope, 1, nil);
        AssertEquals('a concurrent search completes on the same index', 1,
          Length(Candidates));
        SearchThread.WaitFor;
        AssertEquals('one search keeps its cancellation result', Ord(secCancelled),
          Ord(SearchThread.ErrorCode));
      finally
        SearchThread.Free;
      end;
    finally
      Reader.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

initialization
  RegisterTest(TStoreFtsTests);

end.
