"""Run with python3 -m unittest discover -s tool -p test_pwa_manifest.py."""
import json
import tempfile
import unittest
from pathlib import Path

from generate_pwa_manifest import REQUIRED, generate


class PwaManifestTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        for file in REQUIRED:
            path = self.root / file
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(file)

    def test_release_cannot_ship_with_incomplete_shell(self):
        generate(self.root, False)
        generate(self.root, True)
        (self.root / 'drift_worker.js').unlink()
        with self.assertRaisesRegex(SystemExit, 'drift_worker'):
            generate(self.root, True)
        (self.root / 'drift_worker.js').write_text('')
        with self.assertRaisesRegex(SystemExit, 'Empty shell'):
            generate(self.root, False)

    def test_worker_is_tied_to_hash_of_release(self):
        generate(self.root, False)
        worker = self.root / 'offline_sw.js'
        old = worker.read_bytes()
        (self.root / 'main.dart.js').write_text('new build')
        with self.assertRaisesRegex(SystemExit, 'pwa_assets'):
            generate(self.root, True)
        generate(self.root, False)
        self.assertNotEqual(old, worker.read_bytes())
        worker.write_bytes(old)
        with self.assertRaisesRegex(SystemExit, 'offline_sw'):
            generate(self.root, True)

    def test_private_directories_and_source_maps_are_excluded(self):
        for file in ['uploads/private.pdf', 'api/v1/users', 'assets/main.js.map']:
            path = self.root / file
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('excluded')
        generate(self.root, False)
        self.assertEqual(set(json.loads((self.root / 'pwa_assets.json').read_text())), REQUIRED)
