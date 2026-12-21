import 'dart:async';

import 'package:flutter/material.dart';

import '../models/import_policy_models.dart';
import '../utils/app_theme.dart';
import 'address_matcher_widgets.dart';
import 'ios_ui.dart';
import 'missing_house_policy_card.dart';
import 'review_common_widgets.dart';
import '../utils/directory_search.dart';

/// Режим отображения списка предпросмотра.
enum PreviewViewMode { byHouse, flat }

/// Вкладки-фильтры предпросмотра Dry-Run.
abstract final class PreviewFilterKeys {
  static const String all = 'all';
  static const String update = 'update';
  static const String create = 'create';
  static const String conflicts = 'conflicts';
  static const String missingHouse = 'missing_house';
  static const String skip = 'skip';
}

/// Живой пересчёт итогов с учётом ручных правок оператора (`ItemOverrides`).
class PreviewLiveSummary {
  final int willCreate;
  final int willUpdate;
  final int fieldsChanged;
  final int willSkip;
  final int remainingProblems;

  const PreviewLiveSummary({
    required this.willCreate,
    required this.willUpdate,
    required this.fieldsChanged,
    required this.willSkip,
    required this.remainingProblems,
  });
}

/// Интерактивный менеджер предпросмотра Dry-Run (Этап 3B).
///
/// Визуально и архитектурно построен по образцу [AddressCompareScreen]:
///   * 6 фильтров-вкладок со счётчиками ([ReviewFilterPillBar]);
///   * поиск с debounce 180 мс, переключение «По домам / Плоский список»;
///   * виртуализированный `ListView.builder` в обоих режимах;
///   * предупреждение об усечении и честные массовые кнопки «показанные (N из M)»;
///   * кнопка «Пересчитать предпросмотр» (`dry_run=true` с текущими `item_overrides`);
///   * адаптивная вёрстка: Split View (`>= 960px`, правая панель `440px` + `← Пред. | След. →`)
///     и `DraggableScrollableSheet` (`< 960px`);
///   * липкая нижняя панель итогов с пересчётом на лету и кнопкой «Применить загрузку».
class ImportPreviewManager extends StatefulWidget {
  final ImportExecutionResult result;
  final ItemOverrides overrides;
  final List<BoilerHouseOption> boilerHouses;
  final int? defaultBoilerHouseId;
  final bool busy;
  final bool busyRecalculate;
  final bool fullScreen;
  final ValueChanged<ItemOverrides> onOverridesChanged;
  final VoidCallback? onRecalculatePreview;
  final VoidCallback? onApply;
  final VoidCallback? onOpenFullScreen;

  const ImportPreviewManager({
    super.key,
    required this.result,
    required this.overrides,
    this.boilerHouses = const [],
    this.defaultBoilerHouseId,
    this.busy = false,
    this.busyRecalculate = false,
    this.fullScreen = false,
    required this.onOverridesChanged,
    this.onRecalculatePreview,
    this.onApply,
    this.onOpenFullScreen,
  });

  @override
  State<ImportPreviewManager> createState() => _ImportPreviewManagerState();
}

class _ImportPreviewManagerState extends State<ImportPreviewManager> {
  String _activeFilter = PreviewFilterKeys.all;
  PreviewViewMode _viewMode = PreviewViewMode.byHouse;
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  String _searchQuery = '';
  String? _selectedItemKey;

  // Выбор строки и обновления прогресса не меняют состав предпросмотра.
  // Не фильтруем и не сортируем заново тысячи адресов при каждом build.
  (String, String, Set<String>?)? _filterKey;
  late List<PreviewItem> _filtered;
  List<_HousePreviewGroup>? _groups;
  PreviewLiveSummary? _summary;
  List<PreviewItem>? _conflicts;

  @override
  void initState() {
    super.initState();
    _activeFilter = _pickInitialFilter(widget.result);
    _viewMode = _hasHousesForGrouping(widget.result.previewItems)
        ? PreviewViewMode.byHouse
        : PreviewViewMode.flat;
  }

  @override
  void didUpdateWidget(covariant ImportPreviewManager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.result, widget.result)) {
      _filterKey = null;
      _conflicts = null;
      _summary = null;
      final hasSelected = _selectedItemKey != null &&
          widget.result.previewItems
              .any((e) => e.itemKey == _selectedItemKey);
      if (!hasSelected) {
        _selectedItemKey = null;
      }
    }
    if (!identical(oldWidget.overrides, widget.overrides)) _summary = null;
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  static bool _hasHousesForGrouping(List<PreviewItem> items) =>
      items.any((e) => (e.houseLabel ?? '').trim().isNotEmpty || e.entity == 'house');

  static String _pickInitialFilter(ImportExecutionResult res) {
    final meta = res.previewMeta;
    final conflicts = meta != null
        ? meta.conflictsAndDuplicatesTotal
        : res.previewItems.where((e) => e.isConflictOrDuplicate).length;
    if (conflicts > 0) return PreviewFilterKeys.conflicts;
    final missing = meta != null
        ? meta.countStatus('missing_house')
        : res.previewItems.where((e) => e.status == 'missing_house').length;
    if (missing > 0) return PreviewFilterKeys.missingHouse;
    return PreviewFilterKeys.all;
  }

  void _onSearchChanged(String raw) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      setState(() => _searchQuery = raw.trim().toLowerCase());
    });
  }

  List<PreviewItem> get _allItems => widget.result.previewItems;

  bool _matchesTab(PreviewItem item, String tab) => switch (tab) {
        PreviewFilterKeys.all => true,
        PreviewFilterKeys.update => item.status == 'update',
        PreviewFilterKeys.create => item.status == 'create',
        PreviewFilterKeys.conflicts => item.isConflictOrDuplicate,
        PreviewFilterKeys.missingHouse => item.status == 'missing_house',
        PreviewFilterKeys.skip =>
          item.status == 'skip' || widget.overrides.isExcluded(item.itemKey),
        _ => true,
      };

  bool _matchesSearch(PreviewItem item, String q, AddressSearchQuery search) {
    if (q.isEmpty) return true;
    if (item.title.toLowerCase().contains(q)) return true;
    if (item.subtitle.toLowerCase().contains(q)) return true;
    if (search.matches(item.houseLabel ?? '', extra: [
      if (item.entity == 'house') item.title,
      item.subtitle,
      item.conflictDetails?.address,
    ])) {
      return true;
    }
    for (final ch in item.changes) {
      if (ch.fieldLabel.toLowerCase().contains(q) ||
          ch.oldDisplay.toLowerCase().contains(q) ||
          ch.newDisplay.toLowerCase().contains(q)) {
        return true;
      }
    }
    final cd = item.conflictDetails;
    if (cd != null) {
      if ((cd.value?.toString().toLowerCase() ?? '').contains(q)) return true;
      if ((cd.address?.toLowerCase() ?? '').contains(q)) return true;
      if ((cd.existingOwner?.accountNumber?.toLowerCase() ?? '').contains(q)) {
        return true;
      }
      if ((cd.existingOwner?.fio?.toLowerCase() ?? '').contains(q)) return true;
    }
    return false;
  }

  List<PreviewItem> _filteredItems() {
    final key = (
      _activeFilter,
      _searchQuery,
      _activeFilter == PreviewFilterKeys.skip ? widget.overrides.excludedItems : null,
    );
    if (_filterKey != key) {
      final search = AddressSearchQuery(_searchQuery);
      _filtered = _activeFilter == PreviewFilterKeys.all && _searchQuery.isEmpty
          ? _allItems
          : _allItems
              .where((item) => _matchesTab(item, _activeFilter) &&
                  _matchesSearch(item, _searchQuery, search))
              .toList(growable: false);
      _filterKey = key;
      _groups = null;
    }
    return _filtered;
  }

  int _tabTotalCount(String tab) {
    final meta = widget.result.previewMeta;
    if (meta == null) {
      return _allItems.where((it) => _matchesTab(it, tab)).length;
    }
    return switch (tab) {
      PreviewFilterKeys.all => meta.totalItems,
      PreviewFilterKeys.update => meta.countStatus('update'),
      PreviewFilterKeys.create => meta.countStatus('create'),
      PreviewFilterKeys.conflicts => meta.conflictsAndDuplicatesTotal,
      PreviewFilterKeys.missingHouse => meta.countStatus('missing_house'),
      PreviewFilterKeys.skip => meta.countStatus('skip'),
      _ => meta.totalItems,
    };
  }

  bool _isEffectiveChangeApplied(PreviewItem item, PreviewFieldChange ch) {
    final fOvr = widget.overrides.fieldModeFor(item.itemKey, ch.field) ??
        widget.overrides.fieldModeFor(item.itemKey, ch.policyKey);
    final iMode = widget.overrides.itemModeFor(item.itemKey);
    final effMode = fOvr ?? iMode;
    if (effMode == null) return ch.applied;
    return switch (effMode) {
      FieldUpdateMode.skip => false,
      FieldUpdateMode.overwrite => true,
      FieldUpdateMode.fillEmpty => ch.oldValue == null ||
          ch.oldValue.toString().trim().isEmpty ||
          ch.oldValue == 0,
    };
  }

  PreviewLiveSummary _computeLiveSummary() {
    var willCreate = 0;
    var willUpdate = 0;
    var fieldsChanged = 0;
    var willSkip = 0;
    var remainingProblems = 0;

    final ovr = widget.overrides;
    final meta = widget.result.previewMeta;
    final shown = <String, int>{};

    for (final item in _allItems) {
      if (meta?.truncated == true) {
        shown[item.status] = (shown[item.status] ?? 0) + 1;
      }
      if (ovr.isExcluded(item.itemKey)) {
        willSkip++;
        continue;
      }
      if (item.status == 'missing_house') {
        final addr = item.conflictDetails?.address ?? item.title;
        final addrKey = item.conflictDetails?.addressKey ?? item.houseKey;
        final action = ovr.missingHouseActionFor(addr, addrKey);
        if (action != null && action.isCreate) {
          willCreate++;
        } else {
          willSkip++;
          if (action == null) remainingProblems++;
        }
        continue;
      }
      if (item.status == 'ambiguous') {
        final addr = item.conflictDetails?.address ?? item.title;
        final addrKey = item.conflictDetails?.addressKey ?? item.houseKey;
        final res = ovr.ambiguousResolutionFor(addr, addrKey);
        if (res is int) {
          willUpdate++;
        } else if (res == 'skip') {
          willSkip++;
        } else {
          willSkip++;
          remainingProblems++;
        }
        continue;
      }
      if (item.status == 'conflict' || item.status == 'duplicate') {
        final conflictField = item.conflictDetails?.field;
        final skippedField = conflictField != null &&
            ovr.fieldModeFor(item.itemKey, conflictField) ==
                FieldUpdateMode.skip;
        if (skippedField) {
          final appliedCount = item.changes
              .where((c) => _isEffectiveChangeApplied(item, c))
              .length;
          if (appliedCount > 0) {
            willUpdate++;
            fieldsChanged += appliedCount;
          } else {
            willSkip++;
          }
        } else {
          remainingProblems++;
          willSkip++;
        }
        continue;
      }
      if (item.status == 'create') {
        willCreate++;
        fieldsChanged += item.changes
            .where((c) => _isEffectiveChangeApplied(item, c))
            .length;
        continue;
      }
      if (item.status == 'update') {
        if (item.changes.isEmpty) {
          willUpdate++;
        } else {
          final appliedCount = item.changes
              .where((c) => _isEffectiveChangeApplied(item, c))
              .length;
          if (appliedCount > 0) {
            willUpdate++;
            fieldsChanged += appliedCount;
          } else {
            willSkip++;
          }
        }
        continue;
      }
      // status == 'skip'
      final appliedCount = item.changes
          .where((c) => _isEffectiveChangeApplied(item, c))
          .length;
      if (appliedCount > 0) {
        willUpdate++;
        fieldsChanged += appliedCount;
      } else {
        willSkip++;
      }
    }

    // У проблемных строк тоже есть серверный лимит. Неразрешённые
    // конфликты и отсутствующие дома вне выборки остаются пропущенными.
    if (meta != null && meta.truncated) {
      int hidden(String status) {
        final count = meta.countStatus(status) - (shown[status] ?? 0);
        return count > 0 ? count : 0;
      }
      final hiddenProblems = hidden('missing_house') + hidden('ambiguous') +
          hidden('duplicate') + hidden('conflict');
      willCreate += hidden('create');
      willUpdate += hidden('update');
      willSkip += hidden('skip') + hiddenProblems;
      remainingProblems += hiddenProblems;
    }

    return PreviewLiveSummary(
      willCreate: willCreate,
      willUpdate: willUpdate,
      fieldsChanged: fieldsChanged,
      willSkip: willSkip,
      remainingProblems: remainingProblems,
    );
  }

  List<_HousePreviewGroup> _buildHouseGroups(List<PreviewItem> items) {
    final map = <String, _HousePreviewGroupBuilder>{};
    for (final item in items) {
      final key = (item.houseKey != null && item.houseKey!.trim().isNotEmpty)
          ? item.houseKey!.trim()
          : ((item.houseLabel != null && item.houseLabel!.trim().isNotEmpty)
              ? item.houseLabel!.trim()
              : '__no_house__');
      final label = (item.houseLabel != null && item.houseLabel!.trim().isNotEmpty)
          ? item.houseLabel!.trim()
          : (item.entity == 'house' ? item.title : 'Без привязки к дому');
      final builder = map.putIfAbsent(
        key,
        () => _HousePreviewGroupBuilder(groupKey: key, label: label),
      );
      if (item.entity == 'house' && builder.houseItem == null) {
        builder.houseItem = item;
      } else {
        builder.children.add(item);
      }
    }
    final groups = map.values.map((b) => b.build()).toList();
    // Проблемные дома — наверх, затем по названию.
    groups.sort((a, b) {
      final aProb = a.hasProblems ? 0 : 1;
      final bProb = b.hasProblems ? 0 : 1;
      if (aProb != bProb) return aProb.compareTo(bProb);
      return a.label.compareTo(b.label);
    });
    return groups;
  }

  void _openItemDetail(
    BuildContext context,
    PreviewItem item,
    List<PreviewItem> currentFiltered,
    bool isWide,
  ) {
    if (isWide) {
      setState(() => _selectedItemKey = item.itemKey);
      return;
    }
    _showMobileDetailSheet(context, item, currentFiltered);
  }

  void _showMobileDetailSheet(
    BuildContext context,
    PreviewItem initialItem,
    List<PreviewItem> currentFiltered,
  ) {
    var activeKey = initialItem.itemKey;
    var localOverrides = widget.overrides;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final idx =
                currentFiltered.indexWhere((e) => e.itemKey == activeKey);
            final current = idx >= 0 ? currentFiltered[idx] : initialItem;
            return DraggableScrollableSheet(
              initialChildSize: 0.85,
              minChildSize: 0.5,
              maxChildSize: 0.95,
              expand: false,
              builder: (_, scrollCtrl) {
                return Container(
                  key: const ValueKey('preview_mobile_detail_sheet'),
                  decoration: BoxDecoration(
                    color: Theme.of(ctx).scaffoldBackgroundColor,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(AppTheme.sheetCornerRadius),
                    ),
                  ),
                  child: _PreviewDetailPanel(
                    item: current,
                    overrides: localOverrides,
                    boilerHouses: widget.boilerHouses,
                    defaultBoilerHouseId: widget.defaultBoilerHouseId,
                    scrollController: scrollCtrl,
                    canPrev: idx > 0,
                    canNext: idx >= 0 && idx < currentFiltered.length - 1,
                    positionLabel: idx >= 0
                        ? '${idx + 1} / ${currentFiltered.length}'
                        : null,
                    onPrev: idx > 0
                        ? () => setSheetState(
                              () => activeKey = currentFiltered[idx - 1].itemKey,
                            )
                        : null,
                    onNext: idx >= 0 && idx < currentFiltered.length - 1
                        ? () => setSheetState(
                              () => activeKey = currentFiltered[idx + 1].itemKey,
                            )
                        : null,
                    onClose: () => Navigator.of(ctx).pop(),
                    onOverridesChanged: (next) {
                      setSheetState(() => localOverrides = next);
                      widget.onOverridesChanged(next);
                    },
                    onRecalculatePreview: widget.onRecalculatePreview != null
                        ? () {
                            Navigator.of(ctx).pop();
                            widget.onRecalculatePreview?.call();
                          }
                        : null,
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    final meta = widget.result.previewMeta;
    final truncated = meta?.truncated ?? false;
    final filtered = _filteredItems();
    final summary = _summary ??= _computeLiveSummary();
    final tabTotal = _tabTotalCount(_activeFilter);

    final conflictItems = _conflicts ??=
        _allItems.where((e) => e.isConflictOrDuplicate).toList();

    final tabs = <ReviewFilterTab>[
      ReviewFilterTab(
        keyValue: PreviewFilterKeys.all,
        label: 'Все',
        count: _tabTotalCount(PreviewFilterKeys.all),
        color: accent,
        widgetKey: const ValueKey('preview_tab_all'),
      ),
      ReviewFilterTab(
        keyValue: PreviewFilterKeys.update,
        label: 'Замены',
        count: _tabTotalCount(PreviewFilterKeys.update),
        color: accent,
        widgetKey: const ValueKey('preview_tab_update'),
      ),
      ReviewFilterTab(
        keyValue: PreviewFilterKeys.create,
        label: 'Новые',
        count: _tabTotalCount(PreviewFilterKeys.create),
        color: green,
        widgetKey: const ValueKey('preview_tab_create'),
      ),
      ReviewFilterTab(
        keyValue: PreviewFilterKeys.conflicts,
        label: 'Дубли и конфликты',
        count: _tabTotalCount(PreviewFilterKeys.conflicts),
        color: red,
        widgetKey: const ValueKey('preview_tab_conflicts'),
      ),
      ReviewFilterTab(
        keyValue: PreviewFilterKeys.missingHouse,
        label: 'Отсутствующие дома',
        count: _tabTotalCount(PreviewFilterKeys.missingHouse),
        color: orange,
        widgetKey: const ValueKey('preview_tab_missing_house'),
      ),
      ReviewFilterTab(
        keyValue: PreviewFilterKeys.skip,
        label: 'Пропущено',
        count: _tabTotalCount(PreviewFilterKeys.skip),
        color: cs.onSurfaceVariant,
        widgetKey: const ValueKey('preview_tab_skip'),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 960;
        final selectedIdx = _selectedItemKey == null
            ? -1
            : filtered.indexWhere((e) => e.itemKey == _selectedItemKey);
        final selectedItem = selectedIdx >= 0
            ? filtered[selectedIdx]
            : (isWide && filtered.isNotEmpty ? filtered.first : null);
        final effSelectedIdx = selectedItem != null
            ? filtered.indexWhere((e) => e.itemKey == selectedItem.itemKey)
            : -1;

        final isCompactHeader = constraints.maxWidth < 640;
        final recalcButton = widget.onRecalculatePreview != null
            ? OutlinedButton.icon(
                key: const ValueKey('preview_recalculate_btn'),
                onPressed: widget.busy ? null : widget.onRecalculatePreview,
                icon: widget.busyRecalculate
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 17),
                label: Text(
                  widget.busyRecalculate
                      ? 'Пересчёт…'
                      : 'Пересчитать предпросмотр',
                  style: const TextStyle(fontSize: 12.5),
                ),
              )
            : null;

        final headerBlock = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Шапка предпросмотра (в стиле AddressCompareScreen)
            Row(
              children: [
                IosSquircleIcon(
                  icon: Icons.compare_arrows_rounded,
                  color: accent,
                  size: 32,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Интерактивный предпросмотр (Было → Стало)',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'Снимите галочки с ненужных строк/полей или разрешите конфликты до записи в базу',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: cs.onSurface.withAlpha(155),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!isCompactHeader && recalcButton != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: recalcButton,
                  ),
                if (!widget.fullScreen && widget.onOpenFullScreen != null)
                  IconButton(
                    key: const ValueKey('preview_fullscreen_btn'),
                    tooltip: 'Открыть предпросмотр на весь экран',
                    onPressed: widget.onOpenFullScreen,
                    icon: const Icon(Icons.open_in_full_rounded, size: 20),
                  ),
              ],
            ),
            if (isCompactHeader && recalcButton != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: recalcButton,
              ),
            ],
            const SizedBox(height: 10),

            // 6 фильтров-вкладок со счётчиками
            ReviewFilterPillBar(
              tabs: tabs,
              activeKey: _activeFilter,
              onSelected: (key) => setState(() {
                _activeFilter = key;
                _selectedItemKey = null;
              }),
            ),
            const SizedBox(height: 10),

            // Строка поиска + переключатель «По домам / Плоский список»
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: 220,
                    maxWidth: isWide ? 420 : constraints.maxWidth,
                  ),
                  child: TextField(
                    key: const ValueKey('preview_search_field'),
                    controller: _searchCtrl,
                    onChanged: _onSearchChanged,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Поиск по ЛС, ФИО, адресу, значению поля…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              tooltip: 'Очистить',
                              icon: const Icon(Icons.close_rounded, size: 16),
                              onPressed: () {
                                _searchDebounce?.cancel();
                                _searchCtrl.clear();
                                setState(() => _searchQuery = '');
                              },
                            )
                          : null,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                  ),
                ),
                SegmentedButton<PreviewViewMode>(
                  key: const ValueKey('preview_view_mode_segment'),
                  segments: const [
                    ButtonSegment(
                      value: PreviewViewMode.byHouse,
                      icon: Icon(Icons.apartment_rounded, size: 16),
                      label: Text('По домам', style: TextStyle(fontSize: 12.5)),
                    ),
                    ButtonSegment(
                      value: PreviewViewMode.flat,
                      icon: Icon(Icons.view_list_rounded, size: 16),
                      label: Text(
                        'Плоский список',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                  selected: {_viewMode},
                  onSelectionChanged: (s) =>
                      setState(() => _viewMode = s.first),
                ),
              ],
            ),

            // Предупреждение об усечении при preview_meta.truncated == true
            if (truncated && meta != null) ...[
              const SizedBox(height: 10),
              IosGlassCard(
                key: const ValueKey('preview_truncated_banner'),
                tintColor: orange,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded, size: 18, color: orange),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Показаны ${meta.returnedItems} из ${meta.totalItems} записей (лимит обычных строк: ${meta.previewLimit}). '
                        'Поиск и массовые действия доступны для показанных строк. '
                        'При загрузке обрабатывается весь файл.',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.32,
                          color: orange,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // Панель массовых действий (честные подписи при truncated)
            const SizedBox(height: 8),
            IosGlassCard(
              tintColor: accent,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('preview_bulk_select_btn'),
                    onPressed: filtered.isEmpty
                        ? null
                        : () => widget.onOverridesChanged(
                              widget.overrides.setExcludedBulk(
                                filtered.map((e) => e.itemKey),
                                false,
                              ),
                            ),
                    icon: const Icon(Icons.check_box_outlined, size: 16),
                    label: Text(
                      truncated
                          ? 'Выбрать показанные (${filtered.length} из $tabTotal)'
                          : 'Выбрать все (${filtered.length})',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('preview_bulk_deselect_btn'),
                    onPressed: filtered.isEmpty
                        ? null
                        : () => widget.onOverridesChanged(
                              widget.overrides.setExcludedBulk(
                                filtered.map((e) => e.itemKey),
                                true,
                              ),
                            ),
                    icon: const Icon(
                      Icons.check_box_outline_blank_rounded,
                      size: 16,
                    ),
                    label: Text(
                      truncated
                          ? 'Снять показанные (${filtered.length} из $tabTotal)'
                          : 'Снять все (${filtered.length})',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  if (conflictItems.isNotEmpty)
                    OutlinedButton.icon(
                      key: const ValueKey('preview_bulk_exclude_conflicts_btn'),
                      onPressed: () => widget.onOverridesChanged(
                        widget.overrides.setExcludedBulk(
                          conflictItems.map((e) => e.itemKey),
                          true,
                        ),
                      ),
                      icon: Icon(Icons.block_rounded, size: 16, color: red),
                      label: Text(
                        truncated
                            ? 'Исключить показанные конфликты (${conflictItems.length})'
                            : 'Исключить все конфликты (${conflictItems.length})',
                        style: TextStyle(fontSize: 12, color: red),
                      ),
                    ),
                  if (widget.overrides.isNotEmpty)
                    TextButton.icon(
                      key: const ValueKey('preview_bulk_reset_btn'),
                      onPressed: () =>
                          widget.onOverridesChanged(const ItemOverrides()),
                      icon: const Icon(Icons.restart_alt_rounded, size: 16),
                      label: Text(
                        'Сбросить правки (${widget.overrides.totalOverridesCount})',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );

        final listBody = _buildListContent(
          context,
          filtered: filtered,
          isWide: isWide,
          selectedKey: selectedItem?.itemKey,
        );

        final workspace = isWide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: listBody),
                  const SizedBox(width: 12),
                  SizedBox(
                    key: const ValueKey('preview_split_detail_panel'),
                    width: 440,
                    child: IosGlassCard(
                      padding: EdgeInsets.zero,
                      child: selectedItem == null
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  'Выберите запись слева, чтобы посмотреть diff «Было → Стало» или разрешить конфликт',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: cs.onSurface.withAlpha(150),
                                  ),
                                ),
                              ),
                            )
                          : _PreviewDetailPanel(
                              item: selectedItem,
                              overrides: widget.overrides,
                              boilerHouses: widget.boilerHouses,
                              defaultBoilerHouseId:
                                  widget.defaultBoilerHouseId,
                              canPrev: effSelectedIdx > 0,
                              canNext: effSelectedIdx >= 0 &&
                                  effSelectedIdx < filtered.length - 1,
                              positionLabel: effSelectedIdx >= 0
                                  ? '${effSelectedIdx + 1} / ${filtered.length}'
                                  : null,
                              onPrev: effSelectedIdx > 0
                                  ? () => setState(
                                        () => _selectedItemKey =
                                            filtered[effSelectedIdx - 1]
                                                .itemKey,
                                      )
                                  : null,
                              onNext: effSelectedIdx >= 0 &&
                                      effSelectedIdx < filtered.length - 1
                                  ? () => setState(
                                        () => _selectedItemKey =
                                            filtered[effSelectedIdx + 1]
                                                .itemKey,
                                      )
                                  : null,
                              onOverridesChanged: widget.onOverridesChanged,
                              onRecalculatePreview: widget.onRecalculatePreview,
                            ),
                    ),
                  ),
                ],
              )
            : listBody;

        final stickyBar = _StickySummaryBar(
          summary: summary,
          overridesCount: widget.overrides.totalOverridesCount,
          busy: widget.busy,
          busyRecalculate: widget.busyRecalculate,
          onRecalculatePreview: widget.onRecalculatePreview,
          onApply: widget.onApply,
        );

        if (widget.fullScreen) {
          return Column(
            key: const ValueKey('import_preview_manager'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: headerBlock,
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: workspace,
                ),
              ),
              stickyBar,
            ],
          );
        }

        return IosGlassCard(
          key: const ValueKey('import_preview_manager'),
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              headerBlock,
              const SizedBox(height: 10),
              SizedBox(
                height: isWide ? 540 : 440,
                child: workspace,
              ),
              const SizedBox(height: 10),
              stickyBar,
            ],
          ),
        );
      },
    );
  }

  Widget _buildListContent(
    BuildContext context, {
    required List<PreviewItem> filtered,
    required bool isWide,
    required String? selectedKey,
  }) {
    final cs = Theme.of(context).colorScheme;
    if (filtered.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _searchQuery.isNotEmpty
                ? 'По запросу «$_searchQuery» записей не найдено'
                : 'В этой категории нет записей',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              color: cs.onSurface.withAlpha(155),
            ),
          ),
        ),
      );
    }

    if (_viewMode == PreviewViewMode.byHouse) {
      final groups = _groups ??= _buildHouseGroups(filtered);
      return ListView.separated(
        itemCount: groups.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (ctx, i) {
          final group = groups[i];
          return _HouseGroupCard(
            group: group,
            overrides: widget.overrides,
            boilerHouses: widget.boilerHouses,
            defaultBoilerHouseId: widget.defaultBoilerHouseId,
            selectedKey: isWide ? selectedKey : null,
            initiallyExpanded: i == 0 || group.hasProblems,
            onOverridesChanged: widget.onOverridesChanged,
            onOpenItem: (item) => _openItemDetail(ctx, item, filtered, isWide),
          );
        },
      );
    }

    return IosGlassCard(
      padding: EdgeInsets.zero,
      child: ListView.separated(
        itemCount: filtered.length,
        separatorBuilder: (_, _) => Divider(
          height: 1,
          color: AppTheme.glassBorder(context),
        ),
        itemBuilder: (ctx, i) {
          final item = filtered[i];
          return _PreviewRowTile(
            item: item,
            overrides: widget.overrides,
            activeInDrawer: isWide && selectedKey == item.itemKey,
            onToggleInclude: (included) => widget.onOverridesChanged(
              widget.overrides.setExcluded(item.itemKey, !included),
            ),
            onOpenDetail: () => _openItemDetail(ctx, item, filtered, isWide),
          );
        },
      ),
    );
  }
}

/// Полноэкранный маршрут для удобной работы с сотнями строк на Web и iOS.
class ImportPreviewFullScreenPage extends StatefulWidget {
  final String title;
  final ImportExecutionResult initialResult;
  final ItemOverrides initialOverrides;
  final List<BoilerHouseOption> boilerHouses;
  final int? defaultBoilerHouseId;
  final ValueChanged<ItemOverrides> onOverridesChanged;
  final Future<ImportExecutionResult?> Function(ItemOverrides overrides)?
      onRecalculatePreview;
  final Future<void> Function(ItemOverrides overrides)? onApply;

  const ImportPreviewFullScreenPage({
    super.key,
    required this.title,
    required this.initialResult,
    required this.initialOverrides,
    this.boilerHouses = const [],
    this.defaultBoilerHouseId,
    required this.onOverridesChanged,
    this.onRecalculatePreview,
    this.onApply,
  });

  @override
  State<ImportPreviewFullScreenPage> createState() =>
      _ImportPreviewFullScreenPageState();
}

class _ImportPreviewFullScreenPageState
    extends State<ImportPreviewFullScreenPage> {
  late ImportExecutionResult _result;
  late ItemOverrides _overrides;
  bool _busy = false;
  bool _busyRecalc = false;

  @override
  void initState() {
    super.initState();
    _result = widget.initialResult;
    _overrides = widget.initialOverrides;
  }

  Future<void> _recalc() async {
    if (widget.onRecalculatePreview == null || _busy) return;
    setState(() {
      _busy = true;
      _busyRecalc = true;
    });
    try {
      final updated = await widget.onRecalculatePreview!(_overrides);
      if (mounted && updated != null) {
        setState(() => _result = updated);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyRecalc = false;
        });
      }
    }
  }

  Future<void> _apply() async {
    if (widget.onApply == null || _busy) return;
    Navigator.of(context).pop();
    await widget.onApply!(_overrides);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Предпросмотр · ${widget.title}'),
      ),
      body: ImportPreviewManager(
        result: _result,
        overrides: _overrides,
        boilerHouses: widget.boilerHouses,
        defaultBoilerHouseId: widget.defaultBoilerHouseId,
        busy: _busy,
        busyRecalculate: _busyRecalc,
        fullScreen: true,
        onOverridesChanged: (next) {
          setState(() => _overrides = next);
          widget.onOverridesChanged(next);
        },
        onRecalculatePreview:
            widget.onRecalculatePreview != null ? _recalc : null,
        onApply: widget.onApply != null ? _apply : null,
      ),
    );
  }
}

// ─────────────────────────── вспомогательные модели групп ───────────────────────────

class _HousePreviewGroup {
  final String groupKey;
  final String label;
  final PreviewItem? houseItem;
  final List<PreviewItem> children;

  const _HousePreviewGroup({
    required this.groupKey,
    required this.label,
    required this.houseItem,
    required this.children,
  });

  List<PreviewItem> get allItems => [
        ?houseItem,
        ...children,
      ];

  bool get hasProblems =>
      (houseItem?.isProblematic ?? false) ||
      children.any((c) => c.isProblematic);

  int get updatesCount =>
      allItems.where((e) => e.status == 'update').length;
  int get createsCount =>
      allItems.where((e) => e.status == 'create').length;
  int get problemsCount =>
      allItems.where((e) => e.isProblematic).length;
}

class _HousePreviewGroupBuilder {
  final String groupKey;
  final String label;
  PreviewItem? houseItem;
  final List<PreviewItem> children = [];

  _HousePreviewGroupBuilder({
    required this.groupKey,
    required this.label,
  });

  _HousePreviewGroup build() => _HousePreviewGroup(
        groupKey: groupKey,
        label: label,
        houseItem: houseItem,
        children: children,
      );
}

// ─────────────────────────── статусы и бейджи ───────────────────────────

({String label, IconData icon, Color color}) _previewStatusStyle(
  BuildContext context,
  PreviewItem item,
  ItemOverrides overrides,
) {
  final cs = Theme.of(context).colorScheme;
  final accent = AppTheme.accent(context);
  final green = AppTheme.green(context);
  final orange = AppTheme.orange(context);
  final red = AppTheme.red(context);

  if (overrides.isExcluded(item.itemKey)) {
    return (
      label: 'Исключено',
      icon: Icons.remove_circle_outline_rounded,
      color: cs.onSurfaceVariant,
    );
  }

  if (item.status == 'ambiguous') {
    final addr = item.conflictDetails?.address ?? item.title;
    final addrKey = item.conflictDetails?.addressKey ?? item.houseKey;
    final res = overrides.ambiguousResolutionFor(addr, addrKey);
    if (res is int) {
      return (
        label: 'Дом выбран',
        icon: Icons.check_circle_outline_rounded,
        color: accent,
      );
    }
    if (res == 'skip') {
      return (
        label: 'Пропустить',
        icon: Icons.remove_circle_outline_rounded,
        color: cs.onSurfaceVariant,
      );
    }
    return (
      label: 'Неоднозначный дом',
      icon: Icons.help_outline_rounded,
      color: orange,
    );
  }

  if (item.status == 'missing_house') {
    final addr = item.conflictDetails?.address ?? item.title;
    final addrKey = item.conflictDetails?.addressKey ?? item.houseKey;
    final act = overrides.missingHouseActionFor(addr, addrKey);
    if (act != null && act.isCreate) {
      return (
        label: 'Создать дом',
        icon: Icons.add_home_outlined,
        color: green,
      );
    }
    if (act != null && act.isSkip) {
      return (
        label: 'Пропустить дом',
        icon: Icons.remove_circle_outline_rounded,
        color: cs.onSurfaceVariant,
      );
    }
    return (
      label: 'Нет в базе',
      icon: Icons.apartment_rounded,
      color: orange,
    );
  }

  return switch (item.status) {
    'create' => (
        label: 'Новый',
        icon: Icons.add_circle_outline_rounded,
        color: green,
      ),
    'update' => (
        label: 'Замена',
        icon: Icons.sync_rounded,
        color: accent,
      ),
    'duplicate' => (
        label: 'Дубль в файле',
        icon: Icons.content_copy_rounded,
        color: red,
      ),
    'conflict' => (
        label: 'Конфликт ключа',
        icon: Icons.warning_amber_rounded,
        color: red,
      ),
    _ => (
        label: 'Без изменений',
        icon: Icons.remove_rounded,
        color: cs.onSurfaceVariant,
      ),
  };
}

bool _hasManualOverrideForItem(PreviewItem item, ItemOverrides ovr) {
  if (ovr.isExcluded(item.itemKey)) return true;
  if (ovr.itemModeFor(item.itemKey) != null) return true;
  if ((ovr.fieldOverrides[item.itemKey] ?? const {}).isNotEmpty) return true;
  if (item.status == 'ambiguous') {
    final addr = item.conflictDetails?.address ?? item.title;
    final addrKey = item.conflictDetails?.addressKey ?? item.houseKey;
    if (ovr.ambiguousResolutionFor(addr, addrKey) != null) return true;
  }
  if (item.status == 'missing_house') {
    final addr = item.conflictDetails?.address ?? item.title;
    final addrKey = item.conflictDetails?.addressKey ?? item.houseKey;
    if (ovr.missingHouseActionFor(addr, addrKey) != null) return true;
  }
  return false;
}

// ─────────────────────────── строка списка (стиль ResultsRowTile) ───────────────────────────

class _PreviewRowTile extends StatelessWidget {
  final PreviewItem item;
  final ItemOverrides overrides;
  final bool activeInDrawer;
  final ValueChanged<bool> onToggleInclude;
  final VoidCallback onOpenDetail;

  const _PreviewRowTile({
    required this.item,
    required this.overrides,
    required this.activeInDrawer,
    required this.onToggleInclude,
    required this.onOpenDetail,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final included = !overrides.isExcluded(item.itemKey);
    final badge = _previewStatusStyle(context, item, overrides);
    final hasEdit = _hasManualOverrideForItem(item, overrides);
    final firstChange = item.changes.isNotEmpty ? item.changes.first : null;

    return Material(
      key: ValueKey('preview_row_${item.itemKey}'),
      color: activeInDrawer ? accent.withAlpha(22) : Colors.transparent,
      child: InkWell(
        onTap: onOpenDetail,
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
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Checkbox(
                  key: ValueKey('preview_row_check_${item.itemKey}'),
                  visualDensity: VisualDensity.compact,
                  value: included,
                  onChanged: (v) => onToggleInclude(v == true),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Opacity(
                  opacity: included ? 1.0 : 0.52,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (item.rowNo != null)
                            Text(
                              '#${item.rowNo} ',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: onSurface.withAlpha(120),
                              ),
                            ),
                          Expanded(
                            child: Text(
                              item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                height: 1.3,
                                color: onSurface,
                                decoration: included
                                    ? null
                                    : TextDecoration.lineThrough,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (item.subtitle.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          item.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: onSurface.withAlpha(150),
                          ),
                        ),
                      ],
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          ReviewStatusBadge(
                            label: badge.label,
                            icon: badge.icon,
                            color: badge.color,
                            compact: true,
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.subtleFill(context),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: AppTheme.glassBorder(context),
                                width: 0.6,
                              ),
                            ),
                            child: Text(
                              item.entityLabelRu,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: onSurface.withAlpha(160),
                              ),
                            ),
                          ),
                          if (hasEdit)
                            Icon(Icons.edit_rounded, size: 14, color: accent),
                        ],
                      ),
                      if (firstChange != null) ...[
                        const SizedBox(height: 5),
                        Wrap(
                          spacing: 4,
                          runSpacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '${firstChange.fieldLabel}:',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: onSurface.withAlpha(165),
                              ),
                            ),
                            Text(
                              firstChange.oldDisplay,
                              style: TextStyle(
                                fontSize: 12,
                                color: onSurface.withAlpha(130),
                                decoration: TextDecoration.lineThrough,
                              ),
                            ),
                            Icon(
                              Icons.arrow_forward_rounded,
                              size: 12,
                              color: onSurface.withAlpha(130),
                            ),
                            AddressDiffText(
                              source: firstChange.oldDisplay,
                              candidate: firstChange.newDisplay,
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: onSurface,
                              ),
                            ),
                            if (item.changes.length > 1)
                              Text(
                                '+ ещё ${item.changes.length - 1}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: accent,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Подробнее и правка',
                icon: const Icon(Icons.chevron_right_rounded, size: 20),
                onPressed: onOpenDetail,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────── карточка дома (стиль StreetGroupCard) ───────────────────────────

class _HouseGroupCard extends StatelessWidget {
  final _HousePreviewGroup group;
  final ItemOverrides overrides;
  final List<BoilerHouseOption> boilerHouses;
  final int? defaultBoilerHouseId;
  final String? selectedKey;
  final bool initiallyExpanded;
  final ValueChanged<ItemOverrides> onOverridesChanged;
  final ValueChanged<PreviewItem> onOpenItem;

  const _HouseGroupCard({
    required this.group,
    required this.overrides,
    required this.boilerHouses,
    required this.defaultBoilerHouseId,
    required this.selectedKey,
    required this.initiallyExpanded,
    required this.onOverridesChanged,
    required this.onOpenItem,
  });

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    final keys = group.allItems.map((e) => e.itemKey).toList();
    final includedCount =
        keys.where((k) => !overrides.isExcluded(k)).length;
    final bool? checkState = includedCount == 0
        ? false
        : (includedCount == keys.length ? true : null);

    final houseItem = group.houseItem;
    final houseBadge = houseItem != null
        ? _previewStatusStyle(context, houseItem, overrides)
        : null;

    return IosGlassCard(
      key: ValueKey('preview_house_group_${group.groupKey}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: ExpansionTile(
        initiallyExpanded: initiallyExpanded,
        tilePadding: const EdgeInsets.symmetric(horizontal: 4),
        shape: const Border(),
        collapsedShape: const Border(),
        leading: Checkbox(
          key: ValueKey('preview_house_check_${group.groupKey}'),
          tristate: true,
          value: checkState,
          onChanged: (_) {
            final shouldInclude = includedCount < keys.length;
            onOverridesChanged(overrides.setExcludedBulk(keys, !shouldInclude));
          },
        ),
        title: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              group.label,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
            if (houseBadge != null)
              ReviewStatusBadge(
                label: houseBadge.label,
                icon: houseBadge.icon,
                color: houseBadge.color,
                compact: true,
              ),
            if (group.updatesCount > 0)
              _miniCounterChip('Замен: ${group.updatesCount}', accent),
            if (group.createsCount > 0)
              _miniCounterChip('Новых: ${group.createsCount}', green),
            if (group.problemsCount > 0)
              _miniCounterChip(
                'Проблем: ${group.problemsCount}',
                houseItem?.status == 'missing_house' ? orange : red,
              ),
          ],
        ),
        children: [
          if (houseItem != null) ...[
            const Divider(height: 1),
            if (houseItem.status == 'missing_house')
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: _MissingHouseControls(
                  item: houseItem,
                  overrides: overrides,
                  boilerHouses: boilerHouses,
                  defaultBoilerHouseId: defaultBoilerHouseId,
                  onOverridesChanged: onOverridesChanged,
                ),
              )
            else if (houseItem.status == 'ambiguous')
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: _AmbiguousHouseControls(
                  item: houseItem,
                  overrides: overrides,
                  onOverridesChanged: onOverridesChanged,
                ),
              )
            else
              _PreviewRowTile(
                item: houseItem,
                overrides: overrides,
                activeInDrawer: selectedKey == houseItem.itemKey,
                onToggleInclude: (inc) => onOverridesChanged(
                  overrides.setExcluded(houseItem.itemKey, !inc),
                ),
                onOpenDetail: () => onOpenItem(houseItem),
              ),
          ],
          for (final child in group.children) ...[
            Divider(height: 1, color: AppTheme.glassBorder(context)),
            _PreviewRowTile(
              item: child,
              overrides: overrides,
              activeInDrawer: selectedKey == child.itemKey,
              onToggleInclude: (inc) => onOverridesChanged(
                overrides.setExcluded(child.itemKey, !inc),
              ),
              onOpenDetail: () => onOpenItem(child),
            ),
          ],
        ],
      ),
    );
  }

  Widget _miniCounterChip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(26),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

// ─────────────────────────── детальная панель (Split View / BottomSheet) ───────────────────────────

class _PreviewDetailPanel extends StatelessWidget {
  final PreviewItem item;
  final ItemOverrides overrides;
  final List<BoilerHouseOption> boilerHouses;
  final int? defaultBoilerHouseId;
  final ScrollController? scrollController;
  final bool canPrev;
  final bool canNext;
  final String? positionLabel;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final VoidCallback? onClose;
  final ValueChanged<ItemOverrides> onOverridesChanged;
  final VoidCallback? onRecalculatePreview;

  const _PreviewDetailPanel({
    required this.item,
    required this.overrides,
    required this.boilerHouses,
    required this.defaultBoilerHouseId,
    this.scrollController,
    this.canPrev = false,
    this.canNext = false,
    this.positionLabel,
    this.onPrev,
    this.onNext,
    this.onClose,
    required this.onOverridesChanged,
    this.onRecalculatePreview,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final included = !overrides.isExcluded(item.itemKey);
    final badge = _previewStatusStyle(context, item, overrides);
    final currentItemMode = overrides.itemModeFor(item.itemKey);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Шапка панели + навигация ← Пред. | След. →
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: AppTheme.glassBorder(context)),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ReviewStatusBadge(
                          label: badge.label,
                          icon: badge.icon,
                          color: badge.color,
                          compact: true,
                        ),
                        if (item.rowNo != null)
                          Text(
                            'Строка #${item.rowNo}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.onSurface.withAlpha(140),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (onPrev != null || onNext != null) ...[
                IconButton(
                  key: const ValueKey('preview_detail_prev_btn'),
                  tooltip: 'Предыдущая запись',
                  onPressed: canPrev ? onPrev : null,
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                if (positionLabel != null)
                  Text(
                    positionLabel!,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface.withAlpha(160),
                    ),
                  ),
                IconButton(
                  key: const ValueKey('preview_detail_next_btn'),
                  tooltip: 'Следующая запись',
                  onPressed: canNext ? onNext : null,
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ],
              if (onClose != null)
                IconButton(
                  tooltip: 'Закрыть',
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
            ],
          ),
        ),

        Expanded(
          child: ListView(
            controller: scrollController,
            padding: const EdgeInsets.all(14),
            children: [
              if (item.subtitle.isNotEmpty) ...[
                Text(
                  item.subtitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: cs.onSurface.withAlpha(175),
                  ),
                ),
                const SizedBox(height: 10),
              ],

              // Включить/исключить запись целиком
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: included,
                onChanged: (v) => onOverridesChanged(
                  overrides.setExcluded(item.itemKey, !v),
                ),
                title: const Text(
                  'Включить запись в загрузку',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  included
                      ? 'Запись будет обработана при нажатии «Применить загрузку»'
                      : 'Запись исключена оператором и не попадёт в БД',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: cs.onSurface.withAlpha(150),
                  ),
                ),
              ),

              // Режим обновления всей записи (если это update/skip с полями)
              if (included && item.changes.isNotEmpty) ...[
                const SizedBox(height: 6),
                DropdownButtonFormField<FieldUpdateMode?>(
                  key: ValueKey('preview_item_mode_${item.itemKey}'),
                  initialValue: currentItemMode,
                  isExpanded: true,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: 'Режим обновления этой записи',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  items: const [
                    DropdownMenuItem<FieldUpdateMode?>(
                      value: null,
                      child: Text('По общей политике'),
                    ),
                    DropdownMenuItem<FieldUpdateMode?>(
                      value: FieldUpdateMode.overwrite,
                      child: Text('Перезаписать все поля строки'),
                    ),
                    DropdownMenuItem<FieldUpdateMode?>(
                      value: FieldUpdateMode.fillEmpty,
                      child: Text('Только пустые поля строки'),
                    ),
                    DropdownMenuItem<FieldUpdateMode?>(
                      value: FieldUpdateMode.skip,
                      child: Text('Не менять поля строки'),
                    ),
                  ],
                  onChanged: (mode) => onOverridesChanged(
                    overrides.setItemMode(item.itemKey, mode),
                  ),
                ),
              ],

              // Блок разрешения неоднозначного дома (ambiguous)
              if (item.status == 'ambiguous') ...[
                const Divider(height: 22),
                _AmbiguousHouseControls(
                  item: item,
                  overrides: overrides,
                  onOverridesChanged: onOverridesChanged,
                  onRecalculatePreview: onRecalculatePreview,
                ),
              ],

              // Блок решения для отсутствующего дома (missing_house)
              if (item.status == 'missing_house') ...[
                const Divider(height: 22),
                _MissingHouseControls(
                  item: item,
                  overrides: overrides,
                  boilerHouses: boilerHouses,
                  defaultBoilerHouseId: defaultBoilerHouseId,
                  onOverridesChanged: onOverridesChanged,
                  onRecalculatePreview: onRecalculatePreview,
                ),
              ],

              // Блок сравнения для конфликта ключа / внутрифайлового дубля
              if ((item.status == 'conflict' || item.status == 'duplicate') &&
                  item.conflictDetails != null) ...[
                const Divider(height: 22),
                _ConflictComparisonBox(
                  item: item,
                  conflict: item.conflictDetails!,
                  overrides: overrides,
                  onOverridesChanged: onOverridesChanged,
                ),
              ],

              // Таблица diff полей «Было → Стало»
              if (item.changes.isNotEmpty) ...[
                const Divider(height: 22),
                Row(
                  children: [
                    Icon(Icons.difference_outlined, size: 17, color: accent),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Изменения по полям (${item.changes.length})',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final ch in item.changes)
                  _FieldDiffRow(
                    item: item,
                    change: ch,
                    overrides: overrides,
                    parentIncluded: included,
                    onOverridesChanged: onOverridesChanged,
                  ),
              ] else if (!item.isProblematic) ...[
                const SizedBox(height: 12),
                Text(
                  item.status == 'create'
                      ? 'Новая запись будет создана со значениями из файла.'
                      : 'Поля совпадают с базой или защищены текущей политикой.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: cs.onSurface.withAlpha(155),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _FieldDiffRow extends StatelessWidget {
  final PreviewItem item;
  final PreviewFieldChange change;
  final ItemOverrides overrides;
  final bool parentIncluded;
  final ValueChanged<ItemOverrides> onOverridesChanged;

  const _FieldDiffRow({
    required this.item,
    required this.change,
    required this.overrides,
    required this.parentIncluded,
    required this.onOverridesChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final overrideMode = overrides.fieldModeFor(item.itemKey, change.field);
    final itemMode = overrides.itemModeFor(item.itemKey);
    final effectiveMode = overrideMode ?? itemMode ?? change.mode;

    final bool willApply = parentIncluded &&
        switch (overrideMode ?? itemMode) {
          null => change.applied,
          FieldUpdateMode.skip => false,
          FieldUpdateMode.overwrite => true,
          FieldUpdateMode.fillEmpty => change.oldValue == null ||
              change.oldValue.toString().trim().isEmpty ||
              change.oldValue == 0,
        };

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: willApply
            ? accent.withAlpha(14)
            : AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: willApply
              ? accent.withAlpha(80)
              : AppTheme.glassBorder(context),
          width: 0.75,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Checkbox(
                key: ValueKey('preview_field_check_${item.itemKey}_${change.field}'),
                visualDensity: VisualDensity.compact,
                value: willApply,
                onChanged: !parentIncluded
                    ? null
                    : (checked) {
                        if (checked == true) {
                          onOverridesChanged(
                            overrides.setFieldOverride(
                              item.itemKey,
                              change.field,
                              change.applied ? null : FieldUpdateMode.overwrite,
                            ),
                          );
                        } else {
                          onOverridesChanged(
                            overrides.setFieldOverride(
                              item.itemKey,
                              change.field,
                              FieldUpdateMode.skip,
                            ),
                          );
                        }
                      },
              ),
              Expanded(
                child: Text(
                  change.fieldLabel,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              DropdownButton<FieldUpdateMode>(
                key: ValueKey('preview_field_mode_${item.itemKey}_${change.field}'),
                value: effectiveMode,
                isDense: true,
                underline: const SizedBox.shrink(),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
                items: const [
                  DropdownMenuItem(
                    value: FieldUpdateMode.overwrite,
                    child: Text('Перезаписать'),
                  ),
                  DropdownMenuItem(
                    value: FieldUpdateMode.fillEmpty,
                    child: Text('Если пусто'),
                  ),
                  DropdownMenuItem(
                    value: FieldUpdateMode.skip,
                    child: Text('Пропустить'),
                  ),
                ],
                onChanged: !parentIncluded
                    ? null
                    : (m) {
                        if (m == null) return;
                        onOverridesChanged(
                          overrides.setFieldOverride(
                            item.itemKey,
                            change.field,
                            m == change.mode ? null : m,
                          ),
                        );
                      },
              ),
            ],
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Было: ${change.oldDisplay}',
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onSurface.withAlpha(140),
                    decoration:
                        willApply ? TextDecoration.lineThrough : null,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Стало: ',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface.withAlpha(175),
                      ),
                    ),
                    Expanded(
                      child: AddressDiffText(
                        source: change.oldDisplay,
                        candidate: change.newDisplay,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: willApply
                              ? cs.onSurface
                              : cs.onSurface.withAlpha(135),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AmbiguousHouseControls extends StatelessWidget {
  final PreviewItem item;
  final ItemOverrides overrides;
  final ValueChanged<ItemOverrides> onOverridesChanged;
  final VoidCallback? onRecalculatePreview;

  const _AmbiguousHouseControls({
    required this.item,
    required this.overrides,
    required this.onOverridesChanged,
    this.onRecalculatePreview,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);

    final addr = item.conflictDetails?.address ?? item.title;
    final addrKey = item.conflictDetails?.addressKey ?? item.houseKey ?? addr;
    final current = overrides.ambiguousResolutionFor(addr, addrKey);
    final candidates = item.conflictDetails?.candidates ?? const [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Выберите нужный дом из базы (кандидатов: ${candidates.length}):',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: orange,
          ),
        ),
        const SizedBox(height: 8),
        for (final cand in candidates)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: InkWell(
              key: ValueKey('preview_ambiguous_candidate_${cand.id}'),
              borderRadius: BorderRadius.circular(10),
              onTap: () => onOverridesChanged(
                overrides.setAmbiguousResolution(addrKey, cand.id),
              ),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: current == cand.id
                      ? accent.withAlpha(26)
                      : AppTheme.subtleFill(context),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: current == cand.id
                        ? accent
                        : AppTheme.glassBorder(context),
                    width: current == cand.id ? 1.2 : 0.75,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      current == cand.id
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      size: 18,
                      color: current == cand.id
                          ? accent
                          : cs.onSurface.withAlpha(130),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AddressDiffText(
                            source: addr,
                            candidate: cand.name,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'ID #${cand.id} · ${cand.boilerHouseName ?? 'Без котельной'}'
                            '${cand.fiasHouseGuid != null ? ' · ФИАС: ${cand.fiasHouseGuid}' : ''}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.onSurface.withAlpha(150),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        InkWell(
          key: const ValueKey('preview_ambiguous_skip_btn'),
          borderRadius: BorderRadius.circular(10),
          onTap: () => onOverridesChanged(
            overrides.setAmbiguousResolution(addrKey, 'skip'),
          ),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: current == 'skip'
                  ? orange.withAlpha(24)
                  : AppTheme.subtleFill(context),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: current == 'skip'
                    ? orange
                    : AppTheme.glassBorder(context),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  current == 'skip'
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  size: 18,
                  color: current == 'skip'
                      ? orange
                      : cs.onSurface.withAlpha(130),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Пропустить этот адрес и его строки',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (current is int && onRecalculatePreview != null) ...[
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: onRecalculatePreview,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text(
              'Пересчитать, чтобы увидеть diff дочерних ЛС/ПД',
              style: TextStyle(fontSize: 12),
            ),
          ),
        ],
      ],
    );
  }
}

class _MissingHouseControls extends StatelessWidget {
  final PreviewItem item;
  final ItemOverrides overrides;
  final List<BoilerHouseOption> boilerHouses;
  final int? defaultBoilerHouseId;
  final ValueChanged<ItemOverrides> onOverridesChanged;
  final VoidCallback? onRecalculatePreview;

  const _MissingHouseControls({
    required this.item,
    required this.overrides,
    required this.boilerHouses,
    required this.defaultBoilerHouseId,
    required this.onOverridesChanged,
    this.onRecalculatePreview,
  });

  @override
  Widget build(BuildContext context) {
    final addr = item.conflictDetails?.address ?? item.title;
    final addrKey = item.conflictDetails?.addressKey ?? item.houseKey ?? addr;
    final current = overrides.missingHouseActionFor(addr, addrKey);
    final isCreate = current?.isCreate ?? false;
    final selectedBh = current?.boilerHouseId ??
        item.conflictDetails?.defaultBoilerHouseId ??
        defaultBoilerHouseId;
    final hasValidBh = boilerHouses.any((b) => b.id == selectedBh);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SegmentedButton<String>(
          key: ValueKey('preview_missing_action_segment_$addrKey'),
          segments: const [
            ButtonSegment(
              value: 'skip',
              icon: Icon(Icons.block_rounded, size: 15),
              label: Text('Пропустить дом', style: TextStyle(fontSize: 12)),
            ),
            ButtonSegment(
              value: 'create',
              icon: Icon(Icons.add_home_outlined, size: 15),
              label: Text('Создать дом', style: TextStyle(fontSize: 12)),
            ),
          ],
          selected: {isCreate ? 'create' : 'skip'},
          onSelectionChanged: (s) {
            final nextAction = s.first;
            onOverridesChanged(
              overrides.setMissingHouseAction(
                addrKey,
                MissingHouseAction(
                  action: nextAction,
                  boilerHouseId: nextAction == 'create' ? selectedBh : null,
                ),
              ),
            );
          },
        ),
        if (isCreate) ...[
          const SizedBox(height: 8),
          DropdownButtonFormField<int?>(
            key: ValueKey('preview_missing_boiler_$addrKey'),
            initialValue: hasValidBh ? selectedBh : null,
            isExpanded: true,
            decoration: InputDecoration(
              isDense: true,
              labelText: 'Котельная для нового дома',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            items: [
              const DropdownMenuItem<int?>(
                value: null,
                child: Text('— По умолчанию —'),
              ),
              for (final bh in boilerHouses)
                DropdownMenuItem<int?>(
                  value: bh.id,
                  child: Text(bh.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (bhId) => onOverridesChanged(
              overrides.setMissingHouseAction(
                addrKey,
                MissingHouseAction(action: 'create', boilerHouseId: bhId),
              ),
            ),
          ),
          if (onRecalculatePreview != null) ...[
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: onRecalculatePreview,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text(
                'Пересчитать, чтобы увидеть diff дочерних ЛС/ПД',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class _ConflictComparisonBox extends StatelessWidget {
  final PreviewItem item;
  final PreviewConflictDetails conflict;
  final ItemOverrides overrides;
  final ValueChanged<ItemOverrides> onOverridesChanged;

  const _ConflictComparisonBox({
    required this.item,
    required this.conflict,
    required this.overrides,
    required this.onOverridesChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final owner = conflict.existingOwner;
    final fileRec = conflict.fileRecord;
    final fieldSkipped = conflict.field != null &&
        overrides.fieldModeFor(item.itemKey, conflict.field!) ==
            FieldUpdateMode.skip;
    final rowExcluded = overrides.isExcluded(item.itemKey);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: red.withAlpha(20),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: red.withAlpha(90)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                conflict.kind == 'intra_file_duplicate'
                    ? 'Внутрифайловый дубль ключа'
                    : 'Конфликт уникального ключа',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: red,
                ),
              ),
              if (conflict.fieldLabel != null && conflict.value != null) ...[
                const SizedBox(height: 4),
                Text(
                  'Поле «${conflict.fieldLabel}» = «${conflict.value}»',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (conflict.warning != null && conflict.warning!.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  conflict.warning!,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: cs.onSurface.withAlpha(185),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _sideCard(
                context,
                title: item.rowNo != null
                    ? 'В файле (стр. #${item.rowNo})'
                    : 'В файле',
                color: orange,
                lines: [
                  if (fileRec?['account_number'] != null)
                    'ЛС: ${fileRec!['account_number']}',
                  if (fileRec?['fio'] != null) 'ФИО: ${fileRec!['fio']}',
                  if (fileRec?['address'] != null)
                    'Адрес: ${fileRec!['address']}',
                  if (fileRec == null) item.title,
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _sideCard(
                context,
                title: owner?.isFromFile == true
                    ? (owner?.rowNo != null
                        ? 'Ранее в файле (стр. #${owner!.rowNo})'
                        : 'Ранее в этом файле')
                    : (owner?.id != null
                        ? 'В БД (счёт #${owner!.id})'
                        : 'В базе данных'),
                color: red,
                lines: [
                  if (owner?.accountNumber != null)
                    'ЛС: ${owner!.accountNumber}',
                  if (owner?.fio != null) 'ФИО: ${owner!.fio}',
                  if (owner?.address != null) 'Адрес: ${owner!.address}',
                  if (owner == null) 'Занято другой записью',
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            if (conflict.field != null &&
                conflict.field != 'account_number')
              OutlinedButton.icon(
                key: const ValueKey('preview_conflict_skip_field_btn'),
                onPressed: () => onOverridesChanged(
                  overrides.setFieldOverride(
                    item.itemKey,
                    conflict.field!,
                    fieldSkipped ? null : FieldUpdateMode.skip,
                  ),
                ),
                icon: Icon(
                  fieldSkipped
                      ? Icons.check_circle_rounded
                      : Icons.filter_alt_off_rounded,
                  size: 16,
                ),
                label: Text(
                  fieldSkipped
                      ? 'Поле «${conflict.fieldLabel ?? conflict.field}» пропущено'
                      : 'Пропустить только поле «${conflict.fieldLabel ?? conflict.field}»',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            OutlinedButton.icon(
              key: const ValueKey('preview_conflict_skip_row_btn'),
              onPressed: () => onOverridesChanged(
                overrides.setExcluded(item.itemKey, !rowExcluded),
              ),
              icon: Icon(
                rowExcluded ? Icons.undo_rounded : Icons.block_rounded,
                size: 16,
                color: red,
              ),
              label: Text(
                rowExcluded ? 'Вернуть строку' : 'Пропустить всю строку',
                style: TextStyle(fontSize: 12, color: red),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _sideCard(
    BuildContext context, {
    required String title,
    required Color color,
    required List<String> lines,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withAlpha(75), width: 0.75),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          const SizedBox(height: 4),
          for (final l in lines)
            Text(
              l,
              style: TextStyle(
                fontSize: 11.5,
                color: cs.onSurface.withAlpha(200),
              ),
            ),
        ],
      ),
    );
  }
}

// ─────────────────────────── липкая панель итогов ───────────────────────────

class _StickySummaryBar extends StatelessWidget {
  final PreviewLiveSummary summary;
  final int overridesCount;
  final bool busy;
  final bool busyRecalculate;
  final VoidCallback? onRecalculatePreview;
  final VoidCallback? onApply;

  const _StickySummaryBar({
    required this.summary,
    required this.overridesCount,
    required this.busy,
    required this.busyRecalculate,
    this.onRecalculatePreview,
    this.onApply,
  });

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);

    return Container(
      key: const ValueKey('preview_sticky_summary_bar'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(180),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.glassBorder(context)),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              IosStatusPill(
                label: 'Создать: ${summary.willCreate}',
                color: green,
              ),
              IosStatusPill(
                label: 'Обновить: ${summary.willUpdate}',
                color: accent,
              ),
              if (summary.fieldsChanged > 0)
                IosStatusPill(
                  label: 'Полей: ${summary.fieldsChanged}',
                  color: AppTheme.systemIndigo,
                ),
              IosStatusPill(
                label: 'Пропустить: ${summary.willSkip}',
                color: orange,
              ),
              if (overridesCount > 0)
                IosStatusPill(
                  label: 'Ручных правок: $overridesCount',
                  color: accent,
                ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (onRecalculatePreview != null && overridesCount > 0)
                OutlinedButton.icon(
                  onPressed: busy ? null : onRecalculatePreview,
                  icon: busyRecalculate
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Пересчитать'),
                ),
              if (onApply != null)
                FilledButton.icon(
                  key: const ValueKey('preview_summary_apply_btn'),
                  onPressed: busy ? null : onApply,
                  icon: const Icon(Icons.cloud_upload_rounded, size: 17),
                  label: const Text('Применить загрузку'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
