import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/incident_dictation.dart';

enum _Phase { starting, listening, finishing, editing }

/// Отдельный буфер сохраняет исходные указания и письмо при отмене записи.
class IncidentAiDictation extends ConsumerStatefulWidget {
  const IncidentAiDictation({
    super.key,
    required this.initialText,
    required this.refining,
    required this.requestError,
    required this.onCancel,
    required this.onSubmit,
  });

  final String initialText;
  final bool refining;
  final String? requestError;
  final VoidCallback onCancel;
  final ValueChanged<String> onSubmit;

  @override
  ConsumerState<IncidentAiDictation> createState() =>
      _IncidentAiDictationState();
}

class _IncidentAiDictationState extends ConsumerState<IncidentAiDictation> {
  late final _speech = ref.read(incidentDictationProvider);
  late final _text = TextEditingController(text: widget.initialText);
  late final AppLifecycleListener _lifecycle;
  _Phase _phase = _Phase.editing;
  String? _error;
  int _run = 0;
  bool _submitOnDone = false;

  int get _limit => widget.refining ? 1000 : 4000;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _interrupt);
    // Повтор после сетевой ошибки никогда не запускает микрофон сам.
    if (widget.requestError == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.isCurrentOf(context) == true) _start();
      });
    }
  }

  @override
  void dispose() {
    ++_run;
    _lifecycle.dispose();
    if (_phase != _Phase.editing) unawaited(_speech.cancel());
    _text.dispose();
    super.dispose();
  }

  void _interrupt() {
    if (_phase == _Phase.editing) return;
    unawaited(_speech.cancel());
    _finish('Запись прервана. Проверьте текст или продолжите диктовку.');
  }

  Future<void> _start() async {
    if (_phase != _Phase.editing) return;
    FocusScope.of(context).unfocus();
    final run = ++_run;
    final prefix = _text.text.trimRight();
    bool current() => mounted && run == _run;
    setState(() {
      _phase = _Phase.starting;
      _error = null;
      _submitOnDone = false;
    });
    try {
      await _speech.start(
        onText: (words) {
          if (!current() || words.trim().isEmpty) return;
          // Каждый промежуточный результат уточняет одну и ту же фразу.
          final value = [if (prefix.isNotEmpty) prefix, words.trim()].join(' ');
          _text.value = TextEditingValue(
            text: value,
            selection: TextSelection.collapsed(offset: value.length),
          );
        },
        onDone: () {
          if (current()) {
            _finish(
              _text.text.trimRight() == prefix
                  ? 'Не удалось расслышать слова. Попробуйте ещё раз.'
                  : null,
            );
          }
        },
        onError: (message) {
          if (current()) _finish(message);
        },
      );
      if (current()) setState(() => _phase = _Phase.listening);
    } catch (_) {
      if (current()) {
        _finish('Не удалось начать запись. Проверьте доступ к микрофону.');
      }
    }
  }

  Future<void> _stop({bool submit = false}) async {
    if (_phase != _Phase.listening) return;
    final run = _run;
    setState(() {
      _phase = _Phase.finishing;
      _submitOnDone = submit;
    });
    try {
      // Последние слова нередко приходят после stop, вместе с onDone.
      await _speech.stop();
    } catch (_) {
      if (mounted && run == _run) _interrupt();
    }
  }

  void _finish(String? message) {
    ++_run;
    setState(() {
      _phase = _Phase.editing;
      _error = message;
    });
    if (message == null && _submitOnDone) _submit();
  }

  void _submit() {
    final value = _text.text.trim();
    if (ModalRoute.isCurrentOf(context) != true ||
        value.isEmpty ||
        value.runes.length > _limit) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    widget.onSubmit(value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final editing = _phase == _Phase.editing;
    final listening = _phase == _Phase.listening;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.refining
              ? 'Скажите, что изменить в этом письме. Например, «Сделай тон более деловым и убери слово „приложить“».'
              : 'Расскажите своими словами, что ответить жильцу. Данные адресата возьмём из инцидента.',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: Row(
            children: [
              Icon(
                listening ? Icons.mic_rounded : Icons.notes_rounded,
                color: listening
                    ? theme.colorScheme.error
                    : theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(switch (_phase) {
                  _Phase.starting => 'Подключаем микрофон…',
                  _Phase.listening => 'Слушаю…',
                  _Phase.finishing => 'Распознаём речь…',
                  _Phase.editing => 'Проверьте текст',
                }, style: theme.textTheme.titleSmall),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('incident_ai_dictation_text'),
          controller: _text,
          readOnly: !editing,
          minLines: 3,
          maxLines: 7,
          maxLength: _limit,
          maxLengthEnforcement: MaxLengthEnforcement.none,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: editing
                ? 'Можно ввести текст вручную'
                : 'Здесь появятся ваши слова',
          ),
        ),
        if (editing && (_error ?? widget.requestError) != null)
          Text(
            _error ?? widget.requestError!,
            style: TextStyle(color: theme.colorScheme.error),
          ),
        if (listening)
          OutlinedButton.icon(
            onPressed: _stop,
            icon: const Icon(Icons.stop_circle_outlined),
            label: const Text('Остановить и проверить'),
          )
        else if (editing)
          OutlinedButton.icon(
            onPressed: _start,
            icon: const Icon(Icons.mic_rounded),
            label: const Text('Диктовать ещё'),
          ),
        const SizedBox(height: 6),
        Text(
          'Речь распознаёт служба телефона, в том числе через интернет. '
          'Не диктуйте личные данные. Сервер сохраняет историю и маскирует данные перед передачей текста в Google AI Mode.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        ValueListenableBuilder(
          valueListenable: _text,
          builder: (_, value, _) {
            final length = value.text.trim().runes.length;
            return FilledButton.icon(
              key: const ValueKey('incident_ai_dictation_submit'),
              onPressed:
                  length == 0 || length > _limit || (!listening && !editing)
                  ? null
                  : listening
                  ? () => _stop(submit: true)
                  : _submit,
              icon: const Icon(Icons.auto_awesome_rounded),
              label: Text(
                widget.refining ? 'Доработать письмо' : 'Сформировать письмо',
              ),
            );
          },
        ),
        TextButton(
          onPressed: widget.onCancel,
          child: const Text('Отменить диктовку'),
        ),
      ],
    );
  }
}
