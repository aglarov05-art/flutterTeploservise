import 'package:intl/intl.dart';

/// The wire values are also used by the assistant's optional view selector.
enum PulseQueryView {
  auto('Авто'),
  number('Число'),
  table('Таблица'),
  bar('Столбцы'),
  line('Линия'),
  pie('Круговая'),
  list('Список');

  const PulseQueryView(this.label);
  final String label;
}

enum PulseQueryKind { scalar, table, series, records, clarify }

enum QueryMode {
  off('Без модели'),
  local('Локальная модель Ollama'),
  external('Внешний сервис Gemini'),
  chromium('Режим ИИ Google · автоматически');

  const QueryMode(this.label);
  final String label;

  static QueryMode? parse(Object? name) =>
      values.where((mode) => mode.name == name).firstOrNull;

  bool get manual => this == local || this == external;
}

class QueryColumn {
  QueryColumn.fromJson(Map json)
    : id = json['id'] as String,
      label = json['label'] as String,
      type = json['type'] as String,
      unit = json['unit'] as String? {
    if (id.isEmpty || label.trim().isEmpty || type.isEmpty) {
      throw const FormatException();
    }
  }

  final String id;
  final String label;
  final String type;
  final String? unit;

  bool get measure => id.startsWith('m');
}

class QueryClarification {
  QueryClarification.fromJson(Map json)
    : question = json['question'] as String,
      options = _questions(json['options'] as List?),
      mode = json['needs_llm'] == true
          ? QueryMode.parse(json['mode']) ?? QueryMode.off
          : QueryMode.off {
    if (question.trim().isEmpty) throw const FormatException();
  }

  final String question;
  final List<String> options;
  final QueryMode mode;
}

List<String> _questions(List? json) {
  final values = List<String>.unmodifiable(json ?? const []);
  if (values.length > 10 ||
      values.any((text) => text.trim().isEmpty || text.runes.length > 500)) {
    throw const FormatException();
  }
  return values;
}

List<List<T>> _matrix<T>(List json) =>
    List.unmodifiable(json.map((row) => List<T>.unmodifiable(row as List)));

/// Values are only used to order the table and draw charts. The server
/// supplies the corresponding localized labels, precision and units.
class PulseQueryResult {
  factory PulseQueryResult.fromJson(Map json) {
    try {
      return PulseQueryResult._(json);
    } on TypeError {
      throw const FormatException();
    } on ArgumentError {
      throw const FormatException();
    }
  }

  PulseQueryResult._(Map json)
    : kind = PulseQueryKind.values.byName(json['kind'] as String),
      view = PulseQueryView.values.byName(json['view'] as String),
      columns = List.unmodifiable(
        (json['columns'] as List).cast<Map>().map(QueryColumn.fromJson),
      ),
      rows = _matrix(json['rows'] as List),
      displayRows = _matrix(json['display_rows'] as List),
      counted = json['coverage']['counted'] as int,
      missing = json['coverage']['missing'] as int,
      field = json['coverage']['field'] as String,
      explanation = List<String>.unmodifiable(json['explanation'] as List),
      followups = _questions(json['followups'] as List?),
      reformulation = json['plan_source'] == 'chromium'
          ? (json['reformulation'] as String?)?.trim()
          : null,
      clarify = json['clarify'] == null
          ? null
          : QueryClarification.fromJson(json['clarify'] as Map),
      planToken = json['plan_token'] as String?,
      logId = json['log_id'] as int?,
      totalRows = json['total_rows'] as int? ?? (json['rows'] as List).length,
      containsPii = json['contains_pii'] == true {
    final clarification = kind == PulseQueryKind.clarify;
    if (columns.length > 7 ||
        columns.map((col) => col.id).toSet().length != columns.length ||
        rows.length > 1000 ||
        rows.length != displayRows.length ||
        rows.any((row) => row.length != columns.length) ||
        displayRows.any((row) => row.length != columns.length) ||
        rows
            .expand((row) => row)
            .any(
              (value) =>
                  value != null &&
                  value is! bool &&
                  value is! String &&
                  (value is! num || !value.isFinite),
            ) ||
        totalRows < rows.length ||
        counted < 0 ||
        missing < 0 ||
        (logId != null && logId! <= 0) ||
        planToken?.isEmpty == true ||
        clarification != (clarify != null) ||
        clarification != columns.isEmpty ||
        (clarification && rows.isNotEmpty) ||
        (kind == PulseQueryKind.scalar && rows.length != 1) ||
        (view == PulseQueryView.number && kind != PulseQueryKind.scalar)) {
      throw const FormatException();
    }
  }

  final PulseQueryKind kind;
  final PulseQueryView view;
  final List<QueryColumn> columns;
  final List<List<Object?>> rows;
  final List<List<String>> displayRows;
  final int counted;
  final int missing;
  final String field;
  final List<String> explanation;
  final List<String> followups;
  final String? reformulation;
  final QueryClarification? clarify;
  final String? planToken;
  final int? logId;
  final int totalRows;
  final bool containsPii;

  static final _count = NumberFormat.decimalPattern('ru');

  String get coverageLabel => [
    if (field.isNotEmpty) field,
    'Учтено ${_count.format(counted)}',
    'Без значения ${_count.format(missing)}',
  ].join(' · ');
}
