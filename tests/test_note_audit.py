"""The read-only census, tested against a fixture store.

The fixture mirrors the shape the real store produces, one live note carrying attached minutes plus
an imported twin for the same recording, because that is the case a migration must not get wrong.
"""
import hashlib
import io
import json
import sys
from contextlib import redirect_stdout
import tempfile
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'scripts'))
import importlib
audit = importlib.import_module('audit-notes')


def note(id, audio=None, source=None, body='', attendees='', transcript=None, transcript_file=None,
         live=0, updated='2026-12-01T00:00:00Z'):
    data = {'id': id, 'title': f'meeting {id}', 'body': body, 'created': updated, 'updated': updated}
    if audio:
        data['audio'] = audio
    if source:
        data['sourceText'] = source
    if attendees:
        data['attendees'] = attendees
    if transcript is not None:
        data['transcript'] = transcript
    if transcript_file:
        data['transcriptFile'] = transcript_file
    if live:
        data['liveEntries'] = [{'seconds': i, 'speaker': 'Model', 'original': 'captions here'} for i in range(live)]
    return data


class StoreFixture(unittest.TestCase):
    def setUp(self):
        self.store = Path(tempfile.mkdtemp())
        self.written = []

    def write(self, *notes):
        for data in notes:
            path = self.store / f'{data["id"]}.json'
            path.write_text(json.dumps(data))
            self.written.append(path)

    def census(self):
        return audit.census(self.store)

    def json_output(self, verbose=False):
        buffer = io.StringIO()
        argv = ['audit-notes.py', '--store', str(self.store), '--json'] + (['--verbose'] if verbose else [])
        with redirect_stdout(buffer):
            code = audit.main(argv)
        return code, json.loads(buffer.getvalue())


class CensusCases(StoreFixture):
    def test_an_empty_store_reports_zeros(self):
        summary = self.census()
        self.assertEqual(summary['notes'], 0)
        self.assertEqual(summary['liveDuplicateGroups'], 0)

    def test_a_missing_store_is_an_error_not_a_crash(self):
        self.assertEqual(audit.main(['audit-notes.py', '--store', str(self.store / 'absent')]), 2)

    def test_two_records_on_one_recording_with_one_minutes_file_is_a_true_duplicate(self):
        minutes = '/tmp/Meeting-A/Minutes/one/MoM.txt'
        self.write(note('live', audio='/tmp/Meeting-A/meeting.m4a', source=minutes, updated='2026-12-01T00:00:00Z'),
                   note('twin', audio='/tmp/Meeting-A/meeting.m4a', source=minutes, updated='2026-12-01T01:00:00Z'))
        summary = self.census()
        self.assertEqual(summary['notes'], 2)
        self.assertEqual(summary['renderedRows'], 1)
        self.assertEqual(summary['liveDuplicateGroups'], 1)

    def test_a_regenerated_minutes_file_is_a_group_but_not_a_duplicate(self):
        audio = '/tmp/Meeting-B/meeting.m4a'
        self.write(note('first', audio=audio, source='/tmp/Meeting-B/Minutes/one/MoM.txt'),
                   note('second', audio=audio, source='/tmp/Meeting-B/Minutes/two/MoM.txt'))
        summary = self.census()
        self.assertEqual(summary['recordingsWithMoreThanOneRecord'], 1)
        self.assertEqual(summary['liveDuplicateGroups'], 0,
                         'two generations of minutes are one meeting, not a duplicate import')

    def test_records_without_audio_each_keep_their_own_row(self):
        self.write(note('hand1'), note('hand2'), note('rec', audio='/tmp/Meeting-C/meeting.m4a'))
        self.assertEqual(self.census()['renderedRows'], 3)

    def test_handwriting_counts_past_the_noise_threshold(self):
        self.write(note('short', body='ping'),
                   note('long', body='decided to ship the ask panel behind a flag next week'),
                   note('att', attendees='Model, P.Bank'),
                   note('live', live=4))
        self.assertEqual(self.census()['recordsWithHandwriting'], 3)

    def test_a_migration_that_keeps_the_newest_record_would_lose_the_handwriting(self):
        minutes = '/tmp/Meeting-D/Minutes/one/MoM.txt'
        audio = '/tmp/Meeting-D/meeting.m4a'
        self.write(note('typed', audio=audio, source=minutes,
                        body='I wrote the follow up dates here myself', updated='2026-11-30T00:00:00Z'),
                   note('imported', audio=audio, source=minutes, updated='2026-12-01T00:00:00Z'))
        summary = self.census()
        self.assertEqual(summary['duplicateGroupsAtRiskOfLosingHandwriting'], 1)
        risk = summary['handwritingAtRisk'][0]
        self.assertEqual(risk['loses'], 'typed', 'the newest record is the empty import, so that is the one to keep')
        self.assertEqual(risk['keep'], 'imported')

    def test_file_backed_records_without_an_inline_copy_are_listed(self):
        self.write(note('fileonly', transcript_file='/tmp/Meeting-E/Minutes/.transcripts/x/transcript.txt'),
                   note('inline', transcript='text held in the record'))
        self.assertEqual(self.census()['fileBackedRecordsWithoutInlineTranscript'], 1)

    def test_an_unreadable_record_is_counted_and_does_not_stop_the_census(self):
        (self.store / 'broken.json').write_text('{not json')
        self.write(note('fine'))
        summary = self.census()
        self.assertEqual(summary['unreadableFiles'], 1)
        self.assertEqual(summary['notes'], 1)


class SafetyCases(StoreFixture):
    def test_the_census_writes_nothing(self):
        self.write(note('a', audio='/tmp/Meeting-F/meeting.m4a'),
                   note('b', audio='/tmp/Meeting-F/meeting.m4a'))
        before = {p.name: (p.stat().st_mtime_ns, hashlib.sha256(p.read_bytes()).hexdigest()) for p in self.store.iterdir()}
        self.census()
        with redirect_stdout(io.StringIO()):
            audit.main(['audit-notes.py', '--store', str(self.store)])
        after = {p.name: (p.stat().st_mtime_ns, hashlib.sha256(p.read_bytes()).hexdigest()) for p in self.store.iterdir()}
        self.assertEqual(before, after)

    def test_machine_output_leaves_meeting_paths_and_note_ids_out_by_default(self):
        self.write(note('a', audio='/tmp/Meeting-G/meeting.m4a', source='/tmp/Meeting-G/Minutes/one/MoM.txt'),
                   note('b', audio='/tmp/Meeting-G/meeting.m4a', source='/tmp/Meeting-G/Minutes/one/MoM.txt'))
        code, payload = self.json_output()
        self.assertEqual(code, 0)
        self.assertEqual(payload['liveDuplicateGroups'], 1)
        blob = json.dumps(payload)
        self.assertNotIn('Meeting-G', blob, 'the default json is safe to commit, so it must not name a meeting')
        self.assertNotIn('"a"', blob)
        self.assertIn('duplicateGroupIds', self.json_output(verbose=True)[1])


if __name__ == '__main__':
    unittest.main()
