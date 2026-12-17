/// Название поиска в интерфейсе. В запросах и настройках API остаётся
/// исходный идентификатор провайдера.
const pulseAiName = 'Pulse AI';

final _searchProvider = RegExp(
  r'(?:браузер[аеу]? )?google(?:_chromium|\.com AI| AI Mode| через Chromium)?|Chromium'
  r'|браузерный провайдер|браузерного провайдера'
  r'|браузер(?= (?:недоступен|отключён|выключен))',
  caseSensitive: false,
);

String? pulseAiStatus(String? value) =>
    value == null ? null : pulseAiMessage(value.trim());

/// Только служебные сообщения API, включая сохранённые статусы старых версий.
/// Текст переписки, адреса, вопросы и сами ответы остаются без изменений.
String pulseAiMessage(String message) {
  if (message.contains('INCIDENT_AI_BROWSER_TOKEN')) {
    return 'Для работы Pulse AI администратору нужно настроить сервис на сервере.';
  }
  return message
      .replaceAll('Браузерный модуль', 'Модуль Pulse AI')
      .replaceAll('браузерного сервиса', 'сервиса Pulse AI')
      .replaceAll(
        'сервис браузера для выбора режима Google',
        'сервис Pulse AI для выбора режима',
      )
      .replaceAll(
        'Браузер не подтвердил режим ИИ Google',
        'Не удалось включить режим ИИ Pulse AI',
      )
      .replaceAll('Для Pulse AI выберите браузер Google', 'Выберите Pulse AI')
      .replaceAll(_searchProvider, pulseAiName);
}
