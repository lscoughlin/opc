{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_configuration_output
notes:
  - a verified bundle supplies the runtime identity and model hashes
---
}
unit Opc.Pack.RuntimeConfig;
{$mode delphi}{$H+}
interface
uses Opc.Core.Types;
procedure ValidateRuntimeConfigOptions(const BundleDirectory, ModelDirectory: UTF8String;
  TextOnly: Boolean; InferenceLimit: Integer);
function StdioRuntimeConfig(const Manifest: TBundleManifestData;
  const BundleDirectory, ModelDirectory: UTF8String; TextOnly: Boolean;
  InferenceLimit: Integer = 2): UTF8String;
implementation
uses SysUtils, Pusher, Pusher.Types, Pusher.Sinks, Opc.Core.Errors, Opc.Core.Utf8;
procedure ValidateRuntimeConfigOptions(const BundleDirectory, ModelDirectory: UTF8String;
  TextOnly: Boolean; InferenceLimit: Integer);
begin
  if (BundleDirectory='') or ((ModelDirectory='') and not TextOnly) or
     (TextOnly and (ModelDirectory<>'')) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'A bundle and either a model directory or --text-only are required');
  if (InferenceLimit<1) or (InferenceLimit>1024) then
    raise EOpcCoreError.Create(cekInvalidArgument,'Inference limit must be between 1 and 1024');
  RequireValidUtf8(BundleDirectory,'Bundle directory');
  RequireValidUtf8(ModelDirectory,'Model directory');
  if (Pos(#0,BundleDirectory)>0) or (Pos(#0,ModelDirectory)>0) then
    raise EOpcCoreError.Create(cekInvalidArgument,'Directory contains NUL');
end;
function StdioRuntimeConfig(const Manifest: TBundleManifestData;
  const BundleDirectory, ModelDirectory: UTF8String; TextOnly: Boolean;
  InferenceLimit: Integer): UTF8String;
var Output: TStringSink; Sink: IPushSink; P: TNodePusher;
begin
  ValidateRuntimeConfigOptions(BundleDirectory,ModelDirectory,TextOnly,InferenceLimit);
  Output := TStringSink.Create(PushOptions(pfJSON,True,2));
  Sink := Output;
  P := TNodePusher.Create(Sink);
  P.OpenObject
    .PropertyName('access_policy').OpenObject
      .PropertyName('allowed_identities').OpenArray.CloseArray
      .PropertyString('mode','private_network')
    .CloseObject
    .PropertyName('indexes').OpenArray.OpenObject
      .PropertyBoolean('allowed',True)
      .PropertyString('bundle_directory',UTF8String(ExpandFileName(string(BundleDirectory))))
      .PropertyString('expected_bundle_digest',Manifest.BundleDigest)
      .PropertyString('name',Manifest.IndexName)
    .CloseObject.CloseArray
    .PropertyName('limits').OpenObject
      .PropertyInteger('max_detached_sse',8)
      .PropertyInteger('max_in_flight',8)
      .PropertyInteger('max_inference_in_flight',InferenceLimit)
      .PropertyInteger('max_input_json_bytes',1048576)
      .PropertyInteger('max_query_bytes',8192)
      .PropertyInteger('max_response_json_bytes',8388608)
      .PropertyInteger('max_sse_queue_bytes',8388640)
      .PropertyInteger('request_timeout_ms',30000)
      .PropertyInteger('shutdown_drain_timeout_ms',5000)
    .CloseObject
    .PropertyName('models').OpenArray;
  if not TextOnly then
    P.OpenObject
      .PropertyString('directory',UTF8String(ExpandFileName(string(ModelDirectory))))
      .PropertyString('model_sha256',Manifest.Embedding.ModelSha256)
      .PropertyString('tokenizer_sha256',Manifest.Embedding.TokenizerSha256)
    .CloseObject;
  P.CloseArray.PropertyString('schema_version','opc.runtime/1');
  if TextOnly then P.PropertyString('semantic_readiness','text_only_allowed')
  else P.PropertyString('semantic_readiness','required');
  P.PropertyString('transport','stdio').CloseObject.Flush;
  Result := Output.Text;
  { P and Sink retain the output until this function ends, including exceptions. }
end;
end.
