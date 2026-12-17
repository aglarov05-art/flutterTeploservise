// dart tool/eval_pulse_intent.dart [--director] < questions.json
// One UTF-8 JSON batch per process. Plain 'dart' avoids Flutter build hook
// messages on stdout. With 'dart run', pass --verbosity=error.
import 'dart:convert';
import 'dart:io';

// Also runnable from a clean checkout with just a Dart SDK and no pub get.
// ignore: avoid_relative_lib_imports
import '../lib/services/pulse_intent.dart';

// Evaluate the entire synthetic catalog before the backend checks permissions.
// Keep in sync with app.services.reports.ai_catalog.AnalyticsKind.
const _topics = [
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

Future<void> main(List<String> args) async {
  final director = args.contains('--director');
  if (args.length != (director ? 1 : 0)) {
    stderr.writeln('Usage: dart tool/eval_pulse_intent.dart [--director]');
    exitCode = 64;
    return;
  }
  final Object? batch;
  try {
    batch = jsonDecode(await stdin.transform(utf8.decoder).join());
  } on FormatException {
    stderr.writeln('Expected UTF-8 JSON.');
    exitCode = 64;
    return;
  }
  if (batch is! List || batch.any((item) => item is! String)) {
    stderr.writeln('Expected a JSON array of strings.');
    exitCode = 64;
    return;
  }
  final results = batch.cast<String>().map((item) {
    final question = item.trim();
    final topics = director
        ? predictPulseDirectorTopics(question, _topics)
        : predictPulseTopics(question, _topics);
    return {
      'topics': topics,
      'intent': predictPulseIntent(question),
      if (director) 'records': topics.isEmpty,
      if (director) 'format': predictPulseFormat(question).name,
    };
  }).toList();
  stdout.add(utf8.encode(jsonEncode(results)));
  await stdout.flush();
}
