import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/gis_details_models.dart';
import '../models/permission_key.dart';
import '../providers/offline_edit_permission.dart';
import '../services/permission_service.dart';
import '../services/gis_details_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_conflict_guard.dart';
import '../widgets/select_with_custom_input.dart';

/// Расширенные сведения ГИС ЖКХ для одного объекта.
class GisParamsScreen extends ConsumerStatefulWidget {
  final String groupKey;
  final String ownerType;
  final int ownerId;
  final String ownerTitle;

  const GisParamsScreen({
    super.key,
    required this.groupKey,
    required this.ownerType,
    required this.ownerId,
    required this.ownerTitle,
  });

  @override
  ConsumerState<GisParamsScreen> createState() => _GisParamsScreenState();
}

class _GisParamsScreenState extends ConsumerState<GisParamsScreen>
    with RealtimeScreenMixin<GisParamsScreen> {
  final Map<String, String> _values = {};
  Map<String, String> _initial = {};

  bool _loading = true;
  bool _saving = false;
  int _loadRequest = 0;
  bool _refreshPending = false;
  String? _error;
  String _search = '';
  bool _onlyFilled = false;
  final Set<String> _expanded = {};
  final _scroll = ScrollController();
  final _searchCtrl = TextEditingController();
  late final LiveConflictController _conflictCtrl;

  bool get _dirty {
    if (_values.length != _initial.length) return true;
    for (final entry in _values.entries) {
      if (_initial[entry.key] != entry.value) return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _conflictCtrl = LiveConflictController(
      entityType: 'gis_parameter',
      entityId: widget.ownerId,
      detectChanges: true,
      readCurrentValues: () => {
        for (final key in {..._values.keys, ..._initial.keys}) key: _values[key],
      },
      onCleanPatch: (patch) {
        if (!mounted) return;
        setState(() {
          for (final entry in patch.entries) {
            if (entry.value == null || entry.value == '') {
              _values.remove(entry.key);
            } else {
              _values[entry.key] = entry.value.toString();
            }
          }
        });
      },
      onAcceptServerData: (_) => _load(silent: false),
    );
    _load();
    subscribeRealtime(
      {'gis_parameter'},
      readsFromServer: true,
      onEvents: (_) {
        if (_saving) {
          _refreshPending = true;
        } else {
          _load(silent: !_loading);
        }
      },
      where: (e) {
        if (e.isBulkReload) return true;
        final group = e.changes?['group_key'];
        final owner = e.changes?['owner_type'];
        if (group != null && group != widget.groupKey) return false;
        if (owner != null && owner != widget.ownerType) return false;
        return e.affectsId(widget.ownerId) ||
            e.parentId == widget.ownerId ||
            (widget.ownerType == 'house' && e.locationId == widget.ownerId);
      },
    );
  }

  @override
  void dispose() {
    _conflictCtrl.dispose();
    _scroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  static String? _latestServerTimestamp(Iterable<GisParamValue> rows) {
    DateTime? bestDt;
    String? bestRaw;
    for (final r in rows) {
      final raw = r.updatedAt;
      if (raw == null || raw.isEmpty) continue;
      final dt = DateTime.tryParse(raw)?.toUtc();
      if (dt != null && (bestDt == null || dt.isAfter(bestDt))) {
        bestDt = dt;
        bestRaw = raw;
      } else {
        bestRaw ??= raw;
      }
    }
    return bestRaw;
  }

  Future<void> _load({bool silent = false}) async {
    final request = ++_loadRequest;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final service = ref.read(gisDetailsServiceProvider);
      final saved = await service.getParams(
        ownerType: widget.ownerType,
        ownerId: widget.ownerId,
        groupKey: widget.groupKey,
      );
      if (!mounted || request != _loadRequest) return;
      final loaded = <String, String>{
        for (final e in saved)
          if ((e.value ?? '').isNotEmpty) e.paramName: e.value!,
      };
      final version = _latestServerTimestamp(saved);
      if (silent && (_dirty || _conflictCtrl.hasConflict)) {
        _conflictCtrl.applySnapshot({
          for (final name in {..._initial.keys, ...loaded.keys, ..._values.keys})
            name: loaded[name],
        }, version: version);
        _initial = Map.of(loaded);
      } else {
        _values
          ..clear()
          ..addAll(loaded);
        _initial = Map.of(loaded);
        _conflictCtrl.resetDirty(newBaseVersion: version);
      }
    } catch (e) {
      if (!mounted || request != _loadRequest || silent) return;
      _error = ErrorMessageMapper.map(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save() async {
    if (_saving || !_dirty || _conflictCtrl.hasWarning ||
        !ref.read(writeAccessProvider) ||
        !ref.read(permissionStateProvider).hasPermission(PermissionKey.savedLocationUpdate)) {
      return;
    }
    ++_loadRequest;
    setState(() => _saving = true);
    try {
      final result = await ref.read(gisDetailsServiceProvider).saveParams(
            groupKey: widget.groupKey,
            ownerType: widget.ownerType,
            ownerId: widget.ownerId,
            params: _values.entries
                .map((e) => GisParamValue(paramName: e.key, value: e.value))
                .toList(),
            ifUnmodifiedSince: _conflictCtrl.baseVersion,
          );
      if (!mounted) return;
      final applied = <String, String>{
        for (final e in result.params)
          if ((e.value ?? '').isNotEmpty) e.paramName: e.value!,
      };
      setState(() {
        _values
          ..clear()
          ..addAll(applied);
        _initial = Map.of(applied);
        _saving = false;
      });
      _conflictCtrl.resetDirty(
        newBaseVersion: result.updatedAt ?? _latestServerTimestamp(result.params),
      );
      _showSaved(result.warnings, queued: result.queued);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      if (!_conflictCtrl.handleHttpConflict(e)) {
        _showError(ErrorMessageMapper.map(e));
      }
    } finally {
      if (mounted && _refreshPending) {
        _refreshPending = false;
        _load(silent: true);
      }
    }
  }

  void _showSaved(List<String> warnings, {required bool queued}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    if (warnings.isEmpty) {
      messenger.showSnackBar(SnackBar(
        content: Text(queued ? 'Сведения сохранены на устройстве и ожидают отправки' : 'Сведения сохранены'),
        backgroundColor: AppTheme.green(context),
        duration: const Duration(seconds: 2),
      ));
      return;
    }
    messenger.showSnackBar(SnackBar(
      backgroundColor: AppTheme.orange(context),
      duration: const Duration(seconds: 8),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Сохранено, но ${warnings.length} '
              '${_plural(warnings.length, "значение", "значения", "значений")} '
              'портал может отклонить:'),
          const SizedBox(height: 4),
          ...warnings
              .take(3)
              .map((w) => Text('• $w', style: const TextStyle(fontSize: 12))),
          if (warnings.length > 3)
            Text('…и ещё ${warnings.length - 3}',
                style: const TextStyle(fontSize: 12)),
        ],
      ),
    ));
  }

  String _plural(int n, String one, String few, String many) {
    final mod100 = n % 100;
    if (mod100 >= 11 && mod100 <= 14) return many;
    switch (n % 10) {
      case 1:
        return one;
      case 2:
      case 3:
      case 4:
        return few;
      default:
        return many;
    }
  }

  void _showError(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: AppTheme.red(context),
      duration: const Duration(seconds: 6),
    ));
  }

  Future<bool> _confirmLeave() async {
    if (!_dirty) return true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Выйти без сохранения?'),
        content: const Text('Внесённые изменения не сохранены.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Остаться')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Выйти', style: TextStyle(color: AppTheme.red(ctx))),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx, false);
              _save();
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    return leave == true;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final writable = ref.watch(permissionStateProvider).hasPermission(PermissionKey.savedLocationUpdate) &&
        ref.watch(writeAccessProvider);
    final catalog = ref.watch(gisCatalogProvider);

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final navigator = Navigator.of(context);
        if (await _confirmLeave()) navigator.pop(true);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              catalog.maybeWhen(
                data: (groups) {
                  final group = groups
                      .where((g) => g.key == widget.groupKey)
                      .firstOrNull;
                  return Text(
                    group?.title ?? 'Сведения ГИС',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  );
                },
                orElse: () => const Text('Сведения ГИС'),
              ),
              Text(
                widget.ownerTitle,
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
        ),
        body: Center(
          child: IosAdaptiveBody(
            child: catalog.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => _buildError(ErrorMessageMapper.map(e)),
              data: (groups) {
                final group =
                    groups.where((g) => g.key == widget.groupKey).firstOrNull;
                if (group == null) {
                  return _buildError(
                      'Группа «${widget.groupKey}» отсутствует в шаблоне на сервере');
                }
                if (_loading) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (_error != null) return _buildError(_error!);
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: LiveConflictBanner(
                        controller: _conflictCtrl,
                        entityLabel: 'Параметры ГИС',
                      ),
                    ),
                    Expanded(child: _buildForm(group)),
                  ],
                );
              },
            ),
          ),
        ),
        floatingActionButton: catalog.maybeWhen(
          data: (_) => !writable || _loading || _error != null
              ? null
              : FloatingActionButton.extended(
                  onPressed: _saving || !_dirty ? null : _save,
                  backgroundColor:
                      _dirty ? AppTheme.accent(context) : Colors.blueGrey,
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.check_rounded),
                  label: Text(_saving
                      ? 'Сохранение…'
                      : (_dirty ? 'Сохранить' : 'Сохранено')),
                ),
          orElse: () => null,
        ),
      ),
    );
  }

  Widget _buildError(String message) => IosEmptyState(
        icon: Icons.error_outline_rounded,
        iconColor: AppTheme.orange(context),
        title: 'Ошибка загрузки',
        subtitle: message,
        action: FilledButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Повторить'),
        ),
      );

  String _sectionOf(GisParamDef param) {
    final name = param.name;
    final cut = name.indexOf('.');
    if (cut <= 0) return 'Прочее';
    var head = name.substring(0, cut).trim();
    for (final prefix in const [
      'Внутридомовая инженерная система ',
      'Внутридомовая система ',
    ]) {
      if (head.startsWith(prefix)) {
        head = head.substring(prefix.length).trim();
        break;
      }
    }
    if (head.isEmpty) return 'Прочее';
    return head[0].toUpperCase() + head.substring(1);
  }

  Widget _buildForm(GisParamGroup group) {
    final query = _search.trim().toLowerCase();
    var params = group.params;
    if (query.isNotEmpty) {
      params =
          params.where((p) => p.name.toLowerCase().contains(query)).toList();
    }
    if (_onlyFilled) {
      params = params
          .where((p) => (_values[p.name] ?? '').isNotEmpty)
          .toList();
    }

    final filled = group.params
        .where((p) => (_values[p.name] ?? '').isNotEmpty)
        .length;

    final sections = <String, List<GisParamDef>>{};
    for (final param in params) {
      sections.putIfAbsent(_sectionOf(param), () => []).add(param);
    }

    return Column(
      children: [
        _buildToolbar(group, filled),
        Expanded(
          child: params.isEmpty
              ? IosEmptyState(
                  icon: Icons.search_off_rounded,
                  iconColor: AppTheme.accent(context),
                  title: _onlyFilled
                      ? 'Заполненных параметров нет'
                      : 'Ничего не найдено',
                  subtitle: _onlyFilled
                      ? 'Снимите фильтр «Заполненные», чтобы увидеть все поля'
                      : 'Попробуйте другой поисковый запрос',
                )
              : ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                  children: [
                    for (final entry in sections.entries)
                      _buildSection(
                        entry.key,
                        entry.value,
                        forceOpen: query.isNotEmpty || _onlyFilled,
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildToolbar(GisParamGroup group, int filled) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final total = group.params.length;
    final progress = total == 0 ? 0.0 : filled / total;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: Column(
        children: [
          IosGlassCard(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Заполнено $filled из $total',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13.5,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    FilterChip(
                      label: const Text('Заполненные',
                          style: TextStyle(fontSize: 12)),
                      selected: _onlyFilled,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setState(() => _onlyFilled = v),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 5,
                    backgroundColor: cs.onSurface.withAlpha(22),
                    color: filled == total && total > 0 ? green : null,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          IosSearchBar(
            controller: _searchCtrl,
            hintText: 'Поиск параметра...',
            onChanged: (v) => setState(() => _search = v),
            onClear: () => setState(() => _search = ''),
          ),
        ],
      ),
    );
  }

  Widget _buildSection(
    String title,
    List<GisParamDef> params, {
    bool forceOpen = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    final filled =
        params.where((p) => (_values[p.name] ?? '').isNotEmpty).length;
    final open = forceOpen || _expanded.contains(title);

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      child: Column(
        children: [
          InkWell(
            onTap: forceOpen
                ? null
                : () => setState(() {
                      if (!_expanded.remove(title)) _expanded.add(title);
                    }),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  _countBadge(filled, params.length),
                  if (!forceOpen)
                    Icon(
                      open
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 22,
                      color: cs.onSurface.withAlpha(135),
                    ),
                ],
              ),
            ),
          ),
          if (open) ...[
            const Divider(height: 1),
            const SizedBox(height: 4),
            for (final param in params) _buildParamField(param),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _countBadge(int filled, int total) {
    final complete = filled == total && total > 0;
    final color = complete
        ? AppTheme.green(context)
        : (filled > 0
            ? AppTheme.accent(context)
            : Theme.of(context).colorScheme.onSurface.withAlpha(135));
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: IosStatusPill(label: '$filled/$total', color: color),
    );
  }

  String _fieldLabel(GisParamDef param) {
    final label = param.label;
    final cut = label.indexOf('.');
    if (cut <= 0) return label;
    final tail = label.substring(cut + 1).trim();
    return tail.isEmpty ? label : tail;
  }

  void _setValue(String name, String? value) {
    setState(() {
      if (value == null || value.isEmpty) {
        _values.remove(name);
      } else {
        _values[name] = value;
      }
    });
  }

  Widget _buildParamField(GisParamDef param) {
    final value = _values[param.name];
    if (!ref.watch(permissionStateProvider).hasPermission(PermissionKey.savedLocationUpdate) ||
        !ref.watch(writeAccessProvider)) {
      return ListTile(
        title: Text(_fieldLabel(param)),
        subtitle: Text(value == null || value.isEmpty ? 'Не заполнено' : value),
      );
    }

    if (param.values.isNotEmpty) {
      return SelectWithCustomInput(
        allowCustom: false,
        label: _fieldLabel(param),
        value: value,
        values: param.values,
        multiple: param.multiple,
        hint: _hintFor(param),
        unit: param.unit,
        onChanged: (v) => _setValue(param.name, v),
      );
    }

    if (param.valueType == 'bool') {
      return SelectWithCustomInput(
        allowCustom: false,
        label: _fieldLabel(param),
        value: value,
        values: const ['Да', 'Нет'],
        emptyLabel: 'не заполнено',
        hint: _hintFor(param),
        onChanged: (v) => _setValue(param.name, v),
      );
    }

    return GisValueField(
      label: _fieldLabel(param),
      value: value,
      valueType: param.valueType,
      unit: param.unit,
      hint: _hintFor(param),
      onChanged: (v) => _setValue(param.name, v),
    );
  }

  String? _hintFor(GisParamDef param) {
    final parts = <String>[param.name];
    switch (param.valueType) {
      case 'year':
        parts.add('Год в формате ГГГГ (1600–2215)');
        break;
      case 'date':
        parts.add('Дата в формате ДД.ММ.ГГГГ');
        break;
      case 'integer':
        parts.add('Целое число, до 9 цифр');
        break;
      case 'number':
        parts.add('Число, разделитель — точка или запятая');
        break;
    }
    if (param.multiple) {
      parts.add('Можно указать несколько значений — в файл уйдут '
          'отдельными строками');
    }
    return parts.join('\n');
  }
}
