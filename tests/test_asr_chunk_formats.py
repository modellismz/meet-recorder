"""Offline checks for endpoint configuration, ASR chunk formats and provider error handling.

Everything here runs against a throwaway endpoints.json and a faked HTTPSConnection, so no test
in this file can reach a real endpoint or upload audio anywhere.
"""
import json
import sys
import tempfile
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import remote_api
import mom_pipeline

CONFIG = {'gateway': 'https://gateway.example.test/v1',
          'models': {'asr': {'gateway': 'unit-asr', 'openai': 'unit-openai-asr'},
                     'llm': {'gateway': 'unit-llm'}}}


class FakeResponse:
    def __init__(self, status, body):
        self.status, self._body = status, body

    def read(self):
        return self._body


class FakeConnection:
    response = (200, json.dumps({'text': 'ok'}).encode())
    sent = []

    def __init__(self, host, **kwargs):
        self.host = host

    def connect(self):
        pass

    def request(self, method, path, body=None, headers=None):
        FakeConnection.sent.append((method, path, body, headers))

    def getresponse(self):
        return FakeResponse(*FakeConnection.response)

    def close(self):
        pass


class EndpointCase(unittest.TestCase):
    """Shared fixture, a temp endpoints.json plus a faked transport, restored after each case."""

    real_connection = remote_api.http.client.HTTPSConnection

    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.config = self.dir / 'endpoints.json'
        self.config.write_text(json.dumps(CONFIG))
        self.endpoints_path = remote_api.ENDPOINTS_PATH
        self.pipeline_config = dict(mom_pipeline.CONFIG)
        remote_api.ENDPOINTS_PATH = self.config
        FakeConnection.sent = []
        FakeConnection.response = (200, json.dumps({'text': 'ok'}).encode())
        remote_api.http.client.HTTPSConnection = FakeConnection

    def tearDown(self):
        remote_api.ENDPOINTS_PATH = self.endpoints_path
        remote_api.http.client.HTTPSConnection = self.real_connection
        mom_pipeline.CONFIG.clear()
        mom_pipeline.CONFIG.update(self.pipeline_config)

    def api(self, **credentials):
        return remote_api.RemoteAPI('gateway', dict({'Gateway': 'test-key'}, **credentials))


class EndpointsFile(EndpointCase):
    def test_urls_come_from_the_config_file(self):
        bases, _ = remote_api.endpoints()
        self.assertEqual(bases['gateway'], 'https://gateway.example.test/v1')
        self.assertEqual(bases['openai'], remote_api.OPENAI_BASE, 'OpenAI stays on the public base')

    def test_model_ids_come_from_the_config_file(self):
        _, models = remote_api.endpoints()
        self.assertEqual(models['asr'], {'gateway': 'unit-asr', 'openai': 'unit-openai-asr'})
        self.assertEqual(models['llm']['gateway'], 'unit-llm')

    def test_the_openai_text_model_has_a_public_default(self):
        _, models = remote_api.endpoints()
        self.assertEqual(models['llm']['openai'], 'gpt-6.1-terra',
                         'a fresh endpoints.json should still produce a working OpenAI request')

    def test_an_absent_file_leaves_the_gateway_unconfigured(self):
        remote_api.ENDPOINTS_PATH = self.dir / 'absent.json'
        bases, models = remote_api.endpoints()
        self.assertFalse(bases.get('gateway'), 'a missing file must not invent a gateway URL')
        self.assertEqual(models['llm']['openai'], 'gpt-6.1-terra', 'OpenAI must keep working without the file')


class RequestShape(EndpointCase):
    def test_the_client_follows_the_configured_prefix(self):
        api = self.api()
        self.assertEqual(api.host, 'gateway.example.test')
        self.assertEqual(api.prefix, '/v1')

    def test_the_upload_uses_the_path_and_metadata_of_the_chosen_format(self):
        self.api().transcribe(b'fake-mp3-bytes', 'unit-asr', 'chunk.mp3', 'audio/mpeg')
        method, path, body, headers = FakeConnection.sent[-1]
        self.assertEqual(method, 'POST')
        self.assertEqual(path, '/v1/audio/transcriptions')
        self.assertIn(b'filename="chunk.mp3"', body)
        self.assertIn(b'Content-Type: audio/mpeg', body)
        self.assertIn(b'name="model"', body)
        self.assertIn(b'unit-asr', body)
        self.assertTrue(headers['Authorization'].startswith('Bearer '))
        self.assertIn('multipart/form-data; boundary=', headers['Content-Type'])

    def test_an_empty_asr_model_is_refused_before_any_upload(self):
        with self.assertRaises(RuntimeError) as caught:
            self.api().transcribe(b'bytes', '')
        self.assertIn('Select an ASR model', str(caught.exception))
        self.assertEqual(FakeConnection.sent, [], 'the guard must run before the request is built')

    def test_an_unconfigured_gateway_explains_how_to_configure_it(self):
        remote_api.ENDPOINTS_PATH = self.dir / 'absent.json'
        with self.assertRaises(RuntimeError) as caught:
            remote_api.RemoteAPI('gateway', {'Gateway': 'k'})
        self.assertIn('endpoints.example.json', str(caught.exception))


class ChunkFormats(EndpointCase):
    def test_mp3_leads_because_a_firewall_blocked_aac_payloads(self):
        self.assertEqual(mom_pipeline.ASR_CHUNK_FORMATS[0][1], 'audio/mpeg')

    def test_every_offered_format_is_audio_with_an_explicit_bitrate(self):
        self.assertGreaterEqual(len(mom_pipeline.ASR_CHUNK_FORMATS), 2, 'an AAC fallback is expected')
        for name, mime, codec in mom_pipeline.ASR_CHUNK_FORMATS:
            self.assertIn(mime, {'audio/mpeg', 'audio/mp4'})
            self.assertTrue(name.startswith('chunk.'))
            self.assertEqual(codec[:1], ['-c:a'])
            self.assertIn('-b:a', codec)


class ErrorClassification(EndpointCase):
    def unavailable(self, status, body):
        FakeConnection.response = (status, body)
        with self.assertRaises(remote_api.ProviderUnavailable) as caught:
            self.api().transcribe(b'bytes', 'unit-asr', 'chunk.mp3', 'audio/mpeg')
        return str(caught.exception)

    def test_a_firewall_block_page_counts_as_an_unavailable_provider(self):
        message = self.unavailable(403, b'<!DOCTYPE html><html><title>Attention Required!</title></html>')
        self.assertIn('security service', message)
        self.assertIn('403', message)

    def test_server_errors_count_as_unavailable_and_keep_the_server_message(self):
        message = self.unavailable(503, json.dumps({'error': {'message': 'upstream busy'}}).encode())
        self.assertIn('upstream busy', message)

    def test_rate_limiting_counts_as_unavailable(self):
        self.assertIn('429', self.unavailable(429, json.dumps({'error': {'message': 'slow down'}}).encode()))

    def test_a_rejected_payload_stays_fatal_instead_of_switching_provider(self):
        FakeConnection.response = (400, json.dumps({'error': {'message': 'model is not supported'}}).encode())
        with self.assertRaises(RuntimeError) as caught:
            self.api().transcribe(b'bytes', 'unit-asr', 'chunk.mp3', 'audio/mpeg')
        self.assertIn('model is not supported', str(caught.exception))
        self.assertNotIsInstance(caught.exception, remote_api.ProviderUnavailable,
                                 'a bug of ours must not be papered over by asking another provider')


class ProviderChain(EndpointCase):
    keyed = {'Gateway': 'g', 'OpenAI': 'o'}

    def chain(self, kind, primary, model, credentials=None, config=None):
        mom_pipeline.CONFIG = dict(config or {}, credentials=credentials or self.keyed)
        return mom_pipeline.provider_chain(kind, primary, model, credentials or self.keyed)

    def test_consent_adds_openai_after_the_gateway(self):
        self.assertEqual(self.chain('asr', 'gateway', 'unit-asr', config={'fallbackOpenAI': True}),
                         [('gateway', 'unit-asr'), ('openai', 'unit-openai-asr')])

    def test_the_text_chain_uses_the_public_openai_model(self):
        self.assertEqual(self.chain('llm', 'gateway', 'unit-llm', config={'fallbackOpenAI': True}),
                         [('gateway', 'unit-llm'), ('openai', 'gpt-6.1-terra')])

    def test_a_saved_per_provider_model_beats_the_config_default(self):
        chain = self.chain('asr', 'gateway', 'unit-asr',
                           config={'fallbackOpenAI': True, 'asrModels': {'openai': 'chosen-openai-asr'}})
        self.assertEqual(chain, [('gateway', 'unit-asr'), ('openai', 'chosen-openai-asr')])

    def test_turning_consent_off_leaves_one_provider(self):
        self.assertEqual(self.chain('asr', 'gateway', 'unit-asr', config={'fallbackOpenAI': False}),
                         [('gateway', 'unit-asr')])

    def test_no_openai_key_means_no_fallback(self):
        self.assertEqual(len(self.chain('asr', 'gateway', 'unit-asr', credentials={'Gateway': 'g'},
                                        config={'fallbackOpenAI': True})), 1)

    def test_openai_primary_needs_no_fallback(self):
        self.assertEqual(len(self.chain('asr', 'openai', 'unit-openai-asr', config={'fallbackOpenAI': True})), 1)

    def test_local_whisper_never_gains_a_remote_provider(self):
        self.assertEqual(len(self.chain('asr', 'local', '', config={'fallbackOpenAI': True})), 1,
                         'choosing On this Mac must not silently upload audio')


if __name__ == '__main__':
    unittest.main()
