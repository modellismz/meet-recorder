#!/usr/bin/env python3
"""One meeting per recording, with the operator's own handwriting kept.

Regenerating minutes used to create a second record for the same meeting, so 45 records render as
28 rows and 15 recordings are held by more than one record. The app now imports one meeting per
recording; this brings the existing store to that shape.

It merges rather than deletes:

* the record that carries handwriting survives, because retyping a meeting is the one loss the
  operator cannot recover;
* the newest Minutes version wins, so the surviving record shows the latest answer;
* the others move to Notes/Removed-3.3/ inside the store, where the app cannot see them but the
  operator can still open them;
* Notes/ is archived with a checksum before anything moves, and the archive is restored if any
  after-the-fact check fails, including any drop in handwritten characters;
* it refuses to run while the app is open, because the app rewrites records on every edit.

Dry run unless --apply. Paths and note ids stay out of --json unless --verbose is asked for.

    python3 scripts/backfill-note-shape.py            # read-only, shows the plan
    python3 scripts/backfill-note-shape.py --apply    # the operator's decision
"""
import argparse
import hashlib
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import time
import zipfile
from pathlib import Path

# JSONEncoder() with default settings writes Date as seconds since 2001-01-01, so a number written
# here has to use the same reference or the app will read the meeting as 1970.
REFERENCE_DATE = 978_307_200
MEETING_FOLDER = re.compile(r'Meeting-(\d{4})-(\d{2})-(\d{2})T(\d{2})-(\d{2})-(\d{2})Z')
BINARY = 'MeetRecorder'
REMOVED = 'Removed-3.3'
PRIVATE_FIELDS = ('store', 'kept', 'merged', 'survivorOf')


def audit():
    """The census module, so "handwriting" means the same thing in both scripts."""
    path = Path(__file__).with_name('audit-notes.py')
    spec = importlib.util.spec_from_file_location('audit_notes', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def app_running():
    """PIDs of the running app, matched on the executable name.

    Matching the bundle name as well was tried and dropped: the bundle is `Meet Recorder.app`, with
    a space, so a pattern built from the executable name never matched it, and a looser match would
    fire on any command line that happens to contain the word.
    """
    return subprocess.run(['pgrep', '-x', BINARY], capture_output=True, text=True).stdout.split()


def to_reference(seconds):
    return round(float(seconds) - REFERENCE_DATE, 6)


def reference_now():
    return to_reference(time.time())


def recording_start(audio: Path):
    """When the meeting began. Meet names the recording folder with its UTC start, so the whole path
    is searched, exactly as the app's own row date does. Anything else falls back to the file's own
    modification date, which is when the recording finished."""
    match = MEETING_FOLDER.search(str(audio))
    if match:
        year, month, day, hour, minute, second = (int(part) for part in match.groups())
        import calendar
        return calendar.timegm((year, month, day, hour, minute, second, 0, 0, 0))
    try:
        return audio.stat().st_mtime
    except OSError:
        return None


def duration(audio: Path):
    """Length in seconds, from the tools macOS ships. None rather than a guess."""
    try:
        info = subprocess.run(['afinfo', str(audio)], capture_output=True, text=True).stdout
        for line in info.splitlines():
            if 'estimated duration' in line:
                return float(line.split(':')[1].strip().split()[0])
    except (OSError, ValueError, IndexError):
        pass
    try:
        listed = subprocess.run(['mdls', '-name', 'kMDItemDurationSeconds', '-raw', str(audio)],
                                capture_output=True, text=True).stdout.strip()
        return float(listed) if listed and listed != '(null)' else None
    except ValueError:
        return None


def clean(note):
    """Drop the census's own bookkeeping key so it never lands in the note store."""
    return {key: value for key, value in note.items() if not key.startswith('_')}


def identity(note):
    audio = note.get('audio')
    if not audio:
        return None
    return os.path.realpath(os.path.expanduser(audio))


def shape(note, fill):
    """Add the meeting's own start and length when they are missing. Returns what was filled."""
    filled = []
    audio = note.get('audio')
    if not audio:
        return filled
    path = Path(os.path.expanduser(audio))
    if note.get('audioDuration') is None:
        seconds = fill('duration', path, duration)
        if seconds is not None:
            note['audioDuration'] = round(seconds, 3)
            filled.append('audioDuration')
    if note.get('audioStart') is None:
        started = fill('start', path, recording_start)
        if started is not None:
            note['audioStart'] = to_reference(started)
            filled.append('audioStart')
    return filled


def plan(store: Path):
    notes, unreadable = audit().load(store)
    hands = audit().handwriting_length
    groups, loose = {}, []
    for note in notes:
        key = identity(note)
        if key is None:
            loose.append(note)          # a note with no recording is its own meeting
            continue
        groups.setdefault(key, []).append(note)

    merges, conflicts = [], []
    for key, group in sorted(groups.items()):
        if len(group) == 1:
            continue
        writers = [note for note in group if hands(note) > 0]
        if len(writers) > 1:
            conflicts.append({'audio': key, 'ids': [note['id'] for note in writers],
                              'chars': [hands(note) for note in writers]})
            continue
        # Handwriting survives; otherwise the most recently touched record does.
        keep = writers[0] if writers else max(group, key=lambda note: note.get('updated') or 0)
        minutes = [note for note in group if note.get('sourceText')]
        newest = max(minutes, key=lambda note: _mtime(note.get('sourceText')), default=None)
        merges.append({'audio': key, 'kept': keep['id'],
                       'merged': [note['id'] for note in group if note['id'] != keep['id']],
                       'handwriting': hands(keep),
                       'minutesFrom': newest['id'] if newest is not None and newest['id'] != keep['id'] else None})
    singletons = [group[0] for group in groups.values() if len(group) == 1] + loose
    return notes, singletons, merges, conflicts, unreadable


def _mtime(path):
    if not path:
        return 0.0
    try:
        return Path(os.path.expanduser(path)).stat().st_mtime
    except OSError:
        return 0.0


def merge(keep, others, newest_minutes):
    """The survivor takes the latest minutes and anything it is missing. It never loses its own body."""
    changed = []
    if newest_minutes is not None and newest_minutes.get('sourceText') and \
            _mtime(newest_minutes['sourceText']) > _mtime(keep.get('sourceText')):
        for field in ('mom', 'sourceText', 'sourceHTML'):
            if newest_minutes.get(field) is not None:
                keep[field] = newest_minutes[field]
        changed.append('newer minutes')
    for other in others:
        for field in ('transcriptFile', 'translation', 'attendees'):
            if not keep.get(field) and other.get(field):
                keep[field] = other[field]
                changed.append(field)
        if not keep.get('body') and other.get('body'):
            keep['body'] = other['body']
            changed.append('body')
        keep['created'] = min(keep.get('created') or other.get('created') or 0, other.get('created') or 0) or keep.get('created')
        keep['updated'] = max(keep.get('updated') or 0, other.get('updated') or 0)
    return changed


def archive(store: Path, stamp):
    target = store.parent / f'Notes-archive-{stamp}.zip'
    with zipfile.ZipFile(target, 'w', zipfile.ZIP_DEFLATED) as bundle:
        for path in sorted(store.glob('*.json')):
            bundle.write(path, path.name)
    digest = hashlib.sha256(target.read_bytes()).hexdigest()
    target.with_suffix(target.suffix + '.sha256').write_text(f'{digest}  {target.name}\n')
    return target, digest


def restore(store: Path, bundle: Path):
    with zipfile.ZipFile(bundle) as archive_reader:
        archive_reader.extractall(store)
    shutil.rmtree(store / REMOVED, ignore_errors=True)


def verify(store: Path, expected_records, expected_handwriting, expected_groups=0):
    notes, unreadable = audit().load(store)
    hands = audit().handwriting_length
    if unreadable:
        return f'{len(unreadable)} record(s) became unreadable'
    if len(notes) != expected_records:
        return f'{len(notes)} records remain, expected {expected_records}'
    total = sum(hands(note) for note in notes)
    if total < expected_handwriting:
        return f'handwriting fell from {expected_handwriting} to {total} characters'
    seen = {}
    for note in notes:
        key = identity(note)
        if key:
            seen.setdefault(key, []).append(note['id'])
    groups = {key: ids for key, ids in seen.items() if len(ids) > 1}
    if len(groups) > expected_groups:
        return f'{len(groups)} recording(s) hold more than one record, expected {expected_groups} to remain'
    return None


def report(summary, verbose=False):
    lines = [
        f'records found             {summary["records"]}',
        f'recordings held by 2+     {summary["duplicateGroups"]}',
        f'groups to merge           {len(summary["merges"])}',
        f'records to move away      {summary["recordsToMove"]}',
        f'groups left alone         {len(summary["conflicts"])} (more than one holds handwriting)',
        f'handwriting characters    {summary["handwriting"]}',
        f'lengths to fill           {summary["durationsFilled"]}',
    ]
    if verbose:
        for merge_plan in summary['merges'][:40]:
            lines.append(f'  keep {merge_plan["kept"][:8]} ← {len(merge_plan["merged"])} record(s)'
                         f'{" · newer minutes from " + merge_plan["minutesFrom"][:8] if merge_plan["minutesFrom"] else ""}'
                         f' · {merge_plan["handwriting"]} handwritten chars')
    return lines


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--store', default=str(Path.home() / 'Library/Application Support/Meet Recorder/Notes'))
    parser.add_argument('--apply', action='store_true', help='move records; without this nothing is written')
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--verbose', action='store_true')
    args = parser.parse_args(argv)

    store = Path(args.store).expanduser()
    if not store.is_dir():
        print(f'note store not found: {store}', file=sys.stderr)
        return 2
    processes = app_running()
    if processes and not args.json:
        print('Meet Recorder is running (pid ' + ', '.join(processes) + '). Quit it before migrating the store; '
              'it rewrites records while it is open.', file=sys.stderr)
        return 3
    if processes:
        print(json.dumps({'refused': 'app is running', 'pids': processes}))
        return 3

    notes, singletons, merges, conflicts, unreadable = plan(store)
    hands = audit().handwriting_length
    by_id = {note['id']: note for note in notes}
    cache = {}

    def fill(kind, path, reader):        # one probe per recording and question, not one per record
        if (kind, path) not in cache:
            cache[(kind, path)] = reader(path)
        return cache[(kind, path)]

    # Dry run reports what the lengths would become without writing anything.
    probe = {note['id']: shape(dict(note), fill) for note in notes}
    summary = {
        'store': str(store), 'records': len(notes),
        'duplicateGroups': len(merges) + len(conflicts), 'merges': merges, 'conflicts': conflicts,
        'recordsToMove': sum(len(item['merged']) for item in merges),
        'handwriting': sum(hands(note) for note in notes),
        'durationsFilled': sum(1 for fields in probe.values() if 'audioDuration' in fields),
        'unreadable': len(unreadable), 'applied': False,
    }

    if not args.apply:
        if args.json:
            print(json.dumps({key: value for key, value in summary.items()
                              if not (key in PRIVATE_FIELDS and not args.verbose)}, indent=2))
        else:
            print('dry run · nothing was written · add --apply to migrate')
            for line in report(summary, args.verbose):
                print(line)
        return 0

    stamp = time.strftime('%Y-%m-%dT%H-%M-%SZ', time.gmtime())
    bundle, digest = archive(store, stamp)
    summary['archive'] = str(bundle)
    summary['archiveSha256'] = digest

    removed = store / REMOVED
    removed.mkdir(exist_ok=True)
    for item in merges:
        keep = by_id[item['kept']]
        others = [by_id[other] for other in item['merged']]
        newest = by_id[item['minutesFrom']] if item['minutesFrom'] else None
        merge(keep, others, newest)
        shape(keep, fill)
        # merge() already set `updated` to the newest value the group held. Bumping it to now
        # would tell the action board the app edited this meeting just now, which it did not,
        # and would mark every merged meeting 'possibly stale' forever.
        (store / (keep['id'] + '.json')).write_text(json.dumps(clean(keep), ensure_ascii=False))
        for other in others:
            source = store / (other['id'] + '.json')
            if source.exists():
                shutil.move(str(source), str(removed / source.name))
    for note in singletons:              # fill the length on every meeting, not only merged ones
        if shape(note, fill):
            (store / (note['id'] + '.json')).write_text(json.dumps(clean(note), ensure_ascii=False))

    failure = verify(store, len(notes) - summary['recordsToMove'], summary['handwriting'], len(conflicts))
    if failure:
        restore(store, bundle)
        summary['rolledBack'] = failure
        print(f'rolled back · {failure}\nthe store was restored from {bundle}', file=sys.stderr)
        return 1
    summary['applied'] = True
    if args.json:
        print(json.dumps({key: value for key, value in summary.items()
                          if not (key in PRIVATE_FIELDS and not args.verbose)}, indent=2))
    else:
        for line in report(summary, args.verbose):
            print(line)
        print(f'migrated · {summary["records"]} records to '
              f'{len(notes) - summary["recordsToMove"]} · archive {bundle.name} · sha256 {digest[:16]}…')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
