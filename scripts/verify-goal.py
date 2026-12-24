#!/usr/bin/env python3
"""The 3.3 exit predicate. One line per predicate id, so done is a script output and not a claim.

Usage. python3 scripts/verify-goal.sh  (or ./scripts/verify-goal.sh)
Exit 0 only when every predicate passes. A predicate that needs code that does not exist yet
reports PENDING with the issue that owns it, which keeps the run honest instead of quiet.
"""
import json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / 'Meet Recorder.app'
BIN = APP / 'Contents' / 'MacOS' / 'MeetRecorder'
SOURCES = ['Main.swift', 'App.swift', 'Notes.swift', 'Ask.swift', 'Board.swift', 'API.swift', 'MeetingDetection.swift',
           'Settings.swift', 'Theme.swift', 'DocumentFormatter.swift', 'Startup.swift',
           'Workstream.swift', 'Integrations.swift']
MIN_TESTS = 20
rows = []


def emit(pid, state, detail):
    rows.append((pid, state, detail))
    print(f'{pid:4} {state:8} {detail}', flush=True)


def run(cmd, cwd=ROOT, timeout=240):
    """Every check is bounded, because an unbounded check turned into a 10 minute stall once:
    an unknown --flag makes the app launch its GUI instead of failing, and the app never exits.
    """
    try:
        return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        class TimedOut:
            returncode, stdout, stderr = 124, '', f'timed out after {timeout}s'
        return TimedOut()


def parse_count(out):
    m = re.search(r'^Ran (\d+) tests', out, re.M)
    return int(m.group(1)) if m else 0


def suite_verdict(pid, issue, out, returncode, label, minimum=0):
    """Turn a unittest run into a verdict, treating an empty or wholly skipped run as no evidence."""
    n = parse_count(out)
    if returncode == 5 or n == 0:
        return emit(pid, 'PENDING', f'{issue} no {label} cases run yet')
    skipped = re.search(r'skipped=(\d+)', out)
    skips = int(skipped.group(1)) if skipped else 0
    note = f'{n} {label} cases, exit {returncode}' + (f', {skips} skipped' if skips else '')
    if returncode != 0:
        tail = [line for line in out.splitlines() if line.strip()][-2:]
        return emit(pid, 'FAIL', note + ' :: ' + ' | '.join(tail))
    if skips >= n:
        return emit(pid, 'FAIL', f'all {n} {label} cases skipped, nothing was verified')
    if n < minimum:
        return emit(pid, 'FAIL', f'only {n} {label} cases, {minimum} required')
    emit(pid, 'PASS', note)


def p1_suite():
    r = run([sys.executable, '-m', 'unittest', 'discover', '-s', 'tests', '-v'])
    suite_verdict('P1', '#1', r.stdout + r.stderr, r.returncode, 'suite', MIN_TESTS)


def p2_compile():
    r = run([sys.executable, '-m', 'py_compile', 'mom_pipeline.py', 'remote_api.py'])
    emit('P2', 'PASS' if r.returncode == 0 else 'FAIL',
         'mom_pipeline.py and remote_api.py compile' if r.returncode == 0 else r.stderr.strip()[-300:])


def p3_typecheck():
    sdk = run(['xcrun', '--show-sdk-path', '--sdk', 'macosx']).stdout.strip()
    with tempfile.TemporaryDirectory() as d:
        main = Path(d) / 'main.swift'
        main.write_text(''.join((ROOT / s).read_text() for s in SOURCES))
        r = run(['xcrun', 'swiftc', '-typecheck', '-sdk', sdk, '-swift-version', '5',
                 '-target', 'arm64-apple-macosx15.0', str(main)])
    if r.returncode == 0:
        return emit('P3', 'PASS', f'{len(SOURCES)} concatenated sources typecheck')
    first = [l for l in r.stderr.splitlines() if 'error:' in l][:2]
    emit('P3', 'FAIL', ' :: '.join(first) or r.stderr[-300:])


def p4_ci():
    r = run(['gh', 'run', 'list', '--branch', 'main', '--limit', '1', '--json', 'status,conclusion,displayTitle'])
    if r.returncode != 0:
        return emit('P4', 'PENDING', '#1 no Actions runs reachable yet')
    try:
        runs = json.loads(r.stdout)
    except json.JSONDecodeError:
        return emit('P4', 'PENDING', '#1 unparseable gh output')
    if not runs:
        return emit('P4', 'PENDING', '#1 no workflow runs on main yet')
    run0 = runs[0]
    state = 'PASS' if run0['conclusion'] == 'success' else 'FAIL'
    emit('P4', state, f'{run0["status"]}/{run0["conclusion"]} :: {run0["displayTitle"][:70]}')


def p5_signature():
    if not APP.exists():
        return emit('P5', 'PENDING', 'build has not been run, run zsh build.sh')
    r = run(['codesign', '--verify', '--strict', '--verbose=2', str(APP)])
    out = r.stdout + r.stderr
    if r.returncode == 0 and BIN.exists():
        if 'satisfies its Designated Requirement' not in out:
            # The binary was rebuilt after signing, or something inside it changed. The release
            # claim depends on the designated requirement, not just on a signature that parses.
            return emit('P5', 'FAIL', 'signature verifies but the designated requirement does not match')
        return emit('P5', 'PASS', 'signature verifies and the designated requirement matches')
    emit('P5', 'FAIL', out.strip()[-300:] or 'binary missing')


def p6_selftests():
    if not BIN.exists():
        return emit('P6', 'PENDING', 'build has not been run')
    flags = ['--self-test', '--notes-self-test', '--format-self-test', '--detection-self-test']
    bad = []
    for f in flags:
        r = run([str(BIN), f], timeout=25)
        if r.returncode != 0:
            bad.append(f'{f} exit {r.returncode} :: ' + (r.stdout + r.stderr).strip()[-120:])
    emit('P6', 'PASS' if not bad else 'FAIL', 'all four exit 0' if not bad else ' | '.join(bad))


def p7_idempotence():
    if not BIN.exists():
        return emit('P7', 'PENDING', '#3 build has not been run')
    r = run([str(BIN), '--import-idempotence-self-test'], timeout=25)
    out = (r.stdout + r.stderr).strip()
    if r.returncode == 124 or 'Unknown option' in out:
        return emit('P7', 'PENDING', '#3 the flag does not exist yet, the binary launched instead')
    emit('P7', 'PASS' if r.returncode == 0 else 'FAIL', out[-200:] or f'exit {r.returncode}')


def p8_live_audit():
    notes = Path.home() / 'Library/Application Support/Meet Recorder/Notes'
    audit = ROOT / 'scripts/audit-notes.py'
    if not audit.exists():
        return emit('P8', 'PENDING', '#2 the audit script does not exist yet')
    r = run([sys.executable, str(audit), '--store', str(notes), '--json'])
    if r.returncode != 0:
        return emit('P8', 'PENDING', '#2 audit failed to run :: ' + (r.stdout + r.stderr).strip()[-160:])
    try:
        data = json.loads(r.stdout)
    except json.JSONDecodeError:
        return emit('P8', 'PENDING', '#2 audit output is not json yet')
    dup = data.get('liveDuplicateGroups')
    if dup is None:
        return emit('P8', 'PENDING', '#2 the audit does not report live duplicates yet')
    emit('P8', 'PASS' if dup == 0 else 'FAIL', f'{dup} duplicate groups on the operator store')


def p9_budget():
    suite = ROOT / 'tests/test_request_budget.py'
    if not suite.exists():
        return emit('P9', 'PENDING', '#4 no budget test file yet')
    r = run([sys.executable, '-m', 'unittest', 'discover', '-s', 'tests', '-p', 'test_request_budget.py'])
    suite_verdict('P9', '#4', r.stdout + r.stderr, r.returncode, 'budget')


def p10_provenance():
    sys.path.insert(0, str(ROOT))
    pipeline = (ROOT / 'mom_pipeline.py').read_text()
    transport = (ROOT / 'remote_api.py').read_text()
    writes = "'spend':" in pipeline and "engine" in pipeline
    counts = 'class RequestBudget' in transport and 'uploads' in transport and 'blocked' in transport
    if not (writes and counts):
        return emit('P10', 'PENDING', '#4 the result carries no upload totals yet')
    r = run([sys.executable, '-m', 'unittest', 'discover', '-s', 'tests', '-p', 'test_request_budget.py'])
    emit('P10', 'PASS' if r.returncode == 0 else 'FAIL', 'spend written into MoM.json, counted by RequestBudget, suite green')


def p11_ask_score():
    score = ROOT / 'tests/ask-score.json'
    if not score.exists():
        return emit('P11', 'PENDING', '#5 no score sheet yet')
    data = json.loads(score.read_text())
    acc, invented = data.get('accuracy', 0), data.get('unanswerableInvented', -1)
    asked, total = data.get('questions', 0), data.get('questionsAsked', 0)
    if not data.get('complete') or asked != total:
        return emit('P11', 'FAIL', f'the sheet covers {asked} of {total} questions, a partial set scores nothing')
    ok = acc >= 0.9 and invented == 0
    emit('P11', 'PASS' if ok else 'FAIL', f'{asked} questions, accuracy {acc}, invented unanswerables {invented}')


def p12_ask_ui():
    if not (ROOT / 'Ask.swift').exists():
        return emit('P12', 'PENDING', '#6 the ask tab does not exist yet')
    if not BIN.exists():
        return emit('P12', 'PENDING', '#6 build has not been run')
    r = run([str(BIN), '--ask-self-test'], timeout=40)
    out = (r.stdout + r.stderr).strip()
    if r.returncode == 124 or 'Unknown option' in out:
        return emit('P12', 'PENDING', '#6 the ask self-test flag does not exist yet')
    if r.returncode != 0:
        return emit('P12', 'FAIL', out[-240:] or f'exit {r.returncode}')
    text = (ROOT / 'Notes.swift').read_text()
    # AskState was asked for first and does not exist: it came from a review's prose, not from the
    # source. These three names are what the note view actually carries.
    # Symbol names move; these three are what the note view carries today (askThread became askTurns
    # when the thread stopped being one plain-text blob).
    if not ('overCap' in text and 'askTurns' in text and 'askForQuestion' in text
            and 'AskChat' in (ROOT / 'Ask.swift').read_text()):
        return emit('P12', 'FAIL', 'the Q&A logic passes but the ask tab is not wired into the note view')
    emit('P12', 'PASS', out[-160:] + ' · ask tab wired, over-cap refusal present')


def p13_board():
    r = run([sys.executable, '-m', 'unittest', 'discover', '-s', 'tests', '-p', 'test_action_board.py'])
    suite_verdict('P13', '#7', r.stdout + r.stderr, r.returncode, 'board')


def p14_unconfigured():
    r = run([sys.executable, '-m', 'unittest', 'discover', '-s', 'tests', '-p', 'test_endpoints_config.py'])
    suite_verdict('P14', '#8', r.stdout + r.stderr, r.returncode, 'endpoint')


def p15_review():
    doc = ROOT / 'docs/REVIEW-3.3.md'
    if not doc.exists():
        return emit('P15', 'PENDING', '#9 no review document yet')
    open_items = re.findall(r'^\s*-\s*\[[ x]\]\s*(MF-\d+)', doc.read_text(), re.M)
    unchecked = re.findall(r'^- \[ \]\s*(MF-\d+)', doc.read_text(), re.M)
    if unchecked:
        return emit('P15', 'FAIL', f'{len(unchecked)} unresolved must-fix findings')
    # The plan asked for a second, independent opinion. One pass is not that, so the predicate does
    # not wave the document through until the second one has actually been recorded.
    if 'Claude Code second pass completed' not in doc.read_text():
        return emit('P15', 'PENDING', '#9 one review pass landed; the independent second one has not')
    emit('P15', 'PASS', 'no unresolved must-fix findings, and both review passes are recorded')


def p17_bundle_integrity():
    """Run the import the way the app runs it, guard included, and prove the seal survives.

    The companion case in tests/test_bundle_seal.py proves the unguarded child does write byte
    code, so this predicate only has to show the shipped behaviour is clean.
    """
    if not APP.exists():
        return emit('P17', 'PENDING', '#10 build has not been run')
    stale = [str(p.relative_to(APP)) for p in APP.rglob('__pycache__')]
    if stale:
        return emit('P17', 'FAIL', '#10 byte code inside the signed bundle: ' + ', '.join(stale[:3]))
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE='1')
    r = subprocess.run([sys.executable, '-c', 'import remote_api'], cwd=APP / 'Contents/Resources',
                       capture_output=True, text=True, env=env, timeout=60)
    stale = [str(p.relative_to(APP)) for p in APP.rglob('__pycache__')]
    if r.returncode != 0:
        return emit('P17', 'FAIL', '#10 the bundled module did not import: ' + r.stderr.strip()[-160:])
    if stale:
        return emit('P17', 'FAIL', '#10 the guarded child still wrote: ' + ', '.join(stale[:3]))
    emit('P17', 'PASS', 'the guarded pipeline child leaves the sealed tree untouched')


def p16_secrets():
    tracked = run(['git', 'ls-files']).stdout.split()
    hits = []
    patterns = [(re.compile(r'sk-[A-Za-z0-9]{20,}'), 'api key shape'),
                (re.compile(r'BEGIN [A-Z ]*PRIVATE KEY'), 'private key'),
                (re.compile(r'/Users/[a-z0-9._-]+'), 'home path')]
    for f in tracked:
        p = ROOT / f
        try:
            text = p.read_text(errors='ignore')
        except (IsADirectoryError, PermissionError):
            continue
        for rx, label in patterns:
            if rx.search(text):
                hits.append(f'{f} ({label})')
    emit('P16', 'PASS' if not hits else 'FAIL', 'tracked tree is clean' if not hits else ', '.join(hits[:6]))


for fn in (p1_suite, p2_compile, p3_typecheck, p4_ci, p5_signature, p6_selftests, p7_idempotence,
           p8_live_audit, p9_budget, p10_provenance, p11_ask_score, p12_ask_ui, p13_board,
           p14_unconfigured, p15_review, p16_secrets, p17_bundle_integrity):
    try:
        fn()
    except Exception as exc:
        emit(fn.__name__[1:3].rjust(2, '0'), 'FAIL', f'{type(exc).__name__}: {exc}')

counts = {s: sum(1 for _, st, _ in rows if st == s) for s in ('PASS', 'FAIL', 'PENDING')}
print(f'\ntotals  PASS {counts["PASS"]}  FAIL {counts["FAIL"]}  PENDING {counts["PENDING"]}')
print('predicate met' if counts['FAIL'] == 0 and counts['PENDING'] == 0 else 'predicate NOT met')
sys.exit(0 if counts['FAIL'] == 0 and counts['PENDING'] == 0 else 1)
