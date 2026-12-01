{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: retrieval_ranking_tests
notes:
  - verifies reciprocal-rank fusion and stable passage tie ordering
---
}
unit Retrieval.Ranking.Test;

{$mode delphi}{$H+}

interface

uses
  fpcunit, testregistry;

type
  TRetrievalRankingTests = class(TTestCase)
  published
    procedure TestHybridRrfAndStablePassageTies;
    procedure TestSingleModeUsesNativeScoreOrder;
  end;

implementation

uses
  Opc.Core.Types, Opc.Retrieval.Ranking;

procedure TRetrievalRankingTests.TestHybridRrfAndStablePassageTies;
var
  Text: TTextCandidateArray;
  Vector: TVectorCandidateArray;
  ResultValue: TRetrievalCandidateArray;
begin
  SetLength(Text, 2);
  Text[0].PassageID := 8;
  Text[0].Score := 10;
  Text[0].Rank := 1;
  Text[1].PassageID := 3;
  Text[1].Score := 9;
  Text[1].Rank := 2;
  SetLength(Vector, 2);
  Vector[0].PassageID := 3;
  Vector[0].Distance := 0.1;
  Vector[1].PassageID := 8;
  Vector[1].Distance := 0.2;
  ResultValue := FuseCandidates(Text, Vector, smHybrid, 60, 10);
  AssertEquals('both legs contribute to passage 3', 3,
    QWord(ResultValue[0].PassageID));
  AssertEquals('stable tie is passage identity ordered', 8,
    QWord(ResultValue[1].PassageID));
  AssertEquals('fused score uses one based ranks',
    1.0 / 61.0 + 1.0 / 62.0, ResultValue[0].Score, 1e-12);
end;

procedure TRetrievalRankingTests.TestSingleModeUsesNativeScoreOrder;
var
  Text: TTextCandidateArray;
  Vector: TVectorCandidateArray;
  ResultValue: TRetrievalCandidateArray;
begin
  Text := nil;
  SetLength(Vector, 2);
  Vector[0].PassageID := 4;
  Vector[0].Distance := 0.5;
  Vector[1].PassageID := 6;
  Vector[1].Distance := 0.1;
  ResultValue := FuseCandidates(Text, Vector, smVector, 60, 10);
  AssertEquals('closest vector has higher score', 6,
    QWord(ResultValue[0].PassageID));
  AssertEquals('single mode returns distance as negative score', -0.1,
    ResultValue[0].Score, 1e-7);
end;

initialization
  RegisterTest(TRetrievalRankingTests);

end.
