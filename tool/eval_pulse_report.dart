// dart tool/eval_pulse_report.dart < synthetic-director.jsonl > rendered.jsonl
// Only synthetic traces from scripts/pulse_eval/director.py. No API calls.
import 'dart:convert';
import 'dart:io';

// ignore: avoid_relative_lib_imports
import '../lib/models/ai_report.dart';

final _unresolved = RegExp(
  r'\[скрыто\]|Жилец\s+\d+|(?:[Дд]ом(?:а|у|е|ом|ов|ах)?|[Кк]отельн(?:ая|ой|ую|ые|ых)|УК)\s+[«"]?[А-ЯЁ](?![а-яА-ЯЁё])',
);

Map<String, dynamic> renderPulseTrace(Map<String, dynamic> trace) {
  final task = trace['case'] as Map;
  if (task['synthetic'] != true || task['channel'] != 'director') {
    throw const FormatException('Synthetic director traces only');
  }
  if (trace['preview'] == null) {
    return {'id': task['id'], 'skipped': true, 'status': trace['status']};
  }
  final raw = trace['preview'] as Map;
  final preview = AiReportPreview.fromJson({
    ...raw,
    // The evaluator discards the encrypted snapshot before saving the trace.
    if (raw['has_data'] == true && raw['unavailable'] == null)
      'snapshot': 'offline-only',
  });
  final answer = trace['answer'];
  final report = answer == null
      ? null
      : AiReportResult.fromJson(
          answer as Map<String, dynamic>,
        ).forPreview(preview);
  final metrics = [
    for (final e in preview.displayMetrics) [e.key, e.value],
  ];
  final text = report?.displayText(preview);
  final direct = (task['kind'] ?? 'direct') == 'direct';
  final expectedFormat =
      task['format'] ?? (direct ? trace['predicted']['format'] : null);
  final format = report?.format?.name ?? preview.assistant?.format.name;
  final visible = [
    ?text,
    preview.localAnswer,
    for (final record in preview.localRecords) ...record.values,
    for (final row in metrics) ...row,
    ...preview.displayNotes,
  ];
  final flags = <String>[
    if (format != expectedFormat) 'format',
    if ((preview.nextOffset ?? preview.localTotal) !=
        preview.localRecords.length)
      'page',
    if (visible.any(_unresolved.hasMatch)) 'unresolved_label',
  ];
  return {
    'id': task['id'],
    'title': preview.displayTitle,
    'period': preview.period,
    'format': format,
    'local_answer': preview.localAnswer,
    'local_records': preview.localRecords,
    'text': text,
    'metrics': metrics,
    'notes': preview.displayNotes,
    'flags': flags,
  };
}

Future<void> main() async {
  var lineNumber = 0;
  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    lineNumber++;
    if (line.trim().isEmpty) continue;
    try {
      final result = renderPulseTrace(jsonDecode(line) as Map<String, dynamic>);
      stdout.writeln(jsonEncode(result));
      if ((result['flags'] as List?)?.isNotEmpty == true) exitCode = 1;
    } catch (error) {
      stderr.writeln(
        'Invalid synthetic trace at line $lineNumber (${error.runtimeType}).',
      );
      exitCode = 65;
      return;
    }
  }
}
