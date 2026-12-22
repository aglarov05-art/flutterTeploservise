import 'package:flutter/material.dart';

import '../../models/ai_report.dart';
import '../../models/pulse_query_result.dart';
import 'number_card.dart';
import 'result_actions.dart';
import 'result_chart.dart';
import 'result_table.dart';

class PulseQueryResultView extends StatefulWidget {
  const PulseQueryResultView({
    super.key,
    required this.preview,
    required this.onQuestion,
    required this.question,
    required this.onDocument,
    required this.onAccessLost,
    required this.onPlan,
    this.autoRephrase = false,
  }) : embedded = false,
       onDrill = null;

  /// Search v2 owns its actions, confirmation and continuation contracts.
  const PulseQueryResultView.search({
    super.key,
    required this.preview,
    this.onDrill,
  }) : embedded = true,
       question = '',
       autoRephrase = false,
       onQuestion = null,
       onDocument = null,
       onAccessLost = null,
       onPlan = null;

  final AiReportPreview preview;
  final ValueChanged<String>? onQuestion;
  final String question;
  final void Function(AssistantFormat, PulseQueryView)? onDocument;
  final VoidCallback? onAccessLost;
  final ValueChanged<QueryMode>? onPlan;
  final bool autoRephrase;
  final bool embedded;
  final ValueChanged<int>? onDrill;

  @override
  State<PulseQueryResultView> createState() => _PulseQueryResultViewState();
}

class _PulseQueryResultViewState extends State<PulseQueryResultView> {
  final _chart = GlobalKey();
  final _question = TextEditingController();
  PulseQueryView? _selected;

  @override
  void dispose() {
    _question.dispose();
    super.dispose();
  }

  void _ask(String text) {
    FocusScope.of(context).unfocus();
    widget.onQuestion!(text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.4,
    );
    final preview = widget.preview;
    final result = preview.queryResult!;
    final available = [
      if (result.kind == PulseQueryKind.scalar) PulseQueryView.number,
      PulseQueryView.table,
      if (result.kind != PulseQueryKind.scalar) PulseQueryView.list,
      for (final option in [
        PulseQueryView.bar,
        PulseQueryView.line,
        PulseQueryView.pie,
      ])
        if (QueryChart.supports(result, option)) option,
    ];
    final view =
        _selected ??
        (available.contains(result.view) ? result.view : available.first);
    final chart = QueryChart.supports(result, view);
    final number = view == PulseQueryView.number;
    final clarify = result.clarify;
    final options = (clarify?.options ?? result.followups).where(
      (q) => !preview.suggestions.any((s) => s.question == q),
    );
    final table = preview.hasData && !number && !chart;
    final longTable = table && result.rows.length > 12;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          preview.displayTitle,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        if (clarify == null) Text(preview.period, style: small),
        const SizedBox(height: 12),
        if (result.reformulation case final text?
            when clarify == null && text.isNotEmpty) ...[
          Text('Понял вопрос так', style: small),
          Text(text, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 12),
        ],
        if (clarify != null) ...[
          Text(clarify.question, style: theme.textTheme.bodyLarge),
        ] else ...[
          if (number && preview.hasData)
            QueryNumberCard(result)
          else if (!preview.hasData || result.kind == PulseQueryKind.series)
            SelectableText(
              preview.localAnswer.split('\n').first,
              style: theme.textTheme.bodyLarge,
            ),
          if (!number || !preview.hasData)
            Text(result.coverageLabel, style: small),
          if (preview.hasData && result.kind != PulseQueryKind.scalar) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                for (final option in available)
                  ChoiceChip(
                    showCheckmark: false,
                    label: Text(option.label),
                    selected: option == view,
                    onSelected: (_) => setState(() => _selected = option),
                  ),
              ],
            ),
          ],
          if (chart && preview.hasData) ...[
            const SizedBox(height: 8),
            RepaintBoundary(key: _chart, child: QueryChart(result, view)),
          ],
          if (table && !longTable)
            QueryTable(
              result,
              onDrill: widget.onDrill,
              asList: view == PulseQueryView.list,
            ),
          if (result.totalRows > result.rows.length)
            Text(
              'Показано ${result.rows.length} групп из ${result.totalRows}.',
              style: small,
            ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            shape: const Border(),
            title: Text('Как посчитано', style: theme.textTheme.titleSmall),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final line in result.explanation)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(line),
                ),
              Text('Сформировано ${preview.preparedLabel}', style: small),
              if (!widget.embedded && result.containsPii)
                const Text(
                  'Документы содержат только сводные показатели. В выгрузке могут быть личные данные.',
                ),
            ],
          ),
        ],
        if (!widget.embedded)
          QueryActions(
            preview: preview,
            chart: _chart,
            onDocument: (format) => widget.onDocument!(format, view),
            onAccessLost: widget.onAccessLost!,
          ),
        if (!widget.embedded && options.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            children: [
              for (final question in options)
                ActionChip(
                  label: Text(question),
                  onPressed: () => _ask(question),
                ),
            ],
          ),
        ],
        if (!widget.embedded &&
            (result.planToken != null || clarify != null)) ...[
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('pulse_query_follow_up'),
            controller: _question,
            textInputAction: TextInputAction.send,
            maxLength: AssistantTask.limit,
            maxLines: 3,
            minLines: 1,
            onSubmitted: (value) {
              if (value.trim().isNotEmpty) _ask(value);
            },
            decoration: InputDecoration(
              labelText: clarify != null
                  ? 'Задайте вопрос точнее'
                  : 'Уточнить запрос',
              border: const OutlineInputBorder(),
              counterText: '',
              suffixIcon: ValueListenableBuilder(
                valueListenable: _question,
                builder: (_, value, _) => IconButton(
                  tooltip: 'Найти в базе',
                  onPressed: value.text.trim().isEmpty
                      ? null
                      : () => _ask(value.text),
                  icon: const Icon(Icons.arrow_forward_rounded),
                ),
              ),
            ),
          ),
          if (widget.autoRephrase)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Если Pulse не поймёт уточнение, оно автоматически поступит в Google Поиск в режиме ИИ после маскировки, без цифр и записей из базы.',
                style: small,
              ),
            ),
        ],
        if (!widget.embedded && clarify != null && clarify.mode.manual) ...[
          const Divider(height: 32),
          Text(
            'Дополнительный разбор вопроса',
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 6),
          Text('«${widget.question}»'),
          const SizedBox(height: 6),
          Text(
            clarify.mode == QueryMode.external
                ? 'Gemini получит вопрос после маскировки и описание полей. Уберите личные данные из вопроса перед отправкой. Записи и результаты останутся в Pulse.'
                : 'Локальная модель Ollama получит вопрос после маскировки и описание полей.',
            style: small,
          ),
          const SizedBox(height: 8),
          ValueListenableBuilder(
            valueListenable: _question,
            builder: (_, value, _) => OutlinedButton.icon(
              onPressed: value.text.trim().isNotEmpty
                  ? null
                  : () => widget.onPlan!(clarify.mode),
              label: Text(
                clarify.mode == QueryMode.external
                    ? 'Уточнить с Gemini'
                    : 'Уточнить с Ollama',
              ),
              icon: const Icon(Icons.auto_awesome_outlined, size: 18),
            ),
          ),
        ],
        if (preview.hasData && (chart || longTable)) ...[
          const SizedBox(height: 10),
          if (chart)
            ExpansionTile(
              title: Text('Таблица · ${result.rows.length}'),
              tilePadding: EdgeInsets.zero,
              children: [
                QueryTable(result, onDrill: widget.onDrill, asList: false),
              ],
            )
          else
            QueryTable(
              result,
              onDrill: widget.onDrill,
              asList: view == PulseQueryView.list,
            ),
        ],
      ],
    );
  }
}
