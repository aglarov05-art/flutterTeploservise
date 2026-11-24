import 'dart:async';

import 'package:flutter/material.dart';

import '../models/address_matcher_models.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';

/// Человекочитаемый тег типизированного вердикта LLM (`relation`).
class LlmRelationChip extends StatelessWidget {
  final String relation;

  const LlmRelationChip({super.key, required this.relation});

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (relation) {
      'exact_match' => ('LLM: Точное совпадение', AppTheme.green(context)),
      'typo_or_alias_match' => ('LLM: Опечатка / алиас', AppTheme.green(context)),
      'diff_corpus_or_letter' => (
          'LLM: Другой корпус / литера',
          AppTheme.orange(context)
        ),
      'org_at_same_address' => ('LLM: Организация по адресу', Colors.indigo),
      'different_address' => ('LLM: Другой адрес', AppTheme.red(context)),
      _ => ('LLM: Требует проверки', Colors.blueGrey),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withAlpha(28),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withAlpha(90)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// 4 структурных чипа сравнения: Улица, Дом, Корпус/Литера, Тип проезда
/// (зелёный — совпало, жёлтый — предупреждение/опечатка, красный — расхождение).
class StructuralDiffChips extends StatelessWidget {
  final Map<String, String> structDiffs;

  const StructuralDiffChips({super.key, required this.structDiffs});

  @override
  Widget build(BuildContext context) {
    if (structDiffs.isEmpty) return const SizedBox.shrink();
    const specs = [
      ('street', 'Улица'),
      ('house', 'Дом'),
      ('sub_code', 'Корп/Лит'),
      ('street_kind', 'Тип'),
    ];
    return Wrap(
      spacing: 5,
      runSpacing: 4,
      children: [
        for (final (key, label) in specs)
          if (structDiffs.containsKey(key)) _chip(context, label, structDiffs[key]!),
      ],
    );
  }

  Widget _chip(BuildContext context, String label, String state) {
    final (color, icon) = switch (state) {
      'match' => (AppTheme.green(context), Icons.check_rounded),
      'warn' => (AppTheme.orange(context), Icons.warning_amber_rounded),
      _ => (AppTheme.red(context), Icons.close_rounded),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(24),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withAlpha(85), width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

/// Посимвольная подсветка отличающихся фрагментов кандидата относительно исходного адреса.
class AddressDiffText extends StatelessWidget {
  final String source;
  final String candidate;
  final TextStyle? style;

  const AddressDiffText({
    super.key,
    required this.source,
    required this.candidate,
    this.style,
  });

  @override
  Widget build(BuildContext context) {
    final baseStyle = style ??
        TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurface,
        );
    final diffBg = AppTheme.orange(context).withAlpha(55);
    final diffColor = AppTheme.orange(context);

    final normSrc = _normForDiff(source);
    final candChars = candidate.split('');
    final normCand = _normForDiff(candidate);

    // Если строка слишком длинная — не строим тяжёлую матрицу LCS
    if (normSrc.isEmpty ||
        normCand.isEmpty ||
        normSrc.length > 140 ||
        normCand.length > 140) {
      return Text(candidate, style: baseStyle);
    }

    // Вычисляем индексы символов в candidate, совпавшие по LCS с source
    final matchedCandIdx = _lcsMatchedIndices(normSrc, normCand);
    final spans = <TextSpan>[];
    final buf = StringBuffer();
    bool? curIsDiff;

    void flush() {
      if (buf.isEmpty || curIsDiff == null) return;
      final txt = buf.toString();
      buf.clear();
      if (curIsDiff!) {
        spans.add(
          TextSpan(
            text: txt,
            style: baseStyle.copyWith(
              backgroundColor: diffBg,
              color: diffColor,
            ),
          ),
        );
      } else {
        spans.add(TextSpan(text: txt, style: baseStyle));
      }
    }

    for (int i = 0; i < candChars.length; i++) {
      final ch = candChars[i];
      final isSpaceOrPunct = RegExp(r'[\s,.\-()]').hasMatch(ch);
      final isDiff = !isSpaceOrPunct && !matchedCandIdx.contains(i);
      if (curIsDiff != null && curIsDiff != isDiff) {
        flush();
      }
      curIsDiff = isDiff;
      buf.write(ch);
    }
    flush();

    return RichText(text: TextSpan(children: spans));
  }

  static String _normForDiff(String s) =>
      s.toLowerCase().replaceAll('ё', 'е');

  static Set<int> _lcsMatchedIndices(String a, String b) {
    final n = a.length;
    final m = b.length;
    final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
    for (int i = 1; i <= n; i++) {
      for (int j = 1; j <= m; j++) {
        if (a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1)) {
          dp[i][j] = dp[i - 1][j - 1] + 1;
        } else {
          dp[i][j] = dp[i - 1][j] >= dp[i][j - 1] ? dp[i - 1][j] : dp[i][j - 1];
        }
      }
    }
    final matched = <int>{};
    int i = n;
    int j = m;
    while (i > 0 && j > 0) {
      if (a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1)) {
        matched.add(j - 1);
        i--;
        j--;
      } else if (dp[i - 1][j] >= dp[i][j - 1]) {
        i--;
      } else {
        j--;
      }
    }
    return matched;
  }
}

/// Компактная гистограмма распределения скоров над ползунками порогов.
class ScoreHistogramBar extends StatelessWidget {
  final List<ScoreHistogramBucket> buckets;
  final double autoThreshold;
  final double reviewThreshold;

  const ScoreHistogramBar({
    super.key,
    required this.buckets,
    required this.autoThreshold,
    required this.reviewThreshold,
  });

  @override
  Widget build(BuildContext context) {
    if (buckets.isEmpty) return const SizedBox.shrink();
    final maxCount =
        buckets.fold<int>(1, (acc, b) => b.count > acc ? b.count : acc);

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Распределение уверенности по строкам',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(170),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 76,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final b in buckets)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: _barColumn(context, b, maxCount),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _barColumn(
    BuildContext context,
    ScoreHistogramBucket b,
    int maxCount,
  ) {
    final Color barColor;
    if (b.min >= autoThreshold) {
      barColor = AppTheme.green(context);
    } else if (b.max >= reviewThreshold) {
      barColor = AppTheme.orange(context);
    } else {
      barColor = AppTheme.red(context);
    }
    final hFrac = b.count == 0 ? 0.06 : (b.count / maxCount).clamp(0.12, 1.0);

    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Text(
          '${b.count}',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: barColor,
          ),
        ),
        const SizedBox(height: 3),
        Expanded(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: FractionallySizedBox(
              heightFactor: hFrac,
              widthFactor: 0.72,
              child: Container(
                decoration: BoxDecoration(
                  color: barColor.withAlpha(185),
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(6),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          b.bucket,
          style: TextStyle(
            fontSize: 10,
            color: Theme.of(context).colorScheme.onSurface.withAlpha(165),
          ),
        ),
      ],
    );
  }
}

/// Панель быстрого редактирования (Quick-Edit Drawer) для ЛЮБОЙ строки (Секция 8.1).
///
/// Поддерживает все 5 действий:
///   1. Выбор кандидата Top-5 (`✓` — строка, `✓✓` — вся улица)
///   2. Живой поиск по всему эталону
///   3. Свободный ручной ввод (`CUSTOM_TEXT`)
///   4. Перепоиск по поправленной строке (`requery`, без изменения исходного адреса)
///   5. Пометить «Не найдено», Сбросить к авто-результату + Комментарий оператора
class QuickEditRowPanel extends StatefulWidget {
  final MatcherRowItem item;
  final VoidCallback onClose;
  final Future<void> Function({
    required String action,
    int? refIndex,
    String? customText,
    String? comment,
    bool applyToStreet,
  }) onSaveAction;
  final Future<void> Function(String queryText) onRequery;
  final Future<List<MatcherReferenceItem>> Function(String query)
      onSearchReference;

  const QuickEditRowPanel({
    super.key,
    required this.item,
    required this.onClose,
    required this.onSaveAction,
    required this.onRequery,
    required this.onSearchReference,
  });

  @override
  State<QuickEditRowPanel> createState() => _QuickEditRowPanelState();
}

class _QuickEditRowPanelState extends State<QuickEditRowPanel> {
  late TextEditingController _customTextCtrl;
  late TextEditingController _commentCtrl;
  late TextEditingController _requeryCtrl;
  final TextEditingController _refSearchCtrl = TextEditingController();
  List<MatcherReferenceItem> _refResults = [];
  bool _searchingRef = false;
  bool _busy = false;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _initControllers();
  }

  @override
  void didUpdateWidget(covariant QuickEditRowPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.rowIndex != widget.item.rowIndex) {
      _customTextCtrl.dispose();
      _commentCtrl.dispose();
      _requeryCtrl.dispose();
      _refSearchCtrl.clear();
      _refResults = [];
      _initControllers();
    }
  }

  void _initControllers() {
    _customTextCtrl = TextEditingController(
      text: widget.item.manualText ?? widget.item.effectiveRefRaw ?? '',
    );
    _commentCtrl = TextEditingController(text: widget.item.manualComment);
    _requeryCtrl = TextEditingController(
      text: widget.item.workingQuery ?? widget.item.rawAddress,
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _customTextCtrl.dispose();
    _commentCtrl.dispose();
    _requeryCtrl.dispose();
    _refSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _runAction(Future<void> Function() fn) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await fn();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _onRefQueryChanged(String q) {
    _debounce?.cancel();
    if (q.trim().isEmpty) {
      setState(() => _refResults = []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 240), () async {
      setState(() => _searchingRef = true);
      try {
        final hits = await widget.onSearchReference(q.trim());
        if (mounted) {
          setState(() {
            _refResults = hits;
            _searchingRef = false;
          });
        }
      } catch (_) {
        if (mounted) setState(() => _searchingRef = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final cands = item.topCandidates.take(5).toList();

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Редактирование строки #${item.rowIndex + 1}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 20),
                tooltip: 'Закрыть панель',
                onPressed: widget.onClose,
              ),
            ],
          ),
          const Divider(height: 12),

          // Исходный адрес (неизменен в файле)
          Text(
            'Исходный адрес (не изменяется при экспорте):',
            style: TextStyle(
              fontSize: 11.5,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(155),
            ),
          ),
          const SizedBox(height: 3),
          SelectableText(
            item.rawAddress,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
          ),
          if (item.llmRelation != null && item.llmRelation!.isNotEmpty) ...[
            const SizedBox(height: 6),
            LlmRelationChip(relation: item.llmRelation!),
          ],
          const SizedBox(height: 10),

          // 4. Перепоиск по поправленной строке (requery)
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _requeryCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Текст для перепоиска кандидатов',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              FilledButton.tonalIcon(
                onPressed: _busy
                    ? null
                    : () => _runAction(
                          () => widget.onRequery(_requeryCtrl.text.trim()),
                        ),
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('Переискать'),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 1. Top-5 кандидатов (✓ строка / ✓✓ вся улица)
          const Text(
            '1. Кандидаты алгоритма (Top-5)',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          const SizedBox(height: 6),
          if (cands.isEmpty)
            Text(
              'Кандидаты не найдены — воспользуйтесь перепоиском или поиском по эталону ниже.',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurface.withAlpha(150),
              ),
            )
          else
            for (final c in cands)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.subtleFill(context),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: item.effectiveRefIndex == c.refIndex
                        ? AppTheme.green(context)
                        : AppTheme.glassBorder(context),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: AddressDiffText(
                            source: item.workingQuery ?? item.rawAddress,
                            candidate: c.refRaw,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: Theme.of(context).colorScheme.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${c.score.toStringAsFixed(0)}%',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                            color: c.score >= 90
                                ? AppTheme.green(context)
                                : AppTheme.orange(context),
                          ),
                        ),
                      ],
                    ),
                    if (c.structDiffs.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      StructuralDiffChips(structDiffs: c.structDiffs),
                    ],
                    if (c.diffReasons.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        c.diffReasons.join(' · '),
                        style: TextStyle(
                          fontSize: 11,
                          color: AppTheme.orange(context),
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: _busy
                              ? null
                              : () => _runAction(
                                    () => widget.onSaveAction(
                                      action: 'PICK_CANDIDATE',
                                      refIndex: c.refIndex,
                                      comment: _commentCtrl.text.trim(),
                                      applyToStreet: false,
                                    ),
                                  ),
                          icon: const Icon(Icons.check_rounded, size: 16),
                          label: const Text('Выбрать (✓)'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _busy
                              ? null
                              : () => _runAction(
                                    () => widget.onSaveAction(
                                      action: 'PICK_CANDIDATE',
                                      refIndex: c.refIndex,
                                      comment: _commentCtrl.text.trim(),
                                      applyToStreet: true,
                                    ),
                                  ),
                          icon: const Icon(Icons.done_all_rounded, size: 16),
                          label: const Text('Всю улицу (✓✓)'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

          const SizedBox(height: 8),

          // 2. Живой поиск по всему эталону
          const Text(
            '2. Поиск по всему эталону',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _refSearchCtrl,
            decoration: InputDecoration(
              hintText: 'Улица или номер дома в эталоне...',
              prefixIcon: const Icon(Icons.search_rounded, size: 18),
              suffixIcon: _searchingRef
                  ? const Padding(
                      padding: EdgeInsets.all(10),
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : null,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: _onRefQueryChanged,
          ),
          if (_refResults.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 6),
              constraints: const BoxConstraints(maxHeight: 160),
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(10),
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _refResults.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, idx) {
                  final r = _refResults[idx];
                  return ListTile(
                    dense: true,
                    title: Text(r.refRaw, style: const TextStyle(fontSize: 12.5)),
                    trailing: TextButton(
                      onPressed: _busy
                          ? null
                          : () => _runAction(
                                () => widget.onSaveAction(
                                  action: 'PICK_REFERENCE',
                                  refIndex: r.refIndex,
                                  comment: _commentCtrl.text.trim(),
                                  applyToStreet: false,
                                ),
                              ),
                      child: const Text('Выбрать'),
                    ),
                  );
                },
              ),
            ),

          const SizedBox(height: 12),

          // 3. Свободный ручной ввод (Custom Override)
          const Text(
            '3. Свободный ввод (свой итоговый адрес)',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _customTextCtrl,
                  decoration: const InputDecoration(
                    hintText: 'Введите исправленный адрес вручную...',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              FilledButton(
                onPressed: _busy
                    ? null
                    : () => _runAction(
                          () => widget.onSaveAction(
                            action: 'CUSTOM_TEXT',
                            customText: _customTextCtrl.text.trim(),
                            comment: _commentCtrl.text.trim(),
                            applyToStreet: false,
                          ),
                        ),
                child: const Text('Сохранить'),
              ),
            ],
          ),

          const SizedBox(height: 12),

          // 5. Комментарий оператора + Не найдено + Сбросить к авто
          TextField(
            controller: _commentCtrl,
            decoration: const InputDecoration(
              labelText: 'Комментарий оператора (пойдёт в колонку «Пояснение» Excel)',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _runAction(
                          () => widget.onSaveAction(
                            action: 'MARK_NOT_FOUND',
                            comment: _commentCtrl.text.trim(),
                            applyToStreet: false,
                          ),
                        ),
                icon: Icon(Icons.close_rounded, color: AppTheme.red(context), size: 17),
                label: Text(
                  'Не найдено',
                  style: TextStyle(color: AppTheme.red(context)),
                ),
              ),
              if (item.hasManualOverride)
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _runAction(
                            () => widget.onSaveAction(
                              action: 'RESET_AUTO',
                              comment: null,
                              applyToStreet: false,
                            ),
                          ),
                  icon: const Icon(Icons.restore_rounded, size: 17),
                  label: const Text('Сбросить к авто'),
                ),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _runAction(
                          () => widget.onSaveAction(
                            action: 'COMMENT_ONLY',
                            comment: _commentCtrl.text.trim(),
                            applyToStreet: false,
                          ),
                        ),
                icon: const Icon(Icons.comment_outlined, size: 17),
                label: const Text('Сохранить комментарий'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
