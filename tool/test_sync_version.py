import tempfile
import unittest
from pathlib import Path

from sync_version import synchronize, version_code


class ReleaseVersionTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.pubspec = self.root / 'pubspec.yaml'
        self.installer = self.root / 'installer.iss'
        self.config = self.root / 'lib/utils/app_legal_config.dart'
        self.config.parent.mkdir(parents=True)
        self.config.write_text("  static const String appVersion = '5.0.36';\n")
        self.pubspec.write_text(
            'version: 5.0.36+5000036\nmsix_config:\n  msix_version: "5.0.36.0"\n'
        )
        self.installer.write_text('[Setup]\nAppVersion=5.0.36\nAppName=Pulse\n')

    def test_one_tag_for_all_platforms(self):
        synchronize(self.root, check=True)
        self.assertEqual(synchronize(self.root, 'v5.1.2'), ('5.1.2', 5001002))
        synchronize(self.root, check=True)
        self.assertIn('version: 5.1.2+5001002\n', self.pubspec.read_text())
        self.assertIn('  msix_version: "5.1.2.0"\n', self.pubspec.read_text())
        self.assertIn('AppVersion=5.1.2\nAppName=Pulse', self.installer.read_text())
        self.assertIn("appVersion = '5.1.2';", self.config.read_text())

    def test_check_does_not_rewrite_stale_settings_version(self):
        self.config.write_text("  static const String appVersion = '1.2.0';\n")
        with self.assertRaisesRegex(ValueError, 'app_legal_config.dart'):
            synchronize(self.root, check=True)
        self.assertIn('1.2.0', self.config.read_text())

    def test_build_number_increases_across_minor_and_major_updates(self):
        ordered = ['5.0.36', '5.0.100', '5.0.999', '5.1.0', '5.999.999', '6.0.0']
        codes = list(map(version_code, ordered))
        self.assertEqual(sorted(set(codes)), codes)

    def test_bad_tag_or_incomplete_templates_never_partially_write(self):
        original = self.pubspec.read_bytes()
        for tag in ['v5.x.2', 'v5.0.0-beta', 'v5.0.01', 'v5.0.1000', 'v2101.0.0']:
            with self.assertRaises(ValueError):
                synchronize(self.root, tag)
        self.installer.write_text('[Setup]\n')
        with self.assertRaisesRegex(ValueError, 'AppVersion'):
            synchronize(self.root, 'v6.0.1')
        self.assertEqual(self.pubspec.read_bytes(), original)

    def test_check_does_not_rewrite_stale_setup(self):
        self.installer.write_text('AppVersion=1.0.0\n')
        with self.assertRaisesRegex(ValueError, 'installer.iss'):
            synchronize(self.root, check=True)
        self.assertEqual(self.installer.read_text(), 'AppVersion=1.0.0\n')
