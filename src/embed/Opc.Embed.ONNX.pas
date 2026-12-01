{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: onnx_embedder
notes:
  - this owns one ONNX session with one bounded inference at a time
  - one persistent watchdog thread can terminate a cancelled native run
---
}
unit Opc.Embed.ONNX;

{$mode delphi}{$H+}
{$interfaces com}
{$linklib opc_onnx_bridge}

interface

uses
  Classes, SyncObjs, Opc.Core.Interfaces, Opc.Core.Types, Opc.Core.Cancellation,
  Opc.Embed.Profile, Opc.Embed.WordPiece;

type
  TOpcOnnxSession = Pointer;

  TOpcOnnxEmbedder = class(TInterfacedObject, IEmbedder)
  private
    FAssets: TOpcEmbeddingAssets;
    FTokenizer: TWordPieceTokenizer;
    FProfile: TEmbeddingProfile;
    FSession: TOpcOnnxSession;
    FAdmission: TEvent;
    FAdmissionLock: TCriticalSection;
    FWatchLock: TCriticalSection;
    FWatchdog: TThread;
    FBusy, FActive, FStopping: Boolean;
    FCancelIssued, FDeadlineExpired: Boolean;
    FStartedAt: QWord;
    FActiveToken: IOpcCancellationToken;
    function RunTexts(const ATexts: array of UTF8String; AAllowTruncate: Boolean;
      const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
    procedure Acquire(const ACancellation: IOpcCancellationToken);
    procedure ReleaseAdmission;
    procedure StartWatch(const ACancellation: IOpcCancellationToken);
    function StopWatch: Boolean;
    procedure PollWatchdog;
  public
    { Asset ownership transfers only after successful construction. }
    constructor Create(AAssets: TOpcEmbeddingAssets;
      const AProfile: TEmbeddingProfile);
    destructor Destroy; override;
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
  SysUtils, Math, Opc.Core.Errors;

const
  MAX_BATCH = 64;
  MAX_SEQUENCE = 512;
  MAX_CALL_INPUT_BYTES = 4 * 1024 * 1024;
  INFERENCE_TIMEOUT_MS = 60000;
  CANCEL_POLL_MS = 5;

type
  TNativeWatchdog = class(TThread)
  private
    FOwner: TOpcOnnxEmbedder;
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TOpcOnnxEmbedder);
  end;

function OpcOnnxCreate(ARuntimePath, AModelPath: PAnsiChar;
  out ASession: TOpcOnnxSession; AError: PAnsiChar;
  AErrorCapacity: SizeUInt): LongInt; cdecl;
  external 'opc_onnx_bridge' name 'opc_onnx_create';
function OpcOnnxRun(ASession: TOpcOnnxSession; AInputIDs, AMask,
  ATokenTypes: PInt64; ABatch, ASequence: SizeUInt; AOutput: PSingle;
  AError: PAnsiChar; AErrorCapacity: SizeUInt): LongInt; cdecl;
  external 'opc_onnx_bridge' name 'opc_onnx_run';
function OpcOnnxCancel(ASession: TOpcOnnxSession; AError: PAnsiChar;
  AErrorCapacity: SizeUInt): LongInt; cdecl;
  external 'opc_onnx_bridge' name 'opc_onnx_cancel';
procedure OpcOnnxDestroy(ASession: TOpcOnnxSession); cdecl;
  external 'opc_onnx_bridge' name 'opc_onnx_destroy';

constructor TNativeWatchdog.Create(AOwner: TOpcOnnxEmbedder);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FOwner := AOwner;
  Start;
end;

procedure TNativeWatchdog.Execute;
begin
  while not Terminated do begin
    FOwner.PollWatchdog;
    Sleep(CANCEL_POLL_MS);
  end;
end;

constructor TOpcOnnxEmbedder.Create(AAssets: TOpcEmbeddingAssets;
  const AProfile: TEmbeddingProfile);
var
  Expected: TEmbeddingProfile;
  ErrorText: array[0..2047] of AnsiChar;
  RuntimeName, ModelName: UTF8String;
begin
  inherited Create;
  if AAssets = nil then
    raise EOpcServiceError.Create(secSemanticUnavailable, 'Embedding assets are required');
  Expected := MiniLmEmbeddingProfile;
  if not EmbeddingProfilesEqual(AProfile, Expected) then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Embedding profile differs from the pinned model profile');
  FProfile := AProfile;
  if (FProfile.Dimensions <> 384) or
     (FProfile.MaximumSequenceLength > MAX_SEQUENCE) or
     (FProfile.BatchSize = 0) or (FProfile.BatchSize > MAX_BATCH) then
    raise EOpcServiceError.Create(secInvalidArguments,
      'Embedding profile exceeds the ONNX bridge limits');
  FTokenizer := TWordPieceTokenizer.Create(AAssets.VocabularyPath,
    FProfile.TokenizerSha256, FProfile.DoBasicTokenize,
    FProfile.CleanText, FProfile.DoLowerCase, FProfile.StripAccents,
    FProfile.SplitOnPunctuation, FProfile.TokenizeChineseChars);
  if (FTokenizer.PadTokenID <> 0) or (FTokenizer.UnknownTokenID <> 100) or
     (FTokenizer.ClassTokenID <> 101) or
     (FTokenizer.SeparatorTokenID <> 102) or (FTokenizer.MaskTokenID <> 103) then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Tokenizer special token IDs differ from the pinned manifest');
  FAdmission := TEvent.Create(nil, True, True, '');
  FAdmissionLock := TCriticalSection.Create;
  FWatchLock := TCriticalSection.Create;
  FillChar(ErrorText, SizeOf(ErrorText), 0);
  RuntimeName := AAssets.RuntimePath;
  ModelName := AAssets.ModelPath;
  if OpcOnnxCreate(PAnsiChar(RuntimeName), PAnsiChar(ModelName), FSession,
      @ErrorText[0], SizeOf(ErrorText)) <> 0 then begin
    raise EOpcServiceError.Create(secSemanticUnavailable,
      'Cannot initialize the local ONNX session: ' + UTF8String(StrPas(@ErrorText[0])));
  end;
  FWatchdog := TNativeWatchdog.Create(Self);
  FAssets := AAssets;
end;

destructor TOpcOnnxEmbedder.Destroy;
begin
  if FWatchLock <> nil then begin
    FWatchLock.Acquire;
    try
      FStopping := True;
    finally
      FWatchLock.Release;
    end;
  end;
  if FWatchdog <> nil then begin
    FWatchdog.Terminate;
    FWatchdog.WaitFor;
    FWatchdog.Free;
  end;
  if FSession <> nil then OpcOnnxDestroy(FSession);
  FTokenizer.Free;
  FAssets.Free;
  FWatchLock.Free;
  FAdmissionLock.Free;
  FAdmission.Free;
  inherited Destroy;
end;

function TOpcOnnxEmbedder.Profile: TEmbeddingProfile;
begin
  Result := FProfile;
end;

procedure TOpcOnnxEmbedder.Acquire(const ACancellation: IOpcCancellationToken);
var
  WaitResult: TWaitResult;
  Acquired: Boolean;
begin
  repeat
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    WaitResult := FAdmission.WaitFor(10);
    Acquired := False;
    if WaitResult = wrSignaled then begin
      FAdmissionLock.Acquire;
      try
        if not FBusy then begin
          FBusy := True;
          FAdmission.ResetEvent;
          Acquired := True;
        end;
      finally
        FAdmissionLock.Release;
      end;
    end;
  until Acquired;
  if ACancellation <> nil then begin
    try ACancellation.ThrowIfCancelled;
    except ReleaseAdmission; raise; end;
  end;
end;

procedure TOpcOnnxEmbedder.ReleaseAdmission;
begin
  FAdmissionLock.Acquire;
  try
    FBusy := False;
    FAdmission.SetEvent;
  finally
    FAdmissionLock.Release;
  end;
end;

procedure TOpcOnnxEmbedder.StartWatch(const ACancellation: IOpcCancellationToken);
begin
  FWatchLock.Acquire;
  try
    FActiveToken := ACancellation;
    FStartedAt := GetTickCount64;
    FDeadlineExpired := False;
    FCancelIssued := False;
    FActive := True;
  finally
    FWatchLock.Release;
  end;
end;

function TOpcOnnxEmbedder.StopWatch: Boolean;
begin
  FWatchLock.Acquire;
  try
    Result := FDeadlineExpired;
    FActive := False;
    FActiveToken := nil;
  finally
    FWatchLock.Release;
  end;
end;

procedure TOpcOnnxEmbedder.PollWatchdog;
var
  Token: IOpcCancellationToken;
  ShouldCancel: Boolean;
  ErrorText: array[0..511] of AnsiChar;
  CancelResult: LongInt;
begin
  Token := nil;
  ShouldCancel := False;
  FWatchLock.Acquire;
  try
    if FStopping or not FActive or FCancelIssued then Exit;
    Token := FActiveToken;
    if GetTickCount64 - FStartedAt >= INFERENCE_TIMEOUT_MS then begin
      FDeadlineExpired := True;
      ShouldCancel := True;
    end else
      ShouldCancel := (Token <> nil) and Token.IsCancelled;
  finally
    FWatchLock.Release;
  end;
  if not ShouldCancel then Exit;
  FillChar(ErrorText, SizeOf(ErrorText), 0);
  CancelResult := OpcOnnxCancel(FSession, @ErrorText[0], SizeOf(ErrorText));
  if CancelResult <> 2 then begin
    FWatchLock.Acquire;
    try FCancelIssued := True;
    finally FWatchLock.Release; end;
  end;
end;

function TOpcOnnxEmbedder.RunTexts(const ATexts: array of UTF8String;
  AAllowTruncate: Boolean;
  const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
var
  StartAt, BatchCount, I, J, K, SequenceLength, TokenCount: SizeInt;
  InputBytes: QWord;
  Tokens: array of TOpcWordPieceResult;
  InputIDs, Masks, TokenTypes: array of Int64;
  NativeOutput: array of Single;
  ErrorText: array[0..2047] of AnsiChar;
  Status: LongInt;
  Deadline: Boolean;
  Sum, Norm, Value: Double;
  OutputAt, OutputIndex: SizeInt;
begin
  if Length(ATexts) > FProfile.BatchSize then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Embedding input count exceeds the profile batch limit');
  InputBytes := 0;
  for I := 0 to High(ATexts) do begin
    if QWord(Length(ATexts[I])) > MAX_CALL_INPUT_BYTES - InputBytes then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'Embedding input bytes exceed the call limit');
    Inc(InputBytes, QWord(Length(ATexts[I])));
  end;
  Result := nil;
  SetLength(Result, Length(ATexts));
  StartAt := 0;
  while StartAt < Length(ATexts) do begin
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    { This quantized graph changes activations when unrelated rows share a batch. }
    BatchCount := 1;
    SetLength(Tokens, BatchCount);
    SequenceLength := SizeInt(FProfile.MaximumSequenceLength);
    for I := 0 to BatchCount - 1 do begin
      Tokens[I] := FTokenizer.Tokenize(ATexts[StartAt + I]);
      TokenCount := Length(Tokens[I].TokenIDs);
      if TokenCount + 2 > FProfile.MaximumSequenceLength then begin
        if not AAllowTruncate or (FProfile.Truncation <> 'truncate_end') then
          raise EOpcServiceError.Create(secResourceLimitExceeded,
            'Encoded input exceeds the profile sequence length');
        TokenCount := SizeInt(FProfile.MaximumSequenceLength) - 2;
        SetLength(Tokens[I].TokenIDs, TokenCount);
        SetLength(Tokens[I].Spans, TokenCount);
      end;
    end;
    if (BatchCount > MAX_BATCH) or (SequenceLength > MAX_SEQUENCE) then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'Encoded batch exceeds the native bridge limits');
    SetLength(InputIDs, BatchCount * SequenceLength);
    SetLength(Masks, BatchCount * SequenceLength);
    SetLength(TokenTypes, BatchCount * SequenceLength);
    for I := 0 to BatchCount - 1 do begin
      OutputAt := I * SequenceLength;
      InputIDs[OutputAt] := FTokenizer.ClassTokenID;
      Masks[OutputAt] := 1;
      for J := 0 to High(Tokens[I].TokenIDs) do begin
        InputIDs[OutputAt + J + 1] := Tokens[I].TokenIDs[J];
        Masks[OutputAt + J + 1] := 1;
      end;
      InputIDs[OutputAt + Length(Tokens[I].TokenIDs) + 1] :=
        FTokenizer.SeparatorTokenID;
      Masks[OutputAt + Length(Tokens[I].TokenIDs) + 1] := 1;
    end;
    SetLength(NativeOutput, BatchCount * SequenceLength * FProfile.Dimensions);
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    Acquire(ACancellation);
    try
      StartWatch(ACancellation);
      FillChar(ErrorText, SizeOf(ErrorText), 0);
      Status := OpcOnnxRun(FSession, @InputIDs[0], @Masks[0], @TokenTypes[0],
        BatchCount, SequenceLength, @NativeOutput[0], @ErrorText[0], SizeOf(ErrorText));
      Deadline := StopWatch;
      if Deadline then
        raise EOpcServiceError.Create(secDeadlineExceeded,
          'Embedding inference exceeded its time limit');
      if ACancellation <> nil then ACancellation.ThrowIfCancelled;
      if Status <> 0 then
        raise EOpcServiceError.Create(secSemanticUnavailable,
          'The local ONNX inference failed: ' + UTF8String(StrPas(@ErrorText[0])));
      for OutputIndex := 0 to High(NativeOutput) do
        if IsNan(NativeOutput[OutputIndex]) or IsInfinite(NativeOutput[OutputIndex]) then
          raise EOpcServiceError.Create(secSemanticUnavailable,
            'The ONNX model returned a nonfinite value');
      for I := 0 to BatchCount - 1 do begin
        if ACancellation <> nil then ACancellation.ThrowIfCancelled;
        TokenCount := Length(Tokens[I].TokenIDs) + 2;
    SetLength(Result[StartAt + I], SizeInt(FProfile.Dimensions));
        Norm := 0;
        for K := 0 to SizeInt(FProfile.Dimensions) - 1 do begin
          Sum := 0;
          for J := 0 to TokenCount - 1 do begin
            OutputIndex := ((I * SequenceLength + J) * FProfile.Dimensions) + K;
            Sum := Sum + NativeOutput[OutputIndex];
          end;
          Value := Sum / TokenCount;
          Result[StartAt + I][K] := Value;
          Norm := Norm + Value * Value;
        end;
        if IsNan(Norm) or IsInfinite(Norm) or (Norm <= 1.0e-30) then
          raise EOpcServiceError.Create(secSemanticUnavailable,
            'The pooled ONNX vector has zero or invalid magnitude');
        Norm := Sqrt(Norm);
        for K := 0 to SizeInt(FProfile.Dimensions) - 1 do begin
          Result[StartAt + I][K] := Result[StartAt + I][K] / Norm;
          if IsNan(Result[StartAt + I][K]) or IsInfinite(Result[StartAt + I][K]) then
            raise EOpcServiceError.Create(secSemanticUnavailable,
              'The normalized ONNX vector is nonfinite');
        end;
      end;
    finally
      StopWatch;
      ReleaseAdmission;
    end;
    Inc(StartAt, BatchCount);
  end;
end;

function BuildDocumentText(const AProfile: TEmbeddingProfile;
  const AInput: TEmbeddingInput): UTF8String;
begin
  if AProfile.DocumentRecipe = '{heading}'#10'{body}' then
    Exit(AInput.Heading + #10 + AInput.Text);
  if AProfile.DocumentRecipe = '{heading}{separator}{body}' then
    Exit(AInput.Heading + AProfile.HeadingBodySeparator + AInput.Text);
  raise EOpcServiceError.Create(secBundleCorrupt,
    'Document embedding recipe is unsupported');
end;

function TOpcOnnxEmbedder.EmbedPassages(const AInputs: TEmbeddingInputArray;
  const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
var
  Texts: array of UTF8String;
  I: SizeInt;
begin
  SetLength(Texts, Length(AInputs));
  for I := 0 to High(AInputs) do Texts[I] := BuildDocumentText(FProfile, AInputs[I]);
  Result := RunTexts(Texts, False, ACancellation);
end;

function TOpcOnnxEmbedder.EmbedQueries(const AQueries: TQueryArray;
  const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
var
  Texts: array of UTF8String;
  I: SizeInt;
begin
  if FProfile.QueryRecipe <> '{query}' then
    raise EOpcServiceError.Create(secBundleCorrupt, 'Query embedding recipe is unsupported');
  SetLength(Texts, Length(AQueries));
  for I := 0 to High(AQueries) do Texts[I] := AQueries[I];
  Result := RunTexts(Texts, True, ACancellation);
end;

function TOpcOnnxEmbedder.EmbedQuery(const AQuery: UTF8String;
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
