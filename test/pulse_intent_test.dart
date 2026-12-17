import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/pulse_intent.dart';

void main() {
  test('Обещания оплаты ведут к работе с должниками даже при диктовке', () {
    const kinds = ['recovery', 'collection', 'appeals'];
    for (final question in [
      'у меня есть обещавшие заплатить жильцы  кто из них мне не заплатил дай мне их данные',
      'Кто обещал и так и не заплатил?',
      'Дай имена и телефоны жителей с просроченными обещаниями оплаты',
      'По каким ЛС есть обещанные платежи?',
      'Кто не сдержал обещание оплатить?',
      'Кто пообещал, но не погасил задолженность?',
      'Кто обязался заплатить и не заплатил?',
      'Договорились оплатить, кто ещё не внёс деньги?',
    ]) {
      expect(predictPulseIntent(question), 'recovery', reason: question);
      expect(predictPulseTopics(question, kinds), [
        'recovery',
      ], reason: question);
      expect(predictPulseTopics(question, ['collection']), isEmpty);
    }
    expect(
      predictPulseTopics('Покажи жалобы и список обещавших заплатить', kinds),
      unorderedEquals(['recovery', 'appeals']),
    );
    expect(
      predictPulseTopics('Сравни собираемость и обещания оплаты', kinds),
      unorderedEquals(['recovery', 'collection']),
    );
  });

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

  test('Падеж слова «работы» сохраняет тему плана и права сотрудника', () {
    const question =
        'Сводка руководителя по итогам месяца, обращениям ГИС и работам по плану';
    const kinds = ['executive', 'appeals', 'works'];
    expect(predictPulseTopics(question, kinds), kinds);
    expect(predictPulseDirectorTopics(question, kinds), kinds);
    expect(predictPulseTopics(question, kinds.take(2)), kinds.take(2));
    expect(predictPulseIntent('Отчёт о работах согласно плану'), 'works');
    expect(predictPulseIntent('Отчёт о работах по плану ТО'), 'maintenance');
    expect(predictPulseIntent('Мы работаем по плану'), isNull);
    expect(
      predictPulseDirectorTopics('Кто занят работами по плану?', kinds),
      isEmpty,
    );
  });

  test('Уточнение статуса не добавляет сводку без отдельного поручения', () {
    const kinds = ['appeals', 'executive'];
    expect(
      predictPulseTopics(
        'В ноябре сколько было обращений ГИС ЖКХ и сколько просрочено? '
        'Не путай открытые с просроченными.',
        kinds,
      ),
      ['appeals'],
    );
    expect(
      predictPulseTopics(
        'Заявки за осень. Сколько всего и сколько закрыто?',
        kinds,
      ),
      ['appeals'],
    );
    expect(
      predictPulseTopics('Сколько всего и сколько закрыто?', kinds),
      isEmpty,
    );
    expect(predictPulseIntent('Какие остались открытыми?'), isNull);
    expect(
      predictPulseTopics('Сводка директора за октябрь плюс обращения', kinds),
      ['executive', 'appeals'],
    );
  });

  test('Общий расход по домам не добавляет сводку руководителя', () {
    const kinds = ['meters', 'executive', 'appeals'];
    const question =
        'За октябрь 2026 года подготовь короткий отчёт по расходу тепла по ОДПУ. '
        'Какие дома показали рост строго больше 20 %? Покажи расход до и после '
        'у прошедших отбор. Отдельно дай общий расход по всем домам с данными.';
    expect(predictPulseTopics(question, kinds), ['meters']);
    expect(predictPulseDirectorTopics(question, kinds), ['meters']);
    expect(predictPulseTopics(question, ['executive']), isEmpty);
    expect(predictPulseIntent('Общий расход по всем домам'), isNull);
    expect(
      predictPulseTopics(
        '$question Сводка директора плюс обращения ГИС.',
        kinds,
      ),
      kinds,
    );
  });

  test('Прогноз относится к перечислению, но не к следующему предложению', () {
    const kinds = ['debt_forecast', 'heat_forecast', 'collection'];
    expect(
      predictPulseTopics(
        'Сделай прогноз долга, потребления тепла. Остаток долга на сегодня',
        kinds,
      ),
      kinds,
    );
    expect(
      predictPulseTopics('Что будет с задолженностью через два месяца?', kinds),
      ['debt_forecast'],
    );
    expect(
      predictPulseTopics('Дай прогноз расхода тепла и текущий долг', kinds),
      ['heat_forecast', 'collection'],
    );
    expect(predictPulseTopics('Долг потребителя за июнь', kinds), [
      'collection',
    ]);
    expect(predictPulseTopics('Потери тепла', ['heat_forecast']), isEmpty);
  });

  test('Адресат и формат не заслоняют тему. Права проверяются до лимита', () {
    const question =
        'Для директора покажи список льготников и начисления, '
        'проанализируй заявки. Спрогнозируй долг';
    const available = ['benefits', 'charges', 'appeals', 'debt_forecast'];
    expect(predictPulseTopics(question, available), available.take(3));
    expect(predictPulseTopics(question, available.skip(1)), available.skip(1));
    expect(predictPulseTopics(question, ['executive']), isEmpty);
    expect(predictPulseIntent('Дай справку по льготам'), 'benefits');
    expect(predictPulseIntent('Для директора'), isNull);
  });

  test(
    'Расход на Гкал и обслуживание оборудования относятся к разным темам',
    () {
      expect(
        predictPulseTopics(
          'Сравни расход топлива на Гкал. У каких котлов просрочено ТО?',
          ['meters', 'efficiency', 'maintenance'],
        ),
        ['efficiency', 'maintenance'],
      );
    },
  );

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
      'Какие есть ошибки в платёжках?': 'charges',
      'Откуда столько отмен платежей?': 'audit',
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
