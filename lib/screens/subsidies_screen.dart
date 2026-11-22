import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';

/// Экран управления субсидиями — аналог vvodapr / SUBSID.PRG из FoxPro.
/// Позволяет просматривать, создавать, редактировать и удалять субсидии абонентов.
class SubsidiesScreen extends ConsumerStatefulWidget {
  const SubsidiesScreen({super.key});

  @override
  ConsumerState<SubsidiesScreen> createState() => _SubsidiesScreenState();
}

class _SubsidiesScreenState extends ConsumerState<SubsidiesScreen> {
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
          _sources = srcData.map((k, v) => MapEntry(k.toString(), v.toString()));
        } else if (srcData is List) {
          _sources = {
            for (final item in srcData.whereType<Map>())
              (item['key'] ?? item['code'] ?? '').toString():
                  (item['label'] ?? item['name'] ?? '').toString(),
          }..remove('');
        }
        if (stData is Map) {
          _statuses = stData.map((k, v) => MapEntry(k.toString(), v.toString()));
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

  Future<void> _load() async {
    setState(() { _isLoading = true; _error = null; });
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{'limit': 100};
      if (_searchQuery.isNotEmpty) params['search'] = _searchQuery;
      if (_statusFilter != null) params['status'] = _statusFilter;

      final resp = await dio.get('/subsidies/', queryParameters: params);
      final statsResp = await dio.get('/subsidies/stats');

      if (mounted) {
        setState(() {
          _items = List<Map<String, dynamic>>.from(resp.data['items']);
          _stats = Map<String, dynamic>.from(statsResp.data);
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() { _error = '$e'; _isLoading = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Субсидии'),
        actions: [
          IconButton(
            icon: const Icon(Icons.group_add),
            tooltip: 'Массовое назначение по дому',
            onPressed: _showMassAssignDialog,
          ),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showCreateDialog,
        icon: const Icon(Icons.add),
        label: const Text('Новая'),
        backgroundColor: Colors.indigo,
      ),
      body: Column(
        children: [
          // Статистика
          if (_stats.isNotEmpty && !_isLoading) _buildStatsBar(theme),

          // Поиск и фильтр
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    decoration: InputDecoration(
                      hintText: 'Поиск по ФИО или Л/С...',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      filled: true,
                      fillColor: theme.colorScheme.surface,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      isDense: true,
                    ),
                    onSubmitted: (v) {
                      _searchQuery = v;
                      _load();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<String?>(
                  icon: Icon(Icons.filter_list, color: _statusFilter != null ? Colors.indigo : null),
                  onSelected: (v) {
                    _statusFilter = v;
                    _load();
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: null, child: Text('Все статусы')),
                    ..._statuses.entries.map(
                      (e) => PopupMenuItem(value: e.key, child: Text(e.value)),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Список
          Expanded(
            child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                ? Center(child: Text('Ошибка: $_error'))
                : _items.isEmpty
                  ? const Center(child: Text('Нет субсидий', style: TextStyle(color: Colors.grey)))
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        itemCount: _items.length,
                        itemBuilder: (_, i) => _buildCard(_items[i], theme),
                      ),
                    ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatsBar(ThemeData theme) {
    final totalCount = _stats['total_count'] ?? 0;
    final totalAmount = (_stats['total_amount'] as num?)?.toDouble() ?? 0;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: [Colors.indigo.shade700, Colors.indigo.shade500]),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.monetization_on, color: Colors.white, size: 28),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Всего: $totalCount субсидий', style: const TextStyle(color: Colors.white, fontSize: 13)),
              Text('${totalAmount.toStringAsFixed(2)} ₽', style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCard(Map<String, dynamic> item, ThemeData theme) {
    final statusColors = {
      'assigned': Colors.blue,
      'applied': Colors.green,
      'paid': Colors.teal,
      'cancelled': Colors.red,
      'expired': Colors.grey,
    };
    final statusIcons = {
      'assigned': Icons.assignment,
      'applied': Icons.check_circle,
      'paid': Icons.payments,
      'cancelled': Icons.cancel,
      'expired': Icons.timer_off,
    };
    final color = statusColors[item['status']] ?? Colors.grey;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _showEditDialog(item),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(statusIcons[item['status']] ?? Icons.help, color: color, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item['resident'] ?? 'Л/С: ${item['account_number']}',
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      item['status_label'] ?? item['status'] ?? '',
                      style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  _chipInfo(Icons.credit_card, item['account_number'] ?? '—'),
                  const SizedBox(width: 12),
                  _chipInfo(Icons.calendar_month, item['period_start'] ?? '—'),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  _chipInfo(Icons.account_balance, item['source_label'] ?? '—'),
                  const Spacer(),
                  Text(
                    '${(item['amount_total'] as num?)?.toStringAsFixed(2) ?? '0'} ₽',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: color),
                  ),
                ],
              ),
              if (item['note'] != null && (item['note'] as String).isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(item['note'], style: TextStyle(fontSize: 11, color: Colors.grey.shade500), maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _chipInfo(IconData icon, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: Colors.grey),
        const SizedBox(width: 4),
        Text(text, style: const TextStyle(fontSize: 12, color: Colors.grey)),
      ],
    );
  }

  // ─── Массовое назначение по дому (POST /subsidies/mass-assign) ─────────────

  Future<void> _showMassAssignDialog() async {
    final dio = ref.read(dioProvider);
    List<Map<String, dynamic>> locations = [];
    try {
      final resp = await dio.get('/locations/', queryParameters: {'limit': 1000});
      final data = resp.data;
      if (data is List) {
        locations = data.cast<Map<String, dynamic>>();
      } else if (data is Map && data['items'] is List) {
        locations = (data['items'] as List).cast<Map<String, dynamic>>();
      }
      locations.sort((a, b) => (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Не удалось загрузить список домов: $e'), backgroundColor: Colors.red),
        );
      }
      return;
    }

    if (!mounted) return;
    int? selectedLocationId = locations.isNotEmpty ? locations.first['id'] as int? : null;
    final startCtrl = TextEditingController(
      text: '${DateTime.now().year}-${DateTime.now().month.toString().padLeft(2, '0')}-01',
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
                      border: OutlineInputBorder(),
                      isDense: true,
                      prefixIcon: Icon(Icons.apartment, size: 18),
                    ),
                    items: locations
                        .map((l) => DropdownMenuItem<int>(
                              value: l['id'] as int,
                              child: Text(
                                (l['name'] ?? l['address'] ?? 'Дом #${l['id']}').toString(),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    onChanged: (v) => setDlgState(() => selectedLocationId = v),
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
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          onTap: () async {
                            final picked = await showDatePicker(
                              context: ctx,
                              initialDate: DateTime.tryParse(startCtrl.text) ?? DateTime.now(),
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2035),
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
                            border: const OutlineInputBorder(),
                            isDense: true,
                            suffixIcon: endCtrl.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear, size: 16),
                                    onPressed: () => setDlgState(() => endCtrl.clear()),
                                  )
                                : null,
                          ),
                          onTap: () async {
                            final picked = await showDatePicker(
                              context: ctx,
                              initialDate: DateTime.tryParse(endCtrl.text) ?? DateTime.now(),
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2035),
                            );
                            if (picked != null) {
                              setDlgState(() => endCtrl.text = picked.toIso8601String().substring(0, 10));
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: amountPerSqmCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Сумма субсидии на м² (₽)',
                      border: OutlineInputBorder(),
                      isDense: true,
                      prefixIcon: Icon(Icons.square_foot, size: 18),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: _sources.containsKey(source) ? source : _sources.keys.first,
                    decoration: const InputDecoration(
                      labelText: 'Источник',
                      border: OutlineInputBorder(),
                      isDense: true,
                      prefixIcon: Icon(Icons.account_balance, size: 18),
                    ),
                    items: _sources.entries
                        .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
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
                          'amount_per_sqm':
                              double.tryParse(amountPerSqmCtrl.text.replaceAll(',', '.')) ?? 0,
                          'source': source,
                        };
                        if (endCtrl.text.trim().isNotEmpty) {
                          params['period_end'] = endCtrl.text.trim();
                        }
                        final resp = await dio.post('/subsidies/mass-assign', queryParameters: params);
                        if (!ctx.mounted) return;
                        Navigator.pop(ctx);
                        if (!mounted) return;
                        final d = resp.data as Map<String, dynamic>;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              '✅ Создано: ${d['created'] ?? 0}, пропущено: ${d['skipped'] ?? 0} (всего ЛС: ${d['total_accounts'] ?? 0})',
                            ),
                            backgroundColor: Colors.green,
                          ),
                        );
                        _load();
                      } catch (e) {
                        setDlgState(() => submitting = false);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('❌ Ошибка: $e'), backgroundColor: Colors.red),
                          );
                        }
                      }
                    },
              icon: submitting
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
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

    // Amount by service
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
          height: MediaQuery.of(ctx).size.height * 0.85,
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: Column(
            children: [
              // Handle
              Container(
                margin: const EdgeInsets.only(top: 10),
                width: 40, height: 4,
                decoration: BoxDecoration(color: Colors.grey.shade400, borderRadius: BorderRadius.circular(2)),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    const Icon(Icons.monetization_on, color: Colors.indigo),
                    const SizedBox(width: 8),
                    const Text('Новая субсидия', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    const Spacer(),
                    TextButton(
                      onPressed: () async {
                        final accountId = int.tryParse(accountIdCtrl.text);
                        if (accountId == null) {
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Укажите ID лицевого счёта')));
                          return;
                        }
                        try {
                          final dio = ref.read(dioProvider);
                          await dio.post('/subsidies/', data: {
                            'account_id': accountId,
                            'period_start': '${periodStart.year}-${periodStart.month.toString().padLeft(2, '0')}-01',
                            'amount_total': double.tryParse(amountCtrl.text) ?? 0,
                            'amount_heating': double.tryParse(heatingCtrl.text) ?? 0,
                            'amount_hot_water': double.tryParse(hotWaterCtrl.text) ?? 0,
                            'amount_cold_water': double.tryParse(coldWaterCtrl.text) ?? 0,
                            'amount_gas': double.tryParse(gasCtrl.text) ?? 0,
                            'amount_electricity': double.tryParse(electricityCtrl.text) ?? 0,
                            'amount_waste': double.tryParse(wasteCtrl.text) ?? 0,
                            'amount_maintenance': double.tryParse(maintenanceCtrl.text) ?? 0,
                            'amount_sewerage': double.tryParse(sewerageCtrl.text) ?? 0,
                            'source': source,
                            'family_income': double.tryParse(incomeCtrl.text),
                            'family_members': int.tryParse(membersCtrl.text),
                            'note': noteCtrl.text.isNotEmpty ? noteCtrl.text : null,
                          });
                          // `mounted` прикрывал только pop; ScaffoldMessenger
                          // ниже обращался к context уже без проверки.
                          if (!mounted) return;
                          if (ctx.mounted) Navigator.pop(ctx);
                          _load();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('✅ Субсидия создана'), backgroundColor: Colors.green),
                          );
                        } catch (e) {
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('❌ $e'), backgroundColor: Colors.red));
                        }
                      },
                      child: const Text('Сохранить', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    _formField(accountIdCtrl, 'ID лицевого счёта', Icons.credit_card, keyboard: TextInputType.number),
                    const SizedBox(height: 12),
                    // Период
                    ListTile(
                      leading: const Icon(Icons.calendar_month, color: Colors.indigo),
                      title: const Text('Период начала'),
                      subtitle: Text('${periodStart.year}-${periodStart.month.toString().padLeft(2, '0')}'),
                      onTap: () async {
                        final picked = await showDatePicker(
                          context: ctx, initialDate: periodStart,
                          firstDate: DateTime(2000), lastDate: DateTime(2100),
                        );
                        if (picked != null) setSheetState(() => periodStart = picked);
                      },
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      tileColor: Theme.of(ctx).colorScheme.surface,
                    ),
                    const SizedBox(height: 12),
                    _formField(amountCtrl, 'Общая сумма (₽)', Icons.monetization_on, keyboard: TextInputType.number),
                    const SizedBox(height: 16),
                    const Text('По услугам:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                    const SizedBox(height: 8),
                    _formField(heatingCtrl, 'Отопление', Icons.whatshot, keyboard: TextInputType.number),
                    _formField(hotWaterCtrl, 'ГВС', Icons.hot_tub, keyboard: TextInputType.number),
                    _formField(coldWaterCtrl, 'ХВС', Icons.water_drop, keyboard: TextInputType.number),
                    _formField(gasCtrl, 'Газ', Icons.local_fire_department, keyboard: TextInputType.number),
                    _formField(electricityCtrl, 'Электричество', Icons.bolt, keyboard: TextInputType.number),
                    _formField(wasteCtrl, 'ТБО', Icons.delete, keyboard: TextInputType.number),
                    _formField(maintenanceCtrl, 'Содержание', Icons.build, keyboard: TextInputType.number),
                    _formField(sewerageCtrl, 'Канализация', Icons.plumbing, keyboard: TextInputType.number),
                    const SizedBox(height: 16),
                    // Источник
                    DropdownButtonFormField<String>(
                      initialValue: source,
                      decoration: InputDecoration(
                        labelText: 'Источник',
                        prefixIcon: const Icon(Icons.account_balance),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      items: const [
                        DropdownMenuItem(value: 'budget', child: Text('Бюджет')),
                        DropdownMenuItem(value: 'federal', child: Text('Федеральный')),
                        DropdownMenuItem(value: 'regional', child: Text('Региональный')),
                        DropdownMenuItem(value: 'municipal', child: Text('Муниципальный')),
                      ],
                      onChanged: (v) => setSheetState(() => source = v ?? 'budget'),
                    ),
                    const SizedBox(height: 12),
                    _formField(incomeCtrl, 'Доход семьи (₽)', Icons.trending_up, keyboard: TextInputType.number),
                    _formField(membersCtrl, 'Членов семьи', Icons.people, keyboard: TextInputType.number),
                    _formField(noteCtrl, 'Примечание', Icons.note),
                    const SizedBox(height: 80),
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
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Container(
          height: MediaQuery.of(ctx).size.height * 0.6,
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: Column(
            children: [
              Container(
                margin: const EdgeInsets.only(top: 10),
                width: 40, height: 4,
                decoration: BoxDecoration(color: Colors.grey.shade400, borderRadius: BorderRadius.circular(2)),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    const Icon(Icons.edit, color: Colors.indigo),
                    const SizedBox(width: 8),
                    Expanded(child: Text('${item['resident'] ?? item['account_number']}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold), overflow: TextOverflow.ellipsis)),
                    IconButton(
                      icon: const Icon(Icons.delete, color: Colors.red),
                      onPressed: () async {
                        final confirm = await showDialog<bool>(
                          context: ctx,
                          builder: (c) => AlertDialog(
                            title: const Text('Удалить субсидию?'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Нет')),
                              TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Да', style: TextStyle(color: Colors.red))),
                            ],
                          ),
                        );
                        if (confirm == true) {
                          try {
                            final dio = ref.read(dioProvider);
                            await dio.delete('/subsidies/${item['id']}');
                            if (!mounted) return;
                            if (ctx.mounted) Navigator.pop(ctx);
                            _load();
                          } catch (e) {
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('❌ $e')));
                          }
                        }
                      },
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    _infoTile('Л/С', item['account_number'] ?? '—'),
                    _infoTile('Период', item['period_start'] ?? '—'),
                    _infoTile('Источник', item['source_label'] ?? '—'),
                    const Divider(),
                    _formField(amountCtrl, 'Сумма (₽)', Icons.monetization_on, keyboard: TextInputType.number),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: status,
                      decoration: InputDecoration(
                        labelText: 'Статус',
                        prefixIcon: const Icon(Icons.flag),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      items: const [
                        DropdownMenuItem(value: 'assigned', child: Text('📋 Назначена')),
                        DropdownMenuItem(value: 'applied', child: Text('✅ Учтена')),
                        DropdownMenuItem(value: 'paid', child: Text('💰 Выплачена')),
                        DropdownMenuItem(value: 'cancelled', child: Text('❌ Отменена')),
                        DropdownMenuItem(value: 'expired', child: Text('⏰ Истекла')),
                      ],
                      onChanged: (v) => setSheetState(() => status = v ?? 'assigned'),
                    ),
                    const SizedBox(height: 12),
                    _formField(noteCtrl, 'Примечание', Icons.note),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: () async {
                          try {
                            final dio = ref.read(dioProvider);
                            await dio.put('/subsidies/${item['id']}', data: {
                              'amount_total': double.tryParse(amountCtrl.text) ?? 0,
                              'status': status,
                              'note': noteCtrl.text.isNotEmpty ? noteCtrl.text : null,
                            });
                            if (!mounted) return;
                            if (ctx.mounted) Navigator.pop(ctx);
                            _load();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('✅ Обновлено'), backgroundColor: Colors.green),
                            );
                          } catch (e) {
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('❌ $e')));
                          }
                        },
                        icon: const Icon(Icons.save),
                        label: const Text('Сохранить'),
                        style: ElevatedButton.styleFrom(backgroundColor: Colors.indigo, foregroundColor: Colors.white),
                      ),
                    ),
                    const SizedBox(height: 40),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _infoTile(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Text('$label: ', style: TextStyle(fontSize: 13, color: Colors.grey.shade600)),
          Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }

  Widget _formField(TextEditingController ctrl, String label, IconData icon, {TextInputType keyboard = TextInputType.text}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: ctrl,
        keyboardType: keyboard,
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon, size: 20),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          isDense: true,
        ),
      ),
    );
  }
}
