import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text_web.dart';
import 'package:web/web.dart' as web;

import 'incident_dictation.dart' show IncidentDictation;

IncidentDictation createBrowserDictation() => _BrowserDictation();

/// В Web Speech API разрешение запрашивает start, а hasPermission плагина
/// проверяет лишь наличие API. Сохраняем состояние подключения до onstart.
class _BrowserDictation implements IncidentDictation {
  static const _unavailable =
      'Этот браузер не поддерживает распознавание речи. Введите текст вручную.';
  static const _permission =
      'Разрешите сайту доступ к микрофону в настройках браузера или введите текст вручную.';

  // Web Speech API не сообщает громкость. Не запрашиваем второй аудиопоток.
  @override
  final level = ValueNotifier<double>(0);

  SpeechToTextPlugin? _speech;
  Completer<void>? _started;
  Timer? _deadline;
  bool _stopping = false;
  void Function(String?)? _finish;

  @override
  Future<void> start({
    required ValueChanged<String> onText,
    required VoidCallback onDone,
    required ValueChanged<String> onError,
  }) async {
    if (_speech != null) return onError('Микрофон занят. Повторите попытку.');
    if (!web.window.isSecureContext) {
      return onError(
        'Откройте сайт по HTTPS для диктовки или введите текст вручную.',
      );
    }
    if (!SpeechToTextPlugin.supported) return onError(_unavailable);

    // У каждой записи свой распознаватель. Поздние события после abort
    // не могут попасть в другой инцидент или диалог WhatsApp.
    final speech = _speech = SpeechToTextPlugin();
    final started = _started = Completer<void>();
    void finish(String? message) {
      if (_speech != speech) return;
      unawaited(cancel());
      if (message == null) {
        onDone();
      } else {
        onError(message);
      }
    }

    _finish = finish;
    try {
      final ready = await speech.initialize();
      if (_speech != speech) return;
      if (!ready) return finish(_unavailable);
      speech.onError = (json) {
        final error = SpeechRecognitionError.fromJson(jsonDecode(json));
        finish(switch (error.errorMsg) {
          'not-allowed' || 'service-not-allowed' => _permission,
          'audio-capture' =>
            'Проверьте, подключён ли микрофон и свободен ли он.',
          'language-not-supported' =>
            'Браузер не поддерживает распознавание русской речи.',
          'network' =>
            'Для распознавания речи проверьте подключение к интернету.',
          'no-speech' => 'Не удалось расслышать слова. Попробуйте ещё раз.',
          _ =>
            'Не удалось распознать речь. Повторите попытку или введите текст вручную.',
        });
      };
      speech.onStatus = (status) {
        if (status == 'listening' && !started.isCompleted) {
          started.complete();
          _deadline?.cancel();
          _deadline = Timer(const Duration(minutes: 2), stop);
        } else if (status == 'notListening' || status == 'doneNoResult') {
          // В web-плагине все результаты промежуточные вплоть до onend.
          finish(null);
        }
      };
      speech.onTextRecognition = (json) {
        final result = SpeechRecognitionResult.fromJson(jsonDecode(json));
        if (result.recognizedWords.trim().isNotEmpty) {
          onText(result.recognizedWords.trim());
        }
      };
      _deadline = Timer(const Duration(seconds: 45), () => finish(_permission));
      if (!await speech.listen(localeId: 'ru-RU')) return finish(_unavailable);
      await started.future;
    } catch (_) {
      finish(_unavailable);
    }
  }

  @override
  Future<void> stop() async {
    final speech = _speech;
    if (speech == null || _stopping) return;
    _stopping = true;
    final finish = _finish!;
    _deadline?.cancel();
    _deadline = Timer(const Duration(seconds: 3), () => finish(null));
    try {
      await speech.stop();
    } catch (_) {
      finish('Запись прервана. Проверьте текст.');
    }
  }

  @override
  Future<void> cancel() async {
    final speech = _speech;
    if (speech == null) return;
    _speech = null;
    _stopping = false;
    _finish = null;
    _deadline?.cancel();
    if (!_started!.isCompleted) _started!.complete();
    _started = null;
    speech.onError = null;
    speech.onStatus = null;
    speech.onTextRecognition = null;
    try {
      await speech.cancel();
    } catch (_) {
      // Браузер мог уже отключить микрофон при закрытии вкладки.
    }
  }
}
