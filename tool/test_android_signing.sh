#!/usr/bin/env bash
# Exercise the production Gradle variant in a clean fixture without the
# developer's key.properties, keystore or downloaded Flutter plugin projects.
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d "${TMPDIR:-/tmp}/pulse-gradle.XXXXXXXX")
trap 'rm -rf -- "$fixture"' EXIT
mkdir -p "$fixture/android/app"
cp pubspec.yaml "$fixture/"
cp android/{settings.gradle.kts,build.gradle.kts,local.properties,gradle.properties} "$fixture/android/"
cp android/app/build.gradle.kts "$fixture/android/app/"
unset ANDROID_KEYSTORE_PATH ANDROID_STORE_PASSWORD ANDROID_KEY_ALIAS ANDROID_KEY_PASSWORD
unset CI GITHUB_ACTIONS ORG_GRADLE_PROJECT_allowDebugReleaseSigning

run_gradle() {
  android/gradlew -p "$fixture/android" --max-workers=2 --console=plain \
    -Dorg.gradle.jvmargs=-Xmx1200m "$@" >"$fixture/out" 2>&1
}
expect_missing_keys() {
  if run_gradle :app:preReleaseBuild "$@"; then
    echo 'Expected missing release keys to stop the build' >&2
    exit 1
  fi
  grep -q 'Release signing requires' "$fixture/out" || { cat "$fixture/out"; exit 1; }
}
expect_success() {
  run_gradle "$@" || { cat "$fixture/out"; exit 1; }
}

flags=("$@")
expect_success :app:preDebugBuild "${flags[@]}"
expect_missing_keys "${flags[@]}"
expect_success :app:preReleaseBuild -PallowDebugReleaseSigning=true "${flags[@]}"
grep -q 'Local debug-signed release' "$fixture/out"
CI=true expect_missing_keys -PallowDebugReleaseSigning=true "${flags[@]}"
ANDROID_KEY_ALIAS=partial expect_missing_keys -PallowDebugReleaseSigning=true "${flags[@]}"
# Only the pre-build configuration is tested here. No APK or key is generated.
touch "$fixture/android/app/fixture.jks"
printf '%s\n' storeFile=fixture.jks storePassword=fixture keyAlias=fixture keyPassword=fixture > "$fixture/android/key.properties"
expect_success :app:preReleaseBuild "${flags[@]}"
rm "$fixture/android/key.properties"
CI=true ANDROID_KEYSTORE_PATH="$fixture/android/app/fixture.jks" \
  ANDROID_STORE_PASSWORD=fixture ANDROID_KEY_ALIAS=fixture ANDROID_KEY_PASSWORD=fixture \
  expect_success :app:preReleaseBuild "${flags[@]}"
echo 'Android signing guard passed'
