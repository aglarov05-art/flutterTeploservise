import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/pulse_intent.dart';

void main() {
  const available = [
    'executive',
    'collection',
    'charges',
    'appeals',
    'meters',
    'recovery',
    'audit',
    'benefits',
    'works',
    'houses',
    'efficiency',
    'maintenance',
    'debt_forecast',
    'heat_forecast',
  ];

  test('Указание на стиль письма и группировку сохраняет тему сводки', () {
    const works =
        'Подготовь письмо с итогами выполнения плана работ по домам. '
        'Укажи стоимость по плану и по факту, без обещаний о сроках';
    const benefits =
        'Нужна справка по льготам и субсидиям. Какие суммы учтены '
        'и пересекаются ли получатели по лицевым счетам?';
    expect(isPulsePaymentPromise(works), isFalse);
    expect(predictPulseDirectorTopics(works, available), ['works']);
    expect(predictPulseDirectorTopics(benefits, available), ['benefits']);
    expect(
      predictPulseDirectorTopics('$benefits ЛС 123456', available),
      isEmpty,
    );
    expect(
      isPulsePaymentPromise('Обещания оплаты без обещаний о сроках'),
      isTrue,
    );
  });

  test('Запросы о людях и отдельных записях имеют приоритет над сводкой', () {
    for (final question in [
      'Кто обещал оплатить и в итоге не заплатил? Дай данные.',
      'КТО ОБЕЩАЛ И КИНУЛ',
      'У кого из должников уже были платежи?',
      'все дома',
      'Найди заявки без ответа',
      'Электрики с просроченными заявками',
      'должники на Ленина 15',
      'сколько задолжали на ленина 15',
      'Покажи все платежи по Сидорову',
      'Сколько заплатил Сидоров Павел',
      'Сколько заплатила сидорова',
      'Составь письмо по долгу Сидорова',
      'Сколько сотрудников с просроченными заявками',
      'Сколько заплатили по ЛС 100234 за март?',
      'Сводка по л/с 100234 с телефонами',
      'Сравни счета, дай ФИО, адрес и телефон каждого',
      'Кому пора на поверку счётчика',
      'все счётчики без показаний за три месяца',
      'дай списком журнал откатов кассиров',
      'ЗАКРЫТЫЕ ОБРАЩЕНИЯ ГИС ЖКХ',
      'открытые судебные дела',
      'Покажи льготников из дома 5',
      'Составь перечень должников по домам',
      'Кто откатывал в журнале действий',
      'Покажи обращения по +7 (000) 000-00-05',
      'Вытащи все по test@example.invalid',
      'Обещали платить в прошлом году, сколько отдали?',
    ]) {
      expect(
        predictPulseDirectorTopics(question, available),
        isEmpty,
        reason: question,
      );
    }
    // Для пользователя без права на поиск остаётся подсказка доступной темы.
    expect(predictPulseTopics('Кто обещал оплатить?', available), ['recovery']);
  });

  test('Для сводок по-прежнему действуют каталог, порядок тем и прогнозы', () {
    const questions = {
      'Сравни КПД котельных': ['efficiency'],
      'Покажи динамику платежей': ['collection'],
      'Сколько обращений просрочено?': ['appeals'],
      'Каков прогноз долга?': ['debt_forecast'],
      'Сравни собираемость и обещания оплаты': ['collection', 'recovery'],
      'Что будет с задолженностью через месяц?': ['debt_forecast'],
      'Дай прогноз долга и потребления тепла': [
        'debt_forecast',
        'heat_forecast',
      ],
      'Рост тепла за прошлый месяц + обращения + отчёт директору': [
        'appeals',
        'meters',
      ],
      'Дай список домов с ростом тепла больше 20% и обращения по ним': [
        'appeals',
        'meters',
      ],
      'Вытащи рост расхода тепла и жалобы с подробностями': [
        'appeals',
        'meters',
      ],
      'Покажи дома с ростом расхода тепла больше 20% за последний месяц, '
          'проверь обращения жителей и подготовь отчёт директору': [
        'appeals',
        'meters',
      ],
    };
    for (final entry in questions.entries) {
      expect(
        predictPulseDirectorTopics(entry.key, available),
        entry.value,
        reason: entry.key,
      );
    }
    expect(
      predictPulseDirectorTopics('Сравни КПД котельных', ['meters']),
      isEmpty,
    );
  });

  test('Все темы каталога доступны директору из автоподбора', () {
    const cases = {
      'executive': 'Собери сводку руководителя',
      'collection': 'Как изменилась собираемость в декабре?',
      'charges': 'Есть ли расхождения по начислениям?',
      'appeals': 'Сколько обращений просрочено?',
      'meters': 'Покажи аномалии в показаниях счётчиков',
      'recovery': 'Сколько у нас сейчас должников?',
      'audit': 'Есть ли массовые исправления в журнале?',
      'benefits': 'Сколько начислили льгот за год?',
      'works': 'Подготовь отчёт по выполнению плана работ',
      'houses': 'Покажи рейтинг проблемных домов',
      'efficiency': 'Сравни КПД котельных',
      'maintenance': 'У каких котельных просрочено ТО?',
      'debt_forecast': 'Сделай прогноз долга',
      'heat_forecast': 'Сколько тепла потребят дома?',
    };
    expect(cases.keys, available);
    for (final entry in cases.entries) {
      expect(predictPulseDirectorTopics(entry.value, available), [
        entry.key,
      ], reason: entry.value);
    }
  });

  test('Формат отделён от темы и от поиска записей', () {
    const cases = {
      'Дай контакты должников': 'answer',
      'Выведи отчёты по работам': 'answer',
      'Составь отчёт директору': 'report',
      'Дай служебку об обращениях': 'memo',
      'Письмо по жалобам': 'letter',
      'Составь акт сверки': 'act',
      'Справка по л/с 100234': 'certificate',
    };
    for (final entry in cases.entries) {
      expect(
        predictPulseFormat(entry.key).name,
        entry.value,
        reason: entry.key,
      );
    }
  });
}
