"""A meeting's actions meet the cards already on the board: same work, one card."""
import contextlib
import io
import json
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mom_pipeline
import remote_api

MATCH = {'actions': [{'deliverable': 'ส่งแผน pilot ให้ Acme'}, {'deliverable': 'Book the room'}, {'deliverable': 'Price it'}],
         'cards': [{'id': 'c1', 'title': 'Send pilot plan'}, {'id': 'c2', 'title': 'Fix OCR'}]}


class CheckedMatch(unittest.TestCase):
    def check(self, items=(), finished=()):
        return mom_pipeline.checked_match({'items': list(items), 'finished': list(finished)}, MATCH)

    def test_an_invented_card_is_new_work(self):
        items, _ = self.check([{'action': 0, 'title': 'ส่งแผน', 'card': 'c1'}, {'action': 1, 'title': 'Book room', 'card': 'c99'}])
        self.assertEqual([item['card'] for item in items], ['c1', None])

    def test_a_card_absorbs_one_action_and_an_action_is_used_once(self):
        items, _ = self.check([{'action': 0, 'title': 'a', 'card': 'c1'}, {'action': 1, 'title': 'b', 'card': 'c1'},
                               {'action': 0, 'title': 'again', 'card': None}, {'action': 9, 'title': 'x', 'card': None}])
        self.assertEqual([(item['action'], item['card']) for item in items], [(0, 'c1'), (1, None)])

    def test_finished_needs_a_real_card_that_got_no_new_action(self):
        _, finished = self.check([{'action': 0, 'title': 'a', 'card': 'c1'}],
                                 [{'card': 'c1', 'reason': 'x'}, {'card': 'c2', 'reason': 'OCR shipped'}, {'card': 'c7', 'reason': 'y'}])
        self.assertEqual(finished, [{'card': 'c2', 'reason': 'OCR shipped'}])


class Prompts(unittest.TestCase):
    def setUp(self):
        self.addCleanup(setattr, mom_pipeline, 'CONFIG', mom_pipeline.CONFIG)

    def test_the_match_costs_one_request_and_reports_checked_items(self):
        mom_pipeline.CONFIG = {'match': json.loads(json.dumps(MATCH)), 'credentials': {'Gateway': 'k'}}
        sent = []
        def chat(_self, model, prompt, schema):
            sent.append(prompt)
            return {'items': [{'action': 0, 'title': 'ส่งแผน pilot', 'card': 'c1'}], 'finished': []}
        args = types.SimpleNamespace(provider='gateway', llm_model='m')
        out = io.StringIO()
        with mock.patch.object(remote_api.RemoteAPI, '__init__', lambda *_: None), \
             mock.patch.object(remote_api.RemoteAPI, 'chat_schema', chat), contextlib.redirect_stdout(out):
            mom_pipeline.run_match(args)
        self.assertEqual(len(sent), 1)
        self.assertIn('"number": 2', sent[0])
        self.assertEqual(json.loads(out.getvalue())['items'][0]['card'], 'c1')

    def test_the_dictionary_reaches_questions_and_matches(self):
        mom_pipeline.CONFIG = {'dictionary': 'Blue Kite = blue guide'}
        for prompt in (mom_pipeline.question_prompt('q', '', []), mom_pipeline.match_prompt(MATCH), mom_pipeline.stream_context()):
            self.assertIn('Blue Kite = blue guide', prompt)
        mom_pipeline.CONFIG = {}
        self.assertNotIn('dictionary', mom_pipeline.match_prompt(MATCH))

    def test_openai_listens_for_the_right_spellings_and_the_gateway_is_left_alone(self):
        mom_pipeline.CONFIG = {'dictionary': 'Blue Kite = blue guide, บลูไคต์\nAcme'}
        names, sent = mom_pipeline.real_names(), {}
        self.assertEqual(names, ['Blue Kite', 'Acme'])
        for provider, model in (('openai', 'gpt-transcribe'), ('openai', 'gpt-4o-transcribe'), ('gateway', 'whisper')):
            api = object.__new__(remote_api.RemoteAPI); api.provider = provider
            api.request = lambda _path, body, _type: sent.update({model: body.decode()}) or {'text': 'ok'}
            api.transcribe(b'audio', model, words=names)
        self.assertEqual(sent['gpt-transcribe'].count('name="keywords[]"'), 2)
        self.assertIn('name="prompt"\r\n\r\nBlue Kite, Acme\r\n', sent['gpt-4o-transcribe'])
        self.assertNotIn('Blue Kite', sent['whisper'])

    def test_stream_context_reaches_a_question_only_when_there_is_some(self):
        mom_pipeline.CONFIG = {}
        self.assertNotIn('workstream', mom_pipeline.question_prompt('q', '', []))
        mom_pipeline.CONFIG = {'context': 'Issue #4 is open'}
        self.assertIn('Issue #4 is open', mom_pipeline.question_prompt('q', '', []))

    def test_an_action_title_leads_in_the_minutes_and_old_data_still_renders(self):
        import tempfile
        base = {'owner': 'Nid', 'deliverable': 'Send the plan to Acme.', 'target': None, 'status': 'agreed', 'evidence': ''}
        with tempfile.TemporaryDirectory() as folder:
            mom_pipeline.write_minutes({'title': 'T', 'actions': [{**base, 'title': 'Pilot plan'}, base]}, Path(folder), 'English', 'a.m4a')
            text = (Path(folder) / 'MoM.txt').read_text()
            self.assertIn('<strong>Pilot plan</strong><br>Send', (Path(folder) / 'MoM.html').read_text())
        self.assertIn('Nid — Pilot plan: Send', text)
        self.assertIn('Nid — Send', text)


if __name__ == '__main__':
    unittest.main()
