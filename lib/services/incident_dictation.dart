import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../utils/platform_info.dart';
import 'incident_dictation_stub.dart'
    if (dart.library.js_interop) 'incident_dictation_web.dart';

abstract interface class IncidentDictation {
  /// Уровень от 0 до 1 для индикатора микрофона во время диктовки.
  ValueListenable<double> get level;

  /// Каждое обновление заменяет весь текст текущей записи.
  Future<void> start({
    required ValueChanged<String> onText,
    required VoidCallback onDone,
    required ValueChanged<String> onError,
  });

  /// Запросить финальную расшифровку. Завершение приходит через onDone.
  Future<void> stop();

  /// Сразу отключить обработчики, в том числе при запросе разрешения.
  Future<void> cancel();
}

// На телефоне плагин сохраняет обработчики первого успешного initialize на всё время
// работы приложения, даже если изменились экран или контейнер Riverpod.
final IncidentDictation _dictation = kIsWeb
    ? createBrowserDictation()
    : _DeviceDictation();
final incidentDictationProvider = Provider<IncidentDictation>(
  (ref) => _dictation,
);

class _Recording {
  _Recording(this.onText, this.onDone, this.onError);

  final ValueChanged<String> onText;
  final VoidCallback onDone;
  final ValueChanged<String> onError;
  final id = Object();
  bool started = false;
  bool listening = false;
  bool finishing = false;
  Timer? deadline;
}

class _DeviceDictation implements IncidentDictation {
  static const _unavailable =
      'Распознавание речи недоступно. Введите текст вручную.';
  static const _permission =
      'Разрешите доступ к микрофону и распознаванию речи в настройках устройства.';
  static const _busy = 'Микрофон занят. Повторите попытку.';
  final _speech = SpeechToText();
  final _level = ValueNotifier<double>(0);
  _Recording? _current;

  @override
  ValueListenable<double> get level => _level;

  // Не запускаем следующую запись до завершения предыдущего вызова плагина.
  Future<void>? _pending;

  Future<void> _enqueue(Future<void> Function() action) {
    final previous = _pending ?? Future<void>.value();
    final call = _pending = previous.then((_) => action());
    return call.whenComplete(() {
      if (_pending == call) _pending = null;
    });
  }

  @override
  Future<void> start({
    required ValueChanged<String> onText,
    required VoidCallback onDone,
    required ValueChanged<String> onError,
  }) async {
    if (!AppPlatform.isMobile && !AppPlatform.isMacOS && !AppPlatform.isWindows) {
      return onError(_unavailable);
    }
    if (_current != null) return onError(_busy);
    final recording = _current = _Recording(onText, onDone, onError);
    return _enqueue(() => _start(recording.id));
  }

  Future<void> _start(Object id) async {
    if (_current?.id != id) return;
    try {
      final ready = await _speech.initialize(
        options: [SpeechToText.androidNoBluetooth],
        onStatus: _onStatus,
        onError: (error) => _onError(error.errorMsg),
      );
      if (_current?.id != id) return;
      final permitted = await _speech.hasPermission;
      final recording = _current;
      if (recording == null || recording.id != id) return;
      if (!ready || !permitted) {
        return _finish(recording, permitted ? _unavailable : _permission);
      }
      recording.started = true;
      await _speech
          .listen(
            listenOptions: SpeechListenOptions(
              localeId: 'ru_RU',
              listenMode: ListenMode.dictation,
              autoPunctuation: true,
              pauseFor: const Duration(seconds: 6),
            ),
            onResult: _resultListener(id),
            onSoundLevelChange: _levelListener(id),
          )
          .timeout(const Duration(seconds: 8));
      // Подтверждение микрофона иногда приходит позже возврата listen.
      // При отказе ОС вызов может завершиться без ошибки и без записи.
      if (_current == recording && !recording.listening) {
        recording.deadline = Timer(
          const Duration(seconds: 2),
          () => _finish(recording, _busy),
        );
      }
    } catch (_) {
      final recording = _current;
      if (recording != null && recording.id == id) {
        _finish(recording, _unavailable);
      }
    }
  }

  // Сам плагин держит последний слушатель до следующего listen. Не захватываем
  // здесь контроллеры экрана и не принимаем результаты отменённой записи.
  SpeechResultListener _resultListener(Object id) => (result) {
    final recording = _current;
    if (recording == null || recording.id != id || !recording.listening) return;
    final words = result.recognizedWords.trim();
    if (words.isNotEmpty) recording.onText(words);
    if (result.finalResult) _finish(recording);
  };

  SpeechSoundLevelChange _levelListener(Object id) => (double value) {
    final recording = _current;
    if (recording == null ||
        recording.id != id ||
        !recording.listening ||
        recording.finishing) {
      return;
    }
    // iOS вычисляет 20 log10(RMS) по PCM, Android отдаёт onRmsChanged
    // распознавателя. Шкалы подобраны для индикации обычной речи.
    final normalized = AppPlatform.isIOS || AppPlatform.isMacOS ? (value + 60) / 50 : value / 12;
    _level.value = normalized.isFinite ? normalized.clamp(0.0, 1.0) : 0;
  };

  void _onStatus(String status) {
    final recording = _current;
    if (recording == null || !recording.started) return;
    if (status == SpeechToText.listeningStatus && !recording.listening) {
      recording.listening = true;
      recording.deadline?.cancel();
      recording.deadline = Timer(const Duration(minutes: 2), () {
        if (_current == recording) unawaited(stop());
      });
    } else if (recording.listening &&
        (status == SpeechToText.notListeningStatus ||
            status == SpeechToText.doneStatus)) {
      _waitForFinal(recording);
    }
  }

  void _onError(String code) {
    final recording = _current;
    if (recording == null || !recording.started) return;
    _finish(recording, switch (code) {
      'error_no_match' || 'error_speech_timeout' => null,
      'error_permission' ||
      'error_speech_recognizer_request_not_authorized' => _permission,
      'error_busy' || 'error_speech_recognizer_already_active' => _busy,
      'error_language_not_supported' ||
      'error_language_unavailable' ||
      'error_assets_not_installed' =>
        'На устройстве недоступно распознавание русской речи.',
      'error_network' || 'error_network_timeout' =>
        'Для распознавания речи проверьте подключение к интернету.',
      _ => _unavailable,
    });
  }

  // Android может прислать doneNoResult при остановке до первой расшифровки.
  // Дожидаемся результата, даже если уже получили статус завершения.
  void _waitForFinal(_Recording recording) {
    if (recording.finishing) return;
    recording.finishing = true;
    _level.value = 0;
    recording.deadline?.cancel();
    recording.deadline = Timer(
      const Duration(seconds: 3),
      () => _finish(recording),
    );
  }

  @override
  Future<void> stop() async {
    final recording = _current;
    if (recording == null || recording.finishing) return;
    if (!recording.listening) return _finish(recording);
    _waitForFinal(recording);
    return _enqueue(() async {
      if (_current != recording) return;
      try {
        await _speech.stop().timeout(const Duration(seconds: 3));
      } catch (_) {
        _finish(recording, _unavailable);
      }
    });
  }

  void _finish(_Recording recording, [String? error]) {
    if (_current != recording) return;
    unawaited(cancel());
    if (error == null) {
      recording.onDone();
    } else {
      recording.onError(error);
    }
  }

  @override
  Future<void> cancel() async {
    final recording = _current;
    _current = null;
    _level.value = 0;
    recording?.deadline?.cancel();
    if (recording == null || !recording.started) return;
    return _enqueue(() async {
      try {
        await _speech.cancel().timeout(const Duration(seconds: 3));
      } catch (_) {
        // Экран закрыт, запоздалые события записи уже отключены.
      }
    });
  }
}
