/// Suggestions are plain questions. Edits are applied to the original spans,
/// even if an edited value is identical to a different parameter's value.
class PulseSuggestion {
  const PulseSuggestion._(this.question, this.parameters);
  static const maxLength = 500;
  final String question;
  final List<SuggestionParameter> parameters;

  static List<PulseSuggestion> parse(Map response) {
    final results = <String, PulseSuggestion>{};
    void add(Object? text, Object? fields) {
      if (text is! String || results.length >= 10) return;
      final question = text.trim();
      if (question.isEmpty || question.runes.length > maxLength) return;
      results.putIfAbsent(
        question,
        () => PulseSuggestion._(question, _parameters(question, fields)),
      );
    }

    if (response['suggestions'] case List entries) {
      for (final entry in entries.whereType<Map>()) {
        add(entry['question'], entry['parameters']);
      }
    }
    if (response['options'] case List options) {
      for (final option in options) {
        add(option, null);
      }
    }
    return List.unmodifiable(results.values);
  }

  static List<SuggestionParameter> _parameters(String question, Object? raw) {
    if (raw is! List || raw.length > 10) return const [];
    final fields = <SuggestionParameter>[];
    for (final entry in raw) {
      if (entry is! Map) return const [];
      final label = entry['label'];
      final value = entry['value'];
      final kind = entry['kind'];
      if (label is! String ||
          label.trim().isEmpty ||
          value is! String ||
          value.trim().isEmpty ||
          kind is! String ||
          !const {'choice', 'number', 'text'}.contains(kind)) {
        return const [];
      }
      final start = question.indexOf(value);
      if (start < 0 || question.lastIndexOf(value) != start) return const [];
      final choices = entry['choices'];
      final values = <String>{
        value,
        if (choices is List)
          for (final option in choices.whereType<String>())
            if (option.trim().isNotEmpty && option.runes.length <= maxLength)
              option.trim(),
      };
      fields.add(
        SuggestionParameter._(
          start,
          label,
          value,
          kind,
          List.unmodifiable(values),
          entry['decimals'] is int ? entry['decimals'] : null,
          entry['minimum'] is int ? entry['minimum'] : null,
          entry['maximum'] is int ? entry['maximum'] : null,
        ),
      );
    }
    fields.sort((a, b) => a.start.compareTo(b.start));
    for (var i = 1; i < fields.length; i++) {
      if (fields[i].start < fields[i - 1].end) return const [];
    }
    return List.unmodifiable(fields);
  }

  String render(List<String> values) {
    final result = StringBuffer();
    var start = 0;
    for (final (index, field) in parameters.indexed) {
      final value = values[index].trim();
      result
        ..write(question.substring(start, field.start))
        ..write(
          field.kind == 'number' &&
                  field.decimals != null &&
                  field.error(value) == null
              ? value.replaceAll(RegExp(r'\s'), '')
              : value,
        );
      start = field.end;
    }
    return (result..write(question.substring(start))).toString().trim();
  }
}

class SuggestionParameter {
  const SuggestionParameter._(
    this.start,
    this.label,
    this.value,
    this.kind,
    this.choices,
    this.decimals,
    this.minimum,
    this.maximum,
  );
  final int start;
  final String label;
  final String value;
  final String kind;
  final List<String> choices;
  final int? decimals, minimum, maximum;
  int get end => start + value.length;

  static final _number = RegExp(
    r'^[-+]?\d+(?:[ \u00a0\u202f]\d{3})*(?:[.,]\d+)?$',
  );

  String? error(String text) {
    if (text.trim().isEmpty) return 'Укажите значение';
    if (kind != 'number') return null;
    if (!_number.hasMatch(text.trim())) return 'Введите число';
    final normalized = text.replaceAll(RegExp(r'\s'), '').replaceAll(',', '.');
    final n = num.tryParse(normalized);
    if (n == null || !n.isFinite) return 'Введите число';
    if (minimum != null && n < minimum!) {
      return 'Минимальное значение — $minimum';
    }
    if (maximum != null && n > maximum!) {
      return 'Максимальное значение — $maximum';
    }
    if (decimals != null) {
      if (normalized.startsWith('+') || normalized.startsWith('-')) {
        return 'Введите число без знака';
      }
      final parts = normalized.split('.');
      if (parts.first.length > 12) return 'Не более 12 цифр до запятой';
      if (parts.length > 1 && parts.last.length > decimals!) {
        return decimals == 0
            ? 'Введите целое число'
            : 'После запятой допускается до $decimals знаков';
      }
    }
    return null;
  }
}
