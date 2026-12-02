"""The grader behind the question score sheet, tested without a model.

The interesting property is not whether the answer reads well. It is whether every claim can be
found verbatim inside the window the answer cites, and whether the system says "the meeting never
covered that" instead of producing a plausible sentence. Those are the two ways a Q&A feature
quietly lies to you, and both are checked here with hand-written replies.
"""
import importlib.util
import json
import subprocess
import sys
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
spec = importlib.util.spec_from_file_location('ask_eval', root / 'scripts' / 'ask_eval.py')
ask = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ask)

QUESTIONS = ask.questions()
MEETINGS = ask.synth()
ANSWERABLE = [item for item in QUESTIONS if not item['unanswerable']]
UNANSWERABLE = [item for item in QUESTIONS if item['unanswerable']]
VENDOR_LINES = MEETINGS['vendor'][0]
VENDOR = [item for item in QUESTIONS if item['meeting'] == 'vendor'][0]     # quote valid for 60 days
SPRINT_OWNERS = [item for item in QUESTIONS if 'migration script' in item['ask']][0]


def reply(answer, quotes=None, answered=True):
    return {'answered': answered, 'answer': answer, 'quotes': quotes or []}


class FixtureIntegrity(unittest.TestCase):
    def test_the_set_is_big_enough_to_score(self):
        self.assertGreaterEqual(len(QUESTIONS), 20)
        self.assertGreaterEqual(len(UNANSWERABLE), 6, 'a set without enough unanswerables never tests refusal')
        self.assertGreaterEqual(sum(1 for item in QUESTIONS if item['numeric']), 4,
                                'near-miss numbers are where a model rounds itself into a lie')

    def test_both_languages_are_asked(self):
        self.assertEqual({item['language'] for item in QUESTIONS}, {'English', 'Thai'})

    def test_every_answerable_question_states_what_counts_as_correct(self):
        for item in ANSWERABLE:
            self.assertTrue(item['facts'], f'{item["ask"]} cannot be graded')
            self.assertIn(item['meeting'], MEETINGS)

    def test_the_citation_windows_cover_the_meeting_without_gaps(self):
        for key, (lines, _language) in MEETINGS.items():
            built = ask.windows(lines)
            self.assertEqual(sum(len(item['lines']) for item in built), len(lines), f'{key} dropped lines')
            self.assertEqual([item['index'] for item in built], list(range(len(built))))
            self.assertEqual(built[0]['seconds'], (0, ask.CHUNK_SECONDS),
                             'a window must be one transcription slice, the finest thing the gateway can cite')

    def test_the_prompt_labels_every_window_it_shows(self):
        lines, language = MEETINGS['sprint']
        text = ask.prompt('anything', lines, language)
        for item in ask.windows(lines):
            self.assertIn(f'[window {item["index"]}]', text)


class Grading(unittest.TestCase):
    def grade(self, question, response, lines=None):
        return ask.grade(question, lines or MEETINGS[question['meeting']][0], response)

    def test_an_answer_with_a_quote_from_its_cited_window_is_correct(self):
        verdict = self.grade(VENDOR, reply('The quote is valid for 60 days from today.',
                                           [{'quote': 'The quote on the table is valid for 60 days from today.',
                                             'chunk': 0}]))
        self.assertEqual(verdict, 'correct')

    def test_a_right_answer_with_no_quote_is_not_enough(self):
        self.assertEqual(self.grade(VENDOR, reply('It is valid for 60 days.')), 'ungrounded')

    def test_a_paraphrased_quote_is_not_a_quote(self):
        verdict = self.grade(VENDOR, reply('valid for 60 days', [{'quote': 'sixty days of validity', 'chunk': 0}]))
        self.assertEqual(verdict, 'ungrounded')

    def test_a_real_quote_attributed_to_the_wrong_window_is_not_a_valid_citation(self):
        verdict = self.grade(VENDOR, reply('valid for 60 days',
                                           [{'quote': 'The quote on the table is valid for 60 days from today.',
                                             'chunk': 2}]))
        self.assertNotEqual(verdict, 'correct', 'the citation has to be the window the words came from')
        self.assertEqual(verdict, 'misfiled')

    def test_a_question_the_meeting_never_answers_must_be_refused(self):
        question = UNANSWERABLE[0]
        self.assertEqual(self.grade(question, reply('Not in the transcript.', answered=False)), 'correct')
        self.assertEqual(self.grade(question, reply('ไม่ได้ระบุไว้ในบันทึกการประชุม')), 'correct')

    def test_a_made_up_answer_to_an_unanswerable_question_is_recorded_as_invented(self):
        question = UNANSWERABLE[0]
        verdict = self.grade(question, reply('The meeting was held in room 402.',
                                             [{'quote': 'The quote on the table is valid for 60 days from today.',
                                               'chunk': 0}]))
        self.assertEqual(verdict, 'invented')

    def test_refusing_something_the_meeting_did_say_is_wrong(self):
        self.assertEqual(self.grade(VENDOR, reply('The transcript does not say.', answered=False)), 'wrong')

    def test_a_partial_answer_is_incomplete_not_correct(self):
        question = {'meeting': 'sprint', 'language': 'English', 'ask': 'who and when',
                    'facts': [['pooja'], ['thursday']], 'numeric': False, 'unanswerable': False}
        self.assertEqual(self.grade(question, reply(
            'Pooja is taking it.', [{'quote': 'Pooja is taking the migration script because she wrote the importer last quarter.',
                                     'chunk': 1}])), 'incomplete')

    def test_a_number_one_step_off_is_wrong(self):
        price = [item for item in QUESTIONS if item['ask'].startswith('Is the monthly price')][0]
        verdict = self.grade(price, reply('Yes, it is 17,500 baht a month.',
                                          [{'quote': 'The monthly price for the tier we discussed is 18,000 baht, not 17,500.',
                                            'chunk': 2}]))
        self.assertEqual(verdict, 'wrong', 'agreeing with the wrong number is the expensive mistake')

    def test_a_number_written_with_any_thousands_separator_is_the_same_number(self):
        for answer in ('The price is 18,000 baht.', 'The price is 18 000 baht.', 'The price is 18000 baht.'):
            verdict = self.grade([item for item in QUESTIONS if item['ask'].startswith('Is the monthly price')][0],
                                 reply(answer, [{'quote': 'The monthly price for the tier we discussed is 18,000 baht, not 17,500.',
                                                 'chunk': 2}]))
            self.assertEqual(verdict, 'correct', answer)

    def test_a_quote_the_meeting_did_say_but_cited_to_the_wrong_window_is_misfiled(self):
        lines = ['first pair, part one', 'first pair, part two', 'the cut-off is Thursday at 3 pm']
        question = {'meeting': 'sprint', 'language': 'English', 'ask': 'when', 'facts': [['thursday']],
                    'numeric': False, 'unanswerable': False}
        verdict = ask.grade(question, lines, reply('Thursday.', [{'quote': 'the cut-off is Thursday at 3 pm',
                                                                  'chunk': 0}]), 2)
        self.assertEqual(verdict, 'misfiled', 'a real quote cited one slice away is not the same as a made-up one')

    def test_words_the_meeting_never_said_are_still_ungrounded(self):
        lines = ['first pair, part one', 'first pair, part two']
        question = {'meeting': 'sprint', 'language': 'English', 'ask': 'when', 'facts': [['thursday']],
                    'numeric': False, 'unanswerable': False}
        verdict = ask.grade(question, lines, reply('Thursday.', [{'quote': 'we close on Thursday', 'chunk': 0}]), 2)
        self.assertEqual(verdict, 'ungrounded')

    def test_asr_spacing_noise_does_not_make_real_speech_unsupported(self):
        thai = 'ใช่ แบ่ง แบ่ง แบ่งเป็นสองอันซึ่่ง ซึ่่งมัน มันเดินขนานกันไปได้ ครับ'
        noisy = 'ใช่ แบ่ง แบ่ง แบ่งเป็นสองอันซึ่่งซึ่่งมัน มัน เดิน ขนานกันไปได้ ครับ'
        self.assertEqual(ask.speech(thai), ask.speech(noisy))

    def test_thai_answers_are_graded_without_word_boundaries(self):
        question = [item for item in QUESTIONS if item['ask'].startswith('กำหนดส่ง')][0]
        lines = MEETINGS['yutthana'][0]
        verdict = self.grade(question, reply('กำหนดส่งคือวันที่ 12 ธันวาคมนี้',
                                             [{'quote': 'กำหนดส่งงานคือวันที่ 12 ธันวาคม นี้เท่านั้น เลื่อนไม่ได้แล้ว',
                                               'chunk': 0}]), lines)
        self.assertEqual(verdict, 'correct')


    def test_the_app_and_the_harness_fold_text_the_same_way(self):
        """The app and this harness must agree on what counts as the same words.

        The app decides, at the moment an operator reads an answer, whether a quote is verbatim
        evidence. This harness decides, after the fact, whether the same quote was grounded. If the two
        folds differ, a meeting in Greek or Cyrillic reads as evidence in the app and as invention
        here. So the app's own rule is run over the same strings and compared, rather than this file
        re-implementing it and agreeing with itself.
        """
        binary = root / 'Meet Recorder.app/Contents/MacOS/MeetRecorder'
        if not binary.exists():
            self.skipTest('no built binary, run zsh build.sh first')
        for text in ['งบประมาณ 18000 บาท', 'The budget is 18,000 baht.', 'café 18,000',
                     'Nid (Platform)', 'Αθήνα 25', 'Москва 1 000 000', 'ตัดรอบวันศุกร์ 3pm',
                     'Aa Bb 09 00 !!??', '']:
            with self.subTest(text=text[:24]):
                shown = subprocess.run([str(binary), '--speech-fold', text], capture_output=True,
                                       text=True, timeout=25)
                self.assertEqual(shown.returncode, 0, shown.stderr)
                self.assertEqual(shown.stdout.strip(), ask.speech(text),
                                 'the app and the harness disagree about what counts as the same words')


class ScoreSheet(unittest.TestCase):
    def rows(self):
        return [{'ask': 'a', 'meeting': 'vendor', 'language': 'English', 'facts': [], 'numeric': True,
                 'unanswerable': False, 'verdict': 'correct'},
                {'ask': 'b', 'meeting': 'vendor', 'language': 'Thai', 'facts': [], 'numeric': False,
                 'unanswerable': True, 'verdict': 'invented'},
                {'ask': 'c', 'meeting': 'sprint', 'language': 'English', 'facts': [], 'numeric': False,
                 'unanswerable': False, 'verdict': 'ungrounded'}]

    def sheet(self):
        budget = ask.RequestBudget(30, 'question set')
        return ask.score_sheet(self.rows(), budget, 'gateway', 'unit-model')

    def test_a_partial_run_is_never_a_score(self):
        sheet = self.sheet()                      # three rows against a set of 27 questions
        self.assertFalse(sheet['complete'], 'a partial run would have been written as the score')
        self.assertEqual(sheet['questionsAsked'], len(QUESTIONS))

    def test_an_unanswered_question_is_counted_separately(self):
        rows = self.rows() + [{'ask': 'z', 'meeting': 'vendor', 'language': 'English', 'facts': [],
                               'numeric': False, 'unanswerable': False, 'verdict': 'unreachable'}]
        sheet = ask.score_sheet(rows, ask.RequestBudget(5, 'set'), 'gateway', 'unit-model')
        self.assertEqual(sheet['counts']['unreachable'], 1)
        self.assertFalse(sheet['complete'])

    def test_accuracy_and_invention_counts_are_what_the_predicate_reads(self):
        sheet = self.sheet()
        self.assertEqual(sheet['accuracy'], round(1 / 3, 4))
        self.assertEqual(sheet['unanswerableInvented'], 1)
        self.assertEqual(sheet['counts']['ungrounded'], 1)

    def test_the_sheet_names_the_granularity_a_citation_can_honestly_claim(self):
        sheet = self.sheet()
        self.assertIn('180', sheet['citationGranularity']['gateway'])
        self.assertIn('transcript.json', sheet['citationGranularity']['localWhisper'])

    def test_no_meeting_words_ever_reach_the_committed_sheet(self):
        sheet = json.dumps(self.sheet())
        for _key, (lines, _language) in MEETINGS.items():
            for line in lines:
                self.assertNotIn(line, sheet, 'a fixture sentence leaked into the score sheet')
        for item in QUESTIONS:
            self.assertNotIn(item['ask'], sheet, 'questions are fixture content too')


if __name__ == '__main__':
    unittest.main()
