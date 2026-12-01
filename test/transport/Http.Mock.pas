{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http_test_mocks
notes:
  - these mocks capture handler requests and responses without sockets
---
}
unit Http.Mock;
{$mode delphi}{$H+}{$interfaces com}
interface
uses Classes, SysUtils, streamex, Http2.Server, Http2.Server.Duplex, Opc.Core.Interfaces, Opc.Core.Types,
  Opc.Transport.Http;
type
  TMockRequest = class(TInterfacedObject, IServerRequest)
  private FMethod, FPath, FPrincipal: string; FBody: UTF8String; FRead: Boolean;
    FReadDelayMilliseconds: Cardinal;
  public HeadersValue: THeaderBlock; Cancelled: Boolean;
    ClientCertificateValue: IClientCertificate;
    constructor Create(const AMethod, APath: string; const AHeaders: THeaderBlock;
      const ABody: UTF8String = ''; const AReadDelayMilliseconds: Cardinal = 0);
    function Method: string; function Scheme: string; function Authority: string;
    function Path: string; function Headers: THeaderBlock;
    function Read(var ABuffer; const ACount: Integer): Integer;
    function ReadChunk(const ABuffer: TStream): Boolean; function BodyIsComplete: Boolean;
    function GetStream: TStream; function GetStreamReader: TStreamReader;
    function IsCancelled: Boolean; function StreamId: LongWord;
    function GetPrincipal: string; procedure SetPrincipal(const AValue: string);
    function GetClientCertificate: IClientCertificate;
  end;
  TMockChannel = class(TInterfacedObject, IDuplexChannel)
  public
    SendResults: array of TSendResult; SendCount, CloseCount: Integer;
    AlwaysFull: Boolean; LastCloseMode: TChannelClose;
    LastEventBytes: TBytes; ResponseStatus: Integer; ResponseHeaders: THeaderBlock;
    function Send(const AData: TBytes): TSendResult; procedure Close(const AMode: TChannelClose);
    function IsOpen: Boolean; function State: TChannelState; function QueuedBytes: Int64;
    procedure SetSink(const ASink: IChannelSink); procedure ReturnCredit(const ACount: Int64);
    procedure Complete(const AStatus: Integer; const AHeaders: THeaderBlock; const ABody: TBytes);
    procedure Activate(const AStatus: Integer; const AHeaders: THeaderBlock);
    function Registry: IChannelRegistry;
  end;
  TMockResponse = class(TInterfacedObject, IServerResponse)
  private FChannel: IDuplexChannel;
  public Status: Integer; HeadersValue: THeaderBlock; Body: UTF8String;
    Channel: TMockChannel; Finished: Boolean;
    constructor Create(AChannel: TMockChannel);
    procedure SendHeaders(const AStatus: Integer; const AHeaders: THeaderBlock;
      const AEndStream: Boolean = False);
    procedure Write(const AData: TBytes); overload;
    procedure Write(const ABuffer; const ACount: Integer); overload;
    procedure SetBodyWriter(const AWriter: IBodyWriter); procedure Finish;
    procedure RegisterCancelHook(const AHook: TCancelHook); function IsCancelled: Boolean;
    function StreamId: LongWord; function Detach: IDuplexChannel;
  end;
  TMockAuthorization = class(TInterfacedObject, IAuthorizationContext)
  public FIdentity: UTF8String; constructor Create(const AIdentity: UTF8String);
    function Identity: UTF8String; function CanReadIndex(const AIndexName: UTF8String): Boolean;
    function DocumentScope(const AIndexName: UTF8String): TDocumentScope;
  end;
  TMockPolicy = class(TInterfacedObject, IHttpRequestPolicy)
  public IdentityValue: UTF8String; constructor Create(const AIdentity: UTF8String);
    function Authorize(const Request: IServerRequest): IAuthorizationContext;
  end;
implementation
constructor TMockRequest.Create(const AMethod, APath: string; const AHeaders: THeaderBlock;
  const ABody: UTF8String; const AReadDelayMilliseconds: Cardinal);
begin inherited Create; FMethod:=AMethod; FPath:=APath; HeadersValue:=AHeaders; FBody:=ABody;
  FReadDelayMilliseconds:=AReadDelayMilliseconds; end;
function TMockRequest.Method: string; begin Result:=FMethod; end;
function TMockRequest.Scheme: string; begin Result:='https'; end;
function TMockRequest.Authority: string; begin Result:='test'; end;
function TMockRequest.Path: string; begin Result:=FPath; end;
function TMockRequest.Headers: THeaderBlock; begin Result:=HeadersValue; end;
function TMockRequest.Read(var ABuffer; const ACount: Integer): Integer;
begin Result:=0; end;
function TMockRequest.ReadChunk(const ABuffer: TStream): Boolean;
begin
  if FRead then Exit(False);
  FRead:=True; if FReadDelayMilliseconds>0 then Sleep(FReadDelayMilliseconds);
  Result:=Length(FBody)>0; if Result then ABuffer.WriteBuffer(FBody[1],Length(FBody));
end;
function TMockRequest.GetStream: TStream;
begin raise ENotSupportedException.Create('The mock request has no body stream'); end;
function TMockRequest.GetStreamReader: TStreamReader;
begin raise ENotSupportedException.Create('The mock request has no body stream'); end;
function TMockRequest.BodyIsComplete: Boolean; begin Result:=FRead; end;
function TMockRequest.IsCancelled: Boolean; begin Result:=Cancelled; end;
function TMockRequest.StreamId: LongWord; begin Result:=1; end;
function TMockRequest.GetPrincipal: string; begin Result:=FPrincipal; end;
procedure TMockRequest.SetPrincipal(const AValue: string); begin FPrincipal:=AValue; end;
function TMockRequest.GetClientCertificate: IClientCertificate; begin Result:=ClientCertificateValue; end;
function TMockChannel.Send(const AData: TBytes): TSendResult;
var I,N: SizeInt;
begin
  I:=SendCount; Inc(SendCount);
  if AlwaysFull then Result:=srFull
  else if I<=High(SendResults) then Result:=SendResults[I] else Result:=srQueued;
  if Result=srQueued then begin N:=Length(LastEventBytes); SetLength(LastEventBytes,N+Length(AData));
    if Length(AData)>0 then Move(AData[0],LastEventBytes[N],Length(AData)); end;
end;
procedure TMockChannel.Close(const AMode: TChannelClose);
begin LastCloseMode:=AMode; Inc(CloseCount); end;
function TMockChannel.IsOpen: Boolean; begin Result:=CloseCount=0; end;
function TMockChannel.State: TChannelState; begin if IsOpen then Result:=csActive else Result:=csClosed; end;
function TMockChannel.QueuedBytes: Int64; begin Result:=Length(LastEventBytes); end;
procedure TMockChannel.SetSink(const ASink: IChannelSink); begin end;
procedure TMockChannel.ReturnCredit(const ACount: Int64); begin end;
procedure TMockChannel.Complete(const AStatus: Integer; const AHeaders: THeaderBlock; const ABody: TBytes);
begin ResponseStatus:=AStatus; ResponseHeaders:=AHeaders; end;
procedure TMockChannel.Activate(const AStatus: Integer; const AHeaders: THeaderBlock);
begin ResponseStatus:=AStatus; ResponseHeaders:=AHeaders; end;
function TMockChannel.Registry: IChannelRegistry; begin Result:=nil; end;
constructor TMockResponse.Create(AChannel: TMockChannel);
begin inherited Create; Channel:=AChannel; FChannel:=AChannel; end;
procedure TMockResponse.SendHeaders(const AStatus: Integer; const AHeaders: THeaderBlock; const AEndStream: Boolean);
begin Status:=AStatus; HeadersValue:=AHeaders; if AEndStream then Finished:=True; end;
procedure TMockResponse.Write(const AData: TBytes);
var N: SizeInt;
begin N:=Length(Body); SetLength(Body,N+Length(AData)); if Length(AData)>0 then Move(AData[0],Body[N+1],Length(AData)); end;
procedure TMockResponse.Write(const ABuffer; const ACount: Integer);
var N: SizeInt;
begin N:=Length(Body); SetLength(Body,N+ACount); if ACount>0 then Move(ABuffer,PAnsiChar(Body)[N],ACount); end;
procedure TMockResponse.SetBodyWriter(const AWriter: IBodyWriter); begin end;
procedure TMockResponse.Finish; begin Finished:=True; end;
procedure TMockResponse.RegisterCancelHook(const AHook: TCancelHook); begin end;
function TMockResponse.IsCancelled: Boolean; begin Result:=False; end;
function TMockResponse.StreamId: LongWord; begin Result:=1; end;
function TMockResponse.Detach: IDuplexChannel; begin Result:=FChannel; end;
constructor TMockAuthorization.Create(const AIdentity: UTF8String); begin inherited Create; FIdentity:=AIdentity; end;
function TMockAuthorization.Identity: UTF8String; begin Result:=FIdentity; end;
function TMockAuthorization.CanReadIndex(const AIndexName: UTF8String): Boolean; begin Result:=True; end;
function TMockAuthorization.DocumentScope(const AIndexName: UTF8String): TDocumentScope; begin Result:=Default(TDocumentScope); end;
constructor TMockPolicy.Create(const AIdentity: UTF8String); begin inherited Create; IdentityValue:=AIdentity; end;
function TMockPolicy.Authorize(const Request: IServerRequest): IAuthorizationContext;
begin Result:=TMockAuthorization.Create(IdentityValue); end;
end.
