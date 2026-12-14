# Сборка Pulse

Для релиза используйте тег `vX.Y.Z`. Сборка берёт версию из тега и вызывает
`python3 tool/sync_version.py --tag vX.Y.Z`. Без тега скрипт читает версию из
`pubspec.yaml`. Для проверки без записи запустите `python3 tool/sync_version.py --check`.

Код Android равен `X * 1 000 000 + Y * 1 000 + Z`. Для Y и Z допустимы значения от 0 до 999.
MSIX и версия файла Windows используют четвёртый компонент 0. Inno Setup показывает X.Y.Z.
В GitHub Release файлы APK, EXE и MSIX публикуются вместе после проверки и успешной сборки обеих платформ.

## Подпись Android

Для обновления уже установленного APK проверьте, что сертификат подписи совместим с прежним.
Смена ключа не исправит старую установку, подписанную одноразовым debug-ключом.
До любых действий с такой установкой убедитесь, что сотрудник синхронизировал
обе очереди офлайн-операций. Удаление приложения может уничтожить локальные данные.

В GitHub Actions для Android нужны секреты `ANDROID_KEYSTORE_BASE64` (файл хранилища
в Base64), `ANDROID_STORE_PASSWORD`, `ANDROID_KEY_ALIAS` и `ANDROID_KEY_PASSWORD`.
После сборки GitHub Actions запускает `apksigner verify --print-certs`.
Проверка требует действительную подпись одного издателя и сравнивает SHA-256
сертификата APK с сертификатом, который `keytool` экспортирует из хранилища
по заданному псевдониму. По манифесту внутри APK проверяются имя пакета,
версия из `pubspec.yaml` и отключённый режим отладки.
При ошибке публикация останавливается. Эта проверка
подтверждает выбор ключа текущего релиза. Совместимость с ранее выпущенными
версиями зависит от сохранения прежнего ключа. В конце шага временные файлы
хранилища и конфигурации удаляются.

Локально используйте те же три настройки пароля и псевдонима с переменной
`ANDROID_KEYSTORE_PATH`, содержащей путь к файлу. Альтернативно можно задать
`storeFile`, `storePassword`, `keyAlias` и `keyPassword` в `android/key.properties`.
Относительный путь в `storeFile` отсчитывается от `android/app`. Хранилище и файл
настроек не включайте в Git.

Обычная debug-сборка не требует ключей. Для локальной проверки release-режима
без хранилища доступна команда
`ORG_GRADLE_PROJECT_allowDebugReleaseSigning=true flutter build apk --release`.
Такой APK предназначен только для отладки. Опция отключена в CI и при неполной
конфигурации постоянной подписи.

## Уведомления Android

Если в GitHub Actions не заданы переменные Firebase, APK получает уведомления
через WebSocket. Для Firebase Cloud Messaging (FCM) задайте все четыре переменные
репозитория в разделе Settings → Secrets and variables → Actions → Variables.

| Переменная | Значение |
| --- | --- |
| `FIREBASE_API_KEY` | Клиентский API key приложения |
| `FIREBASE_APP_ID` | App ID Android-приложения |
| `FIREBASE_MESSAGING_SENDER_ID` | Числовой Sender ID проекта |
| `FIREBASE_PROJECT_ID` | Project ID проекта |

При частичном заполнении сборка остановится до запуска Flutter и перечислит
недостающие переменные. Значения передаются через `--dart-define-from-file`
и попадают в APK. Используйте только клиентскую конфигурацию Firebase.
Ключи сервисного аккаунта здесь не нужны.

## Локальная проверка

```sh
flutter pub get --enforce-lockfile
flutter build apk --debug --no-pub
python3 tool/android_release.py verify-debug --sdk "${ANDROID_SDK_ROOT:-$ANDROID_HOME}" --pubspec pubspec.yaml build/app/outputs/flutter-apk/app-debug.apk
bash tool/test_android_signing.sh
python3 -m unittest discover -s tool -p 'test_*.py'
node --test tool/test_offline_sw.cjs
```

Команда `verify-debug` проверяет подпись, имя пакета, версию и включённый режим
отладки в собранном APK. Укажите путь к Android SDK в `ANDROID_HOME` или
`ANDROID_SDK_ROOT`. Проверка Gradle запускает задачи подготовки сборки
в изолированном каталоге.
Тесты `test_android_release.py` проверяют все варианты настройки FCM. При заданном
`ANDROID_HOME` или `ANDROID_SDK_ROOT` они также собирают минимальный APK и проверяют
подпись на двух одноразовых ключах из временного хранилища. Для этого нужны
JDK 17, Android SDK Build Tools и установленная Android SDK Platform.
