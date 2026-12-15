import 'package:flutter/foundation.dart';
import 'package:teploservice_flutter/services/incident_dictation.dart';

/// Сохраняет обработчики и после отмены для проверки запоздалых событий ОС.
class AiDictationFake implements IncidentDictation {
  @override
  final ValueNotifier<double> level = ValueNotifier<double>(0);

  Future<void>? permission;
  int starts = 0;
  int stops = 0;
  int cancellations = 0;
  String? denied;
  late ValueChanged<String> words;
  late VoidCallback done;

  @override
  Future<void> start({
    required ValueChanged<String> onText,
    required VoidCallback onDone,
    required ValueChanged<String> onError,
  }) async {
    starts++;
    words = onText;
    done = onDone;
    await permission;
    if (denied case final message?) onError(message);
  }

  @override
  Future<void> stop() async => stops++;

  @override
  Future<void> cancel() async => cancellations++;
}
