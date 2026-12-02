"""The migration that gives each recording one record, tested on throwaway stores.

Nothing here touches the real note store. Every case builds its own store of Swift-shaped JSON
(dates as seconds since 2001-01-01, because that is what JSONEncoder writes) and a real audio file
so the length probe is real.
"""
import calendar
import importlib.util
import io
import os
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
import wave
import zipfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))

spec = importlib.util.spec_from_file_location('backfill', root / 'scripts' / 'backfill-note-shape.py')
backfill = importlib.util.module_from_spec(spec)
spec.loader.exec_module(backfill)

REFERENCE = 978_307_200


def reference(seconds_since_epoch):
    return float(seconds_since_epoch - REFERENCE)


def write_note(store, note_id, **fields):
    note = {'id': note_id, 'title': 'Meeting', 'body': '', 'created': reference(1_767_000_000),
            'updated': reference(1_767_000_000)}
    note.update(fields)
    (store / f'{note_id}.json').write_text(json.dumps(note, ensure_ascii=False))
    return note


def audio_file(folder, seconds=2.0, name='meeting.m4a'):
    """A real audio file, so the length probe reads a real duration instead of a stub."""
    path = folder / name
    with wave.open(str(path), 'wb') as handle:
        handle.setnchannels(1)
        handle.setsampwidth(2)
        handle.setframerate(8000)
        handle.writeframes(b'\0\0' * int(8000 * seconds))
    return path


def minutes_folder(base, title, index):
    """One Minutes version, with the later version carrying the later date."""
    folder = base / 'Minutes' / f'v{index}'
    folder.mkdir(parents=True, exist_ok=True)
    text = folder / 'MoM.txt'
    text.write_text(title)
    os.utime(text, (1_767_000_000 + index * 3600,) * 2)
    return text


class StoreCase(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix='backfill-test-'))
        self.store = self.dir / 'Notes'
        self.store.mkdir()
        self.recordings = self.dir / 'Recordings'
        self.recordings.mkdir()
        self.app_running = backfill.app_running
        backfill.app_running = lambda: []
        self.stdout = []

    def tearDown(self):
        backfill.app_running = self.app_running
        shutil.rmtree(self.dir, ignore_errors=True)

    def run_main(self, *extra):
        # The report is meant for a terminal; capture it so the suite stays readable.
        from contextlib import redirect_stdout
        buffer = io.StringIO()
        with redirect_stdout(buffer):
            code = backfill.main(['--store', str(self.store), *extra])
        self.stdout.append(buffer.getvalue())
        return code

    def notes(self):
        return {path.stem: json.loads(path.read_text()) for path in sorted(self.store.glob('*.json'))}


class ShapeOnOneRecording(StoreCase):
    def setUp(self):
        super().setUp()
        meeting = self.recordings / 'Meeting-2026-01-02T03-04-05Z-AAAA'
        meeting.mkdir()
        self.audio = audio_file(meeting)
        self.first = minutes_folder(meeting, 'first pass minutes', 1)
        self.second = minutes_folder(meeting, 'second pass minutes', 2)
        # The oldest record holds the operator's own typing.
        write_note(self.store, 'older', audio=str(self.audio), sourceText=str(self.first),
                   mom='first pass minutes', body='Handwritten follow-up that matters, well over twenty characters.')
        write_note(self.store, 'newer', audio=str(self.audio), sourceText=str(self.second),
                   mom='second pass minutes', transcriptFile=str(self.second))

    def test_a_dry_run_writes_nothing(self):
        before = {path.name: (path.stat().st_mtime_ns, path.read_text()) for path in self.store.iterdir()}
        self.assertEqual(self.run_main('--json'), 0)
        after = {path.name: (path.stat().st_mtime_ns, path.read_text()) for path in self.store.iterdir()}
        self.assertEqual(before, after, 'a dry run must not touch the store')

    def test_the_app_being_open_refuses_the_run(self):
        backfill.app_running = lambda: ['4242']
        before = sorted(path.name for path in self.store.iterdir())
        self.assertEqual(self.run_main('--apply'), 3, 'migration ran while the app was open')
        self.assertEqual(sorted(path.name for path in self.store.iterdir()), before)

    def test_one_recording_keeps_one_record(self):
        self.assertEqual(self.run_main('--apply'), 0)
        notes = self.notes()
        self.assertEqual(list(notes), ['older'], 'the record holding handwriting should have survived')
        self.assertEqual((self.store / 'Removed-3.3').is_dir(), True)
        self.assertEqual([path.name for path in (self.store / 'Removed-3.3').glob('*.json')], ['newer.json'],
                         'the merged record should still be readable, just out of the app’s way')

    def test_the_newest_minutes_win_on_the_surviving_record(self):
        self.assertEqual(self.run_main('--apply'), 0)
        self.assertIn('second pass minutes', self.notes()['older']['mom'])
        self.assertEqual(self.notes()['older']['sourceText'], str(self.second))

    def test_the_handwriting_survives_the_merge(self):
        before = sum(len(note.get('body') or '') for note in self.notes().values())
        self.assertEqual(self.run_main('--apply'), 0)
        after = sum(len(note.get('body') or '') for note in self.notes().values())
        self.assertEqual(after, before, 'merging lost typed characters')

    def test_length_and_start_are_recorded_once_in_the_units_the_app_reads(self):
        self.assertEqual(self.run_main('--apply'), 0)
        note = self.notes()['older']
        self.assertAlmostEqual(note['audioDuration'], 2.0, places=1)
        self.assertAlmostEqual(note['audioStart'] + REFERENCE,
                               calendar.timegm((2026, 1, 2, 3, 4, 5)), delta=2,
                               msg='audioStart must be seconds since 2001-01-01 or the app reads 1970')

    def test_the_store_is_archived_with_a_checksum_before_anything_moves(self):
        self.assertEqual(self.run_main('--apply'), 0)
        bundles = list(self.dir.glob('Notes-archive-*.zip'))
        self.assertEqual(len(bundles), 1)
        digest = bundles[0].with_suffix('.zip.sha256').read_text().split()[0]
        import hashlib
        self.assertEqual(digest, hashlib.sha256(bundles[0].read_bytes()).hexdigest())
        with zipfile.ZipFile(bundles[0]) as bundle:
            self.assertEqual(sorted(bundle.namelist()), ['newer.json', 'older.json'])

    def test_running_it_again_changes_nothing(self):
        self.assertEqual(self.run_main('--apply'), 0)
        first = {path.name: path.read_text() for path in self.store.glob('*.json')}
        self.assertEqual(self.run_main('--apply'), 0)
        second = {path.name: path.read_text() for path in self.store.glob('*.json')}
        self.assertEqual(first.keys(), second.keys())
        for name in first:
            self.assertEqual(json.loads(first[name])['id'], json.loads(second[name])['id'])

    def test_a_failed_after_check_restores_the_store(self):
        real = backfill.verify
        backfill.verify = lambda *args, **kwargs: 'simulated damage'
        try:
            self.assertEqual(self.run_main('--apply'), 1)
        finally:
            backfill.verify = real
        self.assertEqual(sorted(path.name for path in self.store.glob('*.json')), ['newer.json', 'older.json'],
                         'the rollback did not bring both records back')
        self.assertFalse((self.store / 'Removed-3.3').exists())


class ConflictingHandwriting(StoreCase):
    def setUp(self):
        super().setUp()
        meeting = self.recordings / 'Meeting-2026-01-03T03-04-05Z-BBBB'
        meeting.mkdir()
        audio = audio_file(meeting)
        first = minutes_folder(meeting, 'first', 1)
        second = minutes_folder(meeting, 'second', 2)
        write_note(self.store, 'writer-one', audio=str(audio), sourceText=str(first),
                   body='Twenty characters of typing, mine.')
        write_note(self.store, 'writer-two', audio=str(audio), sourceText=str(second),
                   body='Another twenty characters of typing, also mine.')

    def test_two_records_with_typing_in_them_are_left_for_a_human(self):
        self.assertEqual(self.run_main('--apply'), 0)
        self.assertEqual(sorted(self.notes()), ['writer-one', 'writer-two'],
                         'the migration chose which handwriting to keep on its own')

    def test_the_conflict_is_reported(self):
        self.assertEqual(self.run_main('--json'), 0)
        self.assertEqual(json.loads(self.stdout[-1])['conflicts'][0]['ids'], ['writer-one', 'writer-two'])


class NoteShapeContract(StoreCase):
    """Whatever this script writes, the app has to be able to read back.

    The field list is taken from the Swift source rather than repeated here, so the two cannot drift
    apart quietly, and dates are checked in the units JSONEncoder actually uses.
    """
    struct = (root / 'Notes.swift').read_text()

    def declared(self):
        """The fields the Swift struct declares, and which of them are optional."""
        import re
        block = re.search(r'struct MeetingNote: Codable \{(.*?)\n\}', self.struct, re.S).group(1)
        block = re.sub(r'//[^\n]*', '', block)
        return {name: bool(optional) for name, _type, optional in re.findall(r'var (\w+): (\w+)(\??)', block)}

    def test_every_written_field_is_one_the_app_declares(self):
        meeting = self.recordings / 'Meeting-2026-01-04T05-06-07Z-DDDD'
        meeting.mkdir()
        audio = audio_file(meeting)
        text = minutes_folder(meeting, 'minutes', 1)
        write_note(self.store, 'solo', audio=str(audio), sourceText=str(text), mom='minutes', body='')
        self.assertEqual(self.run_main('--apply'), 0)
        fields = self.declared()
        self.assertIn('audioDuration', fields, 'the app does not declare the field this script writes')
        self.assertIn('audioStart', fields, 'the app does not declare the field this script writes')
        required = {name for name, optional in fields.items() if not optional}
        self.assertEqual(required, {'id', 'title', 'body', 'created', 'updated'},
                         'the required shape changed, so old stores need a migration')
        for path in self.store.glob('*.json'):
            note = json.loads(path.read_text())
            self.assertLessEqual(set(note), set(fields), f'{path.name} writes fields the app never declared')
            self.assertLessEqual(required, set(note), f'{path.name} is missing required fields')
            for field in ('created', 'updated'):
                self.assertIsInstance(note[field], float)
            self.assertIsInstance(note['audioDuration'], float)
            self.assertGreater(note['audioStart'], 0, 'a negative start would read as 1969')
            self.assertLess(note['audioStart'], 2_000_000_000, 'audioStart looks like unix seconds, not Reference Date seconds')


class MeetingsWithoutAudio(StoreCase):
    def test_notes_without_a_recording_are_never_grouped(self):
        write_note(self.store, 'plain-one', title='Idea')
        write_note(self.store, 'plain-two', title='Another idea')
        self.assertEqual(self.run_main('--apply'), 0)
        self.assertEqual(sorted(self.notes()), ['plain-one', 'plain-two'])


class DurationProbe(StoreCase):
    def test_the_probe_reads_a_real_length_and_a_meeting_folder_start(self):
        meeting = self.recordings / 'Meeting-2026-02-03T04-05-06Z-CCCC'
        meeting.mkdir()
        audio = audio_file(meeting, seconds=3.0)
        self.assertAlmostEqual(backfill.duration(audio), 3.0, delta=0.4)
        self.assertEqual(backfill.recording_start(meeting), calendar.timegm((2026, 2, 3, 4, 5, 6)))

    def test_a_missing_file_probes_to_none_instead_of_guessing(self):
        self.assertIsNone(backfill.duration(self.dir / 'absent.m4a'))
        self.assertIsNone(backfill.recording_start(self.dir / 'absent.m4a'))


if __name__ == '__main__':
    unittest.main()
