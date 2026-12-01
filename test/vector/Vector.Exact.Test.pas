{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: exact_vector_search_tests
notes:
  - this checks top-k ordering, scopes, cancellation, and search limits
---
}
unit Vector.Exact.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TExactVectorTests = class(TTestCase)
  published
    procedure TestCosineTopKUsesStablePassageTies;
    procedure TestRestrictedSearchAndEmptyScope;
    procedure TestCancellationAndRowBudget;
    procedure TestInvalidQueryAndScope;
  end;

implementation

uses
  Math, SysUtils, Core.TestDoubles, Opc.Core.Cancellation,
  Opc.Core.Errors, Opc.Core.Interfaces, Opc.Core.Types,
  Opc.Vector.Exact, Opc.Vector.Matrix;

function BuildMatrix(const ADirectory: string; out AIDs: TPassageIDArray): IVectorMatrix;
var
  Vectors: TEmbeddingBatch;
  Path: string;
begin
  SetLength(AIDs, 6);
  AIDs[0] := 50;
  AIDs[1] := 5;
  AIDs[2] := 30;
  AIDs[3] := 40;
  AIDs[4] := 10;
  AIDs[5] := 2;
  SetLength(Vectors, 6);
  SetLength(Vectors[0], 2);
  Vectors[0][0] := 1.0; Vectors[0][1] := 0.0;
  SetLength(Vectors[1], 2);
  Vectors[1][0] := 0.0; Vectors[1][1] := 1.0;
  SetLength(Vectors[2], 2);
  Vectors[2][0] := 0.70710677; Vectors[2][1] := 0.70710677;
  SetLength(Vectors[3], 2);
  Vectors[3][0] := -1.0; Vectors[3][1] := 0.0;
  SetLength(Vectors[4], 2);
  Vectors[4][0] := 1.0; Vectors[4][1] := 0.0;
  SetLength(Vectors[5], 2);
  Vectors[5][0] := 1.0; Vectors[5][1] := 0.0;
  Path := IncludeTrailingPathDelimiter(ADirectory) + 'exact.f32';
  WriteCanonicalVectorMatrix(UTF8String(Path), 2, AIDs, Vectors);
  Result := OpenVectorMatrix(UTF8String(Path), 2, AIDs);
end;

procedure TExactVectorTests.TestCosineTopKUsesStablePassageTies;
var
  Artifact: TTemporaryArtifact;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  Index: IVectorIndex;
  Query: TSingleVector;
  Scope: TPassageScope;
  Candidates: TVectorCandidateArray;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Matrix := BuildMatrix(Artifact.Directory, IDs);
    Index := TExactVectorIndex.Create(Matrix, 10);
    SetLength(Query, 2);
    Query[0] := 1.0; Query[1] := 0.0;
    Scope.IsRestricted := False;
    Scope.PassageIDs := nil;
    Candidates := Index.SearchNearest(Query, Scope, 3, nil);
    AssertEquals(3, Length(Candidates));
    AssertEquals(QWord(2), QWord(Candidates[0].PassageID));
    AssertEquals(QWord(10), QWord(Candidates[1].PassageID));
    AssertEquals(QWord(50), QWord(Candidates[2].PassageID));
    AssertEquals(0.0, Candidates[0].Distance, 0.000001);
    AssertTrue(Candidates[0].Distance <= Candidates[1].Distance);
    AssertEquals(QWord(2), Index.Dimensions);
  finally
    Artifact.Free;
  end;
end;

procedure TExactVectorTests.TestRestrictedSearchAndEmptyScope;
var
  Artifact: TTemporaryArtifact;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  Index: IVectorIndex;
  Query: TSingleVector;
  Scope: TPassageScope;
  Candidates: TVectorCandidateArray;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Matrix := BuildMatrix(Artifact.Directory, IDs);
    Index := TExactVectorIndex.Create(Matrix, 10);
    SetLength(Query, 2);
    Query[0] := 1.0; Query[1] := 0.0;
    Scope.IsRestricted := True;
    SetLength(Scope.PassageIDs, 2);
    Scope.PassageIDs[0] := 5;
    Scope.PassageIDs[1] := 30;
    Candidates := Index.SearchNearest(Query, Scope, 5, nil);
    AssertEquals(2, Length(Candidates));
    AssertEquals(QWord(30), QWord(Candidates[0].PassageID));
    AssertEquals(QWord(5), QWord(Candidates[1].PassageID));
    SetLength(Scope.PassageIDs, 0);
    Candidates := Index.SearchNearest(Query, Scope, 5, nil);
    AssertEquals(0, Length(Candidates));
  finally
    Artifact.Free;
  end;
end;

procedure TExactVectorTests.TestCancellationAndRowBudget;
var
  Artifact: TTemporaryArtifact;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  Index: IVectorIndex;
  Query: TSingleVector;
  Scope: TPassageScope;
  Source: IOpcCancellationSource;
  Token: IOpcCancellationToken;
  Raised, WasLimited: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Matrix := BuildMatrix(Artifact.Directory, IDs);
    Index := TExactVectorIndex.Create(Matrix, 2);
    SetLength(Query, 2);
    Query[0] := 1.0; Query[1] := 0.0;
    Scope.IsRestricted := False;
    Scope.PassageIDs := nil;
    WasLimited := False;
    try Index.SearchNearest(Query, Scope, 2, nil);
    except on E: EOpcServiceError do WasLimited := E.Code = secResourceLimitExceeded; end;
    AssertTrue('An over-budget exact scan fails clearly', WasLimited);
    CreateCancellationSource(Source, Token);
    Source.Cancel;
    Raised := False;
    try Index.SearchNearest(Query, Scope, 2, Token);
    except on E: EOpcCancelled do Raised := True; end;
    AssertTrue('A cancelled exact scan stops before reading rows', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TExactVectorTests.TestInvalidQueryAndScope;
var
  Artifact: TTemporaryArtifact;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  Index: IVectorIndex;
  Query: TSingleVector;
  Scope: TPassageScope;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Matrix := BuildMatrix(Artifact.Directory, IDs);
    Index := TExactVectorIndex.Create(Matrix, 10);
    SetLength(Query, 2);
    Query[0] := 0.0; Query[1] := 0.0;
    Scope.IsRestricted := False;
    Scope.PassageIDs := nil;
    Raised := False;
    try Index.SearchNearest(Query, Scope, 1, nil);
    except on E: EOpcServiceError do Raised := E.Code = secInvalidArguments; end;
    AssertTrue('A zero query vector is invalid', Raised);
    Query[0] := 1.0; Query[1] := 0.0;
    Scope.IsRestricted := True;
    SetLength(Scope.PassageIDs, 1);
    Scope.PassageIDs[0] := 99;
    Raised := False;
    try Index.SearchNearest(Query, Scope, 1, nil);
    except on E: EOpcServiceError do Raised := E.Code = secInvalidArguments; end;
    AssertTrue('An unknown passage in a scope is invalid', Raised);
  finally
    Artifact.Free;
  end;
end;

initialization
  RegisterTest(TExactVectorTests);

end.
