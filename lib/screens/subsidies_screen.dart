import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../utils/offline_write.dart';
import '../utils/realtime_list_patcher.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_billing_form.dart';
import '../widgets/live_conflict_guard.dart';
import '../widgets/month_year_picker_dialog.dart';

/// Экран управления субсидиями — аналог vvodapr / SUBSID.PRG из FoxPro.
/// Позволяет просматривать, создавать, редактировать и удалять субсидии абонентов.
class SubsidiesScreen extends ConsumerStatefulWidget {
  const SubsidiesScreen({super.key});

  @override
  ConsumerState<SubsidiesScreen> createState() => _SubsidiesScreenState();
}

class _SubsidiesScreenState extends ConsumerState<SubsidiesScreen>
    with RealtimeScreenMixin<SubsidiesScreen> {
  List<Map<String, dynamic>> _items = [];
  Map<String, dynamic> _stats = {};
  Map<String, String> _sources = const {
    'budget': 'Бюджет',
    'social': 'Соцзащита',
    'regional': 'Региональная',
    'federal': 'Федеральная',
    'other': 'Другое',
  };
  Map<String, String> _statuses = const {
    'assigned': 'Назначена',
    'applied': 'Учтена',
    'paid': 'Выплачена',
    'cancelled': 'Отменена',
    'expired': 'Истекла',
  };
  bool _isLoading = true;
  String? _error;
  String _searchQuery = '';
  String? _statusFilter;

  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadDictionaries();
    _load();
    subscribeRealtime(
      const {'subsidy', 'account'},
      readsFromServer: true,
      onEvents: (events) {
        final onlySubsidies = events.isNotEmpty &&
            _searchQuery.isEmpty &&
            events.every((e) => e.entityType == 'subsidy' && !e.isBulkReload);
        if (onlySubsidies) {
          var current = _items;
          var ok = true;
          for (final ev in events) {
            final patched = RealtimeListPatcher.applyMaps(
              current,
              ev,
              matchesFilter: _statusFilter == null
                  ? null
                  : (m) => m['status'] == _statusFilter,
            );
            if (patched == null) {
              ok = false;
              break;
            }
            current = patched;
          }
          if (ok && !_isLoading) {
            ++_loadVersion;
            setState(() => _items = current);
            _loadStatsOnly();
            return;
          }
        }
        _load(silent: true);
      },
    );
  }

  Future<void> _loadStatsOnly() async {
    try {
      final resp = await ref.read(dioProvider).get('/subsidies/stats');
      if (mounted && resp.data is Map) {
        setState(() => _stats = Map<String, dynamic>.from(resp.data as Map));
      }
    } catch (_) {}
  }

  Future<void> _loadDictionaries() async {
    try {
      final dio = ref.read(dioProvider);
      final results = await Future.wait([
        dio.get('/subsidies/sources'),
        dio.get('/subsidies/statuses'),
      ]);
      if (!mounted) return;
      final srcData = results[0].data;
      final stData = results[1].data;
      setState(() {
        if (srcData is Map) {
          _sources =
              srcData.map((k, v) => MapEntry(k.toString(), v.toString()));
        } else if (srcData is List) {
          _sources = {
            for (final item in srcData.whereType<Map>())
              (item['key'] ?? item['code'] ?? '').toString():
                  (item['label'] ?? item['name'] ?? '').toString(),
          }..remove('');
        }
        if (stData is Map) {
          _statuses =
              stData.map((k, v) => MapEntry(k.toString(), v.toString()));
        } else if (stData is List) {
          _statuses = {
            for (final item in stData.whereType<Map>())
              (item['key'] ?? item['code'] ?? '').toString():
                  (item['label'] ?? item['name'] ?? '').toString(),
          }..remove('');
        }
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  int _loadVersion = 0;
  Future<void> _load({bool silent = false}) async {
    final version = ++_loadVersion;
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{'limit': 100};
      if (_searchQuery.isNotEmpty) params['search'] = _searchQuery;
      if (_statusFilter != null) params['status'] = _statusFilter;

      final resp = await dio.get('/subsidies/', queryParameters: params);
      final statsResp = await dio.get('/subsidies/stats');

      if (mounted && version == _loadVersion) {
        setState(() {
          _items = List<Map<String, dynamic>>.from(resp.data['items']);
          _stats = Map<String, dynamic>.from(statsResp.data);
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted && version == _loadVersion) {
        setState(() {
          _error = '$e';
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Субсидии'),
        actions: [
          IosCircleIconButton(
            icon: Icons.group_add_rounded,
            tooltip: 'Массовое назначение по дому',
            onPressed: _showMassAssignDialog,
          ),
          const SizedBox(width: 6),
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _load,
          ),
          const SizedBox(width: 12),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showCreateDialog,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Новая'),
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: Column(
            children: [
              if (_stats.isNotEmpty && !_isLoading) _buildStatsBar(context),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: IosSearchBar(
                        controller: _searchController,
                        hintText: 'Поиск по ФИО или Л/С...',
                        onChanged: (_) => setState(() {}),
                        onSubmitted: () {
                          _searchQuery = _searchController.text.trim();
                          _load();
                        },
                        onClear: () {
                          _searchQuery = '';
                          _load();
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    PopupMenuButton<String?>(
                      tooltip: 'Фильтр по статусу',
                      icon: Icon(
                        Icons.filter_list_rounded,
                        color: _statusFilter != null ? accent : null,
                      ),
                      onSelected: (v) {
                        setState(() => _statusFilter = v);
                        _load();
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                            value: null, child: Text('Все статусы')),
                        ..._statuses.entries.map(
                          (e) =>
                              PopupMenuItem(value: e.key, child: Text(e.value)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _isLoading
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
                            ? IosEmptyState(
                                icon: Icons.monetization_on_rounded,
                                iconColor: AppTheme.systemIndigo,
                                title: 'Нет субсидий',
                                subtitle:
                                    'Добавьте субсидию вручную или назначьте массово по дому',
                                action: FilledButton.icon(
                                  onPressed: _showCreateDialog,
                                  icon: const Icon(Icons.add_rounded, size: 18),
                                  label: const Text('Новая субсидия'),
                                ),
                              )
                            : RefreshIndicator(
                                onRefresh: _load,
                                child: ListView.separated(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 2, 16, 88),
                                  itemCount: _items.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 8),
                                  itemBuilder: (_, i) =>
                                      _buildCard(context, _items[i]),
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatsBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final totalCount = _stats['total_count'] ?? 0;
    final totalAmount = (_stats['total_amount'] as num?)?.toDouble() ?? 0;
    return IosGlassCard(
      tintColor: AppTheme.systemIndigo,
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          const IosSquircleIcon(
            icon: Icons.monetization_on_rounded,
            color: AppTheme.systemIndigo,
            size: 40,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Всего: $totalCount субсидий',
                  style: TextStyle(
                      color: cs.onSurface.withAlpha(145), fontSize: 12.5),
                ),
                Text(
                  '${totalAmount.toStringAsFixed(2)} ₽',
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCard(BuildContext context, Map<String, dynamic> item) {
    final cs = Theme.of(context).colorScheme;
    final statusColors = {
      'assigned': AppTheme.accent(context),
      'applied': AppTheme.green(context),
      'paid': AppTheme.systemMint,
      'cancelled': AppTheme.red(context),
      'expired': Colors.blueGrey,
    };
    final statusIcons = {
      'assigned': Icons.assignment_rounded,
      'applied': Icons.check_circle_rounded,
      'paid': Icons.payments_rounded,
      'cancelled': Icons.cancel_rounded,
      'expired': Icons.timer_off_rounded,
    };
    final color = statusColors[item['status']] ?? Colors.blueGrey;
    final icon = statusIcons[item['status']] ?? Icons.help_outline_rounded;

    return IosGlassCard(
      onTap: () => _showEditDialog(item),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(icon: icon, color: color, size: 32),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  item['resident'] ?? 'Л/С: ${item['account_number']}',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                    color: cs.onSurface,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              IosStatusPill(
                label: item['status_label'] ?? item['status'] ?? '',
                color: color,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _chipInfo(
                  context, Icons.credit_card_rounded, item['account_number'] ?? '—'),
              const SizedBox(width: 14),
              _chipInfo(context, Icons.calendar_month_rounded,
                  item['period_start'] ?? '—'),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _chipInfo(context, Icons.account_balance_rounded,
                  item['source_label'] ?? '—'),
              const Spacer(),
              Text(
                '${(item['amount_total'] as num?)?.toStringAsFixed(2) ?? '0'} ₽',
                style: TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w700, color: color),
              ),
            ],
          ),
          if (item['note'] != null && (item['note'] as String).isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              item['note'],
              style: TextStyle(
                  fontSize: 12, color: cs.onSurface.withAlpha(135)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  Widget _chipInfo(BuildContext context, IconData icon, String text) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: cs.onSurface.withAlpha(130)),
        const SizedBox(width: 5),
        Text(text,
            style:
                TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(155))),
      ],
    );
  }

  // ─── Массовое назначение по дому (POST /subsidies/mass-assign) ─────────────

  Future<void> _showMassAssignDialog() async {
    final dio = ref.read(dioProvider);
    List<Map<String, dynamic>> locations = [];
    try {
      final resp =
          await dio.get('/locations/', queryParameters: {'limit': 1000});
      final data = resp.data;
      if (data is List) {
        locations = data.cast<Map<String, dynamic>>();
      } else if (data is Map && data['items'] is List) {
        locations = (data['items'] as List).cast<Map<String, dynamic>>();
      }
      locations.sort((a, b) =>
          (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось загрузить список домов: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }

    if (!mounted) return;
    int? selectedLocationId =
        locations.isNotEmpty ? locations.first['id'] as int? : null;
    final startCtrl = TextEditingController(
      text:
          '${DateTime.now().year}-${DateTime.now().month.toString().padLeft(2, '0')}-01',
    );
    final endCtrl = TextEditingController();
    final amountPerSqmCtrl = TextEditingController(text: '0');
    String source = _sources.keys.isNotEmpty ? _sources.keys.first : 'budget';
    bool submitting = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Массовое назначение субсидий'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<int>(
                    initialValue: selectedLocationId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Дом *',
                      isDense: true,
                      prefixIcon: Icon(Icons.apartment_rounded, size: 18),
                    ),
                    items: locations
                        .map((l) => DropdownMenuItem<int>(
                              value: l['id'] as int,
                              child: Text(
                                (l['name'] ?? l['address'] ?? 'Дом #${l['id']}')
                                    .toString(),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    onChanged: (v) =>
                        setDlgState(() => selectedLocationId = v),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: startCtrl,
                          readOnly: true,
                          decoration: const InputDecoration(
                            labelText: 'Начало периода *',
                            isDense: true,
                          ),
                          onTap: () async {
                            final picked = await showMonthYearPickerDialog(
                              context: ctx,
                              initialDate:
                                  DateTime.tryParse(startCtrl.text) ??
                                      DateTime.now(),
                              firstYear: 2020,
                              lastYear: 2035,
                              title: 'Начало периода',
                            );
                            if (picked != null) {
                              startCtrl.text =
                                  '${picked.year}-${picked.month.toString().padLeft(2, '0')}-01';
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: endCtrl,
                          readOnly: true,
                          decoration: InputDecoration(
                            labelText: 'Конец (опц.)',
                            isDense: true,
                            suffixIcon: endCtrl.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear_rounded,
                                        size: 16),
                                    onPressed: () =>
                                        setDlgState(() => endCtrl.clear()),
                                  )
                                : null,
                          ),
                          onTap: () async {
                            final picked = await showDatePicker(
                              context: ctx,
                              initialDate: DateTime.tryParse(endCtrl.text) ??
                                  DateTime.now(),
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2035),
                            );
                            if (picked != null) {
                              setDlgState(() => endCtrl.text =
                                  picked.toIso8601String().substring(0, 10));
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: amountPerSqmCtrl,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Сумма субсидии на м² (₽)',
                      isDense: true,
                      prefixIcon: Icon(Icons.square_foot_rounded, size: 18),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue:
                        _sources.containsKey(source) ? source : _sources.keys.first,
                    decoration: const InputDecoration(
                      labelText: 'Источник',
                      isDense: true,
                      prefixIcon: Icon(Icons.account_balance_rounded, size: 18),
                    ),
                    items: _sources.entries
                        .map((e) =>
                            DropdownMenuItem(value: e.key, child: Text(e.value)))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setDlgState(() => source = v);
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: submitting ? null : () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton.icon(
              onPressed: (submitting || selectedLocationId == null)
                  ? null
                  : () async {
                      setDlgState(() => submitting = true);
                      try {
                        final params = <String, dynamic>{
                          'location_id': selectedLocationId,
                          'period_start': startCtrl.text.trim(),
                          'amount_per_sqm': double.tryParse(amountPerSqmCtrl
                                  .text
                                  .replaceAll(',', '.')) ??
                              0,
                          'source': source,
                        };
                        if (endCtrl.text.trim().isNotEmpty) {
                          params['period_end'] = endCtrl.text.trim();
                        }
                        final resp = await dio.post('/subsidies/mass-assign',
                            queryParameters: params);
                        if (!ctx.mounted) return;
                        Navigator.pop(ctx);
                        if (!mounted) return;
                        final d = resp.data as Map<String, dynamic>;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Создано: ${d['created'] ?? 0}, пропущено: ${d['skipped'] ?? 0} (всего ЛС: ${d['total_accounts'] ?? 0})',
                            ),
                            backgroundColor: AppTheme.green(context),
                          ),
                        );
                        _load();
                      } catch (e) {
                        setDlgState(() => submitting = false);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Ошибка: $e'),
                              backgroundColor: AppTheme.red(context),
                            ),
                          );
                        }
                      }
                    },
              icon: submitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.group_add, size: 18),
              label: const Text('Назначить всем ЛС'),
            ),
          ],
        ),
      ),
    );
    startCtrl.dispose();
    endCtrl.dispose();
    amountPerSqmCtrl.dispose();
  }

  // ─── Создание ───────────────────────────────────────────────────────────────

  void _showCreateDialog() {
    final accountIdCtrl = TextEditingController();
    final amountCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final incomeCtrl = TextEditingController();
    final membersCtrl = TextEditingController();
    String source = 'budget';
    DateTime periodStart = DateTime.now();

    final heatingCtrl = TextEditingController();
    final hotWaterCtrl = TextEditingController();
    final coldWaterCtrl = TextEditingController();
    final gasCtrl = TextEditingController();
    final electricityCtrl = TextEditingController();
    final wasteCtrl = TextEditingController();
    final maintenanceCtrl = TextEditingController();
    final sewerageCtrl = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Container(
          height: MediaQuery.of(ctx).size.height * 0.86,
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
          ),
          child: Column(
            children: [
              IosSheetHeader(
                title: 'Новая субсидия',
                icon: Icons.monetization_on_rounded,
                iconColor: AppTheme.systemIndigo,
                actions: [
                  FilledButton(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 6),
                      minimumSize: const Size(0, 32),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                    onPressed: () async {
                      final accountId = int.tryParse(accountIdCtrl.text);
                      if (accountId == null) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: const Text('Укажите ID лицевого счёта'),
                            backgroundColor: AppTheme.red(context),
                          ),
                        );
                        return;
                      }
                      try {
                        final dio = ref.read(dioProvider);
                        await dio.post('/subsidies/', data: {
                          'account_id': accountId,
                          'period_start':
                              '${periodStart.year}-${periodStart.month.toString().padLeft(2, '0')}-01',
                          'amount_total': double.tryParse(amountCtrl.text) ?? 0,
                          'amount_heating':
                              double.tryParse(heatingCtrl.text) ?? 0,
                          'amount_hot_water':
                              double.tryParse(hotWaterCtrl.text) ?? 0,
                          'amount_cold_water':
                              double.tryParse(coldWaterCtrl.text) ?? 0,
                          'amount_gas': double.tryParse(gasCtrl.text) ?? 0,
                          'amount_electricity':
                              double.tryParse(electricityCtrl.text) ?? 0,
                          'amount_waste': double.tryParse(wasteCtrl.text) ?? 0,
                          'amount_maintenance':
                              double.tryParse(maintenanceCtrl.text) ?? 0,
                          'amount_sewerage':
                              double.tryParse(sewerageCtrl.text) ?? 0,
                          'source': source,
                          'family_income': double.tryParse(incomeCtrl.text),
                          'family_members': int.tryParse(membersCtrl.text),
                          'note':
                              noteCtrl.text.isNotEmpty ? noteCtrl.text : null,
                        });
                        if (!mounted) return;
                        if (ctx.mounted) Navigator.pop(ctx);
                        _load();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: const Text('Субсидия создана'),
                            backgroundColor: AppTheme.green(context),
                          ),
                        );
                      } catch (e) {
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                          content: Text('$e'),
                          backgroundColor: AppTheme.red(context),
                        ));
                      }
                    },
                    child: const Text('Сохранить'),
                  ),
                ],
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
                  children: [
                    _formField(accountIdCtrl, 'ID лицевого счёта',
                        Icons.credit_card_rounded,
                        keyboard: TextInputType.number),
                    const SizedBox(height: 6),
                    IosGlassCard(
                      onTap: () async {
                        final picked = await showMonthYearPickerDialog(
                          context: ctx,
                          initialDate: periodStart,
                          firstYear: 2000,
                          lastYear: 2100,
                          title: 'Период начала субсидии',
                        );
                        if (picked != null) {
                          setSheetState(() => periodStart = picked);
                        }
                      },
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 11),
                      child: Row(
                        children: [
                          const IosSquircleIcon(
                            icon: Icons.calendar_month_rounded,
                            color: AppTheme.systemIndigo,
                            size: 30,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('Период начала',
                                    style: TextStyle(fontSize: 12)),
                                Text(
                                  '${periodStart.year}-${periodStart.month.toString().padLeft(2, '0')}',
                                  style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                          const Icon(Icons.chevron_right_rounded, size: 20),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    _formField(amountCtrl, 'Общая сумма (₽)',
                        Icons.monetization_on_rounded,
                        keyboard: TextInputType.number),
                    const SizedBox(height: 12),
                    const IosSectionHeader('По услугам',
                        padding: EdgeInsets.only(bottom: 8)),
                    _formField(heatingCtrl, 'Отопление', Icons.whatshot_rounded,
                        keyboard: TextInputType.number),
                    _formField(hotWaterCtrl, 'ГВС', Icons.hot_tub_rounded,
                        keyboard: TextInputType.number),
                    _formField(coldWaterCtrl, 'ХВС', Icons.water_drop_rounded,
                        keyboard: TextInputType.number),
                    _formField(
                        gasCtrl, 'Газ', Icons.local_fire_department_rounded,
                        keyboard: TextInputType.number),
                    _formField(
                        electricityCtrl, 'Электричество', Icons.bolt_rounded,
                        keyboard: TextInputType.number),
                    _formField(wasteCtrl, 'ТБО', Icons.delete_rounded,
                        keyboard: TextInputType.number),
                    _formField(
                        maintenanceCtrl, 'Содержание', Icons.build_rounded,
                        keyboard: TextInputType.number),
                    _formField(
                        sewerageCtrl, 'Канализация', Icons.plumbing_rounded,
                        keyboard: TextInputType.number),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      initialValue: source,
                      decoration: const InputDecoration(
                        labelText: 'Источник',
                        prefixIcon: Icon(Icons.account_balance_rounded),
                      ),
                      items: const [
                        DropdownMenuItem(value: 'budget', child: Text('Бюджет')),
                        DropdownMenuItem(
                            value: 'federal', child: Text('Федеральный')),
                        DropdownMenuItem(
                            value: 'regional', child: Text('Региональный')),
                        DropdownMenuItem(
                            value: 'municipal', child: Text('Муниципальный')),
                      ],
                      onChanged: (v) =>
                          setSheetState(() => source = v ?? 'budget'),
                    ),
                    const SizedBox(height: 10),
                    _formField(incomeCtrl, 'Доход семьи (₽)',
                        Icons.trending_up_rounded,
                        keyboard: TextInputType.number),
                    _formField(membersCtrl, 'Членов семьи', Icons.people_rounded,
                        keyboard: TextInputType.number),
                    _formField(noteCtrl, 'Примечание', Icons.note_outlined),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ─── Редактирование ─────────────────────────────────────────────────────────

  void _showEditDialog(Map<String, dynamic> item) {
    final amountCtrl = TextEditingController(text: '${item['amount_total'] ?? 0}');
    final noteCtrl = TextEditingController(text: item['note'] ?? '');
    String status = item['status'] ?? 'assigned';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => LiveBillingForm(
        entity: 'subsidy',
        path: 'subsidies',
        record: item,
        fields: {'amount_total': amountCtrl, 'note': noteCtrl},
        selection: () => {'status': status},
        applySelection: (values) {
          if (values['status'] != null) status = values['status'];
        },
        builder: (ctx, setSheetState, guard) => Container(
          height: MediaQuery.of(ctx).size.height * 0.65,
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
          ),
          child: Column(
            children: [
              IosSheetHeader(
                title: '${item['resident'] ?? item['account_number']}',
                subtitle: 'Л/С ${item['account_number'] ?? '—'}',
                icon: Icons.edit_rounded,
                iconColor: AppTheme.systemIndigo,
                actions: [
                  IosCircleIconButton(
                    icon: Icons.delete_outline_rounded,
                    tooltip: 'Удалить',
                    iconColor: AppTheme.red(ctx),
                    size: 32,
                    iconSize: 18,
                    onPressed: () async {
                      final confirm = await showIosConfirmDialog(
                        ctx,
                        title: 'Удалить субсидию?',
                        message: 'Субсидия будет удалена безвозвратно.',
                        cancelLabel: 'Нет',
                        confirmLabel: 'Удалить',
                        isDestructive: true,
                        icon: Icons.delete_outline_rounded,
                      );
                      if (confirm) {
                        try {
                          final dio = ref.read(dioProvider);
                          await dio.delete('/subsidies/${item['id']}');
                          if (!mounted) return;
                          if (ctx.mounted) Navigator.pop(ctx);
                          _load();
                        } catch (e) {
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('$e'),
                              backgroundColor: AppTheme.red(context),
                            ),
                          );
                        }
                      }
                    },
                  ),
                ],
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                  children: [
                  if (guard.hasWarning) LiveConflictBanner(controller: guard),
                    IosGlassCard(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        children: [
                          _infoTile(context, 'Л/С', item['account_number'] ?? '—'),
                          _infoTile(
                              context, 'Период', item['period_start'] ?? '—'),
                          _infoTile(
                              context, 'Источник', item['source_label'] ?? '—'),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    _formField(amountCtrl, 'Сумма (₽)',
                        Icons.monetization_on_rounded,
                        keyboard: TextInputType.number),
                    const SizedBox(height: 4),
                    DropdownButtonFormField<String>(
                      initialValue: status,
                      decoration: const InputDecoration(
                        labelText: 'Статус',
                        prefixIcon: Icon(Icons.flag_rounded),
                      ),
                      items: const [
                        DropdownMenuItem(
                            value: 'assigned', child: Text('Назначена')),
                        DropdownMenuItem(
                            value: 'applied', child: Text('Учтена')),
                        DropdownMenuItem(value: 'paid', child: Text('Выплачена')),
                        DropdownMenuItem(
                            value: 'cancelled', child: Text('Отменена')),
                        DropdownMenuItem(
                            value: 'expired', child: Text('Истекла')),
                      ],
                      onChanged: (v) =>
                          setSheetState(() => status = v ?? 'assigned'),
                    ),
                    const SizedBox(height: 10),
                    _formField(noteCtrl, 'Примечание', Icons.note_outlined),
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 48,
                      child: FilledButton.icon(
                        onPressed: !guard.canSave || guard.hasConflict ? null : () async {
                          try {
                            final dio = ref.read(dioProvider);
                            await dio.put('/subsidies/${item['id']}',
                              options: offlineWriteOptions(ifUnmodifiedSince: guard.baseVersion), data: {
                              'amount_total':
                                  double.tryParse(amountCtrl.text) ?? 0,
                              'status': status,
                              'note': noteCtrl.text.isNotEmpty
                                  ? noteCtrl.text
                                  : null,
                            });
                            if (!mounted) return;
                            if (ctx.mounted) Navigator.pop(ctx);
                            _load();
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: const Text('Обновлено'),
                                backgroundColor: AppTheme.green(context),
                              ),
                            );
                          } catch (e) {
                  if (ctx.mounted && guard.handleHttpConflict(e)) return;
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('$e'),
                                backgroundColor: AppTheme.red(context),
                              ),
                            );
                          }
                        },
                        icon: const Icon(Icons.save_rounded),
                        label: const Text('Сохранить'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _infoTile(BuildContext context, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Text('$label: ',
              style:
                  TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(140))),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface),
            ),
          ),
        ],
      ),
    );
  }

  Widget _formField(
      TextEditingController ctrl, String label, IconData icon,
      {TextInputType keyboard = TextInputType.text}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: ctrl,
        keyboardType: keyboard,
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon, size: 19),
          isDense: true,
        ),
      ),
    );
  }
}
