"""A meeting cannot spend more network than its own length allows.

A 49 minute meeting is 17 chunks, and each chunk has two audio formats and up to two providers, so
before this guard a wrong key or a throttling endpoint turned one Generate MoM into about 68
uploads of roughly 1.4 MB, each against a 180 second timeout. These cases drive the transport
against a fake server that keeps refusing, with the audio encoding stubbed out so no test here
needs ffmpeg, a network or a real key.
"""
import io
import json
import re
import sys
import tempfile
import types
import unittest
from contextlib import redirect_stdout
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import mom_pipeline
import remote_api
from remote_api import BudgetExhausted, ProviderUnavailable, RequestBudget, RemoteAPI

CONFIG = {'gateway': 'https://gateway.example.test/v1',
          'models': {'asr': {'gateway': 'unit-asr', 'openai': 'unit-openai-asr'},
                     'llm': {'gateway': 'unit-llm', 'openai': 'gpt-6.1-terra'}}}
BLOCK_PAGE = b'<!DOCTYPE html><html><title>Attention Required!</title></html>'
FAKE_SHUTIL = types.SimpleNamespace(which=lambda _name: 'ffmpeg')


def refused(status, message='nope', headers=None):
    return (status, json.dumps({'error': {'message': message}}).encode(), headers or {})


def blocked():
    return (403, BLOCK_PAGE, {})


def accepted(text='speech'):
    return (200, json.dumps({'text': text}).encode(), {})


class FakeConnection:
    """A server whose answer is decided by the model and file name in the request.

    Keying on the request rather than a queue keeps each case readable, and lets one test say
    "the gateway blocks this payload but accepts the re-encoded one" without counting requests.
    """

    rule = staticmethod(lambda model, filename: accepted())
    sent = []

    def __init__(self, host, **kwargs):
        self.host = host

    def connect(self):
        pass

    def request(self, method, path, body=None, headers=None):
        text = (body or b'').decode('latin-1')
        model = re.search(r'name="model"\r\n\r\n([^\r]+)', text)
        name = re.search(r'filename="([^"]+)"', text)
        FakeConnection.sent.append((path, model and model.group(1), name and name.group(1)))

    def getresponse(self):
        model, filename = FakeConnection.sent[-1][1], FakeConnection.sent[-1][2]
        status, body, headers = FakeConnection.rule(model, filename)
        return FakeResponse(status, body, headers)

    def close(self):
        pass


class FakeResponse:
    def __init__(self, status, body, headers):
        self.status, self._body, self._headers = status, body, headers

    def read(self):
        return self._body

    def getheader(self, name, default=None):
        return self._headers.get(name, default)


class TransportCase(unittest.TestCase):
    real_connection = staticmethod(remote_api.http.client.HTTPSConnection)

    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        (self.dir / 'endpoints.json').write_text(json.dumps(CONFIG))
        self.endpoints_path = remote_api.ENDPOINTS_PATH
        remote_api.ENDPOINTS_PATH = self.dir / 'endpoints.json'
        self.encode_chunk = mom_pipeline.encode_chunk
        mom_pipeline.encode_chunk = self._encode
        FakeConnection.rule = staticmethod(lambda model, filename: accepted())
        FakeConnection.sent = []
        remote_api.http.client.HTTPSConnection = FakeConnection
        self.credentials = {'Gateway': 'g', 'OpenAI': 'o'}
        self.args = types.SimpleNamespace(audio=Path('/tmp/meeting.m4a'))
        self.silent = redirect_stdout(io.StringIO())
        self.silent.__enter__()

    def tearDown(self):
        self.silent.__exit__(None, None, None)
        remote_api.ENDPOINTS_PATH = self.endpoints_path
        remote_api.http.client.HTTPSConnection = self.real_connection
        mom_pipeline.encode_chunk = self.encode_chunk

    def _encode(self, ffmpeg, audio, index, destination, codec):
        destination.write_bytes(b'fake-audio-bytes')

    def one_chunk(self, budget, health=None, chain=None):
        return mom_pipeline.transcribe_chunk(self.args, chain or [('gateway', 'unit-asr')], self.credentials,
                                             0, 1, FAKE_SHUTIL, budget, health or mom_pipeline.ProviderHealth())


class UploadCap(TransportCase):
    def test_a_refusing_endpoint_stops_at_the_budget(self):
        FakeConnection.rule = staticmethod(lambda model, filename: blocked())
        budget = RequestBudget(4, 'transcription')
        chain = [('gateway', 'unit-asr'), ('openai', 'unit-openai-asr')]
        with self.assertRaises(RuntimeError):
            self.one_chunk(budget, chain=chain)
        self.assertEqual(budget.uploads, 4, 'two formats across two providers spends the whole budget')
        with self.assertRaises(BudgetExhausted):
            self.one_chunk(budget, chain=chain)
        self.assertEqual(budget.requests, 4, 'the run kept uploading past its budget')
        self.assertIn('4', budget.summary())

    def test_the_cap_scales_with_the_length_of_the_meeting(self):
        self.assertEqual(RequestBudget(2 * 17, 'transcription').max_requests, 34,
                         'a 49 minute meeting should be allowed 34 uploads and no more')

    def test_only_audio_uploads_count_as_uploads(self):
        def rule(model, filename):
            if filename is None:  # a chat completion, not an upload
                return (200, json.dumps({'choices': [{'message': {'content': '{}'}}]}).encode(), {})
            return accepted('ok')
        FakeConnection.rule = staticmethod(rule)
        budget = RequestBudget(5, 'minutes')
        RemoteAPI('gateway', self.credentials, budget).chat_schema('unit-llm', 'prompt', {})
        self.assertEqual(budget.uploads, 0, 'a text call is not an upload')
        RemoteAPI('gateway', self.credentials, budget).transcribe(b'bytes', 'unit-asr')
        self.assertEqual(budget.uploads, 1)


class RateLimiting(TransportCase):
    def test_the_server_wait_is_honoured_up_to_twice(self):
        slept = []
        budget = RequestBudget(10, 'transcription', sleep=slept.append)
        api = RemoteAPI('gateway', self.credentials, budget)
        FakeConnection.rule = staticmethod(lambda model, filename: refused(429, 'slow down', {'Retry-After': '30'}))
        for _ in range(3):
            with self.assertRaises(ProviderUnavailable):
                api.transcribe(b'bytes', 'unit-asr')
        self.assertEqual(slept, [30, 30], 'the wait budget allows two waits, not three')
        self.assertEqual(budget.waited_seconds, 60)

    def test_an_absurd_wait_is_capped(self):
        slept = []
        budget = RequestBudget(10, 'transcription', sleep=slept.append)
        FakeConnection.rule = staticmethod(lambda model, filename: refused(429, 'slow down', {'Retry-After': '3600'}))
        with self.assertRaises(ProviderUnavailable):
            RemoteAPI('gateway', self.credentials, budget).transcribe(b'bytes', 'unit-asr')
        self.assertEqual(slept, [60], 'a server asking for an hour must not hold a meeting open')

    def test_a_zero_wait_does_not_sleep_at_all(self):
        slept = []
        budget = RequestBudget(10, 'transcription', sleep=slept.append)
        FakeConnection.rule = staticmethod(lambda model, filename: refused(429, 'slow down', {'Retry-After': '0'}))
        with self.assertRaises(ProviderUnavailable):
            RemoteAPI('gateway', self.credentials, budget).transcribe(b'bytes', 'unit-asr')
        self.assertEqual(slept, [])


class FormatRetry(TransportCase):
    def test_a_firewall_block_re_encodes_the_chunk_once(self):
        def rule(model, filename):
            return blocked() if filename == 'chunk.mp3' else accepted('speech from the re-encoded chunk')
        FakeConnection.rule = staticmethod(rule)
        budget = RequestBudget(10, 'transcription')
        self.assertEqual(self.one_chunk(budget), 'speech from the re-encoded chunk')
        self.assertEqual(budget.uploads, 2, 'the blocked payload plus the re-encoded one')
        self.assertEqual(budget.blocked, 1)
        self.assertEqual(budget.retried, 1)

    def test_a_rate_limit_does_not_waste_a_second_upload(self):
        FakeConnection.rule = staticmethod(lambda model, filename: refused(429, 'slow down'))
        budget = RequestBudget(10, 'transcription', sleep=lambda _s: None)
        with self.assertRaises(RuntimeError):
            self.one_chunk(budget)
        self.assertEqual(budget.uploads, 1, 're-encoding cannot fix a rate limit')
        self.assertEqual(budget.retried, 0)


class ProviderRetirement(TransportCase):
    def test_a_provider_that_keeps_failing_is_dropped_for_the_rest_of_the_run(self):
        def rule(model, filename):
            return refused(503, 'upstream busy') if model == 'unit-asr' else accepted('from openai')
        FakeConnection.rule = staticmethod(rule)
        budget = RequestBudget(20, 'transcription')
        health = mom_pipeline.ProviderHealth()
        chain = [('gateway', 'unit-asr'), ('openai', 'unit-openai-asr')]
        for index in range(4):
            mom_pipeline.transcribe_chunk(self.args, chain, self.credentials, index, 4, FAKE_SHUTIL, budget, health)
        self.assertTrue(health.retired('gateway'))
        self.assertEqual(budget.uploads, 6,
                         'two failures at the gateway then openai for each of the remaining chunks')

    def test_one_failure_does_not_retire_a_provider(self):
        self.assertFalse(mom_pipeline.ProviderHealth().note_failure('gateway'))
        health = mom_pipeline.ProviderHealth()
        health.note_failure('gateway')
        self.assertTrue(health.note_failure('gateway'))


class Reporting(TransportCase):
    def test_the_totals_a_verification_file_cites_are_the_ones_the_code_records(self):
        budget = RequestBudget(34, 'transcription')
        budget.spend(upload=True)
        budget.note_blocked()
        budget.note_retried()
        budget.note_fallback()
        self.assertEqual(budget.as_dict(), {'uploads': 1, 'requests': 1, 'blocked': 1, 'retried': 1,
                                            'waits': 0, 'waitedSeconds': 0, 'fallbacks': 1, 'budget': 34})
        for key in ('uploads', 'blocked', 'retried', 'fallbacks'):
            self.assertIn(key, budget.summary())

    def test_a_run_reports_its_spend_in_the_result(self):
        FakeConnection.rule = staticmethod(lambda model, filename: accepted('speech'))
        budget = RequestBudget(4, 'transcription')
        self.one_chunk(budget)
        self.assertEqual(budget.as_dict()['uploads'], 1)
        self.assertIn('uploads 1', budget.summary())


if __name__ == '__main__':
    unittest.main()
