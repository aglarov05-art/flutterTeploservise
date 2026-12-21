import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../services/base_api_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';

/// Текст ошибки от сервера, а не `DioException.message`.
///
/// Предохранитель от блокировки системы возвращает объяснение в `detail`
/// («нельзя снять право у последнего владельца»). Без разбора тела клиент
/// показывал обобщённое «invalid status code 400», и причина отказа
/// до пользователя не доходила.
String _serverError(Object e) {
  if (e is DioException) {
    final data = e.response?.data;
    if (data is Map && data['detail'] != null) return data['detail'].toString();
    return e.message ?? e.toString();
  }
  return e.toString();
}

/// Экран редактирования прав доступа пользователя (только admin).
///
/// Путь: Список пользователей → Карточка пользователя → «Управление правами»
///
/// API:
///   GET  /permissions/registry     — каталог ключей
///   GET  /permissions/{user_id}    — текущие права
///   PUT  /permissions/{user_id}    — дельта-обновление
///   POST /permissions/{user_id}/reset — сброс к пресету роли
class PermissionEditorScreen extends ConsumerStatefulWidget {
  final int userId;
  final String userName;

  const PermissionEditorScreen({
    super.key,
    required this.userId,
    required this.userName,
  });

  @override
  ConsumerState<PermissionEditorScreen> createState() => _PermissionEditorScreenState();
}

class _PermissionEditorScreenState extends ConsumerState<PermissionEditorScreen>
    with RealtimeScreenMixin<PermissionEditorScreen> {
  bool _isLoading = true;
  int _request = 0;
  List<_RegistryItem>? _registry;
  bool _isSaving = false;
  String? _error;
  String? _roleName;
  String? _roleKey;
  /// Цель — пользователь с ролью «Администратор».
  bool _isAdmin = false;

  /// Редактируем свои собственные права — предупреждаем отдельно: снятое
  /// подействует на редактирующего немедленно.
  bool get _isSelf => ref.read(currentUserIdProvider) == widget.userId;

  /// Все ключи из registry, группированные по категории.
  List<_PermissionSection> _sections = [];

  /// Текущие значения тумблеров.
  Map<String, bool> _values = {};

  /// Оригинальные значения (для определения дельты).
  Map<String, bool> _originalValues = {};

  bool get _hasChanges => !mapEquals(_values, _originalValues);

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      {'user_permission', 'user'},
      readsFromServer: true,
      onEvents: (events) {
        if (events.any((e) => e.entityType == 'user' && e.action == RealtimeAction.delete &&
            e.affectsId(widget.userId))) {
          ++_request;
          final route = ModalRoute.of(context);
          if (route != null && !route.isFirst && route.isActive) {
            Navigator.of(context).removeRoute(route);
          } else {
            setState(() {
              _isLoading = false;
              _error = 'Пользователь удалён';
              _values = {};
              _originalValues = {};
            });
          }
          return;
        }
        if (events.any((e) => e.isSystemReload)) _registry = null;
        _load(silent: true, mergeDirty: true);
      },
      where: (e) {
        if (e.isBulkReload) return true;
        if (e.entityType == 'user') {
          return !const {'login', 'logout'}.contains(e.rawAction) && e.affectsId(widget.userId);
        }
        final user = e.entityData?['target_user_id'] ?? e.changes?['target_user_id'] ??
            (e.parentType == 'user' ? e.parentId : null);
        return user != null ? user.toString() == widget.userId.toString() : e.affectsId(widget.userId);
      },
    );
  }

  // ─── Load ───

  Future<void> _load({bool silent = false, bool mergeDirty = false}) async {
    if (ref.read(isOfflineProvider)) return;
    final request = ++_request;
    if (!silent) {
      setState(() { _isLoading = true; _error = null; });
    }

    try {
      final dio = ref.read(dioProvider);

      // 1. Registry
      final registryItems = _registry ?? ((await dio.get('/permissions/registry')).data['items'] as List? ?? [])
          .map((e) => _RegistryItem(
                key: e['key'] as String,
                description: e['description'] as String,
                category: e['category'] as String,
              ))
          .toList();

      // 2. User permissions
      if (!mounted || request != _request) return;
      _registry = registryItems;
      final permResp = await dio.get('/permissions/${widget.userId}');
      final permData = permResp.data as Map<String, dynamic>;
      final rawPerms = (permData['permissions'] as Map<String, dynamic>? ?? {})
          .map((k, v) => MapEntry(k, v == true));
      // Сервер отдаёт `role` (ключ вроде ADMIN), а не `role_display_name` —
      // из-за несовпадения имени поля шапка с ролью не показывалась вовсе.
      final roleName = (permData['role_display_name'] ?? permData['role']) as String?;
      final isAdmin = permData['is_admin'] == true;

      // Build sections
      final grouped = <String, List<_RegistryItem>>{};
      for (final item in registryItems) {
        grouped.putIfAbsent(item.category, () => []).add(item);
      }

      final sections = grouped.entries.map((e) {
        final items = e.value
            .map((r) => _PermissionItem(
                  key: r.key,
                  title: _localizedAction(r.key),
                  description: r.description,
                ))
            .toList()
          ..sort((a, b) => a.title.compareTo(b.title));

        return _PermissionSection(
          category: e.key,
          title: _localizedCategory(e.key),
          icon: _categoryIcon(e.key),
          items: items,
        );
      }).toList()
        ..sort((a, b) => a.title.compareTo(b.title));

      if (!mounted || request != _request) return;
      bool preservedDirty = false;
      final nextValues = Map<String, bool>.from(rawPerms);
      if (mergeDirty && _hasChanges) {
        for (final entry in _values.entries) {
          if (rawPerms.containsKey(entry.key) && rawPerms[entry.key] != entry.value &&
              _originalValues[entry.key] != entry.value) {
            // Сохраняем несохранённый пользовательский выбор для изменённых ключей,
            // одновременно тихо обновляя незатронутые (clean) тумблеры с сервера.
            nextValues[entry.key] = entry.value;
            preservedDirty = true;
          }
        }
      }

      setState(() {
        _sections = sections;
        _values = nextValues;
        _originalValues = Map.from(rawPerms);
        _roleName = roleName;
        _roleKey = permData['role'] as String?;
        _isAdmin = isAdmin;
        _error = null;
        _isLoading = false;
      });
      if (preservedDirty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Права обновлены. Ваши правки ещё не отправлены. Нажмите «Сохранить».'),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      }
    } catch (e) {
      if (!mounted || request != _request) return;
      if (!silent || _sections.isEmpty) {
        setState(() {
          _error = 'Не удалось загрузить: ${_serverError(e)}';
          _isLoading = false;
        });
      }
    }
  }

  // ─── Save ───

  Future<void> _save() async {
    if (_isSaving || ref.read(isOfflineProvider)) return;
    final delta = <String, bool>{};
    for (final entry in _values.entries) {
      if (_originalValues[entry.key] != entry.value) {
        delta[entry.key] = entry.value;
      }
    }
    if (delta.isEmpty) return;

    setState(() => _isSaving = true);

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.put(
        '/permissions/${widget.userId}',
        data: {'permissions': delta},
      );

      // Ответ PUT содержит матрицу КАК В БАЗЕ — ею и обновляем экран, чтобы
      // показанное совпадало с сохранённым.
      final newPerms = (resp.data['permissions'] as Map<String, dynamic>? ?? {})
          .map((k, v) => MapEntry(k, v == true));

      if (!mounted) return;
      setState(() {
        _values = Map.from(newPerms);
        _originalValues = Map.from(newPerms);
        _isAdmin = resp.data['is_admin'] == true;
        _isSaving = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('✅ Права обновлены'),
          backgroundColor: AppTheme.green(context),
        ),
      );
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('❌ Ошибка: ${_serverError(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  // ─── Reset ───

  Future<void> _resetToPreset() async {
    if (_isSaving || ref.read(isOfflineProvider)) return;
    final request = _request;
    final original = _originalValues;
    final dio = ref.read(dioProvider);
    // Соответствует LEGACY_ROLE_MAPPING сервера при сбросе без role_key.
    final presetKey = switch (_roleKey) {
      'OBSERVER' => 'OFFICE_WORKER',
      'GUEST' => 'OPERATOR',
      _ => _roleKey,
    };
    bool stillCurrent() {
      if (!mounted) return false;
      if (_request == request && identical(original, _originalValues) &&
          identical(dio, ref.read(dioProvider)) && !ref.read(isOfflineProvider)) {
        return true;
      }
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Данные изменились. Проверьте права ещё раз.'),
      ));
      return false;
    }

    setState(() => _isSaving = true);
    try {
      final response = await dio.get('/permissions/presets');
      if (!mounted || !stillCurrent()) return;
      final preset = (response.data as List).whereType<Map>()
          .where((p) => presetKey != null && p['role_key'] == presetKey)
          .firstOrNull;
      final permissions = preset?['permissions'];
      if (permissions is! Map || permissions.isEmpty ||
          permissions.values.any((v) => v is! bool)) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Не удалось проверить пресет роли. Права не изменены.'),
        ));
        return;
      }
      final target = Map<String, bool>.from(permissions);
      final keys = {...original.keys, ...target.keys}.toList()..sort();
      final changes = keys.where((k) => (original[k] ?? false) != (target[k] ?? false));
      final role = preset?['display_name'] ?? presetKey;
      setState(() => _isSaving = false);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: const Text('Сбросить права доступа?'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.userName, style: const TextStyle(fontWeight: FontWeight.w700)),
              Text('Роль: $_roleName'),
              Text('Пресет: $role'),
              const SizedBox(height: 12),
              if (changes.isEmpty)
                const Text('Сохранённые права уже соответствуют пресету.')
              else ...[
                const Text('Изменения вступят в силу сразу.'),
                for (final enabled in [false, true])
                  if (changes.any((k) => (target[k] ?? false) == enabled)) ...[
                    const SizedBox(height: 12),
                    Text(enabled ? 'Будет разрешено' : 'Будет запрещено',
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    for (final key in changes)
                      if ((target[key] ?? false) == enabled)
                        Text('• ${_localizedCategory(key.split('.').first)} — ${_localizedAction(key)}'),
                  ],
              ],
              if (_hasChanges) ...[
                const SizedBox(height: 12),
                const Text('Несохранённые правки будут потеряны.'),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            if (changes.isNotEmpty || _hasChanges)
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(changes.isEmpty ? 'Отменить правки' : 'Сбросить права'),
              ),
          ],
        ),
      );
      if (confirmed != true || !stillCurrent()) return;
      if (changes.isEmpty) {
        setState(() => _values = Map.of(original));
        return;
      }
      setState(() => _isSaving = true);
      await dio.post('/permissions/${widget.userId}/reset');
      if (!mounted) return;
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка сброса: ${_serverError(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // ─── Audit log (GET /permissions/audit) ───

  Future<void> _showAuditLog() async {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (ctx) => _PermissionAuditSheet(
        userId: widget.userId,
        userName: widget.userName,
        localizeAction: _localizedAction,
      ),
    );
  }

  // ─── Role presets (GET /permissions/presets) ───

  Future<void> _showPresetsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.7,
        child: FutureBuilder<Response>(
          future: ref.read(dioProvider).get('/permissions/presets'),
          builder: (ctx, snap) {
            return Column(
              children: [
                const IosSheetHeader(
                  title: 'Применить пресет роли',
                  icon: Icons.layers_rounded,
                  iconColor: AppTheme.systemIndigo,
                ),
                Expanded(
                  child: snap.connectionState == ConnectionState.waiting
                      ? const Center(child: CircularProgressIndicator())
                      : snap.hasError
                          ? Center(child: Text('Ошибка: ${_serverError(snap.error!)}'))
                          : Builder(builder: (_) {
                              final presets = (snap.data?.data as List? ?? [])
                                  .whereType<Map>()
                                  .map((e) => Map<String, dynamic>.from(e))
                                  .toList();
                              if (presets.isEmpty) {
                                return const Center(child: Text('Пресеты не найдены'));
                              }
                              return ListView.separated(
                                padding: const EdgeInsets.all(12),
                                itemCount: presets.length,
                                separatorBuilder: (_, _) => const Divider(height: 1),
                                itemBuilder: (_, i) {
                                  final p = presets[i];
                                  final perms = (p['permissions'] as Map?)
                                          ?.map((k, v) => MapEntry(k.toString(), v == true)) ??
                                      <String, bool>{};
                                  final enabledCount = perms.values.where((v) => v).length;
                                  final displayName = p['display_name']?.toString() ?? p['role_key']?.toString() ?? '';
                                  final desc = p['description']?.toString() ?? '';
                                  return ListTile(
                                    leading: CircleAvatar(
                                      backgroundColor: AppTheme.systemIndigo.withAlpha(25),
                                      child: const Icon(Icons.shield_outlined, color: AppTheme.systemIndigo, size: 20),
                                    ),
                                    title: Text(displayName, style: const TextStyle(fontWeight: FontWeight.w600)),
                                    subtitle: Text(
                                      '${desc.isNotEmpty ? '$desc · ' : ''}Включено $enabledCount из ${perms.length}',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    trailing: const Icon(Icons.chevron_right),
                                    onTap: () {
                                      Navigator.pop(ctx);
                                      setState(() {
                                        for (final entry in perms.entries) {
                                          if (_values.containsKey(entry.key)) {
                                            _values[entry.key] = entry.value;
                                          }
                                        }
                                      });
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text('Применён пресет «$displayName». Нажмите «Сохранить».'),
                                          backgroundColor: AppTheme.systemIndigo,
                                        ),
                                      );
                                    },
                                  );
                                },
                              );
                            }),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  // ─── Build ───

  // Закрепляем имя, чтобы после прокрутки было видно, чьи права меняются.
  Widget _withIdentity(Widget child) {
    return Column(
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .24),
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              'Сотрудник: ${widget.userName}',
              key: const ValueKey('permission_employee'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ),
        Expanded(child: child),
      ],
    );
  }

  Widget _savedPermissions() {
    final own = ref.watch(currentUserIdProvider) == widget.userId;
    final snapshot = ref.watch(permissionStateProvider);
    // Не подставляем права вошедшего сотрудника для чужой карточки.
    // Для другого сотрудника можно показать лишь уже открытую матрицу.
    final saved = own && snapshot.isLoaded
        ? snapshot.permissions
        : snapshot.hasPermission(PermissionKey.userManagePermissions)
            ? _originalValues
            : const <String, bool>{};
    final keys = saved.keys.toList()..sort();
    return Scaffold(
      appBar: AppBar(title: const Text('Права доступа')),
      body: _withIdentity(IosAdaptiveBody(
        child: ListView.builder(
          itemCount: keys.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.all(16),
                child: Text(keys.isEmpty
                    ? 'Права сотрудника появятся после подключения к серверу.'
                    : 'Сохранённые права доступны только для чтения. Изменить их можно после подключения.'),
              );
            }
            final key = keys[index - 1];
            final enabled = saved[key] == true;
            return ListTile(
              leading: Icon(_categoryIcon(key.split('.').first)),
              title: Text(_localizedCategory(key.split('.').first)),
              subtitle: Text(_localizedAction(key)),
              trailing: Icon(
                enabled ? Icons.check_circle_outline : Icons.remove_circle_outline,
                semanticLabel: enabled ? 'Разрешено' : 'Запрещено',
              ),
            );
          },
        ),
      )),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(isOfflineProvider, (previous, offline) {
      if (offline) {
        ++_request;
      } else if (previous == true) {
        _registry = null;
        _load(mergeDirty: true);
      }
    });
    return PopScope(
      canPop: !_isSaving && !_hasChanges,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _isSaving || !_hasChanges) return;
        final discard = await showIosConfirmDialog(
          context,
          title: 'Выйти без сохранения?',
          message: 'Изменения прав сотрудника ${widget.userName} будут потеряны.',
          cancelLabel: 'Продолжить правку',
          confirmLabel: 'Выйти',
          isDestructive: true,
        );
        if (discard && context.mounted && !_isSaving) Navigator.of(context).pop();
      },
      child: ref.watch(isOfflineProvider) ? _savedPermissions() : _editor(Theme.of(context)),
    );
  }

  Widget _editor(ThemeData theme) {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        leadingWidth: 44,
        title: const FittedBox(fit: BoxFit.scaleDown, child: Text('Права')),
        actions: [
          IosCircleIconButton(
            icon: Icons.layers_outlined,
            tooltip: 'Пресеты ролей',
            onPressed: _isSaving ? null : _showPresetsSheet,
          ),
          const SizedBox(width: 6),
          IosCircleIconButton(
            icon: Icons.history_rounded,
            tooltip: 'Журнал изменений прав',
            onPressed: _isSaving ? null : _showAuditLog,
          ),
          if (_hasChanges) ...[
            const SizedBox(width: 6),
            _isSaving
                ? const Padding(
                    padding: EdgeInsets.only(right: 16, left: 6),
                    child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: FilledButton(
                      onPressed: _save,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      child: const Text('Сохранить'),
                    ),
                  ),
          ] else
            const SizedBox(width: 12),
        ],
      ),
      body: _withIdentity(_isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _buildError()
              : _buildContent(theme)),
    );
  }

  Widget _buildError() {
    return IosEmptyState(
      icon: Icons.warning_amber_rounded,
      iconColor: AppTheme.orange(context),
      title: 'Не удалось загрузить права',
      subtitle: _error,
      action: FilledButton(onPressed: () => _load(mergeDirty: true), child: const Text('Повторить')),
    );
  }

  Widget _buildContent(ThemeData theme) {
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);

    return Align(
      alignment: Alignment.topCenter,
      child: IosAdaptiveBody(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
          children: [
            // Preset header
            if (_roleName != null) ...[
              IosGlassCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                child: Row(
                  children: [
                    IosSquircleIcon(
                      icon: Icons.shield_rounded,
                      color: accent,
                      size: 38,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Базовый пресет', style: theme.textTheme.labelSmall),
                          Text(
                            _roleName!,
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                    ),
                    OutlinedButton(
                      onPressed: _isSaving ? null : _resetToPreset,
                      child: const Text('Сбросить', style: TextStyle(fontSize: 12.5)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],

            if (_isAdmin || _isSelf) ...[
              IosGlassCard(
                tintColor: orange,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 20, color: orange),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _isSelf
                            ? 'Это ваши права. Ограничения подействуют и на вас. '
                              'Право «Управление матрицей прав» себе снять нельзя — '
                              'иначе вы потеряете доступ к этому экрану.'
                            : 'Роль «Администратор» больше не даёт обхода: '
                              'выключенные тумблеры ограничат и этого пользователя.',
                        style: theme.textTheme.bodySmall?.copyWith(height: 1.38),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
            ],

            // Permission sections
            for (final section in _sections) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
                child: Row(
                  children: [
                    Icon(section.icon, size: 16, color: accent),
                    const SizedBox(width: 7),
                    Text(
                      section.title.toUpperCase(),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                        color: theme.colorScheme.onSurface.withAlpha(145),
                      ),
                    ),
                  ],
                ),
              ),
              IosGroupedSection(
                dividerIndent: 16,
                children: [
                  for (final item in section.items)
                    SwitchListTile.adaptive(
                      title: Text(item.title,
                          style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500)),
                      subtitle: Text(item.description,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurface.withAlpha(135),
                          )),
                      value: _values[item.key] ?? false,
                      activeThumbColor: Colors.white,
                      activeTrackColor: AppTheme.green(context),
                      onChanged: _isSaving
                          ? null
                          : (val) => setState(() => _values[item.key] = val),
                    ),
                ],
              ),
              const SizedBox(height: 18),
            ],
          ],
        ),
      ),
    );
  }

  // ─── Localization ───

  static String _localizedCategory(String category) {
    return switch (category) {
      'boiler_house' => 'Котельные',
      'saved_location' => 'Адреса',
      'account' => 'Лицевые счета',
      'incident' => 'Инциденты',
      'incident_comment' => 'Комментарии',
      'photo' => 'Фотографии',
      'management_company' => 'Управляющие компании',
      'report' => 'Отчёты',
      'pulse_search' => 'Поиск по базе Pulse',
      'pulse_analytics' => 'Панели и уведомления Pulse',
      'operation_log' => 'Журнал работы',
      'resident' => 'Жильцы',
      'resident_dossier' => 'Досье и документы жильцов',
      'announcement' => 'Объявления жильцам',
      'legal_case' => 'Судебно-претензионная работа',
      'receipt_reconcile' => 'Сверка по чекам и диагностика',
      'meter' => 'Приборы учёта (ИПУ / ОДПУ)',
      'heating_network' => 'Тепловые сети (ГИС-трассы)',
      'user' => 'Пользователи',
      'action_log' => 'Журнал действий',
      'analytics' => 'Аналитика',
      'data' => 'Данные',
      'sync' => 'Синхронизация',
      'scope' => 'Видимость',
      _ => category.replaceAll('_', ' '),
    };
  }

  static IconData _categoryIcon(String category) {
    return switch (category) {
      'boiler_house' => Icons.local_fire_department,
      'saved_location' => Icons.location_on,
      'account' => Icons.account_balance_wallet,
      'incident' => Icons.warning_amber,
      'incident_comment' => Icons.chat_bubble_outline,
      'photo' => Icons.photo_camera,
      'management_company' => Icons.business,
      'report' => Icons.description,
      'pulse_search' => Icons.search,
      'pulse_analytics' => Icons.dashboard_outlined,
      'operation_log' => Icons.list_alt,
      'resident' => Icons.groups_rounded,
      'resident_dossier' => Icons.badge_rounded,
      'announcement' => Icons.campaign_rounded,
      'legal_case' => Icons.gavel_rounded,
      'receipt_reconcile' => Icons.document_scanner_rounded,
      'meter' => Icons.speed_rounded,
      'heating_network' => Icons.route_rounded,
      'user' => Icons.people,
      'action_log' => Icons.history,
      'analytics' => Icons.bar_chart,
      'data' => Icons.swap_vert,
      'sync' => Icons.sync,
      'scope' => Icons.visibility,
      _ => Icons.settings,
    };
  }

  static String _localizedAction(String key) {
    final action = key.split('.').last;
    return switch (action) {
      'read' => 'Просмотр',
      'create' => 'Создание',
      'update' => 'Редактирование',
      'delete' => 'Удаление',
      'export' => 'Экспорт',
      'import' => 'Импорт',
      'approve' => 'Утверждение',
      'verify' => 'Проверка и подтверждение',
      'upload_decision' => 'Загрузка файла решения суда',
      'scan' => 'Сканирование и распознавание',
      'apply' => 'Применение корректировок',
      'undo' => 'Откат корректировок',
      'write' => 'Управление приборами учёта',
      'readings' => 'Ввод показаний',
      'gis_exchange' => 'Обмен с ГИС ЖКХ',
      'settings' => 'Настройки модуля',
      'assign' => 'Назначение',
      'manage_permissions' => 'Управление правами',
      'all_objects' => 'Все объекты',
      'all_incidents' => 'Все инциденты',
      'manage' => 'Управление',
      'contacts' => 'Контактные данные',
      'documents' => 'Документы',
      'messages' => 'Сообщения',
      'identity' => 'Сведения об удостоверении личности',
      'audit' => 'Журнал действий',
      'external_raw' => 'Передача исходного текста в Google',
      'save' => 'Сохранение запросов',
      'share' => 'Общие запросы',
      'dashboard' => 'Панель показателей',
      'schedule' => 'Запуск по расписанию',
      'alerts' => 'Условия уведомлений',
      _ => action.replaceAll('_', ' '),
    };
  }
}

// ─── Data models ───

class _RegistryItem {
  final String key, description, category;
  _RegistryItem({required this.key, required this.description, required this.category});
}

class _PermissionSection {
  final String category, title;
  final IconData icon;
  final List<_PermissionItem> items;
  _PermissionSection({required this.category, required this.title, required this.icon, required this.items});
}

class _PermissionItem {
  final String key, title, description;
  _PermissionItem({required this.key, required this.title, required this.description});
}

/// Живой журнал изменений прав доступа (`/permissions/audit`),
/// автоматически обновляется по WebSocket-событиям `user_permission`.
class _PermissionAuditSheet extends ConsumerStatefulWidget {
  final int userId;
  final String userName;
  final String Function(String key) localizeAction;

  const _PermissionAuditSheet({
    required this.userId,
    required this.userName,
    required this.localizeAction,
  });

  @override
  ConsumerState<_PermissionAuditSheet> createState() =>
      _PermissionAuditSheetState();
}

class _PermissionAuditSheetState extends ConsumerState<_PermissionAuditSheet>
    with RealtimeScreenMixin<_PermissionAuditSheet> {
  bool _onlyThisUser = true;
  int _request = 0;
  List<Map<String, dynamic>> _rows = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      {'user_permission'},
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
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
      final resp = await ref.read(dioProvider).get(
        '/permissions/audit',
        queryParameters: {
          if (_onlyThisUser) 'target_user_id': widget.userId,
          'limit': 100,
        },
      );
      if (!mounted || request != _request) return;
      setState(() {
        _rows = (resp.data as List? ?? []).cast<Map<String, dynamic>>();
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      if (!silent || _rows.isEmpty) {
        setState(() {
          _error = _serverError(e);
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.78,
      child: Column(
        children: [
          const IosSheetHeader(
            title: 'Журнал изменений прав',
            icon: Icons.history_rounded,
            iconColor: AppTheme.systemIndigo,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: IosSegmentedControl<bool>(
              segments: {
                true: widget.userName,
                false: 'Все пользователи',
              },
              selected: _onlyThisUser,
              onChanged: (v) {
                setState(() => _onlyThisUser = v);
                _load();
              },
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text('Ошибка: $_error'),
                        ),
                      )
                    : _rows.isEmpty
                        ? const Center(
                            child: Text(
                              'Изменений прав не найдено',
                              style: TextStyle(color: Colors.grey),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.all(12),
                            itemCount: _rows.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final e = _rows[i];
                              final key = e['permission_key']?.toString() ?? '';
                              final oldVal = e['old_value'] as bool?;
                              final newVal = e['new_value'] == true;
                              final admin = e['admin_username']?.toString() ??
                                  '#${e['admin_user_id']}';
                              final target =
                                  e['target_username']?.toString() ??
                                      '#${e['target_user_id']}';
                              final createdRaw =
                                  e['created_at']?.toString() ?? '';
                              final createdShort = createdRaw.length >= 16
                                  ? createdRaw
                                      .substring(0, 16)
                                      .replaceFirst('T', ' ')
                                  : createdRaw;
                              final transition =
                                  '${oldVal == null ? "—" : (oldVal ? "Вкл" : "Выкл")} → ${newVal ? "Вкл" : "Выкл"}';
                              final stateColor = newVal
                                  ? AppTheme.green(context)
                                  : AppTheme.red(context);
                              return ListTile(
                                dense: true,
                                leading: Icon(
                                  newVal
                                      ? Icons.check_circle_outline
                                      : Icons.block,
                                  color: stateColor,
                                  size: 20,
                                ),
                                title: Text(
                                  '${widget.localizeAction(key)} ($key)',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  '$admin → $target · $createdShort',
                                  style: const TextStyle(fontSize: 11),
                                ),
                                trailing: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: stateColor.withAlpha(25),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    transition,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: stateColor,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
          ),
        ],
      ),
    );
  }
}
