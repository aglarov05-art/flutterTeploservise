"""Build matched release pairs without touching either app's working files.

From teploservice_flutter: python3 tool/bench_web_build.py /tmp/new-directory resident staff
Only the baseline copy is changed, reverting cache limits, deferred imports
and the two Riverpod selections. Verify the substitutions when those evolve.
"""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
INPUTS = ('lib', 'pubspec.yaml', 'pubspec.lock', 'web', 'assets', 'analysis_options.yaml')


def replace(file, old, new):
    source = file.read_text()
    if source.count(old) != 1:
        raise ValueError(f'Check baseline substitution in {file}: {old}')
    file.write_text(source.replace(old, new))


def baseline(app, lib):
    main = lib / 'main.dart'
    replace(main, "import 'utils/image_cache_budget.dart';\n", '')
    restore = '' if app == 'resident' else (
        'PaintingBinding.instance.imageCache.maximumSize = 1000;\n'
        '  PaintingBinding.instance.imageCache.maximumSizeBytes = 300 << 20;')
    replace(main, 'configureImageCache(PaintingBinding.instance.imageCache);', restore)
    if app == 'resident':
        replace(main, '''final (status, loading) = ref.watch(
      authProvider.select((state) => (state.status, state.isLoading)),
    );''', '''final auth = ref.watch(authProvider);
    final (status, loading) = (auth.status, auth.isLoading);''')
        return
    replace(lib / 'screens/incident_list_screen.dart',
            'ref.watch(currentUserProvider.select((user) => user.asData?.value.id))',
            'ref.watch(currentUserProvider).asData?.value.id')
    count = 0
    for file in lib.rglob('*.dart'):
        source = file.read_text()
        eager, n = re.subn(r" if \(dart\.library\.js_interop\) '(?:\.\./)*web_modules\.dart'", '', source)
        if n:
            file.write_text(eager)
            count += n
    if count != 9:
        raise ValueError(f'Check Web imports: replaced {count}, expected 9')


def build(app, output):
    source = ROOT if app == 'staff' else ROOT.parent / 'standartFlutter'
    output.mkdir(parents=True, exist_ok=False)
    with tempfile.TemporaryDirectory() as tmp:
        snapshot = Path(tmp) / 'after'
        snapshot.mkdir()
        for name in INPUTS:
            path = source / name
            (shutil.copytree if path.is_dir() else shutil.copyfile)(path, snapshot / name)
        before = Path(tmp) / 'before'
        shutil.copytree(snapshot, before)
        baseline(app, before / 'lib')
        for work in (before, snapshot):
            print(app, work.name, flush=True)
            subprocess.run(['flutter', 'pub', 'get', '--offline', '--enforce-lockfile'], cwd=work, check=True)
            args = ['flutter', 'build', 'web', '--release', '--no-pub', '--no-wasm-dry-run',
                    '--no-web-resources-cdn']
            if app == 'resident':
                args += ['--base-href', '/jkh/']
            subprocess.run(args, cwd=work, check=True)
            site = work / 'build/web'
            parts = list(site.glob('*.part.js'))
            if app == 'staff':
                if bool(parts) != (work == snapshot):
                    raise ValueError('Unexpected deferred code layout')
                for extra in ([], ['--verify']):
                    subprocess.run([sys.executable, str(ROOT / 'tool/generate_pwa_manifest.py'),
                                    '--directory', str(site), *extra], check=True)
            shutil.copytree(site, output / work.name)


if __name__ == '__main__':
    arg = argparse.ArgumentParser(description=__doc__)
    arg.add_argument('destination', type=Path)
    arg.add_argument('apps', choices=['resident', 'staff'], nargs='+')
    options = arg.parse_args()
    for name in options.apps:
        build(name, options.destination.resolve() / name)
