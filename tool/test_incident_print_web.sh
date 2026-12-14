#!/usr/bin/env bash
# Chrome-тесты PDF с реальными Roboto из приложения. Аргументы передаются flutter test.
set -euo pipefail
cd "$(dirname "$0")/.."

# Веб-сервер Flutter публикует только файлы из test/. Не трогаем чужие копии.
base=test/.dart_tool
created_base=false
if mkdir "$base" 2>/dev/null; then
  created_base=true
fi
fonts=$(mktemp -d "$base/incident_print_fonts.XXXXXX")
cleanup() {
  for file in "$fonts"/Roboto-{Regular,Bold}.ttf; do
    if [[ -f "$file" ]]; then
      rm -- "$file"
    fi
  done
  rmdir "$fonts"
  if [[ "$created_base" == true ]]; then
    rmdir "$base" 2>/dev/null || true
  fi
}
trap cleanup EXIT
cp assets/fonts/Roboto-{Regular,Bold}.ttf "$fonts/"

if [[ $# == 0 ]]; then
  set -- test/incident_print_pdf_test.dart test/incident_print_sheet_test.dart
fi
flutter test --no-pub --platform chrome --dart-define="INCIDENT_TEST_FONTS=/${fonts#test/}" "$@"
