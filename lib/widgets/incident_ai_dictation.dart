import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/incident_dictation.dart';
import '../utils/platform_info.dart';

bool get showIncidentDictation =>
    AppPlatform.isMobile || AppPlatform.isWeb || AppPlatform.isMacOS || AppPlatform.isWindows;

enum _Phase { starting, listening, finishing, editing }

/// В форме указаний слова сразу видны в её поле. В отдельном редакторе
/// наброска используется свой буфер, чтобы можно было отменить все фразы.
class IncidentAiDictation extends ConsumerStatefulWidget {
  const IncidentAiDictation({
    super.key,
    required this.initialText,
    required this.refining,
    required this.whatsapp,
    required this.requestError,
    this.requestAction,
    this.onChanged,
    required this.onCancel,
    required this.onSubmit,
  }) : fieldId = 'incident_ai_dictation_text',
       label = null,
       hint = null,
       maxLength = null,
       preserveOverLimit = true,
       controller = null,
       enabled = true,
       onRecording = null;

  const IncidentAiDictation.inline({
    super.key,
    required this.fieldId,
    required TextEditingController this.controller,
    required this.enabled,
    required ValueChanged<bool> this.onRecording,
    this.label,
    this.hint,
    this.maxLength,
    this.preserveOverLimit = false,
    this.refining = false,
    this.onChanged,
  }) : initialText = '',
       whatsapp = false,
       requestError = null,
       requestAction = null,
       onCancel = null,
       onSubmit = null;

  final String fieldId;
  final String? label;
  final String? hint;
  final int? maxLength;
  final bool preserveOverLimit;
  final TextEditingController? controller;
  final bool enabled;
  final ValueChanged<bool>? onRecording;
  final VoidCallback? onChanged;
  final String initialText;
  final bool refining;
  final bool whatsapp;
  final String? requestError;
  final Widget? requestAction;
  final VoidCallback? onCancel;
  final ValueChanged<String>? onSubmit;

  bool get inline => controller != null;
  int get limit => maxLength ?? (inline || refining ? 1000 : 4000);

  @override
  ConsumerState<IncidentAiDictation> createState() =>
      _IncidentAiDictationState();
}

class _IncidentAiDictationState extends ConsumerState<IncidentAiDictation> {
  late final _speech = ref.read(incidentDictationProvider);
  late final _buffer = TextEditingController(text: widget.initialText);
  final _scroll = ScrollController();
  TextEditingController get _text => widget.controller ?? _buffer;
  late final AppLifecycleListener _lifecycle;
  _Phase _phase = _Phase.editing;
  String? _error;
  int _run = 0;
  bool _submitOnDone = false;
  bool _held = false;
  TextEditingValue _before = TextEditingValue.empty;

  bool get _active => _phase != _Phase.editing;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _interrupt);
    // Повтор после сетевой ошибки никогда не запускает микрофон сам.
    if (!widget.inline && widget.requestError == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.isCurrentOf(context) == true) _start();
      });
    }
  }

  @override
  void dispose() {
    ++_run;
    _lifecycle.dispose();
    if (_active) unawaited(_speech.cancel());
    _scroll.dispose();
    if (!widget.inline) _buffer.dispose();
    super.dispose();
  }

  void _interrupt() {
    if (!_active) return;
    unawaited(_speech.cancel());
    _finish('Запись прервана. Проверьте текст или продолжите диктовку.');
  }

  void _discard() {
    if (!_active) return;
    unawaited(_speech.cancel());
    _text.value = _before;
    _finish(null, cancelled: true);
  }

  // Промежуточный результат — вся фраза. Всегда заменяем выделение в
  // исходном тексте, не приклеиваем уточнения к предыдущей гипотезе.
  void _insertPhrase(String words) {
    final original = _before.text;
    final selection = _before.selection;
    final left = selection.isValid ? selection.start : original.length;
    final right = selection.isValid ? selection.end : original.length;
    final before = original.substring(0, left);
    final after = original.substring(right);
    final spaceBefore =
        before.isNotEmpty &&
        !RegExp(r'[\s(«]$').hasMatch(before) &&
        !RegExp(r'^[.,!?;:»)]').hasMatch(words);
    final spaceAfter =
        after.isNotEmpty && !RegExp(r'^[\s.,!?;:»)]').hasMatch(after);
    final phrase = '${spaceBefore ? ' ' : ''}$words';
    final value = TextEditingValue(
      text: '$before$phrase${spaceAfter ? ' ' : ''}$after',
      selection: TextSelection.collapsed(offset: left + phrase.length),
    );
    _text.value = value;
    // У поля без фокуса нет автопрокрутки. При замене в середине текста
    // оставляем видимым выбранное место, а не конец старого письма.
    if (after.trim().isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients || _text.value != value) return;
        final end = _scroll.position.maxScrollExtent;
        if (_scroll.offset < end) _scroll.jumpTo(end);
      });
    }
  }

  Future<void> _start({bool held = false}) async {
    if (_active || !widget.enabled) return;
    _before = _text.value.copyWith(composing: TextRange.empty);
    FocusScope.of(context).unfocus();
    final run = ++_run;
    bool current() => mounted && run == _run;
    setState(() {
      _phase = _Phase.starting;
      _error = null;
      _submitOnDone = false;
      _held = held;
    });
    widget.onRecording?.call(true);
    if (widget.inline) _reveal();
    try {
      await _speech.start(
        onText: (words) {
          if (current() && words.trim().isNotEmpty) _insertPhrase(words.trim());
        },
        onDone: () {
          if (current()) {
            _finish(
              _text.text == _before.text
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

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      Scrollable.ensureVisible(
        context,
        alignment: .45,
        alignmentPolicy: _held
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.explicit,
        duration: const Duration(milliseconds: 180),
      );
    });
  }

  void _move(LongPressMoveUpdateDetails details) {
    if (!_held) return;
    final delta = details.offsetFromOrigin;
    if (-delta.dx >= 68 && -delta.dx > -delta.dy) {
      HapticFeedback.selectionClick();
      _discard();
    } else if (-delta.dy >= 54) {
      HapticFeedback.selectionClick();
      setState(() => _held = false);
      _reveal();
    }
  }

  Future<void> _stop({bool submit = false}) async {
    if (_phase == _Phase.starting) {
      // Палец отпущен до выдачи разрешения. Не открываем микрофон позже.
      _discard();
      return;
    }
    if (_phase != _Phase.listening) return;
    final run = _run;
    setState(() {
      _held = false;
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

  void _finish(String? message, {bool cancelled = false}) {
    ++_run;
    setState(() {
      _held = false;
      _phase = _Phase.editing;
      _error = message;
    });
    widget.onRecording?.call(false);
    if (cancelled) return;
    if (_before.text != _text.text) widget.onChanged?.call();
    if (message == null && _submitOnDone) _submit();
  }

  void _submit() {
    final value = _text.text.trim();
    if (ModalRoute.isCurrentOf(context) != true ||
        value.isEmpty ||
        value.runes.length > widget.limit) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    widget.onSubmit?.call(value);
  }

  Widget _microphone(ThemeData theme) {
    final listening = _phase == _Phase.listening;
    final canTap = widget.enabled && (!_active || listening);
    final color = !canTap
        ? theme.disabledColor
        : listening
        ? theme.colorScheme.error
        : theme.colorScheme.primary;
    return Semantics(
      button: true,
      enabled: canTap,
      label: _active ? 'Остановить диктовку' : 'Диктовать голосом',
      hint: _active
          ? null
          : 'Нажмите или удерживайте. Вверх — закрепить, влево — отменить.',
      child: GestureDetector(
        key: ValueKey('${widget.fieldId}_mic'),
        behavior: HitTestBehavior.opaque,
        onTap: !canTap
            ? null
            : listening
            ? _stop
            : _start,
        onLongPressStart: (_) {
          if (!_active && widget.enabled) {
            HapticFeedback.selectionClick();
            _start(held: true);
          }
        },
        onLongPressMoveUpdate: _move,
        onLongPressEnd: (_) {
          if (_held) _stop();
        },
        onLongPressCancel: () {
          if (_held) _discard();
        },
        child: SizedBox.square(
          dimension: 48,
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: color.withValues(alpha: .12),
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: const EdgeInsets.all(7),
                child: Icon(
                  _active ? Icons.stop_rounded : Icons.mic_rounded,
                  color: color,
                  size: 22,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final listening = _phase == _Phase.listening;
    final panel = !widget.inline;
    final error = _error ?? widget.requestError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (panel) ...[
          Text(
            widget.refining
                ? 'Скажите, что изменить в ответе. Например, «Сделай тон более деловым и убери слово „приложить“».'
                : 'Расскажите своими словами, что ответить жильцу. Данные адресата возьмём из инцидента.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 12),
          Text(
            _active ? 'Диктовка' : 'Проверьте текст',
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
        ],
        TextField(
          key: ValueKey(widget.fieldId),
          controller: _text,
          scrollController: _scroll,
          enabled: widget.enabled,
          readOnly: _active,
          minLines: panel ? 3 : 1,
          maxLines: panel ? 7 : 4,
          maxLength: widget.limit,
          maxLengthEnforcement:
              widget.preserveOverLimit || _text.text.runes.length > widget.limit
              ? MaxLengthEnforcement.none
              : null,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            labelText:
                widget.label ??
                (panel
                    ? null
                    : widget.refining
                    ? 'Что изменить в ответе?'
                    : 'Что учесть в ответе?'),
            hintText: _active
                ? 'Здесь появятся ваши слова'
                : widget.hint ??
                      (panel
                          ? 'Можно ввести текст вручную'
                          : widget.refining
                          ? null
                          : 'Необязательно'),
            helperText: widget.inline && showIncidentDictation && !_active
                ? 'Нажмите или зажмите микрофон'
                : null,
            helperMaxLines: 2,
            suffixIcon: showIncidentDictation ? _microphone(theme) : null,
          ),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
            widget.onChanged?.call();
          },
        ),
        if (_active) ...[
          _RecordingBar(
            speech: _speech,
            phase: _phase,
            held: _held,
            onCancel: _discard,
            onStop: panel ? null : _stop,
          ),
          const SizedBox(height: 6),
        ],
        if (!_active && error != null)
          Text(error, style: TextStyle(color: theme.colorScheme.error)),
        if (!_active && _error == null && widget.requestAction != null)
          widget.requestAction!,
        if (panel) ...[
          if (listening)
            OutlinedButton.icon(
              onPressed: _stop,
              icon: const Icon(Icons.pause_rounded),
              label: const Text('Остановить и проверить'),
            )
          else if (!_active)
            OutlinedButton.icon(
              onPressed: _start,
              icon: const Icon(Icons.mic_rounded),
              label: const Text('Диктовать ещё'),
            ),
          const SizedBox(height: 6),
          Text(
            'Речь распознаёт служба ${AppPlatform.isWeb ? 'браузера' : 'устройства'}, в том числе через интернет. '
            'Не диктуйте личные данные. Сервер сохраняет историю и маскирует данные перед передачей текста внешнему сервису.',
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
                    length == 0 ||
                        length > widget.limit ||
                        (_active && !listening)
                    ? null
                    : listening
                    ? () => _stop(submit: true)
                    : _submit,
                icon: const Icon(Icons.auto_awesome_rounded),
                label: Text(
                  widget.whatsapp
                      ? 'Доработать ответ'
                      : widget.refining
                      ? 'Доработать письмо'
                      : 'Сформировать письмо',
                ),
              );
            },
          ),
          TextButton(
            onPressed: widget.onCancel,
            child: const Text('Отменить диктовку'),
          ),
        ],
      ],
    );
  }
}

class _RecordingBar extends StatefulWidget {
  const _RecordingBar({
    required this.speech,
    required this.phase,
    required this.held,
    required this.onCancel,
    required this.onStop,
  });

  final IncidentDictation speech;
  final _Phase phase;
  final bool held;
  final VoidCallback onCancel;
  final VoidCallback? onStop;

  @override
  State<_RecordingBar> createState() => _RecordingBarState();
}

class _RecordingBarState extends State<_RecordingBar> {
  Timer? _timer;
  int _seconds = 0;

  @override
  void initState() {
    super.initState();
    _tick();
  }

  @override
  void didUpdateWidget(_RecordingBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.phase != widget.phase) _tick();
  }

  void _tick() {
    _timer?.cancel();
    if (widget.phase == _Phase.listening) {
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        setState(() => _seconds = timer.tick);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.primary;
    final listening = widget.phase == _Phase.listening;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: color.withValues(alpha: .08),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Отменить фразу',
            onPressed: widget.onCancel,
            icon: Icon(
              Icons.delete_outline_rounded,
              color: theme.colorScheme.error,
            ),
          ),
          if (listening) ...[
            Text(
              '${_seconds ~/ 60}:${(_seconds % 60).toString().padLeft(2, '0')}',
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: !listening
                ? Text(
                    widget.phase == _Phase.starting
                        ? 'Подключаем микрофон…'
                        : 'Распознаём речь…',
                  )
                : widget.held
                ? Wrap(
                    spacing: 10,
                    children: [
                      for (final (icon, label) in [
                        (Icons.arrow_back_rounded, 'Отмена'),
                        (Icons.arrow_upward_rounded, 'Закрепить'),
                      ])
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icon, size: 16, color: color),
                            Flexible(
                              child: Text(
                                label,
                                style: theme.textTheme.labelMedium,
                              ),
                            ),
                          ],
                        ),
                    ],
                  )
                : AppPlatform.isWeb
                ? const Text('Слушаю…')
                : _Levels(widget.speech),
          ),
          if (listening && !widget.held && widget.onStop != null)
            TextButton(onPressed: widget.onStop, child: const Text('Готово'))
          else
            const SizedBox(width: 12),
        ],
      ),
    );
  }
}

class _Levels extends StatelessWidget {
  const _Levels(this.speech);

  final IncidentDictation speech;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Диктовка закреплена',
      child: ValueListenableBuilder<double>(
        valueListenable: speech.level,
        builder: (_, level, _) => Row(
          children: [
            const Icon(Icons.lock_rounded, size: 15),
            const SizedBox(width: 6),
            for (var i = 0; i < 12; i++)
              Expanded(
                child: Container(
                  height: 6 + (i % 4) * 4,
                  margin: const EdgeInsets.symmetric(horizontal: 1),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(3),
                    color: Theme.of(context).colorScheme.primary.withValues(
                      alpha: level * 12 > i ? .95 : .24,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
