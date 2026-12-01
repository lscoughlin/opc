{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: deterministic_embedder
notes:
  - vectors are stable test values and are not model embeddings
  - this implementation does not read model assets or access the network
---
}
unit Opc.Embed.Stub;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  Opc.Core.Interfaces, Opc.Core.Types, Opc.Core.Cancellation;

type
  TOpcDeterministicEmbedder = class(TInterfacedObject, IEmbedder)
  private
    FProfile: TEmbeddingProfile;
    function VectorFor(const AText, AKind: UTF8String): TSingleVector;
  public
    constructor Create(const AProfile: TEmbeddingProfile);
    function Profile: TEmbeddingProfile;
    function EmbedPassages(const AInputs: TEmbeddingInputArray;
      const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
    function EmbedQueries(const AQueries: TQueryArray;
      const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
    function EmbedQuery(const AQuery: UTF8String;
      const ACancellation: IOpcCancellationToken): TSingleVector;
  end;

implementation

uses
  SysUtils, Math, Opc.Core.Errors, Opc.Core.Hash;

constructor TOpcDeterministicEmbedder.Create(const AProfile: TEmbeddingProfile);
begin
  inherited Create;
  if (AProfile.Dimensions = 0) or (AProfile.Dimensions > 4096) then
    raise EOpcServiceError.Create(secInvalidArguments,
      'Stub embedding dimensions are outside the supported range');
  FProfile := AProfile;
end;

function TOpcDeterministicEmbedder.Profile: TEmbeddingProfile;
begin
  Result := FProfile;
end;

function TOpcDeterministicEmbedder.VectorFor(const AText,
  AKind: UTF8String): TSingleVector;
var
  Block, I, ByteAt: SizeInt;
  Digest: TSha256Bytes;
  Sum, Norm: Double;
  Seed: UTF8String;
begin
  SetLength(Result, SizeInt(FProfile.Dimensions));
  Block := 0;
  I := 0;
  while I < Length(Result) do begin
    Seed := 'opc.test-embedder/1'#0 + AKind + #0 + AText + #0 + IntToStr(Block);
    Digest := Sha256Utf8(Seed);
    for ByteAt := 0 to High(Digest) do begin
      if I >= Length(Result) then Break;
      Result[I] := (Integer(Digest[ByteAt]) - 127.5) / 127.5;
      Inc(I);
    end;
    Inc(Block);
  end;
  Sum := 0;
  for I := 0 to High(Result) do Sum := Sum + Result[I] * Result[I];
  if Sum <= 1.0e-30 then
    raise EOpcServiceError.Create(secInternalError,
      'Deterministic embedder generated a zero vector');
  Norm := Sqrt(Sum);
  for I := 0 to High(Result) do Result[I] := Result[I] / Norm;
end;

function DocumentText(const AProfile: TEmbeddingProfile;
  const AInput: TEmbeddingInput): UTF8String;
begin
  if AProfile.DocumentRecipe = '{heading}'#10'{body}' then
    Exit(AInput.Heading + #10 + AInput.Text);
  if AProfile.DocumentRecipe = '{heading}{separator}{body}' then
    Exit(AInput.Heading + AProfile.HeadingBodySeparator + AInput.Text);
  raise EOpcServiceError.Create(secBundleCorrupt,
    'Document embedding recipe is unsupported');
end;

function TOpcDeterministicEmbedder.EmbedPassages(
  const AInputs: TEmbeddingInputArray;
  const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
var
  I: SizeInt;
begin
  SetLength(Result, Length(AInputs));
  for I := 0 to High(AInputs) do begin
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    Result[I] := VectorFor(DocumentText(FProfile, AInputs[I]), 'passage');
  end;
end;

function TOpcDeterministicEmbedder.EmbedQueries(const AQueries: TQueryArray;
  const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
var
  I: SizeInt;
begin
  if FProfile.QueryRecipe <> '{query}' then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Query embedding recipe is unsupported');
  SetLength(Result, Length(AQueries));
  for I := 0 to High(AQueries) do begin
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    Result[I] := VectorFor(AQueries[I], 'query');
  end;
end;

function TOpcDeterministicEmbedder.EmbedQuery(const AQuery: UTF8String;
  const ACancellation: IOpcCancellationToken): TSingleVector;
var
  Queries: TQueryArray;
  Batch: TEmbeddingBatch;
begin
  SetLength(Queries, 1);
  Queries[0] := AQuery;
  Batch := EmbedQueries(Queries, ACancellation);
  Result := Batch[0];
end;

end.
