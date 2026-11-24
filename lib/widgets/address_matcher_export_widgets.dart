import 'package:flutter/material.dart';

import '../models/address_matcher_models.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// Группа столбца в итоговом Excel (соответствует цветовой кодировке шапки).
enum ExportColumnGroup { source, result, reference }

class ResolvedExportColumn {
  final ExportColumnGroup group;
  final String key;
  final String headerTitle;

  const ResolvedExportColumn({
    required this.group,
    required this.key,
    required this.headerTitle,
  });
}

/// Строит итоговый порядок и заголовки столбцов точно так же, как бэкенд `exporter.py`:
///  - соблюдает `putReferenceFirst`
///  - при конфликте имени столбца эталона с исходным файлом/итогом добавляет `(из базы)` / `(из эталона)`
List<ResolvedExportColumn> resolveExportPreviewColumns({
  required ExportSchemaData schema,
  required List<String> selectedSourceKeys,
  required List<String> selectedResultKeys,
  required List<String> selectedReferenceKeys,
  required bool putReferenceFirst,
}) {
  final srcByKey = {for (final c in schema.sourceColumns) c.key: c};
  final resByKey = {for (final c in schema.resultColumns) c.key: c};
  final refByKey = {for (final c in schema.referenceColumns) c.key: c};

  final srcSpecs = <ResolvedExportColumn>[
    for (final k in selectedSourceKeys)
      if (srcByKey.containsKey(k))
        ResolvedExportColumn(
          group: ExportColumnGroup.source,
          key: k,
          headerTitle: srcByKey[k]!.label,
        ),
  ];

  final resSpecs = <ResolvedExportColumn>[
    for (final k in selectedResultKeys)
      if (resByKey.containsKey(k))
        ResolvedExportColumn(
          group: ExportColumnGroup.result,
          key: k,
          headerTitle: resByKey[k]!.excelHeader,
        ),
  ];

  final occupiedLower = <String>{
    for (final c in srcSpecs) c.headerTitle.trim().toLowerCase(),
    for (final c in resSpecs) c.headerTitle.trim().toLowerCase(),
  };

  final suffix = schema.isServerDbReference ? '(из базы)' : '(из эталона)';
  final refSpecs = <ResolvedExportColumn>[];
  for (final k in selectedReferenceKeys) {
    final meta = refByKey[k];
    if (meta == null) continue;
    final base = meta.label.trim();
    String title;
    if (occupiedLower.contains(base.toLowerCase())) {
      var cand = '$base $suffix';
      var n = 2;
      while (occupiedLower.contains(cand.toLowerCase())) {
        cand = '$base $suffix ($n)';
        n++;
      }
      title = cand;
    } else {
      title = base;
    }
    occupiedLower.add(title.toLowerCase());
    refSpecs.add(
      ResolvedExportColumn(
        group: ExportColumnGroup.reference,
        key: k,
        headerTitle: title,
      ),
    );
  }

  if (putReferenceFirst) {
    return [...refSpecs, ...srcSpecs, ...resSpecs];
  }
  return [...srcSpecs, ...resSpecs, ...refSpecs];
}

/// Простой и наглядный блок Шага 3:
///   1) Карточка «Какие столбцы выгрузить в Excel» (3 пресета в 1 клик +
///      видимые поля из базы/эталона с примерами значений + свёрнутые доп. настройки)
///   2) Живое мини-превью будущего Excel («Так будет выглядеть ваш файл»)
class ExportColumnsConfigurator extends StatefulWidget {
  final ExportSchemaData? schema;
  final bool loading;
  final String? errorText;
  final VoidCallback onRetryLoad;

  final ExportPreset? activePreset;
  final List<String> selectedSourceColumns;
  final List<String> selectedResultColumns;
  final List<String> selectedReferenceColumns;
  final bool putReferenceFirst;
  final int selectedRowsCount;
  final int totalRowsCount;

  final ValueChanged<ExportPreset> onSelectPreset;
  final ValueChanged<String> onToggleReferenceColumn;
  final ValueChanged<bool> onSetAllReferenceColumns;
  final ValueChanged<String> onToggleResultColumn;
  final ValueChanged<String> onToggleSourceColumn;
  final ValueChanged<bool> onSetAllSourceColumns;
  final ValueChanged<bool> onPutReferenceFirstChanged;

  const ExportColumnsConfigurator({
    super.key,
    required this.schema,
    required this.loading,
    required this.errorText,
    required this.onRetryLoad,
    required this.activePreset,
    required this.selectedSourceColumns,
    required this.selectedResultColumns,
    required this.selectedReferenceColumns,
    required this.putReferenceFirst,
    required this.selectedRowsCount,
    required this.totalRowsCount,
    required this.onSelectPreset,
    required this.onToggleReferenceColumn,
    required this.onSetAllReferenceColumns,
    required this.onToggleResultColumn,
    required this.onToggleSourceColumn,
    required this.onSetAllSourceColumns,
    required this.onPutReferenceFirstChanged,
  });

  @override
  State<ExportColumnsConfigurator> createState() =>
      _ExportColumnsConfiguratorState();
}

class _ExportColumnsConfiguratorState extends State<ExportColumnsConfigurator> {
  bool _advancedExpanded = false;
  final ScrollController _previewHScroll = ScrollController();

  @override
  void dispose() {
    _previewHScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final schema = widget.schema;

    if (widget.loading && schema == null) {
      return IosGlassCard(
        padding: const EdgeInsets.all(18),
        child: Row(
          children: const [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'Загружаем список столбцов и предпросмотр Excel...',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
              ),
            ),
          ],
        ),
      );
    }

    if (schema == null) {
      if (widget.errorText == null) return const SizedBox.shrink();
      return IosGlassCard(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(Icons.info_outline_rounded, color: AppTheme.orange(context)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Не удалось загрузить настройку столбцов: ${widget.errorText}. '
                'Можно скачать стандартный отчёт или повторить загрузку.',
                style: const TextStyle(fontSize: 13),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: widget.onRetryLoad,
              child: const Text('Повторить'),
            ),
          ],
        ),
      );
    }

    final previewCols = resolveExportPreviewColumns(
      schema: schema,
      selectedSourceKeys: widget.selectedSourceColumns,
      selectedResultKeys: widget.selectedResultColumns,
      selectedReferenceKeys: widget.selectedReferenceColumns,
      putReferenceFirst: widget.putReferenceFirst,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildColumnsCard(context, schema),
        if (schema.previewRows.isNotEmpty) ...[
          const SizedBox(height: 14),
          _buildLivePreviewCard(context, schema, previewCols),
        ],
      ],
    );
  }

  Widget _buildColumnsCard(BuildContext context, ExportSchemaData schema) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final hasRefCols = schema.referenceColumns.isNotEmpty;
    final allRefSelected = hasRefCols &&
        widget.selectedReferenceColumns.length >=
            schema.referenceColumns.length;
    final allSrcSelected = schema.sourceColumns.isNotEmpty &&
        widget.selectedSourceColumns.length >= schema.sourceColumns.length;

    final refBlockTitle = schema.isServerDbReference
        ? 'Добавить поля из базы сервера'
        : 'Добавить поля из второго файла';

    final putFirstLabel = schema.isServerDbReference
        ? 'Поставить поля из базы в начало таблицы'
        : 'Поставить поля из эталона в начало таблицы';

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Какие столбцы выгрузить в Excel',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),

          // ── 3 понятных пресета в 1 клик ──
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _presetChip(
                context: context,
                key: const ValueKey('export_preset_link_ids'),
                preset: ExportPreset.linkWithIds,
                icon: Icons.link_rounded,
                label: 'Для связки (с ID)',
                selected: widget.activePreset == ExportPreset.linkWithIds,
              ),
              _presetChip(
                context: context,
                key: const ValueKey('export_preset_standard'),
                preset: ExportPreset.standard,
                icon: Icons.table_rows_outlined,
                label: 'Стандартный',
                selected: widget.activePreset == ExportPreset.standard,
              ),
              _presetChip(
                context: context,
                key: const ValueKey('export_preset_all_data'),
                preset: ExportPreset.allData,
                icon: Icons.view_column_rounded,
                label: 'Все данные',
                selected: widget.activePreset == ExportPreset.allData,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _presetHintText(schema),
            style: TextStyle(
              fontSize: 12.5,
              color: onSurface.withAlpha(155),
            ),
          ),

          // ── Главный видимый блок: поля из базы сервера или второго файла ──
          if (hasRefCols) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        refBlockTitle,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (!schema.isServerDbReference &&
                          schema.referenceSourceLabel.isNotEmpty)
                        Text(
                          schema.referenceSourceLabel,
                          style: TextStyle(
                            fontSize: 12,
                            color: onSurface.withAlpha(140),
                          ),
                        ),
                    ],
                  ),
                ),
                TextButton(
                  key: const ValueKey('export_ref_toggle_all_btn'),
                  onPressed: () =>
                      widget.onSetAllReferenceColumns(!allRefSelected),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  ),
                  child: Text(allRefSelected ? 'Снять все' : 'Выбрать все'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final col in schema.referenceColumns)
                  _referenceFieldChip(
                    context: context,
                    col: col,
                    selected: widget.selectedReferenceColumns.contains(col.key),
                    isDark: isDark,
                    accent: accent,
                  ),
              ],
            ),
          ],

          // ── Компактный аккордеон (свёрнут по умолчанию): Дополнительные настройки столбцов ──
          const SizedBox(height: 14),
          Container(
            decoration: BoxDecoration(
              color: onSurface.withAlpha(isDark ? 12 : 8),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: onSurface.withAlpha(24)),
            ),
            child: Column(
              children: [
                InkWell(
                  key: const ValueKey('export_advanced_columns_toggle'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: () =>
                      setState(() => _advancedExpanded = !_advancedExpanded),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.tune_rounded,
                          size: 18,
                          color: onSurface.withAlpha(175),
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Дополнительные настройки столбцов',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Text(
                          'Файл: ${widget.selectedSourceColumns.length}/${schema.sourceColumns.length} · Итог: ${widget.selectedResultColumns.length}/${schema.resultColumns.length}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: onSurface.withAlpha(145),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          _advancedExpanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 20,
                          color: onSurface.withAlpha(160),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_advancedExpanded) ...[
                  Divider(height: 1, color: onSurface.withAlpha(22)),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (hasRefCols) ...[
                          SwitchListTile.adaptive(
                            key: const ValueKey('export_put_ref_first_switch'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              putFirstLabel,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              'Подтянутые ID и коды встанут в столбец A — удобно для загрузки в учётную систему и ВПР',
                              style: TextStyle(
                                fontSize: 12,
                                color: onSurface.withAlpha(145),
                              ),
                            ),
                            value: widget.putReferenceFirst,
                            onChanged: widget.onPutReferenceFirstChanged,
                          ),
                          Divider(height: 14, color: onSurface.withAlpha(20)),
                        ],

                        // Служебные столбцы сверки
                        const Text(
                          'Итоговые столбцы сверки',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final col in schema.resultColumns)
                              FilterChip(
                                key: ValueKey('export_res_chip_${col.key}'),
                                label: Text(
                                  col.label,
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                                selected: widget.selectedResultColumns
                                    .contains(col.key),
                                onSelected: (_) =>
                                    widget.onToggleResultColumn(col.key),
                                visualDensity: VisualDensity.compact,
                              ),
                          ],
                        ),

                        // Столбцы проверяемого файла
                        if (schema.sourceColumns.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Из проверяемого файла (выбрано ${widget.selectedSourceColumns.length} из ${schema.sourceColumns.length})',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              TextButton(
                                key:
                                    const ValueKey('export_src_toggle_all_btn'),
                                onPressed: () => widget
                                    .onSetAllSourceColumns(!allSrcSelected),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                ),
                                child: Text(
                                  allSrcSelected ? 'Снять все' : 'Выбрать все',
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (final col in schema.sourceColumns)
                                FilterChip(
                                  key: ValueKey('export_src_chip_${col.key}'),
                                  label: Text(
                                    col.samples.isNotEmpty
                                        ? '${col.label} · ${col.samples.first}'
                                        : col.label,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12.5),
                                  ),
                                  selected: widget.selectedSourceColumns
                                      .contains(col.key),
                                  onSelected: (_) =>
                                      widget.onToggleSourceColumn(col.key),
                                  visualDensity: VisualDensity.compact,
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _presetChip({
    required BuildContext context,
    required Key key,
    required ExportPreset preset,
    required IconData icon,
    required String label,
    required bool selected,
  }) {
    final accent = AppTheme.accent(context);
    return ChoiceChip(
      key: key,
      avatar: Icon(
        icon,
        size: 17,
        color: selected ? accent : null,
      ),
      label: Text(
        label,
        style: TextStyle(
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      selected: selected,
      onSelected: (_) => widget.onSelectPreset(preset),
    );
  }

  String _presetHintText(ExportSchemaData schema) {
    final refWord = schema.isServerDbReference ? 'базы сервера' : 'второго файла';
    return switch (widget.activePreset) {
      ExportPreset.linkWithIds =>
        'Ваш файл + найденный адрес и статус + ключевые ID и коды из $refWord.',
      ExportPreset.standard =>
        'Ваш файл и 5 итоговых столбцов сверки (без дополнительных полей $refWord).',
      ExportPreset.allData =>
        'Полное объединение: все столбцы вашего файла, итоги сверки и все поля $refWord.',
      null =>
        'Собственный набор столбцов — проверьте состав таблицы в предпросмотре ниже.',
    };
  }

  Widget _referenceFieldChip({
    required BuildContext context,
    required ExportColumnMeta col,
    required bool selected,
    required bool isDark,
    required Color accent,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final sample = col.samples.isNotEmpty ? col.samples.first : '';
    final activeBg = isDark
        ? const Color(0xFF1F4E78).withAlpha(110)
        : const Color(0xFFDDEBF7);
    final activeBorder = isDark
        ? const Color(0xFF60A5FA).withAlpha(180)
        : const Color(0xFF2B6CB0);
    final activeText = isDark ? const Color(0xFFE0F2FE) : const Color(0xFF1F4E78);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('export_ref_chip_${col.key}'),
        borderRadius: BorderRadius.circular(11),
        onTap: () => widget.onToggleReferenceColumn(col.key),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          constraints: const BoxConstraints(maxWidth: 260),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? activeBg : onSurface.withAlpha(isDark ? 16 : 8),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: selected ? activeBorder : onSurface.withAlpha(35),
              width: selected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                selected
                    ? Icons.check_box_rounded
                    : Icons.check_box_outline_blank_rounded,
                size: 18,
                color: selected ? activeText : onSurface.withAlpha(130),
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      col.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w600,
                        color: selected ? activeText : onSurface,
                      ),
                    ),
                    if (sample.isNotEmpty)
                      Text(
                        sample,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: selected
                              ? activeText.withAlpha(190)
                              : onSurface.withAlpha(135),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Живое мини-превью будущего Excel («Так будет выглядеть ваш файл») ──

  Widget _buildLivePreviewCard(
    BuildContext context,
    ExportSchemaData schema,
    List<ResolvedExportColumn> cols,
  ) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final refLegend = schema.isServerDbReference ? 'Из базы' : 'Из эталона';

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 6,
            children: [
              const Text(
                'Так будет выглядеть ваш файл',
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
              ),
              Text(
                'Столбцов в файле: ${cols.length} · Строк: ${widget.selectedRowsCount} из ${widget.totalRowsCount}',
                key: const ValueKey('export_preview_caption'),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 6,
            children: [
              _legendDot(
                color: isDark
                    ? const Color(0xFF475569)
                    : const Color(0xFFE5E7EB),
                borderColor: isDark
                    ? const Color(0xFF64748B)
                    : const Color(0xFFCBD5E1),
                label: 'Ваш файл',
                textColor: onSurface.withAlpha(170),
              ),
              _legendDot(
                color: isDark
                    ? const Color(0xFF1B4332)
                    : const Color(0xFFE2EFDA),
                borderColor: isDark
                    ? const Color(0xFF40916C)
                    : const Color(0xFFA9D18E),
                label: 'Итог сверки',
                textColor: onSurface.withAlpha(170),
              ),
              _legendDot(
                color: isDark
                    ? const Color(0xFF1F4E78)
                    : const Color(0xFFDDEBF7),
                borderColor: isDark
                    ? const Color(0xFF60A5FA)
                    : const Color(0xFF9BC2E6),
                label: refLegend,
                textColor: onSurface.withAlpha(170),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (cols.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppTheme.orange(context).withAlpha(18),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppTheme.orange(context).withAlpha(80),
                ),
              ),
              child: Text(
                'Выберите хотя бы один столбец выше, чтобы сформировать файл Excel.',
                style: TextStyle(
                  fontSize: 13,
                  color: AppTheme.orange(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
          else
            Scrollbar(
              controller: _previewHScroll,
              thumbVisibility: true,
              child: SingleChildScrollView(
                key: const ValueKey('export_live_preview_table'),
                controller: _previewHScroll,
                scrollDirection: Axis.horizontal,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Table(
                    defaultColumnWidth: const IntrinsicColumnWidth(),
                    border: TableBorder.all(
                      color: onSurface.withAlpha(isDark ? 36 : 28),
                      width: 1,
                    ),
                    children: [
                      // Шапка (цвета совпадают с Excel)
                      TableRow(
                        children: [
                          for (final col in cols)
                            Container(
                              constraints: const BoxConstraints(
                                minWidth: 112,
                                maxWidth: 230,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              color: _headerBg(col.group, isDark),
                              child: Text(
                                col.headerTitle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: _headerFg(col.group, isDark),
                                ),
                              ),
                            ),
                        ],
                      ),
                      // До 3 реальных строк из сессии
                      for (final row in schema.previewRows)
                        TableRow(
                          decoration: BoxDecoration(
                            color: _previewRowBg(row.effectiveStatus, isDark),
                          ),
                          children: [
                            for (final col in cols)
                              _previewDataCell(
                                value: _cellValue(row, col),
                                onSurface: onSurface,
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _legendDot({
    required Color color,
    required Color borderColor,
    required String label,
    required Color textColor,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 11,
          height: 11,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: borderColor, width: 1),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(fontSize: 12, color: textColor),
        ),
      ],
    );
  }

  Color _headerBg(ExportColumnGroup group, bool isDark) {
    return switch (group) {
      ExportColumnGroup.source =>
        isDark ? const Color(0xFF334155) : const Color(0xFFF2F2F2),
      ExportColumnGroup.result =>
        isDark ? const Color(0xFF1B4332) : const Color(0xFFE2EFDA),
      ExportColumnGroup.reference =>
        isDark ? const Color(0xFF1F4E78) : const Color(0xFFDDEBF7),
    };
  }

  Color _headerFg(ExportColumnGroup group, bool isDark) {
    return switch (group) {
      ExportColumnGroup.source =>
        isDark ? const Color(0xFFF1F5F9) : const Color(0xFF1F2937),
      ExportColumnGroup.result =>
        isDark ? const Color(0xFFD8F3DC) : const Color(0xFF1B4332),
      ExportColumnGroup.reference =>
        isDark ? const Color(0xFFE0F2FE) : const Color(0xFF1F4E78),
    };
  }

  Color _previewRowBg(String status, bool isDark) {
    if (isDark) {
      return switch (status) {
        'AUTO' => const Color(0xFF14532D).withAlpha(42),
        'MANUAL' => const Color(0xFF78350F).withAlpha(42),
        'CUSTOM_TEXT' => const Color(0xFF1E3A8A).withAlpha(42),
        'NOT_FOUND' => const Color(0xFF7F1D1D).withAlpha(42),
        _ => Colors.transparent,
      };
    }
    return switch (status) {
      'AUTO' => const Color(0xFFE2EFDA).withAlpha(115),
      'MANUAL' => const Color(0xFFFFF2CC).withAlpha(130),
      'CUSTOM_TEXT' => const Color(0xFFD9E1F2).withAlpha(130),
      'NOT_FOUND' => const Color(0xFFFCE4D6).withAlpha(130),
      _ => Colors.transparent,
    };
  }

  String _cellValue(ExportPreviewRow row, ResolvedExportColumn col) {
    return switch (col.group) {
      ExportColumnGroup.source => row.sourceValues[col.key] ?? '',
      ExportColumnGroup.result => row.resultValues[col.key] ?? '',
      ExportColumnGroup.reference => row.referenceValues[col.key] ?? '',
    };
  }

  Widget _previewDataCell({
    required String value,
    required Color onSurface,
  }) {
    final trimmed = value.trim();
    return Container(
      constraints: const BoxConstraints(minWidth: 112, maxWidth: 230),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: Text(
        trimmed.isEmpty ? '—' : trimmed,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 12,
          color: trimmed.isEmpty ? onSurface.withAlpha(85) : onSurface,
        ),
      ),
    );
  }
}
