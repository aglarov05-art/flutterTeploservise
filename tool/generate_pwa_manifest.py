"""Build or verify the exact static asset list for the release worker."""
import argparse
import hashlib
import json
import re
from pathlib import Path
from urllib.parse import quote

ROOT = Path(__file__).resolve().parents[1]
DEFERRED_PART = re.compile(r'main\.dart\.js_[0-9][A-Za-z0-9_.-]*\.part\.js')
REQUIRED = {
    'index.html', 'main.dart.js', 'flutter_bootstrap.js', 'manifest.json',
    'favicon.png', 'sqlite3.wasm', 'drift_worker.js', 'canvaskit/canvaskit.wasm',
    'canvaskit/canvaskit.js', 'assets/AssetManifest.bin.json', 'icons/Icon-192.png',
    'offline-fonts/NotoSans.woff2', 'offline-fonts/OFL.txt',
    'assets/FontManifest.json', 'assets/assets/fonts/Roboto-Regular.ttf',
    'assets/assets/fonts/Roboto-Bold.ttf', 'icons/Icon-512.png',
}


def generate(directory, verify):
    assets = {}
    referenced_parts = set()
    for file in sorted(directory.rglob('*')):
        path = file.relative_to(directory).as_posix()
        # dart2js emits deferred libraries beside main.dart.js. The service
        # worker must verify them before activating, including on a cold start.
        part = DEFERRED_PART.fullmatch(path)
        if part and (file.is_symlink() or not file.is_file() or not file.stat().st_size):
            raise SystemExit(f'Invalid deferred module: {path}')
        if (file.is_symlink() or not file.is_file() or file.name.startswith('.')
                or file.suffix in {'.symbols', '.map'}):
            continue
        if (not part and path not in REQUIRED | {'version.json', 'flutter.js'}
                and not path.startswith(('assets/', 'icons/', 'canvaskit/'))):
            continue
        if path in REQUIRED and not file.stat().st_size:
            raise SystemExit(f'Empty shell file: {path}')
        content = file.read_bytes()
        if path == 'main.dart.js':
            referenced_parts.update(DEFERRED_PART.findall(content.decode('utf-8')))
        assets[quote(path)] = hashlib.sha256(content).hexdigest()
    missing = REQUIRED.difference(assets)
    if missing:
        raise SystemExit(f'Missing shell files: {sorted(missing)}')
    if missing_parts := referenced_parts.difference(assets):
        raise SystemExit(f'Missing deferred modules: {sorted(missing_parts)}')
    manifest = json.dumps(assets, sort_keys=True, indent=2).encode()
    version = hashlib.sha256(manifest).hexdigest()
    template = (ROOT / 'web/offline_sw.js').read_text()
    worker = template.replace('__PULSE_VERSION__', version).encode()
    # Pulse registers only offline_sw.js. Keep Flutter's legacy URL inert
    # even on SDKs that still generate their own offline-first worker.
    files = [('pwa_assets.json', manifest), ('offline_sw.js', worker),
             ('flutter_service_worker.js', b'')]
    for name, data in files:
        target = directory / name
        if target.is_symlink():
            raise SystemExit(f'Unexpected symlink for {name}')
        if verify:
            if not target.exists() or target.read_bytes() != data:
                raise SystemExit(f'Stale or missing {name}')
        else:
            target.write_bytes(data)
    print(f'PWA {version[:12]}: {len(assets)} assets')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--verify', action='store_true')
    parser.add_argument('--directory', type=Path, default=ROOT / 'build/web')
    args = parser.parse_args()
    generate(args.directory, args.verify)
