{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: yaml_bridge
notes:
  - this declares the narrow LibYAML bridge interface
---
}
unit Opc.Ingest.Yaml.Native;

{$mode delphi}{$H+}
{$linklib opc_yaml_bridge}
{$linklib yaml}

interface

uses
  SysUtils;

type
  TOpcYamlDocument = Pointer;
  POpcYamlNode = Pointer;

const
  opcYamlOk = 0;
  opcYamlSyntaxError = 1;
  opcYamlExtraDocument = 2;
  opcYamlAliasLimit = 3;
  opcYamlDepthLimit = 4;
  opcYamlNodeLimit = 5;
  opcYamlNoMemory = 6;
  opcYamlNoNode = 0;
  opcYamlScalar = 1;
  opcYamlSequence = 2;
  opcYamlMapping = 3;

function opc_yaml_parse(ASource: PByte; ASourceLength: SizeUInt;
  out ADocument: TOpcYamlDocument; out AStatus: LongInt;
  out AErrorLine, AErrorColumn: SizeUInt; AErrorMessage: PAnsiChar;
  AErrorCapacity: SizeUInt): LongInt; cdecl; external 'opc_yaml_bridge';
procedure opc_yaml_document_free(ADocument: TOpcYamlDocument); cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_document_root(ADocument: TOpcYamlDocument): POpcYamlNode; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_document_alias_count(ADocument: TOpcYamlDocument): SizeUInt; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_node_kind(ANode: POpcYamlNode): LongInt; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_node_tag(ANode: POpcYamlNode; out ALength: SizeUInt): PByte; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_scalar_value(ANode: POpcYamlNode; out ALength: SizeUInt): PByte; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_scalar_style(ANode: POpcYamlNode): LongInt; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_scalar_plain_implicit(ANode: POpcYamlNode): LongInt; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_scalar_quoted_implicit(ANode: POpcYamlNode): LongInt; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_sequence_count(ANode: POpcYamlNode): SizeUInt; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_sequence_item(ANode: POpcYamlNode; AIndex: SizeUInt): POpcYamlNode; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_mapping_count(ANode: POpcYamlNode): SizeUInt; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_mapping_key(ANode: POpcYamlNode; AIndex: SizeUInt): POpcYamlNode; cdecl;
  external 'opc_yaml_bridge';
function opc_yaml_mapping_value(ANode: POpcYamlNode; AIndex: SizeUInt): POpcYamlNode; cdecl;
  external 'opc_yaml_bridge';

implementation

end.
