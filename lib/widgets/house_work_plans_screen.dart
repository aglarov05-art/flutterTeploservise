// Экран «Планирование работ и услуг» дома.
//
// Открывается из карточки дома (house_form_dialog). Показывает
// план работ: для каждой работы — значения по месяцам (дата/кол-во),
// автозаполнение по характеристикам дома.
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/base_api_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import 'ios_ui.dart';
import 'live_conflict_guard.dart';

/// Данные одной работы плана.
class _PlanItem {
  final String workUuid;
  final String code;
  final String title;
  final Map<int, String?> months; // month_number -> value

  _PlanItem({
    required this.workUuid,
    required this.code,
    required this.title,
    Map<int, String?>? months,
  }) : months = months ?? {};

  factory _PlanItem.fromJson(Map<String, dynamic> j) {
    final monthsRaw = j['months'] as Map<String, dynamic>? ?? {};
    final months = <int, String?>{};
    for (final e in monthsRaw.entries) {
      final m = int.tryParse(e.key);
      if (m != null) months[m] = e.value?.toString();
    }
    return _PlanItem(
      workUuid: j['work_uuid'] ?? '',
      code: j['code'] ?? j['work_code'] ?? '',
      title: j['title'] ?? '',
      months: months,
    );
  }

  Map<String, dynamic> toJson() => {
        'work_uuid': workUuid,
        'months': [
          for (final e in months.entries)
            if (e.value != null && e.value!.isNotEmpty)
              {'month': e.key, 'value': e.value},
        ],
      };

  int get filledMonthsCount =>
      months.values.where((v) => v != null && v.isNotEmpty).length;

  bool get hasData => filledMonthsCount > 0;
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

class HouseWorkPlansScreen extends ConsumerStatefulWidget {
  final int locationId;
  final String houseName;

  const HouseWorkPlansScreen({
    super.key,
    required this.locationId,
    required this.houseName,
  });

  @override
  ConsumerState<HouseWorkPlansScreen> createState() =>
      _HouseWorkPlansScreenState();
}

class _HouseWorkPlansScreenState extends ConsumerState<HouseWorkPlansScreen>
    with RealtimeScreenMixin<HouseWorkPlansScreen> {
  List<_PlanItem> _items = [];
  List<_CatalogNode> _catalogRoots = [];
  Map<String, _CatalogNode> _catalogFlat = {};
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  int _request = 0;
  bool _autoFilling = false;
  String? _error;
  late int _year;
  List<int> _templateMonths = [];
  late final LiveConflictController _conflictCtrl;

  @override
  void initState() {
    super.initState();
    _year = DateTime.now().year;
    _conflictCtrl = LiveConflictController(
      entityType: 'work_plan',
      entityId: widget.locationId,
      onAcceptServerData: (data) {
        final rawItems = data['items'];
        final dataYear = data['year'];
        if (rawItems is List &&
            (dataYear == null || dataYear == _year) &&
            mounted) {
          setState(() {
            _items = rawItems
                .map((e) => _PlanItem.fromJson(Map<String, dynamic>.from(e as Map)))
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
      {'house_work', 'work_plan'},
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
      where: (e) {
        if (e.isSystemReload) return true;
        final owner = e.locationId ?? e.changes?['location_id'] ??
            (e.parentType == 'saved_location' ? e.parentId : null);
        if (owner != null && owner.toString() != widget.locationId.toString()) return false;
        final year = e.entityData?['year'] ?? e.changes?['year'];
        if (year != null && year.toString() != _year.toString()) return false;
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
      message: 'Несохранённые изменения плана работ будут потеряны.',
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
        dio.get('/work-plans/${widget.locationId}',
            queryParameters: {'year': _year}),
        dio.get('/house-works/catalog'),
      ]);
      if (!mounted || request != _request) return;
      final plansData = responses[0].data as Map<String, dynamic>;
      final catalogData = responses[1].data as Map<String, dynamic>;

      final items = (plansData['items'] as List)
          .map((e) => _PlanItem.fromJson(e as Map<String, dynamic>))
          .toList();

      final catalogItems =
          (catalogData['items'] as List).cast<Map<String, dynamic>>();

      _buildTree(catalogItems);
      _templateMonths = (plansData['template_months'] as List?)?.cast<int>() ?? [];

      if (_dirty) {
        final version = plansData['updated_at']?.toString();
        if (version == null || version != _conflictCtrl.baseVersion) {
          _conflictCtrl.markDirty('items');
          _conflictCtrl.handleRemoteEvent(RealtimeDomainEvent.fromActionMap({
            'entity_type': 'work_plan',
            'entity_id': widget.locationId,
            'action_type': 'update',
            'entity_data': plansData,
          }));
        }
        setState(() => _loading = false);
        return;
      }
      _conflictCtrl.resetDirty(
        newBaseVersion: plansData['updated_at']?.toString(),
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
        _items.add(_PlanItem(workUuid: uuid, code: code, title: title));
      }
      _dirty = true;
    });
  }

  Future<void> _save() async {
    if (_conflictCtrl.hasWarning) return;
    ++_request;
    setState(() => _saving = true);
    try {
      final dio = ref.read(dioProvider);
      final body = {
        'year': _year,
        'items': _items.map((w) => w.toJson()).toList(),
      };
      final headers = _conflictCtrl.buildConcurrencyHeaders();
      final resp = await dio.put(
        '/work-plans/${widget.locationId}',
        data: body,
        options: headers.isNotEmpty ? Options(headers: headers) : null,
      );
      final saved = (resp.data['items'] as List)
          .map((e) => _PlanItem.fromJson(e as Map<String, dynamic>))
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
      _toast('План сохранён', AppTheme.green(context));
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
        '/work-plans/${widget.locationId}/auto-fill',
        data: {
          'year': _year,
          if (_templateMonths.isNotEmpty) 'months': _templateMonths,
        },
      );
      final data = resp.data as Map<String, dynamic>;
      final proposed = (data['items'] as List)
          .map((e) => _PlanItem.fromJson(e as Map<String, dynamic>))
          .toList();
      final warnings = (data['warnings'] as List?)?.cast<String>() ?? [];

      if (!mounted) return;

      final accept = await showDialog<bool>(
        context: context,
        builder: (ctx) => _PlanAutoFillDialog(
          year: _year,
          houseName: widget.houseName,
          proposedCount: proposed.length,
          warnings: warnings,
        ),
      );

      if (accept == true && mounted) {
        setState(() {
          _items = proposed;
          _dirty = true;
          _autoFilling = false;
        });
      } else {
        if (mounted) setState(() => _autoFilling = false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _autoFilling = false);
      _toast(_errorText(e), AppTheme.red(context));
    }
  }

  Future<void> _changeYear(int delta) async {
    if (_saving || _autoFilling || !await _confirmLeave() || !mounted) return;
    _year += delta;
    _templateMonths = [];
    _dirty = false;
    _load();
  }

  void _toast(String text, Color color) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  String _errorText(dynamic e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map && data.containsKey('detail')) {
        return data['detail'].toString();
      }
      return e.message ?? 'Ошибка сети';
    }
    return e.toString();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filledCount = _items.where((w) => w.hasData).length;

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
            const Text('План работ'),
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
          _yearSelector(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: LiveConflictBanner(
              controller: _conflictCtrl,
              entityLabel: 'План работ',
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? IosEmptyState(
                        icon: Icons.error_outline_rounded,
                        iconColor: AppTheme.red(context),
                        title: 'Ошибка загрузки',
                        subtitle: _error!,
                        action: FilledButton.icon(
                          onPressed: _load,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Повторить'),
                        ),
                      )
                    : _items.isEmpty
                        ? _emptyState()
                        : _buildList(),
          ),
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
                                color: AppTheme.systemIndigo,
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

  Widget _yearSelector() {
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
                tooltip: 'Предыдущий год',
                onPressed: _loading ? null : () => _changeYear(-1),
              ),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      Icons.calendar_month_rounded,
                      size: 18,
                      color: AppTheme.systemIndigo,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '$_year год',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                        color: cs.onSurface,
                      ),
                    ),
                    if (!_loading && _error == null) ...[
                      const SizedBox(width: 10),
                      IosStatusPill(
                        label: '${_items.length}',
                        color: AppTheme.systemIndigo,
                      ),
                    ],
                  ],
                ),
              ),
              IosCircleIconButton(
                icon: Icons.chevron_right_rounded,
                tooltip: 'Следующий год',
                onPressed: _loading ? null : () => _changeYear(1),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyState() {
    return IosEmptyState(
      icon: Icons.calendar_month_rounded,
      iconColor: AppTheme.systemIndigo,
      title: 'План работ на $_year год пуст',
      subtitle: 'Добавьте работы из справочника ГИС ЖКХ\n'
          'или используйте автозаполнение',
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

  Widget _buildList() {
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
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final item = _items[index];
                return _PlanCard(
                  key: ValueKey('${item.workUuid}_$_year'),
                  item: item,
                  year: _year,
                  templateMonths: _templateMonths,
                  onChanged: () => setState(() => _dirty = true),
                  onRemove: () {
                    setState(() {
                      _items.removeAt(index);
                      _dirty = true;
                    });
                  },
                );
              },
            ),
          );
        },
      ),
    );
  }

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
      builder: (ctx) => _CatalogPicker(
        roots: _catalogRoots,
        flat: _catalogFlat,
        selectedUuids: _selectedUuids,
        onToggle: (uuid, code, title) {
          _toggleWork(uuid, code, title);
        },
      ),
    );
  }
}

/// Диалог подтверждения автозаполнения плана в стиле iOS 27.2.1.
class _PlanAutoFillDialog extends StatelessWidget {
  final int year;
  final String houseName;
  final int proposedCount;
  final List<String> warnings;

  const _PlanAutoFillDialog({
    required this.year,
    required this.houseName,
    required this.proposedCount,
    required this.warnings,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);

    return IosDialogShell(
      maxWidth: 460,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IosSheetHeader(
            showHandle: false,
            title: 'Автозаполнение плана',
            subtitle: '$year год · $houseName',
            icon: Icons.auto_fix_high_rounded,
            iconColor: AppTheme.systemIndigo,
            onClose: () => Navigator.pop(context, false),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Предложено $proposedCount работ на $year год.',
                    style: TextStyle(
                      fontSize: 14.5,
                      height: 1.4,
                      color: cs.onSurface,
                    ),
                  ),
                  if (warnings.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    IosGlassCard(
                      borderRadius: AppTheme.fieldCornerRadius,
                      tintColor: orange,
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (int i = 0; i < warnings.length; i++) ...[
                            if (i > 0) const SizedBox(height: 6),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(Icons.warning_amber_rounded,
                                    size: 16, color: orange),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    warnings[i],
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      height: 1.35,
                                      color: cs.onSurface.withAlpha(215),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    'Заменить текущий план?',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                ],
              ),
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
                    child: const Text('Заменить'),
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

/// Карточка одной работы плана с полями ввода по месяцам.
class _PlanCard extends StatefulWidget {
  final List<int> templateMonths;
  final _PlanItem item;
  final int year;
  final VoidCallback onChanged;
  final VoidCallback onRemove;

  const _PlanCard({
    required this.templateMonths,
    super.key,
    required this.item,
    required this.year,
    required this.onChanged,
    required this.onRemove,
  });

  @override
  State<_PlanCard> createState() => _PlanCardState();
}

class _PlanCardState extends State<_PlanCard> {
  final Map<int, TextEditingController> _controllers = {};
  bool _expanded = false;

  static const _monthNames = [
    'Янв', 'Фев', 'Мар', 'Апр', 'Май', 'Июн',
    'Июл', 'Авг', 'Сен', 'Окт', 'Ноя', 'Дек',
  ];

  @override
  void initState() {
    super.initState();
    for (int m = 1; m <= 12; m++) {
      _controllers[m] =
          TextEditingController(text: widget.item.months[m] ?? '');
    }
  }

  @override
  void didUpdateWidget(covariant _PlanCard old) {
    super.didUpdateWidget(old);
    if (old.item != widget.item || old.year != widget.year) {
      for (int m = 1; m <= 12; m++) {
        _controllers[m]!.text = widget.item.months[m] ?? '';
      }
    }
  }

  void _apply(int month) {
    final text = _controllers[month]!.text.trim();
    widget.item.months[month] = text.isEmpty ? null : text;
    setState(() {});
    widget.onChanged();
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Краткое описание заполненных месяцев.
  String _summary() {
    final filled = <String>[];
    for (int m = 1; m <= 12; m++) {
      final v = widget.item.months[m];
      if (v != null && v.isNotEmpty) {
        filled.add(_monthNames[m - 1]);
      }
    }
    if (filled.isEmpty) return 'нет данных';
    return filled.join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final item = widget.item;
    final filledMonths = item.filledMonthsCount;
    final excluded = filledMonths > 0 &&
        widget.templateMonths.isNotEmpty &&
        !widget.templateMonths.any((m) => item.months[m]?.isNotEmpty == true);

    return IosGlassCard(
      onTap: () => setState(() => _expanded = !_expanded),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  item.hasData
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 21,
                  color: item.hasData
                      ? AppTheme.green(context)
                      : cs.onSurface.withAlpha(80),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (item.code.isNotEmpty) ...[
                          Text(
                            item.code,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.accent(context),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        IosStatusPill(
                          label: '$filledMonths/12 мес.',
                          color: item.hasData
                              ? AppTheme.green(context)
                              : cs.onSurfaceVariant,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      item.title,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                        height: 1.3,
                        color: cs.onSurface,
                      ),
                      maxLines: _expanded ? 10 : 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (!_expanded) ...[
                      const SizedBox(height: 3),
                      Text(
                        _summary(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurface.withAlpha(130),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                _expanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                size: 20,
                color: cs.onSurface.withAlpha(120),
              ),
              const SizedBox(width: 6),
              IosCircleIconButton(
                icon: Icons.delete_outline_rounded,
                tooltip: 'Удалить',
                iconColor: AppTheme.red(context),
                size: 30,
                iconSize: 16,
                onPressed: widget.onRemove,
              ),
            ],
          ),
          if (excluded)
            Text(
              'Работа не попадёт в файл. Заполните хотя бы один месяц периода шаблона.',
              style: TextStyle(fontSize: 12, color: AppTheme.orange(context)),
            ),
          if (_expanded) ...[
            const SizedBox(height: 12),
            Divider(
              height: 0.75,
              thickness: 0.75,
              color: AppTheme.glassBorder(context),
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                final cols = constraints.maxWidth >= 680 ? 6 : 4;
                final rows = 12 ~/ cols;
                return Column(
                  children: [
                    for (int row = 0; row < rows; row++) ...[
                      if (row > 0) const SizedBox(height: 8),
                      Row(
                        children: [
                          for (int col = 0; col < cols; col++) ...[
                            if (col > 0) const SizedBox(width: 8),
                            Expanded(
                              child: _monthField(row * cols + col + 1),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ],
                );
              },
            ),
            const SizedBox(height: 8),
            Text(
              'Число (0-99) или даты ДД.ММ.ГГГГ через ;'
              '${widget.templateMonths.isNotEmpty && widget.templateMonths.length < 12 ? '\nВыгружаемые месяцы — ${widget.templateMonths.map((m) => _monthNames[m - 1]).join(', ')}' : ''}',
              style: TextStyle(
                fontSize: 11.5,
                color: cs.onSurface.withAlpha(120),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _monthField(int month) {
    return TextField(
      controller: _controllers[month],
      onChanged: (_) => _apply(month),
      style: const TextStyle(fontSize: 12.5),
      decoration: InputDecoration(
        labelText: _monthNames[month - 1],
        labelStyle: const TextStyle(fontSize: 11),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
        ),
      ),
    );
  }
}

/// Пикер каталога работ — модальный bottom sheet с деревом.
class _CatalogPicker extends StatefulWidget {
  final List<_CatalogNode> roots;
  final Map<String, _CatalogNode> flat;
  final Set<String> selectedUuids;
  final void Function(String uuid, String code, String title) onToggle;

  const _CatalogPicker({
    required this.roots,
    required this.flat,
    required this.selectedUuids,
    required this.onToggle,
  });

  @override
  State<_CatalogPicker> createState() => _CatalogPickerState();
}

class _CatalogPickerState extends State<_CatalogPicker> {
  final _searchController = TextEditingController();
  String _searchQuery = '';
  final Set<String> _expanded = {};
  late Set<String> _selected;

  @override
  void initState() {
    super.initState();
    _selected = Set<String>.from(widget.selectedUuids);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<_CatalogNode> _filtered(List<_CatalogNode> nodes) {
    if (_searchQuery.isEmpty) return nodes;
    return _filterTree(nodes);
  }

  List<_CatalogNode> _filterTree(List<_CatalogNode> nodes) {
    final result = <_CatalogNode>[];
    for (final node in nodes) {
      final titleMatch = node.title.toLowerCase().contains(_searchQuery) ||
          node.code.toLowerCase().contains(_searchQuery);
      final childMatches = _filterTree(node.children);
      if (titleMatch || childMatches.isNotEmpty) {
        result.add(_CatalogNode(
          code: node.code,
          title: node.title,
          uuid: node.uuid,
          isParent: node.isParent,
          depth: node.depth,
          children: childMatches.isNotEmpty ? childMatches : node.children,
        ));
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filtered = _filtered(widget.roots);
    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) => Column(
        children: [
          IosSheetHeader(
            title: 'Справочник работ и услуг',
            subtitle: 'Выбрано: ${_selected.length}',
            icon: Icons.calendar_month_rounded,
            iconColor: AppTheme.systemIndigo,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: IosSearchBar(
              controller: _searchController,
              hintText: 'Поиск работы...',
              onChanged: (v) => setState(() => _searchQuery = v.toLowerCase()),
            ),
          ),
          Expanded(
            child: filtered.isEmpty
                ? IosEmptyState(
                    icon: Icons.search_off_rounded,
                    iconColor: cs.onSurfaceVariant,
                    title: 'Ничего не найдено',
                    subtitle: 'Попробуйте изменить поисковый запрос',
                  )
                : ListView.separated(
                    controller: scrollController,
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 0.75,
                      thickness: 0.75,
                      indent: 16,
                      endIndent: 16,
                      color: AppTheme.glassBorder(context),
                    ),
                    itemBuilder: (ctx, i) => _buildNode(filtered[i], 0),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildNode(_CatalogNode node, int indent) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final isExpanded =
        _expanded.contains(node.code) || _searchQuery.isNotEmpty;
    final selected = _selected.contains(node.uuid);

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
                          selected
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          size: 20,
                          color: selected ? accent : cs.onSurface.withAlpha(85),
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
                          fontWeight: node.isParent || selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: selected ? accent : cs.onSurface,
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
