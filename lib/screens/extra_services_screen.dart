import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';

/// Справочник дополнительных услуг организации: автостоянка,
/// видеонаблюдение, интернет, консьерж.
///
/// Услуга заводится один раз, затем подключается конкретным лицевым
/// счетам («кому начислять») и получает тариф на экране «Тарифы»
/// («сколько стоит»). Подписка нужна потому, что автостоянка есть у
/// части квартир дома — тариф дома начислил бы её всем.
///
/// Наименование для ГИС ЖКХ выбирается из справочника шаблона
/// платёжных документов: портал сверяет его посимвольно и своё
/// название организации не распознаёт — строка отклоняется вместе со
/// всем платёжным документом.
class ExtraServicesScreen extends ConsumerStatefulWidget {
  const ExtraServicesScreen({super.key});

  @override
  ConsumerState<ExtraServicesScreen> createState() =>
      _ExtraServicesScreenState();
}

class _ExtraServicesScreenState extends ConsumerState<ExtraServicesScreen> {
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
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final dio = ref.read(dioProvider);
      final results = await Future.wait([
        dio.get('/extra-services/'),
        dio.get('/extra-services/portal-catalog'),
      ]);
      final items = (results[0].data['items'] as List?) ?? [];
      final catalog = (results[1].data['items'] as List?) ?? [];
      setState(() {
        _services = items.cast<Map<String, dynamic>>();
        _portalCatalog = catalog.cast<Map<String, dynamic>>();
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = '$e';
        _isLoading = false;
      });
    }
  }

  void _toast(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
    ));
  }

  String _errorText(Object e) {
    final text = '$e';
    // Бэкенд объясняет отказ человеческим языком (занятый код, чужое
    // наименование, услуга с начислениями) — показываем это, а не
    // «DioException».
    final match = RegExp(r'"(?:detail|message)":"([^"]+)"').firstMatch(text);
    return match != null ? match.group(1)! : text;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Дополнительные услуги'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Обновить',
            onPressed: _load,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editService(null),
        icon: const Icon(Icons.add),
        label: const Text('Услуга'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _buildError(theme)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: _services.isEmpty
                      ? _buildEmpty(theme)
                      : ListView.separated(
                          padding: const EdgeInsets.all(12),
                          itemCount: _services.length + 1,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (ctx, i) {
                            if (i == 0) return _buildHint(theme);
                            return _buildServiceCard(theme, _services[i - 1]);
                          },
                        ),
                ),
    );
  }

  Widget _buildError(ThemeData theme) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 48, color: Colors.red),
              const SizedBox(height: 12),
              Text(_errorText(_error!), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('Повторить')),
            ],
          ),
        ),
      );

  Widget _buildEmpty(ThemeData theme) => ListView(
        padding: const EdgeInsets.all(24),
        children: [
          _buildHint(theme),
          const SizedBox(height: 24),
          Icon(Icons.local_parking, size: 64, color: theme.disabledColor),
          const SizedBox(height: 12),
          Center(
            child: Text(
              'Услуг пока нет',
              style: theme.textTheme.titleMedium,
            ),
          ),
        ],
      );

  Widget _buildHint(ThemeData theme) => Card(
        color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.4),
        child: const Padding(
          padding: EdgeInsets.all(12),
          child: Text(
            'Порядок: завести услугу → подключить лицевым счетам → задать '
            'тариф на экране «Тарифы» → начислить за период. '
            'Касса примет по ней оплату, а выгрузка платёжных документов '
            'в ГИС ЖКХ добавит её отдельной строкой.',
            style: TextStyle(fontSize: 12.5, height: 1.35),
          ),
        ),
      );

  Widget _buildServiceCard(ThemeData theme, Map<String, dynamic> service) {
    final isActive = service['is_active'] == true;
    final rate = (service['tariff_rate'] as num?)?.toDouble();
    final unit = unitLabels[service['unit']] ?? service['unit'];
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: isActive
              ? theme.colorScheme.primaryContainer
              : theme.disabledColor.withValues(alpha: 0.2),
          child: Icon(
            isActive ? Icons.add_business : Icons.visibility_off,
            size: 20,
          ),
        ),
        title: Text(
          service['name'] ?? service['code'],
          style: TextStyle(
            fontWeight: FontWeight.w600,
            decoration: isActive ? null : TextDecoration.lineThrough,
          ),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 2),
            Text('В ГИС ЖКХ: ${service['gis_service_name']} '
                '(${service['gis_service_kind']})'),
            Text(
              rate != null
                  ? 'Код: ${service['code']} · тариф ${rate.toStringAsFixed(2)} ₽ $unit'
                  : 'Код: ${service['code']} · тариф не задан',
              style: TextStyle(
                color: rate != null ? null : Colors.orange.shade800,
              ),
            ),
          ],
        ),
        isThreeLine: true,
        trailing: PopupMenuButton<String>(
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
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'subscribers', child: Text('Кому подключена')),
            PopupMenuItem(value: 'edit', child: Text('Изменить')),
            PopupMenuItem(value: 'delete', child: Text('Удалить')),
          ],
        ),
        onTap: () => _showSubscribers(service),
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

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(isNew ? 'Новая услуга' : 'Изменить услугу'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Название для оператора',
                      hintText: 'Автостоянка у 2-го подъезда',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: portalName,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Наименование в ГИС ЖКХ',
                      border: OutlineInputBorder(),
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
                        border: OutlineInputBorder(),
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
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      child: Text(existing['code']),
                    ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: unit,
                    decoration: const InputDecoration(
                      labelText: 'Как считается начисление',
                      border: OutlineInputBorder(),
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
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  if (!isNew) ...[
                    const SizedBox(height: 4),
                    SwitchListTile(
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
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isEmpty || portalName == null) {
                  _toast('Заполните название и наименование в ГИС ЖКХ',
                      error: true);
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
                    );
                  }
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  _toast(_errorText(e), error: true);
                }
              },
              child: Text(isNew ? 'Создать' : 'Сохранить'),
            ),
          ],
        ),
      ),
    );

    if (saved == true) {
      _toast(isNew ? 'Услуга создана' : 'Сохранено');
      await _load();
    }
  }

  Future<void> _deleteService(Map<String, dynamic> service) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Удалить «${service['name']}»?'),
        content: const Text(
          'Подписки лицевых счетов тоже будут удалены. Если по услуге уже '
          'есть начисления, удалить её нельзя — только отключить.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(dioProvider).delete('/extra-services/${service['id']}');
      _toast('Услуга удалена');
      await _load();
    } catch (e) {
      _toast(_errorText(e), error: true);
    }
  }

  // ─────────────────────────── подписки ───────────────────────────

  Future<void> _showSubscribers(Map<String, dynamic> service) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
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

class _SubscribersSheetState extends ConsumerState<_SubscribersSheet> {
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final resp = await ref
          .read(dioProvider)
          .get('/extra-services/${widget.service['id']}/subscribers');
      setState(() {
        _items = ((resp.data['items'] as List?) ?? [])
            .cast<Map<String, dynamic>>();
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = '$e';
        _isLoading = false;
      });
    }
  }

  void _toast(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
    ));
  }

  Future<void> _addByHouse() async {
    final dio = ref.read(dioProvider);
    List<Map<String, dynamic>> houses;
    try {
      final resp = await dio.get('/locations/', queryParameters: {
        'limit': 1000,
        'assigned_only': true,
      });
      houses = (resp.data as List).cast<Map<String, dynamic>>();
    } catch (e) {
      _toast('Дома не загрузились: $e', error: true);
      return;
    }
    if (!mounted) return;

    final picked = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) {
        final searchCtrl = TextEditingController();
        var filtered = houses;
        return StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('Подключить всем счетам дома'),
            content: SizedBox(
              width: 420,
              height: 420,
              child: Column(
                children: [
                  TextField(
                    controller: searchCtrl,
                    decoration: const InputDecoration(
                      hintText: 'Поиск дома',
                      prefixIcon: Icon(Icons.search),
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) => setDialogState(() {
                      final query = value.toLowerCase();
                      filtered = houses
                          .where((h) => (h['name'] ?? '')
                              .toString()
                              .toLowerCase()
                              .contains(query))
                          .toList();
                    }),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (_, i) => ListTile(
                        dense: true,
                        title: Text(filtered[i]['name'] ?? '—'),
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
    if (picked == null) return;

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
      _toast('$e', error: true);
    }
  }

  Future<void> _addByAccountNumber() async {
    final ctrl = TextEditingController();
    final number = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Подключить лицевому счёту'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Номер лицевого счёта',
            border: OutlineInputBorder(),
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
    if (number == null || number.isEmpty) return;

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
      _toast('$e', error: true);
    }
  }

  Future<void> _disconnect(Map<String, dynamic> item) async {
    try {
      await ref.read(dioProvider).delete(
            '/extra-services/${widget.service['id']}'
            '/subscribers/${item['account_id']}',
          );
      _toast('Отключено: ЛС ${item['account_number']}');
      await _load();
    } catch (e) {
      _toast('$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = _items.where((i) => i['is_active'] == true).length;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.service['name'] ?? '',
              style: theme.textTheme.titleLarge,
            ),
            Text(
              'Подключена счетам: $active из ${_items.length}',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _addByAccountNumber,
                    icon: const Icon(Icons.person_add_alt, size: 18),
                    label: const Text('По номеру ЛС'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _addByHouse,
                    icon: const Icon(Icons.apartment, size: 18),
                    label: const Text('Всему дому'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 360,
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(child: Text(_error!))
                      : _items.isEmpty
                          ? Center(
                              child: Text(
                                'Пока никому не подключена',
                                style: theme.textTheme.bodyMedium,
                              ),
                            )
                          : ListView.builder(
                              itemCount: _items.length,
                              itemBuilder: (_, i) {
                                final item = _items[i];
                                final isActive = item['is_active'] == true;
                                return ListTile(
                                  dense: true,
                                  leading: Icon(
                                    isActive
                                        ? Icons.check_circle
                                        : Icons.pause_circle_outline,
                                    color: isActive
                                        ? Colors.green
                                        : theme.disabledColor,
                                    size: 20,
                                  ),
                                  title: Text('ЛС ${item['account_number']}'
                                      ' · ${item['fio'] ?? '—'}'),
                                  subtitle: Text(
                                    item['address'] ?? '',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  trailing: isActive
                                      ? IconButton(
                                          icon: const Icon(Icons.link_off,
                                              size: 20),
                                          tooltip: 'Отключить',
                                          onPressed: () => _disconnect(item),
                                        )
                                      : null,
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
    );
  }
}
