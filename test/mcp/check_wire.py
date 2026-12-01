#!/usr/bin/env python3
"""Check native dispatcher output against the pinned official schemas."""
import json
from importlib.metadata import version
from pathlib import Path
from jsonschema import Draft202012Validator

ROOT = Path(__file__).resolve().parents[2]
assert version('jsonschema') == '4.26.0', 'jsonschema 4.26.0 is required'
count = 0
for revision in ('2025-11-25', '2026-07-28'):
    upstream = json.loads((ROOT / f'schemas/mcp/{revision}/upstream.schema.json').read_text())
    transcript = json.loads((ROOT / f'test/fixtures/contracts/protocol/{revision}.json').read_text())
    frames = [frame for frame in transcript['frames'] if 'response' in frame]
    actual = [json.loads(line) for line in (ROOT / f'out/mcp-transcripts/{revision}.jsonl').read_text().splitlines()]
    assert len(actual) == len(frames)
    for frame, response in zip(frames, actual):
        method = frame['request']['method']
        schema = {'$schema': upstream['$schema'], '$defs': upstream['$defs']}
        if 'error' in response:
            schema['$ref'] = '#/$defs/JSONRPCErrorResponse'
        else:
            kind = {'initialize': 'InitializeResult', 'server/discover': 'DiscoverResult',
                    'tools/list': 'ListToolsResult', 'tools/call': 'CallToolResult'}[method]
            if revision == '2026-07-28':
                schema['$ref'] = '#/$defs/' + kind + 'Response'
            else:
                schema['allOf'] = [{'$ref': '#/$defs/JSONRPCResultResponse'},
                                   {'properties': {'result': {'$ref': '#/$defs/' + kind}}}]
        Draft202012Validator(schema).validate(response)
        assert response['id'] == frame['request']['id']
        if method == 'tools/call' and 'result' in response:
            tool = frame['request']['params']['name']
            result = response['result']
            schema_name = 'error.schema.json' if result['isError'] else tool + '.output.schema.json'
            tool_schema = json.loads((ROOT / 'schemas/tools/v1' / schema_name).read_text())
            Draft202012Validator(tool_schema).validate(result['structuredContent'])
        if method == 'tools/list' and 'result' in response:
            for tool in response['result']['tools']:
                for member, suffix in [('inputSchema', '.input.schema.json'), ('outputSchema', '.output.schema.json')]:
                    current = json.loads((ROOT/'schemas/tools/v1'/(tool['name']+suffix)).read_text())
                    assert tool[member] == current, tool['name'] + ' schema has drifted'
        count += 1
print(f'validated {count} native responses against both pinned official schemas and the tool contracts')
