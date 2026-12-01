{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http_response_ownership
notes:
  - the response guard records ownership before a write can fail
  - the detached channel permits an explicit abort after a deadline
---
}
unit Opc.Transport.Http.Response;
{$mode delphi}{$H+}{$interfaces com}
interface
uses SysUtils, Http2.Server;
type
  THttpResponseGuard = class(TInterfacedObject, IServerResponse)
  private
    FInner: IServerResponse;
    FStarted: Boolean;
    FChannel: IDuplexChannel;
  public
    constructor Create(const Inner: IServerResponse);
    procedure SendHeaders(const Status: Integer; const Headers: THeaderBlock; const EndStream: Boolean = False);
    procedure Write(const Data: TBytes); overload;
    procedure Write(const Buffer; const Count: Integer); overload;
    procedure SetBodyWriter(const Writer: IBodyWriter);
    procedure Finish;
    procedure RegisterCancelHook(const Hook: TCancelHook);
    function IsCancelled: Boolean;
    function StreamId: LongWord;
    function Detach: IDuplexChannel;
    property Started: Boolean read FStarted;
    property Channel: IDuplexChannel read FChannel;
  end;
implementation
constructor THttpResponseGuard.Create(const Inner: IServerResponse);
begin inherited Create; FInner := Inner; end;
procedure THttpResponseGuard.SendHeaders(const Status: Integer; const Headers: THeaderBlock; const EndStream: Boolean);
begin FStarted := True; FInner.SendHeaders(Status,Headers,EndStream); end;
procedure THttpResponseGuard.Write(const Data: TBytes);
begin FInner.Write(Data); end;
procedure THttpResponseGuard.Write(const Buffer; const Count: Integer);
begin FInner.Write(Buffer,Count); end;
procedure THttpResponseGuard.SetBodyWriter(const Writer: IBodyWriter);
begin FInner.SetBodyWriter(Writer); end;
procedure THttpResponseGuard.Finish;
begin FInner.Finish; end;
procedure THttpResponseGuard.RegisterCancelHook(const Hook: TCancelHook);
begin FInner.RegisterCancelHook(Hook); end;
function THttpResponseGuard.IsCancelled: Boolean;
begin if FChannel<>nil then Result := not FChannel.IsOpen else Result := FInner.IsCancelled; end;
function THttpResponseGuard.StreamId: LongWord;
begin Result := FInner.StreamId; end;
function THttpResponseGuard.Detach: IDuplexChannel;
begin FChannel := FInner.Detach; FStarted := True; Result := FChannel; end;
end.
