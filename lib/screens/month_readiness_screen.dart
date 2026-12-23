import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/meter_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../services/base_api_service.dart';
import '../services/location_service.dart';
import '../services/month_readiness.dart';
import '../services/permission_service.dart';
import '../services/resource_billing_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import 'account_details_screen.dart';
import 'account_gis_screen.dart';
import 'cashier_detail_screen.dart';
import 'meters/meter_detail_screen.dart';
import 'resource_rules_screen.dart';

class MonthReadinessScreen extends ConsumerStatefulWidget {
  final DateTime month;
  final int? locationId;
  final String scope;

  const MonthReadinessScreen({
    super.key,
    required this.month,
    required this.locationId,
    required this.scope,
  });

  @override
  ConsumerState<MonthReadinessScreen> createState() => _MonthReadinessState();
}

enum _Section { issues, balances, volumes }

class _MonthReadinessState extends ConsumerState<MonthReadinessScreen>
    with RealtimeScreenMixin<MonthReadinessScreen> {
  final _session = TenantService.sessionGeneration;
  final _search = TextEditingController();
  MonthReadiness? _data;
  String? _error;
  bool _loading = false, _stale = false, _opening = false, _heat = false;
  _Section _section = _Section.issues;
  String _filter = '';

  @override
  void initState() {
    super.initState();
    subscribeRealtime(
      const {
        'payment_document',
        'cashier_operation',
        'account',
        'saved_location',
        'tariff',
        'extra_service',
        'meter',
        'meter_value',
        'billing_period',
      },
      readsFromServer: true,
      where: (e) =>
          widget.locationId == null ||
          e.locationId == null ||
          e.locationId == widget.locationId,
      onEvents: (_) => setState(() => _stale = true),
    );
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading || _session != TenantService.sessionGeneration) return;
    setState(() {
      _error = null;
      _loading = true;
      _stale = false;
      _data = null;
    });
    try {
      final result = await MonthReadiness.load(
        ref.read(dioProvider),
        widget.month,
        widget.locationId,
        heat: _heat,
      );
      if (mounted) _data = result;
    } catch (e) {
      if (mounted) _error = ErrorMessageMapper.map(e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _open(BillingRow row) async {
    if (_opening || _session != TenantService.sessionGeneration) return;
    final id = row['account_id'];
    final meter = row['meter_id'];
    final doc = row['document_id'];
    final perms = ref.read(permissionStateProvider);
    if (!perms.hasPermission(PermissionKey.accountRead)) return;
    setState(() => _opening = true);
    try {
      Widget page;
      if (row['code'] == 'meter_tariff') {
        page = const ResourceRulesScreen();
      } else if (meter is int && perms.hasPermission(PermissionKey.meterRead)) {
        page = MeterDetailScreen(meterId: meter);
      } else if (doc is int) {
        page = CashierDetailScreen(docId: doc);
      } else if (id is int &&
          const {'gis_jku', 'gis_premise', 'shares'}.contains(row['code'])) {
        final account = await ref.read(locationServiceProvider).getAccount(id);
        if (!mounted ||
            ModalRoute.of(context)?.isCurrent != true ||
            _session != TenantService.sessionGeneration) {
          return;
        }
        page = AccountGisScreen(account: account);
      } else if (id is int) {
        page = AccountDetailsScreen(
          accountId: id,
          accountTitle: 'ЛС ${row['account_number'] ?? id}',
        );
      } else {
        return;
      }
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => page));
      if (mounted) await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(ErrorMessageMapper.map(e))));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  String _title(BillingRow row, MonthReadiness data) {
    final loc = row['location_id'];
    final svc = row['service'];
    return [
      if (loc != null) data.houses['$loc'] ?? 'Дом №$loc',
      if (row['account_id'] != null)
        'ЛС ${row['account_number'] ?? row['account_id']}',
      if (row['serial'] != null) 'ПУ ${row['serial']}',
      if (svc != null) data.services[svc] ?? svc,
      if (row['resource'] != null) MeterUiHelper.resourceLabel(row['resource']),
      if (row['boiler_id'] != null)
        'Котельная · ${row['address'] ?? row['boiler_id']}',
    ].join(' · ');
  }

  String _money(BillingRow b) {
    String value(String key) => billingNumber(b[key], money: true);
    return 'Входящее ${value('opening')} · Начислено ${value('charged')}\n'
        'Перерасчёт ${value('recalc')} · Оплачено ${value('paid')}\n'
        'Исходящее ${value('closing')} · Расхождение ${value('difference')}';
  }

  String _volume(BillingRow row) {
    String value(String key) => billingNumber(row[key]);
    if (row['boiler_id'] != null) {
      return 'Дома с ОДПУ ${row['covered']}/${row['houses']}\n'
          'Выработка ${value('generated')} · Сумма ОДПУ ${value('metered')} Гкал\n'
          '${row['difference'] == null ? 'Неполное покрытие месяца или домов' : 'Разница ${value('difference')} Гкал'}';
    }
    final start = DateTime.tryParse(row['date_from'] ?? '');
    final end = DateTime.tryParse(row['date_to'] ?? '');
    final day = DateFormat('dd.MM.yyyy');
    return [
      if (start != null && end != null)
        'Период ОДПУ ${day.format(start)} – ${day.format(end)}',
      'ОДПУ ${value('house')} · Сумма ИПУ ${value('individual')} ${row['unit']}',
      row['difference'] == null
          ? 'Недостаточно сопоставимых показаний'
          : 'Разница ${value('difference')} ${row['unit']}',
    ].join('\n');
  }

  Widget _issue(BillingRow row, MonthReadiness data) {
    final error = row['severity'] == 'error';
    final color = error ? AppTheme.red(context) : AppTheme.orange(context);
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      tintColor: color,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        title: Text(
          '${error ? 'Ошибка' : 'Проверить'} · ${row['message']}',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(_title(row, data)),
        trailing: const Icon(Icons.chevron_right),
        onTap: _opening ? null : () => _open(row),
      ),
    );
  }

  Widget _body(MonthReadiness data, PermissionSnapshot perms) {
    final all = switch (_section) {
      _Section.issues => [
        ...data.issues.where((r) => r['severity'] == 'error'),
        ...data.issues.where((r) => r['severity'] != 'error'),
      ],
      _Section.balances => data.balances,
      _Section.volumes => [...data.plants, ...data.volumes],
    };
    final rows = _filter.isEmpty
        ? all
        : all
              .where(
                (r) => '${_title(r, data)} ${r['message'] ?? ''}'
                    .toLowerCase()
                    .contains(_filter),
              )
              .toList();
    final month = widget.month;
    return ListView.builder(
      key: PageStorageKey(_section),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 30),
      itemCount: rows.isEmpty ? 2 : 1 + rows.length,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              IosGlassCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${month.month.toString().padLeft(2, '0')}.${month.year} · ${widget.scope}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      'Активных ЛС ${data.accounts} · ПД ${data.documents} · Все услуги',
                    ),
                    Text(
                      data.counts,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    if (!data.metersChecked)
                      const Text('Проверка ПУ недоступна с текущими правами'),
                    if (_section == _Section.balances) ...[
                      const Divider(),
                      Text(_money(data.totals)),
                      const Divider(),
                      Text(data.projection),
                    ],
                    if (_section == _Section.volumes) ...[
                      const Divider(),
                      const Text(
                        'Сравниваем фактические объёмы за одинаковые даты при полном охвате. Разница может включать общедомовой расход.',
                      ),
                      if (widget.locationId == null &&
                          perms.hasPermission(PermissionKey.scopeAllObjects) &&
                          perms.hasPermission(PermissionKey.boilerHouseRead))
                        OutlinedButton.icon(
                          icon: const Icon(Icons.factory_outlined),
                          onPressed: () {
                            _heat = !_heat;
                            _load();
                          },
                          label: Text(
                            _heat ? 'Скрыть котельные' : 'Сверить с котельными',
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: [
                  for (final section in _Section.values)
                    if (section != _Section.volumes || data.metersChecked)
                      ChoiceChip(
                        label: Text(switch (section) {
                          _Section.issues => 'Проблемы',
                          _Section.balances => 'Сальдо',
                          _Section.volumes => 'Объёмы',
                        }),
                        selected: _section == section,
                        onSelected: (_) => setState(() => _section = section),
                      ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: TextField(
                  controller: _search,
                  onChanged: (q) =>
                      setState(() => _filter = q.trim().toLowerCase()),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: 'ЛС, дом, прибор или услуга',
                    suffixIcon: _filter.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Очистить поиск',
                            icon: const Icon(Icons.clear),
                            onPressed: () => setState(() {
                              _search.clear();
                              _filter = '';
                            }),
                          ),
                  ),
                ),
              ),
            ],
          );
        }
        if (rows.isEmpty) {
          return Text(
            _filter.isNotEmpty
                ? 'Совпадений нет'
                : switch (_section) {
                    _Section.issues =>
                      data.accounts + data.documents == 0
                          ? 'Нет данных за период'
                          : 'Отклонений по доступным проверкам нет',
                    _Section.balances => 'Нет ненулевых оборотов и остатков',
                    _Section.volumes => 'Нет данных ОДПУ для сверки',
                  },
          );
        }
        final row = rows[index - 1];
        if (_section == _Section.issues) return _issue(row, data);
        return IosGlassCard(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            title: Text(_title(row, data)),
            subtitle: Text(
              _section == _Section.balances ? _money(row) : _volume(row),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final permissions = ref.watch(permissionStateProvider);
    final offline = ref.watch(isOfflineProvider);
    final expired = ref.watch(tenantSessionProvider) != _session;
    final data = _data;
    final denied =
        permissions.isLoaded &&
        (!permissions.hasPermission(PermissionKey.accountRead) ||
            (data?.metersChecked == true &&
                !permissions.hasPermission(PermissionKey.meterRead)) ||
            (data?.plants.isNotEmpty == true &&
                (!permissions.hasPermission(PermissionKey.scopeAllObjects) ||
                    !permissions.hasPermission(
                      PermissionKey.boilerHouseRead,
                    ))));
    final message = expired
        ? 'Сеанс изменился. Откройте проверку заново.'
        : denied
        ? 'Права доступа изменились. Обновите проверку.'
        : offline
        ? 'Для актуальной проверки подключитесь к сети'
        : _error;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Готовность месяца'),
        actions: [
          IconButton(
            tooltip: 'Повторить проверку',
            onPressed: _loading || _opening || expired || offline
                ? null
                : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: message != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(message),
              ),
            )
          : data == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (_stale) const Text('Данные изменились. Обновите проверку.'),
                if (_opening) const LinearProgressIndicator(),
                Expanded(child: _body(data, permissions)),
              ],
            ),
    );
  }
}
