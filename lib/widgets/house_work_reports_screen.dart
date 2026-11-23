// Экран «Фиксация работ и услуг» дома.
//
// Открывается из карточки дома (house_form_dialog). Показывает
// фактические данные работ за конкретный месяц/год:
// плановые цены/объёмы (предзаполнены) + фактические (вводит пользователь).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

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

  bool get hasData =>
      (planPrice != null && planPrice!.isNotEmpty) ||
      (factPrice != null && factPrice!.isNotEmpty) ||
      (factVolume != null && factVolume!.isNotEmpty) ||
      (factQuantity != null && factQuantity!.isNotEmpty) ||
      (factTotalCost != null && factTotalCost!.isNotEmpty);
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
    extends ConsumerState<HouseWorkReportsScreen> {
  List<_ReportItem> _items = [];
  List<_CatalogNode> _catalogRoots = [];
  Map<String, _CatalogNode> _catalogFlat = {};
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  bool _autoFilling = false;
  String? _error;
  late int _year;
  late int _month;

  static const _monthNames = [
    '', 'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь',
    'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь',
  ];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _year = now.year;
    _month = now.month;
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final dio = ref.read(dioProvider);
      final responses = await Future.wait([
        dio.get('/work-reports/${widget.locationId}',
            queryParameters: {'year': _year, 'month': _month}),
        dio.get('/house-works/catalog'),
      ]);
      final reportData = responses[0].data as Map<String, dynamic>;
      final catalogData = responses[1].data as Map<String, dynamic>;

      final items = (reportData['items'] as List)
          .map((e) => _ReportItem.fromJson(e as Map<String, dynamic>))
          .toList();

      final catalogItems =
          (catalogData['items'] as List).cast<Map<String, dynamic>>();

      _buildTree(catalogItems);

      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _errorText(e);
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
        final parentCode =
            '${parts.sublist(0, parts.length - 1).join('.')}.';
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
        _items.add(_ReportItem(workUuid: uuid, code: code, title: title));
      }
      _dirty = true;
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final dio = ref.read(dioProvider);
      final body = {
        'year': _year,
        'month': _month,
        'items': _items.map((w) => w.toJson()).toList(),
      };
      final resp =
          await dio.put('/work-reports/${widget.locationId}', data: body);
      final saved = (resp.data['items'] as List)
          .map((e) => _ReportItem.fromJson(e as Map<String, dynamic>))
          .toList();
      if (!mounted) return;
      setState(() {
        _items = saved;
        _saving = false;
        _dirty = false;
      });
      _toast('Фиксация сохранена', AppTheme.green(context));
    } catch (e) {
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
        builder: (ctx) => AlertDialog(
          title: const Text('Автозаполнение фиксации'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${proposed.length} работ за ${_monthNames[_month]} $_year'),
                const SizedBox(height: 8),
                Text(
                  'Плановые данные будут заполнены из перечня работ и плана дома. '
                  'Фактические данные нужно будет ввести вручную.',
                  style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(ctx).colorScheme.onSurface.withAlpha(145),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Заполнить')),
          ],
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

  void _changeMonth(int delta) {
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
    return Scaffold(
      appBar: AppBar(
        title: Text('Фиксация работ — ${widget.houseName}',
            style: const TextStyle(fontSize: 16)),
        actions: [
          if (_dirty)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: _saving ? null : _save,
                style: FilledButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Сохранить'),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          _periodSelector(),
          _actionBar(),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _periodSelector() {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Center(
        child: IosAdaptiveBody(
          child: IosGlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IosCircleIconButton(
                  icon: Icons.chevron_left_rounded,
                  tooltip: 'Предыдущий месяц',
                  onPressed: () => _changeMonth(-1),
                ),
                InkWell(
                  onTap: _pickMonthYear,
                  borderRadius: BorderRadius.circular(14),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.calendar_month_rounded,
                            size: 17, color: AppTheme.accent(context)),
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
                      ],
                    ),
                  ),
                ),
                IosCircleIconButton(
                  icon: Icons.chevron_right_rounded,
                  tooltip: 'Следующий месяц',
                  onPressed: () => _changeMonth(1),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickMonthYear() async {
    final result = await showDialog<Map<String, int>>(
      context: context,
      builder: (ctx) {
        int selYear = _year;
        int selMonth = _month;
        return StatefulBuilder(builder: (ctx, setDialogState) {
          return AlertDialog(
            title: const Text('Выбор периода'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left),
                      onPressed: () =>
                          setDialogState(() => selYear--),
                    ),
                    Text('$selYear',
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold)),
                    IconButton(
                      icon: const Icon(Icons.chevron_right),
                      onPressed: () =>
                          setDialogState(() => selYear++),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: List.generate(12, (i) {
                    final m = i + 1;
                    final selected = m == selMonth;
                    return ChoiceChip(
                      label: Text(_monthNames[m].substring(0, 3)),
                      selected: selected,
                      onSelected: (_) =>
                          setDialogState(() => selMonth = m),
                    );
                  }),
                ),
              ],
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Отмена')),
              FilledButton(
                  onPressed: () => Navigator.pop(
                      ctx, {'year': selYear, 'month': selMonth}),
                  child: const Text('Выбрать')),
            ],
          );
        });
      },
    );
    if (result != null) {
      setState(() {
        _year = result['year']!;
        _month = result['month']!;
        _dirty = false;
      });
      _load();
    }
  }

  Widget _actionBar() {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Center(
      child: IosAdaptiveBody(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${_items.length} работ',
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: onSurface.withAlpha(145)),
                ),
              ),
              TextButton.icon(
                onPressed: _autoFilling ? null : _autoFill,
                icon: _autoFilling
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.auto_fix_high_rounded, size: 18),
                label: const Text('Автозаполнение'),
              ),
              const SizedBox(width: 4),
              TextButton.icon(
                onPressed: _showCatalogPicker,
                icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                label: const Text('Добавить'),
              ),
            ],
          ),
        ),
      ),
    );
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
        iconColor: Colors.teal,
        title: 'Нет данных фиксации',
        subtitle: 'За ${_monthNames[_month]} $_year работы не заполнены',
        action: FilledButton.icon(
          onPressed: _autoFill,
          icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
          label: const Text('Автозаполнить'),
        ),
      );
    }
    return Center(
      child: IosAdaptiveBody(
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 80),
          itemCount: _items.length,
          itemBuilder: (_, i) => _buildItemCard(i),
        ),
      ),
    );
  }

  Widget _buildItemCard(int index) {
    final item = _items[index];
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header: title + delete
          Row(
            children: [
              Expanded(
                child: Text(
                  '${item.code} ${item.title}',
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                icon: Icon(Icons.delete_outline_rounded,
                    size: 20, color: AppTheme.red(context)),
                onPressed: () {
                  setState(() {
                    _items.removeAt(index);
                    _dirty = true;
                  });
                },
                tooltip: 'Удалить',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Плановые данные (readonly)
          _dataRow('Расч. цена', item.planPrice, readOnly: true),
          _dataRow('Объём план', item.planVolume, readOnly: true),
          _dataRow('Кол-во план', item.planQuantity, readOnly: true),
          _dataRow('Итого расч.', item.planTotalCost, readOnly: true),
          const Divider(height: 18),
          // Фактические данные (editable)
          _editableRow('Факт. цена', item.factPrice, (v) {
            item.factPrice = v;
            _dirty = true;
          }),
          _editableRow('Объём факт', item.factVolume, (v) {
            item.factVolume = v;
            _dirty = true;
          }),
          _editableRow('Кол-во факт', item.factQuantity, (v) {
            item.factQuantity = v;
            _dirty = true;
          }, isInteger: true),
          _editableRow('Итого факт.', item.factTotalCost, (v) {
            item.factTotalCost = v;
            _dirty = true;
          }),
          // Hint
          if (item.factTotalCost != null &&
              item.factTotalCost!.isNotEmpty &&
              (item.factPrice != null && item.factPrice!.isNotEmpty ||
                  item.factVolume != null && item.factVolume!.isNotEmpty))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Если заполнено «Итого факт.», «Факт. цена» и «Объём факт» должны быть пустыми',
                style: TextStyle(fontSize: 11.5, color: AppTheme.orange(context)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _dataRow(String label, String? value, {bool readOnly = false}) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        children: [
          SizedBox(
            width: 106,
            child: Text(label,
                style: TextStyle(fontSize: 12.5, color: onSurface.withAlpha(140))),
          ),
          Expanded(
            child: Text(
              value ?? '—',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: value != null ? FontWeight.w500 : FontWeight.normal,
                color: value != null ? onSurface : onSurface.withAlpha(90),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _editableRow(
    String label,
    String? value,
    void Function(String) onChanged, {
    bool isInteger = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 106,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppTheme.accent(context),
              ),
            ),
          ),
          Expanded(
            child: SizedBox(
              height: 38,
              child: TextFormField(
                initialValue: value ?? '',
                onChanged: onChanged,
                keyboardType: TextInputType.numberWithOptions(
                    decimal: !isInteger),
                inputFormatters: isInteger
                    ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(2)]
                    : [FilteringTextInputFormatter.allow(RegExp(r'[\d.,]'))],
                style: const TextStyle(fontSize: 13.5),
                decoration: const InputDecoration(
                  isDense: true,
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────── Catalog picker ───────────────

  void _showCatalogPicker() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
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
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      duration: const Duration(seconds: 2),
    ));
  }

  String _errorText(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map && data.containsKey('detail')) return data['detail'];
      return e.message ?? e.toString();
    }
    return e.toString();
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
    final nodes = _filtered;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (_, scrollCtrl) => Column(
        children: [
          const IosSheetHeader(
            title: 'Справочник работ и услуг',
            icon: Icons.assignment_turned_in_rounded,
            iconColor: Colors.teal,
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
            child: ListView(
              controller: scrollCtrl,
              children: _buildNodes(nodes),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildNodes(List<_CatalogNode> nodes) {
    final widgets = <Widget>[];
    for (final node in nodes) {
      _addNodeWidgets(widgets, node, 0);
    }
    return widgets;
  }

  void _addNodeWidgets(
      List<Widget> widgets, _CatalogNode node, int indent) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final isExpanded = _expanded.contains(node.code) || _query.isNotEmpty;
    final isSelected = widget.selected.contains(node.uuid);

    widgets.add(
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
            setState(() {});
          }
        },
        child: Padding(
          padding: EdgeInsets.only(
              left: 16.0 + indent * 16, right: 14, top: 8, bottom: 8),
          child: Row(
            children: [
              if (node.isParent)
                Icon(
                  isExpanded
                      ? Icons.expand_more_rounded
                      : Icons.chevron_right_rounded,
                  size: 20,
                  color: cs.onSurface.withAlpha(130),
                )
              else
                Icon(
                  isSelected
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded,
                  size: 20,
                  color: isSelected ? accent : cs.onSurface.withAlpha(90),
                ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${node.code} ${node.title}',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight:
                        node.isParent ? FontWeight.w600 : FontWeight.normal,
                    color: isSelected ? accent : cs.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if ((isExpanded || _query.isNotEmpty) && node.children.isNotEmpty) {
      for (final child in node.children) {
        _addNodeWidgets(widgets, child, indent + 1);
      }
    }
  }
}

