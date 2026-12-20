#!/usr/bin/env bash
# flutter test компилирует библиотеки и отдельные тесты в разное время.
# Для длинного прогона используем одну версию исходников, включая локальные правки.
# bash tool/test_snapshot.sh [--offline] [--analyze] [аргументы flutter test]
set -euo pipefail
cd "$(dirname "$0")/.."
flutter_bin="${FLUTTER_BIN:-flutter}"
pub_args=(--enforce-lockfile)
analyze=false
while (( $# )); do
    case "$1" in
        --offline) pub_args+=(--offline) ;;
        --analyze) analyze=true ;;
        *) break ;;
    esac
    shift
done

snapshot=$(mktemp -d "${TMPDIR:-/tmp}/teplo-flutter.XXXXXXXX")
trap 'rm -rf -- "$snapshot"' EXIT
inputs=(lib test tool assets pubspec.yaml pubspec.lock)
for optional in analysis_options.yaml dart_test.yaml pubspec_overrides.yaml; do
    if [[ -f "$optional" ]]; then inputs+=("$optional"); fi
done
cp -R "${inputs[@]}" "$snapshot/"
for input in "${inputs[@]}"; do
    if ! diff -qr "$input" "$snapshot/$input"; then
        echo "Во время копирования изменился $input. Тесты не запущены." >&2
        exit 1
    fi
done

(
    cd "$snapshot"
    "$flutter_bin" pub get "${pub_args[@]}"
    status=0
    if "$analyze"; then
        "$flutter_bin" analyze --no-pub || status=$?
    fi
    "$flutter_bin" test --no-pub "$@" || status=$?
    exit "$status"
)
