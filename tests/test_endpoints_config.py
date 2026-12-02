"""What the app does when no endpoint is configured, driven through the app itself.

A first run on a Mac with no endpoints.json used to default to a gateway that did not exist: the
choice was always listed and always selected, and the only hint that anything was wrong was an error
after recording. These cases read the app's own configuration summary — `--config-summary` — against
fixture endpoint files, so the rules are the ones the app acts on rather than a description of them.
"""
import importlib.util
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1]
BIN = root / 'Meet Recorder.app' / 'Contents' / 'MacOS' / 'MeetRecorder'
EXAMPLE = root / 'endpoints.example.json'


def summary(endpoint_file: Path):
    env = dict(os.environ, MEET_ENDPOINTS=str(endpoint_file))
    result = subprocess.run([str(BIN), '--config-summary'], capture_output=True, text=True, env=env, timeout=30)
    assert result.returncode == 0, result.stderr[-300:]
    return json.loads(result.stdout)


@unittest.skipUnless(BIN.exists(), 'the app binary is not built; CI typechecks without building')
class UnconfiguredIsSafe(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix='endpoints-test-'))
        self.file = self.dir / 'endpoints.json'

    def write(self, payload):
        self.file.write_text(json.dumps(payload))

    def test_no_file_at_all_defaults_to_the_transcriber_on_this_mac(self):
        data = summary(self.file)
        self.assertFalse(data['endpointFileExists'])
        self.assertFalse(data['gatewayConfigured'])
        self.assertEqual(data['afterMeetingASRDefault'], 'local',
                         'audio defaulted to a gateway that does not exist')

    def test_the_missing_notice_names_the_file_it_looked_for(self):
        data = summary(self.file)
        self.assertIn(str(self.file), data['notice'])

    def test_the_restart_requirement_is_stated_even_when_configured(self):
        self.write({'gateway': 'https://gateway.invalid/v1', 'models': {'asr': {'gateway': 'unit-asr'},
                                                                        'llm': {'gateway': 'unit-llm'}}})
        for path in (self.file, self.dir / 'absent.json'):
            self.assertIn('restart', summary(path)['restartNotice'].lower())

    def test_a_copied_template_does_not_count_as_configured(self):
        # This is the exact file a user is told to copy, so if placeholders read as configured, a
        # first run would store "your-gateway.example.test" as a model id and try to call it.
        self.file.write_text(EXAMPLE.read_text())
        data = summary(self.file)
        self.assertFalse(data['gatewayConfigured'], 'the example template read as a working endpoint')
        self.assertEqual(data['afterMeetingASRDefault'], 'local')
        self.assertFalse(data['gatewayASRModelStored'])
        self.assertFalse(data['gatewayTextModelStored'])
        self.assertFalse(data['providerChoiceStored'])

    def test_a_real_endpoint_offers_the_gateway_and_defaults_to_it(self):
        self.write({'gateway': 'https://gateway.invalid/v1', 'models': {'asr': {'gateway': 'unit-asr'},
                                                                        'llm': {'gateway': 'unit-llm'}}})
        data = summary(self.file)
        self.assertTrue(data['gatewayConfigured'])
        self.assertEqual(data['afterMeetingASRDefault'], 'gateway')
        self.assertTrue(data['gatewayASRModelStored'])
        self.assertTrue(data['gatewayTextModelStored'])
        self.assertEqual(data['notice'], '')

    def test_an_empty_gateway_value_is_not_configured(self):
        self.write({'gateway': '   ', 'models': {'asr': {'gateway': 'unit-asr'}}})
        self.assertFalse(summary(self.file)['gatewayConfigured'])

    def test_a_placeholder_model_id_is_never_stored(self):
        self.write({'gateway': 'https://gateway.invalid/v1',
                    'models': {'asr': {'gateway': 'changeme-asr'}, 'llm': {'gateway': 'your-model-id'}}})
        data = summary(self.file)
        self.assertTrue(data['gatewayConfigured'], 'the endpoint itself is real')
        self.assertFalse(data['gatewayASRModelStored'], 'an example model id would have been saved as a preference')
        self.assertFalse(data['gatewayTextModelStored'])

    def test_the_pipeline_reads_the_same_file_as_the_app(self):
        spec = importlib.util.spec_from_file_location('remote_api', root / 'remote_api.py')
        remote_api = importlib.util.module_from_spec(spec)
        os.environ['MEET_ENDPOINTS'] = str(self.file)
        spec.loader.exec_module(remote_api)
        self.write({'gateway': 'https://gateway.invalid/v1', 'models': {'asr': {'gateway': 'unit-asr'}}})
        bases, models = remote_api.endpoints()
        self.assertEqual(bases['gateway'], 'https://gateway.invalid/v1')
        self.assertEqual(models['asr']['gateway'], 'unit-asr')
        self.assertEqual(summary(self.file)['gatewayConfigured'], True)

    def test_the_template_shipped_in_the_repo_is_all_placeholders(self):
        payload = json.loads(EXAMPLE.read_text())
        values = [payload['gateway'], payload['models']['asr']['gateway'], payload['models']['llm']['gateway']]
        for value in values:
            self.assertTrue(any(marker in value.lower() for marker in ('example', '.test', 'your-', '<')),
                            f'{value} would be treated as a real endpoint')


if __name__ == '__main__':
    unittest.main()
