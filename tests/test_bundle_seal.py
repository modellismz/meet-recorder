"""The pipeline child must not write into the signed bundle.

The app signs the bundle in build.sh and ships mom_pipeline.py and remote_api.py inside
Contents/Resources, which is where the pipeline imports remote_api from. Python writes a
__pycache__ directory next to an imported module, so an unguarded child unseals the bundle the
first time a user generates minutes, and codesign then reports a sealed resource is missing or
invalid. The guard is PYTHONDONTWRITEBYTECODE in the child environment built in App.swift.
"""
import os, shutil, subprocess, sys, tempfile, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = ROOT / 'Meet Recorder.app/Contents/Resources'


def import_module_from(directory, env):
    return subprocess.run([sys.executable, '-c', 'import remote_api'], cwd=directory,
                          capture_output=True, text=True, env=env, timeout=60)


GUARDED = dict(os.environ, PYTHONDONTWRITEBYTECODE='1')
UNGUARDED = {k: v for k, v in os.environ.items() if k != 'PYTHONDONTWRITEBYTECODE'}


class BundleSeal(unittest.TestCase):
    def setUp(self):
        if not (RESOURCES / 'remote_api.py').is_file():
            self.skipTest('no built bundle, run zsh build.sh first')
        self.pycache = RESOURCES / '__pycache__'

    def tearDown(self):
        # Defensive only: no test here is allowed to leave byte code in the sealed tree.
        shutil.rmtree(self.pycache, ignore_errors=True)

    def test_the_guarded_child_leaves_the_signed_bundle_alone(self):
        result = import_module_from(RESOURCES, GUARDED)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.pycache.exists(),
                         'the guarded child wrote byte code inside the signed bundle')

    def test_without_the_guard_python_really_does_write_next_to_the_module(self):
        """The guard has to be shown to earn its place, but not by breaking the bundle under test.

        Running the unguarded import inside Contents/Resources would itself unseal the app that every
        other check depends on, and any crash between writing and tearing down would leave it that
        way. So the same module is imported from a copy of the same directory layout: if Python ever
        stops writing byte code beside a module, this fails and the guard's rationale is re-examined.
        """
        with tempfile.TemporaryDirectory() as raw:
            copy = Path(raw) / 'Contents' / 'Resources'
            copy.mkdir(parents=True)
            shutil.copy2(RESOURCES / 'remote_api.py', copy / 'remote_api.py')
            result = import_module_from(copy, UNGUARDED)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue((copy / '__pycache__').exists(),
                            'nothing wrote byte code, so this test no longer proves the guard earns its place')
        self.assertFalse(self.pycache.exists(),
                         'the control case wrote into the signed bundle it is meant to protect')


class SourceGuard(unittest.TestCase):
    def test_the_app_sets_the_guard_for_every_pipeline_child(self):
        swift = (ROOT / 'App.swift').read_text()
        children = swift.split('= Process()')[1:]
        self.assertTrue(children, 'App.swift starts no child, so this test no longer guards anything')
        for child in children:
            setup = child[:child.index('.run()')]
            self.assertIn('"PYTHONDONTWRITEBYTECODE": "1"', setup,
                          'a pipeline child no longer keeps Python out of the sealed bundle')

    def test_the_build_strips_byte_code_before_signing(self):
        build = (ROOT / 'build.sh').read_text()
        seal = build.index('codesign --force')
        self.assertIn('__pycache__', build[:seal],
                      'build.sh no longer clears byte code from the bundle before the seal')


if __name__ == '__main__':
    unittest.main()
