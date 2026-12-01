"""Read-only census of the meeting note store.

Why this exists. importMinutes in Notes.swift keys an import on a hash of the minutes file path and
never looks at sourceText, so minutes the app attached to a live note are imported a second time by
the launch-time history scan. The list hides the twin by deduping on the audio path, which is why
this reads as cosmetic rather than as the store slowly filling with duplicates. Any migration that
collapses those records has to know which of them hold the operator's own handwriting before it
runs, not after.

This script never writes and has no flag that writes, so it is safe to run with the app open.
"""
import argparse
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

DEFAULT_STORE = Path.home() / 'Library/Application Support/Meet Recorder/Notes'
HANDWRITING_MIN_BODY = 20
# Paths and note ids identify real meetings, so they stay out of --json unless asked for.
PRIVATE_FIELDS = ('store', 'duplicateGroupIds', 'handwritingAtRisk')


def load(store: Path):
    notes, unreadable = [], []
    for path in sorted(store.glob('*.json')):
        try:
            data = json.loads(path.read_text())
        except (json.JSONDecodeError, OSError) as error:
            unreadable.append(f'{path.name}: {type(error).__name__}')
            continue
        if isinstance(data, dict) and 'id' in data:
            data['_file'] = path.name
            notes.append(data)
    return notes, unreadable


def handwriting_length(note):
    body = note.get('body') or ''
    attendees = note.get('attendees') or ''
    entries = note.get('liveEntries') or []
    body_score = len(body) if len(body) > HANDWRITING_MIN_BODY else 0
    return body_score + len(attendees) + sum(len((e or {}).get('original') or '') for e in entries)


def census(store: Path):
    notes, unreadable = load(store)
    rows = {note.get('audio') or note['id'] for note in notes}
    by_audio, by_source = {}, {}
    for note in notes:
        if note.get('audio'):
            by_audio.setdefault(note['audio'], []).append(note)
        if note.get('sourceText'):
            by_source.setdefault(note['sourceText'], []).append(note)

    groups = {key: sorted(group, key=lambda n: n.get('updated') or '', reverse=True)
              for key, group in by_audio.items() if len(group) > 1}
    true_duplicates = {key: group for key, group in groups.items()
                       if len({n.get('sourceText') for n in group}) < len(group)}
    at_risk = {}
    for key, group in groups.items():
        newest_hands = handwriting_length(group[0])
        older_hands = max((handwriting_length(n) for n in group[1:]), default=0)
        if older_hands > newest_hands:
            at_risk[key] = {'keep': group[0]['id'], 'keepHandwritingChars': newest_hands,
                            'loses': group[1:][0]['id'], 'losesHandwritingChars': older_hands}
    file_backed_only = [n['id'] for n in notes
                        if n.get('transcriptFile') and not (n.get('transcript') or '').strip()]

    return {
        'store': str(store),
        'generatedAt': datetime.now(timezone.utc).isoformat(timespec='seconds'),
        'notes': len(notes),
        'renderedRows': len(rows),
        'recordingsWithMoreThanOneRecord': len(groups),
        'recordsInsideThoseGroups': sum(len(g) for g in groups.values()),
        'groupsSharingOneMinutesFile': sum(1 for g in groups.values()
                                           if len({n.get('sourceText') for n in g}) < len(g)),
        'liveDuplicateGroups': len(true_duplicates),
        'recordsWithHandwriting': sum(1 for n in notes if handwriting_length(n)),
        'duplicateGroupsAtRiskOfLosingHandwriting': len(at_risk),
        'fileBackedRecordsWithoutInlineTranscript': len(file_backed_only),
        'unreadableFiles': len(unreadable),
        'duplicateGroupIds': {key: [n['id'] for n in group] for key, group in true_duplicates.items()},
        'handwritingAtRisk': list(at_risk.values()),
    }


def report(summary, verbose=False):
    lines = [
        f'store            {summary["store"]}',
        f'note records     {summary["notes"]}   renders as {summary["renderedRows"]} rows',
        f'recordings held by more than one record   {summary["recordingsWithMoreThanOneRecord"]}'
        f' ({summary["recordsInsideThoseGroups"]} records)',
        f'true duplicates, same recording and same minutes file   {summary["liveDuplicateGroups"]}',
        f'records carrying handwriting   {summary["recordsWithHandwriting"]}',
        f'duplicate groups where keeping the newest record would lose handwriting'
        f'   {summary["duplicateGroupsAtRiskOfLosingHandwriting"]}',
        f'file-backed records with no inline transcript, not searchable until opened'
        f'   {summary["fileBackedRecordsWithoutInlineTranscript"]}',
        f'unreadable files {summary["unreadableFiles"]}',
    ]
    if verbose:
        for key, ids in summary['duplicateGroupIds'].items():
            lines.append(f'  duplicate group {Path(key).parent.name}: ' + ', '.join(i[:8] for i in ids))
    return '\n'.join(lines)


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--store', type=Path, default=DEFAULT_STORE)
    parser.add_argument('--json', action='store_true', help='machine readable output for scripts/verify-goal.py')
    parser.add_argument('--verbose', action='store_true',
                        help='include the note ids and meeting paths of each duplicate group, which is personal data')
    args = parser.parse_args(argv[1:])
    if not args.store.is_dir():
        print(f'no note store at {args.store}', file=sys.stderr)
        return 2
    summary = census(args.store)
    if args.json:
        keep = {key: value for key, value in summary.items()
                if args.verbose or (not isinstance(value, (dict, list)) and key not in PRIVATE_FIELDS)}
        print(json.dumps(keep, indent=2, ensure_ascii=False))
    else:
        print(report(summary, verbose=args.verbose))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
