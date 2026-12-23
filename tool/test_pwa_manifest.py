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

    def test_deferred_modules_are_versioned_and_required_offline(self):
        module = self.root / 'main.dart.js_14.part.js'
        module.write_bytes(b'code')
        (self.root / 'other.part.js').write_bytes(b'excluded')
        generate(self.root, False)
        files = json.loads((self.root / 'pwa_assets.json').read_text())
        self.assertEqual(set(files), REQUIRED | {module.name})
        module.write_bytes(b'new code')
        with self.assertRaisesRegex(SystemExit, 'pwa_assets'):
            generate(self.root, True)
        module.write_bytes(b'')
        with self.assertRaisesRegex(SystemExit, 'Invalid deferred module'):
            generate(self.root, False)

    def test_compiler_references_are_checked_before_writing_manifest(self):
        module = self.root / 'main.dart.js_14-abc123.part.js'
        (self.root / 'main.dart.js').write_text(f'deferredPartUris:["{module.name}"]')
        with self.assertRaisesRegex(SystemExit, 'Missing deferred modules'):
            generate(self.root, False)
        module.write_bytes(b'code')
        generate(self.root, False)
        self.assertIn(module.name, json.loads((self.root / 'pwa_assets.json').read_text()))
        module.unlink()
        with self.assertRaisesRegex(SystemExit, 'Missing deferred modules'):
            generate(self.root, True)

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

    def test_flutter_generated_worker_cannot_compete_with_release_worker(self):
        legacy = self.root / 'flutter_service_worker.js'
        legacy.write_text('self.addEventListener("fetch", () => {});')
        generate(self.root, False)
        self.assertEqual(legacy.read_bytes(), b'')
        generate(self.root, True)
        legacy.write_text('another build')
        with self.assertRaisesRegex(SystemExit, 'flutter_service_worker'):
            generate(self.root, True)

    def test_manifest_does_not_overwrite_linked_files(self):
        other = self.root / 'other.txt'
        other.write_text('keep')
        (self.root / 'flutter_service_worker.js').symlink_to(other)
        with self.assertRaisesRegex(SystemExit, 'symlink'):
            generate(self.root, False)
        self.assertEqual(other.read_text(), 'keep')
