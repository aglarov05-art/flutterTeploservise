import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/address_matcher_models.dart';
import '../utils/app_theme.dart';
import 'address_matcher_pulse.dart';
import 'address_matcher_widgets.dart';
import 'ios_ui.dart';

/// Чистая строка таблицы на Шаге 2 («Было» → «Стало» + статус + 2 быстрые кнопки).
class ResultsRowTile extends StatelessWidget {
  final MatcherRowItem item;
  final bool selected;
  final bool showSelection;
  final bool activeInDrawer;
  final ValueChanged<bool> onToggleSelect;
  final VoidCallback onOpenEdit;
  final VoidCallback? onQuickAcceptTop1;
  final VoidCallback? onAcceptPulse;

  const ResultsRowTile({
    super.key,
    required this.item,
    required this.selected,
    this.showSelection = true,
    required this.activeInDrawer,
    required this.onToggleSelect,
    required this.onOpenEdit,
    this.onQuickAcceptTop1,
    this.onAcceptPulse,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);

    final resultText = item.manualText?.trim().isNotEmpty == true
        ? item.manualText!
        : (item.effectiveRefRaw ?? '');
    final topCand = item.topCandidates.isNotEmpty ? item.topCandidates.first : null;
    final reasonHuman = AddressMatcherLabels.humanizeReason(item.reason);

    final compact = MediaQuery.sizeOf(context).width < 560;
    final actions = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (item.effectiveStatus == 'DISPUTED' &&
            topCand != null &&
            item.pulseSuggestion == null &&
            item.pulseResult?.statusRu != 'Неясно' &&
            (item.pulseResult == null || topCand.collisionCount == 0) &&
            onQuickAcceptTop1 != null)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                    horizontal: 10, vertical: 6),
                foregroundColor: green,
                backgroundColor: green.withAlpha(28),
              ),
              onPressed: onQuickAcceptTop1,
              icon: const Icon(Icons.check_rounded, size: 16),
              label: const Text(
                'Принять',
                style: TextStyle(fontSize: 12.5),
              ),
            ),
          ),
        IconButton(
          icon: const Icon(Icons.edit_outlined, size: 19),
          tooltip: 'Редактировать',
          onPressed: onOpenEdit,
        ),
      ],
    );

    return Material(
      color: activeInDrawer
          ? accent.withAlpha(22)
          : Colors.transparent,
      child: InkWell(
        onTap: onOpenEdit,
        child: Container(
          decoration: activeInDrawer
              ? BoxDecoration(
                  border: Border(
                    left: BorderSide(color: accent, width: 3),
                  ),
                )
              : null,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showSelection) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Checkbox(
                    visualDensity: VisualDensity.compact,
                    value: selected,
                    onChanged: (v) => onToggleSelect(v == true),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Исходный адрес
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '#${item.rowIndex + 1} ',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: onSurface.withAlpha(120),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            item.rawAddress,
                            maxLines: compact ? null : 2,
                            softWrap: true,
                            overflow: compact ? TextOverflow.visible : TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              height: 1.3,
                              color: onSurface.withAlpha(215),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    if (item.originalRow['ЕЛС'] != null ||
                        item.originalRow['ИЖКУ'] != null ||
                        item.originalRow['ФИО'] != null) ...[
                      Builder(
                        builder: (_) {
                          final bits = <String>[];
                          final els =
                              (item.originalRow['ЕЛС'] ?? '').toString().trim();
                          final jku = (item.originalRow['ИЖКУ'] ?? '')
                              .toString()
                              .trim();
                          final fio =
                              (item.originalRow['ФИО'] ?? '').toString().trim();
                          final status = (item.originalRow['Статус'] ?? '')
                              .toString()
                              .trim();
                          if (els.isNotEmpty) bits.add('ЕЛС: $els');
                          if (jku.isNotEmpty) bits.add('ИЖКУ: $jku');
                          if (fio.isNotEmpty) bits.add(fio);
                          if (status.isNotEmpty) bits.add(status);
                          if (bits.isEmpty) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 5),
                            child: Text(
                              bits.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: onSurface.withAlpha(145),
                              ),
                            ),
                          );
                        },
                      ),
                    ],

                    // Стало (итоговый адрес — жирный шрифт + бейдж статуса)
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        AddressStatusBadge(
                          status: item.effectiveStatus,
                          confidence: item.confidence,
                          compact: true,
                        ),
                        if (item.hasManualOverride)
                          Icon(Icons.edit_rounded, size: 14, color: accent),
                        if (item.collisionCount > 1)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: orange.withAlpha(26),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'Несколько строк на один адрес (${item.collisionCount})',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: orange,
                              ),
                            ),
                          ),
                        if (item.llmRelation != null &&
                            item.llmRelation!.isNotEmpty)
                          LlmRelationChip(relation: item.llmRelation!),
                      ],
                    ),
                    if (resultText.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2, right: 5),
                            child: Icon(
                              Icons.subdirectory_arrow_right_rounded,
                              size: 15,
                              color: onSurface.withAlpha(130),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              resultText,
                              maxLines: 2,
                              softWrap: true,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                height: 1.3,
                                color: onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ] else if (item.effectiveStatus == 'DISPUTED' &&
                        topCand != null) ...[
                      const SizedBox(height: 4),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2, right: 5),
                            child: Icon(
                              Icons.lightbulb_outline_rounded,
                              size: 15,
                              color: orange,
                            ),
                          ),
                          Expanded(
                            child: AddressDiffText(
                              source: item.workingQuery ?? item.rawAddress,
                              candidate: topCand.refRaw,
                              maxLines: compact ? null : 2,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                height: 1.3,
                                color: onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (item.manualComment.trim().isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        'Примечание: ${item.manualComment}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontStyle: FontStyle.italic,
                          color: accent,
                        ),
                      ),
                    ] else if (reasonHuman.isNotEmpty &&
                        (item.effectiveStatus != 'AUTO' ||
                            topCand?.matchedVia == 'gar_alias') &&
                        reasonHuman != item.pulseResult?.aiComment) ...[
                      const SizedBox(height: 3),
                      Text(
                        reasonHuman,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: onSurface.withAlpha(145),
                        ),
                      ),
                    ],
                    if (item.pulseResult != null)
                      PulseAddressAdvice(
                        item: item,
                        compact: true,
                        onAccept: onAcceptPulse,
                      ),
                    if (compact) ...[
                      const SizedBox(height: 4),
                      actions,
                    ],
                  ],
                ),
              ),
              if (!compact) ...[
                const SizedBox(width: 8),
                actions,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Просторный пошаговый режим «Карточки» для быстрого разбора спорных адресов.
class ModerationCardView extends StatefulWidget {
  final MatcherRowItem item;
  final int currentIndex;
  final int totalCount;
  final bool submitting;
  final bool applyToStreet;
  final ValueChanged<bool> onApplyToStreetChanged;
  final TextEditingController manualSearchCtrl;
  final List<MatcherReferenceItem> manualSearchResults;
  final bool searchingRef;
  final ValueChanged<String> onSearchChanged;
  final void Function(int refIndex) onPickCandidate;
  final VoidCallback onNotFound;
  final VoidCallback onSkip;
  final VoidCallback onOpenManualEdit;
  final VoidCallback? onAcceptPulse;

  const ModerationCardView({
    super.key,
    required this.item,
    required this.currentIndex,
    required this.totalCount,
    required this.submitting,
    required this.applyToStreet,
    required this.onApplyToStreetChanged,
    required this.manualSearchCtrl,
    required this.manualSearchResults,
    required this.searchingRef,
    required this.onSearchChanged,
    required this.onPickCandidate,
    required this.onNotFound,
    required this.onSkip,
    required this.onOpenManualEdit,
    this.onAcceptPulse,
  });

  @override
  State<ModerationCardView> createState() => _ModerationCardViewState();
}

class _ModerationCardViewState extends State<ModerationCardView> {
  bool _showHotkeysHint = true;
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final cands = item.topCandidates.take(3).toList();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final reasonHuman = AddressMatcherLabels.humanizeReason(item.reason);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Карточка исходного адреса
            IosGlassCard(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'Адрес ${widget.currentIndex + 1} из ${widget.totalCount}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: accent,
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: item.rawAddress),
                          );
                          if (!mounted) return;
                          setState(() => _copied = true);
                          Future.delayed(const Duration(seconds: 2), () {
                            if (mounted) setState(() => _copied = false);
                          });
                        },
                        icon: Icon(
                          _copied ? Icons.check_rounded : Icons.copy_rounded,
                          size: 15,
                        ),
                        label: Text(_copied ? 'Скопировано' : 'Скопировать'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    item.rawAddress,
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                  if (item.manualComment.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Примечание: ${item.manualComment}',
                      style: TextStyle(color: accent, fontSize: 13),
                    ),
                  ] else if (reasonHuman.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      reasonHuman,
                      style: TextStyle(
                        fontSize: 13,
                        color: orange,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                  if (item.llmRelation != null &&
                      item.llmRelation!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    LlmRelationChip(relation: item.llmRelation!),
                  ],
                  if (item.pulseResult != null)
                    PulseAddressAdvice(
                      item: item,
                      onAccept: widget.onAcceptPulse,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Крупные кликабельные карточки похожих вариантов
            IosGlassCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Лучшие кандидаты из эталона',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                  const SizedBox(height: 10),
                  if (cands.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Text(
                        'Похожих адресов не найдено — воспользуйтесь поиском ниже или впишите адрес вручную.',
                        style: TextStyle(
                          fontSize: 13,
                          color: onSurface.withAlpha(160),
                        ),
                      ),
                    ),
                  for (int i = 0; i < cands.length; i++) ...[
                    _candidateBigCard(
                      context,
                      item: item,
                      cand: cands[i],
                      index: i + 1,
                      green: green,
                      orange: orange,
                      accent: accent,
                    ),
                    if (i < cands.length - 1) const SizedBox(height: 10),
                  ],
                  const SizedBox(height: 10),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: widget.applyToStreet,
                    onChanged: (v) => widget.onApplyToStreetChanged(v == true),
                    title: const Text(
                      'Запомнить для всей улицы',
                      style: TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Автоматически применит это соответствие улицы к остальным домам',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(color: red.withAlpha(140)),
                        ),
                        onPressed: widget.submitting ? null : widget.onNotFound,
                        icon: Icon(Icons.close_rounded, color: red, size: 17),
                        label: Text('Не найдено', style: TextStyle(color: red)),
                      ),
                      OutlinedButton.icon(
                        onPressed: widget.submitting ? null : widget.onSkip,
                        icon: const Icon(Icons.skip_next_rounded, size: 17),
                        label: const Text('Пропустить'),
                      ),
                      OutlinedButton.icon(
                        onPressed: widget.onOpenManualEdit,
                        icon: const Icon(Icons.edit_note_rounded, size: 18),
                        label: const Text('Изменить вручную'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Живой поиск по эталону прямо в режиме карточек
            IosGlassCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Найти другой адрес в эталоне',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: widget.manualSearchCtrl,
                    decoration: InputDecoration(
                      hintText: 'Введите улицу или номер дома...',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: widget.searchingRef
                          ? const Padding(
                              padding: EdgeInsets.all(10),
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              ),
                            )
                          : null,
                      isDense: true,
                    ),
                    onChanged: widget.onSearchChanged,
                  ),
                  if (widget.manualSearchResults.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 200),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: widget.manualSearchResults.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, idx) {
                          final refItem = widget.manualSearchResults[idx];
                          return ListTile(
                            dense: true,
                            title: Text(
                              refItem.refRaw,
                              softWrap: true,
                              style: const TextStyle(fontSize: 13.5),
                            ),
                            trailing: FilledButton.tonal(
                              onPressed: widget.submitting
                                  ? null
                                  : () => widget.onPickCandidate(
                                        refItem.refIndex,
                                      ),
                              child: const Text('Выбрать'),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),

            // Сворачиваемая подсказка горячих клавиш
            Align(
              alignment: Alignment.center,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () =>
                    setState(() => _showHotkeysHint = !_showHotkeysHint),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.keyboard_outlined,
                        size: 15,
                        color: onSurface.withAlpha(130),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _showHotkeysHint
                              ? 'Клавиши: 1–3 выбрать · 0 нет · Пробел пропустить · Ctrl+Z отменить'
                              : 'Показать горячие клавиши',
                          softWrap: true,
                          style: TextStyle(
                            fontSize: 12,
                            color: onSurface.withAlpha(140),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _candidateBigCard(
    BuildContext context, {
    required MatcherRowItem item,
    required MatcherCandidate cand,
    required int index,
    required Color green,
    required Color orange,
    required Color accent,
  }) {
    final scoreColor = cand.score >= 90 ? green : orange;
    final reasonText = cand.diffReasons
        .map(AddressMatcherLabels.humanizeReason)
        .where((e) => e.isNotEmpty)
        .join(' · ');

    return Material(
      color: AppTheme.subtleFill(context),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: widget.submitting
            ? null
            : () => widget.onPickCandidate(cand.refIndex),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: index == 1
                  ? accent.withAlpha(120)
                  : AppTheme.glassBorder(context),
              width: index == 1 ? 1.2 : 0.75,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                decoration: BoxDecoration(
                  color: scoreColor.withAlpha(28),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  children: [
                    Text(
                      AddressMatcherLabels.score(cand.score),
                      style: TextStyle(
                        color: scoreColor,
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                      ),
                    ),
                    Text(
                      '[$index]',
                      style: TextStyle(
                        color: scoreColor.withAlpha(190),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AddressDiffText(
                      source: item.workingQuery ?? item.rawAddress,
                      candidate: cand.refRaw,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        height: 1.3,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    if (cand.structDiffs.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      StructuralDiffChips(
                        structDiffs: cand.structDiffs,
                        subtleMatches: true,
                      ),
                    ],
                    if (reasonText.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        reasonText,
                        style: TextStyle(
                          fontSize: 12,
                          color: orange,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: widget.submitting
                    ? null
                    : () => widget.onPickCandidate(cand.refIndex),
                child: const Text('Выбрать'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Понятная карточка группы в режиме «По улицам».
class StreetGroupCard extends StatelessWidget {
  final MatcherStreetGroup group;
  final Set<int> checkedRowIds;
  final bool initiallyExpanded;
  final void Function(int rowIndex, bool selected) onToggleRow;
  final VoidCallback onConfirmSelected;
  final ValueChanged<MatcherRowItem> onEditRow;

  const StreetGroupCard({
    super.key,
    required this.group,
    required this.checkedRowIds,
    required this.initiallyExpanded,
    required this.onToggleRow,
    required this.onConfirmSelected,
    required this.onEditRow,
  });

  @override
  Widget build(BuildContext context) {
    final selectedCount = checkedRowIds.length;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return IosGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: ExpansionTile(
        initiallyExpanded: initiallyExpanded,
        tilePadding: const EdgeInsets.symmetric(horizontal: 6),
        shape: const Border(),
        collapsedShape: const Border(),
        title: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${group.srcStreet}  →  ${group.refStreet}',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: accent.withAlpha(26),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'Адресов: ${group.count}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
            ),
            if (group.hasConflicts)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: orange.withAlpha(26),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'Есть адреса для отдельной проверки',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: orange,
                  ),
                ),
              ),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Отмечено: $selectedCount из ${group.items.length}',
                style: TextStyle(
                  fontSize: 12.5,
                  color: onSurface.withAlpha(160),
                ),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: green,
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: selectedCount == 0 ? null : onConfirmSelected,
                icon: const Icon(Icons.done_all_rounded, size: 16),
                label: Text('Подтвердить выбранные ($selectedCount)'),
              ),
            ],
          ),
        ),
        children: [
          const Divider(height: 1),
          for (final it in group.items) _buildRow(context, it),
        ],
      ),
    );
  }

  Widget _buildRow(BuildContext context, MatcherRowItem it) {
    final top = it.topCandidates.isNotEmpty ? it.topCandidates.first : null;
    final isSelected = checkedRowIds.contains(it.rowIndex);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);

    return ListTile(
      dense: true,
      leading: Checkbox(
        value: isSelected,
        onChanged: top == null || !group.recommendedRowIds.contains(it.rowIndex)
            ? null
            : (v) => onToggleRow(it.rowIndex, v == true),
      ),
      title: Text(
        it.rawAddress,
        softWrap: true,
        maxLines: 2,
        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
      ),
      subtitle: top == null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AddressMatcherLabels.humanizeReason(it.reason),
                  style: const TextStyle(fontSize: 12),
                ),
                if (it.pulseResult != null) PulseAddressAdvice(item: it),
              ],
            )
          : Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AddressDiffText(
                    source: it.workingQuery ?? it.rawAddress,
                    candidate: top.refRaw,
                    maxLines: 2,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.accent(context),
                    ),
                  ),
                  if (top.structDiffs.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: StructuralDiffChips(
                        structDiffs: top.structDiffs,
                        subtleMatches: true,
                      ),
                    ),
                  if (it.pulseResult != null) PulseAddressAdvice(item: it),
                ],
              ),
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (top != null)
            Text(
              AddressMatcherLabels.score(top.score),
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 12.5,
                color: top.score >= 85 ? green : orange,
              ),
            ),
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 18),
            tooltip: 'Редактировать строку',
            onPressed: () => onEditRow(it),
          ),
        ],
      ),
    );
  }
}
