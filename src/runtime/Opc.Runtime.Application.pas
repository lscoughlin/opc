{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_application
notes:
  - startup verifies all configured assets before a transport becomes ready
  - signal handlers only set a process stop flag
---
}
unit Opc.Runtime.Application;
{$mode delphi}{$H+}{$interfaces com}
interface
uses Opc.Core.Types;
function RunRuntimeApplication(const Arguments: TOpcStringArray): Integer;
implementation
uses SysUtils, BaseUnix, Http2.Server, Opc.Core.Interfaces, Opc.Core.Cancellation,
  Opc.Core.Errors, Opc.Transport.Options, Opc.Transport.Stdio, Opc.Transport.Http,
  Opc.Runtime.Config, Opc.Runtime.Catalog, Opc.Runtime.Lifecycle,
  Opc.Runtime.Access, Opc.Runtime.HttpConfig, Opc.Runtime.Health,
  Opc.Retrieval.Service, Opc.Retrieval.Documents, Opc.Mcp.Dispatcher;
var StopRequested: LongInt = 0;
type
  TSignalToken = class(TInterfacedObject, IOpcCancellationToken)
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
  end;
procedure StopSignal(SignalNumber: LongInt); cdecl;
begin StopRequested := 1; end;
function TSignalToken.IsCancelled: Boolean;
begin Result := StopRequested<>0; end;
procedure TSignalToken.ThrowIfCancelled;
begin if IsCancelled then raise EOpcServiceError.Create(secCancelled,'Process shutdown'); end;
procedure ApplyOptions(var Config: TRuntimeConfig; const Options: TServiceOptions);
var Value, PortText: string; SplitAt: SizeInt; Port: LongInt;
begin
  case Options.Transport of
    tsStdio: Config.Transport := rtStdio;
    tsHttp: Config.Transport := rtHttp;
  end;
  if Options.Listen.HasValue then begin
    if Config.Transport=rtStdio then raise EArgumentException.Create('--listen requires HTTP');
    Value := string(Options.Listen.Value);
    if Value[1]='[' then begin
      SplitAt := Pos(']',Value);
      if (SplitAt<3) or (Copy(Value,SplitAt+1,1)<>':') then
        raise EArgumentException.Create('Listener requires [IPv6]:port');
      Config.Http.BindAddress := UTF8String(Copy(Value,2,SplitAt-2));
      PortText := Copy(Value,SplitAt+2,MaxInt);
    end else begin
      SplitAt := LastDelimiter(':',Value);
      if (SplitAt<2) or (Pos(':',Copy(Value,1,SplitAt-1))>0) then
        raise EArgumentException.Create('Listener requires host:port');
      Config.Http.BindAddress := UTF8String(Copy(Value,1,SplitAt-1));
      PortText := Copy(Value,SplitAt+1,MaxInt);
    end;
    if not TryStrToInt(PortText,Port) or (Port<1) or (Port>65535) then
      raise EArgumentException.Create('Listener port must be between 1 and 65535');
    Config.Http.Port := Port;
  end;
  ValidateRuntimeConfig(Config);
end;
function RunRuntimeApplication(const Arguments: TOpcStringArray): Integer;
var Options: TServiceOptions; Config: TRuntimeConfig;
  Lifecycle: IRuntimeLifecycle; Search: IRetrievalService; Documents: IDocumentService;
  Auth: IAuthorizationContext; Policy: IHttpRequestPolicy;
  Diagnostics: IRuntimeAccessDiagnostics; Handler: IOpcHttpHandler; Server: IHttp2Server;
  Stdio: TStdioOptions; StopToken: IOpcCancellationToken;
  OldTerm, OldInt: SignalHandler; Deadline: QWord; Drained: Boolean;
begin
  Result := 0;
  try
    Options := ParseServiceOptions(Arguments);
    if Options.ShowHelp then begin WriteLn(StdErr,ServiceUsage); Exit; end;
    if Options.ShowVersion then begin WriteLn(StdErr,'opc-mcp 0.13.0-dev'); Exit; end;
    Config := LoadRuntimeConfig(Options.ConfigPath); ApplyOptions(Config,Options);
    { Listener policy and limits fail before expensive asset loading. }
    if Config.Transport in [rtHttp,rtBoth] then begin
      RuntimeHttpTransportOptions(Config); RuntimeHttpListenerOptions(Config);
    end;
  except on E: Exception do begin
    WriteLn(StdErr,'Configuration failed: ',E.Message); Exit(64);
  end end;
  StopRequested := 0; StopToken := TSignalToken.Create;
  OldTerm := fpSignal(SIGTERM,@StopSignal); OldInt := fpSignal(SIGINT,@StopSignal);
  try
    try
      Lifecycle := CreateRuntimeLifecycle(Config,CreateDefaultRuntimeResourceFactory);
      Search := CreateRetrievalService(Lifecycle,Config);
      Documents := TDocumentService.Create(Lifecycle,Config.Limits.MaxResponseJsonBytes-66560);
      if Config.Transport in [rtHttp,rtBoth] then begin
        Policy := CreateHttpRuntimePolicy(Config,Lifecycle,Diagnostics);
        Handler := CreateHttpHandler(TMcpDispatcher.Create(Search,Documents,
          Config.Limits.MaxInputJsonBytes,Config.Limits.MaxResponseJsonBytes),
          Policy,RuntimeHttpTransportOptions(Config));
        Handler := CreateRuntimeHealthHandler(Handler,Policy,Lifecycle);
        Server := RuntimeHttpServerFactory(Handler,Config).Build;
        Server.Start;
      end;
      WriteLn(StdErr,'Runtime is ready.'); Flush(StdErr);
      if Config.Transport in [rtStdio,rtBoth] then begin
        Auth := CreateStdioAuthorizationContext(Config,Lifecycle);
        Stdio := TStdioOptions.Defaults;
        Stdio.MaximumFrameBytes := Config.Limits.MaxInputJsonBytes;
        Stdio.MaximumWorkers := Config.Limits.MaxInFlight;
        if Stdio.MaximumWorkers>256 then Stdio.MaximumWorkers := 256;
        Stdio.DrainMilliseconds := Config.Limits.ShutdownDrainTimeoutMs;
        Result := ServeStdio(TMcpDispatcher.Create(Search,Documents,
          Config.Limits.MaxInputJsonBytes,Config.Limits.MaxResponseJsonBytes),
          Auth,Stdio,0,1,StopToken);
      end else while not StopToken.IsCancelled do Sleep(25);
    except on E: Exception do begin
      WriteLn(StdErr,'Runtime failed: ',E.Message); Result := 78;
    end end;
    if Lifecycle<>nil then Lifecycle.Shutdown;
    if Handler<>nil then Handler.Stop;
    Deadline := GetTickCount64+Config.Limits.ShutdownDrainTimeoutMs;
    Drained := True;
    if Lifecycle<>nil then Drained := Lifecycle.WaitForDrain(Config.Limits.ShutdownDrainTimeoutMs);
    if Handler<>nil then begin
      while (Handler.ActiveRequests>0) and (GetTickCount64<Deadline) do Sleep(5);
      Drained := Drained and (Handler.ActiveRequests=0);
    end;
    if Server<>nil then Server.Stop;
    if not Drained then begin WriteLn(StdErr,'Shutdown drain time expired.'); if Result=0 then Result := 124; end;
  finally
    Server := nil; Handler := nil; Policy := nil; Diagnostics := nil;
    Auth := nil; Documents := nil; Search := nil; Lifecycle := nil;
    fpSignal(SIGTERM,OldTerm); fpSignal(SIGINT,OldInt);
  end;
end;
end.
