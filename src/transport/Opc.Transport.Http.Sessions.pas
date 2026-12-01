{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http_sessions
notes:
  - session leases keep active requests valid after removal from the registry
---
}
unit Opc.Transport.Http.Sessions;
{$mode delphi}{$H+}{$interfaces com}
interface
uses SysUtils, SyncObjs, Opc.Mcp.Dispatcher;
type
  IHttpSessionLease = interface
    ['{5DE36048-E695-4417-A9C0-C25B61E15455}']
    function Session: TMcpSession;
    function ID: UTF8String;
    function Identity: UTF8String;
    procedure Close;
  end;
  THttpSessionRegistry = class
  private
    FLock: TCriticalSection;
    FEntries: array of record Lease: IHttpSessionLease; LastUse: QWord; end;
    FMaximum, FRequests: SizeInt;
    FIdle: QWord;
    FClosed: Boolean;
    procedure Prune;
  public
    constructor Create(Maximum, Requests: SizeInt; IdleMilliseconds: QWord);
    destructor Destroy; override;
    function Add(const Identity: UTF8String): IHttpSessionLease;
    function Find(const ID, Identity: UTF8String): IHttpSessionLease;
    function Remove(const ID, Identity: UTF8String): Boolean;
    procedure Close;
  end;
function NewStatelessSession(MaximumRequests: SizeInt): IHttpSessionLease;
implementation
uses Classes, Opc.Transport.Http.Protocol;
type
  THttpSessionLease = class(TInterfacedObject, IHttpSessionLease)
    FSession: TMcpSession;
    FID, FIdentity: UTF8String;
    constructor Create(const AID, AIdentity: UTF8String; Requests: SizeInt);
    destructor Destroy; override;
    function Session: TMcpSession;
    function ID: UTF8String;
    function Identity: UTF8String;
    procedure Close;
  end;
constructor THttpSessionLease.Create(const AID, AIdentity: UTF8String; Requests: SizeInt);
begin inherited Create; FID := AID; FIdentity := AIdentity; FSession := TMcpSession.Create(Requests); end;
destructor THttpSessionLease.Destroy;
begin FSession.Free; inherited Destroy; end;
function THttpSessionLease.Session: TMcpSession;
begin Result := FSession; end;
function THttpSessionLease.ID: UTF8String;
begin Result := FID; end;
function THttpSessionLease.Identity: UTF8String;
begin Result := FIdentity; end;
procedure THttpSessionLease.Close;
begin FSession.Close; end;
function NewStatelessSession(MaximumRequests: SizeInt): IHttpSessionLease;
begin Result := THttpSessionLease.Create('','',MaximumRequests); end;
function RandomID: UTF8String;
const Hex: PAnsiChar = '0123456789abcdef';
var F: TFileStream; Bytes: array[0..31] of Byte; I: SizeInt;
begin
  F := TFileStream.Create('/dev/urandom',fmOpenRead or fmShareDenyNone);
  try F.ReadBuffer(Bytes,SizeOf(Bytes)); finally F.Free; end;
  SetLength(Result,64);
  for I := 0 to 31 do begin Result[2*I+1] := Hex[Bytes[I] shr 4]; Result[2*I+2] := Hex[Bytes[I] and 15]; end;
end;
constructor THttpSessionRegistry.Create(Maximum, Requests: SizeInt; IdleMilliseconds: QWord);
begin
  inherited Create;
  if (Maximum<1) or (Maximum>4096) or (Requests<1) or (IdleMilliseconds=0) then
    raise EArgumentException.Create('Invalid HTTP session limits');
  FLock := TCriticalSection.Create; FMaximum := Maximum; FRequests := Requests; FIdle := IdleMilliseconds;
end;
destructor THttpSessionRegistry.Destroy;
begin if FLock<>nil then Close; FLock.Free; inherited Destroy; end;
procedure THttpSessionRegistry.Prune;
var I, N: SizeInt; Now: QWord;
begin
  Now := GetTickCount64; N := 0;
  for I := 0 to High(FEntries) do
    if Now-FEntries[I].LastUse>=FIdle then FEntries[I].Lease.Close
    else begin if N<>I then FEntries[N] := FEntries[I]; Inc(N); end;
  SetLength(FEntries,N);
end;
function THttpSessionRegistry.Add(const Identity: UTF8String): IHttpSessionLease;
var N, I: SizeInt; ID: UTF8String; Collision: Boolean;
begin
  FLock.Acquire;
  try
    if FClosed then raise EHttpMcpError.Create(503,-32000,'Service is stopping');
    Prune; N := Length(FEntries);
    if N>=FMaximum then raise EHttpMcpError.Create(429,-32000,'Session limit reached');
    repeat
      ID := RandomID; Collision := False;
      for I := 0 to N-1 do if FEntries[I].Lease.ID=ID then Collision := True;
    until not Collision;
    Result := THttpSessionLease.Create(ID,Identity,FRequests);
    SetLength(FEntries,N+1); FEntries[N].Lease := Result; FEntries[N].LastUse := GetTickCount64;
  finally FLock.Release; end;
end;
function THttpSessionRegistry.Find(const ID, Identity: UTF8String): IHttpSessionLease;
var I: SizeInt;
begin
  Result := nil; FLock.Acquire;
  try
    if FClosed then Exit;
    Prune;
    for I := 0 to High(FEntries) do
      if (FEntries[I].Lease.ID=ID) and (FEntries[I].Lease.Identity=Identity) then begin
        FEntries[I].LastUse := GetTickCount64; Exit(FEntries[I].Lease);
      end;
  finally FLock.Release; end;
end;
function THttpSessionRegistry.Remove(const ID, Identity: UTF8String): Boolean;
var I, J: SizeInt;
begin
  Result := False; FLock.Acquire;
  try
    for I := 0 to High(FEntries) do
      if (FEntries[I].Lease.ID=ID) and (FEntries[I].Lease.Identity=Identity) then begin
        FEntries[I].Lease.Close;
        for J := I to High(FEntries)-1 do FEntries[J] := FEntries[J+1];
        SetLength(FEntries,Length(FEntries)-1); Exit(True);
      end;
  finally FLock.Release; end;
end;
procedure THttpSessionRegistry.Close;
var I: SizeInt;
begin
  FLock.Acquire;
  try FClosed := True; for I := 0 to High(FEntries) do FEntries[I].Lease.Close; FEntries := nil;
  finally FLock.Release; end;
end;
end.
