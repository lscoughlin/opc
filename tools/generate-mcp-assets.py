#!/usr/bin/env python3
"""Embed the checked tool contracts in the native dispatcher."""
import json
from pathlib import Path
root = Path(__file__).resolve().parent.parent
source = root / 'schemas/tools/v1'
registry = json.loads((source / 'tools.json').read_text())
header = '''{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: mcp_contract_assets
notes:
  - this file is generated from the checked tool schemas
---
}
unit Opc.Mcp.Assets;
{$mode delphi}{$H+}
interface
function ToolAssetsJson: UTF8String;
implementation
function ToolAssetsJson: UTF8String;
begin
  Result :=
'''
tools = []
for tool in registry['tools']:
    tools.append(dict(name=tool['name'], description=tool['description'],
                      inputSchema=json.loads((source/tool['input_schema']).read_text()),
                      outputSchema=json.loads((source/tool['output_schema']).read_text())))
text = json.dumps(tools, ensure_ascii=True, separators=(',', ':'))
chunks = [text[i:i+180] for i in range(0, len(text), 180)]
body = ' +\n'.join("    '" + chunk.replace("'", "''") + "'" for chunk in chunks)
(root/'src/mcp/Opc.Mcp.Assets.pas').write_text(header+body+';\nend;\nend.\n')
