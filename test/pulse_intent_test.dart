import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/pulse_intent.dart';

void main() {
  test('Составной запрос сохраняет разные задачи и учитывает каталог', () {
    const kinds = [
      'meters',
      'appeals',
      'collection',
      'heat_forecast',
      'debt_forecast',
      'executive',
    ];
    expect(
      predictPulseTopics(
        'Покажи рост расхода тепла, обращения и задолженность',
        kinds,
      ),
      unorderedEquals(['meters', 'appeals', 'collection']),
    );
    expect(
      predictPulseTopics('Дай прогноз долга и потребления тепла', kinds),
      unorderedEquals(['debt_forecast', 'heat_forecast']),
    );
    expect(
      predictPulseTopics('Построй прогноз долга и проверь расход тепла', kinds),
      unorderedEquals(['debt_forecast', 'meters']),
    );
    expect(predictPulseTopics('Проверь обращения и долги', ['appeals']), [
      'appeals',
    ]);
  });

  test('Русские вопросы и диктовка по всем направлениям каталога', () {
    const questions = {
      'Составь короткую сводку нашему руководителю': 'executive',
      'Как изменилась собираемость в декабре?': 'collection',
      'Есть ли расхождения по начислениям?': 'charges',
      'Составь служебную записку по обращениям за прошлый месяц': 'appeals',
      'Покажи аномалии в показаниях счётчиков': 'meters',
      'Сколько у нас сейчас должников?': 'recovery',
      'Были ли исправления в журнале?': 'audit',
      'Сколько выплатили субсидий за год?': 'benefits',
      'Подготовь отчёт по выполнению плана работ': 'works',
      'Какие дома сейчас самые проблемные?': 'houses',
      'Где самый низкий КПД?': 'efficiency',
      'У каких котельных просрочено ТО?': 'maintenance',
      'Сделай прогноз долга': 'debt_forecast',
      'Сколько тепла потребят дома?': 'heat_forecast',
    };
    for (final entry in questions.entries) {
      expect(predictPulseIntent(entry.key), entry.value, reason: entry.key);
    }
  });

  test('Контекст влияет на выбор темы', () {
    const questions = {
      'Кто уже погасил задолженность?': 'recovery',
      'Что будет с задолженностью через месяц?': 'debt_forecast',
      'Покажи выработку тепла за период': 'efficiency',
      'Каким котлам требуется техническое обслуживание?': 'maintenance',
      'Спрогнозируй расход тепла за январь': 'heat_forecast',
      'АНОМАЛИИ потребления воды': 'meters',
      'У каких приборов истекают сроки поверки?': 'meters',
      'Сколько обращений просрочено?': 'appeals',
      'СЧЕТЧИКИ без показаний': 'meters',
      'Сводка по главным показателям для директора': 'executive',
      'Какая динамика поступлений и собираемости?': 'collection',
      'Когда поступили жалобы жителей на отопление?': 'appeals',
      'Покажи все уведомления и обещания должников': 'recovery',
      'Сравни категорию льгот и субсидий за полгода': 'benefits',
      'Где самый низкий КПД и большой расход газа?': 'efficiency',
      'Какая ожидается задолженность в следующем месяце?': 'debt_forecast',
    };
    for (final entry in questions.entries) {
      expect(predictPulseIntent(entry.key), entry.value, reason: entry.key);
    }
  });

  test('Неизвестный или неоднозначный запрос оставляет ручной выбор', () {
    for (final question in [
      '',
      '!? 12345',
      'Какая завтра погода?',
      'Сделай отчет по всем показателям',
      'Прогноз на следующий месяц',
      'Как дела?',
      'А что это за то?',
      'Покажи обращения и льготы',
      'Долги и показания',
      'КПД и обращения',
      'Спрогнозируй задолженность и потребление тепла',
      'Дай прогноз долга и потребления тепла',
    ]) {
      expect(predictPulseIntent(question), isNull, reason: question);
    }
  });
}
