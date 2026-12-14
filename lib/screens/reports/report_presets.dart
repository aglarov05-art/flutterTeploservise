import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../services/base_api_service.dart';
import '../../services/permission_service.dart';
import '../../utils/realtime_screen_mixin.dart';

const _endpoint = '/payment-documents/reports/presets';
final _savedPresets = FutureProvider.autoDispose<List<Map<String, dynamic>>>((
  ref,
) async {
  final response = await ref.watch(dioProvider).get(_endpoint);
  return (response.data as List).cast<Map<String, dynamic>>();
}, retry: (_, _) => null);

class ReportPresetBar extends ConsumerStatefulWidget {
  final Map<String, dynamic> config;
  final ValueChanged<Map<String, dynamic>> onApply;
  final bool canSave;

  const ReportPresetBar({
    super.key,
    required this.config,
    required this.onApply,
    required this.canSave,
  });

  @override
  ConsumerState<ReportPresetBar> createState() => _ReportPresetBarState();
}

class _ReportPresetBarState extends ConsumerState<ReportPresetBar>
    with RealtimeScreenMixin<ReportPresetBar>, WidgetsBindingObserver {
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    subscribeRealtime(const {
      'custom_report_preset',
    }, readsFromServer: true, onEvents: (_) => _reload());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _reload();
  }

  void _reload() => ref.invalidate(_savedPresets);

  Future<void> _mutate(Future<void> Function(Dio) run) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await run(ref.read(dioProvider));
      if (mounted) _reload();
    } catch (error) {
      if (!mounted) return;
      final data = error is DioException ? error.response?.data : null;
      final detail = data is Map ? data['detail'] : null;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            detail is String
                ? detail
                : 'Не удалось изменить шаблон. Проверьте соединение и права доступа.',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _edit([Map<String, dynamic>? preset]) async {
    final isAdmin = ref.read(permissionStateProvider).isAdmin;
    var name = preset?['name']?.toString() ?? '';
    var shared = preset?['is_shared'] == true;
    var replace = preset == null;
    final config = widget.config;
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(preset == null ? 'Сохранить шаблон' : 'Изменить шаблон'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  initialValue: name,
                  maxLength: 120,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Название шаблона',
                  ),
                  onChanged: (value) => update(() => name = value),
                ),
                if (isAdmin)
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Общий для организации'),
                    value: shared,
                    onChanged: (value) => update(() => shared = value),
                  ),
                if (preset != null && widget.canSave)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Заменить настройки текущими'),
                    subtitle: const Text('Период, секции и фильтры'),
                    value: replace,
                    onChanged: (value) => update(() => replace = value == true),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: name.trim().isEmpty
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (save != true || !mounted) return;
    final payload = {
      'name': name.trim(),
      if (preset == null || shared != (preset['is_shared'] == true))
        'is_shared': shared,
      if (preset == null) 'icon': 'bookmark',
      if (preset != null) 'keep_config': !replace,
      if (replace) 'config_json': config,
    };
    await _mutate((dio) async {
      if (preset == null) {
        await dio.post(_endpoint, data: payload);
      } else {
        await dio.put('$_endpoint/${preset['id']}', data: payload);
      }
    });
  }

  Future<void> _delete(Map<String, dynamic> preset) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Удалить «${preset['name']}»?'),
        content: preset['is_shared'] == true
            ? const Text('Шаблон исчезнет у всех сотрудников организации.')
            : null,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    await _mutate((dio) async {
      await dio.delete('$_endpoint/${preset['id']}');
    });
  }

  @override
  Widget build(BuildContext context) {
    final presets = ref.watch(_savedPresets);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: TextButton.icon(
                icon: const Icon(Icons.bookmark_add_outlined),
                label: const Text('Сохранить шаблон'),
                onPressed: !_saving && widget.canSave ? () => _edit() : null,
              ),
            ),
            if (_saving || presets.isLoading)
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            IconButton(
              tooltip: 'Обновить шаблоны',
              onPressed: _reload,
              icon: const Icon(Icons.sync, size: 19),
            ),
          ],
        ),
        if (presets.hasError)
          const Text(
            'Шаблоны недоступны. Попробуйте обновить список.',
            style: TextStyle(fontSize: 12),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final item
                  in presets.value ?? const <Map<String, dynamic>>[]) ...[
                ActionChip(
                  avatar: Icon(
                    item['is_shared'] == true
                        ? Icons.groups
                        : Icons.bookmark_outline,
                    size: 17,
                  ),
                  label: Text(item['name'].toString()),
                  tooltip: item['is_shared'] == true
                      ? 'Шаблон организации'
                      : 'Личный шаблон',
                  onPressed: () => widget.onApply(
                    Map<String, dynamic>.from(item['config_json'] as Map),
                  ),
                ),
                if (item['can_edit'] == true)
                  PopupMenuButton<String>(
                    tooltip: 'Настроить шаблон',
                    enabled: !_saving,
                    onSelected: (value) =>
                        value == 'edit' ? _edit(item) : _delete(item),
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'edit',
                        child: Text('Переименовать или изменить'),
                      ),
                      PopupMenuItem(value: 'delete', child: Text('Удалить')),
                    ],
                  ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
      ],
    );
  }
}
