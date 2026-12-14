"""Prepare Android Firebase settings and verify built APKs."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys


FIREBASE_FIELDS = (
    'FIREBASE_API_KEY',
    'FIREBASE_APP_ID',
    'FIREBASE_MESSAGING_SENDER_ID',
    'FIREBASE_PROJECT_ID',
)
APPLICATION_ID = 'com.example.teploservice_flutter'
# Android Build-Tools <=36 print "Signer #1 certificate SHA-256 digest: <hex>".
# Build-Tools 37+ prefix scheme/colon labels (e.g. "V3.0 Signer: certificate SHA-256 digest: <hex>",
# "Signer: certificate SHA-256 digest: <hex>"). Source Stamp lines stay excluded.
SIGNER_CERT_SHA256_RE = re.compile(
    r'^(?:V\d+(?:\.\d+)?(?:\s+Hybrid\s+\w+)?\s+)?'
    r'Signer(?:\s+#(?P<num>\d+))?:?(?:\s*\([^\n]*\))?'
    r'\s+certificate SHA-256 digest:\s+(?P<digest>[a-fA-F0-9]{64})$',
    re.M,
)


def parse_signer_digests(report):
    return [
        (match.group('num'), match.group('digest').lower())
        for match in SIGNER_CERT_SHA256_RE.finditer(report)
    ]


def firebase_defines(env):
    values = {name: env.get(name, '').strip() for name in FIREBASE_FIELDS}
    if not any(values.values()):
        return {}
    missing = [name for name, value in values.items() if not value]
    if missing:
        raise ValueError('Incomplete Firebase configuration. Missing ' + ', '.join(missing))
    return values


def build_tools(sdk):
    versions = [
        path for path in (sdk / 'build-tools').glob('*')
        if re.fullmatch(r'\d+\.\d+\.\d+', path.name) and (path / 'apksigner').is_file()
    ]
    if not versions:
        raise ValueError('Install Android SDK Build Tools with apksigner')
    return max(versions, key=lambda path: tuple(map(int, path.name.split('.'))))


def verify_apk(sdk, apk, env):
    # keytool exports the leaf certificate as DER. The password stays out of argv.
    cert = subprocess.check_output([
        'keytool', '-exportcert', '-keystore', env['ANDROID_KEYSTORE_PATH'],
        '-alias', env['ANDROID_KEY_ALIAS'], '-storepass:env', 'ANDROID_STORE_PASSWORD',
    ], env=env)
    expected = hashlib.sha256(cert).hexdigest()
    report = subprocess.check_output([
        build_tools(sdk) / 'apksigner', 'verify', '--print-certs', apk,
    ], env=env, text=True)
    signers = parse_signer_digests(report)
    if not cert or len(signers) != 1 or signers[0][0] not in (None, '1'):
        raise ValueError('Expected exactly one APK signing certificate')
    if signers[0][1] != expected:
        raise ValueError('APK certificate does not match ANDROID_KEY_ALIAS')
    return expected


def check_manifest(report, pubspec, debug):
    versions = re.findall(r'^version: (\d+\.\d+\.\d+\+\d+)$', pubspec, re.M)
    if len(versions) != 1:
        raise ValueError('Expected exactly one version: X.Y.Z+N in pubspec.yaml')
    package = next((line for line in report.splitlines() if line.startswith('package:')), '')
    fields = dict(re.findall(r"(\w+)='([^']*)'", package))
    if fields.get('name') != APPLICATION_ID:
        raise ValueError(f'Expected Android package {APPLICATION_ID}')
    actual = f"{fields.get('versionName')}+{fields.get('versionCode')}"
    if actual != versions[0]:
        raise ValueError(f'APK version {actual} does not match pubspec.yaml {versions[0]}')
    if ('application-debuggable' in report.splitlines()) != debug:
        raise ValueError('Unexpected APK debuggable flag')
    return actual


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('firebase')
    verify = commands.add_parser('verify')
    verify.add_argument('--sdk', type=Path, required=True)
    verify.add_argument('apk', type=Path)
    verify.add_argument('--pubspec', type=Path)
    debug = commands.add_parser('verify-debug')
    debug.add_argument('--sdk', type=Path, required=True)
    debug.add_argument('apk', type=Path)
    debug.add_argument('--pubspec', type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == 'firebase':
            values = firebase_defines(os.environ)
            print('Android notifications: FCM + WebSocket' if values else
                  'Android notifications: WebSocket only', file=sys.stderr)
            print(json.dumps(values))
            return
        if args.command == 'verify':
            digest = verify_apk(args.sdk, args.apk, os.environ)
            print('Verified APK signing certificate SHA-256:', digest)
        else:
            subprocess.run([build_tools(args.sdk) / 'apksigner', 'verify', args.apk], check=True)
        if args.pubspec:
            report = subprocess.check_output([
                build_tools(args.sdk) / 'aapt2', 'dump', 'badging', args.apk,
            ], text=True)
            version = check_manifest(
                report, args.pubspec.read_text(encoding='utf-8'), args.command == 'verify-debug',
            )
            print('Verified APK package and version:', APPLICATION_ID, version)
    except subprocess.CalledProcessError as error:
        parser.error(f'{Path(error.cmd[0]).name} failed with exit code {error.returncode}')
    except (OSError, ValueError, KeyError) as error:
        parser.error(str(error))


if __name__ == '__main__':
    main()
