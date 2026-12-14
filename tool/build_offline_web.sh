#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
flutter build web --release --pwa-strategy=none --no-web-resources-cdn "$@"
python3 tool/generate_pwa_manifest.py
python3 tool/generate_pwa_manifest.py --verify
