import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from android_release import FIREBASE_FIELDS, build_tools, check_manifest


SCRIPT = Path(__file__).with_name('android_release.py').resolve()


def run_cli(env, *args):
    return subprocess.run(
        [sys.executable, '-B', SCRIPT, *args], env=env, capture_output=True, text=True,
    )


class FirebaseTest(unittest.TestCase):
    def test_missing_values_select_websocket(self):
        result = run_cli({'FIREBASE_APP_ID': ' '}, 'firebase')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), {})
        self.assertIn('WebSocket only', result.stderr)

    def test_all_four_fields_only(self):
        values = {key: f'test-{key}' for key in FIREBASE_FIELDS}
        result = run_cli({**values, 'ANDROID_STORE_PASSWORD': 'fixture'}, 'firebase')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), values)
        self.assertIn('FCM + WebSocket', result.stderr)

    def test_partial_configuration_fails_before_build(self):
        for missing in FIREBASE_FIELDS:
            with self.subTest(missing=missing):
                values = {key: 'example-value' for key in FIREBASE_FIELDS if key != missing}
                result = run_cli(values, 'firebase')
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(missing, result.stderr)
                self.assertNotIn('example-value', result.stderr)
                self.assertEqual(result.stdout, '')


class ManifestTest(unittest.TestCase):
    spec = 'name: fixture\nversion: 5.0.36+5000036\n'
    release = (
        "package: name='com.example.teploservice_flutter' "
        "versionCode='5000036' versionName='5.0.36' compileSdkVersion='36'\n"
    )
    debug = release + 'application-debuggable\n'

    def test_valid_variants(self):
        for report, debug in ((self.release, False), (self.debug, True)):
            self.assertEqual(check_manifest(report, self.spec, debug), '5.0.36+5000036')

    def test_stale_apk(self):
        for report in (self.release.replace('5000036', '8'), self.release.replace('5.0.36', '1.2.0')):
            with self.assertRaisesRegex(ValueError, 'APK version'):
                check_manifest(report, self.spec, False)

    def test_wrong_package_or_missing_manifest(self):
        for report in ('', self.release.replace('com.example', 'org.example')):
            with self.assertRaisesRegex(ValueError, 'Android package'):
                check_manifest(report, self.spec, False)

    def test_debug_and_release_must_not_be_interchanged(self):
        for report, debug in ((self.debug, False), (self.release, True)):
            with self.assertRaisesRegex(ValueError, 'debuggable'):
                check_manifest(report, self.spec, debug)

    def test_missing_or_duplicate_version(self):
        for spec in ('', self.spec * 2):
            with self.assertRaisesRegex(ValueError, 'exactly one version'):
                check_manifest(self.release, spec, False)


class SignedApkTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        sdk = os.getenv('ANDROID_SDK_ROOT') or os.getenv('ANDROID_HOME')
        if not sdk:
            raise unittest.SkipTest('Set ANDROID_HOME to run signed APK checks')
        cls.sdk = Path(sdk)
        tools = build_tools(cls.sdk)
        platforms = (cls.sdk / 'platforms').glob('android-*/android.jar')
        platform = max(
            (path for path in platforms if path.parent.name[8:].isdigit()),
            key=lambda path: int(path.parent.name[8:]),
        )
        folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(folder.cleanup)
        root = Path(folder.name)
        cls.pubspec = root / 'pubspec.yaml'
        cls.pubspec.write_text('version: 1.0.0+1\n', encoding='utf-8')
        manifest = root / 'AndroidManifest.xml'
        manifest.write_text(
            '<manifest xmlns:android="http://schemas.android.com/apk/res/android" '
            'package="com.example.teploservice_flutter" '
            'android:versionCode="1" android:versionName="1.0.0">'
            '<uses-sdk android:minSdkVersion="24"/>'
            '<application android:hasCode="false"/></manifest>', encoding='utf-8',
        )
        cls.unsigned = root / 'unsigned.apk'
        cls.signed = root / 'signed.apk'
        store = root / 'temporary.p12'
        cls.env = {
            'HOME': str(root), 'PATH': os.environ['PATH'],
            'ANDROID_KEYSTORE_PATH': str(store),
            'ANDROID_KEY_ALIAS': 'release',
            'ANDROID_STORE_PASSWORD': 'fixture-only',
        }
        if 'JAVA_HOME' in os.environ:
            cls.env['JAVA_HOME'] = os.environ['JAVA_HOME']
        subprocess.run([
            tools / 'aapt2', 'link', '-I', platform, '--manifest', manifest,
            '-o', cls.unsigned,
        ], env=cls.env, check=True)
        for alias in ('release', 'other'):
            subprocess.run([
                'keytool', '-genkeypair', '-keyalg', 'RSA', '-keysize', '2048',
                '-keystore', store, '-storetype', 'PKCS12', '-alias', alias,
                '-dname', f'CN={alias}', '-validity', '2',
                '-storepass:env', 'ANDROID_STORE_PASSWORD',
            ], env=cls.env, check=True)
        subprocess.run([
            tools / 'apksigner', 'sign', '--ks', store, '--ks-key-alias', 'release',
            '--ks-pass', 'env:ANDROID_STORE_PASSWORD', '--out', cls.signed, cls.unsigned,
        ], env=cls.env, check=True)

    def test_matching_certificate(self):
        result = run_cli(
            self.env, 'verify', '--sdk', self.sdk, '--pubspec', self.pubspec, self.signed,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertRegex(result.stdout, r'SHA-256: [a-f0-9]{64}')
        self.assertIn('com.example.teploservice_flutter 1.0.0+1', result.stdout)

    def test_verify_debug_rejects_signed_release(self):
        result = run_cli(
            self.env, 'verify-debug', '--sdk', self.sdk, '--pubspec', self.pubspec, self.signed,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('debuggable', result.stderr)

    def test_wrong_alias_for_valid_signature(self):
        env = {**self.env, 'ANDROID_KEY_ALIAS': 'other'}
        result = run_cli(env, 'verify', '--sdk', self.sdk, self.signed)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('does not match', result.stderr)

    def test_unsigned_apk_rejected(self):
        result = run_cli(self.env, 'verify', '--sdk', self.sdk, self.unsigned)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('apksigner failed', result.stderr)


if __name__ == '__main__':
    unittest.main()
