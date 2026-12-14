import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kReleaseMode;
import 'package:flutter/material.dart';

import '../models/address_matcher_models.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';
import '../widgets/ios_ui.dart';

/// Карточка выбора одного из двух списков на Шаге 1
/// («Что проверяем» или «С чем сравниваем (Эталон)»).
class SourceSelectorCard extends StatefulWidget {
  final bool isSource;
  final bool isApartmentsMode;
  final String title;
  final String subtitle;
  final IconData icon;
  final Color iconColor;
  final MatcherSideState side;
  final ServerDbSummary? serverDb;
  final bool templatesAvailable;
  final bool uploading;
  final double? uploadProgress;
  final VoidCallback onPickFile;
  final ValueChanged<String> onSelectKind;
  final ValueChanged<String> onSelectTemplateKey;
  final ValueChanged<String> onSelectServerScope;
  final ValueChanged<int?> onSelectBoilerHouse;
  final ValueChanged<MatcherSideState> onSideChanged;

  const SourceSelectorCard({
    super.key,
    required this.isSource,
    this.isApartmentsMode = false,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.iconColor,
    required this.side,
    required this.serverDb,
    required this.templatesAvailable,
    required this.uploading,
    this.uploadProgress,
    required this.onPickFile,
    required this.onSelectKind,
    required this.onSelectTemplateKey,
    required this.onSelectServerScope,
    required this.onSelectBoilerHouse,
    required this.onSideChanged,
  });

  @override
  State<SourceSelectorCard> createState() => _SourceSelectorCardState();
}

class _SourceSelectorCardState extends State<SourceSelectorCard> {
  late bool _showMultiCols = widget.side.columnMode == 'multi';
  bool _showPreview = false;

  @override
  void didUpdateWidget(covariant SourceSelectorCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.side.columnMode == 'multi' && oldWidget.side.columnMode != 'multi') {
      _showMultiCols = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final side = widget.side;
    final sdb = widget.serverDb;
    final sheet = side.currentSheet;
    final cols = sheet?.columns ?? const <String>[];
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: widget.icon,
                color: widget.iconColor,
                size: 36,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      widget.subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: onSurface.withAlpha(155),
                      ),
                    ),
                  ],
                ),
              ),
              if (side.isReady)
                Icon(Icons.check_circle_rounded, color: green, size: 20),
            ],
          ),
          const SizedBox(height: 14),

          // Выбор источника: Файл / База сервера (/ Шаблон)
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<String>(
              segments: [
                const ButtonSegment(
                  value: 'upload',
                  label: Text('Файл'),
                  icon: Icon(Icons.upload_file_rounded, size: 16),
                ),
                ButtonSegment(
                  value: 'server_db',
                  label: Text('База (${sdb?.totalLocations ?? 0})'),
                  icon: const Icon(Icons.storage_rounded, size: 16),
                ),
                if (widget.templatesAvailable)
                  const ButtonSegment(
                    value: 'template',
                    label: Text('Шаблон'),
                    icon: Icon(Icons.description_outlined, size: 16),
                  ),
              ],
              selected: {side.isServerKind ? 'server_db' : side.kind},
              onSelectionChanged: (sel) => widget.onSelectKind(sel.first),
            ),
          ),
          const SizedBox(height: 12),

          if (side.isServerKind) ...[
            if ((sdb?.totalAccounts ?? 0) > 0 || side.kind == 'server_accounts') ...[
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<String>(
                  segments: [
                    ButtonSegment(
                      value: 'server_db',
                      label: Text('Дома (${sdb?.totalLocations ?? 0})'),
                      icon: const Icon(Icons.apartment_rounded, size: 15),
                    ),
                    ButtonSegment(
                      value: 'server_accounts',
                      label: Text('Лицевые счета (${sdb?.totalAccounts ?? 0})'),
                      icon: const Icon(Icons.badge_outlined, size: 15),
                    ),
                  ],
                  selected: {side.kind},
                  onSelectionChanged: (sel) => widget.onSelectKind(sel.first),
                ),
              ),
              const SizedBox(height: 10),
            ],
            DropdownButtonFormField<String>(
              key: ValueKey(
                'scope_${widget.isSource}_${side.kind}_${side.serverScope}',
              ),
              isExpanded: true,
              initialValue: side.serverScope,
              decoration: InputDecoration(
                labelText: side.kind == 'server_accounts'
                    ? 'Какие лицевые счета взять с сервера'
                    : 'Какие дома взять с сервера',
                isDense: true,
              ),
              items: [
                DropdownMenuItem(
                  value: 'all',
                  child: Text(
                    side.kind == 'server_accounts'
                        ? 'Все лицевые счета (${sdb?.totalAccounts ?? 0})'
                        : 'Все дома организации (${sdb?.totalLocations ?? 0})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                DropdownMenuItem(
                  value: 'unlinked',
                  child: Text(
                    side.kind == 'server_accounts'
                        ? 'По домам без котельной'
                        : 'Только без котельной (${sdb?.unlinkedLocations ?? 0})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                DropdownMenuItem(
                  value: 'linked',
                  child: Text(
                    side.kind == 'server_accounts'
                        ? 'По домам с котельной'
                        : 'Только с котельной (${sdb?.linkedLocations ?? 0})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              onChanged: (v) {
                if (v != null) widget.onSelectServerScope(v);
              },
            ),
            if ((sdb?.boilerHouses ?? const []).isNotEmpty) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<int?>(
                key: ValueKey('bh_${widget.isSource}_${side.boilerHouseId}'),
                isExpanded: true,
                initialValue: side.boilerHouseId,
                decoration: const InputDecoration(
                  labelText: 'Котельная (необязательно)',
                  isDense: true,
                ),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('Все котельные'),
                  ),
                  for (final bh in sdb!.boilerHouses)
                    DropdownMenuItem<int?>(
                      value: bh.id,
                      child: Text(bh.name, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: widget.onSelectBoilerHouse,
              ),
            ],
            if (side.serverPreview != null) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      side.kind == 'server_accounts'
                          ? 'Найдено на сервере: ${side.serverPreview!.totalCount} ЛС'
                          : 'Найдено на сервере: ${side.serverPreview!.totalCount} домов',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: accent,
                      ),
                    ),
                  ),
                  if (side.serverPreview!.previewRows.isNotEmpty)
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () =>
                          setState(() => _showPreview = !_showPreview),
                      child: Text(
                        _showPreview ? 'Скрыть пример' : 'Пример строк',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
              if (_showPreview && side.serverPreview!.previewRows.isNotEmpty)
                _buildPreviewTable(
                  context,
                  side.serverPreview!.columns.take(3).toList(),
                  side.serverPreview!.previewRows,
                ),
            ],
          ] else ...[
            if (side.kind == 'upload') ...[
              Row(
                children: [
                  FilledButton.tonalIcon(
                    onPressed: widget.uploading ? null : widget.onPickFile,
                    icon: widget.uploading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.folder_open_rounded, size: 18),
                    label: Text(
                      side.fileInfo == null
                          ? 'Выбрать .xlsx / .csv'
                          : 'Заменить файл',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      side.fileInfo?.filename ?? 'Файл не выбран',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        color: side.fileInfo != null
                            ? onSurface
                            : onSurface.withAlpha(130),
                      ),
                    ),
                  ),
                ],
              ),
              if (widget.uploading && widget.uploadProgress != null) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: widget.uploadProgress!.clamp(0.0, 1.0),
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 4),
                Text(
                  'Загрузка файла: ${(widget.uploadProgress!.clamp(0.0, 1.0) * 100).toStringAsFixed(0)}%',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: accent,
                  ),
                ),
              ],
            ] else
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: side.fileInfo?.templateKey ??
                    (widget.isSource ? 'compare' : 'reference'),
                decoration: const InputDecoration(
                  labelText: 'Файл из папки Шаблоны',
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'compare',
                    child: Text('сравнение.xlsx'),
                  ),
                  DropdownMenuItem(
                    value: 'reference',
                    child: Text('адреса для сравнения.xlsx'),
                  ),
                ],
                onChanged: (k) {
                  if (k != null) widget.onSelectTemplateKey(k);
                },
              ),

            if (side.fileInfo != null && sheet != null) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      sheet.rowCountEstimated
                          ? 'Строк в таблице: ~${sheet.rowCount}'
                          : 'Строк в таблице: ${sheet.rowCount}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (sheet.previewRows.isNotEmpty)
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () =>
                          setState(() => _showPreview = !_showPreview),
                      child: Text(
                        _showPreview ? 'Скрыть пример' : 'Пример строк',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
              if (sheet.largeFileWarning || sheet.rowCount > 50000) ...[
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: AppTheme.orange(context).withAlpha(22),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: AppTheme.orange(context).withAlpha(90),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.schedule_rounded,
                        size: 16,
                        color: AppTheme.orange(context),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          sheet.exceedsMaxRows
                              ? 'Большая таблица (${sheet.rowCount} строк) — обработка займёт несколько минут, будут взяты первые ${side.fileInfo!.maxRowsLimit} строк.'
                              : 'Большая таблица (${sheet.rowCount} строк) — обработка может занять несколько минут.',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.orange(context),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 6),

              if (side.fileInfo!.sheets.length > 1) ...[
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: sheet.name,
                  decoration: const InputDecoration(
                    labelText: 'Лист таблицы',
                    isDense: true,
                  ),
                  items: [
                    for (final s in side.fileInfo!.sheets)
                      DropdownMenuItem(
                        value: s.name,
                        child: Text('${s.name} (${s.rowCount} строк)'),
                      ),
                  ],
                  onChanged: (sn) {
                    if (sn == null) return;
                    final nextSheet = side.fileInfo!.sheets
                        .firstWhere((s) => s.name == sn);
                    widget.onSideChanged(
                      MatcherSideState.fromFile(
                        side.fileInfo!,
                        kind: side.kind,
                        sheet: nextSheet,
                      ),
                    );
                  },
                ),
                const SizedBox(height: 8),
              ],

              // По умолчанию — одна понятная колонка адреса
              if (side.columnMode == 'single') ...[
                _columnDropdown(
                  label: 'Колонка с адресом',
                  value: cols.contains(side.addressColumn)
                      ? side.addressColumn
                      : (cols.isNotEmpty ? cols.first : null),
                  columns: cols,
                  onChanged: (c) =>
                      widget.onSideChanged(side.copyWith(addressColumn: c)),
                ),
                if (widget.isApartmentsMode) ...[
                  const SizedBox(height: 8),
                  _columnDropdown(
                    key: ValueKey(
                      'apt_col_${widget.isSource}_${side.apartmentColumn}_${cols.join("|")}',
                    ),
                    label: 'Колонка с номером квартиры',
                    value: cols.contains(side.apartmentColumn)
                        ? side.apartmentColumn
                        : null,
                    columns: cols,
                    nullable: true,
                    nullLabel: 'Авто (из текста адреса)',
                    onChanged: (c) => widget.onSideChanged(
                      side.copyWith(
                        apartmentColumn: c,
                        clearApartmentColumn: c == null,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 3, left: 2),
                    child: Text(
                      side.apartmentColumn == null
                          ? 'Если квартира указана внутри адреса («… д. 66 кв. 56»), оставьте «Авто».'
                          : 'Если в строке колонка пустая, номер квартиры автоматически возьмётся из текста адреса.',
                      style: TextStyle(
                        fontSize: 11,
                        color: onSurface.withAlpha(140),
                      ),
                    ),
                  ),
                ],
              ],

              // Компактный аккордеон «Собрать из нескольких колонок»
              if (cols.length > 1) ...[
                const SizedBox(height: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () =>
                      setState(() => _showMultiCols = !_showMultiCols),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Icon(
                          _showMultiCols
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 18,
                          color: onSurface.withAlpha(160),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          side.columnMode == 'multi'
                              ? 'Адрес собирается из нескольких колонок'
                              : 'Собрать адрес из нескольких колонок',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: side.columnMode == 'multi'
                                ? accent
                                : onSurface.withAlpha(165),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_showMultiCols) ...[
                  const SizedBox(height: 6),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text(
                      'Объединить город, улицу и дом из разных колонок',
                      style: TextStyle(fontSize: 12.5),
                    ),
                    value: side.columnMode == 'multi',
                    onChanged: (v) => widget.onSideChanged(
                      side.copyWith(columnMode: v ? 'multi' : 'single'),
                    ),
                  ),
                  if (side.columnMode == 'multi') ...[
                    _columnDropdown(
                      label: 'Город / населённый пункт (необязательно)',
                      value: cols.contains(side.localityColumn)
                          ? side.localityColumn
                          : null,
                      columns: cols,
                      nullable: true,
                      onChanged: (c) => widget.onSideChanged(
                        side.copyWith(
                          localityColumn: c,
                          clearLocalityColumn: c == null,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    _columnDropdown(
                      label: 'Улица',
                      value: cols.contains(side.streetColumn)
                          ? side.streetColumn
                          : null,
                      columns: cols,
                      nullable: true,
                      onChanged: (c) => widget.onSideChanged(
                        side.copyWith(
                          streetColumn: c,
                          clearStreetColumn: c == null,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    _columnDropdown(
                      label: 'Дом / корпус',
                      value: cols.contains(side.houseColumn)
                          ? side.houseColumn
                          : null,
                      columns: cols,
                      nullable: true,
                      onChanged: (c) => widget.onSideChanged(
                        side.copyWith(
                          houseColumn: c,
                          clearHouseColumn: c == null,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    _columnDropdown(
                      label: 'Корпус (отдельная колонка)',
                      value: side.corpusColumn,
                      columns: cols,
                      nullable: true,
                      onChanged: (c) => widget.onSideChanged(
                        side.copyWith(corpusColumn: c, clearCorpusColumn: c == null),
                      ),
                    ),
                    const SizedBox(height: 6),
                    _columnDropdown(
                      label: 'Строение (отдельная колонка)',
                      value: side.buildingColumn,
                      columns: cols,
                      nullable: true,
                      onChanged: (c) => widget.onSideChanged(
                        side.copyWith(buildingColumn: c, clearBuildingColumn: c == null),
                      ),
                    ),
                    const SizedBox(height: 6),
                    _columnDropdown(
                      label: 'Литера (отдельная колонка)',
                      value: side.letterColumn,
                      columns: cols,
                      nullable: true,
                      onChanged: (c) => widget.onSideChanged(
                        side.copyWith(letterColumn: c, clearLetterColumn: c == null),
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (widget.isApartmentsMode) ...[
                      _columnDropdown(
                        label: 'Квартира / помещение',
                        value: cols.contains(side.apartmentColumn)
                            ? side.apartmentColumn
                            : null,
                        columns: cols,
                        nullable: true,
                        nullLabel: 'Авто (из текста адреса)',
                        onChanged: (c) => widget.onSideChanged(
                          side.copyWith(
                            apartmentColumn: c,
                            clearApartmentColumn: c == null,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                  ],
                  _columnDropdown(
                    label: 'Колонка ФИАС (необязательно)',
                    value: cols.contains(side.fiasColumn)
                        ? side.fiasColumn
                        : null,
                    columns: cols,
                    nullable: true,
                    onChanged: (c) => widget.onSideChanged(
                      side.copyWith(
                        fiasColumn: c,
                        clearFiasColumn: c == null,
                      ),
                    ),
                  ),
                ],
              ],

              if (_showPreview && sheet.previewRows.isNotEmpty)
                _buildPreviewTable(
                  context,
                  cols.take(4).toList(),
                  sheet.previewRows,
                ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _columnDropdown({
    Key? key,
    required String label,
    required String? value,
    required List<String> columns,
    required ValueChanged<String?> onChanged,
    bool nullable = false,
    String nullLabel = '— Не указана —',
  }) {
    return DropdownButtonFormField<String?>(
      key: key ?? ValueKey('col_${label}_${value}_${columns.join("|")}'),
      isExpanded: true,
      initialValue: value,
      decoration: InputDecoration(labelText: label, isDense: true),
      items: [
        if (nullable)
          DropdownMenuItem<String?>(
            value: null,
            child: Text(nullLabel),
          ),
        for (final c in columns)
          DropdownMenuItem<String?>(
            value: c,
            child: Text(c, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: onChanged,
    );
  }

  Widget _buildPreviewTable(
    BuildContext context,
    List<String> cols,
    List<Map<String, dynamic>> rows,
  ) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(10),
      ),
      padding: const EdgeInsets.all(8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowHeight: 28,
          dataRowMinHeight: 24,
          dataRowMaxHeight: 32,
          columnSpacing: 14,
          horizontalMargin: 6,
          columns: [
            for (final c in cols)
              DataColumn(
                label: Text(
                  c,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
          rows: [
            for (final r in rows.take(4))
              DataRow(
                cells: [
                  for (final c in cols)
                    DataCell(
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 220),
                        child: Text(
                          '${r[c] ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Шторка / диалог «⚙ Настройки и словарь»:
/// убирает с главного экрана все сложные настройки (ИИ / Ollama, DaData,
/// словарь сокращений и сохранённые правила улиц) без потери функций.
class AlgorithmSettingsSheet extends StatefulWidget {
  final TextEditingController dadataKeyCtrl;
  final TextEditingController dadataSecretCtrl;
  final TextEditingController maxCallsCtrl;
  final String dadataMode;
  final ValueChanged<String> onDaDataModeChanged;
  final bool useDadata;
  final ValueChanged<bool> onUseDaDataChanged;
  final bool dadataKeysSavedLocally;
  final bool hasUnsavedDaDataChanges;
  final bool testingDaData;
  final bool? dadataTestOk;
  final String? dadataTestMessage;
  final Future<void> Function() onSaveDaData;
  final Future<void> Function() onTestDaData;
  final Future<void> Function() onDeleteDaData;

  final TextEditingController llmUrlCtrl;
  final TextEditingController llmModelCtrl;
  final TextEditingController llmKeyCtrl;
  final bool useLlm;
  final ValueChanged<bool> onUseLlmChanged;
  final bool llmKeySavedLocally;
  final bool llmServerConfigured;
  final bool hasUnsavedLlmChanges;
  final bool testingLlm;
  final bool? llmTestOk;
  final String? llmTestMessage;
  final List<String> llmAvailableModels;
  final Future<void> Function() onSaveLlm;
  final Future<void> Function() onTestLlm;
  final Future<void> Function() onDeleteLlm;

  final bool llmConsentGranted;
  final bool dadataConsentGranted;
  final Future<void> Function(String provider)? onRevokeAiConsent;

  final bool useLearnedRules;
  final ValueChanged<bool> onUseLearnedRulesChanged;
  final MatcherRulesData? rulesData;
  final bool loadingRules;
  final Future<void> Function() onReloadRules;
  final Future<void> Function(String abbr, String expansion) onAddAbbreviation;
  final Future<void> Function(String abbr) onDeleteAbbreviation;
  final Future<void> Function(int ruleId) onDeleteStreetRule;

  /// Обновляет состояние родителя при перерисовке внутри шторки.
  final VoidCallback onParentChanged;

  const AlgorithmSettingsSheet({
    super.key,
    required this.dadataKeyCtrl,
    required this.dadataSecretCtrl,
    required this.maxCallsCtrl,
    required this.dadataMode,
    required this.onDaDataModeChanged,
    required this.useDadata,
    required this.onUseDaDataChanged,
    required this.dadataKeysSavedLocally,
    required this.hasUnsavedDaDataChanges,
    required this.testingDaData,
    required this.dadataTestOk,
    required this.dadataTestMessage,
    required this.onSaveDaData,
    required this.onTestDaData,
    required this.onDeleteDaData,
    required this.llmUrlCtrl,
    required this.llmModelCtrl,
    required this.llmKeyCtrl,
    required this.useLlm,
    required this.onUseLlmChanged,
    required this.llmKeySavedLocally,
    required this.llmServerConfigured,
    required this.hasUnsavedLlmChanges,
    required this.testingLlm,
    required this.llmTestOk,
    required this.llmTestMessage,
    required this.llmAvailableModels,
    required this.onSaveLlm,
    required this.onTestLlm,
    required this.onDeleteLlm,
    this.llmConsentGranted = false,
    this.dadataConsentGranted = false,
    this.onRevokeAiConsent,
    required this.useLearnedRules,
    required this.onUseLearnedRulesChanged,
    required this.rulesData,
    required this.loadingRules,
    required this.onReloadRules,
    required this.onAddAbbreviation,
    required this.onDeleteAbbreviation,
    required this.onDeleteStreetRule,
    required this.onParentChanged,
  });

  @override
  State<AlgorithmSettingsSheet> createState() => _AlgorithmSettingsSheetState();
}

class _AlgorithmSettingsSheetState extends State<AlgorithmSettingsSheet> {
  int _section = 0; // 0 = Подключения (ИИ и DaData), 1 = Словарь и правила
  bool _showDaDataKey = false;
  bool _showDaDataSecret = false;
  bool _showLlmKey = false;
  bool _showBuiltInAbbrs = false;
  final TextEditingController _abbrCtrl = TextEditingController();
  final TextEditingController _expCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    for (final c in [
      widget.dadataKeyCtrl,
      widget.dadataSecretCtrl,
      widget.maxCallsCtrl,
      widget.llmUrlCtrl,
      widget.llmModelCtrl,
      widget.llmKeyCtrl,
    ]) {
      c.addListener(_refresh);
    }
  }

  void _refresh() {
    if (!mounted) return;
    widget.onParentChanged();
    setState(() {});
  }

  @override
  void dispose() {
    for (final c in [
      widget.dadataKeyCtrl,
      widget.dadataSecretCtrl,
      widget.maxCallsCtrl,
      widget.llmUrlCtrl,
      widget.llmModelCtrl,
      widget.llmKeyCtrl,
    ]) {
      c.removeListener(_refresh);
    }
    _abbrCtrl.dispose();
    _expCtrl.dispose();
    super.dispose();
  }

  bool get _isRemoteBackend {
    final host = (Uri.tryParse(AppConstants.baseUrl)?.host ?? '').toLowerCase();
    return host.isNotEmpty && host != '127.0.0.1' && host != 'localhost';
  }

  bool _isLoopbackUrl(String url) {
    final low = url.trim().toLowerCase();
    return low.contains('127.0.0.1') || low.contains('localhost');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IosSheetHeader(
          title: 'Настройки и словарь',
          subtitle: 'Ключи хранятся только в защищённом хранилище этого устройства',
          icon: Icons.tune_rounded,
          iconColor: AppTheme.accent(context),
          onClose: () => Navigator.of(context).pop(),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment(
                  value: 0,
                  icon: Icon(Icons.auto_awesome_outlined, size: 16),
                  label: Text('ИИ и DaData'),
                ),
                ButtonSegment(
                  value: 1,
                  icon: Icon(Icons.menu_book_outlined, size: 16),
                  label: Text('Словарь и правила'),
                ),
              ],
              selected: {_section},
              onSelectionChanged: (s) => setState(() => _section = s.first),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: _section == 0
                ? [_buildIntegrationsSection(context)]
                : [_buildRulesAndDictSection(context)],
          ),
        ),
      ],
    );
  }

  Widget _buildIntegrationsSection(BuildContext context) {
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final u = Uri.tryParse(AppConstants.baseUrl);
    final host = u?.host ?? 'standart.teploservis05.ru';
    final origin = (u != null && u.hasScheme && u.host.isNotEmpty)
        ? '${u.scheme}://${u.host}${u.hasPort ? ':${u.port}' : ''}'
        : 'https://standart.teploservis05.ru';
    final suggestedGateway = '$origin/ollama/v1';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ── Карточка 1: DaData ─────────────────────────────────────────────
        _integrationBox(
          context,
          icon: Icons.place_outlined,
          title: '1. DaData — стандартизация адресов и ФИАС',
          subtitle:
              'Вставьте ключи из личного кабинета DaData (префиксы Token / X-Secret обрежутся сами).',
          badgeText:
              widget.dadataKeysSavedLocally ? 'Ключи DaData сохранены' : null,
          badgeColor: green,
          trailing: Switch.adaptive(
            value: widget.useDadata,
            onChanged: (v) {
              widget.onUseDaDataChanged(v);
              setState(() {});
            },
          ),
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: widget.dadataKeyCtrl,
                    obscureText: !_showDaDataKey,
                    decoration: InputDecoration(
                      labelText: 'DaData API Token (API-ключ)',
                      hintText: '40 символов после Token',
                      isDense: true,
                      suffixIcon: IconButton(
                        icon: Icon(
                          _showDaDataKey
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 18,
                        ),
                        onPressed: () =>
                            setState(() => _showDaDataKey = !_showDaDataKey),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: widget.dadataSecretCtrl,
                    obscureText: !_showDaDataSecret,
                    decoration: InputDecoration(
                      labelText: 'DaData Secret Key (Секретный ключ)',
                      hintText: widget.dadataMode == 'suggest'
                          ? 'Не обязателен для suggest'
                          : 'Обязателен для clean/address',
                      isDense: true,
                      suffixIcon: IconButton(
                        icon: Icon(
                          _showDaDataSecret
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 18,
                        ),
                        onPressed: () => setState(
                            () => _showDaDataSecret = !_showDaDataSecret),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: widget.dadataMode,
                    decoration: const InputDecoration(
                      labelText: 'Режим DaData',
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'suggest',
                        child: Text(
                          'suggest/address (бесплатный лимит 10 000/день)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      DropdownMenuItem(
                        value: 'clean',
                        child: Text(
                          'clean/address (платный, 20 коп., нужен Secret Key)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        widget.onDaDataModeChanged(v);
                        setState(() {});
                      }
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: widget.maxCallsCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Лимит запросов',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('save_dadata_btn'),
                  onPressed: widget.hasUnsavedDaDataChanges
                      ? () async {
                          await widget.onSaveDaData();
                          if (mounted) setState(() {});
                        }
                      : null,
                  icon: Icon(
                    widget.hasUnsavedDaDataChanges
                        ? Icons.save_outlined
                        : Icons.check_rounded,
                    size: 17,
                  ),
                  label: const Text('Сохранить DaData'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('test_dadata_btn'),
                  onPressed: widget.testingDaData
                      ? null
                      : () async {
                          await widget.onTestDaData();
                          if (mounted) setState(() {});
                        },
                  icon: widget.testingDaData
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.wifi_tethering_rounded, size: 17),
                  label: const Text('Проверить DaData'),
                ),
                TextButton.icon(
                  key: const ValueKey('delete_dadata_btn'),
                  onPressed: () async {
                    await widget.onDeleteDaData();
                    if (mounted) setState(() {});
                  },
                  icon: Icon(Icons.delete_outline_rounded,
                      size: 17, color: red),
                  label: Text('Удалить DaData', style: TextStyle(color: red)),
                ),
              ],
            ),
            if (widget.dadataTestMessage != null) ...[
              const SizedBox(height: 8),
              _statusBanner(
                context,
                ok: widget.dadataTestOk == true,
                message: widget.dadataTestMessage!,
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),

        // ── Карточка 2: Нейросеть (Ollama / OpenRouter) ───────────────────
        _integrationBox(
          context,
          icon: Icons.auto_awesome_outlined,
          title: '2. Нейросеть — разбор спорных адресов (Ollama / OpenRouter)',
          subtitle:
              'Укажите адрес OpenAI-совместимого сервера (/v1), модель и API-ключ.',
          badgeText: widget.llmKeySavedLocally
              ? 'Ключ сохранён в защищённом хранилище устройства'
              : (widget.llmServerConfigured ? 'Ключ задан на сервере' : null),
          badgeColor: widget.llmKeySavedLocally ? green : accent,
          trailing: Switch.adaptive(
            value: widget.useLlm,
            onChanged: (v) {
              widget.onUseLlmChanged(v);
              setState(() {});
            },
          ),
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (_isRemoteBackend)
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    avatar: const Icon(Icons.dns_outlined, size: 15),
                    label: Text(
                      'Ollama ($host)',
                      style: const TextStyle(fontSize: 12),
                    ),
                    onPressed: () {
                      widget.llmUrlCtrl.text = suggestedGateway;
                      widget.llmModelCtrl.text = 'qwen2.5:7b';
                      setState(() {});
                    },
                  ),
                if (defaultTargetPlatform != TargetPlatform.iOS && !kReleaseMode)
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    avatar: const Icon(Icons.computer_rounded, size: 15),
                    label: const Text(
                      'Локальная Ollama (127.0.0.1)',
                      style: TextStyle(fontSize: 12),
                    ),
                    onPressed: () {
                      widget.llmUrlCtrl.text = 'http://127.0.0.1:11435/ollama/v1';
                      widget.llmModelCtrl.text = 'qwen2.5:7b';
                      setState(() {});
                    },
                  ),
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(Icons.cloud_outlined, size: 15),
                  label: const Text(
                    'OpenRouter (облако)',
                    style: TextStyle(fontSize: 12),
                  ),
                  onPressed: () {
                    widget.llmUrlCtrl.text = 'https://openrouter.ai/api/v1';
                    widget.llmModelCtrl.text = 'openai/gpt-4o-mini';
                    setState(() {});
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: widget.llmUrlCtrl,
              decoration: const InputDecoration(
                labelText: 'URL сервера LLM',
                hintText: 'https://standart.teploservis05.ru/ollama/v1',
                isDense: true,
              ),
            ),
            if (_isRemoteBackend && _isLoopbackUrl(widget.llmUrlCtrl.text)) ...[
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: orange.withAlpha(22),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: orange.withAlpha(90)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Приложение подключено к серверу $host — он не видит 127.0.0.1 этого ПК. Используйте шлюз $suggestedGateway.',
                      style: TextStyle(fontSize: 11.5, color: orange),
                    ),
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      onPressed: () {
                        widget.llmUrlCtrl.text = suggestedGateway;
                        if (widget.llmModelCtrl.text.trim().isEmpty) {
                          widget.llmModelCtrl.text = 'qwen2.5:7b';
                        }
                        setState(() {});
                      },
                      icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                      label: Text('Подставить $suggestedGateway'),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: widget.llmModelCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Модель LLM',
                      hintText: 'qwen2.5:7b',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: widget.llmKeyCtrl,
                    obscureText: !_showLlmKey,
                    decoration: InputDecoration(
                      labelText: 'API-ключ LLM',
                      hintText: 'sk-ollama-...',
                      isDense: true,
                      suffixIcon: IconButton(
                        icon: Icon(
                          _showLlmKey
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 18,
                        ),
                        onPressed: () =>
                            setState(() => _showLlmKey = !_showLlmKey),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('save_llm_btn'),
                  onPressed: widget.hasUnsavedLlmChanges
                      ? () async {
                          await widget.onSaveLlm();
                          if (mounted) setState(() {});
                        }
                      : null,
                  icon: Icon(
                    widget.hasUnsavedLlmChanges
                        ? Icons.save_outlined
                        : Icons.check_rounded,
                    size: 17,
                  ),
                  label: const Text('Сохранить ключ'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('test_llm_btn'),
                  onPressed: widget.testingLlm
                      ? null
                      : () async {
                          await widget.onTestLlm();
                          if (mounted) setState(() {});
                        },
                  icon: widget.testingLlm
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.wifi_tethering_rounded, size: 17),
                  label: const Text('Проверить подключение'),
                ),
                TextButton.icon(
                  key: const ValueKey('delete_llm_btn'),
                  onPressed: () async {
                    await widget.onDeleteLlm();
                    if (mounted) setState(() {});
                  },
                  icon: Icon(Icons.delete_outline_rounded,
                      size: 17, color: red),
                  label: Text('Удалить ключ', style: TextStyle(color: red)),
                ),
              ],
            ),
            if (widget.llmTestMessage != null) ...[
              const SizedBox(height: 8),
              _statusBanner(
                context,
                ok: widget.llmTestOk == true,
                message: widget.llmTestMessage!,
                models: widget.llmAvailableModels,
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        _buildPrivacyConsentCard(context),
      ],
    );
  }

  Widget _buildPrivacyConsentCard(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.privacy_tip_outlined, size: 18, color: accent),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Согласие на передачу данных (ИИ и DaData)',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Передаются только спорные адреса при ручном запуске проверки. Согласие можно отозвать в любой момент.',
            style: TextStyle(
              fontSize: 12,
              color: onSurface.withAlpha(160),
              height: 1.35,
            ),
          ),
          const SizedBox(height: 10),
          _buildConsentStatusRow(
            context,
            key: const ValueKey('revoke_llm_consent_btn'),
            label: 'Нейросеть (LLM)',
            granted: widget.llmConsentGranted,
            green: green,
            red: red,
            onRevoke: widget.onRevokeAiConsent == null
                ? null
                : () async {
                    await widget.onRevokeAiConsent!('llm');
                    if (mounted) setState(() {});
                  },
          ),
          const SizedBox(height: 6),
          _buildConsentStatusRow(
            context,
            key: const ValueKey('revoke_dadata_consent_btn'),
            label: 'DaData API',
            granted: widget.dadataConsentGranted,
            green: green,
            red: red,
            onRevoke: widget.onRevokeAiConsent == null
                ? null
                : () async {
                    await widget.onRevokeAiConsent!('dadata');
                    if (mounted) setState(() {});
                  },
          ),
        ],
      ),
    );
  }

  Widget _buildConsentStatusRow(
    BuildContext context, {
    required Key key,
    required String label,
    required bool granted,
    required Color green,
    required Color red,
    required Future<void> Function()? onRevoke,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Row(
      children: [
        Icon(
          granted ? Icons.check_circle_outline_rounded : Icons.block_rounded,
          size: 16,
          color: granted ? green : onSurface.withAlpha(120),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '$label: ${granted ? 'разрешено' : 'не выдано'}',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: onSurface,
            ),
          ),
        ),
        if (granted && onRevoke != null)
          TextButton(
            key: key,
            onPressed: onRevoke,
            style: TextButton.styleFrom(
              foregroundColor: red,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('Отозвать', style: TextStyle(fontSize: 12.5)),
          ),
      ],
    );
  }

  Widget _buildRulesAndDictSection(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final red = AppTheme.red(context);
    final rules = widget.rulesData;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Сохранённые правила улиц',
                      style:
                          TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Обновить список',
                    icon: const Icon(Icons.refresh_rounded, size: 19),
                    onPressed: () async {
                      await widget.onReloadRules();
                      if (mounted) setState(() {});
                    },
                  ),
                ],
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('Учитывать запомненные правила при сравнении'),
                value: widget.useLearnedRules,
                onChanged: (v) {
                  widget.onUseLearnedRulesChanged(v);
                  setState(() {});
                },
              ),
              const SizedBox(height: 6),
              if (widget.loadingRules)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if ((rules?.streetRules ?? const []).isEmpty)
                Text(
                  'Пока нет сохранённых правил. Когда вы нажмёте «Запомнить для всей улицы», соответствие появится здесь.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: onSurface.withAlpha(155),
                  ),
                )
              else
                for (final rule in rules!.streetRules)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.link_rounded, size: 18),
                    title: Text(
                      '${rule.srcStreetKey}  →  ${rule.refStreetKey}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    trailing: IconButton(
                      icon: Icon(Icons.delete_outline_rounded, color: red),
                      tooltip: 'Удалить правило',
                      onPressed: () async {
                        await widget.onDeleteStreetRule(rule.id);
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Словарь сокращений',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              const SizedBox(height: 4),
              Text(
                'Помогает расшифровывать местные сокращения улиц до начала поиска.',
                style: TextStyle(
                  fontSize: 12,
                  color: onSurface.withAlpha(155),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _abbrCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Сокращение (напр. буйн)',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _expCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Полное название (напр. буйнакского)',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () async {
                      final a = _abbrCtrl.text.trim();
                      final e = _expCtrl.text.trim();
                      if (a.isEmpty || e.isEmpty) return;
                      await widget.onAddAbbreviation(a, e);
                      _abbrCtrl.clear();
                      _expCtrl.clear();
                      if (mounted) setState(() {});
                    },
                    child: const Text('Добавить'),
                  ),
                ],
              ),
              if ((rules?.customAbbreviations ?? const []).isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text(
                  'Добавленные вами',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                for (final ab in rules!.customAbbreviations)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${ab.abbr}  →  ${ab.expansion}'),
                    trailing: IconButton(
                      icon: Icon(Icons.delete_outline_rounded,
                          size: 18, color: red),
                      onPressed: () async {
                        await widget.onDeleteAbbreviation(ab.abbr);
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
              ],
              if ((rules?.defaultAbbreviations ?? const {}).isNotEmpty) ...[
                const SizedBox(height: 8),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                  ),
                  onPressed: () =>
                      setState(() => _showBuiltInAbbrs = !_showBuiltInAbbrs),
                  icon: Icon(
                    _showBuiltInAbbrs
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 18,
                  ),
                  label: Text(
                    'Встроенные сокращения (${rules!.defaultAbbreviations.length})',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
                if (_showBuiltInAbbrs)
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final e in rules.defaultAbbreviations.entries)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                            '${e.key} → ${e.value}',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                    ],
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _integrationBox(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    String? badgeText,
    Color? badgeColor,
    Widget? trailing,
    required List<Widget> children,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Icon(icon, size: 18, color: AppTheme.accent(context)),
                        Text(
                          title,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (badgeText != null && badgeText.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: (badgeColor ?? AppTheme.green(context))
                                  .withAlpha(28),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              badgeText,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: badgeColor ?? AppTheme.green(context),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: onSurface.withAlpha(155),
                      ),
                    ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  Widget _statusBanner(
    BuildContext context, {
    required bool ok,
    required String message,
    List<String> models = const [],
  }) {
    final color = ok ? AppTheme.green(context) : AppTheme.red(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withAlpha(22),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withAlpha(90)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                ok
                    ? Icons.check_circle_outline_rounded
                    : Icons.error_outline_rounded,
                size: 18,
                color: color,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
              ),
            ],
          ),
          if (models.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final m in models.take(12))
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(m, style: const TextStyle(fontSize: 11.5)),
                    onPressed: () {
                      widget.llmModelCtrl.text = m;
                      setState(() {});
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
