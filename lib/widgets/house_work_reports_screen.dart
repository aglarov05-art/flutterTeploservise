// Экран «Фиксация работ и услуг» дома.
//
// Открывается из карточки дома (house_form_dialog). Показывает
// фактические данные работ за конкретный месяц/год:
// плановые цены/объёмы (предзаполнены) + фактические (вводит пользователь).
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/base_api_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import '../utils/gis_work_values.dart';
import '../utils/realtime_screen_mixin.dart';
import 'ios_ui.dart';
import 'live_conflict_guard.dart';

/// Данные одной работы фиксации.
class _ReportItem {
  final String workUuid;
  final String code;
  final String title;
  String? planPrice;
  String? factPrice;
  String? planVolume;
  String? factVolume;
  String? planQuantity;
  String? factQuantity;
  String? planTotalCost;
  String? factTotalCost;

  _ReportItem({
    required this.workUuid,
    required this.code,
    required this.title,
    this.planPrice,
    this.factPrice,
    this.planVolume,
    this.factVolume,
    this.planQuantity,
    this.factQuantity,
    this.planTotalCost,
    this.factTotalCost,
  });

  factory _ReportItem.fromJson(Map<String, dynamic> j) => _ReportItem(
        workUuid: j['work_uuid'] ?? '',
        code: j['code'] ?? j['work_code'] ?? '',
        title: j['title'] ?? '',
        planPrice: j['plan_price']?.toString(),
        factPrice: j['fact_price']?.toString(),
        planVolume: j['plan_volume']?.toString(),
        factVolume: j['fact_volume']?.toString(),
        planQuantity: j['plan_quantity']?.toString(),
        factQuantity: j['fact_quantity']?.toString(),
        planTotalCost: j['plan_total_cost']?.toString(),
        factTotalCost: j['fact_total_cost']?.toString(),
      );

  Map<String, dynamic> toJson() => {
        'work_uuid': workUuid,
        'plan_price': planPrice,
        'fact_price': factPrice,
        'plan_volume': planVolume,
        'fact_volume': factVolume,
        'plan_quantity': planQuantity,
        'fact_quantity': factQuantity,
        'plan_total_cost': planTotalCost,
        'fact_total_cost': factTotalCost,
      };

  bool get hasData => gisWorkReady(
        price: factPrice,
        volume: factVolume,
        quantity: factQuantity,
        total: factTotalCost,
        report: true,
      );

  bool get hasFactConflict =>
      factTotalCost != null &&
      factTotalCost!.isNotEmpty &&
      ((factPrice != null && factPrice!.isNotEmpty) ||
          (factVolume != null && factVolume!.isNotEmpty));
}

/// Узел каталога работ.
class _CatalogNode {
  final String code;
  final String title;
  final String uuid;
  final bool isParent;
  final int depth;
  final List<_CatalogNode> children;

  _CatalogNode({
    required this.code,
    required this.title,
    required this.uuid,
    required this.isParent,
    required this.depth,
    List<_CatalogNode>? children,
  }) : children = children ?? [];
}

class HouseWorkReportsScreen extends ConsumerStatefulWidget {
  final int locationId;
  final String houseName;

  const HouseWorkReportsScreen({
    super.key,
    required this.locationId,
    required this.houseName,
  });

  @override
  ConsumerState<HouseWorkReportsScreen> createState() =>
      _HouseWorkReportsScreenState();
}

class _HouseWorkReportsScreenState
    extends ConsumerState<HouseWorkReportsScreen>
    with RealtimeScreenMixin<HouseWorkReportsScreen> {
  List<_ReportItem> _items = [];
  Map<String, dynamic>? _templatePlan;
  List<_CatalogNode> _catalogRoots = [];
  Map<String, _CatalogNode> _catalogFlat = {};
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  int _request = 0;
  bool _autoFilling = false;
  String? _error;
  late int _year;
  late int _month;
  late final LiveConflictController _conflictCtrl;

  static const _monthNames = [
    '', 'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь',
    'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь',
  ];

  static const _monthShortNames = [
    '', 'Янв', 'Фев', 'Мар', 'Апр', 'Май', 'Июн',
    'Июл', 'Авг', 'Сен', 'Окт', 'Ноя', 'Дек',
  ];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _year = now.year;
    _month = now.month;
    _conflictCtrl = LiveConflictController(
      entityType: 'work_report',
      entityId: widget.locationId,
      onAcceptServerData: (data) {
        final rawItems = data['items'];
        final dataYear = data['year'];
        final dataMonth = data['month'];
        if (rawItems is List &&
            (dataYear == null || dataYear == _year) &&
            (dataMonth == null || dataMonth == _month) &&
            mounted) {
          setState(() {
            _items = rawItems
                .map((e) => _ReportItem.fromJson(Map<String, dynamic>.from(e as Map)))
                .toList();
            _dirty = false;
          });
        } else {
          setState(() => _dirty = false);
          _load(silent: true);
        }
      },
    );
    _conflictCtrl.addListener(_onConflictChanged);
    _load();
    subscribeRealtime(
      {'house_work', 'work_plan', 'work_report'},
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
      where: (e) {
        if (e.isSystemReload) return true;
        final owner = e.locationId ?? e.changes?['location_id'] ??
            (e.parentType == 'saved_location' ? e.parentId : null);
        if (owner != null && owner.toString() != widget.locationId.toString()) return false;
        final year = e.entityData?['year'] ?? e.changes?['year'];
        if (year != null && year.toString() != _year.toString()) return false;
        final month = e.entityData?['month'] ?? e.changes?['month'];
        if (month != null && month.toString() != _month.toString()) return false;
        return true;
      },
    );
  }

  void _onConflictChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _conflictCtrl.removeListener(_onConflictChanged);
    _conflictCtrl.dispose();
    super.dispose();
  }

  Future<bool> _confirmLeave() async {
    if (!_dirty) return true;
    return showIosConfirmDialog(
      context,
      title: 'Выйти без сохранения?',
      message: 'Несохранённые изменения фиксации работ будут потеряны.',
      cancelLabel: 'Продолжить',
      confirmLabel: 'Выйти',
      isDestructive: true,
      barrierDismissible: false,
      icon: Icons.warning_amber_rounded,
    );
  }

  Future<void> _load({bool silent = false}) async {
    final request = ++_request;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final responses = await Future.wait([
        dio.get('/work-reports/${widget.locationId}',
            queryParameters: {'year': _year, 'month': _month}),
        dio.get('/house-works/catalog'),
      ]);
      if (!mounted || request != _request) return;
      final reportData = responses[0].data as Map<String, dynamic>;
      final catalogData = responses[1].data as Map<String, dynamic>;

      final items = (reportData['items'] as List)
          .map((e) => _ReportItem.fromJson(e as Map<String, dynamic>))
          .toList();

      final catalogItems =
          (catalogData['items'] as List).cast<Map<String, dynamic>>();

      _templatePlan = (reportData['template_plan'] as Map?)?.cast<String, dynamic>();
      _buildTree(_templatePlan == null
          ? catalogItems
          : catalogItems.where((row) => _templatePlan!.containsKey(row['u'])).toList());

      if (_dirty) {
        final version = reportData['updated_at']?.toString();
        if (version == null || version != _conflictCtrl.baseVersion) {
          _conflictCtrl.markDirty('items');
          _conflictCtrl.handleRemoteEvent(RealtimeDomainEvent.fromActionMap({
            'entity_type': 'work_report',
            'entity_id': widget.locationId,
            'action_type': 'update',
            'entity_data': reportData,
          }));
        }
        setState(() => _loading = false);
        return;
      }
      _conflictCtrl.resetDirty(
        newBaseVersion: reportData['updated_at']?.toString(),
      );
      setState(() {
        _items = items;
        _error = null;
        _dirty = false;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      setState(() {
        _loading = false;
        if (!silent || _items.isEmpty) _error = _errorText(e);
      });
    }
  }

  void _buildTree(List<Map<String, dynamic>> items) {
    final flat = <String, _CatalogNode>{};
    final roots = <_CatalogNode>[];

    for (final item in items) {
      final code = item['c'] as String;
      final title = item['t'] as String;
      final uuid = item['u'] as String;
      final isParent = item['p'] == true;

      final depth = '.'.allMatches(code).length;

      final node = _CatalogNode(
        code: code,
        title: title,
        uuid: uuid,
        isParent: isParent,
        depth: depth,
      );
      flat[code] = node;

      final parts = code.split('.').where((s) => s.isNotEmpty).toList();
      if (parts.length > 1) {
        final parentCode = '${parts.sublist(0, parts.length - 1).join('.')}.';
        final parent = flat[parentCode];
        if (parent != null) {
          parent.children.add(node);
          continue;
        }
      }
      roots.add(node);
    }
    _catalogRoots = roots;
    _catalogFlat = flat;
  }

  Set<String> get _selectedUuids => _items.map((w) => w.workUuid).toSet();

  void _toggleWork(String uuid, String code, String title) {
    final selected = _selectedUuids;
    setState(() {
      if (selected.contains(uuid)) {
        _items.removeWhere((w) => w.workUuid == uuid);
      } else {
        _items.add(_ReportItem.fromJson({
          'work_uuid': uuid,
          'code': code,
          'title': title,
          ...?(_templatePlan?[uuid] as Map?)?.cast<String, dynamic>(),
        }));
      }
      _dirty = true;
    });
  }

  Future<void> _save() async {
    if (_conflictCtrl.hasWarning) return;
    for (final item in _items) {
      if (_templatePlan != null && !_templatePlan!.containsKey(item.workUuid)) {
        _toast('Работы ${item.code} нет в плане ГИС ЖКХ за выбранный период',
            AppTheme.red(context));
        return;
      }
      if (!item.hasData) {
        _toast(
          'Работа ${item.code} — укажите цену, объём и количество либо итоговую стоимость. Все значения должны быть больше нуля.',
          AppTheme.red(context),
        );
        return;
      }
    }
    ++_request;
    setState(() => _saving = true);
    try {
      final dio = ref.read(dioProvider);
      final body = {
        'year': _year,
        'month': _month,
        'items': _items.map((w) => w.toJson()).toList(),
      };
      final headers = _conflictCtrl.buildConcurrencyHeaders();
      final resp = await dio.put(
        '/work-reports/${widget.locationId}',
        data: body,
        options: headers.isNotEmpty ? Options(headers: headers) : null,
      );
      final saved = (resp.data['items'] as List)
          .map((e) => _ReportItem.fromJson(e as Map<String, dynamic>))
          .toList();
      if (!mounted) return;
      _conflictCtrl.resetDirty(
        newBaseVersion: resp.data is Map ? resp.data['updated_at']?.toString() : null,
      );
      setState(() {
        _items = saved;
        _saving = false;
        _dirty = false;
      });
      _toast('Фиксация сохранена', AppTheme.green(context));
    } catch (e) {
      if (_dirty) _conflictCtrl.markDirty('items');
      if (_conflictCtrl.handleHttpConflict(e)) {
        if (mounted) setState(() => _saving = false);
        return;
      }
      if (!mounted) return;
      setState(() => _saving = false);
      _toast(_errorText(e), AppTheme.red(context));
    }
  }

  Future<void> _autoFill() async {
    setState(() => _autoFilling = true);
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.post(
        '/work-reports/${widget.locationId}/auto-fill',
        data: {'year': _year, 'month': _month},
      );
      final data = resp.data as Map<String, dynamic>;
      final proposed = (data['items'] as List)
          .map((e) => _ReportItem.fromJson(e as Map<String, dynamic>))
          .toList();

      if (!mounted) return;

      final accept = await showDialog<bool>(
        context: context,
        builder: (ctx) => _ReportAutoFillDialog(
          periodLabel: '${_monthNames[_month]} $_year',
          proposedCount: proposed.length,
        ),
      );

      if (accept == true && mounted) {
        setState(() {
          _items = proposed;
          _dirty = true;
        });
        _toast('Заполнено ${proposed.length} работ', AppTheme.green(context));
      }
    } catch (e) {
      if (mounted) _toast(_errorText(e), AppTheme.red(context));
    } finally {
      if (mounted) setState(() => _autoFilling = false);
    }
  }

  Future<void> _changeMonth(int delta) async {
    if (_saving || _autoFilling || !await _confirmLeave() || !mounted) return;
    int newMonth = _month + delta;
    int newYear = _year;
    if (newMonth < 1) {
      newMonth = 12;
      newYear--;
    } else if (newMonth > 12) {
      newMonth = 1;
      newYear++;
    }
    setState(() {
      _month = newMonth;
      _year = newYear;
      _dirty = false;
    });
    _load();
  }

  // ─────────────── UI ───────────────

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filledCount = _items.where((w) =>
        w.hasData && (_templatePlan == null || _templatePlan!.containsKey(w.workUuid))).length;

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _saving) return;
        final navigator = Navigator.of(context);
        if (await _confirmLeave()) {
          navigator.pop();
        }
      },
      child: Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Фиксация работ'),
            const SizedBox(height: 1),
            Text(
              widget.houseName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w400,
                color: cs.onSurface.withAlpha(140),
              ),
            ),
          ],
        ),
        actions: [
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: (_loading || _saving) ? null : _load,
          ),
          const SizedBox(width: 6),
          if (_autoFilling)
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: const SizedBox(
                width: 17,
                height: 17,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IosCircleIconButton(
              icon: Icons.auto_fix_high_rounded,
              tooltip: 'Автозаполнение',
              onPressed: (_loading || _saving) ? null : _autoFill,
            ),
          const SizedBox(width: 6),
          IosCircleIconButton(
            icon: Icons.add_rounded,
            tooltip: 'Добавить работу',
            onPressed: (_loading || _saving) ? null : _showCatalogPicker,
          ),
          const SizedBox(width: 12),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(0.75),
          child: Container(
            height: 0.75,
            color: AppTheme.glassBorder(context),
          ),
        ),
      ),
      body: Column(
        children: [
          _periodSelector(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: LiveConflictBanner(
              controller: _conflictCtrl,
              entityLabel: 'Фиксация работ',
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
      bottomNavigationBar: _items.isNotEmpty
          ? Container(
              decoration: BoxDecoration(
                color: cs.surface,
                border: Border(
                  top: BorderSide(
                    color: AppTheme.glassBorder(context),
                    width: 0.75,
                  ),
                ),
              ),
              child: SafeArea(
                child: Center(
                  heightFactor: 1,
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 1040),
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              IosStatusPill(
                                label: '${_items.length} работ',
                                color: AppTheme.systemMint,
                              ),
                              IosStatusPill(
                                label: '$filledCount заполнены',
                                color: filledCount == _items.length
                                    ? AppTheme.green(context)
                                    : AppTheme.accent(context),
                              ),
                              if (_dirty)
                                IosStatusPill(
                                  label: 'Не сохранено',
                                  color: AppTheme.orange(context),
                                  showDot: true,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        _saving
                            ? const SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                ),
                              )
                            : FilledButton.icon(
                                onPressed:
                                    (_dirty && !_conflictCtrl.hasWarning) ? _save : null,
                                icon: const Icon(Icons.save_rounded, size: 18),
                                label: const Text('Сохранить'),
                              ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          : null,
      ),
    );
  }

  Widget _periodSelector() {
    final cs = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final hPad = AppTheme.pageHorizontalPadding(width);

    return IosAdaptiveBody(
      maxWidth: 1040,
      addDesktopPadding: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 4),
        child: IosGlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              IosCircleIconButton(
                icon: Icons.chevron_left_rounded,
                tooltip: 'Предыдущий месяц',
                onPressed: _loading ? null : () => _changeMonth(-1),
              ),
              Expanded(
                child: Center(
                  child: InkWell(
                    onTap: _loading ? null : _pickMonthYear,
                    borderRadius: BorderRadius.circular(14),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.calendar_month_rounded,
                            size: 18,
                            color: AppTheme.systemMint,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${_monthNames[_month]} $_year',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                              letterSpacing: -0.2,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.unfold_more_rounded,
                            size: 17,
                            color: cs.onSurface.withAlpha(120),
                          ),
                          if (!_loading && _error == null) ...[
                            const SizedBox(width: 8),
                            IosStatusPill(
                              label: '${_items.length}',
                              color: AppTheme.systemMint,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              IosCircleIconButton(
                icon: Icons.chevron_right_rounded,
                tooltip: 'Следующий месяц',
                onPressed: _loading ? null : () => _changeMonth(1),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickMonthYear() async {
    final result = await showDialog<Map<String, int>>(
      context: context,
      builder: (ctx) => _PeriodPickerDialog(
        initialYear: _year,
        initialMonth: _month,
        monthShortNames: _monthShortNames,
      ),
    );
    if (result != null && mounted && !_saving && !_autoFilling &&
        await _confirmLeave() && mounted) {
      setState(() {
        _year = result['year']!;
        _month = result['month']!;
        _dirty = false;
      });
      _load();
    }
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return IosEmptyState(
        icon: Icons.error_outline_rounded,
        iconColor: AppTheme.red(context),
        title: 'Ошибка загрузки',
        subtitle: _error!,
        action: FilledButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Повторить'),
        ),
      );
    }
    if (_items.isEmpty) {
      return IosEmptyState(
        icon: Icons.assignment_outlined,
        iconColor: AppTheme.systemMint,
        title: 'Нет данных фиксации',
        subtitle: 'За ${_monthNames[_month]} $_year работы не заполнены',
        action: Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: _autoFilling ? null : _autoFill,
              icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
              label: const Text('Автозаполнение'),
            ),
            FilledButton.icon(
              onPressed: _showCatalogPicker,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Добавить работу'),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final hPad = AppTheme.pageHorizontalPadding(constraints.maxWidth);
          return IosAdaptiveBody(
            maxWidth: 1040,
            addDesktopPadding: false,
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 88),
              itemCount: _items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (_, i) => _buildItemCard(i),
            ),
          );
        },
      ),
    );
  }

  Widget _buildItemCard(int index) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);
    final item = _items[index];
    final inPlan = _templatePlan == null || _templatePlan!.containsKey(item.workUuid);

    return KeyedSubtree(
      key: ObjectKey(item),
      child: IosGlassCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header: status + code/title + delete
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    inPlan && item.hasData
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 21,
                    color: inPlan && item.hasData
                        ? AppTheme.green(context)
                        : cs.onSurface.withAlpha(80),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (item.code.isNotEmpty)
                        Text(
                          item.code,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.accent(context),
                          ),
                        ),
                      Text(
                        item.title,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                          color: cs.onSurface,
                        ),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IosCircleIconButton(
                  icon: Icons.delete_outline_rounded,
                  tooltip: 'Удалить',
                  iconColor: AppTheme.red(context),
                  size: 30,
                  iconSize: 16,
                  onPressed: () {
                    setState(() {
                      _items.removeAt(index);
                      _dirty = true;
                    });
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            // Плановые данные (readonly) в стеклянной плитке
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
                border: Border.all(
                  color: AppTheme.glassBorder(context),
                  width: 0.75,
                ),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 560;
                  final planCells = [
                    _planMetric('Расч. цена', item.planPrice),
                    _planMetric('Объём план', item.planVolume),
                    _planMetric('Кол-во план', item.planQuantity),
                    _planMetric('Итого расч.', item.planTotalCost),
                  ];
                  if (wide) {
                    return Row(
                      children: [
                        for (int i = 0; i < planCells.length; i++) ...[
                          if (i > 0) const SizedBox(width: 12),
                          Expanded(child: planCells[i]),
                        ],
                      ],
                    );
                  }
                  return Column(
                    children: [
                      Row(
                        children: [
                          Expanded(child: planCells[0]),
                          const SizedBox(width: 12),
                          Expanded(child: planCells[1]),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(child: planCells[2]),
                          const SizedBox(width: 12),
                          Expanded(child: planCells[3]),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            Divider(
              height: 0.75,
              thickness: 0.75,
              color: AppTheme.glassBorder(context),
            ),
            const SizedBox(height: 12),
            // Фактические данные (editable)
            LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 620;
                final factFields = [
                  _factField('Факт. цена', item.factPrice, GisWorkNumber.price, (v) {
                    setState(() {
                      item.factPrice = v;
                      _dirty = true;
                    });
                  }),
                  _factField('Объём факт', item.factVolume, GisWorkNumber.volume, (v) {
                    setState(() {
                      item.factVolume = v;
                      _dirty = true;
                    });
                  }),
                  _factField(
                    'Кол-во факт',
                    item.factQuantity,
                    GisWorkNumber.factQuantity,
                    (v) {
                      setState(() {
                        item.factQuantity = v;
                        _dirty = true;
                      });
                    },
                  ),
                  _factField('Итого факт.', item.factTotalCost, GisWorkNumber.total, (v) {
                    setState(() {
                      item.factTotalCost = v;
                      _dirty = true;
                    });
                  }),
                ];
                if (wide) {
                  return Row(
                    children: [
                      for (int i = 0; i < factFields.length; i++) ...[
                        if (i > 0) const SizedBox(width: 8),
                        Expanded(child: factFields[i]),
                      ],
                    ],
                  );
                }
                return Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: factFields[0]),
                        const SizedBox(width: 8),
                        Expanded(child: factFields[1]),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(child: factFields[2]),
                        const SizedBox(width: 8),
                        Expanded(child: factFields[3]),
                      ],
                    ),
                  ],
                );
              },
            ),
            if (!inPlan)
              Text('Этой работы нет в плане ГИС ЖКХ за выбранный период.',
                  style: TextStyle(fontSize: 12, color: orange)),
            if (!item.hasData && !item.hasFactConflict)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Укажите цену, объём и количество либо итоговую стоимость. Все значения должны быть больше нуля.',
                  style: TextStyle(fontSize: 12, color: orange),
                ),
              ),
            if (item.hasFactConflict) ...[
              const SizedBox(height: 10),
              IosGlassCard(
                borderRadius: AppTheme.fieldCornerRadius,
                tintColor: orange,
                padding: const EdgeInsets.symmetric(
                    horizontal: 10, vertical: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 15, color: orange),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Если заполнено «Итого факт.», «Факт. цена» и '
                        '«Объём факт» должны быть пустыми',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.3,
                          color: orange,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _planMetric(String label, String? value) {
    final cs = Theme.of(context).colorScheme;
    final hasValue = value != null && value.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: cs.onSurface.withAlpha(130),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          hasValue ? value : '—',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: hasValue ? FontWeight.w600 : FontWeight.w400,
            color: hasValue ? cs.onSurface : cs.onSurface.withAlpha(90),
          ),
        ),
      ],
    );
  }

  Widget _factField(
    String label,
    String? value,
    GisWorkNumber number,
    void Function(String) onChanged,
  ) {
    return TextFormField(
      initialValue: value ?? '',
      onChanged: onChanged,
      keyboardType: TextInputType.numberWithOptions(decimal: number.fraction > 0),
      inputFormatters: [number.formatter],
      style: const TextStyle(fontSize: 13.5),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(fontSize: 12),
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
        ),
      ),
    );
  }

  // ─────────────── Catalog picker ───────────────

  void _showCatalogPicker() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (_) => _CatalogPickerSheet(
        roots: _catalogRoots,
        flat: _catalogFlat,
        selected: _selectedUuids,
        onToggle: _toggleWork,
      ),
    );
  }

  // ─────────────── helpers ───────────────

  void _toast(String msg, Color color) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 2),
    ));
  }

  String _errorText(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map && data.containsKey('detail')) {
        return data['detail'].toString();
      }
      return e.message ?? e.toString();
    }
    return e.toString();
  }
}

// ─────────────── Auto-fill dialog ───────────────

class _ReportAutoFillDialog extends StatelessWidget {
  final String periodLabel;
  final int proposedCount;

  const _ReportAutoFillDialog({
    required this.periodLabel,
    required this.proposedCount,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return IosDialogShell(
      maxWidth: 460,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IosSheetHeader(
            showHandle: false,
            title: 'Автозаполнение фиксации',
            subtitle: periodLabel,
            icon: Icons.auto_fix_high_rounded,
            iconColor: AppTheme.systemMint,
            onClose: () => Navigator.pop(context, false),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$proposedCount работ за $periodLabel',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Заменить текущие строки и скопировать плановые значения в фактические? '
                  'Проверьте выполненные работы и суммы перед сохранением.',
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.4,
                    color: cs.onSurface.withAlpha(155),
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 0.75,
            thickness: 0.75,
            color: AppTheme.glassBorder(context),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Отмена'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Скопировать'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────── Period picker dialog ───────────────

class _PeriodPickerDialog extends StatefulWidget {
  final int initialYear;
  final int initialMonth;
  final List<String> monthShortNames;

  const _PeriodPickerDialog({
    required this.initialYear,
    required this.initialMonth,
    required this.monthShortNames,
  });

  @override
  State<_PeriodPickerDialog> createState() => _PeriodPickerDialogState();
}

class _PeriodPickerDialogState extends State<_PeriodPickerDialog> {
  late int _selYear;
  late int _selMonth;

  @override
  void initState() {
    super.initState();
    _selYear = widget.initialYear;
    _selMonth = widget.initialMonth;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return IosDialogShell(
      maxWidth: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IosSheetHeader(
            showHandle: false,
            title: 'Выбор периода',
            icon: Icons.calendar_month_rounded,
            iconColor: accent,
            onClose: () => Navigator.pop(context),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                IosGlassCard(
                  borderRadius: AppTheme.fieldCornerRadius,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IosCircleIconButton(
                        icon: Icons.chevron_left_rounded,
                        tooltip: 'Предыдущий год',
                        onPressed: () => setState(() => _selYear--),
                      ),
                      Text(
                        '$_selYear год',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.25,
                          color: cs.onSurface,
                        ),
                      ),
                      IosCircleIconButton(
                        icon: Icons.chevron_right_rounded,
                        tooltip: 'Следующий год',
                        onPressed: () => setState(() => _selYear++),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                for (int row = 0; row < 3; row++) ...[
                  if (row > 0) const SizedBox(height: 8),
                  Row(
                    children: [
                      for (int col = 0; col < 4; col++) ...[
                        if (col > 0) const SizedBox(width: 8),
                        Expanded(
                          child: _monthTile(
                            month: row * 4 + col + 1,
                            accent: accent,
                            isDark: isDark,
                            onSurface: cs.onSurface,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
          Divider(
            height: 0.75,
            thickness: 0.75,
            color: AppTheme.glassBorder(context),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Отмена'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.pop(
                      context,
                      {'year': _selYear, 'month': _selMonth},
                    ),
                    child: const Text('Выбрать'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _monthTile({
    required int month,
    required Color accent,
    required bool isDark,
    required Color onSurface,
  }) {
    final selected = month == _selMonth;
    return Material(
      color: selected
          ? accent.withAlpha(isDark ? 55 : 32)
          : AppTheme.subtleFill(context),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: () => setState(() => _selMonth = month),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? accent : AppTheme.glassBorder(context),
              width: selected ? 1.2 : 0.75,
            ),
          ),
          child: Text(
            widget.monthShortNames[month],
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? accent : onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────── Catalog picker bottom sheet ───────────────

class _CatalogPickerSheet extends StatefulWidget {
  final List<_CatalogNode> roots;
  final Map<String, _CatalogNode> flat;
  final Set<String> selected;
  final void Function(String uuid, String code, String title) onToggle;

  const _CatalogPickerSheet({
    required this.roots,
    required this.flat,
    required this.selected,
    required this.onToggle,
  });

  @override
  State<_CatalogPickerSheet> createState() => _CatalogPickerSheetState();
}

class _CatalogPickerSheetState extends State<_CatalogPickerSheet> {
  String _query = '';
  final _queryCtrl = TextEditingController();
  final _expanded = <String>{};
  late Set<String> _selected;

  @override
  void initState() {
    super.initState();
    _selected = Set<String>.from(widget.selected);
  }

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  List<_CatalogNode> get _filtered {
    if (_query.isEmpty) return widget.roots;
    final q = _query.toLowerCase();
    return _filterNodes(widget.roots, q);
  }

  List<_CatalogNode> _filterNodes(List<_CatalogNode> nodes, String q) {
    final result = <_CatalogNode>[];
    for (final n in nodes) {
      final matches = n.code.toLowerCase().contains(q) ||
          n.title.toLowerCase().contains(q);
      final childMatches = _filterNodes(n.children, q);
      if (matches || childMatches.isNotEmpty) {
        result.add(_CatalogNode(
          code: n.code,
          title: n.title,
          uuid: n.uuid,
          isParent: n.isParent,
          depth: n.depth,
          children: childMatches.isNotEmpty ? childMatches : n.children,
        ));
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final nodes = _filtered;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (_, scrollCtrl) => Column(
        children: [
          IosSheetHeader(
            title: 'Справочник работ и услуг',
            subtitle: 'Выбрано: ${_selected.length}',
            icon: Icons.assignment_turned_in_rounded,
            iconColor: AppTheme.systemMint,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: IosSearchBar(
              controller: _queryCtrl,
              hintText: 'Поиск работ...',
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Expanded(
            child: nodes.isEmpty
                ? IosEmptyState(
                    icon: Icons.search_off_rounded,
                    iconColor: cs.onSurfaceVariant,
                    title: 'Ничего не найдено',
                    subtitle: 'Попробуйте изменить поисковый запрос',
                  )
                : ListView.separated(
                    controller: scrollCtrl,
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount: nodes.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 0.75,
                      thickness: 0.75,
                      indent: 16,
                      endIndent: 16,
                      color: AppTheme.glassBorder(context),
                    ),
                    itemBuilder: (_, i) => _buildNode(nodes[i], 0),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildNode(_CatalogNode node, int indent) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final isExpanded = _expanded.contains(node.code) || _query.isNotEmpty;
    final isSelected = _selected.contains(node.uuid);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () {
            if (node.isParent) {
              setState(() {
                if (_expanded.contains(node.code)) {
                  _expanded.remove(node.code);
                } else {
                  _expanded.add(node.code);
                }
              });
            } else {
              widget.onToggle(node.uuid, node.code, node.title);
              setState(() {
                if (_selected.contains(node.uuid)) {
                  _selected.remove(node.uuid);
                } else {
                  _selected.add(node.uuid);
                }
              });
            }
          },
          child: Padding(
            padding: EdgeInsets.fromLTRB(16.0 + indent * 16, 9, 14, 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: node.isParent
                      ? Icon(
                          isExpanded
                              ? Icons.expand_more_rounded
                              : Icons.chevron_right_rounded,
                          size: 20,
                          color: cs.onSurface.withAlpha(130),
                        )
                      : Icon(
                          isSelected
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          size: 20,
                          color: isSelected
                              ? accent
                              : cs.onSurface.withAlpha(85),
                        ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        node.code,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: node.isParent
                              ? accent
                              : cs.onSurface.withAlpha(140),
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        node.title,
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.3,
                          fontWeight: node.isParent || isSelected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: isSelected ? accent : cs.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (isExpanded && node.children.isNotEmpty)
          for (final child in node.children) _buildNode(child, indent + 1),
      ],
    );
  }
}
