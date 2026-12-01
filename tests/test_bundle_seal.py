"""The pipeline child must not write into the signed bundle.

The app signs the bundle in build.sh and ships mom_pipeline.py and remote_api.py inside
Contents/Resources, which is where the pipeline imports remote_api from. Python writes a
__pycache__ directory next to an imported module, so an unguarded child unseals the bundle the
first time a user generates minutes, and codesign then reports a sealed resource is missing or
invalid. The guard is PYTHONDONTWRITEBYTECODE in the child environment built in App.swift.
"""
import os, shutil, subprocess, sys, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = ROOT / 'Meet Recorder.app/Contents/Resources'


def import_bundled_module(env):
    return subprocess.run([sys.executable, '-c', 'import remote_api'], cwd=RESOURCES,
                          capture_output=True, text=True, env=env, timeout=60)


class BundleSeal(unittest.TestCase):
    def setUp(self):
        if not (RESOURCES / 'remote_api.py').is_file():
            self.skipTest('no built bundle, run zsh build.sh first')
        self.pycache = RESOURCES / '__pycache__'

    def tearDown(self):
        shutil.rmtree(self.pycache, ignore_errors=True)

    def test_the_child_environment_keeps_the_bundle_sealed(self):
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE='1')
        result = import_bundled_module(env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.pycache.exists(),
                         'the guarded child wrote byte code inside the signed bundle')

    def test_without_the_guard_the_bundle_would_be_unsealed(self):
        env = {k: v for k, v in os.environ.items() if k != 'PYTHONDONTWRITEBYTECODE'}
        result = import_bundled_module(env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.pycache.exists(),
                        'nothing wrote byte code, so this test no longer proves the guard earns its place')


class SourceGuard(unittest.TestCase):
    def test_the_app_sets_the_guard_for_every_pipeline_child(self):
        swift = (ROOT / 'App.swift').read_text()
        start = swift.index('var environment = ProcessInfo.processInfo.environment')
        block = swift[start:start + 700]
        self.assertIn('PYTHONDONTWRITEBYTECODE', block,
                      'the pipeline child environment no longer keeps Python out of the sealed bundle')

    def test_the_build_strips_byte_code_before_signing(self):
        build = (ROOT / 'build.sh').read_text()
        seal = build.index('codesign --force')
        self.assertIn('__pycache__', build[:seal],
                      'build.sh no longer clears byte code from the bundle before the seal')


if __name__ == '__main__':
    unittest.main()
