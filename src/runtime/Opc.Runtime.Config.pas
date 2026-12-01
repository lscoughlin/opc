{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_configuration
notes:
  - this parses closed version 1 runtime configuration
  - relative paths resolve from the configuration directory
---
}
unit Opc.Runtime.Config;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses SysUtils, Opc.Core.Types;

type
  TRuntimeTransport = (rtStdio, rtHttp, rtBoth);
  TRuntimeSemanticReadiness = (rsrRequired, rsrTextOnlyAllowed);
  TRuntimeAccessMode = (ramPrivateNetwork, ramMutualTls, ramTrustedIngress);
  TRuntimeOriginPolicy = (ropSameOriginOrAbsent, ropAllowList);
  TRuntimeIndex = record
    Name, BundleDirectory, ExpectedBundleDigest: UTF8String;
    Description: TOpcOptionalString;
    Allowed: Boolean;
  end;
  TRuntimeIndexArray = array of TRuntimeIndex;
  TRuntimeModel = record
    ModelSha256, TokenizerSha256, Directory: UTF8String;
  end;
  TRuntimeModelArray = array of TRuntimeModel;
  TRuntimeLimits = record
    MaxQueryBytes, MaxInputJsonBytes, MaxResponseJsonBytes: QWord;
    MaxInFlight, MaxInferenceInFlight, MaxDetachedSse, MaxSseQueueBytes: QWord;
    RequestTimeoutMs, ShutdownDrainTimeoutMs: QWord;
  end;
  TRuntimeAccessPolicy = record
    Mode: TRuntimeAccessMode;
    AllowedIdentities, TrustedIngressCidrs: TOpcStringArray;
    IdentityHeader: TOpcOptionalString;
  end;
  TRuntimeTlsConfig = record
    ServerCertificateFile, PrivateKeyFile, ClientCaFile: UTF8String;
  end;
  TRuntimeHttpConfig = record
    IsConfigured: Boolean;
    BindAddress: UTF8String;
    Port, MaxHandlers, MaxBodyBytes, MaxHeaderBytes: QWord;
    OriginPolicy: TRuntimeOriginPolicy;
    AllowedOrigins: TOpcStringArray;
    HasTls: Boolean;
    Tls: TRuntimeTlsConfig;
  end;
  TRuntimeConfig = record
    SchemaVersion, ConfigDirectory: UTF8String;
    Indexes: TRuntimeIndexArray;
    Models: TRuntimeModelArray;
    Transport: TRuntimeTransport;
    SemanticReadiness: TRuntimeSemanticReadiness;
    Limits: TRuntimeLimits;
    AccessPolicy: TRuntimeAccessPolicy;
    Http: TRuntimeHttpConfig;
  end;

function ParseRuntimeConfig(const AText, ABaseDirectory: UTF8String): TRuntimeConfig;
function LoadRuntimeConfig(const APath: UTF8String): TRuntimeConfig;
procedure ValidateRuntimeConfig(const AConfig: TRuntimeConfig);
function FindRuntimeModel(const AConfig: TRuntimeConfig;
  const AModelSha256, ATokenizerSha256: UTF8String): Integer;

implementation

uses Classes, fpjson, URIParser, Sockets, Opc.Core.Json, Opc.Core.Errors, Opc.Core.Utf8;

const
  MaxSafe = QWord(9007199254740991);
  MaxConcurrency = 1024;
  JsonBytes = 1048576;
  QueryBytes = 8192;
  ResponseBytes = 8388608;
  HttpBodyBytes = 1048576;
  DetachedQueueMinimum = 8388640;
  MaximumQueueBytes = 134217728;
  MaximumHttpHandlers = 256;
  MinimumHttpHeaderBytes = 1024;
  MaximumHttpHeaderBytes = 65536;
  MaximumRequestTimeoutMs = 3600000;
  MaximumShutdownTimeoutMs = 60000;
  MaximumConfigBytes = 1048576;
  MaximumConfigEntries = 1024;

procedure Invalid(const S:string);
begin
  raise EOpcCoreError.Create(cekInvalidArgument,S);
end;

procedure ObjectValue(D:TJSONData; const P:string);
begin
  if (D=nil) or (D.JSONType<>jtObject) then Invalid(P+' must be an object');
end;

procedure ArrayValue(D:TJSONData; const P:string);
begin
  if (D=nil) or (D.JSONType<>jtArray) then Invalid(P+' must be an array');
end;

function Required(O:TJSONObject; const N,P:string):TJSONData;
begin
  Result:=O.Find(N);
  if Result=nil then Invalid(P+'.'+N+' is required');
end;

procedure Closed(O:TJSONObject; const P:string; const Names:array of string);
var I,J:Integer; Found:Boolean;
begin
  for I:=0 to O.Count-1 do begin
    Found:=False;
    for J:=Low(Names) to High(Names) do if O.Names[I]=Names[J] then Found:=True;
    if not Found then Invalid(P+' has unknown field '+O.Names[I]);
  end;
end;

function Text(D:TJSONData; const P:string; AllowEmpty:Boolean=False):UTF8String;
begin
  if (D=nil) or (D.JSONType<>jtString) then Invalid(P+' must be a string');
  Result:=UTF8String(D.AsString);
  try RequireValidUtf8(Result,P) except on E:EOpcCoreError do Invalid(P+' is not valid UTF-8') end;
  if not AllowEmpty and (Result='') then Invalid(P+' must not be empty');
  if Pos(#0,Result)>0 then Invalid(P+' contains NUL');
end;

function OptionalText(O:TJSONObject; const N,P:string; AllowNull:Boolean=False):TOpcOptionalString;
var D:TJSONData;
begin
  D:=O.Find(N);
  if D=nil then Exit(TOpcOptionalString.None);
  if AllowNull and (D.JSONType=jtNull) then Exit(TOpcOptionalString.None);
  Result:=TOpcOptionalString.Some(Text(D,P+'.'+N,True));
end;

function Flag(D:TJSONData; const P:string):Boolean;
begin
  if (D=nil) or (D.JSONType<>jtBoolean) then Invalid(P+' must be a Boolean');
  Result:=D.AsBoolean;
end;

function UInt(D:TJSONData; const P:string; Min,Max:QWord):QWord;
var S:UTF8String; I:Integer;
begin
  if (D=nil) or (D.JSONType<>jtNumber) or (D is TJSONFloatNumber) then Invalid(P+' must be an integer');
  S:=UTF8String(D.AsJSON);
  if (S='') or (Length(S)>16) then Invalid(P+' is outside the supported range');
  for I:=1 to Length(S) do if not (S[I] in ['0'..'9']) then Invalid(P+' must be unsigned');
  if not TryStrToQWord(string(S),Result) or (Result>MaxSafe) or (Result<Min) or (Result>Max) then Invalid(P+' is outside the supported range');
end;

function PathValue(const S,Base,LabelText:UTF8String):UTF8String;
var V:string;
begin
  if (S='') or (Pos(#0,S)>0) then Invalid(string(LabelText)+' is empty or contains NUL');
  RequireValidUtf8(S,string(LabelText));
  if (S[1]='/') or ((Length(S)>=3) and (S[2]=':') and (S[3] in ['/','\'])) then V:=string(S)
  else V:=IncludeTrailingPathDelimiter(string(Base))+string(S);
  Result:=UTF8String(ExpandFileName(V));
end;

function Digest(const S:UTF8String):Boolean;
var I:Integer;
begin
  Result:=Length(S)=64;
  for I:=1 to Length(S) do if not (S[I] in ['0'..'9','a'..'f']) then Exit(False);
end;

function AbsoluteConfigPath(const S:UTF8String):Boolean;
begin
  Result:=(S<>'') and (S[1]='/') and (Pos(#0,S)=0);
  if Result then
    try RequireValidUtf8(S,'runtime path') except on E:EOpcCoreError do Result:=False end;
end;

function IndexName(const S:UTF8String):Boolean;
var I:Integer;
begin
  Result:=(Length(S)>0) and (Length(S)<=64) and (S[1] in ['a'..'z','A'..'Z','0'..'9']);
  if not Result then Exit;
  for I:=2 to Length(S) do if not (S[I] in ['a'..'z','A'..'Z','0'..'9','-','_','.']) then Exit(False);
end;

function TextArray(D:TJSONData; const P:string; Nonempty:Boolean):TOpcStringArray;
var A:TJSONArray; I:Integer;
begin
  ArrayValue(D,P); A:=TJSONArray(D);
  if A.Count>MaximumConfigEntries then Invalid(P+' exceeds the supported entry count');
  if Nonempty and (A.Count=0) then Invalid(P+' must not be empty');
  SetLength(Result,A.Count);
  for I:=0 to A.Count-1 do Result[I]:=Text(A[I],P+'['+IntToStr(I)+']');
end;

function ValidIPv4(const S:UTF8String):Boolean;
var I,J,Start,Count,N:Integer; Part:UTF8String;
begin
  Result:=False; Start:=1; Count:=0;
  for I:=1 to Length(S)+1 do
    if (I>Length(S)) or (S[I]='.') then begin
      Part:=Copy(S,Start,I-Start);
      if (Part='') or (Length(Part)>3) or ((Length(Part)>1) and (Part[1]='0')) or
         not TryStrToInt(string(Part),N) or (N>255) then Exit;
      for J:=1 to Length(Part) do if not (Part[J] in ['0'..'9']) then Exit;
      Inc(Count); Start:=I+1;
    end;
  Result:=Count=4;
end;

function ValidIPv6(const S:UTF8String):Boolean;
var Address:in6_addr;
begin
  Result:=TryStrToHostAddr6(string(S),Address);
end;

function ValidHost(const S:UTF8String):Boolean;
var I,CloseAt,Start,LabelLength:Integer; Part:UTF8String;
begin
  Result:=False;
  if S='' then Exit;
  if S[1]='[' then begin
    CloseAt:=Pos(']',S);
    if (CloseAt<>Length(S)) or (CloseAt<3) then Exit;
    Exit(ValidIPv6(Copy(S,2,CloseAt-2)));
  end;
  if ValidIPv4(S) then Exit(True);
  if (Length(S)>253) or (S[1]='.') or (S[Length(S)]='.') then Exit;
  Start:=1;
  for I:=1 to Length(S)+1 do if (I>Length(S)) or (S[I]='.') then begin
    Part:=Copy(S,Start,I-Start); LabelLength:=Length(Part);
    if (LabelLength=0) or (LabelLength>63) or (Part[1]='-') or (Part[LabelLength]='-') then Exit;
    for CloseAt:=1 to LabelLength do
      if not (Part[CloseAt] in ['a'..'z','A'..'Z','0'..'9','-']) then Exit;
    Start:=I+1;
  end;
  Result:=True;
end;

function ValidCidr(const S:UTF8String):Boolean;
var SlashAt,Prefix,MaxPrefix,I:Integer; Host,PrefixText:UTF8String;
begin
  Result:=False; SlashAt:=Pos('/',S);
  if (SlashAt<2) or (Pos('/',Copy(S,SlashAt+1,MaxInt))>0) then Exit;
  Host:=Copy(S,1,SlashAt-1);
  if Pos(':',Host)>0 then begin if not ValidIPv6(Host) then Exit; MaxPrefix:=128 end
  else begin if not ValidIPv4(Host) then Exit; MaxPrefix:=32 end;
  PrefixText:=Copy(S,SlashAt+1,MaxInt);
  if (PrefixText='') or not TryStrToInt(string(PrefixText),Prefix) then Exit;
  for I:=1 to Length(PrefixText) do if not (PrefixText[I] in ['0'..'9']) then Exit;
  Result:=(Prefix>=0) and (Prefix<=MaxPrefix);
end;

function ValidOrigin(const S:UTF8String):Boolean;
var U:TURI; Sep,EndAt,CloseAt,ColonAt,I:Integer; Authority,PortText:UTF8String; PortValue:QWord;
begin
  Result:=False;
  if (Pos('@',S)>0) or (Pos('?',S)>0) or (Pos('#',S)>0) then Exit;
  try U:=ParseURI(string(S)) except Exit end;
  if ((LowerCase(U.Protocol)<>'http') and (LowerCase(U.Protocol)<>'https')) or
     (U.Username<>'') or (U.Password<>'') or not ValidHost(UTF8String(U.Host)) or
     not ((U.Path='') or (U.Path='/')) or (U.Document<>'') or
     (U.Params<>'') or (U.Bookmark<>'') then Exit;
  Sep:=Pos('://',S); if Sep<2 then Exit;
  Authority:=Copy(S,Sep+3,MaxInt); EndAt:=Length(Authority)+1;
  for I:=1 to Length(Authority) do if Authority[I] in ['/','?','#'] then begin EndAt:=I; Break end;
  Authority:=Copy(Authority,1,EndAt-1);
  if (Authority='') or (Pos('@',Authority)>0) then Exit;
  PortText:='';
  if Authority[1]='[' then begin
    CloseAt:=Pos(']',Authority); if CloseAt=0 then Exit;
    if CloseAt<Length(Authority) then begin
      if Authority[CloseAt+1]<>':' then Exit;
      PortText:=Copy(Authority,CloseAt+2,MaxInt);
    end;
  end else begin
    ColonAt:=LastDelimiter(':',string(Authority));
    if ColonAt>0 then begin
      if Pos(':',Copy(Authority,1,ColonAt-1))>0 then Exit;
      PortText:=Copy(Authority,ColonAt+1,MaxInt);
    end;
  end;
  if PortText<>'' then begin
    for I:=1 to Length(PortText) do if not (PortText[I] in ['0'..'9']) then Exit;
    if not TryStrToQWord(string(PortText),PortValue) or (PortValue<1) or (PortValue>65535) then Exit;
  end else if (Authority[Length(Authority)]=':') then Exit;
  Result:=True;
end;

function ValidIdentityUri(const S:UTF8String):Boolean;
var U:TURI; I:Integer;
begin
  Result:=False;
  if S='' then Exit;
  for I:=1 to Length(S) do
    if (Ord(S[I])<=32) or (Ord(S[I])>=127) then Exit;
  try U:=ParseURI(string(S)) except Exit end;
  Result:=(U.Protocol<>'') and (U.Username='') and (U.Password='') and
    ((U.Host<>'') or (U.Path<>''));
end;

function ValidHeaderName(const S:UTF8String):Boolean;
var I:Integer;
begin
  Result:=Length(S)>0;
  for I:=1 to Length(S) do
    if not (S[I] in ['a'..'z','A'..'Z','0'..'9','!','#','$','%','&','''','*','+','-','.','^','_','`','|','~']) then Exit(False);
end;

function ReadIndex(D:TJSONData; const Base:UTF8String; N:Integer):TRuntimeIndex;
var O:TJSONObject; P:string;
begin
  P:='indexes['+IntToStr(N)+']'; ObjectValue(D,P); O:=TJSONObject(D);
  Closed(O,P,['name','bundle_directory','expected_bundle_digest','description','allowed']);
  Result.Name:=Text(Required(O,'name',P),P+'.name');
  if not IndexName(Result.Name) then Invalid(P+'.name is invalid');
  Result.ExpectedBundleDigest:=Text(Required(O,'expected_bundle_digest',P),P+'.expected_bundle_digest');
  if not Digest(Result.ExpectedBundleDigest) then Invalid(P+'.expected_bundle_digest must be lowercase SHA-256');
  Result.BundleDirectory:=PathValue(Text(Required(O,'bundle_directory',P),P+'.bundle_directory'),Base,P+'.bundle_directory');
  Result.Description:=OptionalText(O,'description',P);
  Result.Allowed:=True;
  if O.Find('allowed')<>nil then Result.Allowed:=Flag(O.Find('allowed'),P+'.allowed');
end;

function ReadModel(D:TJSONData; const Base:UTF8String; N:Integer):TRuntimeModel;
var O:TJSONObject; P:string;
begin
  P:='models['+IntToStr(N)+']'; ObjectValue(D,P); O:=TJSONObject(D);
  Closed(O,P,['model_sha256','tokenizer_sha256','directory']);
  Result.ModelSha256:=Text(Required(O,'model_sha256',P),P+'.model_sha256');
  Result.TokenizerSha256:=Text(Required(O,'tokenizer_sha256',P),P+'.tokenizer_sha256');
  if not Digest(Result.ModelSha256) or not Digest(Result.TokenizerSha256) then Invalid(P+' digests must be lowercase SHA-256');
  Result.Directory:=PathValue(Text(Required(O,'directory',P),P+'.directory'),Base,P+'.directory');
end;

function ReadHttp(D:TJSONData; const Base:UTF8String):TRuntimeHttpConfig;
var O,T:TJSONObject; V:TJSONData; I,J:Integer;
begin
  Result:=Default(TRuntimeHttpConfig); Result.IsConfigured:=D<>nil;
  if D=nil then Exit;
  ObjectValue(D,'http'); O:=TJSONObject(D);
  Closed(O,'http',['bind_address','port','max_handlers','max_body_bytes','max_header_bytes','origin_policy','allowed_origins','tls']);
  Result.BindAddress:=Text(Required(O,'bind_address','http'),'http.bind_address');
  Result.Port:=UInt(Required(O,'port','http'),'http.port',1,65535);
  Result.MaxHandlers:=UInt(Required(O,'max_handlers','http'),'http.max_handlers',1,MaximumHttpHandlers);
  Result.MaxBodyBytes:=UInt(Required(O,'max_body_bytes','http'),'http.max_body_bytes',HttpBodyBytes,HttpBodyBytes);
  Result.MaxHeaderBytes:=UInt(Required(O,'max_header_bytes','http'),'http.max_header_bytes',MinimumHttpHeaderBytes,MaximumHttpHeaderBytes);
  V:=Required(O,'origin_policy','http');
  if Text(V,'http.origin_policy')='allow_list' then Result.OriginPolicy:=ropAllowList
  else if Text(V,'http.origin_policy')='same_origin_or_absent' then Result.OriginPolicy:=ropSameOriginOrAbsent
  else Invalid('http.origin_policy is unsupported');
  V:=O.Find('allowed_origins');
  if V<>nil then begin
    Result.AllowedOrigins:=TextArray(V,'http.allowed_origins',True);
    for I:=0 to High(Result.AllowedOrigins) do begin
      if not ValidOrigin(Result.AllowedOrigins[I]) then Invalid('Invalid HTTP origin');
      for J:=0 to I-1 do if SameText(string(Result.AllowedOrigins[I]),string(Result.AllowedOrigins[J])) then Invalid('Duplicate HTTP origin');
    end;
  end;
  if (Result.OriginPolicy=ropAllowList) and (Length(Result.AllowedOrigins)=0) then Invalid('http.allowed_origins is required by allow_list policy');
  V:=O.Find('tls');
  if V<>nil then begin
    ObjectValue(V,'http.tls'); T:=TJSONObject(V);
    Closed(T,'http.tls',['server_certificate_file','private_key_file','client_ca_file']);
    Result.HasTls:=True;
    Result.Tls.ServerCertificateFile:=PathValue(Text(Required(T,'server_certificate_file','http.tls'),'http.tls.server_certificate_file'),Base,'TLS server certificate');
    Result.Tls.PrivateKeyFile:=PathValue(Text(Required(T,'private_key_file','http.tls'),'http.tls.private_key_file'),Base,'TLS private key');
    Result.Tls.ClientCaFile:=PathValue(Text(Required(T,'client_ca_file','http.tls'),'http.tls.client_ca_file'),Base,'TLS client CA');
  end;
end;

function ReadAccess(D:TJSONData):TRuntimeAccessPolicy;
var O:TJSONObject; V:TJSONData; I,J:Integer; S:UTF8String;
begin
  ObjectValue(D,'access_policy'); O:=TJSONObject(D);
  Closed(O,'access_policy',['mode','allowed_identities','identity_header','trusted_ingress_cidrs']);
  S:=Text(Required(O,'mode','access_policy'),'access_policy.mode');
  if S='private_network' then Result.Mode:=ramPrivateNetwork
  else if S='mutual_tls' then Result.Mode:=ramMutualTls
  else if S='trusted_ingress' then Result.Mode:=ramTrustedIngress
  else Invalid('Unsupported access policy');
  Result.AllowedIdentities:=TextArray(Required(O,'allowed_identities','access_policy'),'access_policy.allowed_identities',False);
  for I:=0 to High(Result.AllowedIdentities) do
    for J:=0 to I-1 do if Result.AllowedIdentities[I]=Result.AllowedIdentities[J] then Invalid('Duplicate allowed identity');
  Result.IdentityHeader:=OptionalText(O,'identity_header','access_policy',True);
  V:=O.Find('trusted_ingress_cidrs');
  if V<>nil then begin
    Result.TrustedIngressCidrs:=TextArray(V,'access_policy.trusted_ingress_cidrs',True);
    for I:=0 to High(Result.TrustedIngressCidrs) do begin
      if not ValidCidr(Result.TrustedIngressCidrs[I]) then Invalid('Invalid trusted ingress CIDR');
      for J:=0 to I-1 do if Result.TrustedIngressCidrs[I]=Result.TrustedIngressCidrs[J] then Invalid('Duplicate trusted ingress CIDR');
    end;
  end;
  if Result.Mode=ramTrustedIngress then
    if (Length(Result.TrustedIngressCidrs)=0) or not Result.IdentityHeader.HasValue or (Result.IdentityHeader.Value='') then
      Invalid('Trusted ingress requires CIDRs and an identity header');
  if Result.IdentityHeader.HasValue and (Result.IdentityHeader.Value<>'') and
     not ValidHeaderName(Result.IdentityHeader.Value) then Invalid('access_policy.identity_header is invalid');
end;

function ReadLimits(D:TJSONData):TRuntimeLimits;
var O:TJSONObject;
begin
  ObjectValue(D,'limits'); O:=TJSONObject(D);
  Closed(O,'limits',['max_query_bytes','max_input_json_bytes','max_response_json_bytes','max_in_flight','max_inference_in_flight','max_detached_sse','max_sse_queue_bytes','request_timeout_ms','shutdown_drain_timeout_ms']);
  Result.MaxQueryBytes:=UInt(Required(O,'max_query_bytes','limits'),'limits.max_query_bytes',QueryBytes,QueryBytes);
  Result.MaxInputJsonBytes:=UInt(Required(O,'max_input_json_bytes','limits'),'limits.max_input_json_bytes',JsonBytes,JsonBytes);
  Result.MaxResponseJsonBytes:=UInt(Required(O,'max_response_json_bytes','limits'),'limits.max_response_json_bytes',ResponseBytes,ResponseBytes);
  Result.MaxInFlight:=UInt(Required(O,'max_in_flight','limits'),'limits.max_in_flight',1,MaxConcurrency);
  Result.MaxInferenceInFlight:=UInt(Required(O,'max_inference_in_flight','limits'),'limits.max_inference_in_flight',1,MaxConcurrency);
  Result.MaxDetachedSse:=UInt(Required(O,'max_detached_sse','limits'),'limits.max_detached_sse',0,MaxConcurrency);
  Result.MaxSseQueueBytes:=UInt(Required(O,'max_sse_queue_bytes','limits'),'limits.max_sse_queue_bytes',1,MaximumQueueBytes);
  Result.RequestTimeoutMs:=UInt(Required(O,'request_timeout_ms','limits'),'limits.request_timeout_ms',1,MaximumRequestTimeoutMs);
  Result.ShutdownDrainTimeoutMs:=UInt(Required(O,'shutdown_drain_timeout_ms','limits'),'limits.shutdown_drain_timeout_ms',1,MaximumShutdownTimeoutMs);
  if (Result.MaxDetachedSse>0) and (Result.MaxSseQueueBytes<DetachedQueueMinimum) then Invalid('SSE queue is too small for detached responses');
end;

function ParseRuntimeConfig(const AText,ABaseDirectory:UTF8String):TRuntimeConfig;
var V:IOpcJsonValue; R:TJSONObject; A:TJSONArray; I,J:Integer; S:UTF8String;
begin
  if Length(AText)>MaximumConfigBytes then Invalid('Runtime configuration exceeds the 1 MiB byte limit');
  try V:=ParseOpcJson(AText) except on E:Exception do Invalid('Runtime configuration JSON is invalid: '+E.Message) end;
  if not V.IsObject then Invalid('Runtime configuration root must be an object');
  R:=TJSONObject(V.CloneData);
  try
    Closed(R,'runtime configuration',['schema_version','indexes','models','transport','limits','semantic_readiness','access_policy','http']);
    Result.SchemaVersion:=Text(Required(R,'schema_version','runtime configuration'),'schema_version');
    if Result.SchemaVersion<>'opc.runtime/1' then Invalid('Unsupported runtime configuration version');
    if ABaseDirectory='' then Invalid('Configuration base directory is required');
    Result.ConfigDirectory:=UTF8String(ExpandFileName(string(ABaseDirectory)));
    ArrayValue(Required(R,'indexes','runtime configuration'),'indexes');
    A:=TJSONArray(Required(R,'indexes','runtime configuration'));
    if (A.Count=0) or (A.Count>MaximumConfigEntries) then Invalid('indexes is outside the supported count range');
    SetLength(Result.Indexes,A.Count);
    for I:=0 to A.Count-1 do begin
      Result.Indexes[I]:=ReadIndex(A[I],Result.ConfigDirectory,I);
      for J:=0 to I-1 do if SameText(string(Result.Indexes[I].Name),string(Result.Indexes[J].Name)) then Invalid('Duplicate or ambiguous index name');
    end;
    ArrayValue(Required(R,'models','runtime configuration'),'models');
    A:=TJSONArray(Required(R,'models','runtime configuration'));
    if A.Count>MaximumConfigEntries then Invalid('models exceeds the supported entry count');
    SetLength(Result.Models,A.Count);
    for I:=0 to A.Count-1 do begin
      Result.Models[I]:=ReadModel(A[I],Result.ConfigDirectory,I);
      for J:=0 to I-1 do
        if (Result.Models[I].ModelSha256=Result.Models[J].ModelSha256) and
           (Result.Models[I].TokenizerSha256=Result.Models[J].TokenizerSha256) then Invalid('Duplicate model digest mapping');
    end;
    S:=Text(Required(R,'transport','runtime configuration'),'transport');
    if S='stdio' then Result.Transport:=rtStdio else if S='http' then Result.Transport:=rtHttp
    else if S='both' then Result.Transport:=rtBoth else Invalid('Unsupported transport');
    S:=Text(Required(R,'semantic_readiness','runtime configuration'),'semantic_readiness');
    if S='required' then Result.SemanticReadiness:=rsrRequired
    else if S='text_only_allowed' then Result.SemanticReadiness:=rsrTextOnlyAllowed
    else Invalid('Unsupported semantic readiness');
    Result.Limits:=ReadLimits(Required(R,'limits','runtime configuration'));
    Result.AccessPolicy:=ReadAccess(Required(R,'access_policy','runtime configuration'));
    Result.Http:=ReadHttp(R.Find('http'),Result.ConfigDirectory);
  finally R.Free end;
  ValidateRuntimeConfig(Result);
end;

procedure ValidateRuntimeConfig(const AConfig:TRuntimeConfig);
var I,J:Integer; Index:TRuntimeIndex; Model:TRuntimeModel; HasAllowedIndex:Boolean;
begin
  if (AConfig.SchemaVersion<>'opc.runtime/1') or (Length(AConfig.Indexes)=0) or
     (Length(AConfig.Indexes)>MaximumConfigEntries) or (Length(AConfig.Models)>MaximumConfigEntries) then Invalid('Runtime configuration is invalid');
  if not AbsoluteConfigPath(AConfig.ConfigDirectory) then Invalid('Runtime configuration directory must be an absolute UTF-8 path');
  HasAllowedIndex:=False;
  for I:=0 to High(AConfig.Indexes) do begin
    Index:=AConfig.Indexes[I];
    if not IndexName(Index.Name) or not Digest(Index.ExpectedBundleDigest) or
       not AbsoluteConfigPath(Index.BundleDirectory) or
       (Index.Description.HasValue and (Pos(#0,Index.Description.Value)>0)) then Invalid('Runtime index entry is invalid');
    if Index.Description.HasValue then RequireValidUtf8(Index.Description.Value,'runtime index description');
    HasAllowedIndex:=HasAllowedIndex or Index.Allowed;
    for J:=0 to I-1 do if SameText(string(Index.Name),string(AConfig.Indexes[J].Name)) then Invalid('Duplicate or ambiguous runtime index name');
  end;
  if not HasAllowedIndex then Invalid('At least one runtime index must be allowed');
  for I:=0 to High(AConfig.Models) do begin
    Model:=AConfig.Models[I];
    if not Digest(Model.ModelSha256) or not Digest(Model.TokenizerSha256) or
       not AbsoluteConfigPath(Model.Directory) then Invalid('Runtime model mapping is invalid');
    for J:=0 to I-1 do
      if (Model.ModelSha256=AConfig.Models[J].ModelSha256) and
         (Model.TokenizerSha256=AConfig.Models[J].TokenizerSha256) then Invalid('Duplicate runtime model digest mapping');
  end;
  if (AConfig.Limits.MaxQueryBytes<>QueryBytes) or
     (AConfig.Limits.MaxInputJsonBytes<>JsonBytes) or
     (AConfig.Limits.MaxResponseJsonBytes<>ResponseBytes) or
     (AConfig.Limits.MaxInFlight<1) or (AConfig.Limits.MaxInFlight>MaxConcurrency) or
     (AConfig.Limits.MaxInferenceInFlight<1) or (AConfig.Limits.MaxInferenceInFlight>MaxConcurrency) or
     (AConfig.Limits.MaxDetachedSse>MaxConcurrency) or (AConfig.Limits.MaxSseQueueBytes<1) or
     (AConfig.Limits.MaxSseQueueBytes>MaximumQueueBytes) or
     ((AConfig.Limits.MaxDetachedSse>0) and (AConfig.Limits.MaxSseQueueBytes<DetachedQueueMinimum)) or
     (AConfig.Limits.RequestTimeoutMs<1) or (AConfig.Limits.RequestTimeoutMs>MaximumRequestTimeoutMs) or
     (AConfig.Limits.ShutdownDrainTimeoutMs<1) or (AConfig.Limits.ShutdownDrainTimeoutMs>MaximumShutdownTimeoutMs) then Invalid('Runtime limits are outside supported bounds');
  if not (AConfig.AccessPolicy.Mode in [ramPrivateNetwork,ramMutualTls,ramTrustedIngress]) then Invalid('Runtime access mode is invalid');
  for I:=0 to High(AConfig.AccessPolicy.AllowedIdentities) do begin
    if AConfig.AccessPolicy.AllowedIdentities[I]='' then Invalid('Allowed identities cannot be empty');
    RequireValidUtf8(AConfig.AccessPolicy.AllowedIdentities[I],'allowed identity');
    if (AConfig.AccessPolicy.Mode=ramMutualTls) and
       not ValidIdentityUri(AConfig.AccessPolicy.AllowedIdentities[I]) then Invalid('Mutual TLS identities must be URI values');
    for J:=0 to I-1 do if AConfig.AccessPolicy.AllowedIdentities[I]=AConfig.AccessPolicy.AllowedIdentities[J] then Invalid('Duplicate allowed identity');
  end;
  if (Length(AConfig.AccessPolicy.AllowedIdentities)>MaximumConfigEntries) or
     (Length(AConfig.AccessPolicy.TrustedIngressCidrs)>MaximumConfigEntries) then Invalid('Access policy has too many entries');
  for I:=0 to High(AConfig.AccessPolicy.TrustedIngressCidrs) do begin
    RequireValidUtf8(AConfig.AccessPolicy.TrustedIngressCidrs[I],'trusted ingress CIDR');
    if not ValidCidr(AConfig.AccessPolicy.TrustedIngressCidrs[I]) then Invalid('Trusted ingress CIDR is invalid');
    for J:=0 to I-1 do if AConfig.AccessPolicy.TrustedIngressCidrs[I]=AConfig.AccessPolicy.TrustedIngressCidrs[J] then Invalid('Duplicate trusted ingress CIDR');
  end;
  if AConfig.AccessPolicy.IdentityHeader.HasValue and (AConfig.AccessPolicy.IdentityHeader.Value<>'') and
     not ValidHeaderName(AConfig.AccessPolicy.IdentityHeader.Value) then Invalid('Identity header is invalid');
  if (AConfig.AccessPolicy.Mode=ramTrustedIngress) and
     ((Length(AConfig.AccessPolicy.TrustedIngressCidrs)=0) or not AConfig.AccessPolicy.IdentityHeader.HasValue or
      (AConfig.AccessPolicy.IdentityHeader.Value='')) then Invalid('Trusted ingress requires CIDRs and an identity header');
  if (AConfig.AccessPolicy.Mode=ramMutualTls) and
     (Length(AConfig.AccessPolicy.AllowedIdentities)=0) then Invalid('Mutual TLS requires at least one allowed identity');
  if not (AConfig.Transport in [rtStdio,rtHttp,rtBoth]) then Invalid('Runtime transport is invalid');
  if not (AConfig.SemanticReadiness in [rsrRequired,rsrTextOnlyAllowed]) then Invalid('Runtime readiness mode is invalid');
  if (AConfig.Transport in [rtHttp,rtBoth]) and not AConfig.Http.IsConfigured then Invalid('HTTP transport requires http settings');
  if (AConfig.AccessPolicy.Mode=ramMutualTls) and (not AConfig.Http.IsConfigured or not AConfig.Http.HasTls) then Invalid('Mutual TLS requires HTTP TLS settings');
  if (AConfig.SemanticReadiness=rsrRequired) and (Length(AConfig.Models)=0) then Invalid('Required semantic readiness needs a model mapping');
  if AConfig.Http.IsConfigured then begin
    if (AConfig.Http.BindAddress='') or (Pos(#0,AConfig.Http.BindAddress)>0) or (AConfig.Http.Port<1) or (AConfig.Http.Port>65535) or
       (AConfig.Http.MaxHandlers<1) or (AConfig.Http.MaxHandlers>MaximumHttpHandlers) or
       (AConfig.Http.MaxBodyBytes<>HttpBodyBytes) or
       (AConfig.Http.MaxHeaderBytes<MinimumHttpHeaderBytes) or (AConfig.Http.MaxHeaderBytes>MaximumHttpHeaderBytes) then Invalid('HTTP listener settings are outside supported bounds');
    if not (AConfig.Http.OriginPolicy in [ropSameOriginOrAbsent,ropAllowList]) then Invalid('HTTP Origin policy is invalid');
    if Length(AConfig.Http.AllowedOrigins)>MaximumConfigEntries then Invalid('HTTP Origin list has too many entries');
    if (AConfig.Http.OriginPolicy=ropAllowList) and (Length(AConfig.Http.AllowedOrigins)=0) then Invalid('HTTP Origin allow-list is empty');
    for I:=0 to High(AConfig.Http.AllowedOrigins) do begin
      RequireValidUtf8(AConfig.Http.AllowedOrigins[I],'HTTP origin');
      if not ValidOrigin(AConfig.Http.AllowedOrigins[I]) then Invalid('HTTP Origin is invalid');
      for J:=0 to I-1 do if SameText(string(AConfig.Http.AllowedOrigins[I]),string(AConfig.Http.AllowedOrigins[J])) then Invalid('Duplicate HTTP Origin');
    end;
    if AConfig.Http.HasTls and ((AConfig.Http.Tls.ServerCertificateFile='') or
       (AConfig.Http.Tls.PrivateKeyFile='') or (AConfig.Http.Tls.ClientCaFile='') or
       not AbsoluteConfigPath(AConfig.Http.Tls.ServerCertificateFile) or
       not AbsoluteConfigPath(AConfig.Http.Tls.PrivateKeyFile) or
       not AbsoluteConfigPath(AConfig.Http.Tls.ClientCaFile)) then Invalid('HTTP TLS paths must be absolute UTF-8 paths');
  end;
end;

function FindRuntimeModel(const AConfig:TRuntimeConfig; const AModelSha256,ATokenizerSha256:UTF8String):Integer;
begin
  for Result:=0 to High(AConfig.Models) do
    if (AConfig.Models[Result].ModelSha256=AModelSha256) and
       (AConfig.Models[Result].TokenizerSha256=ATokenizerSha256) then Exit;
  Result:=-1;
end;

function LoadRuntimeConfig(const APath:UTF8String):TRuntimeConfig;
var F:TFileStream; B:TBytes; S:UTF8String; I:Integer; Full:UTF8String;
begin
  Full:=UTF8String(ExpandFileName(string(APath)));
  F:=TFileStream.Create(string(Full),fmOpenRead or fmShareDenyWrite);
  try
    if (F.Size<0) or (QWord(F.Size)>MaximumConfigBytes) then Invalid('Runtime configuration exceeds the 1 MiB byte limit');
    SetLength(B,SizeInt(F.Size)); if Length(B)>0 then F.ReadBuffer(B[0],Length(B));
  finally F.Free end;
  SetLength(S,Length(B)); for I:=0 to High(B) do S[I+1]:=AnsiChar(B[I]);
  Result:=ParseRuntimeConfig(S,UTF8String(ExtractFileDir(string(Full))));
end;

end.

