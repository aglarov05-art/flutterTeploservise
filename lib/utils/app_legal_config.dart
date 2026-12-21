/// Единая конфигурация правовых ссылок и контактов поддержки Pulse.
///
/// ВАЖНО ПЕРЕД ПУБЛИКАЦИЕЙ В APP STORE CONNECT:
/// Убедитесь, что [privacyPolicyUrl] и [supportUrl] открываются по HTTPS
/// без авторизации (200 OK) и совпадают с полями Privacy Policy URL и Support URL
/// в карточке приложения в App Store Connect.
class AppLegalConfig {
  AppLegalConfig._();

  static const String appName = 'Pulse';
  static const String appSubtitle = 'Управление ЖКХ';
  // Синхронизируется с pubspec.yaml в tool/sync_version.py.
  static const String appVersion = '5.1.23';

  /// Публичная HTTPS-страница Политики конфиденциальности (без авторизации).
  /// Замените домен/путь при переносе на финальный публичный сайт.
  static const String privacyPolicyUrl = 'https://standart.teploservis05.ru/privacy';

  static const String searchPrivacyUrl = 'https://policies.google.com/privacy?hl=ru';

  /// Публичная HTTPS-страница технической поддержки (Guideline 1.5).
  static const String supportUrl = 'https://standart.teploservis05.ru/support';

  /// Публичная HTTPS-страница Условий использования / EULA (Guideline 1.2).
  static const String termsOfUseUrl = 'https://standart.teploservis05.ru/terms';

  /// Электронная почта службы поддержки.
  static const String supportEmail = 'pulse-jkh@mail.ru';

  /// Пояснение о B2B-доступе на экране входа.
  static const String b2bAccessNote =
      'Доступ выдаётся администратором вашей управляющей компании';
}
