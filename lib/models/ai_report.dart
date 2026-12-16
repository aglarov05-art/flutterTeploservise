import '../utils/safe_filename.dart';
import 'ai_report_labels.dart';

/// A read-only server snapshot. Only its encrypted token is sent back to
/// generate the text, even if the user spends several minutes checking figures.
class AiReportPreview {
  AiReportPreview.fromJson(Map<String, dynamic> json)
    : title = json['title'] as String,
      period = json['period'] as String,
      metrics = Map<String, String>.unmodifiable(json['metrics'] as Map),
      localLabels = Map<String, String>.unmodifiable(
        json['local_labels'] as Map? ?? const {},
      ),
      organizationFunction = json['organization_function'] as String?,
      notes = List<String>.unmodifiable(json['notes'] as List),
      hasData = json['has_data'] as bool,
      preparedAt = DateTime.parse(json['prepared_at'] as String),
      snapshot = json['snapshot'] as String?,
      unavailable = json['unavailable'] as String? {
    if (hasData &&
        (metrics.isEmpty ||
            (unavailable == null && (snapshot == null || snapshot!.isEmpty)))) {
      throw const FormatException();
    }
  }

  final String title;
  final String period;
  final Map<String, String> metrics;

  /// Настоящие названия используются только на устройстве.
  final Map<String, String> localLabels;
  final String? organizationFunction;
  final List<String> notes;
  final bool hasData;
  final DateTime preparedAt;
  final String? snapshot;
  final String? unavailable;

  /// Одна и та же подпись в приложении, копии, PDF и системном меню.
  String get displayTitle {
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
      style = AiReportStyle.values.byName(json['style'] as String),
      warnings = List<String>.unmodifiable(json['warnings'] as List) {
    if (text.trim().isEmpty || json['provider'] != 'google_chromium') {
      throw const FormatException();
    }
  }

  /// Ответ сервиса до подстановки адресов.
  final String text;
  final AiReportStyle style;
  final List<String> warnings;

  String displayText(AiReportPreview preview) =>
      restoreReportLabels(text, preview.localLabels);

  String pdfFileName(AiReportPreview preview) {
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
      '${preview.displayTitle} — $interval — ${style.label}.pdf',
    );
  }

  String forClipboard(AiReportPreview preview, String? scope) => [
    preview.displayTitle,
    preview.period,
    ?scope,
    '',
    displayText(preview),
    if (warnings.isNotEmpty) ...['', ...warnings],
  ].join('\n');
}
