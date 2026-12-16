import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/ai_analytics.dart';
import '../models/ai_report.dart';
import '../services/pulse_intent.dart';
import '../services/pulse_voice_service.dart';
import 'pulse_voice_input.dart';
import 'ios_ui.dart';

/// Подбор темы выполняется на устройстве. Загрузку записи для распознавания
/// и последующую отправку вопроса пользователь подтверждает отдельно.
class PulseAssistantComposer extends ConsumerStatefulWidget {
  const PulseAssistantComposer({
    super.key,
    this.voice = false,
    this.pickVoice = PulseVoiceService.pick,
    required this.topics,
    required this.onContinue,
    this.onDirect,
  });

  final bool voice;
  final Future<PlatformFile?> Function() pickVoice;
  final List<AnalysisType> topics;
  final void Function(AnalysisType, AssistantTask) onContinue;
  final Future<void> Function(
    List<AnalysisType>,
    AssistantTask,
    bool,
    CancelToken,
  )?
  onDirect;

  @override
  ConsumerState<PulseAssistantComposer> createState() =>
      _PulseAssistantComposerState();
}

class _PulseAssistantComposerState
    extends ConsumerState<PulseAssistantComposer> {
  final _question = TextEditingController();
  bool _recording = false;
  bool _manual = false;
  Set<String>? _chosen;
  CancelToken? _active;
  AnalysisType? _manualTopic;
  AssistantFormat? _manualFormat;

  @override
  void dispose() {
    _active?.cancel();
    _question.dispose();
    super.dispose();
  }

  Future<void> _ask(
    List<AnalysisType> topics,
    AssistantTask task,
    bool send,
  ) async {
    if (_active != null || _recording) return;
    FocusScope.of(context).unfocus();
    final token = CancelToken();
    setState(() => _active = token);
    try {
      await widget.onDirect!(topics, task, send, token);
    } finally {
      if (mounted) setState(() => _active = null);
    }
  }

  AnalysisType? _suggest(String question) {
    if (question.isEmpty) return null;
    final kind = predictPulseIntent(question);
    return widget.topics.where((topic) => topic.kind == kind).firstOrNull;
  }

  AssistantFormat _format(String question) {
    final text = question.toLowerCase().replaceAll('ё', 'е');
    if (text.contains('записк')) return AssistantFormat.memo;
    if (text.contains('письм')) return AssistantFormat.letter;
    if (text.contains('справк')) return AssistantFormat.certificate;
    if (RegExp(r'(^|[^а-я])акт(ы|а|ом)?([^а-я]|$)').hasMatch(text)) {
      return AssistantFormat.act;
    }
    if (text.contains('отчет') || text.contains('сводк')) {
      return AssistantFormat.report;
    }
    return AssistantFormat.answer;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final question = _question.text.trim();
    final topic = _manualTopic ?? _suggest(question);
    final format = _manualFormat ?? _format(question);
    final missing = question.isEmpty && format == AssistantFormat.answer;
    final overLimit = question.runes.length > AssistantTask.limit;
    final direct = widget.onDirect != null && !_manual;
    final busy = _recording || _active != null;
    final kinds =
        _chosen ??
        (direct
            ? predictPulseTopics(
                question,
                widget.topics.map((e) => e.kind),
              ).toSet()
            : <String>{});
    final topics = widget.topics.where((e) => kinds.contains(e.kind)).toList();
    final ask = !busy && question.isNotEmpty && !overLimit && topics.isNotEmpty;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Что нужно узнать?', style: theme.headlineSmall),
              const SizedBox(height: 8),
              Text(
                direct
                    ? 'Например, покажи дома с ростом расхода тепла больше 20 % за последний месяц, проверь обращения и составь отчёт директору.'
                    : 'Выберите одну тему. Для документов вопрос можно оставить пустым.',
                style: theme.bodyMedium,
              ),
              const SizedBox(height: 18),
              PulseVoiceInput(
                controller: _question,
                serverVoice: widget.voice,
                enabled: _active == null,
                pickVoice: widget.pickVoice,
                onRecording: (value) => setState(() => _recording = value),
                onChanged: () => setState(() {}),
              ),
              const SizedBox(height: 20),
              if (direct) ...[
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(
                    topics.isEmpty
                        ? 'Выбрать темы'
                        : topics.map((e) => e.title).join(' · '),
                  ),
                  subtitle: Text(
                    _chosen == null
                        ? 'Автоподбор по вопросу · до трёх доступных тем'
                        : 'Темы выбраны вручную',
                  ),
                  children: [
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final item in widget.topics)
                          FilterChip(
                            label: Text(item.title),
                            selected: kinds.contains(item.kind),
                            onSelected:
                                busy ||
                                    (kinds.length == 3 &&
                                        !kinds.contains(item.kind))
                                ? null
                                : (selected) => setState(() {
                                    final next = kinds.toSet();
                                    if (selected) {
                                      next.add(item.kind);
                                    } else {
                                      next.remove(item.kind);
                                    }
                                    _chosen = next;
                                  }),
                          ),
                      ],
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() => _chosen = null),
                      child: const Text('Подобрать по вопросу'),
                    ),
                  ],
                ),
                if (question.isNotEmpty && topics.isEmpty)
                  const Text('Уточните вопрос или выберите доступные темы.'),
                Text(
                  'Без даты берём текущий месяц. «За последний месяц» означает прошлый календарный месяц.',
                  style: theme.bodySmall,
                ),
              ] else ...[
                DropdownButtonFormField<AnalysisType>(
                  key: ValueKey(topic?.kind),
                  initialValue: topic,
                  isExpanded: true,
                  itemHeight: null,
                  decoration: InputDecoration(
                    labelText: _manualTopic == null && topic != null
                        ? 'Предложенная тема'
                        : 'Тема',
                    border: const OutlineInputBorder(),
                  ),
                  hint: const Text('Выберите тему'),
                  items: [
                    for (final item in widget.topics)
                      DropdownMenuItem(value: item, child: Text(item.title)),
                  ],
                  onChanged: _recording
                      ? null
                      : (value) => setState(() => _manualTopic = value),
                ),
                if (topic != null) ...[
                  const SizedBox(height: 6),
                  Text(topic.description, style: theme.bodySmall),
                ],
                if (_manualTopic != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => setState(() => _manualTopic = null),
                      child: const Text('Подобрать тему по вопросу'),
                    ),
                  ),
              ],
              const SizedBox(height: 20),
              const IosSectionHeader('Формат'),
              Wrap(
                spacing: 8,
                children: [
                  for (final item in AssistantFormat.values)
                    ChoiceChip(
                      selected: format == item,
                      label: Text(item.label),
                      onSelected: busy
                          ? null
                          : (_) => setState(() => _manualFormat = item),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              if (direct) ...[
                Text(
                  'По кнопке «Спросить в Google» Pulse передаст вопрос после маскировки и сводные показатели в режим ИИ Google через Chromium.',
                  style: theme.bodySmall,
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: ask
                      ? () =>
                            _ask(topics, AssistantTask(question, format), true)
                      : null,
                  icon: const Icon(Icons.auto_awesome_rounded),
                  label: const Text('Спросить в Google'),
                ),
                OutlinedButton.icon(
                  onPressed: ask
                      ? () =>
                            _ask(topics, AssistantTask(question, format), false)
                      : null,
                  icon: const Icon(Icons.preview_outlined),
                  label: const Text('Сначала посмотреть показатели'),
                ),
                if (_active != null && topics.any((t) => t.requiresObject))
                  const Text('Проверяем доступ к объектам…'),
              ] else ...[
                FilledButton.icon(
                  onPressed: _recording || topic == null || missing || overLimit
                      ? null
                      : () {
                          FocusScope.of(context).unfocus();
                          widget.onContinue(
                            topic,
                            AssistantTask(question, format),
                          );
                        },
                  icon: const Icon(Icons.tune_rounded),
                  label: const Text('Уточнить параметры'),
                ),
                const SizedBox(height: 10),
                Text(
                  'В Google запрос уйдёт только после проверки показателей и вашего подтверждения.',
                  textAlign: TextAlign.center,
                  style: theme.bodySmall,
                ),
              ],
              if (widget.onDirect != null)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() => _manual = !_manual),
                  child: Text(
                    direct
                        ? 'Одна тема с ручным выбором дат и объекта'
                        : 'Вернуться к прямому запросу',
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
