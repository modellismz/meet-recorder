"""CI must never reach the keychain or sign anything.

The signing identity is a login keychain item on the developer's Mac, so a workflow that calls
codesign, spctl, security find-generic-password or build.sh either fails on a runner with no
keychain or, worse, reaches for a secret. This guard is a repo script rather than inline workflow
YAML so it can be unit tested, and so it never scans itself.
"""
import re
import sys
from pathlib import Path

FORBIDDEN = re.compile(r'\b(security\s+(?:find|add)-generic-password|security\s+unlock|codesign|spctl|build\.sh|\.p12|import-certificate)\b')
STEP = re.compile(r'^      - (?:name: .*)?$', re.M)


def run_blocks(workflow: Path):
    """Yield (step_name, script) for every run: | block in a workflow file."""
    text = workflow.read_text()
    positions = [(m.start(), m.group(0).strip()) for m in STEP.finditer(text)]
    for index, (start, header) in enumerate(positions):
        end = positions[index + 1][0] if index + 1 < len(positions) else len(text)
        chunk = text[start:end]
        if 'run: |' not in chunk:
            continue
        name = header.replace('- name:', '').strip() or f'step {index + 1} of {workflow.name}'
        yield name, chunk.split('run: |', 1)[1]


def offenders(root: Path):
    found = []
    for workflow in sorted((root / '.github/workflows').glob('*.yml')):
        for name, script in run_blocks(workflow):
            for match in FORBIDDEN.finditer(script):
                found.append(f'{workflow.name} :: {name} :: {match.group(0)}')
    return found


def main(argv):
    root = Path(argv[1]) if len(argv) > 1 else Path(__file__).resolve().parents[1]
    found = offenders(root)
    if found:
        print('CI must not touch keychain or signing, the identity lives in a login keychain:')
        print('\n'.join(f'  {line}' for line in found))
        return 1
    print('no keychain or signing call in any workflow step')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
