{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: stdio_transport
notes:
  - one loop owns bounded input framing and all output writes
  - worker references retain the dispatcher until each call ends
---
}
unit Opc.Transport.Stdio;
{$mode delphi}{$H+}{$interfaces com}{$modeswitch advancedrecords}
interface
uses Opc.Core.Interfaces, Opc.Core.Cancellation, Opc.Mcp.Dispatcher;
type
  TStdioOptions = record
    MaximumFrameBytes: SizeInt;
    MaximumWorkers: SizeInt;
    MaximumQueuedBytes: SizeInt;
    DrainMilliseconds: QWord;
    WriteStallMilliseconds: QWord;
    class function Defaults: TStdioOptions; static;
  end;
{ The call takes ownership of ADispatcher, including failure paths. }
function ServeStdio(ADispatcher: TMcpDispatcher;
  const AAuthorization: IAuthorizationContext; const AOptions: TStdioOptions;
  AInputFD: LongInt = 0; AOutputFD: LongInt = 1;
  const AStopToken: IOpcCancellationToken = nil): Integer;
implementation
uses Classes, SysUtils, SyncObjs, BaseUnix, Unix, fpjson, Opc.Core.Json,
  Opc.Mcp.Wire;
type
  TStdioTask = class
    Request, IDKey: UTF8String;
    Source: IOpcCancellationSource;
    Token: IOpcCancellationToken;
  end;
  IStdioState = interface
    ['{C1605834-7B28-40F0-B0FC-EEB352332CD8}']
    procedure RunRequest(Task: TStdioTask);
  end;
  TStdioState = class(TInterfacedObject, IStdioState)
  private
    FDispatcher: TMcpDispatcher;
    FSession: TMcpSession;
    FAuthorization: IAuthorizationContext;
    FLock: TCriticalSection;
    FSpace: TEvent;
    FQueue: TStringList;
    FTasks: TList;
    FQueuedBytes, FMaximumBytes, FWorkers: SizeInt;
    FStopped, FFailed: Boolean;
  public
    constructor Create(ADispatcher: TMcpDispatcher;
      const Auth: IAuthorizationContext; const Options: TStdioOptions);
    destructor Destroy; override;
    function Queue(const Response: UTF8String; WaitForSpace: Boolean = True): Boolean;
    function Peek(out Response: UTF8String): Boolean;
    procedure Pop;
    function Workers: SizeInt;
    function Failed: Boolean;
    function StartRequest(const Request: UTF8String): Boolean;
    procedure RunRequest(Task: TStdioTask);
    procedure Notify(const Request: UTF8String);
    procedure Stop;
    procedure Cancel;
  end;
  TRequestWorker = class(TThread)
  private
    FState: IStdioState;
    FTask: TStdioTask;
  protected
    procedure Execute; override;
  public
    constructor Create(const State: IStdioState; Task: TStdioTask);
    destructor Destroy; override;
  end;

function RejectedFrame(const Frame: UTF8String; Code: Integer;
  const MessageText: UTF8String): UTF8String; forward;

class function TStdioOptions.Defaults: TStdioOptions;
begin
  Result.MaximumFrameBytes := 1048576;
  Result.MaximumWorkers := 16;
  Result.MaximumQueuedBytes := 16777216;
  Result.DrainMilliseconds := 5000;
  Result.WriteStallMilliseconds := 5000;
end;
constructor TStdioState.Create(ADispatcher: TMcpDispatcher;
  const Auth: IAuthorizationContext; const Options: TStdioOptions);
begin
  inherited Create;
  FDispatcher := ADispatcher;
  if (Options.MaximumFrameBytes < 256) or (Options.MaximumFrameBytes > 1048576) or
     (Options.MaximumWorkers < 1) or (Options.MaximumWorkers > 256) or
     (Options.MaximumQueuedBytes < 8388609) or
     (Options.MaximumQueuedBytes > 134217728) or
     (Options.DrainMilliseconds = 0) or (Options.DrainMilliseconds > 60000) or
     (Options.WriteStallMilliseconds = 0) or (Options.WriteStallMilliseconds > 60000) then
    raise EArgumentException.Create('Stdio limits are outside the supported range');
  if FDispatcher = nil then raise EArgumentException.Create('Dispatcher is required');
  FLock := TCriticalSection.Create;
  FSpace := TEvent.Create(nil,False,False,'');
  FQueue := TStringList.Create; FTasks := TList.Create;
  FSession := TMcpSession.Create(Options.MaximumWorkers);
  FAuthorization := Auth;
  FMaximumBytes := Options.MaximumQueuedBytes;
end;
destructor TStdioState.Destroy;
begin
  FSession.Free; FDispatcher.Free; FQueue.Free; FTasks.Free; FSpace.Free; FLock.Free;
  inherited Destroy;
end;
function TStdioState.Queue(const Response: UTF8String; WaitForSpace: Boolean): Boolean;
begin
  if Response = '' then Exit(True);
  repeat
    FLock.Acquire;
    try
      if FStopped then Exit(False);
      if Length(Response) + 1 > FMaximumBytes then begin FFailed := True; Exit(False); end;
      if FQueuedBytes <= FMaximumBytes - Length(Response) - 1 then begin
        FQueue.Add(Response + #10);
        Inc(FQueuedBytes,Length(Response)+1);
        Exit(True);
      end;
      if not WaitForSpace then begin FFailed := True; Exit(False); end;
    finally FLock.Release; end;
    FSpace.WaitFor(50);
  until False;
end;
function TStdioState.Peek(out Response: UTF8String): Boolean;
begin
  FLock.Acquire;
  try
    Result := FQueue.Count <> 0;
    if Result then Response := UTF8String(FQueue[0]) else Response := '';
  finally FLock.Release; end;
end;
procedure TStdioState.Pop;
begin
  FLock.Acquire;
  try
    Dec(FQueuedBytes,Length(FQueue[0])); FQueue.Delete(0); FSpace.SetEvent;
  finally FLock.Release; end;
end;
function TStdioState.Workers: SizeInt;
begin FLock.Acquire; try Result := FWorkers; finally FLock.Release; end; end;
function TStdioState.Failed: Boolean;
begin FLock.Acquire; try Result := FFailed; finally FLock.Release; end; end;
constructor TRequestWorker.Create(const State: IStdioState; Task: TStdioTask);
begin
  inherited Create(True); FreeOnTerminate := True; FState := State; FTask := Task;
end;
procedure TRequestWorker.Execute;
begin
  FState.RunRequest(FTask);
end;
destructor TRequestWorker.Destroy;
begin FTask.Free; inherited Destroy; end;
function TStdioState.StartRequest(const Request: UTF8String): Boolean;
var Worker: TRequestWorker; Task: TStdioTask; J: IOpcJsonValue; V, ID: TJSONData; I: SizeInt;
begin
  Task := TStdioTask.Create;
  Task.Request := Request;
  CreateCancellationSource(Task.Source,Task.Token);
  try
    J := ParseOpcJson(Request); V := J.CloneData;
    try
      if V.JSONType=jtObject then begin
        ID := TJSONObject(V).Find('id');
        if (ID<>nil) and (ID.JSONType in [jtString,jtNumber]) then
          Task.IDKey := IDTokenKey(RequestIDToken(Request));
      end;
    finally V.Free; end;
  except end;
  FLock.Acquire;
  try
    if Task.IDKey<>'' then
      for I := 0 to FTasks.Count-1 do
        if TStdioTask(FTasks[I]).IDKey=Task.IDKey then begin Task.Free; Exit(False); end;
    Inc(FWorkers); FTasks.Add(Task);
  finally FLock.Release; end;
  try
    Worker := TRequestWorker.Create(Self as IStdioState,Task);
    Worker.Start; Result := True;
  except
    FLock.Acquire;
    try Dec(FWorkers); FTasks.Remove(Task); FFailed := True; finally FLock.Release; end;
    Task.Free;
    raise;
  end;
end;
procedure TStdioState.RunRequest(Task: TStdioTask);
var Response: UTF8String;
begin
  try
    try
      Response := FDispatcher.Dispatch(Task.Request,FSession,FAuthorization,Task.Token);
      Queue(Response);
    except
      FLock.Acquire; try FFailed := True; finally FLock.Release; end;
    end;
  finally
    FLock.Acquire; try Dec(FWorkers); FTasks.Remove(Task); finally FLock.Release; end;
  end;
end;
procedure TStdioState.Notify(const Request: UTF8String);
var J: IOpcJsonValue; V, P, ID: TJSONData; Key: UTF8String; I: SizeInt; Duplicate: Boolean;
begin
  try
    J := ParseOpcJson(Request); V := J.CloneData;
    try
      Duplicate := False;
      if V.JSONType=jtObject then begin
        ID := TJSONObject(V).Find('id');
        if (ID<>nil) and (ID.JSONType in [jtString,jtNumber]) then begin
          Key := IDTokenKey(RequestIDToken(Request));
          FLock.Acquire;
          try
            for I := 0 to FTasks.Count-1 do
              if TStdioTask(FTasks[I]).IDKey=Key then Duplicate := True;
          finally FLock.Release; end;
        end;
      end;
      if Duplicate then begin
        Queue(RejectedFrame(Request,-32600,'Request ID is already active'),False);
        Exit;
      end;
      if (V.JSONType=jtObject) and (TJSONObject(V).Get('method','')='notifications/cancelled') then begin
        P := TJSONObject(V).Find('params');
        if (P<>nil) and (P.JSONType=jtObject) then begin
          ID := TJSONObject(P).Find('requestId');
          if (ID<>nil) and (ID.JSONType in [jtString,jtNumber]) then begin
            Key := IDTokenKey(MemberToken(MemberToken(Request,'params'),'requestId'));
            FLock.Acquire;
            try
              for I := 0 to FTasks.Count-1 do
                if TStdioTask(FTasks[I]).IDKey=Key then TStdioTask(FTasks[I]).Source.Cancel;
            finally FLock.Release; end;
          end;
        end;
      end;
    finally V.Free; end;
  except end;
  Queue(FDispatcher.Dispatch(Request,FSession,FAuthorization),False);
end;
procedure TStdioState.Stop;
begin
  FLock.Acquire; try FStopped := True; FSpace.SetEvent; finally FLock.Release; end;
  Cancel;
end;
procedure TStdioState.Cancel;
var I: SizeInt;
begin
  FSession.Close;
  FLock.Acquire;
  try
    for I := 0 to FTasks.Count-1 do TStdioTask(FTasks[I]).Source.Cancel;
  finally FLock.Release; end;
end;

function FrameIsControl(const Frame: UTF8String): Boolean;
var J: IOpcJsonValue; V: TJSONData;
begin
  Result := False;
  try
    J := ParseOpcJson(Frame); V := J.CloneData;
    try
      if V.JSONType=jtObject then begin
        Result := TJSONObject(V).Find('id')=nil;
        if TJSONObject(V).Find('method')<>nil then
          if TJSONObject(V).Find('method').JSONType=jtString then
            Result := Result or (TJSONObject(V).Get('method','')='initialize') or
              (TJSONObject(V).Get('method','')='server/discover') or
              (TJSONObject(V).Get('method','')='tools/list') or
              (TJSONObject(V).Get('method','')='ping');
      end;
    finally V.Free; end;
  except end;
end;
function RejectedFrame(const Frame: UTF8String; Code: Integer;
  const MessageText: UTF8String): UTF8String;
var J: IOpcJsonValue; V, ID: TJSONData; Token: UTF8String;
begin
  Token := 'null';
  try
    J := ParseOpcJson(Frame); V := J.CloneData;
    try
      if V.JSONType = jtObject then begin
        ID := TJSONObject(V).Find('id');
        if (ID <> nil) and (ID.JSONType in [jtString,jtNumber]) then
          Token := RequestIDToken(Frame);
      end;
    finally V.Free; end;
  except Code := -32700; end;
  if Length(Token)>1024 then Token := 'null';
  V := TJSONObject.Create(['code',Code,'message',MessageText]);
  try Result := '{"jsonrpc":"2.0","id":'+Token+',"error":'+BoundedJson(V,2048)+'}';
  finally V.Free; end;
end;

function ServeStdio(ADispatcher: TMcpDispatcher;
  const AAuthorization: IAuthorizationContext; const AOptions: TStdioOptions;
  AInputFD: LongInt; AOutputFD: LongInt;
  const AStopToken: IOpcCancellationToken): Integer;
var State: TStdioState; Retained: IStdioState;
  InputFlags, OutputFlags, Ready, ErrorNumber, MaximumFD: LongInt;
  ReadSet, WriteSet: TFDSet; Timeout: TTimeVal;
  Buffer: array[0..16383] of AnsiChar;
  N, StartAt, OutputOffset: SizeInt;
  Pending, Frame, Output: UTF8String;
  EOFSeen, Discard, Draining, HaveOutput: Boolean;
  EOFAt, WriteAt, NowAt: QWord;
  PreviousPipeSignal: SignalHandler;

  procedure Submit(const CompleteFrame: UTF8String);
  begin
    if FrameIsControl(CompleteFrame) then State.Notify(CompleteFrame)
    else if State.Workers >= AOptions.MaximumWorkers then
      State.Queue(RejectedFrame(CompleteFrame,-32000,'Request limit reached'),False)
    else if not State.StartRequest(CompleteFrame) then
      State.Queue(RejectedFrame(CompleteFrame,-32600,'Request ID is already active'),False);
  end;
  procedure AcceptBytes(Count: SizeInt);
  var LastAt, I: SizeInt;
  begin
    StartAt := 0;
    for I := 0 to Count - 1 do
      if Buffer[I] = #10 then begin
        if not Discard then begin
          LastAt := I;
          if (LastAt > StartAt) and (Buffer[LastAt-1]=#13) then Dec(LastAt);
          SetString(Frame,PAnsiChar(@Buffer[StartAt]),LastAt-StartAt);
          if Length(Pending)+Length(Frame)>AOptions.MaximumFrameBytes then
            State.Queue('{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Frame exceeds the byte limit"}}',False)
          else Submit(Pending+Frame);
        end;
        Pending := ''; Discard := False; StartAt := I+1;
      end;
    if StartAt < Count then begin
      if (Length(Pending)+Count-StartAt>AOptions.MaximumFrameBytes) and not Discard then begin
        State.Queue('{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Frame exceeds the byte limit"}}',False);
        Discard := True; Pending := '';
      end;
      if not Discard then begin
        SetString(Frame,PAnsiChar(@Buffer[StartAt]),Count-StartAt); Pending := Pending+Frame;
      end;
    end;
  end;
begin
  State := TStdioState.Create(ADispatcher,AAuthorization,AOptions);
  Retained := State;
  Result := 0; Pending := ''; Output := ''; OutputOffset := 1;
  EOFSeen := False; Discard := False; Draining := False; EOFAt := 0; WriteAt := 0;
  InputFlags := fpFcntl(AInputFD,F_GETFL,0); OutputFlags := fpFcntl(AOutputFD,F_GETFL,0);
  PreviousPipeSignal := fpSignal(SIGPIPE,SignalHandler(SIG_IGN));
  try
    if (AInputFD<0) or (AOutputFD<0) or
       (AInputFD>=SizeOf(TFDSet)*8) or (AOutputFD>=SizeOf(TFDSet)*8) or
       (InputFlags<0) or (OutputFlags<0) or
       (fpFcntl(AInputFD,F_SETFL,InputFlags or O_NONBLOCK)<0) or
       (fpFcntl(AOutputFD,F_SETFL,OutputFlags or O_NONBLOCK)<0) then
      raise EInOutError.Create('Cannot configure stdio file descriptors');
    MaximumFD := AInputFD; if AOutputFD>MaximumFD then MaximumFD := AOutputFD;
    repeat
      NowAt := GetTickCount64;
      if not EOFSeen and (AStopToken<>nil) and AStopToken.IsCancelled then begin
        EOFSeen := True; EOFAt := NowAt; Pending := ''; State.Cancel;
      end;
      HaveOutput := State.Peek(Output);
      if State.Failed then begin Result := 70; Break; end;
      if EOFSeen and (State.Workers=0) and not HaveOutput then Break;
      if EOFSeen and (NowAt-EOFAt>=AOptions.DrainMilliseconds) then begin
        if not Draining then begin State.Cancel; Draining := True; Result := 124; end;
        if NowAt-EOFAt>=AOptions.DrainMilliseconds+500 then Break;
      end;
      if HaveOutput then begin
        if WriteAt=0 then WriteAt := NowAt;
        if NowAt-WriteAt>=AOptions.WriteStallMilliseconds then begin Result := 74; Break; end;
      end else WriteAt := 0;
      fpFD_ZERO(ReadSet); fpFD_ZERO(WriteSet);
      if not EOFSeen then fpFD_SET(AInputFD,ReadSet);
      if HaveOutput then fpFD_SET(AOutputFD,WriteSet);
      Timeout.tv_sec := 0; Timeout.tv_usec := 50000;
      Ready := fpSelect(MaximumFD+1,@ReadSet,@WriteSet,nil,@Timeout);
      if Ready<0 then begin if fpgeterrno=ESysEINTR then Continue; Result := 74; Break; end;
      if HaveOutput and (fpFD_ISSET(AOutputFD,WriteSet)<>0) then begin
        N := fpWrite(AOutputFD,Output[OutputOffset],Length(Output)-OutputOffset+1);
        if N>0 then begin
          Inc(OutputOffset,N); WriteAt := GetTickCount64;
          if OutputOffset>Length(Output) then begin State.Pop; OutputOffset := 1; end;
        end else if N<0 then begin
          ErrorNumber := fpgeterrno;
          if (ErrorNumber<>ESysEAGAIN) and (ErrorNumber<>ESysEINTR) then begin Result := 74; Break; end;
        end;
      end;
      if not EOFSeen and (fpFD_ISSET(AInputFD,ReadSet)<>0) then begin
        N := fpRead(AInputFD,Buffer,SizeOf(Buffer));
        if N>0 then AcceptBytes(N)
        else if N=0 then begin
          EOFSeen := True; EOFAt := GetTickCount64;
          if (Pending<>'') and not Discard then Submit(Pending);
          Pending := '';
        end else begin
          ErrorNumber := fpgeterrno;
          if (ErrorNumber<>ESysEAGAIN) and (ErrorNumber<>ESysEINTR) then begin Result := 74; Break; end;
        end;
      end;
    until False;
  except
    on E: Exception do begin WriteLn(StdErr,'stdio transport failed: ',E.Message); Result := 74; end;
  end;
  State.Stop;
  if InputFlags>=0 then fpFcntl(AInputFD,F_SETFL,InputFlags);
  if OutputFlags>=0 then fpFcntl(AOutputFD,F_SETFL,OutputFlags);
  fpSignal(SIGPIPE,PreviousPipeSignal);
  if Result<>0 then WriteLn(StdErr,'stdio transport stopped with status ',Result);
  Retained := nil;
end;
end.
