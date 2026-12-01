{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: deterministic_embedder_tests
notes:
  - these tests use no model or ONNX Runtime asset
---
}
unit Embed.Stub.Test;

{$mode delphi}{$H+}

interface

uses
  fpcunit, testregistry, Opc.Core.Types, Opc.Core.Cancellation;

type
  TDeterministicEmbedderTests = class(TTestCase)
  published
    procedure RepeatsAreStableAndNormalized;
    procedure PassageAndQueryRecipesAreSeparate;
    procedure CancellationIsCheckedBetweenInputs;
  end;

implementation

uses
  SysUtils, Math, Opc.Embed.Profile, Opc.Embed.Stub, Opc.Core.Errors;

procedure TDeterministicEmbedderTests.RepeatsAreStableAndNormalized;
var
  Embedder: TOpcDeterministicEmbedder;
  First, Second: TSingleVector;
  I: SizeInt;
  Norm: Double;
begin
  Embedder := TOpcDeterministicEmbedder.Create(MiniLmEmbeddingProfile);
  try
    First := Embedder.EmbedQuery('same query', nil);
    Second := Embedder.EmbedQuery('same query', nil);
    AssertEquals(384, Length(First));
    Norm := 0;
    for I := 0 to High(First) do begin
      AssertEquals(First[I], Second[I], 0.0);
      Norm := Norm + First[I] * First[I];
    end;
    AssertEquals(1.0, Norm, 1.0e-5);
  finally
    Embedder.Free;
  end;
end;

procedure TDeterministicEmbedderTests.PassageAndQueryRecipesAreSeparate;
var
  Embedder: TOpcDeterministicEmbedder;
  Input: TEmbeddingInputArray;
  Queries: TQueryArray;
  Passages, QueryVectors: TEmbeddingBatch;
begin
  Embedder := TOpcDeterministicEmbedder.Create(MiniLmEmbeddingProfile);
  try
    SetLength(Input, 1);
    Input[0].Heading := 'heading';
    Input[0].Text := 'body';
    SetLength(Queries, 1);
    Queries[0] := 'heading'#10'body';
    Passages := Embedder.EmbedPassages(Input, nil);
    QueryVectors := Embedder.EmbedQueries(Queries, nil);
    AssertEquals(1, Length(Passages));
    AssertEquals(1, Length(QueryVectors));
    AssertFalse(Passages[0][0] = QueryVectors[0][0]);
  finally
    Embedder.Free;
  end;
end;

procedure TDeterministicEmbedderTests.CancellationIsCheckedBetweenInputs;
var
  Embedder: TOpcDeterministicEmbedder;
  Source: IOpcCancellationSource;
  Token: IOpcCancellationToken;
  Queries: TQueryArray;
  Cancelled: Boolean;
begin
  Embedder := TOpcDeterministicEmbedder.Create(MiniLmEmbeddingProfile);
  try
    SetLength(Queries, 2);
    Queries[0] := 'first';
    Queries[1] := 'second';
    CreateCancellationSource(Source, Token);
    Source.Cancel;
    Cancelled := False;
    try
      Embedder.EmbedQueries(Queries, Token);
    except
      on E: EOpcCancelled do Cancelled := True;
    end;
    AssertTrue('cancelled input must raise EOpcCancelled', Cancelled);
  finally
    Embedder.Free;
  end;
end;

initialization
  RegisterTest(TDeterministicEmbedderTests);

end.
