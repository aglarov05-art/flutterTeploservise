import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/ai_report.dart';
import '../services/base_api_service.dart';
import '../services/pulse_microphone.dart';
import '../services/pulse_voice_service.dart';
import '../services/tenant_service.dart';
import 'incident_ai_dictation.dart';

class PulseVoiceInput extends ConsumerStatefulWidget {
  const PulseVoiceInput({
    super.key,
    required this.controller,
    required this.serverVoice,
    this.guidance,
    required this.enabled,
    required this.pickVoice,
    required this.onRecording,
    required this.onChanged,
  });

  final TextEditingController controller;
  final bool serverVoice;
  final String? guidance;
  final bool enabled;
  final Future<PlatformFile?> Function() pickVoice;
  final ValueChanged<bool> onRecording;
  final VoidCallback onChanged;

  @override
  ConsumerState<PulseVoiceInput> createState() => _PulseVoiceInputState();
}

class _PulseVoiceInputState extends ConsumerState<PulseVoiceInput> {
  CancelToken? _token;
  PulseMicrophone? _mic;
  int? _seconds;
  String? _error;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: () {
        if (_mic != null) _cancel();
      },
    );
  }

  @override
  void didUpdateWidget(PulseVoiceInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled ||
        !widget.serverVoice ||
        widget.controller != oldWidget.controller) {
      _cancel();
    }
  }

  void _cancel() {
    _token?.cancel();
    _mic?.cancel();
  }

  @override
  void dispose() {
    _cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _input({required bool live}) async {
    if (!widget.enabled || !widget.serverVoice || _token != null) return;
    FocusScope.of(context).unfocus();
    final token = CancelToken();
    final session = TenantService.sessionGeneration;
    final dio = ref.read(dioProvider);
    bool active() =>
        mounted &&
        !token.isCancelled &&
        widget.enabled &&
        widget.serverVoice &&
        session == TenantService.sessionGeneration;
    setState(() {
      _token = token;
      _error = null;
    });
    widget.onRecording(true);
    try {
      final PlatformFile? file;
      if (live) {
        final mic = _mic = PulseMicrophone(ref.read(pulseRecorderFactory)());
        file = await mic.record((seconds) {
          if (!active()) return mic.cancel();
          setState(() => _seconds = seconds);
        });
        if (!active()) return;
        setState(() {
          _mic = null;
          _seconds = null;
        });
      } else {
        file = await widget.pickVoice();
      }
      if (file == null || !mounted || !active()) return;
      PulseVoiceService.check(file);
      final source = live ? 'Запись с микрофона' : 'Файл «${file.name}»';
      final send = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('Распознать запись на сервере Pulse?'),
          content: Text(
            '$source отправится на сервер организации для распознавания. '
            'Запись не передаётся во внешний сервис поиска. Проверьте текст перед отправкой вопроса.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Отправить запись'),
            ),
          ],
        ),
      );
      if (send != true || !active()) return;
      final text = await PulseVoiceService.transcribe(dio, file, token);
      if (!active()) return;
      final combined = [
        widget.controller.text.trim(),
        text,
      ].where((s) => s.isNotEmpty).join(' ');
      if (combined.runes.length > AssistantTask.limit) {
        _error = 'Для записи не хватило места. Сократите текст вопроса.';
        return;
      }
      widget.controller.value = TextEditingValue(
        text: combined,
        selection: TextSelection.collapsed(offset: combined.length),
      );
      widget.onChanged();
    } catch (error) {
      if (!active()) return;
      _error = switch (error) {
        FormatException(message: final message) when message.isNotEmpty =>
          message,
        FormatException() =>
          'Проверьте формат записи и размер файла. Максимум 12 МиБ.',
        DioException(response: final response?) => switch (response
            .statusCode) {
          401 || 403 => 'Доступ изменился. Откройте каталог заново.',
          413 ||
          415 ||
          422 => 'Проверьте формат и длительность записи. Максимум 30 секунд.',
          429 => 'Распознавание занято. Повторите позже.',
          503 => 'Распознавание на сервере недоступно. Введите вопрос вручную.',
          _ => 'Сервер не распознал запись. Введите вопрос вручную.',
        },
        _ when _mic != null =>
          'Микрофон недоступен. Проверьте разрешения или выберите аудиофайл.',
        _ => 'Не удалось обработать запись. Введите вопрос вручную.',
      };
    } finally {
      if (mounted && identical(_token, token)) {
        setState(() {
          _token = null;
          _mic = null;
          _seconds = null;
        });
        widget.onRecording(false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final busy = _token != null;
    const label = 'Вопрос или поручение';
    const hint = 'Например, какие обращения просрочены?';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.serverVoice) ...[
          TextField(
            key: const ValueKey('pulse_question'),
            controller: widget.controller,
            enabled: widget.enabled && !busy,
            maxLines: 4,
            minLines: 1,
            maxLength: AssistantTask.limit,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              labelText: label,
              hintText: hint,
            ),
            onChanged: (_) => widget.onChanged(),
          ),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!busy) ...[
                FilledButton.tonalIcon(
                  onPressed: widget.enabled ? () => _input(live: true) : null,
                  icon: const Icon(Icons.mic_outlined),
                  label: const Text('Записать вопрос'),
                ),
                TextButton.icon(
                  onPressed: widget.enabled ? () => _input(live: false) : null,
                  icon: const Icon(Icons.audio_file_outlined),
                  label: const Text('Выбрать аудиофайл'),
                ),
              ] else ...[
                if (_seconds case final seconds?)
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: theme.colorScheme.error,
                    ),
                    onPressed: _mic?.stop,
                    icon: const Icon(Icons.stop_rounded),
                    label: Text(
                      'Остановить · $seconds из ${PulseMicrophone.seconds} с',
                    ),
                  )
                else if (_mic != null)
                  const Text('Подключение микрофона…'),
                TextButton.icon(
                  onPressed: _cancel,
                  icon: const Icon(Icons.cancel_outlined),
                  label: Text(
                    _mic != null ? 'Отменить запись' : 'Отменить распознавание',
                  ),
                ),
              ],
            ],
          ),
          Text(
            'До 30 секунд. WAV, MP3, M4A, AAC, OGG, Opus, WebM или FLAC до 12 МиБ. '
            'Запись отправится в Pulse только с вашего подтверждения.',
            style: theme.textTheme.bodySmall,
          ),
          if (_error case final error?)
            Text(error, style: TextStyle(color: theme.colorScheme.error)),
        ] else
          IncidentAiDictation.inline(
            fieldId: 'pulse_question',
            controller: widget.controller,
            enabled: widget.enabled,
            label: label,
            hint: hint,
            maxLength: AssistantTask.limit,
            onRecording: widget.onRecording,
            onChanged: widget.onChanged,
          ),
        const SizedBox(height: 4),
        Text(
          '${widget.guidance ?? 'Не указывайте ФИО, адреса и номера счетов. Объект можно выбрать на следующем шаге.'}'
          '${!widget.serverVoice && showIncidentDictation ? ' Речь с микрофона распознаёт служба устройства или браузера, в том числе через интернет.' : ''}',
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}
