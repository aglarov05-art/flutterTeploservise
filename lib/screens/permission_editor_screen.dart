import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../services/user_service.dart';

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

class _PermissionEditorScreenState extends ConsumerState<PermissionEditorScreen> {
  bool _isLoading = true;
  bool _isSaving = false;
  String? _error;
  String? _roleName;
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

  bool get _hasChanges => _values.toString() != _originalValues.toString();

  @override
  void initState() {
    super.initState();
    _load();
  }

  // ─── Load ───

  Future<void> _load() async {
    setState(() { _isLoading = true; _error = null; });

    try {
      final dio = ref.read(dioProvider);

      // 1. Registry
      final registryResp = await dio.get('/permissions/registry');
      final registryItems = (registryResp.data['items'] as List? ?? [])
          .map((e) => _RegistryItem(
                key: e['key'] as String,
                description: e['description'] as String,
                category: e['category'] as String,
              ))
          .toList();

      // 2. User permissions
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

      setState(() {
        _sections = sections;
        _values = Map.from(rawPerms);
        _originalValues = Map.from(rawPerms);
        _roleName = roleName;
        _isAdmin = isAdmin;
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Не удалось загрузить: ${_serverError(e)}';
        _isLoading = false;
      });
    }
  }

  // ─── Save ───

  Future<void> _save() async {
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

      setState(() {
        _values = Map.from(newPerms);
        _originalValues = Map.from(newPerms);
        _isAdmin = resp.data['is_admin'] == true;
        _isSaving = false;
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Права обновлены'),
            backgroundColor: Colors.green,
          ),
        );
        Navigator.of(context).pop();
      }
    } catch (e) {
      setState(() => _isSaving = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('❌ Ошибка: ${_serverError(e)}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // ─── Reset ───

  Future<void> _resetToPreset() async {
    setState(() => _isSaving = true);
    try {
      final dio = ref.read(dioProvider);
      await dio.post('/permissions/${widget.userId}/reset');
      await _load();
    } catch (e) {
      setState(() => _isSaving = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка сброса: ${_serverError(e)}'), backgroundColor: Colors.red),
        );
      }
    }
  }

  // ─── Audit log (GET /permissions/audit) ───

  Future<void> _showAuditLog() async {
    bool onlyThisUser = true;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final future = ref.read(dioProvider).get(
            '/permissions/audit',
            queryParameters: {
              if (onlyThisUser) 'target_user_id': widget.userId,
              'limit': 100,
            },
          );
          return SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.78,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
                  child: Row(
                    children: [
                      const Icon(Icons.history, color: Colors.indigo),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Журнал изменений прав',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: SegmentedButton<bool>(
                    segments: [
                      ButtonSegment(value: true, label: Text(widget.userName, overflow: TextOverflow.ellipsis)),
                      const ButtonSegment(value: false, label: Text('Все пользователи')),
                    ],
                    selected: {onlyThisUser},
                    onSelectionChanged: (v) => setSheetState(() => onlyThisUser = v.first),
                  ),
                ),
                const Divider(height: 12),
                Expanded(
                  child: FutureBuilder<Response>(
                    future: future,
                    builder: (ctx, snap) {
                      if (snap.connectionState == ConnectionState.waiting) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snap.hasError) {
                        return Center(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text('Ошибка: ${_serverError(snap.error!)}'),
                          ),
                        );
                      }
                      final rows = (snap.data?.data as List? ?? []).cast<Map<String, dynamic>>();
                      if (rows.isEmpty) {
                        return const Center(
                          child: Text('Изменений прав не найдено', style: TextStyle(color: Colors.grey)),
                        );
                      }
                      return ListView.separated(
                        padding: const EdgeInsets.all(12),
                        itemCount: rows.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final e = rows[i];
                          final key = e['permission_key']?.toString() ?? '';
                          final oldVal = e['old_value'] as bool?;
                          final newVal = e['new_value'] == true;
                          final admin = e['admin_username']?.toString() ?? '#${e['admin_user_id']}';
                          final target = e['target_username']?.toString() ?? '#${e['target_user_id']}';
                          final createdRaw = e['created_at']?.toString() ?? '';
                          final createdShort = createdRaw.length >= 16
                              ? createdRaw.substring(0, 16).replaceFirst('T', ' ')
                              : createdRaw;
                          final transition = '${oldVal == null ? "—" : (oldVal ? "Вкл" : "Выкл")} → ${newVal ? "Вкл" : "Выкл"}';
                          return ListTile(
                            dense: true,
                            leading: Icon(
                              newVal ? Icons.check_circle_outline : Icons.block,
                              color: newVal ? Colors.green : Colors.red,
                              size: 20,
                            ),
                            title: Text(
                              '${_localizedAction(key)} ($key)',
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              '$admin → $target · $createdShort',
                              style: const TextStyle(fontSize: 11),
                            ),
                            trailing: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                              decoration: BoxDecoration(
                                color: (newVal ? Colors.green : Colors.red).withAlpha(25),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                transition,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: newVal ? Colors.green : Colors.red,
                                ),
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ─── Role presets (GET /permissions/presets) ───

  Future<void> _showPresetsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.7,
        child: FutureBuilder<Response>(
          future: ref.read(dioProvider).get('/permissions/presets'),
          builder: (ctx, snap) {
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
                  child: Row(
                    children: [
                      const Icon(Icons.layers_outlined, color: Colors.indigo),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Применить пресет роли',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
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
                                      backgroundColor: Colors.indigo.withAlpha(25),
                                      child: const Icon(Icons.shield_outlined, color: Colors.indigo, size: 20),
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
                                          backgroundColor: Colors.indigo,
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text('Права: ${widget.userName}'),
        actions: [
          IconButton(
            icon: const Icon(Icons.layers_outlined),
            tooltip: 'Пресеты ролей',
            onPressed: _isSaving ? null : _showPresetsSheet,
          ),
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: 'Журнал изменений прав',
            onPressed: _showAuditLog,
          ),
          if (_hasChanges)
            _isSaving
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : TextButton(
                    onPressed: _save,
                    child: const Text('Сохранить', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _buildError()
              : _buildContent(theme),
    );
  }

  Widget _buildError() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.warning_amber_rounded, size: 48, color: Colors.orange),
          const SizedBox(height: 16),
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          ElevatedButton(onPressed: _load, child: const Text('Повторить')),
        ],
      ),
    );
  }

  Widget _buildContent(ThemeData theme) {
    return ListView(
      children: [
        // Preset header
        if (_roleName != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  children: [
                    Icon(Icons.shield_outlined, color: theme.colorScheme.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Базовый пресет', style: theme.textTheme.labelSmall),
                          Text(_roleName!, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                    OutlinedButton(
                      onPressed: _isSaving ? null : _resetToPreset,
                      child: const Text('Сбросить', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ),
            ),
          ),

        // Матрица действует на всех, включая администратора. Предупреждаем
        // о единственном необратимом действии: снятие права управления
        // правами у самого себя или у последнего владельца сервер отклонит.
        if (_isAdmin || _isSelf)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.amber.withAlpha(30),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.withAlpha(90)),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.warning_amber_rounded, size: 18, color: Colors.amber.shade800),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _isSelf
                        ? 'Это ваши права. Ограничения подействуют и на вас. '
                          'Право «Управление матрицей прав» себе снять нельзя — '
                          'иначе вы потеряете доступ к этому экрану.'
                        : 'Роль «Администратор» больше не даёт обхода: '
                          'выключенные тумблеры ограничат и этого пользователя.',
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.35),
                  ),
                ),
              ]),
            ),
          ),

        // Permission sections
        for (final section in _sections) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
            child: Row(
              children: [
                Icon(section.icon, size: 18, color: theme.colorScheme.secondary),
                const SizedBox(width: 8),
                Text(
                  section.title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.secondary,
                  ),
                ),
              ],
            ),
          ),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(
              children: [
                for (int i = 0; i < section.items.length; i++) ...[
                  SwitchListTile(
                    title: Text(section.items[i].title, style: const TextStyle(fontSize: 14)),
                    subtitle: Text(section.items[i].description, style: const TextStyle(fontSize: 11)),
                    value: _values[section.items[i].key] ?? false,
                    activeThumbColor: Colors.green,
                    onChanged: (val) {
                      setState(() => _values[section.items[i].key] = val);
                    },
                  ),
                  if (i < section.items.length - 1)
                    const Divider(height: 1, indent: 16, endIndent: 16),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 32),
      ],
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
      'operation_log' => 'Журнал работы',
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
      'operation_log' => Icons.list_alt,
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
      'assign' => 'Назначение',
      'manage_permissions' => 'Управление правами',
      'all_objects' => 'Все объекты',
      'all_incidents' => 'Все инциденты',
      'manage' => 'Управление',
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
