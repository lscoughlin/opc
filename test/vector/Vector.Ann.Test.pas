{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: ann_tests
notes:
  - this checks pinned USearch save, load, search, filtering, and concurrency
---
}
unit Vector.Ann.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TUsearchVectorTests = class(TTestCase)
  published
    procedure TestBuildLoadSearchAndExactRestrictedFallback;
    procedure TestUnsupportedOrCorruptArtifactsFailClosed;
    procedure TestSerializedHeaderVersionIsPinned;
    procedure TestBuilderRejectsDanglingOutputLink;
    procedure TestConcurrentReadQueries;
    procedure TestEmptyMatrixBuildsAndSearches;
  end;

implementation

uses
  BaseUnix, Classes, SysUtils, Unix, Core.TestDoubles, Opc.Core.Errors,
  Opc.Core.Interfaces, Opc.Core.Types, Opc.Vector.Matrix,
  Opc.Vector.Exact, Opc.Vector.Usearch, Opc.Vector.Usearch.API;

function ReadArtifactBytes(const APath: string): TBytes;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

function SameBytes(const ALeft, ARight: TBytes): Boolean;
begin
  if Length(ALeft) <> Length(ARight) then Exit(False);
  if Length(ALeft) = 0 then Exit(True);
  Result := CompareByte(ALeft[0], ARight[0], Length(ALeft)) = 0;
end;

type
  TSearchThread = class(TThread)
  private
    FIndex: IVectorIndex;
    FFailed: Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(const AIndex: IVectorIndex);
    property Failed: Boolean read FFailed;
  end;

function TestAPI: IUsearchAPI;
var
  Path: UTF8String;
begin
  Path := UTF8String(GetEnvironmentVariable('USEARCH_LIBRARY_PATH'));
  if Path = '' then
    raise EInOutError.Create('USEARCH_LIBRARY_PATH must name the pinned USearch library');
  Result := LoadUsearchLibrary(Path);
end;

function BuildMatrix(const ADirectory: string; out AIDs: TPassageIDArray): IVectorMatrix;
var
  Vectors: TEmbeddingBatch;
  Path: string;
begin
  SetLength(AIDs, 4);
  AIDs[0] := 100;
  AIDs[1] := 1;
  AIDs[2] := 50;
  AIDs[3] := 5;
  SetLength(Vectors, 4);
  SetLength(Vectors[0], 2);
  Vectors[0][0] := 1.0; Vectors[0][1] := 0.0;
  SetLength(Vectors[1], 2);
  Vectors[1][0] := 0.0; Vectors[1][1] := 1.0;
  SetLength(Vectors[2], 2);
  Vectors[2][0] := 0.70710677; Vectors[2][1] := 0.70710677;
  SetLength(Vectors[3], 2);
  Vectors[3][0] := -1.0; Vectors[3][1] := 0.0;
  Path := IncludeTrailingPathDelimiter(ADirectory) + 'vectors.f32';
  WriteCanonicalVectorMatrix(UTF8String(Path), 2, AIDs, Vectors);
  Result := OpenVectorMatrix(UTF8String(Path), 2, AIDs);
end;

function TestProfile: TAnnProfile;
begin
  Result.Engine := 'usearch';
  Result.Version := '2.21.0';
  Result.Metric := 'cosine';
  Result.ScalarType := 'float32';
  Result.SerializationCompatibility := OPC_USEARCH_SERIALIZATION_COMPATIBILITY;
  Result.Connectivity := 8;
  Result.ExpansionAdd := 32;
  Result.ExpansionSearch := 32;
end;

constructor TSearchThread.Create(const AIndex: IVectorIndex);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FIndex := AIndex;
  FFailed := False;
end;

procedure TSearchThread.Execute;
var
  Query: TSingleVector;
  Scope: TPassageScope;
  Candidates: TVectorCandidateArray;
  I: SizeInt;
begin
  try
    SetLength(Query, 2);
    Query[0] := 1.0; Query[1] := 0.0;
    Scope.IsRestricted := False;
    Scope.PassageIDs := nil;
    for I := 1 to 25 do begin
      Candidates := FIndex.SearchNearest(Query, Scope, 2, nil);
      if (Length(Candidates) <> 2) or (Candidates[0].PassageID <> 100) or
         (Candidates[1].PassageID <> 50) then begin
        FFailed := True;
        Exit;
      end;
    end;
  except
    FFailed := True;
  end;
end;

procedure TUsearchVectorTests.TestBuildLoadSearchAndExactRestrictedFallback;
var
  Artifact: TTemporaryArtifact;
  API: IUsearchAPI;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  Index: IVectorIndex;
  Profile: TAnnProfile;
  Query: TSingleVector;
  Scope: TPassageScope;
  Candidates: TVectorCandidateArray;
  AnnPath: string;
  BeforeBytes, AfterBytes: TBytes;
begin
  API := TestAPI;
  Artifact := TTemporaryArtifact.Create;
  try
    Matrix := BuildMatrix(Artifact.Directory, IDs);
    Profile := TestProfile;
    AnnPath := IncludeTrailingPathDelimiter(Artifact.Directory) + 'vectors.usearch';
    BuildUsearchIndex(API, Matrix, UTF8String(AnnPath), Profile);
    BeforeBytes := ReadArtifactBytes(AnnPath);
    Index := TUsearchVectorIndex.Create(API, UTF8String(AnnPath), Profile,
      Matrix, 100);
    SetLength(Query, 2);
    Query[0] := 1.0; Query[1] := 0.0;
    Scope.IsRestricted := False;
    Scope.PassageIDs := nil;
    Candidates := Index.SearchNearest(Query, Scope, 2, nil);
    AssertEquals(2, Length(Candidates));
    AssertEquals(QWord(100), QWord(Candidates[0].PassageID));
    AssertEquals(QWord(50), QWord(Candidates[1].PassageID));
    Scope.IsRestricted := True;
    SetLength(Scope.PassageIDs, 2);
    Scope.PassageIDs[0] := 1;
    Scope.PassageIDs[1] := 50;
    Candidates := Index.SearchNearest(Query, Scope, 2, nil);
    AssertEquals(2, Length(Candidates));
    AssertEquals(QWord(50), QWord(Candidates[0].PassageID));
    AssertEquals(QWord(1), QWord(Candidates[1].PassageID));
    AfterBytes := ReadArtifactBytes(AnnPath);
    AssertTrue('Read-only USearch views preserve artifact bytes',
      SameBytes(BeforeBytes, AfterBytes));
  finally
    Artifact.Free;
  end;
end;

procedure TUsearchVectorTests.TestSerializedHeaderVersionIsPinned;
var
  Artifact: TTemporaryArtifact;
  API: IUsearchAPI;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  Profile: TAnnProfile;
  Index: IVectorIndex;
  Path: string;
  Stream: TFileStream;
  VersionBytes: array[0..1] of Byte;
  Raised: Boolean;
begin
  API := TestAPI;
  Artifact := TTemporaryArtifact.Create;
  try
    Matrix := BuildMatrix(Artifact.Directory, IDs);
    Profile := TestProfile;
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'version.usearch';
    BuildUsearchIndex(API, Matrix, UTF8String(Path), Profile);
    Stream := TFileStream.Create(Path, fmOpenReadWrite);
    try
      Stream.Position := 49;
      VersionBytes[0] := 22;
      VersionBytes[1] := 0;
      Stream.WriteBuffer(VersionBytes, SizeOf(VersionBytes));
    finally
      Stream.Free;
    end;
    Raised := False;
    try Index := TUsearchVectorIndex.Create(API, UTF8String(Path), Profile,
      Matrix, 100);
    except on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt; end;
    AssertTrue('A non-pinned serialized file version fails closed', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TUsearchVectorTests.TestBuilderRejectsDanglingOutputLink;
var
  Artifact: TTemporaryArtifact;
  API: IUsearchAPI;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  Profile: TAnnProfile;
  Path: string;
  PathInfo: Stat;
  Raised: Boolean;
begin
  API := TestAPI;
  Artifact := TTemporaryArtifact.Create;
  try
    Matrix := BuildMatrix(Artifact.Directory, IDs);
    Profile := TestProfile;
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'dangling.usearch';
    AssertEquals(0, fpSymlink(PChar('missing-target'), PChar(Path)));
    Raised := False;
    try BuildUsearchIndex(API, Matrix, UTF8String(Path), Profile);
    except on E: EOpcCoreError do Raised := True; end;
    AssertTrue('The builder rejects a dangling output symlink', Raised);
    AssertEquals(0, fpLStat(PChar(Path), PathInfo));
    DeleteFile(Path);
  finally
    Artifact.Free;
  end;
end;

procedure TUsearchVectorTests.TestUnsupportedOrCorruptArtifactsFailClosed;
var
  Artifact: TTemporaryArtifact;
  API: IUsearchAPI;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  MatrixMismatch: IVectorMatrix;
  Profile: TAnnProfile;
  Index: IVectorIndex;
  Vectors3: TEmbeddingBatch;
  IDs3: TPassageIDArray;
  Path: string;
  Stream: TFileStream;
  Raised: Boolean;
  I: SizeInt;
begin
  API := TestAPI;
  Artifact := TTemporaryArtifact.Create;
  try
    Matrix := BuildMatrix(Artifact.Directory, IDs);
    Profile := TestProfile;
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'broken.usearch';
    Stream := TFileStream.Create(Path, fmCreate);
    try Stream.WriteBuffer('broken native index', 19);
    finally Stream.Free; end;
    Raised := False;
    try Index := TUsearchVectorIndex.Create(API, UTF8String(Path), Profile,
      Matrix, 100);
    except on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt; end;
    AssertTrue('A corrupt USearch file fails closed', Raised);

    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'valid.usearch';
    BuildUsearchIndex(API, Matrix, UTF8String(Path), Profile);
    Profile.Connectivity := 129;
    Raised := False;
    try Index := TUsearchVectorIndex.Create(API, UTF8String(Path), Profile,
      Matrix, 100);
    except on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt; end;
    AssertTrue('An out-of-range construction profile fails closed', Raised);
    Profile := TestProfile;
    Profile.Version := '2.20.0';
    Raised := False;
    try Index := TUsearchVectorIndex.Create(API, UTF8String(Path), Profile,
      Matrix, 100);
    except on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt; end;
    AssertTrue('An unsupported ANN profile version fails closed', Raised);
    Profile := TestProfile;
    Profile.SerializationCompatibility := 'other-format';
    Raised := False;
    try Index := TUsearchVectorIndex.Create(API, UTF8String(Path), Profile,
      Matrix, 100);
    except on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt; end;
    AssertTrue('An unsupported ANN serialization marker fails closed', Raised);
    Profile := TestProfile;
    IDs3 := Copy(IDs);
    SetLength(Vectors3, Length(IDs3));
    for I := 0 to High(Vectors3) do begin
      SetLength(Vectors3[I], 3);
      Vectors3[I][0] := 1.0;
      Vectors3[I][1] := 0.0;
      Vectors3[I][2] := 0.0;
    end;
    WriteCanonicalVectorMatrix(
      UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'vectors3.f32'),
      3, IDs3, Vectors3);
    MatrixMismatch := OpenVectorMatrix(
      UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'vectors3.f32'),
      3, IDs3);
    Raised := False;
    try Index := TUsearchVectorIndex.Create(API, UTF8String(Path), Profile,
      MatrixMismatch, 100);
    except on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt; end;
    AssertTrue('USearch construction metadata mismatch fails closed', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TUsearchVectorTests.TestConcurrentReadQueries;
const
  CThreadCount = 8;
var
  Artifact: TTemporaryArtifact;
  API: IUsearchAPI;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  Index: IVectorIndex;
  Profile: TAnnProfile;
  Threads: array[0..CThreadCount - 1] of TSearchThread;
  I: SizeInt;
  Path: string;
begin
  API := TestAPI;
  Artifact := TTemporaryArtifact.Create;
  try
    Matrix := BuildMatrix(Artifact.Directory, IDs);
    Profile := TestProfile;
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'concurrent.usearch';
    BuildUsearchIndex(API, Matrix, UTF8String(Path), Profile);
    Index := TUsearchVectorIndex.Create(API, UTF8String(Path), Profile,
      Matrix, 100);
    for I := 0 to CThreadCount - 1 do begin
      Threads[I] := TSearchThread.Create(Index);
      Threads[I].Start;
    end;
    for I := 0 to CThreadCount - 1 do begin
      Threads[I].WaitFor;
      AssertFalse('Concurrent USearch readers return stable results', Threads[I].Failed);
      Threads[I].Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TUsearchVectorTests.TestEmptyMatrixBuildsAndSearches;
var
  Artifact: TTemporaryArtifact;
  API: IUsearchAPI;
  IDs: TPassageIDArray;
  Vectors: TEmbeddingBatch;
  Matrix: IVectorMatrix;
  Index, Exact: IVectorIndex;
  Profile: TAnnProfile;
  Scope: TPassageScope;
  Query: TSingleVector;
  Candidates: TVectorCandidateArray;
  MatrixPath, AnnPath: string;
begin
  API := TestAPI;
  Artifact := TTemporaryArtifact.Create;
  try
    IDs := nil;
    Vectors := nil;
    MatrixPath := IncludeTrailingPathDelimiter(Artifact.Directory) + 'empty.f32';
    WriteCanonicalVectorMatrix(UTF8String(MatrixPath), 2, IDs, Vectors);
    Matrix := OpenVectorMatrix(UTF8String(MatrixPath), 2, IDs);
    Exact := TExactVectorIndex.Create(Matrix, 1);
    SetLength(Query, 2);
    Query[0] := 1.0; Query[1] := 0.0;
    Scope.IsRestricted := False;
    Scope.PassageIDs := nil;
    Candidates := Exact.SearchNearest(Query, Scope, 5, nil);
    AssertEquals(0, Length(Candidates));
    Profile := TestProfile;
    AnnPath := IncludeTrailingPathDelimiter(Artifact.Directory) + 'empty.usearch';
    BuildUsearchIndex(API, Matrix, UTF8String(AnnPath), Profile);
    Index := TUsearchVectorIndex.Create(API, UTF8String(AnnPath), Profile,
      Matrix, 1);
    Candidates := Index.SearchNearest(Query, Scope, 5, nil);
    AssertEquals(0, Length(Candidates));
  finally
    Artifact.Free;
  end;
end;

initialization
  RegisterTest(TUsearchVectorTests);

end.
