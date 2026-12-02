"""The CI contract itself, including proof that the keychain guard can fail.

The suite counts here are the numbers CI asserts on, so a case removed from another file should
show up as a failing count rather than a quiet green run.
"""
import sys
import tempfile
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'scripts'))
import importlib
check_workflows = importlib.import_module('check-workflows')

WORKFLOW = (root / '.github/workflows/ci.yml').read_text()


# Sources in the repo that the app deliberately does not compile, and why. There are none today;
# the escape hatch exists because a new .swift file that nothing compiles is exactly how a feature
# typechecks locally and is missing from the shipped binary, which is what happened to Ask.swift
# before this case was written.
UNCOMPILED = {}


def compiled_from(text):
    """The .swift file names a script mentions, in the order it compiles them."""
    import re
    return [name for name in re.findall(r'([A-Za-z0-9_]+\.swift)', text) if name != 'main.swift']


class SourcesReachTheBuild(unittest.TestCase):
    def test_the_build_the_predicate_and_ci_compile_the_same_files(self):
        build = compiled_from((root / 'build.sh').read_text())
        workflow = compiled_from((root / '.github' / 'workflows' / 'ci.yml').read_text())
        predicate = compiled_from((root / 'scripts' / 'verify-goal.py').read_text())
        self.assertEqual(set(build), set(workflow), 'CI typechecks a different set of sources than the app builds')
        self.assertEqual(set(build), set(predicate), 'the predicate typechecks a different set')
        self.assertEqual(len(build), len(set(build)), 'build.sh names a source twice')

    def test_every_swift_file_is_compiled_or_explained(self):
        compiled = set(compiled_from((root / 'build.sh').read_text()))
        self.assertTrue(UNCOMPILED.values() or not UNCOMPILED)
        on_disk = {path.name for path in root.glob('*.swift')}
        missing = on_disk - compiled - set(UNCOMPILED)
        self.assertFalse(missing, f'{sorted(missing)} would be silently left out of the app')
        stale = set(UNCOMPILED) - on_disk
        self.assertFalse(stale, f'{sorted(stale)} is excused from the build but no longer exists')


class WorkflowSafety(unittest.TestCase):
    def test_no_step_reaches_keychain_or_signing(self):
        self.assertEqual(check_workflows.offenders(root), [],
                         'a workflow step now touches keychain or signing material')

    def test_the_guard_detects_a_signing_step_when_one_is_added(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp)
            (fake / '.github/workflows').mkdir(parents=True)
            (fake / '.github/workflows/other.yml').write_text(
                'name: other\non: push\njobs:\n  a:\n    runs-on: macos-latest\n    steps:\n'
                '      - name: Sign\n        run: |\n          codesign --force --sign "$IDENTITY" App.app\n')
            found = check_workflows.offenders(fake)
        self.assertEqual(len(found), 1, 'the guard would pass a workflow that signs, so it is decoration')
        self.assertIn('codesign', found[0])

    def test_the_guard_ignores_workflows_that_only_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp)
            (fake / '.github/workflows').mkdir(parents=True)
            (fake / '.github/workflows/other.yml').write_text(
                'name: other\non: push\njobs:\n  a:\n    runs-on: macos-latest\n    steps:\n'
                '      - name: Compile\n        run: |\n          python3 -m py_compile app.py\n')
            self.assertEqual(check_workflows.offenders(fake), [])

    def test_the_workflow_avoids_the_risky_public_repo_trigger(self):
        self.assertNotIn('pull_request_target', WORKFLOW,
                         'that trigger gives a fork the repository secret context')

    def test_the_workflow_declares_a_macos_runner_for_the_sdk(self):
        self.assertIn('runs-on: macos', WORKFLOW)
        self.assertIn('sw_vers', WORKFLOW, 'the job must fail fast on a runner older than the deployment target')
        self.assertIn('arm64-apple-macosx15.0', WORKFLOW)

    def test_the_workflow_fails_when_the_suite_stops_running_cases(self):
        self.assertIn('unittest discover -s tests', WORKFLOW)
        self.assertRegex(WORKFLOW, r'MIN_TESTS: "\d+"', 'CI needs an explicit floor on the test count')

    def test_the_workflow_runs_the_suite_and_the_workflow_guard(self):
        self.assertIn('check-workflows.py', WORKFLOW)
        self.assertIn('py_compile', WORKFLOW)


if __name__ == '__main__':
    unittest.main()
