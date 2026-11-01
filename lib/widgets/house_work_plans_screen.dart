// Экран «Планирование работ и услуг» дома.
//
// Открывается из карточки дома (house_form_dialog). Показывает
// план работ: для каждой работы — значения по месяцам (дата/кол-во),
// автозаполнение по характеристикам дома.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';

/// Значения одного месяца плана.
class _MonthValue {
  final int month;
  String? value; // число 0-99 или даты DD.MM.YYYY через ";"

  _MonthValue({required this.month, this.value});
}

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

  bool get hasData => months.values.any((v) => v != null && v.isNotEmpty);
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

class _HouseWorkPlansScreenState extends ConsumerState<HouseWorkPlansScreen> {
  List<_PlanItem> _items = [];
  List<_CatalogNode> _catalogRoots = [];
  Map<String, _CatalogNode> _catalogFlat = {};
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  bool _autoFilling = false;
  String? _error;
  late int _year;

  @override
  void initState() {
    super.initState();
    _year = DateTime.now().year;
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
        dio.get('/work-plans/${widget.locationId}',
            queryParameters: {'year': _year}),
        dio.get('/house-works/catalog'),
      ]);
      final plansData = responses[0].data as Map<String, dynamic>;
      final catalogData = responses[1].data as Map<String, dynamic>;

      final items = (plansData['items'] as List)
          .map((e) => _PlanItem.fromJson(e as Map<String, dynamic>))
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
        _items.add(_PlanItem(workUuid: uuid, code: code, title: title));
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
        'items': _items.map((w) => w.toJson()).toList(),
      };
      final resp =
          await dio.put('/work-plans/${widget.locationId}', data: body);
      final saved = (resp.data['items'] as List)
          .map((e) => _PlanItem.fromJson(e as Map<String, dynamic>))
          .toList();
      if (!mounted) return;
      setState(() {
        _items = saved;
        _saving = false;
        _dirty = false;
      });
      _toast('План сохранён', AppTheme.successGreen);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _toast(_errorText(e), AppTheme.errorRed);
    }
  }

  Future<void> _autoFill() async {
    setState(() => _autoFilling = true);
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.post(
        '/work-plans/${widget.locationId}/auto-fill',
        data: {'year': _year},
      );
      final data = resp.data as Map<String, dynamic>;
      final proposed = (data['items'] as List)
          .map((e) => _PlanItem.fromJson(e as Map<String, dynamic>))
          .toList();
      final warnings = (data['warnings'] as List?)?.cast<String>() ?? [];

      if (!mounted) return;

      final accept = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Автозаполнение плана'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                    'Предложено ${proposed.length} работ на $_year год.',
                    style: const TextStyle(fontSize: 14)),
                if (warnings.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  for (final w in warnings)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.warning_amber,
                              size: 16, color: Colors.orange),
                          const SizedBox(width: 6),
                          Expanded(
                              child: Text(w,
                                  style: const TextStyle(fontSize: 12))),
                        ],
                      ),
                    ),
                ],
                const SizedBox(height: 12),
                const Text('Заменить текущий план?',
                    style: TextStyle(fontWeight: FontWeight.w500)),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Заменить'),
            ),
          ],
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
      _toast(_errorText(e), AppTheme.errorRed);
    }
  }

  void _changeYear(int delta) {
    _year += delta;
    _dirty = false;
    _load();
  }

  void _toast(String text, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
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
    return Scaffold(
      appBar: AppBar(
        title: Text('План работ $_year',
            style: const TextStyle(fontSize: 17)),
        actions: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            tooltip: 'Предыдущий год',
            onPressed: _loading ? null : () => _changeYear(-1),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            tooltip: 'Следующий год',
            onPressed: _loading ? null : () => _changeYear(1),
          ),
          if (_autoFilling)
            const Padding(
              padding: EdgeInsets.all(12),
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IconButton(
              icon: const Icon(Icons.auto_fix_high),
              tooltip: 'Автозаполнение',
              onPressed: _loading ? null : _autoFill,
            ),
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: 'Добавить работу',
            onPressed: _loading ? null : () => _showCatalogPicker(),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline,
                            size: 44, color: AppTheme.errorRed),
                        const SizedBox(height: 12),
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        OutlinedButton(
                          onPressed: _load,
                          child: const Text('Повторить'),
                        ),
                      ],
                    ),
                  ),
                )
              : _items.isEmpty
                  ? _emptyState()
                  : _buildList(),
      bottomNavigationBar: _items.isNotEmpty
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${_items.length} работ · '
                        '${_items.where((w) => w.hasData).length} заполнены',
                        style: TextStyle(
                          fontSize: 13,
                          color: cs.onSurface.withAlpha(150),
                        ),
                      ),
                    ),
                    _saving
                        ? const SizedBox(
                            width: 44,
                            height: 44,
                            child: Center(
                                child: CircularProgressIndicator(
                                    strokeWidth: 2)))
                        : ElevatedButton.icon(
                            onPressed: _dirty ? _save : null,
                            icon: const Icon(Icons.save, size: 18),
                            label: const Text('Сохранить'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppTheme.primaryBlue,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(20)),
                            ),
                          ),
                  ],
                ),
              ),
            )
          : null,
    );
  }

  Widget _emptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.calendar_month,
                size: 64,
                color:
                    Theme.of(context).colorScheme.onSurface.withAlpha(60)),
            const SizedBox(height: 16),
            Text('План работ пуст',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurface,
                )),
            const SizedBox(height: 8),
            Text(
              'Добавьте работы из справочника ГИС ЖКХ\nили используйте автозаполнение',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color:
                    Theme.of(context).colorScheme.onSurface.withAlpha(130),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton.icon(
                  onPressed: _autoFill,
                  icon: const Icon(Icons.auto_fix_high, size: 18),
                  label: const Text('Автозаполнение'),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(
                  onPressed: () => _showCatalogPicker(),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Добавить'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primaryBlue,
                    foregroundColor: Colors.white,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildList() {
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 80),
      itemCount: _items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final item = _items[index];
        return _PlanCard(
          item: item,
          year: _year,
          onChanged: () => setState(() => _dirty = true),
          onRemove: () {
            setState(() {
              _items.removeAt(index);
              _dirty = true;
            });
          },
        );
      },
    );
  }

  void _showCatalogPicker() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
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

/// Карточка одной работы плана с полями ввода по месяцам.
class _PlanCard extends StatefulWidget {
  final _PlanItem item;
  final int year;
  final VoidCallback onChanged;
  final VoidCallback onRemove;

  const _PlanCard({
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
      _controllers[m] = TextEditingController(
          text: widget.item.months[m] ?? '');
    }
  }

  @override
  void didUpdateWidget(covariant _PlanCard old) {
    super.didUpdateWidget(old);
    if (old.item.workUuid != widget.item.workUuid) {
      for (int m = 1; m <= 12; m++) {
        _controllers[m]!.text = widget.item.months[m] ?? '';
      }
    }
  }

  void _apply(int month) {
    final text = _controllers[month]!.text.trim();
    widget.item.months[month] = text.isEmpty ? null : text;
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
    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() => _expanded = !_expanded),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    item.hasData
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 20,
                    color: item.hasData
                        ? Colors.green
                        : cs.onSurface.withAlpha(80),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.code.isNotEmpty ? item.code : item.title,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: cs.primary,
                          ),
                        ),
                        Text(
                          item.title,
                          style:
                              TextStyle(fontSize: 14, color: cs.onSurface),
                          maxLines: _expanded ? 10 : 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (!_expanded)
                          Text(
                            _summary(),
                            style: TextStyle(
                                fontSize: 11,
                                color: cs.onSurface.withAlpha(120)),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close,
                        size: 18, color: cs.onSurface.withAlpha(100)),
                    onPressed: widget.onRemove,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                  ),
                ],
              ),
              if (_expanded) ...[
                const SizedBox(height: 10),
                // Сетка месяцев 4×3
                for (int row = 0; row < 3; row++) ...[
                  if (row > 0) const SizedBox(height: 6),
                  Row(
                    children: [
                      for (int col = 0; col < 4; col++) ...[
                        if (col > 0) const SizedBox(width: 6),
                        Expanded(
                          child: _monthField(row * 4 + col + 1),
                        ),
                      ],
                    ],
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  'Число (0-99) или даты ДД.ММ.ГГГГ через ;',
                  style: TextStyle(
                      fontSize: 10, color: cs.onSurface.withAlpha(100)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _monthField(int month) {
    return TextField(
      controller: _controllers[month],
      onChanged: (_) => _apply(month),
      style: const TextStyle(fontSize: 12),
      decoration: InputDecoration(
        labelText: _monthNames[month - 1],
        labelStyle: const TextStyle(fontSize: 10),
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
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
          children:
              childMatches.isNotEmpty ? childMatches : node.children,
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
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: cs.onSurface.withAlpha(40),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Справочник работ и услуг',
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              controller: _searchController,
              onChanged: (v) =>
                  setState(() => _searchQuery = v.toLowerCase()),
              decoration: InputDecoration(
                hintText: 'Поиск работы...',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                      )
                    : null,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Text('Ничего не найдено',
                        style: TextStyle(
                            color: cs.onSurface.withAlpha(120))))
                : ListView.builder(
                    controller: scrollController,
                    itemCount: filtered.length,
                    itemBuilder: (ctx, i) =>
                        _buildNode(filtered[i], 0),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildNode(_CatalogNode node, int indent) {
    final cs = Theme.of(context).colorScheme;
    final isExpanded =
        _expanded.contains(node.code) || _searchQuery.isNotEmpty;
    final selected = widget.selectedUuids.contains(node.uuid);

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
              setState(() {});
            }
          },
          child: Padding(
            padding:
                EdgeInsets.fromLTRB(16.0 + indent * 16, 6, 12, 6),
            child: Row(
              children: [
                if (node.isParent)
                  Icon(
                    isExpanded
                        ? Icons.expand_more
                        : Icons.chevron_right,
                    size: 20,
                    color: cs.onSurface.withAlpha(120),
                  )
                else
                  Icon(
                    selected
                        ? Icons.check_box
                        : Icons.check_box_outline_blank,
                    size: 20,
                    color: selected
                        ? AppTheme.primaryBlue
                        : cs.onSurface.withAlpha(80),
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        node.code,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: node.isParent
                              ? cs.primary
                              : cs.onSurface.withAlpha(150),
                        ),
                      ),
                      Text(
                        node.title,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: node.isParent
                              ? FontWeight.w600
                              : FontWeight.normal,
                          color: cs.onSurface,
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
          for (final child in node.children)
            _buildNode(child, indent + 1),
      ],
    );
  }
}

