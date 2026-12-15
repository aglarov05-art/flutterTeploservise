import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/network_errors.dart';
import '../utils/offline_write.dart';
import '../utils/realtime_list_patcher.dart';
import '../utils/realtime_screen_mixin.dart';
import '../services/snapshot_pagination.dart';
import '../widgets/controlled_dialog.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_billing_form.dart';
import '../widgets/live_conflict_guard.dart';

/// Справочник дополнительных услуг организации: автостоянка,
/// видеонаблюдение, интернет, консьерж.
class ExtraServicesScreen extends ConsumerStatefulWidget {
  const ExtraServicesScreen({super.key});

  @override
  ConsumerState<ExtraServicesScreen> createState() =>
      _ExtraServicesScreenState();
}

class _ExtraServicesScreenState extends ConsumerState<ExtraServicesScreen>
    with RealtimeScreenMixin<ExtraServicesScreen> {
  List<Map<String, dynamic>> _services = [];
  List<Map<String, dynamic>> _portalCatalog = [];
  bool _isLoading = true;
  String? _error;

  static const Map<String, String> unitLabels = {
    'per_sqm': 'за м²',
    'per_person': 'за чел.',
    'fixed': 'фикс.',
  };

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      const {'extra_service', 'account_extra_service', 'extra_service_subscriber', 'tariff'},
      readsFromServer: true,
      onEvents: (events) {
        final onlyExtra = events.isNotEmpty &&
            events.every((e) => e.entityType == 'extra_service' && !e.isBulkReload);
        if (onlyExtra) {
          var current = _services;
          var ok = true;
          for (final ev in events) {
            final patched = RealtimeListPatcher.applyMaps(current, ev);
            if (patched == null) {
              ok = false;
              break;
            }
            current = patched;
          }
          if (ok && !_isLoading) {
            ++_loadVersion;
            setState(() => _services = current);
            return;
          }
        }
        _load(silent: true);
      },
    );
  }

  int _loadVersion = 0;
  Future<void> _load({bool silent = false}) async {
    final version = ++_loadVersion;
    if (!mounted || version != _loadVersion) return;
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final services = await dio.get('/extra-services/');
      if (!mounted || version != _loadVersion) return;
      final items = (services.data['items'] as List?) ?? [];
      List catalog = _portalCatalog;
      try {
        final portal = await dio.get('/extra-services/portal-catalog');
        catalog = (portal.data['items'] as List?) ?? [];
      } catch (error) {
        // Справочник портала нужен для выбора кода, просмотр услуг доступен отдельно.
        if (!isNetworkError(error)) rethrow;
      }
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _services = items.cast<Map<String, dynamic>>();
        _portalCatalog = catalog.cast<Map<String, dynamic>>();
        _isLoading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || version != _loadVersion) return;
      if (silent && _services.isNotEmpty) return;
      setState(() {
        _error = ErrorMessageMapper.map(e);
        _isLoading = false;
      });
    }
  }

  void _toast(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? AppTheme.red(context) : AppTheme.green(context),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Дополнительные услуги'),
        actions: [
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _load,
          ),
          const SizedBox(width: 12),
        ],
      ),
      floatingActionButton: _services.isEmpty ? null : FloatingActionButton.extended(
        onPressed: () => _editService(null),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Услуга'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: AppTheme.red(context),
                  title: 'Не удалось загрузить услуги',
                  subtitle: _error!,
                  action: FilledButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Повторить'),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: Center(
                    child: IosAdaptiveBody(
                      child: _services.isEmpty
                          ? ListView(
                              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                              children: [
                                _buildHint(context),
                                const SizedBox(height: 16),
                                IosEmptyState(
                                  icon: Icons.local_parking_rounded,
                                  iconColor: AppTheme.accent(context),
                                  title: 'Услуг пока нет',
                                  subtitle:
                                      'Заведите дополнительную услугу, подключите её лицевым счетам и задайте тариф',
                                  action: FilledButton.icon(
                                    onPressed: () => _editService(null),
                                    icon: const Icon(Icons.add_rounded, size: 18),
                                    label: const Text('Добавить услугу'),
                                  ),
                                ),
                              ],
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.fromLTRB(16, 12, 16, 88),
                              itemCount: _services.length + 1,
                              separatorBuilder: (_, _) => const SizedBox(height: 10),
                              itemBuilder: (ctx, i) {
                                if (i == 0) return _buildHint(ctx);
                                return _buildServiceCard(ctx, _services[i - 1]);
                              },
                            ),
                    ),
                  ),
                ),
    );
  }

  Widget _buildHint(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    return IosGlassCard(
      tintColor: accent,
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(
            icon: Icons.info_outline_rounded,
            color: accent,
            size: 32,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Порядок: завести услугу → подключить лицевым счетам → задать '
              'тариф на экране «Тарифы» → начислить за период. '
              'Касса примет по ней оплату, а выгрузка платёжных документов '
              'в ГИС ЖКХ добавит её отдельной строкой.',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: cs.onSurface.withAlpha(205),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildServiceCard(BuildContext context, Map<String, dynamic> service) {
    final cs = Theme.of(context).colorScheme;
    final isActive = service['is_active'] == true;
    final rate = (service['tariff_rate'] as num?)?.toDouble();
    final unit = unitLabels[service['unit']] ?? service['unit'];
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);

    return IosGlassCard(
      onTap: () => _showSubscribers(service),
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(
            icon: isActive ? Icons.add_business_rounded : Icons.visibility_off_rounded,
            color: isActive ? accent : Colors.blueGrey,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  service['name'] ?? service['code'],
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                    color: cs.onSurface,
                    decoration: isActive ? null : TextDecoration.lineThrough,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'ГИС ЖКХ: ${service['gis_service_name']} (${service['gis_service_kind']})',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: cs.onSurface.withAlpha(145),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    IosStatusPill(
                      label: 'Код: ${service['code']}',
                      color: AppTheme.systemIndigo,
                    ),
                    IosStatusPill(
                      label: rate != null
                          ? '${rate.toStringAsFixed(2)} ₽ $unit'
                          : 'Тариф не задан',
                      color: rate != null ? green : orange,
                    ),
                  ],
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_horiz_rounded, color: cs.onSurface.withAlpha(150)),
            onSelected: (value) {
              switch (value) {
                case 'subscribers':
                  _showSubscribers(service);
                case 'edit':
                  _editService(service);
                case 'delete':
                  _deleteService(service);
              }
            },
            itemBuilder: (menuCtx) => [
              const PopupMenuItem(value: 'subscribers', child: Text('Кому подключена')),
              const PopupMenuItem(value: 'edit', child: Text('Изменить')),
              PopupMenuItem(
                value: 'delete',
                child: Text('Удалить', style: TextStyle(color: AppTheme.red(menuCtx))),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ─────────────────────── создание и правка ───────────────────────

  Future<void> _editService(Map<String, dynamic>? existing) async {
    final isNew = existing == null;
    final codeCtrl = TextEditingController(text: existing?['code'] ?? '');
    final nameCtrl = TextEditingController(text: existing?['name'] ?? '');
    final noteCtrl = TextEditingController(text: existing?['note'] ?? '');
    String? portalName = existing?['gis_service_name'];
    String unit = existing?['unit'] ?? 'fixed';
    bool isActive = existing?['is_active'] ?? true;
    String? saveError;

    final saved = await showControlledDialog<bool>(
      controllers: [codeCtrl, nameCtrl, noteCtrl],
      context: context,
      builder: (ctx) => LiveBillingForm(
        entity: 'extra_service',
        path: 'extra-services',
        record: existing,
        fields: {'name': nameCtrl, 'note': noteCtrl},
        selection: () => {'gis_service_name': portalName, 'unit': unit, 'is_active': isActive},
        applySelection: (values) {
          if (values['gis_service_name'] != null) portalName = values['gis_service_name'];
          if (values['unit'] != null) unit = values['unit'];
          if (values['is_active'] != null) isActive = values['is_active'];
        },
        builder: (ctx, setDialogState, guard) => AlertDialog(
          title: Text(isNew ? 'Новая услуга' : 'Изменить услугу'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (guard.hasWarning) LiveConflictBanner(controller: guard),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Название для оператора',
                      hintText: 'Автостоянка у 2-го подъезда',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: portalName,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Наименование в ГИС ЖКХ',
                      isDense: true,
                      helperText: 'Из справочника «Услуги исполнителя» — '
                          'портал сверяет его посимвольно',
                      helperMaxLines: 2,
                    ),
                    items: _portalCatalog
                        .map((item) => DropdownMenuItem(
                              value: item['name'] as String,
                              child: Text(
                                '${item['name']}  ·  ${item['kind']}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    onChanged: (v) => setDialogState(() => portalName = v),
                  ),
                  const SizedBox(height: 12),
                  if (isNew)
                    TextField(
                      controller: codeCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Код',
                        hintText: 'parking',
                        isDense: true,
                        helperText: 'Латиница, цифры, подчёркивание. '
                            'Потом не меняется',
                        helperMaxLines: 2,
                      ),
                    )
                  else
                    InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Код',
                        isDense: true,
                      ),
                      child: Text(existing['code']),
                    ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: unit,
                    decoration: const InputDecoration(
                      labelText: 'Как считается начисление',
                      isDense: true,
                    ),
                    items: unitLabels.entries
                        .map((e) => DropdownMenuItem(
                              value: e.key,
                              child: Text(switch (e.key) {
                                'per_sqm' => 'Ставка за м² площади',
                                'per_person' => 'Ставка за проживающего',
                                _ => 'Фиксированная сумма',
                              }),
                            ))
                        .toList(),
                    onChanged: (v) => setDialogState(() => unit = v!),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Примечание',
                      isDense: true,
                    ),
                  ),
                  if (!isNew) ...[
                    const SizedBox(height: 6),
                    SwitchListTile.adaptive(
                      value: isActive,
                      onChanged: (v) => setDialogState(() => isActive = v),
                      title: const Text('Начислять по услуге'),
                      subtitle: const Text(
                        'Выключите, чтобы прекратить новые начисления. '
                        'Долг по прошлым периодам останется',
                        style: TextStyle(fontSize: 12),
                      ),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            if (saveError != null)
              Text(saveError!, style: TextStyle(color: AppTheme.red(ctx))),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: !guard.canSave || guard.hasConflict ? null : () async {
                if (nameCtrl.text.trim().isEmpty || portalName == null) {
                  setDialogState(() {
                    saveError = 'Заполните название и наименование в ГИС ЖКХ';
                  });
                  return;
                }
                final kind = _portalCatalog.firstWhere(
                  (item) => item['name'] == portalName,
                  orElse: () => {'kind': 'Дополнительная'},
                )['kind'];
                final body = {
                  'name': nameCtrl.text.trim(),
                  'gis_service_name': portalName,
                  'gis_service_kind': kind,
                  'unit': unit,
                  'note': noteCtrl.text.trim().isEmpty
                      ? null
                      : noteCtrl.text.trim(),
                  if (isNew) 'code': codeCtrl.text.trim().toLowerCase(),
                  if (!isNew) 'is_active': isActive,
                };
                try {
                  final dio = ref.read(dioProvider);
                  if (isNew) {
                    await dio.post('/extra-services/', data: body);
                  } else {
                    await dio.put(
                      '/extra-services/${existing['id']}',
                      data: body,
                      options: offlineWriteOptions(
                        ifUnmodifiedSince: guard.baseVersion,
                      ),
                    );
                  }
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  if (ctx.mounted && guard.handleHttpConflict(e)) return;
                  if (ctx.mounted) {
                    setDialogState(() => saveError = ErrorMessageMapper.map(e));
                  }
                }
              },
              child: Text(isNew ? 'Создать' : 'Сохранить'),
            ),
          ],
        ),
      ),
    );

    if (mounted && saved == true) {
      _toast(isNew ? 'Услуга создана' : 'Сохранено');
      await _load();
    }
  }

  Future<void> _deleteService(Map<String, dynamic> service) async {
    final confirmed = await showIosConfirmDialog(
      context,
      title: 'Удалить «${service['name']}»?',
      message: 'Подписки лицевых счетов тоже будут удалены. Если по услуге уже '
          'есть начисления, удалить её нельзя — только отключить.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmed) return;
    try {
      await ref.read(dioProvider).delete('/extra-services/${service['id']}');
      _toast('Услуга удалена');
      await _load();
    } catch (e) {
      _toast(ErrorMessageMapper.map(e), error: true);
    }
  }

  // ─────────────────────────── подписки ───────────────────────────

  Future<void> _showSubscribers(Map<String, dynamic> service) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _SubscribersSheet(service: service),
    );
    await _load();
  }
}

/// Кому услуга подключена: список лицевых счетов, подключение дому или
/// отдельным счетам, отключение.
class _SubscribersSheet extends ConsumerStatefulWidget {
  const _SubscribersSheet({required this.service});

  final Map<String, dynamic> service;

  @override
  ConsumerState<_SubscribersSheet> createState() => _SubscribersSheetState();
}

class _SubscribersSheetState extends ConsumerState<_SubscribersSheet>
    with RealtimeScreenMixin<_SubscribersSheet> {
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      const {'extra_service', 'account_extra_service', 'tariff'},
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
    );
  }

  Future<void> _load({bool silent = false}) async {
    if (!mounted) return;
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final resp = await ref
          .read(dioProvider)
          .get('/extra-services/${widget.service['id']}/subscribers');
      if (!mounted) return;
      setState(() {
        _items = ((resp.data['items'] as List?) ?? [])
            .cast<Map<String, dynamic>>();
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorMessageMapper.map(e);
        _isLoading = false;
      });
    }
  }

  void _toast(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? AppTheme.red(context) : AppTheme.green(context),
    ));
  }

  String _houseLabel(Map<String, dynamic> house) {
    final parts = {
      house['name'],
      house['address'],
    }.whereType<String>().where((part) => part.trim().isNotEmpty);
    return parts.isEmpty ? 'Дом №${house['id']}' : parts.join(' · ');
  }

  Future<bool> _confirmChange({
    required String title,
    required String description,
    required String action,
    bool destructive = false,
  }) async {
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            scrollable: true,
            title: Text(title),
            content: Text('Услуга «${widget.service['name']}»\n\n$description'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                style: destructive
                    ? FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx))
                    : null,
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _addByHouse() async {
    final dio = ref.read(dioProvider);
    List<Map<String, dynamic>> houses;
    try {
      houses = await readDirectoryRows(
        dio,
        '/locations/',
        isCurrent: () => mounted,
      );
    } catch (e) {
      _toast(ErrorMessageMapper.map(e), error: true);
      return;
    }
    if (!mounted) return;

    final searchCtrl = TextEditingController();
    var filtered = houses;
    final picked = await showControlledDialog<Map<String, dynamic>>(
      controllers: [searchCtrl],
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('Выберите дом'),
            content: SizedBox(
              width: 420,
              height: 420,
              child: Column(
                children: [
                  IosSearchBar(
                    controller: searchCtrl,
                    hintText: 'Поиск дома...',
                    onChanged: (value) => setDialogState(() {
                      final query = value.toLowerCase();
                      filtered = houses
                          .where(
                            (h) => _houseLabel(
                              h,
                            ).toLowerCase().contains(query.trim()),
                          )
                          .toList();
                    }),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: filtered.isEmpty
                        ? const Center(child: Text('Ничего не найдено'))
                        : ListView.builder(
                            itemCount: filtered.length,
                            itemBuilder: (_, i) => ListTile(
                              dense: true,
                              leading: IosSquircleIcon(
                                icon: Icons.apartment_rounded,
                                color: AppTheme.accent(ctx),
                                size: 28,
                              ),
                              title: Text(_houseLabel(filtered[i])),
                              onTap: () => Navigator.pop(ctx, filtered[i]),
                            ),
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена'),
              ),
            ],
          ),
        );
      },
    );
    if (!mounted || picked == null) return;
    final count = picked['accounts_count'];
    if (count == 0) {
      _toast('В выбранном доме нет лицевых счетов', error: true);
      return;
    }
    final confirmed = await _confirmChange(
      title: 'Подключить всему дому?',
      description:
          '${_houseLabel(picked)}\n'
          'Всего лицевых счетов в доме — ${count ?? 'неизвестно'}\n\n'
          'Отключённые подписки снова станут активными. Действующие подписки сохранятся.',
      action: 'Подключить',
    );
    if (!mounted || !confirmed) return;

    try {
      final resp = await dio.post(
        '/extra-services/${widget.service['id']}/subscribers',
        data: {'location_id': picked['id']},
      );
      final added = resp.data['added'] ?? 0;
      final back = resp.data['reactivated'] ?? 0;
      _toast('Подключено счетов: $added'
          '${back > 0 ? ', возвращено: $back' : ''}');
      await _load();
    } catch (e) {
      _toast(ErrorMessageMapper.map(e), error: true);
    }
  }

  Future<void> _addByAccountNumber() async {
    final ctrl = TextEditingController();
    final number = await showControlledDialog<String>(
      controllers: [ctrl],
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Подключить лицевому счёту'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Номер лицевого счёта',
            isDense: true,
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Найти и подключить'),
          ),
        ],
      ),
    );
    if (!mounted || number == null || number.isEmpty) return;

    final dio = ref.read(dioProvider);
    try {
      final resp = await dio.get('/accounts', queryParameters: {
        'search': number,
        'limit': 20,
      });
      final found = (resp.data is List ? resp.data as List : const [])
          .cast<Map<String, dynamic>>()
          .where((a) => '${a['account_number']}' == number)
          .toList();
      if (found.isEmpty) {
        _toast('Лицевой счёт $number не найден', error: true);
        return;
      }
      final add = await dio.post(
        '/extra-services/${widget.service['id']}/subscribers',
        data: {'account_ids': found.map((a) => a['id']).toList()},
      );
      final added = add.data['added'] ?? 0;
      final back = add.data['reactivated'] ?? 0;
      _toast(added > 0 || back > 0
          ? 'Услуга подключена счёту $number'
          : 'Счёту $number услуга уже подключена');
      await _load();
    } catch (e) {
      _toast(ErrorMessageMapper.map(e), error: true);
    }
  }

  Future<void> _disconnect(Map<String, dynamic> item) async {
    final confirmed = await _confirmChange(
      title: 'Отключить услугу?',
      description:
          'ЛС ${item['account_number']}\n${item['fio'] ?? ''}\n${item['address'] ?? ''}',
      action: 'Отключить',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    try {
      await ref
          .read(dioProvider)
          .delete(
            '/extra-services/${widget.service['id']}'
            '/subscribers/${item['account_id']}',
          );
      _toast('Отключено: ЛС ${item['account_number']}');
      await _load();
    } catch (e) {
      _toast(ErrorMessageMapper.map(e), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final active = _items.where((i) => i['is_active'] == true).length;

    return Container(
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IosSheetHeader(
              title: widget.service['name'] ?? 'Подписчики',
              subtitle: 'Подключена счетам: $active из ${_items.length}',
              icon: Icons.people_alt_rounded,
              iconColor: AppTheme.accent(context),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _addByAccountNumber,
                      icon: const Icon(Icons.person_add_alt_rounded, size: 18),
                      label: const Text('По номеру ЛС'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _addByHouse,
                      icon: const Icon(Icons.apartment_rounded, size: 18),
                      label: const Text('Всему дому'),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                    ? SingleChildScrollView(
                        child: IosEmptyState(
                          icon: Icons.error_outline_rounded,
                          iconColor: AppTheme.red(context),
                          title: 'Ошибка',
                          subtitle: _error!,
                        ),
                      )
                    : _items.isEmpty
                    ? SingleChildScrollView(
                        child: IosEmptyState(
                          icon: Icons.person_off_outlined,
                          iconColor: AppTheme.accent(context),
                          title: 'Никому не подключена',
                          subtitle:
                              'Подключите услугу по номеру ЛС или сразу всему дому',
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        itemCount: _items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (_, i) {
                          final item = _items[i];
                          final isActive = item['is_active'] == true;
                          return IosGlassCard(
                            padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                            child: Row(
                              children: [
                                Icon(
                                  isActive
                                      ? Icons.check_circle_rounded
                                      : Icons.pause_circle_outline_rounded,
                                  color: isActive
                                      ? AppTheme.green(context)
                                      : cs.onSurface.withAlpha(90),
                                  size: 20,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'ЛС ${item['account_number']} · ${item['fio'] ?? '—'}',
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: cs.onSurface,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if ((item['address'] ?? '')
                                          .toString()
                                          .isNotEmpty)
                                        Text(
                                          item['address'] ?? '',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: cs.onSurface.withAlpha(135),
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                    ],
                                  ),
                                ),
                                if (isActive)
                                  IosCircleIconButton(
                                    icon: Icons.link_off_rounded,
                                    size: 32,
                                    iconSize: 18,
                                    iconColor: AppTheme.red(context),
                                    tooltip: 'Отключить',
                                    onPressed: () => _disconnect(item),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
