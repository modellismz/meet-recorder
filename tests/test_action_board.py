"""The action board, driven through the app's own binary.

The board's rules live in Swift (Board.swift) because that is what renders them, so these cases run
the shipped command the app would run — `--action-board <store>` — against fixture stores built here.
That keeps one set of rules instead of a Python look-alike that could pass while the app is wrong.

The binary is what needs the app to have been built, and a skipped case proves nothing, so
scripts/verify-goal.py refuses to call P13 green when every case skipped.
"""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1]
BIN = root / 'Meet Recorder.app' / 'Contents' / 'MacOS' / 'MeetRecorder'
REFERENCE_DATE = 978_307_200


def reference(unix):
    return float(unix - REFERENCE_DATE)


@unittest.skipUnless(BIN.exists(), 'the app binary is not built; CI typechecks without building')
class ActionBoard(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix='board-test-'))
        self.store = self.dir / 'Notes'
        self.store.mkdir()

    def meeting(self, title, actions=None, damaged=False, minutes=True, updated=reference(1_767_000_000),
                minutes_written=1_767_000_000, owner=''):
        note_id = f'note-{title}'
        note = {'id': note_id, 'title': title, 'body': '', 'created': reference(1_767_000_000), 'updated': updated}
        if minutes:
            folder = self.dir / f'Minutes-{title}'
            folder.mkdir(parents=True, exist_ok=True)
            (folder / 'MoM.txt').write_text('# Minutes\n\nAction: buy milk, in prose only, not structured.\n')
            note['sourceText'] = str(folder / 'MoM.txt')
            file = folder / 'MoM.json'
            if damaged:
                file.write_text('{ this is not json')
            elif actions is not None:
                file.write_text(json.dumps({'actions': actions}))
            import os
            os.utime(file, (minutes_written,) * 2)
        (self.store / f'{note_id}.json').write_text(json.dumps(note))
        return note_id

    @staticmethod
    def action(owner, deliverable, status='agreed', target=None):
        return {'owner': owner, 'deliverable': deliverable, 'target': target, 'status': status, 'evidence': 'said so'}

    def board(self):
        result = subprocess.run([str(BIN), '--action-board', str(self.store)], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr[-300:])
        return json.loads(result.stdout)

    def owners(self):
        return [group['owner'] for group in self.board()['groups']]

    def test_actions_come_from_the_structured_file_and_not_the_prose(self):
        self.meeting('Pilot', actions=[self.action('Nid', 'Send the pilot plan')])
        board = self.board()
        self.assertEqual(board['actions'], 1)
        deliverables = [item['deliverable'] for group in board['groups'] for item in group['items']]
        self.assertEqual(deliverables, ['Send the pilot plan'],
                         'the board parsed an action back out of the minutes text')

    def test_owners_are_grouped_with_the_unnamed_pile_last(self):
        self.meeting('A', actions=[self.action('Nid', 'One'), self.action('Ann', 'Two'), self.action(None, 'Three')])
        self.assertEqual(self.owners(), ['Ann', 'Nid', 'Unassigned'])

    def test_an_empty_owner_string_is_unassigned_too(self):
        self.meeting('B', actions=[self.action('   ', 'Four')])
        self.assertEqual(self.owners(), ['Unassigned'])

    def test_a_damaged_minutes_file_is_counted_and_its_meeting_skipped(self):
        self.meeting('Good', actions=[self.action('Nid', 'Five')])
        self.meeting('Broken', damaged=True)
        board = self.board()
        self.assertEqual(board['skipped'], ['Broken'], 'a damaged file vanished without a trace')
        self.assertEqual(board['actions'], 1)

    def test_a_meeting_edited_after_its_minutes_is_marked_possibly_stale(self):
        self.meeting('Fresh', actions=[self.action('Nid', 'Six')], updated=reference(1_766_999_000),
                     minutes_written=1_766_999_000)
        self.meeting('Edited', actions=[self.action('Nid', 'Seven')], updated=reference(1_767_500_000),
                     minutes_written=1_767_000_000)
        flags = {item['meeting']: item['possiblyStale'] for g in self.board()['groups'] for item in g['items']}
        self.assertEqual(flags, {'Edited': True, 'Fresh': False})

    def test_a_note_without_minutes_contributes_nothing_and_no_complaint(self):
        self.meeting('Bare', minutes=False)
        board = self.board()
        self.assertEqual(board['actions'], 0)
        self.assertEqual(board['skipped'], [])

    def test_an_action_without_a_deliverable_is_not_shown(self):
        self.meeting('C', actions=[self.action('Nid', ''), self.action('Nid', 'Eight')])
        self.assertEqual(self.board()['actions'], 1)

    def test_minutes_written_after_the_last_edit_are_not_stale(self):
        self.meeting('Regenerated', actions=[self.action('Nid', 'Nine')], updated=reference(1_767_000_000),
                     minutes_written=1_768_000_000)
        flags = [item['possiblyStale'] for g in self.board()['groups'] for item in g['items']]
        self.assertEqual(flags, [False])

    def test_the_status_the_schema_offers_survives_to_the_row(self):
        self.meeting('D', actions=[self.action('Nid', 'Ten', status='confirm', target='Friday')])
        item = self.board()['groups'][0]['items'][0]
        self.assertEqual(item['status'], 'confirm')
        self.assertEqual(item['target'], 'Friday')


if __name__ == '__main__':
    unittest.main()
