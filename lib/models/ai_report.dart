import '../utils/pulse_ai.dart';
import '../utils/safe_filename.dart';
import 'ai_report_labels.dart';
import 'pulse_query_result.dart';
import 'pulse_suggestion.dart';

enum AssistantFormat {
  answer('Ответ'),
  report('Отчёт'),
  memo('Служебная записка'),
  letter('Официальное письмо'),
  act('Акт'),
  certificate('Справка');

  const AssistantFormat(this.label);
  final String label;
}

class AssistantTask {
  const AssistantTask(
    this.question,
    this.format, {
    this.view = PulseQueryView.auto,
  }) : cacheable = false;

  AssistantTask.fromJson(Map json)
    : question = json['question'] as String,
      cacheable = json['cacheable'] == true,
      view = PulseQueryView.values.byName(json['view'] as String? ?? 'auto'),
      format = AssistantFormat.values.byName(json['format'] as String) {
    if (question.runes.length > limit ||
        (format == AssistantFormat.answer && question.trim().isEmpty)) {
      throw const FormatException();
    }
  }

  static const limit = PulseSuggestion.maxLength;
  static const standardReport = AssistantTask('', AssistantFormat.report);
  final String question;
  final AssistantFormat format;
  final bool cacheable;
  final PulseQueryView view;

  Map<String, String> toJson() => {
    'question': question,
    'format': format.name,
    if (view != PulseQueryView.auto) 'view': view.name,
  };
}

/// A read-only server snapshot. Only its encrypted token is sent back to
/// generate the text, even if the user spends several minutes checking figures.
class AiReportPreview {
  /// A search response can contain an aggregate without a generation snapshot.
  /// Its continuation belongs to /search and cannot authorize /direct actions.
  AiReportPreview.fromSearch(Map json)
    : allOrganizations = false,
      title =
          json['local_result']['title'] as String? ??
          json['title'] as String? ??
          'Показатели',
      period = json['period'] as String? ?? '',
      preparedAt =
          DateTime.tryParse(json['prepared_at'] as String? ?? '') ??
          DateTime.now(),
      localLabels = Map<String, String>.unmodifiable(
        json['local_labels'] as Map? ?? const {},
      ),
      localAnswer = json['answer'] as String,
      suggestions = const [],
      queryResult = PulseQueryResult.fromJson(json['local_result'] as Map),
      hasData =
          json['has_data'] as bool? ??
          (json['local_result']['rows'] as List).isNotEmpty,
      metrics = const {},
      notes = const [],
      localSearchContinuation = null,
      localRecords = const [],
      localTotal = 0,
      nextOffset = null,
      assistant = null,
      organizationFunction = null,
      topics = const [],
      snapshot = null,
      unavailable = null;

  AiReportPreview.fromJson(Map<String, dynamic> json)
    : allOrganizations = json['all_organizations'] == true,
      title = json['title'] as String,
      topics = List<String>.unmodifiable(json['topics'] as List? ?? const []),
      assistant = json['assistant'] == null
          ? null
          : AssistantTask.fromJson(json['assistant'] as Map),
      period = json['period'] as String,
      metrics = Map<String, String>.unmodifiable(json['metrics'] as Map),
      localLabels = Map<String, String>.unmodifiable(
        json['local_labels'] as Map? ?? const {},
      ),
      queryResult = json['local_result'] == null
          ? null
          : PulseQueryResult.fromJson(json['local_result'] as Map),
      localAnswer = json['local_answer'] as String? ?? '',
      suggestions = PulseSuggestion.parse(json),
      localSearchContinuation = json['all_organizations'] == true
          ? null
          : (json['local_search_continuation'] as String?)?.trim(),
      localRecords = List.unmodifiable(
        (json['local_records'] as List? ?? const []).cast<Map>().map(
          Map<String, String>.unmodifiable,
        ),
      ),
      localTotal = json['local_total'] as int? ?? 0,
      nextOffset = json['next_offset'] as int?,
      organizationFunction = json['organization_function'] as String?,
      notes = List<String>.unmodifiable(json['notes'] as List),
      hasData = json['has_data'] as bool,
      preparedAt = DateTime.parse(json['prepared_at'] as String),
      snapshot = json['snapshot'] as String?,
      unavailable = pulseAiStatus(json['unavailable'] as String?) {
    // Общая сводка доступна только для чтения. Она не может выдавать
    // токен генерации или открывать инструменты поиска текущей организации.
    if (allOrganizations) {
      if (snapshot != null ||
          queryResult != null ||
          unavailable != null ||
          (hasData &&
              metrics.isEmpty &&
              localAnswer.isEmpty &&
              localRecords.isEmpty)) {
        throw const FormatException();
      }
    } else if (hasData &&
        (metrics.isEmpty ||
            (unavailable == null && (snapshot == null || snapshot!.isEmpty)))) {
      throw const FormatException();
    }
    if (queryResult case final query?) {
      if (localAnswer.trim().isEmpty ||
          localTotal != 0 ||
          (hasData && (query.clarify != null || query.rows.isEmpty))) {
        throw const FormatException();
      }
    }
    if (localRecords.length > localTotal ||
        localRecords.any((record) => record.isEmpty) ||
        (nextOffset != null &&
            ((!allOrganizations && !hasLocalSearch && localRecords.isEmpty) ||
                nextOffset! < 1 ||
                nextOffset! >= localTotal))) {
      throw const FormatException();
    }
  }

  final bool allOrganizations;
  final String title;
  final List<String> topics;
  final AssistantTask? assistant;
  final String period;
  final Map<String, String> metrics;

  /// Настоящие названия используются только на устройстве.
  final Map<String, String> localLabels;

  /// Записи из БД не входят в обычный экспорт, историю и запросы к Google.
  /// Выгрузка списка требует отдельного подтверждения администратора.
  final String localAnswer;
  final List<PulseSuggestion> suggestions;
  final PulseQueryResult? queryResult;
  final String? localSearchContinuation;
  bool get hasLocalSearch => localSearchContinuation?.isNotEmpty == true;
  final List<Map<String, String>> localRecords;
  final int localTotal;
  final int? nextOffset;
  final String? organizationFunction;
  final List<String> notes;
  final bool hasData;
  final DateTime preparedAt;
  final String? snapshot;
  final String? unavailable;

  /// Одна и та же подпись в приложении, копии, PDF и системном меню.
  String get displayTitle {
    if (allOrganizations) return title;
    final role = switch (organizationFunction) {
      'uk' => 'УК',
      'rso' => 'РСО',
      'both' => 'УК + РСО',
      _ => null,
    };
    if (role == null) return title;
    // В заголовках инцидентов сервер уже указывает УК.
    final subject = title.replaceFirst('Инциденты $role за ', 'Инциденты за ');
    return '$role — $subject';
  }

  String get documentTitle => '$displayTitle · $period';

  // Два разных объекта с одинаковым названием должны остаться в таблице.
  late final List<MapEntry<String, String>> displayMetrics = List.unmodifiable(
    metrics.entries.map(
      (row) => MapEntry(
        restoreReportLabels(row.key, localLabels),
        restoreReportLabels(row.value, localLabels),
      ),
    ),
  );
  late final List<String> displayNotes = List.unmodifiable(
    notes.map((note) => restoreReportLabels(note, localLabels)),
  );

  String get preparedLabel {
    final t = preparedAt.toUtc().add(const Duration(hours: 3));
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${pad(t.day)}.${pad(t.month)}.${t.year} · ${pad(t.hour)}:${pad(t.minute)} МСК';
  }
}

enum AiReportStyle {
  brief('Кратко'),
  analysis('С анализом');

  const AiReportStyle(this.label);
  final String label;
}

class AiReportResult {
  AiReportResult.fromJson(Map<String, dynamic> json)
    : text = json['text'] as String,
      continuation = json['continuation'] as String?,
      question = json['question'] as String?,
      format = json['format'] == null
          ? null
          : AssistantFormat.values.byName(json['format'] as String),
      style = AiReportStyle.values.byName(json['style'] as String),
      provider = json['provider'] is String ? json['provider'] as String : '',
      resultSource =
          json['result_source'] as String? ??
          (json['provider'] == 'local' ? 'local_fallback' : 'ai'),
      analysisAvailable =
          json['analysis_available'] as bool? ?? (json['provider'] != 'local'),
      warnings = List<String>.unmodifiable(
        (json['warnings'] as List).cast<String>().map(pulseAiMessage),
      ) {
    if (text.trim().isEmpty ||
        (provider != 'google_chromium' && provider != 'local')) {
      throw const FormatException();
    }
  }

  AiReportResult._withFormat(AiReportResult result, this.format)
    : text = result.text,
      continuation = result.continuation,
      question = result.question,
      style = result.style,
      provider = result.provider,
      resultSource = result.resultSource,
      analysisAvailable = result.analysisAvailable,
      warnings = result.warnings;

  /// Формат согласован с пользователем при предпросмотре. Уточнения
  /// всегда запрашивают ответ, даже если исходной задачей был документ.
  AiReportResult forPreview(AiReportPreview preview, {bool followUp = false}) {
    final selected = followUp
        ? AssistantFormat.answer
        : preview.assistant?.format;
    return selected == format
        ? this
        : AiReportResult._withFormat(this, selected);
  }

  static const _localFallbackNote =
      'Текстовый анализ ИИ недоступен. Показаны локальные показатели отчёта.';
  static final _localFallbackPattern = RegExp(
    r'локальн\w*\s+показател|без\s+(?:текстового\s+)?анализа\s+ии|анализ\w*\s+(?:ии\s+)?недоступ',
    caseSensitive: false,
  );

  /// Ответ сервиса до подстановки адресов.
  final String text;
  final String? continuation;
  final String? question;
  final AssistantFormat? format;
  final AiReportStyle style;
  final String provider;
  final String resultSource;
  final bool analysisAvailable;
  final List<String> warnings;

  bool get isQueryDocument =>
      provider == 'local' && resultSource == 'local' && analysisAvailable;

  bool get isLocalFallback =>
      (provider == 'local' && !isQueryDocument) ||
      resultSource == 'local_fallback' ||
      !analysisAvailable;

  String displayText(AiReportPreview preview) =>
      restoreReportLabels(text, preview.localLabels);

  String pdfFileName(AiReportPreview preview) => fileName(preview, 'pdf');

  String fileName(AiReportPreview preview, String extension) {
    // Фактический интервал из снимка учитывает незавершённую смену и
    // неполный месяц. Сокращаем только подписи, оставляя обе границы.
    final interval = preview.period
        .replaceAll(' (МСК)', preview.period.contains(':') ? ' МСК' : '')
        .replaceAll(':', '-')
        .replaceAll(' — ', '–')
        .replaceAll('неполный период', 'неполный')
        .replaceAll(' на конец периода', '')
        .replaceAll('месяцев с данными ', 'данные за ');
    return safeFileName(
      '${preview.displayTitle} — $interval — ${format?.label ?? preview.assistant?.format.label ?? style.label}.$extension',
    );
  }

  String forClipboard(AiReportPreview preview, String? scope) {
    final body = displayText(preview);
    if (isQueryDocument) return [body, ...warnings].join('\n');
    final includeLocalNote =
        isLocalFallback &&
        !_localFallbackPattern.hasMatch(body) &&
        !warnings.any(_localFallbackPattern.hasMatch);
    final footer = [if (includeLocalNote) _localFallbackNote, ...warnings];
    return [
      preview.displayTitle,
      preview.period,
      ?scope,
      if ((format ?? preview.assistant?.format) == AssistantFormat.answer)
        question ?? preview.assistant!.question,
      '',
      body,
      if (footer.isNotEmpty) ...['', ...footer],
    ].join('\n');
  }
}
