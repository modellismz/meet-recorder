"""Check endpoint configuration, server ASR chunk formats and provider error handling offline."""
import json
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import remote_api
import mom_pipeline

# Point both modules at a throwaway endpoints.json so the test never depends on a real endpoint.
config = Path(tempfile.mkdtemp()) / 'endpoints.json'
config.write_text(json.dumps({'gateway': 'https://gateway.example.test/v1',
                             'models': {'asr': {'gateway': 'unit-asr', 'openai': 'unit-openai-asr'},
                                        'llm': {'gateway': 'unit-llm'}}}))
remote_api.ENDPOINTS_PATH = config

bases, models = remote_api.endpoints()
assert bases['gateway'] == 'https://gateway.example.test/v1' and bases['openai'] == remote_api.OPENAI_BASE, bases
assert models['asr'] == {'openai': 'unit-openai-asr', 'gateway': 'unit-asr'}, models
assert models['llm']['gateway'] == 'unit-llm' and models['llm']['openai'] == 'gpt-4.1-mini', models
print('PASS: endpoints.json supplies URLs and model IDs, with public OpenAI defaults')

sent = []


class FakeResponse:
    def __init__(self, status, body): self.status, self._body = status, body
    def read(self): return self._body


class FakeConnection:
    response = (200, json.dumps({'text': 'ok'}).encode())

    def __init__(self, host, **kwargs): self.host = host
    def connect(self): pass
    def request(self, method, path, body=None, headers=None): sent.append((method, path, body, headers))
    def getresponse(self): return FakeResponse(*self.response)
    def close(self): pass


remote_api.http.client.HTTPSConnection = FakeConnection
api = remote_api.RemoteAPI('gateway', {'Gateway': 'test-key'})
assert api.host == 'gateway.example.test' and api.prefix == '/v1', (api.host, api.prefix)

api.transcribe(b'fake-mp3-bytes', 'unit-asr', 'chunk.mp3', 'audio/mpeg')
method, path, body, headers = sent[-1]
assert path == '/v1/audio/transcriptions', path
assert b'filename="chunk.mp3"' in body and b'Content-Type: audio/mpeg' in body, body[:200]
assert b'name="model"' in body and b'unit-asr' in body
assert headers['Authorization'].startswith('Bearer ') and 'multipart/form-data; boundary=' in headers['Content-Type']
print('PASS: chunk upload uses the configured prefix and the format the loop chose')

# Cloudflare in front of a gateway can block a payload; MP3 has to lead, with AAC as fallback.
assert mom_pipeline.ASR_CHUNK_FORMATS[0][1] == 'audio/mpeg', mom_pipeline.ASR_CHUNK_FORMATS
assert len(mom_pipeline.ASR_CHUNK_FORMATS) >= 2, 'an AAC fallback is expected'
for name, mime, codec in mom_pipeline.ASR_CHUNK_FORMATS:
    assert mime in {'audio/mpeg', 'audio/mp4'} and name.startswith('chunk.'), (name, mime)
    assert codec[:1] == ['-c:a'] and '-b:a' in codec, codec
print('PASS: MP3 leads and ' + str(len(mom_pipeline.ASR_CHUNK_FORMATS)) + ' chunk formats are available')

sent.clear()
try:
    api.transcribe(b'bytes', '')
    raise AssertionError('an empty ASR model must be refused before any upload')
except RuntimeError as error:
    assert 'Select an ASR model' in str(error), error
assert not sent, 'the guard must run before the request is built'
print('PASS: missing ASR model stops before any audio leaves the Mac')

missing = remote_api.ENDPOINTS_PATH
remote_api.ENDPOINTS_PATH = config.parent / 'absent.json'
try:
    remote_api.RemoteAPI('gateway', {'Gateway': 'k'})
    raise AssertionError('an unconfigured gateway must be refused')
except RuntimeError as error:
    assert 'endpoints.example.json' in str(error), error
remote_api.ENDPOINTS_PATH = missing
print('PASS: an unconfigured gateway explains how to configure it')

FakeConnection.response = (403, b'<!DOCTYPE html><html><title>Attention Required!</title></html>')
try:
    api.transcribe(b'bytes', 'unit-asr', 'chunk.mp3', 'audio/mpeg')
    raise AssertionError('a WAF block must raise')
except remote_api.ProviderUnavailable as error:
    assert 'security service' in str(error) and '403' in str(error), error
print('PASS: an HTML block page is an unavailable provider (retryable elsewhere)')

FakeConnection.response = (503, json.dumps({'error': {'message': 'upstream busy'}}).encode())
try:
    api.transcribe(b'bytes', 'unit-asr', 'chunk.mp3', 'audio/mpeg')
    raise AssertionError('a 5xx must raise')
except remote_api.ProviderUnavailable as error:
    assert 'upstream busy' in str(error), error
print('PASS: 5xx is an unavailable provider')

FakeConnection.response = (400, json.dumps({'error': {'message': 'model is not supported'}}).encode())
try:
    api.transcribe(b'bytes', 'unit-asr', 'chunk.mp3', 'audio/mpeg')
    raise AssertionError('an API error must raise')
except RuntimeError as error:
    assert 'model is not supported' in str(error) and not isinstance(error, remote_api.ProviderUnavailable), error
print('PASS: a rejected payload stays fatal instead of switching provider')

# provider_chain decides the fallback: consent plus a saved key, and each provider keeps its own model IDs.
keyed = {'Gateway': 'g', 'OpenAI': 'o'}
mom_pipeline.CONFIG = {'credentials': keyed, 'fallbackOpenAI': True}
assert mom_pipeline.provider_chain('asr', 'gateway', 'unit-asr', keyed) == [('gateway', 'unit-asr'), ('openai', 'unit-openai-asr')]
assert mom_pipeline.provider_chain('llm', 'gateway', 'unit-llm', keyed) == [('gateway', 'unit-llm'), ('openai', 'gpt-4.1-mini')]
mom_pipeline.CONFIG['asrModels'] = {'gateway': 'chosen-asr', 'openai': 'chosen-openai-asr'}
assert mom_pipeline.provider_chain('asr', 'gateway', 'unit-asr', keyed) == [('gateway', 'unit-asr'), ('openai', 'chosen-openai-asr')]
mom_pipeline.CONFIG['fallbackOpenAI'] = False
assert mom_pipeline.provider_chain('asr', 'gateway', 'unit-asr', keyed) == [('gateway', 'unit-asr')]
mom_pipeline.CONFIG['fallbackOpenAI'] = True
assert len(mom_pipeline.provider_chain('asr', 'gateway', 'unit-asr', {'Gateway': 'g'})) == 1, 'no OpenAI key means no fallback'
assert len(mom_pipeline.provider_chain('asr', 'openai', 'unit-openai-asr', keyed)) == 1, 'OpenAI primary needs no fallback'
assert len(mom_pipeline.provider_chain('asr', 'local', '', keyed)) == 1, 'local Whisper must not gain a remote provider'
print('PASS: the OpenAI fallback needs consent and a saved key, and never mixes provider model IDs')
