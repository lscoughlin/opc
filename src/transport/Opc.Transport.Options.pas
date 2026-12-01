{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: service_command_line
notes:
  - this parses service selection without opening a transport
---
}
unit Opc.Transport.Options;
{$mode delphi}{$H+}{$modeswitch advancedrecords}
interface
uses Opc.Core.Types;
type
  TTransportSelection = (tsConfigured, tsStdio, tsHttp);
  TServiceOptions = record
    ConfigPath: UTF8String;
    Transport: TTransportSelection;
    Listen: TOpcOptionalString;
    ShowHelp, ShowVersion: Boolean;
  end;
function ParseServiceOptions(const Arguments: TOpcStringArray): TServiceOptions;
function ServiceUsage: UTF8String;
implementation
uses SysUtils, Opc.Core.Utf8;
function ParseServiceOptions(const Arguments: TOpcStringArray): TServiceOptions;
var I: SizeInt; Name, Value: UTF8String; HaveConfig, HaveTransport, HaveListen: Boolean;
begin
  Result := Default(TServiceOptions);
  Result.Transport := tsConfigured;
  HaveConfig := False; HaveTransport := False; HaveListen := False;
  I := 0;
  while I<Length(Arguments) do begin
    Name := Arguments[I];
    if Name='--help' then Result.ShowHelp := True
    else if Name='--version' then Result.ShowVersion := True
    else begin
      if (Name<>'--config') and (Name<>'--transport') and (Name<>'--listen') then
        raise EArgumentException.Create('Unknown service option: '+Name);
      Inc(I);
      if I>=Length(Arguments) then raise EArgumentException.Create('Missing value for '+Name);
      Value := Arguments[I]; RequireValidUtf8(Value,'Command line value');
      if (Value='') or (Pos(#0,Value)>0) or (Copy(Value,1,2)='--') then
        raise EArgumentException.Create('Invalid value for '+Name);
      if Name='--config' then begin
        if HaveConfig then raise EArgumentException.Create('Duplicate --config option');
        HaveConfig := True; Result.ConfigPath := Value;
      end else if Name='--transport' then begin
        if HaveTransport then raise EArgumentException.Create('Duplicate --transport option');
        HaveTransport := True;
        if Value='stdio' then Result.Transport := tsStdio
        else if Value='http' then Result.Transport := tsHttp
        else raise EArgumentException.Create('Transport must be stdio or http');
      end else begin
        if HaveListen then raise EArgumentException.Create('Duplicate --listen option');
        HaveListen := True; Result.Listen := TOpcOptionalString.Some(Value);
      end;
    end;
    Inc(I);
  end;
  if Result.ShowHelp or Result.ShowVersion then Exit;
  if not HaveConfig then raise EArgumentException.Create('--config is required');
  if HaveListen and (Result.Transport=tsStdio) then
    raise EArgumentException.Create('--listen cannot be used with stdio');
end;
function ServiceUsage: UTF8String;
begin
  Result := 'opc-mcp --config runtime.json [--transport stdio|http] [--listen host:port]';
end;
end.
