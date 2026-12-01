{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: pack_cli
notes:
  - build creates one or all configured immutable corpus bundles
  - verify and inspect accept one published bundle path
---
}
unit Opc.Pack.CLI;

{$mode delphi}{$H+}

interface

function RunPackCLI: LongInt;

implementation

uses
  BaseUnix, Classes, SysUtils, fpjson, Opc.Bundle.Manifest, Opc.Bundle.Verify,
  Opc.Core.Errors, Opc.Core.Json,
  Opc.Core.Types, Opc.Ingest.Config, Opc.Pack.Builder, Opc.Pack.RuntimeConfig,
  Opc.Store.SQLite.API, Opc.Vector.Usearch.API;

function SQLiteLibrary: ISQLiteLibrary;
var
  Path: UTF8String;
begin
  Path := UTF8String(GetEnvironmentVariable('OPC_SQLITE_LIBRARY_PATH'));
  if Path = '' then begin
    {$IFDEF DARWIN}
    Path := '/usr/lib/libsqlite3.dylib';
    {$ELSE}
    Path := 'libsqlite3.so.0';
    {$ENDIF}
  end;
  Result := LoadSQLiteLibrary(Path);
end;

procedure Usage;
begin
  WriteLn('opc-pack build --config PATH [--corpus NAME] [--output PATH]');
  WriteLn('opc-pack verify [--bundle] BUNDLE');
  WriteLn('opc-pack inspect [--bundle] BUNDLE');
  WriteLn('opc-pack runtime-config --bundle PATH (--model-directory PATH | --text-only) [--inference-limit N]');
  WriteLn('runtime-config writes verified stdio configuration to stdout.');
end;

function OptionValue(const AName: string; var AIndex: Integer): UTF8String;
begin
  if AIndex >= ParamCount then
    raise EOpcCoreError.Create(cekInvalidArgument, AName + ' needs a value');
  Inc(AIndex);
  Result := UTF8String(ParamStr(AIndex));
end;

function FindCorpus(const AConfig: TBuildConfig;
  const AName: UTF8String): TBuildCorpus;
var
  I: SizeInt;
begin
  for I := 0 to High(AConfig.Corpora) do
    if AConfig.Corpora[I].Name = AName then Exit(AConfig.Corpora[I]);
  raise EOpcCoreError.Create(cekInvalidArgument, 'Unknown corpus name');
end;

procedure RunBuild;
var
  ConfigPath, CorpusName, Output: UTF8String;
  Config: TBuildConfig;
  Options: TPackBuildOptions;
  Selected: TBuildCorpus;
  I, SelectedCount, Arg: Integer;
  LibraryValue: ISQLiteLibrary;
begin
  ConfigPath := '';
  CorpusName := '';
  Output := '';
  Arg := 2;
  while Arg <= ParamCount do begin
    if ParamStr(Arg) = '--config' then ConfigPath := OptionValue('--config', Arg)
    else if ParamStr(Arg) = '--corpus' then CorpusName := OptionValue('--corpus', Arg)
    else if ParamStr(Arg) = '--output' then Output := OptionValue('--output', Arg)
    else raise EOpcCoreError.Create(cekInvalidArgument, 'Unknown build option');
    Inc(Arg);
  end;
  if ConfigPath = '' then raise EOpcCoreError.Create(cekInvalidArgument,
    'Build configuration path is required');
  Config := LoadBuildConfig(ConfigPath);
  if CorpusName <> '' then begin
    Selected := FindCorpus(Config, CorpusName);
    if (Output <> '') then Selected.OutputDirectory := Output;
    Options.OutputDirectory := Output;
    ValidateBuildEmbeddingProfile(Config, Selected);
    LibraryValue := SQLiteLibrary;
    BuildCorpusBundle(Config, Selected, Options, LibraryValue);
    Exit;
  end;
  if (Output <> '') and (Length(Config.Corpora) <> 1) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'An output override requires exactly one selected corpus');
  SelectedCount := Length(Config.Corpora);
  if SelectedCount = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Configuration has no corpora');
  for I := 0 to High(Config.Corpora) do begin
    Selected := Config.Corpora[I];
    Options.OutputDirectory := Output;
    ValidateBuildEmbeddingProfile(Config, Selected);
  end;
  LibraryValue := SQLiteLibrary;
  for I := 0 to High(Config.Corpora) do begin
    Selected := Config.Corpora[I];
    Options.OutputDirectory := Output;
    BuildCorpusBundle(Config, Selected, Options, LibraryValue);
  end;
end;

function ReadManifest(const APath: UTF8String): TBundleManifestData;
var
  Stream: TFileStream;
  TextValue: UTF8String;
  Info: Stat;
  ManifestPath: UTF8String;
begin
  ManifestPath := IncludeTrailingPathDelimiter(APath) + 'manifest.json';
  if (fpLStat(PChar(string(ManifestPath)), Info) <> 0) or
     FPS_ISLNK(Info.st_mode) or not FPS_ISREG(Info.st_mode) then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Bundle manifest is missing or is not a regular file');
  Stream := TFileStream.Create(string(ManifestPath), fmOpenRead or fmShareDenyWrite);
  try
    if Stream.Size > 4 * 1024 * 1024 then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'Bundle manifest exceeds the CLI read limit');
    SetLength(TextValue, Stream.Size);
    if Length(TextValue) > 0 then Stream.ReadBuffer(TextValue[1], Length(TextValue));
  finally
    Stream.Free;
  end;
  Result := ParseBundleManifest(TextValue);
end;

function UsearchAPI: IUsearchAPI;
var
  Path: UTF8String;
begin
  Path := UTF8String(GetEnvironmentVariable('OPC_USEARCH_LIBRARY_PATH'));
  if Path = '' then begin
    {$IFDEF DARWIN}
    Path := 'out/usearch-build/libusearch.dylib';
    {$ELSE}
    Path := 'out/usearch-build/libusearch.so';
    {$ENDIF}
  end;
  Result := LoadUsearchLibrary(Path);
end;

procedure RunVerifiedCommand(AInspect: Boolean);
var
  Path: UTF8String;
  LibraryValue: ISQLiteLibrary;
  Usearch: IUsearchAPI;
  Manifest: TBundleManifestData;
  Obj: TJSONObject;
  DB: ISQLiteDatabase;
  Stmt: ISQLiteStatement;
  Unresolved: Int64;
begin
  if (ParamCount = 3) and (ParamStr(2) = '--bundle') then
    Path := UTF8String(ParamStr(3))
  else if ParamCount = 2 then
    Path := UTF8String(ParamStr(2))
  else
    raise EOpcCoreError.Create(cekInvalidArgument, 'A bundle directory path is required');
  LibraryValue := SQLiteLibrary;
  Manifest := ReadManifest(Path);
  Usearch := nil;
  if Manifest.SearchProfile = spHnsw then Usearch := UsearchAPI;
  Manifest := VerifyBundle(Path, TOpcOptionalString.None, LibraryValue, Usearch);
  if AInspect then begin
    Obj := TJSONObject.Create;
    try
      Obj.Add('index', string(Manifest.IndexName));
      Obj.Add('bundle_digest', string(Manifest.BundleDigest));
      if Manifest.RootDocument.HasValue then
        Obj.Add('root_document', string(Manifest.RootDocument.Value))
      else
        Obj.Add('root_document', TJSONNull.Create);
      Obj.Add('root_selection_policy', string(Manifest.RootSelectionPolicy));
      Obj.Add('minimum_reader_version', string(Manifest.MinimumReaderVersion));
      Obj.Add('model_profile', string(Manifest.Embedding.ProfileID));
      Obj.Add('model_id', string(Manifest.Embedding.ModelID));
      Obj.Add('model_sha256', string(Manifest.Embedding.ModelSha256));
      Obj.Add('tokenizer_id', string(Manifest.Embedding.TokenizerID));
      Obj.Add('tokenizer_sha256', string(Manifest.Embedding.TokenizerSha256));
      Obj.Add('packaged_documents', Int64(Manifest.Counts.PackagedDocuments));
      Obj.Add('searchable_documents', Int64(Manifest.Counts.SearchableDocuments));
      Obj.Add('chunks', Int64(Manifest.Counts.Chunks));
      Obj.Add('vectors', Int64(Manifest.Counts.Vectors));
      DB := OpenSQLiteDatabase(LibraryValue,
        IncludeTrailingPathDelimiter(Path) + 'documents.sqlite',
        SQLITE_OPEN_READONLY);
      try
        Stmt := DB.Prepare('SELECT count(*) FROM document_references WHERE available=0 AND external_uri IS NULL');
        if Stmt.Step <> SQLITE_ROW then
          raise EOpcServiceError.Create(secBundleCorrupt,
            'Cannot read unresolved-link count');
        Unresolved := Stmt.ColumnInt64(0);
      finally
        DB.Close;
      end;
      Obj.Add('unresolved_local_links', Unresolved);
      Obj.Add('reader_compatible', True);
      WriteLn(CanonicalJsonUtf8(Obj));
    finally
      Obj.Free;
    end;
  end else
    WriteLn('Bundle verified: ', Manifest.IndexName, ' ', Manifest.BundleDigest);
end;

procedure RunRuntimeConfig;
var BundlePath, ModelPath, OptionName, Value: UTF8String;
  Arg, Limit: Integer; TextOnly, HaveLimit: Boolean;
  Manifest: TBundleManifestData; Usearch: IUsearchAPI;
begin
  BundlePath := ''; ModelPath := ''; TextOnly := False; HaveLimit := False;
  Limit := 2; Arg := 2;
  while Arg<=ParamCount do begin
    OptionName := UTF8String(ParamStr(Arg));
    if OptionName='--text-only' then begin
      if TextOnly then raise EOpcCoreError.Create(cekInvalidArgument,'Duplicate --text-only');
      TextOnly := True;
    end else begin
      if (OptionName<>'--bundle') and (OptionName<>'--model-directory') and
         (OptionName<>'--inference-limit') then
        raise EOpcCoreError.Create(cekInvalidArgument,'Unknown runtime-config option');
      Value := OptionValue(string(OptionName),Arg);
      if (Value='') or (Copy(Value,1,2)='--') then
        raise EOpcCoreError.Create(cekInvalidArgument,'Missing option value');
      if OptionName='--bundle' then begin
        if BundlePath<>'' then raise EOpcCoreError.Create(cekInvalidArgument,'Duplicate --bundle');
        BundlePath := Value;
      end else if OptionName='--model-directory' then begin
        if ModelPath<>'' then raise EOpcCoreError.Create(cekInvalidArgument,'Duplicate --model-directory');
        ModelPath := Value;
      end else begin
        if HaveLimit or not TryStrToInt(string(Value),Limit) then
          raise EOpcCoreError.Create(cekInvalidArgument,'Invalid or duplicate --inference-limit');
        HaveLimit := True;
      end;
    end;
    Inc(Arg);
  end;
  { Argument checks precede bundle and native resource reads. }
  ValidateRuntimeConfigOptions(BundlePath,ModelPath,TextOnly,Limit);
  Manifest := ReadManifest(BundlePath);
  Usearch := nil;
  if Manifest.SearchProfile=spHnsw then Usearch := UsearchAPI;
  Manifest := VerifyBundle(BundlePath,TOpcOptionalString.None,SQLiteLibrary,Usearch);
  WriteLn(StdioRuntimeConfig(Manifest,BundlePath,ModelPath,TextOnly,Limit));
end;

function RunPackCLI: LongInt;
begin
  Result := 0;
  try
    if ParamCount = 0 then begin Usage; Exit(2); end;
    if (ParamStr(1) = '--help') or (ParamStr(1) = 'help') then begin Usage; Exit(0); end;
    if ParamStr(1) = 'build' then RunBuild
    else if ParamStr(1) = 'verify' then RunVerifiedCommand(False)
    else if ParamStr(1) = 'inspect' then RunVerifiedCommand(True)
    else if ParamStr(1) = 'runtime-config' then RunRuntimeConfig
    else begin Usage; Exit(2); end;
  except
    on E: EOpcServiceError do begin
      WriteLn(ErrOutput, OpcServiceErrorCodeName(E.Code), ': ', E.Message);
      Result := 1;
    end;
    on E: Exception do begin
      WriteLn(ErrOutput, 'opc-pack: ', E.Message);
      Result := 2;
    end;
  end;
end;

end.
