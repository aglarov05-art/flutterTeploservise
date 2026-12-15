"""Synchronize Flutter, the in-app version, MSIX and Inno Setup."""
import argparse
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PART = r'(?:0|[1-9][0-9]*)'
VERSION = rf'{PART}\.{PART}\.{PART}'


def version_code(version):
    major, minor, patch = map(int, version.split('.'))
    code = major * 1_000_000 + minor * 1_000 + patch
    if not (0 < code <= 2_100_000_000 and minor < 1000 and patch < 1000):
        raise ValueError('Version does not fit Android versionCode')
    return code


def replace_line(source, key, value):
    result, count = re.subn(rf'^{re.escape(key)}.*$', key + value, source, flags=re.M)
    if count != 1:
        raise ValueError(f'Expected exactly one {key} line')
    return result


def synchronize(root, tag=None, check=False):
    pubspec, installer = root / 'pubspec.yaml', root / 'installer.iss'
    spec = pubspec.read_text(encoding='utf-8')
    setup = installer.read_text(encoding='utf-8')
    config = root / 'lib/utils/app_legal_config.dart'
    app = config.read_text(encoding='utf-8')
    if tag is None:
        source = re.search(rf'^version: ({VERSION})\+[0-9]+$', spec, re.M)
    else:
        source = re.fullmatch(rf'v({VERSION})', tag)
    if source is None:
        raise ValueError('Expected a vX.Y.Z release tag or version: X.Y.Z+N')
    version = source[1]
    code = version_code(version)
    next_spec = replace_line(spec, 'version: ', f'{version}+{code}')
    next_spec = replace_line(next_spec, '  msix_version: ', f'"{version}.0"')
    next_setup = replace_line(setup, 'AppVersion=', version)
    next_app = replace_line(app, '  static const String appVersion = ', f"'{version}';")
    for path, before, after in [(pubspec, spec, next_spec), (installer, setup, next_setup),
                                (config, app, next_app)]:
        if before == after:
            continue
        if check:
            raise ValueError(f'{path.name} is out of sync with {version}+{code}')
        path.write_text(after, encoding='utf-8')
    return version, code


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tag', help='Git release tag vX.Y.Z. Defaults to the pubspec version.')
    parser.add_argument('--check', action='store_true', help='Verify without writing.')
    args = parser.parse_args()
    try:
        name, build = synchronize(ROOT, args.tag, args.check)
    except ValueError as error:
        parser.error(str(error))
    print(f'Pulse {name} (Android {build}, MSIX {name}.0)')
