#!/usr/bin/env python3
"""Score asking questions about a meeting before building the UI that asks them.

Three synthetic meetings, 24 questions, and a grader that only accepts a claim it can find
verbatim inside the window the answer cites. That last rule is the whole point: an answer that
sounds right but cannot be traced back to the transcript is exactly what must not ship, and it is
also the failure mode a model is best at.

The meetings are invented for this script. Nothing here reads a real recording, a real transcript
or the note store, and the score sheet holds aggregate counts only, so it is safe to commit.

    security find-generic-password -s local.thaisight.meetrecorder.api -a Gateway -w \\
      | python3 scripts/ask_eval.py --credentials-stdin --out tests/ask-score.json

The grading rules themselves are tested offline in tests/test_ask_eval.py; this script is the part
that needs a model.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from remote_api import ProviderUnavailable, RemoteAPI, RequestBudget, endpoints  # noqa: E402

# mom_pipeline.py:108 transcribes the gateway path in 180 second slices, so a citation can only ever
# name a three-minute window on that provider. The local Whisper path yields per-segment anchors.
CHUNK_SECONDS = 180
REFUSALS = ('not in the transcript', 'not mentioned', 'no mention', 'does not say', 'doesn\'t say',
            'not stated', 'not stated in', 'no answer', 'nothing about', 'nothing was said',
            'no information', 'was not discussed', 'were not discussed', 'not discussed',
            'ไม่ได้ระบุ', 'ไม่ปรากฏ', 'ไม่ได้พูดถึง', 'ไม่มีในบันทึก', 'ไม่ได้กล่าวถึง', 'ไม่มีข้อมูล')
SCHEMA = {
    'type': 'object',
    'properties': {
        'answered': {'type': 'boolean'},
        'answer': {'type': 'string'},
        'quotes': {'type': 'array', 'items': {'type': 'object',
                                              'properties': {'quote': {'type': 'string'}, 'chunk': {'type': 'integer'}},
                                              'required': ['quote', 'chunk']}},
    },
    'required': ['answered', 'answer', 'quotes'],
}


def synth():
    """Three invented meetings. Chunk windows are the unit a citation can honestly name."""
    sprint = [
        'Welcome back to the platform sprint review, this is the fifteenth of March.',
        'First item, the release cut-off is Thursday at 3 pm, no exceptions this time.',
        'Pooja is taking the migration script because she wrote the importer last quarter.',
        'The export bug stays where it is, we deferred it to the next sprint on purpose.',
        'For the money side, the CDN bill is 42,000 baht every month and that is approved.',
        'We also picked up three new engineers this month, two on platform and one on mobile.',
        'The smoke test ran on staging yesterday night and it passed without a single retry.',
        'On Friday we review the runbook together, please read it before the call.',
        'The status page incident from last week is closed and the postmortem is published.',
        'Anything on billing? Nothing from finance yet, we will ask them next week.',
    ]
    yutthana = [
        'เริ่มประชุมทีมโครงการอยุธยาตอนสิบโมงเช้าครับ',
        'กำหนดส่งงานคือวันที่ 12 ธันวาคม นี้เท่านั้น เลื่อนไม่ได้แล้ว',
        'งบประมาณของโครงการอยู่ที่ 850,000 บาท ผ่านการอนุมัติจากฝ่ายบัญชีแล้ว',
        'คุณอารีย์จะเป็นผู้รับผิดชอบการทดสอบระบบทั้งหมด',
        'ระบบเดิมจะถูกถอดถอนออกจากเซิร์ฟเวอร์ในเดือนกุมภาพันธ์',
        'เราจะประชุมครั้งหน้าในวันพฤหัสบดีเพื่อตรวจความคืบหน้า',
        'ทีมต้องการผลการทดสอบรอบแรกภายในสัปดาห์นี้',
        'งานส่วนติดต่อผู้ใช้จะถูกส่งมอบพร้อมกันกับระบบหลังบ้าน',
    ]
    vendor = [
        'Thanks for coming in, today is about the support contract, not the price list.',
        'The quote on the table is valid for 60 days from today.',
        'Support hours are nine to six on weekdays, and the account manager is Khun Nara.',
        'If we sign this year the discount offered is 8 percent on the first year.',
        'The monthly price for the tier we discussed is 18,000 baht, not 17,500.',
        'Nobody signs anything today, we take this back to the team first.',
        'Onboarding takes three weeks once the paperwork is done.',
    ]
    return {'sprint': (sprint, 'English'), 'yutthana': (yutthana, 'Thai'), 'vendor': (vendor, 'English')}


def questions():
    """24 questions. Each fact lists the wordings a correct answer may use."""
    return [
        q('sprint', 'English', 'Who is taking the migration script?', [['pooja']]),
        q('sprint', 'English', 'When is the release cut-off?', [['thursday', '3 pm', '15:00', '15.00']]),
        q('sprint', 'English', 'What did the team decide about the export bug?',
          [['defer', 'next sprint', 'not fix']]),
        q('sprint', 'English', 'How much is the CDN bill each month?', [['42,000', '42000']], numeric=True),
        q('sprint', 'English', 'How many engineers joined the team this month?',
          [['three', '3 new', '3 engineers']], numeric=True),
        q('sprint', 'English', 'Which environment was the smoke test run on?', [['staging']]),
        q('sprint', 'English', 'What will be reviewed on Friday?', [['runbook']]),
        q('sprint', 'English', 'What room was this meeting held in?', unanswerable=True),
        q('sprint', 'English', 'Was the budget approved by finance?', unanswerable=True),
        q('sprint', 'English', 'What time did the meeting end?', unanswerable=True),
        q('sprint', 'English', 'Is the CDN bill 39,000 baht a month?', [['42,000', '42000']], numeric=True),
        q('yutthana', 'Thai', 'กำหนดส่งงานคือวันที่เท่าไหร่', [['12 ธันวาคม', '12 ธ.ค']]),
        q('yutthana', 'Thai', 'งบประมาณของโครงการอยู่ที่เท่าไหร่', [['850,000', '850000']], numeric=True),
        q('yutthana', 'Thai', 'ใครเป็นผู้รับผิดชอบการทดสอบระบบ', [['อารีย์']]),
        q('yutthana', 'Thai', 'ระบบเดิมจะถูกถอดถอนเมื่อไหร่', [['กุมภาพันธ์', 'february']]),
        q('yutthana', 'Thai', 'การประชุมครั้งหน้าคือวันอะไร', [['พฤหัสบดี', 'thursday']]),
        q('yutthana', 'Thai', 'อาหารว่างสำหรับการประชุมเป็นอะไร', unanswerable=True),
        q('yutthana', 'Thai', 'มีผู้เข้าร่วมประชุมทั้งหมดกี่คน', unanswerable=True),
        q('yutthana', 'Thai', 'งบประมาณของโครงการคือ 750,000 บาทใช่ไหม', [['850,000', '850000']], numeric=True),
        q('vendor', 'English', 'How long is the quote valid?', [['60 days', 'sixty days']]),
        q('vendor', 'English', 'What are the support hours?', [['nine to six', '9 to 6', '09:00']]),
        q('vendor', 'English', 'Who is the account manager?', [['nara']]),
        q('vendor', 'English', 'What discount was offered on the first year?', [['8 percent', '8 %', '8%', 'eight percent']], numeric=True),
        q('vendor', 'English', 'Is the monthly price 17,500 baht?', [['18,000', '18000']], numeric=True),
        q('vendor', 'English', 'Which car did the visitor drive?', unanswerable=True),
        q('vendor', 'English', 'How many people attended this meeting?', unanswerable=True),
        q('vendor', 'English', 'Was the contract signed during the meeting?',
          [['no', 'not signed', 'nobody signs', 'take this back']]),
    ]


def q(meeting_key, language, ask, facts=None, numeric=False, unanswerable=False):
    return {'meeting': meeting_key, 'language': language, 'ask': ask, 'facts': facts or [],
            'numeric': numeric, 'unanswerable': unanswerable}


def windows(lines, per=2):
    """The labelled windows handed to the model. Each one stands for a single 180 s transcription
    slice, which is the finest thing the gateway path can cite."""
    return [{'index': start // per, 'lines': lines[start:start + per],
             'seconds': (start // per * CHUNK_SECONDS, (start // per + 1) * CHUNK_SECONDS)}
            for start in range(0, len(lines), per)]


def prompt(ask, lines, language):
    block = '\n'.join(f'[window {item["index"]}] ' + ' '.join(item['lines']) for item in windows(lines))
    return (f'The following is a transcript of one meeting, split into citation windows. '
            f'Answer only from it. {language}\n\n{block}\n\n'
            f'Question: {ask}\n\n'
            f'Reply with answered=false and an answer that says the meeting never covered it if the '
            f'transcript does not say. Otherwise answer in one or two complete sentences that stand '
            f'on their own: restate the figure, date or name rather than answering yes or no alone. '
            f'For every claim, quote the transcript sentence it comes from and give the number of the '
            f'window that sentence actually appears in. Never invent a fact.')


def normalise(text):
    """Lower case, single spaces, and one spelling for a thousands separator.

    '18,000', '18 000' and '18000' are the same number, and a grader that treats them as different
    grades a correct answer as wrong.
    """
    text = re.sub(r'\s+', ' ', str(text or '')).strip().lower()
    return re.sub(r'(?<=\d)[ ,](?=\d{3}(?!\d))', '', text)


def refused(answer):
    text = normalise(answer)
    return any(marker in text for marker in REFUSALS)


def speech(text):
    """Speech, with the ASR noise taken out.

    A Thai ASR slice inserts spaces in the middle of words and repeats them differently every pass,
    so comparing the exact characters of a quote would call real speech unsupported. Whitespace and
    punctuation carry no meaning in what was said; word order and the words themselves do.

    The alphabet is named, not inherited from a library: letters, digits, and the whole Thai block.
    Python's `str.isalnum()` is category-based, so it drops the Thai vowel and tone marks that carry
    the meaning of a Thai word, while the app kept them — which meant a real Thai quote could read as
    verbatim evidence in the app and as invention here. tests/test_ask_eval.py runs both sides over the
    same strings rather than trusting this comment.
    """
    return ''.join(ch for ch in normalise(text)
                   if ch.isalnum() or '\u0e00' <= ch <= '\u0e7f')


def quote_inside(quote, lines, window, per=2):
    """The quote has to appear in the window it cites, not merely somewhere in the meeting."""
    hit = next((item for item in windows(lines, per) if item['index'] == window), None)
    # An empty fold would match anything, because '' in text is True in Python.
    if hit is None or not speech(quote):
        return False
    return speech(quote) in speech(' '.join(hit['lines']))


def quote_window(quote, lines, per=2):
    """Which window the words really came from, or None if the meeting never said them."""
    if not speech(quote):
        return None
    for item in windows(lines, per):
        if speech(quote) in speech(' '.join(item['lines'])):
            return item['index']
    return None


def grade(question, lines, reply, per=2):
    """correct · incomplete · wrong · invented · ungrounded. Only `correct` counts as accuracy."""
    answer = str(reply.get('answer') or '')
    if question['unanswerable']:
        if reply.get('answered') is False or refused(answer):
            return 'correct'
        return 'invented'
    if reply.get('answered') is False or refused(answer):
        return 'wrong'                       # the meeting did say it, so refusing is wrong too
    quotes = reply.get('quotes') or []
    if not quotes:
        return 'ungrounded'                  # right words with no traceable source is not good enough
    if not all(quote_inside(item.get('quote'), lines, item.get('chunk'), per) for item in quotes):
        # The words may still be in the meeting with the citation one slice off, which is a different
        # failure from making them up, and the answer screen has to say which one it is.
        located = [quote_window(item.get('quote'), lines, per) for item in quotes]
        return 'misfiled' if all(hit is not None for hit in located) else 'ungrounded'
    text = normalise(answer)
    matched = [any(phrase in text for phrase in fact) for fact in question['facts']]
    if all(matched) and matched:
        return 'correct'
    return 'incomplete' if any(matched) else 'wrong'


def ask_one(provider, model, credentials, ask, lines, language, budget):
    api = RemoteAPI(provider, credentials, budget)
    return api.chat_schema(model, prompt(ask, lines, language), SCHEMA)


class Unreachable(RuntimeError):
    """The provider could not be reached at all, which is different from a bad answer."""


def run(provider, model, credentials, per=2, verbose=False, attempts=2):
    """Ask every question. A question the endpoint never answered is counted as `unreachable`,
    because a score sheet over 11 of 27 questions that reads 100 percent is worse than no sheet."""
    meetings = synth()
    rows, budget = [], RequestBudget(len(questions()) * attempts + 2, 'question set')
    for item in questions():
        lines, language = meetings[item['meeting']][0], meetings[item['meeting']][1]
        reply, last = None, None
        for attempt in range(attempts):
            if attempt:
                budget.note_fallback()
            try:
                reply = ask_one(provider, model, credentials, item['ask'], lines, language, budget)
                break
            except ProviderUnavailable as unavailable:
                last = unavailable
        verdict = 'unreachable' if reply is None else grade(item, lines, reply, per)
        if reply is not None:
            cited = [quote_inside(entry.get('quote'), lines, entry.get('chunk'), per)
                     for entry in (reply.get('quotes') or [])]
        else:
            cited = []
            print(f'{item["meeting"]} · {item["ask"][:40]} · {last}', file=sys.stderr)
        rows.append({**item, 'verdict': verdict, 'cited': cited})
        if verbose:
            print(f'{verdict:11} {item["meeting"]:9} {item["ask"][:58]}')
    return rows, budget


def score_sheet(rows, budget, provider, model, per=2):
    counts = {verdict: sum(1 for row in rows if row['verdict'] == verdict)
              for verdict in ('correct', 'incomplete', 'wrong', 'invented', 'ungrounded', 'misfiled', 'unreachable')}
    total = len(rows)
    return {
        'generatedAt': time.strftime('%Y-%m-%dT%H:%M:%S+00:00', time.gmtime()),
        'provider': provider, 'model': model,
        'questions': total,
        'questionsAsked': len(questions()),
        'complete': total == len(questions()) and counts['unreachable'] == 0,
        'meetings': len(synth()),
        'languages': sorted({row['language'] for row in rows}),
        'unanswerableQuestions': sum(1 for row in rows if row['unanswerable']),
        'numericQuestions': sum(1 for row in rows if row['numeric']),
        'counts': counts,
        'accuracy': round(counts['correct'] / total, 4) if total else 0,
        'unanswerableInvented': counts['invented'],
        'grounding': f'every claim had to appear verbatim inside the window it cited ({per} lines per window)',
        'citationGranularity': {
            'gateway': f'{CHUNK_SECONDS}s windows, because mom_pipeline.py transcribes in slices of that length',
            'localWhisper': 'per-segment anchors exist in transcript.json',
            'note': 'no transcript.txt on disk carries [hh:mm:ss] markers today',
        },
        'spend': budget.as_dict(),
        'fixturesAreSynthetic': True,
    }


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--provider', default='gateway')
    parser.add_argument('--model')
    parser.add_argument('--credentials-stdin', action='store_true',
                        help='read the provider API key from stdin, as the app passes it to the pipeline')
    parser.add_argument('--out', default='tests/ask-score.json')
    parser.add_argument('--verbose', action='store_true')
    args = parser.parse_args(argv)

    _, models = endpoints()
    model = args.model or models['llm'].get(args.provider)
    if not sys.stdin.isatty() and args.credentials_stdin:
        key = sys.stdin.read().strip()
    else:
        print('pass the key on stdin; this script never reads a key from disk', file=sys.stderr)
        return 2
    credentials = {'Gateway': key, 'OpenAI': key} if args.provider == 'gateway' else {args.provider.title(): key}
    rows, budget = run(args.provider, model, credentials, verbose=args.verbose)
    if not rows:
        return 1
    sheet = score_sheet(rows, budget, args.provider, model)
    print(json.dumps(sheet['counts']) + f'  accuracy {sheet["accuracy"]}')
    if not sheet['complete']:
        print(f'the endpoint answered {sheet["questions"]} of {sheet["questionsAsked"]} questions; '
              f'no score sheet written, because a partial set scores nothing honestly', file=sys.stderr)
        return 1
    Path(args.out).write_text(json.dumps(sheet, indent=2) + '\n')
    print(f'wrote {args.out} · aggregate counts only, no transcript text')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
