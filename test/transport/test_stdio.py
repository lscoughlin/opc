#!/usr/bin/env python3
"""Exercise the native stdio process through independent JSON-RPC clients."""
import json
import os
from pathlib import Path
import select
import subprocess
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
BINARY = Path(os.environ.get('OPC_STDIO_FIXTURE', ROOT/'out/stdio-check/opc-stdio-fixture'))


def modern(method, params=None, request_id=1):
    values = dict(params or {})
    values['_meta'] = {'io.modelcontextprotocol/protocolVersion': '2026-07-28',
                       'io.modelcontextprotocol/clientCapabilities': {}}
    return dict(jsonrpc='2.0', id=request_id, method=method, params=values)


def call(tool, arguments=None, request_id=1):
    return modern('tools/call', dict(name=tool, arguments=arguments or {}), request_id)


class Client:
    def __init__(self, *options):
        self.process = subprocess.Popen([str(BINARY), *options], cwd=ROOT,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE, bufsize=0)
        self.pending = b''

    def write(self, data):
        while data:
            size = os.write(self.process.stdin.fileno(), data)
            data = data[size:]

    def send(self, value):
        self.write(json.dumps(value, ensure_ascii=False).encode() + b'\n')

    def read(self, timeout=5):
        deadline = time.monotonic() + timeout
        while b'\n' not in self.pending:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.process.stdout], [], [], remaining)[0]:
                raise AssertionError('stdio response timeout')
            part = os.read(self.process.stdout.fileno(), 65536)
            if not part:
                raise AssertionError('stdio ended before a complete response')
            self.pending += part
        line, self.pending = self.pending.split(b'\n', 1)
        return json.loads(line)

    def finish(self, expected=0):
        if not self.process.stdin.closed:
            self.process.stdin.close()
        status = self.process.wait(timeout=5)
        errors = self.process.stderr.read()
        if status != expected:
            raise AssertionError((status, expected, errors))
        if status == 0 and errors:
            raise AssertionError(errors)
        return errors

    def close(self):
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait(timeout=5)
        for stream in (self.process.stdin, self.process.stdout, self.process.stderr):
            if not stream.closed:
                stream.close()


class StdioProcessTests(unittest.TestCase):
    def client(self, *options):
        client = Client(*options)
        self.addCleanup(client.close)
        return client

    def golden(self, revision):
        client = self.client()
        transcript = json.loads((ROOT/f'test/fixtures/contracts/protocol/{revision}.json').read_text())
        for frame in transcript['frames']:
            client.send(frame['request'])
            if 'response' not in frame:
                continue
            actual = client.read()
            expected = frame['response']
            self.assertEqual(expected['id'], actual['id'])
            if 'error' in expected:
                self.assertEqual(expected['error'], actual['error'])
            elif 'structuredContent' in expected['result']:
                self.assertEqual(expected['result']['structuredContent'], actual['result']['structuredContent'])
                self.assertEqual(expected['result']['isError'], actual['result']['isError'])
            else:
                self.assertIn('result', actual)
            if revision == '2026-07-28' and 'result' in actual:
                self.assertEqual('complete', actual['result']['resultType'])
        client.finish()

    def test_legacy_all_tools(self):
        self.golden('2025-11-25')

    def test_modern_all_tools(self):
        self.golden('2026-07-28')

    def test_partial_unicode_and_escaped_newline(self):
        client = self.client()
        request = call('search', {'index': 'manual', 'query': 'café\n中'}, 'a\n😀')
        encoded = json.dumps(request, ensure_ascii=False).encode() + b'\n'
        for byte in encoded:
            client.write(bytes([byte]))
        response = client.read()
        self.assertEqual(request['id'], response['id'])
        self.assertFalse(response['result']['isError'])
        client.finish()

    def test_burst_initialization_and_requests(self):
        client = self.client()
        frames = [dict(jsonrpc='2.0', id=1, method='initialize', params=dict(
            protocolVersion='2025-11-25', capabilities={}, clientInfo=dict(name='test', version='1'))),
            dict(jsonrpc='2.0', method='notifications/initialized')]
        frames += [dict(jsonrpc='2.0', id=i, method='tools/call',
                        params=dict(name='list_indexes', arguments={})) for i in range(2, 10)]
        client.write(b''.join(json.dumps(frame).encode()+b'\n' for frame in frames))
        responses = [client.read() for _ in range(9)]
        self.assertEqual(set(range(1, 10)), {frame['id'] for frame in responses})
        self.assertTrue(all('result' in frame for frame in responses))
        client.finish()

    def test_malformed_and_oversized_frames_recover(self):
        client = self.client('--small-frame')
        client.write(b'{\n\xff\n' + b'x'*600 + b'\n')
        self.assertEqual([-32700, -32700, -32600],
                         sorted(client.read()['error']['code'] for _ in range(3)))
        client.send(modern('server/discover'))
        self.assertIn('supportedVersions', client.read()['result'])
        client.finish()

    def test_immediate_cancellation_and_admission(self):
        client = self.client('--wait', '--one-worker')
        search = call('search', {'index': 'manual', 'query': 'wait'}, 1)
        extra = call('search', {'index': 'manual', 'query': 'overload'}, 2)
        cancel = dict(jsonrpc='2.0', method='notifications/cancelled', params={'requestId': 1})
        client.write(b''.join(json.dumps(frame).encode()+b'\n' for frame in [search, extra, cancel]))
        responses = {frame['id']: frame for frame in [client.read(), client.read()]}
        self.assertEqual(-32000, responses[2]['error']['code'])
        self.assertEqual('cancelled', responses[1]['result']['structuredContent']['code'])
        client.finish()

    def test_duplicate_pending_ids(self):
        client = self.client('--wait')
        frames = [call('search', {'index': 'manual', 'query': 'wait'}, 1),
                  modern('tools/list', request_id=1),
                  dict(jsonrpc='2.0', method='notifications/cancelled', params={'requestId': 1})]
        client.write(b''.join(json.dumps(frame).encode()+b'\n' for frame in frames))
        responses = [client.read(), client.read()]
        self.assertEqual([-32600], [frame['error']['code'] for frame in responses if 'error' in frame])
        self.assertEqual(['cancelled'], [frame['result']['structuredContent']['code']
                                       for frame in responses if 'result' in frame])
        client.finish()

    def test_oversize_partial_frame_recovers(self):
        client = self.client('--small-frame')
        client.write(b'x'*600)
        self.assertEqual(-32600, client.read()['error']['code'])
        client.write(b'ignored tail\n')
        client.send(modern('server/discover'))
        self.assertIn('supportedVersions', client.read()['result'])
        client.finish()

    def test_eof_cancels_slow_work(self):
        client = self.client('--wait', '--short')
        client.send(call('search', {'index': 'manual', 'query': 'wait'}))
        client.process.stdin.close()
        self.assertEqual('cancelled', client.read()['result']['structuredContent']['code'])
        client.finish(124)

    def test_large_result_is_one_complete_frame(self):
        client = self.client('--large')
        client.send(call('fetch_document', {'index': 'manual', 'name': 'details.md'}))
        response = client.read()
        self.assertEqual('x'*2000000, response['result']['structuredContent']['text'])
        client.finish()

    def test_output_stall_has_bounded_failure(self):
        client = self.client('--large', '--short')
        client.send(call('fetch_document', {'index': 'manual', 'name': 'details.md'}))
        start = time.monotonic()
        client.process.wait(timeout=5)
        self.assertEqual(74, client.process.returncode)
        self.assertLess(time.monotonic()-start, 3)
        self.assertIn(b'status 74', client.process.stderr.read())

    def test_closed_output_has_bounded_failure(self):
        client = self.client('--short')
        client.process.stdout.close()
        client.send(modern('server/discover'))
        client.process.stdin.close()
        self.assertEqual(74, client.process.wait(timeout=5))


if __name__ == '__main__':
    unittest.main()
