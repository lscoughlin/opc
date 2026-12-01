{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: cancellation
notes:
  - cancellation state is shared safely by reference-counted interfaces
---
}
unit Opc.Core.Cancellation;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

type
  IOpcCancellationToken = interface
    ['{C31B3E19-4B10-49AF-B2FD-3C26EC6D009A}']
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
  end;

  IOpcCancellationSource = interface
    ['{F83023AF-B27D-4788-9E38-8CA1CBDF6978}']
    function Token: IOpcCancellationToken;
    procedure Cancel;
  end;

procedure CreateCancellationSource(out ASource: IOpcCancellationSource;
  out AToken: IOpcCancellationToken);

implementation

uses
  SysUtils, SyncObjs, Opc.Core.Errors;

type
  TOpcCancellationState = class(TInterfacedObject,
    IOpcCancellationSource, IOpcCancellationToken)
  private
    FLock: TCriticalSection;
    FCancelled: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function Token: IOpcCancellationToken;
    procedure Cancel;
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
  end;

constructor TOpcCancellationState.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
end;

destructor TOpcCancellationState.Destroy;
begin
  FreeAndNil(FLock);
  inherited Destroy;
end;

function TOpcCancellationState.Token: IOpcCancellationToken;
begin
  Result := Self as IOpcCancellationToken;
end;

procedure TOpcCancellationState.Cancel;
begin
  FLock.Acquire;
  try
    FCancelled := True;
  finally
    FLock.Release;
  end;
end;

function TOpcCancellationState.IsCancelled: Boolean;
begin
  FLock.Acquire;
  try
    Result := FCancelled;
  finally
    FLock.Release;
  end;
end;

procedure TOpcCancellationState.ThrowIfCancelled;
begin
  if IsCancelled then raise EOpcCancelled.Create;
end;

procedure CreateCancellationSource(out ASource: IOpcCancellationSource;
  out AToken: IOpcCancellationToken);
var
  State: TOpcCancellationState;
begin
  State := TOpcCancellationState.Create;
  ASource := State as IOpcCancellationSource;
  AToken := State as IOpcCancellationToken;
end;

end.
