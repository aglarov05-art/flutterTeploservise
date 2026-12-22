part 'accountant_account.dart';
part 'accountant_output.dart';
part 'accountant_setup.dart';
part 'accountant_workflow.dart';

/// Текст, поиск и шаги не зависят от сессии, базы и сети.
enum AccountantTopic {
  start('Быстрый старт', 'Быстрый старт за 15 минут'),
  tariffs('Тарифы и нормативы', 'Тарифы, нормативы и режимы'),
  account(
    'Жилец и касса',
    'Режим расчёта жильца, пересчёт в кассе, зачёт среднего и авансы',
  ),
  house('ОДПУ и СОИ', 'ОДПУ, отопление дома и КР на СОИ'),
  billing(
    'Начисление за месяц',
    'Ежемесячное начисление, предпросмотр и разбор ошибок',
  ),
  receipts(
    'Квитанции и QR',
    'Печать квитанций 1/2/4/6/8 на А4, расшифровки и QR',
  ),
  gis('ГИС ЖКХ', 'Выгрузка ПД и квитирование в ГИС ЖКХ для УК/ТСЖ и РСО/РЦ'),
  errors('Частые ошибки', 'Шпаргалка ошибок и предупреждений');

  const AccountantTopic(this.label, this.title);
  final String label;
  final String title;
}

enum GuideDestination {
  rules('Открыть Ресурсные тарифы и нормативы'),
  readings('Открыть Ведомость показаний'),
  billing('Открыть Начисления'),
  receipts('Открыть Квитанции'),
  gis('Открыть ГИС ЖКХ');

  const GuideDestination(this.label);
  final String label;
}

class GuideArticle {
  final String title;
  final String text;
  final String keywords;
  final String? example;
  final String? fix;
  final GuideDestination? destination;
  final int? step;
  final bool hotWaterDemo;

  const GuideArticle(
    this.title,
    this.text, {
    this.example,
    this.keywords = '',
    this.destination,
    this.step,
    this.hotWaterDemo = false,
  }) : fix = null;

  const GuideArticle.problem(
    this.title,
    this.text,
    String solution, {
    this.keywords = '',
    this.destination,
  }) : fix = solution,
       example = null,
       step = null,
       hotWaterDemo = false;
}

const accountantGuide = <AccountantTopic, List<GuideArticle>>{
  AccountantTopic.start: startArticles,
  AccountantTopic.tariffs: tariffArticles,
  AccountantTopic.account: accountArticles,
  AccountantTopic.house: houseArticles,
  AccountantTopic.billing: billingArticles,
  AccountantTopic.receipts: receiptArticles,
  AccountantTopic.gis: gisArticles,
  AccountantTopic.errors: errorArticles,
};

String _normalize(String raw) => raw
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAll('³', '3')
    .replaceAll('²', '2')
    .replaceAll(RegExp(r't(?=[123])'), 'т')
    .replaceAllMapped(RegExp(r'(\d)[ \u00a0\u202f](?=\d{3}\b)'), (m) => m[1]!)
    .replaceAll(RegExp('[^а-яa-z0-9]+'), ' ')
    .trim();

class GuideMatch {
  final AccountantTopic topic;
  final GuideArticle article;
  final String _heading;
  final String _index;

  GuideMatch(this.topic, this.article)
    : _heading = _normalize(article.title),
      _index = _normalize(
        [
          article.title,
          article.text,
          article.example,
          article.fix,
          article.keywords,
          article.destination?.label,
        ].nonNulls.join(' '),
      );
}

final _articles = [
  for (final section in accountantGuide.entries)
    for (final item in section.value) GuideMatch(section.key, item),
];

/// Ищем во всей инструкции. Порядок слов свободный, а вставленное сообщение
/// может содержать дополнительные номер ЛС, серийный номер, месяц и сумму.
List<GuideMatch> findAccountantHelp(String raw) {
  final query = _normalize(raw);
  if (query.isEmpty) return [];
  final words = query.split(' ');
  final exact = <GuideMatch>[];
  final articles = <GuideMatch>[];
  final topics = <GuideMatch>[];
  for (final item in _articles) {
    final message = item.article.fix != null;
    if (item._heading.contains(query) ||
        (message && query.contains(item._heading))) {
      exact.add(item);
    } else if (words.every(item._index.contains)) {
      articles.add(item);
    } else if (_normalize(item.topic.title).contains(query)) {
      topics.add(item);
    }
  }
  return [...exact, ...articles, ...topics];
}
