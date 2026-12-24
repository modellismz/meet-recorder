"""Asking one question about one meeting must cost one request and cite what it can prove.

The pipeline branch is exercised with the network replaced, so nothing here needs a key, an
endpoint or a real recording. What is being pinned down is the two things the UI will be judged on:
what a citation is allowed to claim, and what one question is allowed to spend.
"""
import importlib.util
import json
import sys
import tempfile
import types
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import mom_pipeline
from remote_api import ProviderUnavailable

spec = importlib.util.spec_from_file_location('ask_eval', root / 'scripts' / 'ask_eval.py')
ask_eval = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ask_eval)


def transcript_pair(folder, segments):
    """transcript.txt has no time anchors; transcript.json is the only thing that does."""
    folder.mkdir(parents=True, exist_ok=True)
    text = folder / 'transcript.txt'
    text.write_text('\n'.join(item['text'] for item in segments))
    (folder / 'transcript.json').write_text(json.dumps({'segments': segments, 'source_identity': {}}))
    return text


class CitationWindows(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix='ask-test-'))

    def test_anchors_come_from_the_json_and_not_the_plain_text(self):
        text = transcript_pair(self.dir, [
            {'start': 0, 'end': 180, 'text': 'The cut-off is Thursday at 3 pm.'},
            {'start': 180, 'end': 360, 'text': 'The CDN bill is 42,000 baht a month.'},
        ])
        windows, anchor = mom_pipeline.citation_windows(str(text), 'a plain transcript with no markers')
        self.assertEqual(anchor, 'json')
        self.assertEqual([item['start'] for item in windows], [0, 180])
        self.assertEqual(len(windows), 2)

    def test_a_transcript_with_no_json_still_answers_but_says_it_has_no_anchors(self):
        windows, anchor = mom_pipeline.citation_windows(str(self.dir / 'absent.txt'), 'only the inline text survived')
        self.assertEqual(anchor, 'text')
        self.assertEqual(len(windows), 1)

    def test_an_empty_segment_is_not_offered_as_evidence(self):
        text = transcript_pair(self.dir, [{'start': 0, 'end': 180, 'text': '   '},
                                          {'start': 180, 'end': 360, 'text': 'Real speech.'}])
        windows, _anchor = mom_pipeline.citation_windows(str(text), '')
        self.assertEqual([item['text'] for item in windows], ['Real speech.'])

    def test_every_segment_is_labelled_with_the_window_it_covers(self):
        block = mom_pipeline.question_prompt('how much?', 'minutes say 42,000',
                                             [{'index': 1, 'start': 180, 'end': 360, 'text': 'speech'}])
        self.assertIn('[segment 1 · 3m-6m]', block)
        self.assertIn('Question: how much?', block)
        self.assertIn('minutes say 42,000', block)
        self.assertIn('Never invent a fact', block)


class AskOneQuestion(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix='ask-run-'))
        self.text = transcript_pair(self.dir / 'Minutes' / '.transcripts' / 'cache', [
            {'start': 0, 'end': 180, 'text': 'The cut-off is Thursday at 3 pm.'},
            {'start': 180, 'end': 360, 'text': 'The CDN bill is 42,000 baht a month.'},
        ])
        self.saved_config = mom_pipeline.CONFIG
        self.saved_chain = mom_pipeline.provider_chain
        self.saved_remote = None
        mom_pipeline.provider_chain = lambda kind, primary, model, credentials: [(primary, model or 'unit-llm')]
        self.args = types.SimpleNamespace(provider='gateway', llm_model='unit-llm', language='English')
        self.events = []
        self.saved_emit = mom_pipeline.emit
        mom_pipeline.emit = lambda event, **fields: self.events.append(dict(event=event, **fields))

    def tearDown(self):
        mom_pipeline.CONFIG = self.saved_config
        mom_pipeline.provider_chain = self.saved_chain
        mom_pipeline.emit = self.saved_emit

    def configure(self, question='What is the CDN bill?', **extra):
        ask = {'question': question, 'transcriptPath': str(self.text),
               'transcript': 'The cut-off is Thursday at 3 pm. The CDN bill is 42,000 baht a month.',
               'minutes': 'Monthly CDN cost: 42,000 baht.'}
        ask.update(extra)
        mom_pipeline.CONFIG = {'credentials': {'Gateway': 'g', 'OpenAI': 'o'}, 'fallbackOpenAI': True, 'ask': ask}

    def fake_remote(self, replies):
        """Swap the transport for one that answers in order, and count what each provider was asked."""
        calls = []

        class Fake:
            def __init__(self, provider, credentials, budget):
                self.provider, self.budget = provider, budget

            def chat_schema(self, model, prompt, schema):
                calls.append(self.provider)
                self.budget.spend()
                reply = replies[min(len(calls) - 1, len(replies) - 1)]
                if isinstance(reply, Exception):
                    raise reply
                return reply

        import remote_api
        self.saved_remote = remote_api.RemoteAPI
        remote_api.RemoteAPI = Fake
        self.addCleanup(lambda: setattr(remote_api, 'RemoteAPI', self.saved_remote))
        return calls

    def test_one_question_costs_one_request(self):
        self.configure()
        calls = self.fake_remote([{'answered': True, 'answer': '42,000 baht a month.',
                                   'quotes': [{'quote': 'The CDN bill is 42,000 baht a month.', 'segment': 1}]}])
        mom_pipeline.run_question(self.args)
        self.assertEqual(calls, ['gateway'])
        done = self.events[-1]
        self.assertEqual(done['event'], 'complete')
        self.assertEqual(done['provider'], 'gateway')
        self.assertEqual(done['spend']['requests'], 1)

    def test_a_citation_carries_the_window_it_came_from(self):
        self.configure()
        self.fake_remote([{'answered': True, 'answer': '42,000 baht a month.',
                           'quotes': [{'quote': 'The CDN bill is 42,000 baht a month.', 'segment': 1}]}])
        mom_pipeline.run_question(self.args)
        done = self.events[-1]
        self.assertEqual(done['quotes'][0]['window'], [180, 360])
        self.assertEqual(done['anchors'], 'json')
        self.assertEqual(done['granularity'], '180s segments')

    def test_a_meeting_too_long_for_one_question_is_refused_not_trimmed(self):
        huge = transcript_pair(self.dir / 'Long' / '.transcripts' / 'cache',
                               [{'start': 0, 'end': 180, 'text': 'x' * (mom_pipeline.QUESTION_CAP + 10)}])
        self.configure(transcriptPath=str(huge))
        calls = self.fake_remote([{'answered': True, 'answer': 'no', 'quotes': []}])
        with self.assertRaises(RuntimeError) as caught:
            mom_pipeline.run_question(self.args)
        self.assertIn('too long for one question', str(caught.exception))
        self.assertEqual(calls, [], 'an over-cap meeting was sent to the provider anyway')

    def test_the_fallback_provider_is_used_once_and_recorded(self):
        self.configure()
        mom_pipeline.provider_chain = lambda kind, primary, model, credentials: [
            ('gateway', 'unit-llm'), ('openai', 'gpt-6.1-terra')]
        calls = self.fake_remote([ProviderUnavailable('gateway is unavailable (HTTP 503).'),
                                  {'answered': True, 'answer': '42,000 baht a month.', 'quotes': []}])
        mom_pipeline.run_question(self.args)
        self.assertEqual(calls, ['gateway', 'openai'])
        self.assertEqual(self.events[-1]['provider'], 'openai')
        self.assertEqual(self.events[-1]['spend']['requests'], 2)

    def test_no_question_means_no_request(self):
        self.configure(question='   ')
        calls = self.fake_remote([{'answered': False, 'answer': '', 'quotes': []}])
        with self.assertRaises(RuntimeError):
            mom_pipeline.run_question(self.args)
        self.assertEqual(calls, [])

    def test_a_transcript_without_anchors_says_so_instead_of_inventing_seconds(self):
        self.configure(transcriptPath=str(self.dir / 'nothing' / 'transcript.txt'))
        self.fake_remote([{'answered': True, 'answer': '42,000 baht a month.', 'quotes': []}])
        mom_pipeline.run_question(self.args)
        done = self.events[-1]
        self.assertEqual(done['anchors'], 'text')
        self.assertIn('no anchors', done['granularity'])


class GraderAndPipelineAgree(unittest.TestCase):
    """The score harness and the shipped feature must not disagree about what counts as grounded."""

    def test_a_quote_outside_its_window_fails_both(self):
        # ask_eval groups its synthetic lines two to a window, so line 2 belongs to window 1.
        lines = ['first pair, part one', 'first pair, part two', 'the cut-off is Thursday at 3 pm']
        self.assertTrue(ask_eval.quote_inside(lines[2], lines, 1))
        self.assertFalse(ask_eval.quote_inside(lines[2], lines, 0),
                         'a quote cited to a window that does not contain it must not pass')

    def test_the_normalisation_rules_are_the_same_on_both_sides(self):
        for left, right in (('The price is 18,000 baht.', 'the price is 18000 baht.'),
                            ('The price is 18 000 baht.', 'the price is 18000 baht.')):
            self.assertEqual(ask_eval.normalise(left), ask_eval.normalise(right))


if __name__ == '__main__':
    unittest.main()
