import 'package:flutter/material.dart';

import '../models/incident_ai_letter_diff.dart';
import '../models/incident_ai_reply.dart';
import '../utils/app_theme.dart';
import 'incident_ai_dictation.dart';

/// В свёрнутом виде ExpansionTile не строит этот дочерний виджет. Сравнение
/// работает с сохранёнными версиями и не обращается к контроллеру редактора.
class IncidentAiLetterDiff extends StatelessWidget {
  const IncidentAiLetterDiff({
    super.key,
    required this.previous,
    required this.current,
  });

  final String previous;
  final String current;

  @override
  Widget build(BuildContext context) {
    if (previous == current) return const Text('Сохранённые версии совпадают.');
    final theme = Theme.of(context);
    final red = theme.colorScheme.error;
    final green = theme.brightness == Brightness.dark
        ? AppTheme.successGreen
        : const Color(0xff146039);
    final removed = TextStyle(
      color: red,
      backgroundColor: red.withValues(alpha: .10),
      decoration: TextDecoration.lineThrough,
      decorationColor: red,
    );
    final added = TextStyle(
      color: green,
      backgroundColor: green.withValues(alpha: .12),
      fontWeight: FontWeight.w600,
      decoration: TextDecoration.underline,
      decorationColor: green,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Сохранённые версии', style: theme.textTheme.labelMedium),
        Wrap(
          spacing: 12,
          children: [
            Text('Удалено', style: removed),
            Text('Добавлено', style: added),
          ],
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 240),
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text.rich(
              key: const ValueKey('incident_ai_letter_diff'),
              TextSpan(
                children: [
                  for (final item in compareLetters(previous, current))
                    TextSpan(
                      text: item.text,
                      style: switch (item.change) {
                        LetterChange.removed => removed,
                        LetterChange.added => added,
                        LetterChange.same => null,
                      },
                    ),
                ],
              ),
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
            ),
          ),
        ),
      ],
    );
  }
}

/// Окно редактора и проверка Google могут сменять друг друга во время
/// генерации. Контроллеры и выбранная версия остаются у родительского экрана.
class IncidentAiLetterDialog extends StatelessWidget {
  const IncidentAiLetterDialog({
    super.key,
    required this.letter,
    required this.selected,
    required this.instruction,
    required this.onRefine,
    this.onDictate,
    required this.onRecording,
    required this.recording,
    required this.busy,
    required this.retry,
  });

  final IncidentAiLetter letter;
  final IncidentAiLetterVersion selected;
  final TextEditingController instruction;
  final ValueChanged<String> onRefine;
  final VoidCallback? onDictate;
  final ValueChanged<bool> onRecording;
  final bool recording;
  final bool busy;
  final bool retry;

  static const _presets = {
    'Строже и официальнее',
    'Короче',
    'Мягче',
    'Усилить аргументацию',
    'Добавить ссылки на нормы',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Диалог с ИИ', style: theme.textTheme.titleMedium),
        if (letter.history.length > 1)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            dense: true,
            title: Text('История изменений (${letter.history.length})'),
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: ListView.builder(
                  primary: false,
                  shrinkWrap: true,
                  itemCount: letter.history.length,
                  itemBuilder: (_, i) => _Turn(letter.history[i]),
                ),
              ),
            ],
          ),
        if (onDictate != null)
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              key: const ValueKey('incident_ai_dictate_refine'),
              onPressed: busy || recording ? null : onDictate,
              icon: const Icon(Icons.mic_rounded),
              label: const Text('Надиктовать правки'),
            ),
          ),
        _Turn(selected),
        const SizedBox(height: 8),
        Text(
          'При доработке текст из редактора и указания отправляются на сервер. '
          'Сервер хранит историю и маскирует персональные данные перед передачей внешнему сервису.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final prompt in {..._presets, ...selected.suggestions})
              ActionChip(
                avatar: _presets.contains(prompt)
                    ? null
                    : const Icon(Icons.auto_awesome_rounded, size: 15),
                visualDensity: VisualDensity.compact,
                label: Text(
                  prompt,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                tooltip: prompt,
                onPressed: busy || recording ? null : () => onRefine(prompt),
              ),
          ],
        ),
        const SizedBox(height: 12),
        IncidentAiDictation.inline(
          fieldId: 'incident_ai_refine_instruction',
          controller: instruction,
          enabled: !busy,
          refining: true,
          onRecording: onRecording,
        ),
        Align(
          alignment: Alignment.centerRight,
          child: ValueListenableBuilder(
            valueListenable: instruction,
            builder: (_, value, _) => FilledButton.tonalIcon(
              onPressed: busy || recording || value.text.trim().isEmpty
                  ? null
                  : () => onRefine(value.text),
              icon: Icon(
                retry ? Icons.refresh_rounded : Icons.auto_awesome_rounded,
              ),
              label: Text(retry ? 'Повторить' : 'Доработать'),
            ),
          ),
        ),
      ],
    );
  }
}

class _Turn extends StatelessWidget {
  const _Turn(this.turn);
  final IncidentAiLetterVersion turn;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (turn.instruction.length > 200)
            ExpansionTile(
              key: ValueKey(turn.version),
              tilePadding: EdgeInsets.zero,
              dense: true,
              title: Text('v${turn.version} · Показать указания'),
              expandedAlignment: Alignment.centerLeft,
              children: [Text(turn.instruction)],
            )
          else
            Text(
              'v${turn.version} · ${turn.instruction.isEmpty ? "Сформировать ответ" : turn.instruction}',
              style: theme.textTheme.titleSmall,
            ),
          if (turn.aiMode case final mode?)
            Text(
              mode ? 'Pulse AI · режим ИИ' : 'Pulse AI · обычный поиск',
              style: theme.textTheme.bodySmall,
            ),
          if (turn.manuallyEdited)
            Text('С учётом ручных правок', style: theme.textTheme.bodySmall),
          const SizedBox(height: 4),
          Text('ИИ · ${turn.comment.isEmpty ? "Ответ готов." : turn.comment}'),
        ],
      ),
    );
  }
}
