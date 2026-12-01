{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_lifecycle
notes:
  - request leases retain the catalog generation used by each request
  - shutdown rejects new leases and cancels active generation tokens
---
}
unit Opc.Runtime.Lifecycle;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  Opc.Core.Cancellation, Opc.Core.Interfaces, Opc.Runtime.Config,
  Opc.Runtime.Catalog;

type
  IRuntimeRequestLease = interface
    ['{F7B7DD96-D36B-4F20-9A0B-FD7B8A9E6B0B}']
    function Catalog: ICatalogGeneration;
    function CancellationToken: IOpcCancellationToken;
    function TryAcquireInference: Boolean;
    procedure ReleaseInference;
  end;

  IRuntimeLifecycle = interface
    ['{859B1B25-4191-4F93-8C7D-885F59778B8E}']
    function AcquireRequest(const ARequestCancellation: IOpcCancellationToken = nil): IRuntimeRequestLease;
    procedure Shutdown;
    function WaitForDrain(ATimeoutMs: QWord = 0): Boolean;
    function IsLive: Boolean;
    function IsReady: Boolean;
    function CurrentGeneration: ICatalogGeneration;
  end;

function CreateRuntimeLifecycle(const AConfig: TRuntimeConfig;
  const AFactory: IRuntimeResourceFactory): IRuntimeLifecycle;

implementation

uses
  SysUtils, SyncObjs, Opc.Core.Errors;

type
  ILeaseControl = interface
    ['{91F02375-0A65-4D42-B401-E659BCA90748}']
    function TryEnterRequest: Boolean;
    procedure LeaveRequest;
    function TryEnterInference: Boolean;
    procedure LeaveInference;
    function Token: IOpcCancellationToken;
    procedure Stop;
    function Counts(const ARequests, AInferences: QWord): Boolean;
    function Stopping: Boolean;
  end;

  TLeaseControl = class(TInterfacedObject, ILeaseControl)
  private
    FLock: TCriticalSection;
    FRequests, FInferences: QWord;
    FMaximumRequests, FMaximumInferences: QWord;
    FStopping: Boolean;
    FSource: IOpcCancellationSource;
    FToken: IOpcCancellationToken;
  public
    constructor Create(const ALimits: TRuntimeLimits);
    destructor Destroy; override;
    function TryEnterRequest: Boolean;
    procedure LeaveRequest;
    function TryEnterInference: Boolean;
    procedure LeaveInference;
    function Token: IOpcCancellationToken;
    procedure Stop;
    function Counts(const ARequests, AInferences: QWord): Boolean;
    function Stopping: Boolean;
  end;

  TRequestLease = class(TInterfacedObject, IRuntimeRequestLease)
  private
    FLock: TCriticalSection;
    FControl: ILeaseControl;
    FCatalog: ICatalogGeneration;
    FToken: IOpcCancellationToken;
    FInferenceHeld: Boolean;
  public
    constructor Create(const AControl: ILeaseControl;
      const ACatalog: ICatalogGeneration;
      const AToken: IOpcCancellationToken);
    destructor Destroy; override;
    function Catalog: ICatalogGeneration;
    function CancellationToken: IOpcCancellationToken;
    function TryAcquireInference: Boolean;
    procedure ReleaseInference;
  end;

  TCombinedCancellationToken = class(TInterfacedObject, IOpcCancellationToken)
  private
    FShutdownToken, FRequestToken: IOpcCancellationToken;
    FStartedAt, FTimeoutMs: QWord;
  public
    constructor Create(const AShutdownToken, ARequestToken: IOpcCancellationToken;
      ATimeoutMs: QWord);
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
  end;

  TRuntimeLifecycle = class(TInterfacedObject, IRuntimeLifecycle)
  private
    FLock: TCriticalSection;
    FConfig: TRuntimeConfig;
    FFactory: IRuntimeResourceFactory;
    FControlIntf: ILeaseControl;
    FCurrent: ICatalogGeneration;
    FStopping: Boolean;
  public
    constructor Create(const AConfig: TRuntimeConfig;
      const AFactory: IRuntimeResourceFactory);
    destructor Destroy; override;
    function AcquireRequest(const ARequestCancellation: IOpcCancellationToken = nil): IRuntimeRequestLease;
    procedure Shutdown;
    function WaitForDrain(ATimeoutMs: QWord): Boolean;
    function IsLive: Boolean;
    function IsReady: Boolean;
    function CurrentGeneration: ICatalogGeneration;
  end;

constructor TLeaseControl.Create(const ALimits: TRuntimeLimits);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FMaximumRequests := ALimits.MaxInFlight;
  FMaximumInferences := ALimits.MaxInferenceInFlight;
  CreateCancellationSource(FSource, FToken);
end;

destructor TLeaseControl.Destroy;
begin
  FSource := nil;
  FToken := nil;
  FLock.Free;
  inherited Destroy;
end;

function TLeaseControl.TryEnterRequest: Boolean;
begin
  FLock.Acquire;
  try
    Result := not FStopping and (FRequests < FMaximumRequests);
    if Result then Inc(FRequests);
  finally
    FLock.Release;
  end;
end;

procedure TLeaseControl.LeaveRequest;
begin
  FLock.Acquire;
  try
    if FRequests > 0 then Dec(FRequests);
  finally
    FLock.Release;
  end;
end;

function TLeaseControl.TryEnterInference: Boolean;
begin
  FLock.Acquire;
  try
    Result := not FStopping and (FInferences < FMaximumInferences);
    if Result then Inc(FInferences);
  finally
    FLock.Release;
  end;
end;

procedure TLeaseControl.LeaveInference;
begin
  FLock.Acquire;
  try
    if FInferences > 0 then Dec(FInferences);
  finally
    FLock.Release;
  end;
end;

function TLeaseControl.Token: IOpcCancellationToken;
begin Result := FToken end;

procedure TLeaseControl.Stop;
begin
  FLock.Acquire;
  try
    FStopping := True;
  finally
    FLock.Release;
  end;
  FSource.Cancel;
end;

function TLeaseControl.Counts(const ARequests, AInferences: QWord): Boolean;
begin
  FLock.Acquire;
  try
    Result := (FRequests = ARequests) and (FInferences = AInferences);
  finally
    FLock.Release;
  end;
end;

function TLeaseControl.Stopping: Boolean;
begin
  FLock.Acquire;
  try Result := FStopping finally FLock.Release end;
end;

constructor TRequestLease.Create(const AControl: ILeaseControl;
  const ACatalog: ICatalogGeneration;
  const AToken: IOpcCancellationToken);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FControl := AControl;
  FCatalog := ACatalog;
  FToken := AToken;
end;

destructor TRequestLease.Destroy;
begin
  if FControl <> nil then begin
    ReleaseInference;
    FControl.LeaveRequest;
  end;
  FCatalog := nil;
  FToken := nil;
  FControl := nil;
  FLock.Free;
  inherited Destroy;
end;

function TRequestLease.Catalog: ICatalogGeneration;
begin Result := FCatalog end;

function TRequestLease.CancellationToken: IOpcCancellationToken;
begin Result := FToken end;

function TRequestLease.TryAcquireInference: Boolean;
begin
  FToken.ThrowIfCancelled;
  FLock.Acquire;
  try
    if FInferenceHeld then Exit(True);
    Result := FControl.TryEnterInference;
    FInferenceHeld := Result;
  finally
    FLock.Release;
  end;
end;

procedure TRequestLease.ReleaseInference;
begin
  if FLock = nil then Exit;
  FLock.Acquire;
  try
    if FInferenceHeld then begin
      FInferenceHeld := False;
      FControl.LeaveInference;
    end;
  finally
    FLock.Release;
  end;
end;

constructor TCombinedCancellationToken.Create(const AShutdownToken,
  ARequestToken: IOpcCancellationToken; ATimeoutMs: QWord);
begin
  inherited Create;
  FShutdownToken := AShutdownToken;
  FRequestToken := ARequestToken;
  FStartedAt := GetTickCount64;
  FTimeoutMs := ATimeoutMs;
end;

function TCombinedCancellationToken.IsCancelled: Boolean;
begin
  Result := ((GetTickCount64 - FStartedAt) >= FTimeoutMs) or FShutdownToken.IsCancelled or
    ((FRequestToken <> nil) and FRequestToken.IsCancelled);
end;

procedure TCombinedCancellationToken.ThrowIfCancelled;
begin
  if (GetTickCount64 - FStartedAt) >= FTimeoutMs then
    raise EOpcServiceError.Create(secDeadlineExceeded, 'Request deadline reached');
  if FShutdownToken.IsCancelled then FShutdownToken.ThrowIfCancelled;
  if (FRequestToken <> nil) then FRequestToken.ThrowIfCancelled;
end;

constructor TRuntimeLifecycle.Create(const AConfig: TRuntimeConfig;
  const AFactory: IRuntimeResourceFactory);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  ValidateRuntimeConfig(AConfig);
  FConfig := AConfig;
  FConfig.Indexes := Copy(AConfig.Indexes);
  FConfig.Models := Copy(AConfig.Models);
  FFactory := AFactory;
  FControlIntf := TLeaseControl.Create(AConfig.Limits);
  FCurrent := BuildCatalogGeneration(FConfig, 1, FFactory);
end;

destructor TRuntimeLifecycle.Destroy;
begin
  Shutdown;
  FCurrent := nil;
  FFactory := nil;
  FControlIntf := nil;
  FLock.Free;
  inherited Destroy;
end;

function TRuntimeLifecycle.AcquireRequest(
  const ARequestCancellation: IOpcCancellationToken): IRuntimeRequestLease;
var
  Current: ICatalogGeneration;
  RequestToken: IOpcCancellationToken;
begin
  FLock.Acquire;
  try
    if FStopping or (FCurrent = nil) then
      raise EOpcServiceError.Create(secSemanticUnavailable,
        'Runtime catalog is not ready');
    if not FControlIntf.TryEnterRequest then
      raise EOpcServiceError.Create(secOverloaded,
        'Runtime request capacity is full');
    Current := FCurrent;
  finally
    FLock.Release;
  end;
  try
    RequestToken := TCombinedCancellationToken.Create(FControlIntf.Token,
      ARequestCancellation, FConfig.Limits.RequestTimeoutMs);
    RequestToken.ThrowIfCancelled;
    Result := TRequestLease.Create(FControlIntf, Current,
      RequestToken);
  except
    FControlIntf.LeaveRequest;
    raise;
  end;
end;

procedure TRuntimeLifecycle.Shutdown;
begin
  if FLock = nil then begin
    FStopping := True;
    if FControlIntf <> nil then FControlIntf.Stop;
    Exit;
  end;
  FLock.Acquire;
  try
    if FStopping then Exit;
    FStopping := True;
    FCurrent := nil;
  finally
    FLock.Release;
  end;
  if FControlIntf <> nil then FControlIntf.Stop;
end;

function TRuntimeLifecycle.WaitForDrain(ATimeoutMs: QWord): Boolean;
var
  StartAt, NowAt: QWord;
begin
  if ATimeoutMs = 0 then ATimeoutMs := FConfig.Limits.ShutdownDrainTimeoutMs;
  if FControlIntf = nil then Exit(True);
  StartAt := GetTickCount64;
  repeat
    if FControlIntf.Counts(0, 0) then Exit(True);
    Sleep(5);
    NowAt := GetTickCount64;
  until (NowAt - StartAt) >= ATimeoutMs;
  Result := FControlIntf.Counts(0, 0);
end;

function TRuntimeLifecycle.IsLive: Boolean;
begin
  FLock.Acquire;
  try Result := not FStopping finally FLock.Release end;
end;

function TRuntimeLifecycle.IsReady: Boolean;
var
  Current: ICatalogGeneration;
begin
  FLock.Acquire;
  try
    Current := FCurrent;
    Result := not FStopping and (Current <> nil);
    if Result and (FConfig.SemanticReadiness = rsrRequired) then
      Result := Current.IsReadyForSemantic;
  finally
    FLock.Release;
  end;
end;

function TRuntimeLifecycle.CurrentGeneration: ICatalogGeneration;
begin
  FLock.Acquire;
  try Result := FCurrent finally FLock.Release end;
end;

function CreateRuntimeLifecycle(const AConfig: TRuntimeConfig;
  const AFactory: IRuntimeResourceFactory): IRuntimeLifecycle;
begin
  Result := TRuntimeLifecycle.Create(AConfig, AFactory);
end;

end.
