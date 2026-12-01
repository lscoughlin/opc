{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: passage_embedding_queue
notes:
  - holds at most two passage batches between tokenization and embedding
  - transfers producer errors to the single embedding consumer
---
}
unit Opc.Pack.PassageQueue;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  SyncObjs, Opc.Core.Errors, Opc.Core.Types;

type
  TPassageReference = record
    PassageID: TOpcPassageID;
    ChunkIndex: QWord;
    Ordinal: QWord;
  end;
  TPassageReferenceArray = array of TPassageReference;
  TPassageBatch = array of TPassage;
  TPassageWorkItem = record
    Inputs: TEmbeddingInputArray;
    Passages: TPassageBatch;
  end;

  TPassageWorkQueue = class
  private
    FLock: TCriticalSection;
    FItemsAvailable, FSpaceAvailable: TEvent;
    FItems: array[0..1] of TPassageWorkItem;
    FCount, FHead: SizeInt;
    FComplete, FAborted: Boolean;
    FHasError: Boolean;
    FErrorCode: TOpcServiceErrorCode;
    FErrorMessage: UTF8String;
  public
    constructor Create;
    destructor Destroy; override;
    function Push(const AItem: TPassageWorkItem): Boolean;
    function Pop(out AItem: TPassageWorkItem): Boolean;
    procedure Complete;
    procedure Fail(ACode: TOpcServiceErrorCode; const AMessage: UTF8String);
    procedure Abort;
    procedure RaiseProducerError;
  end;

implementation

constructor TPassageWorkQueue.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FItemsAvailable := TEvent.Create(nil, True, False, '');
  FSpaceAvailable := TEvent.Create(nil, True, True, '');
  FErrorCode := secInternalError;
end;

destructor TPassageWorkQueue.Destroy;
begin
  FItemsAvailable.Free;
  FSpaceAvailable.Free;
  FLock.Free;
  inherited Destroy;
end;

function TPassageWorkQueue.Push(const AItem: TPassageWorkItem): Boolean;
var Tail: SizeInt;
begin
  repeat
    FLock.Acquire;
    try
      if FAborted then Exit(False);
      if FCount < Length(FItems) then begin
        Tail := (FHead + FCount) mod Length(FItems);
        FItems[Tail] := AItem;
        Inc(FCount);
        FItemsAvailable.SetEvent;
        if FCount = Length(FItems) then FSpaceAvailable.ResetEvent;
        Exit(True);
      end;
      FSpaceAvailable.ResetEvent;
    finally
      FLock.Release;
    end;
    FSpaceAvailable.WaitFor(INFINITE);
  until False;
end;

function TPassageWorkQueue.Pop(out AItem: TPassageWorkItem): Boolean;
begin
  repeat
    FLock.Acquire;
    try
      if FCount > 0 then begin
        AItem := FItems[FHead];
        FItems[FHead] := Default(TPassageWorkItem);
        FHead := (FHead + 1) mod Length(FItems);
        Dec(FCount);
        FSpaceAvailable.SetEvent;
        if FCount = 0 then FItemsAvailable.ResetEvent;
        Exit(True);
      end;
      if FAborted or FComplete then Exit(False);
      FItemsAvailable.ResetEvent;
    finally
      FLock.Release;
    end;
    FItemsAvailable.WaitFor(INFINITE);
  until False;
end;

procedure TPassageWorkQueue.Complete;
begin
  FLock.Acquire;
  try
    FComplete := True;
    FItemsAvailable.SetEvent;
  finally
    FLock.Release;
  end;
end;

procedure TPassageWorkQueue.Fail(ACode: TOpcServiceErrorCode;
  const AMessage: UTF8String);
begin
  FLock.Acquire;
  try
    FErrorCode := ACode;
    FErrorMessage := AMessage;
    FHasError := True;
    FComplete := True;
    FItemsAvailable.SetEvent;
    FSpaceAvailable.SetEvent;
  finally
    FLock.Release;
  end;
end;

procedure TPassageWorkQueue.Abort;
begin
  FLock.Acquire;
  try
    FAborted := True;
    FItemsAvailable.SetEvent;
    FSpaceAvailable.SetEvent;
  finally
    FLock.Release;
  end;
end;

procedure TPassageWorkQueue.RaiseProducerError;
begin
  FLock.Acquire;
  try
    if FHasError then
      raise EOpcServiceError.Create(FErrorCode, string(FErrorMessage));
  finally
    FLock.Release;
  end;
end;

end.
