{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: onnx_runtime_probe
notes:
  - this checks the ONNX Runtime C API entry point
---
}
program onnx_api;

{$mode delphi}{$H+}

uses
  Dynlibs, SysUtils;

type
  TOrtGetApiBase = function: Pointer; cdecl;

var
  LibraryHandle: TLibHandle;
  GetApiBase: TOrtGetApiBase;
  ApiBase: Pointer;
begin
  if ParamCount <> 1 then
    raise Exception.Create('Usage: onnx_api <library-path>');
  LibraryHandle := LoadLibrary(ParamStr(1));
  if LibraryHandle = NilHandle then
    raise Exception.Create('The ONNX Runtime library cannot load');
  try
    GetApiBase := TOrtGetApiBase(GetProcedureAddress(LibraryHandle, 'OrtGetApiBase'));
    if not Assigned(GetApiBase) then
      raise Exception.Create('OrtGetApiBase is not exported');
    ApiBase := GetApiBase();
    if ApiBase = nil then
      raise Exception.Create('OrtGetApiBase returned nil');
    WriteLn('OrtGetApiBase returned a non-nil API table');
  finally
    UnloadLibrary(LibraryHandle);
  end;
end.
