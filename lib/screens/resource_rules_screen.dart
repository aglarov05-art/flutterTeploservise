import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../services/base_api_service.dart';
import '../services/permission_service.dart';
import '../services/resource_billing_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/charge_breakdown.dart';
import '../widgets/ios_ui.dart';
import '../widgets/month_year_picker_dialog.dart';
import 'accountant_help_screen.dart';
import 'resource_rule_form.dart';

class ResourceRulesScreen extends ConsumerStatefulWidget {
  final int? accountId;
  final String? accountTitle;
  const ResourceRulesScreen({super.key, this.accountId, this.accountTitle});

  @override
  ConsumerState<ResourceRulesScreen> createState() =>
      _ResourceRulesScreenState();
}

class _ResourceRulesScreenState extends ConsumerState<ResourceRulesScreen>
    with RealtimeScreenMixin<ResourceRulesScreen> {
  List<BillingRow> _rules = [];
  Map<String, String> _services = {};
  Map<String, String> _resources = {};
  BillingRow? _document;
  String? _error;
  bool _loading = true;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      const {'tariff', 'extra_service', 'payment_document'},
      readsFromServer: true,
      where: (e) =>
          e.entityType != 'payment_document' || widget.accountId != null,
      onEvents: (_) => _load(),
    );
  }

  Future<void> _load() async {
    final session = TenantService.sessionGeneration;
    final request = ++_request;
    final service = ResourceBillingService(ref.read(dioProvider));
    try {
      final rules = await service.rules(accountId: widget.accountId);
      final extras = await service.extraServices();
      final doc = widget.accountId == null
          ? null
          : await service.breakdown(accountId: widget.accountId);
      if (!mounted ||
          request != _request ||
          session != TenantService.sessionGeneration) {
        return;
      }
      setState(() {
        _rules = rules;
        _resources = {
          for (final item in rules)
            if (item['resource'] != null) item['service']: item['resource'],
        };
        _services = {...basicBillingServices, ...extras}..remove('maintenance');
        _document = doc;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted ||
          request != _request ||
          session != TenantService.sessionGeneration) {
        return;
      }
      setState(() {
        _error = ErrorMessageMapper.map(e);
        _loading = false;
      });
    }
  }

  Future<void> _create(String kind) async {
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ResourceRuleForm(
          kind: kind,
          services: _services,
          history: _rules,
          accountId: widget.accountId,
        ),
      ),
    );
    if (result == true && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Версия сохранена')));
      await _load();
    }
  }

  Widget _rule(BillingRow r) {
    final kind = r['kind'];
    final scope = r['account_id'] != null
        ? 'Этот ЛС'
        : r['location_id'] != null
        ? r['location_name'] ?? 'Дом №${r['location_id']}'
        : 'Все дома';
    final resource = r['resource'] ?? _resources[r['service']] ?? r['service'];
    final unit = billingUnit(resource.toString());
    final mode = r['mode'];
    final dates =
        '${r['effective_from']} — ${r['effective_to'] ?? 'бессрочно'}';
    final details = [
      if (kind == 'policy') ...[
        billingPolicyLabels[mode] ?? 'Режим',
        if (r['current_gap_months'] != null)
          currentGapLabels['${r['current_gap_months']}'] ??
              'Проверьте срок приёма показаний',
        if (r['owners_mode'] != null || r['owners_count'] != null)
          ownerRuleLabels[r['owners_mode'] ?? 'zero'] ??
              'Проверьте режим собственников',
        if (r['owners_count'] != null) 'Собственники ${r['owners_count']}',
        if (r['direct_volume'] != null)
          'Прямой договор с РСО · ${billingNumber(r['direct_volume'])} $unit',
        if (r['no_technical_possibility'] == true) 'Есть акт',
        if (r['cold_only'] == true) 'Только ХВС',
      ],
      if (kind == 'tariff') ...[
        houseModeLabels[r['house_mode']] ?? 'Тариф',
        '${[r['rate'], r['rate_t2'], r['rate_t3']].whereType<Object>().map(billingNumber).join(' / ')} ₽/$unit',
        if (r['single_rate'] != null)
          'Без зон ${billingNumber(r['single_rate'])} ₽/$unit',
        if (r['heat_rate'] != null)
          '${billingNumber(r['heat_norm'])} Гкал/м³ × ${billingNumber(r['heat_rate'])} ₽/Гкал',
      ],
      if (kind == 'normative') ...[
        '${billingNumber(r['value'])} $unit/${r['basis'] == 'residents' ? 'чел.' : 'м²'}',
        if (r['basis'] == 'heated_area') 'Отапливаемая площадь',
        if (r['common_area'] != null)
          'СОИ ${billingNumber(r['common_area'])} м²',
        if (r['coefficient'] != null) 'К = ${billingNumber(r['coefficient'])}',
        if (r['months'] is List)
          (r['months'] as List)
              .whereType<int>()
              .map((m) => kRussianMonthsShort[m - 1])
              .join(', '),
      ],
      if (r['category'] != null) r['category'].toString(),
    ];
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${_services[r['service']] ?? r['service']} · ${resourceRuleKinds[kind]}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          Text('$scope · $dates', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 6),
          Text(details.join(' · ')),
          if (r['reason'] != null) Text(r['reason'].toString()),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.accountId != null;
    final canCreate = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.accountCreate);
    final offline = ref.watch(isOfflineProvider);
    final lines = billingDetails(_document?['charge_breakdown']);
    final period = DateTime.tryParse(
      _document?['period_date']?.toString() ?? '',
    );
    final controls = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (account)
          Text(
            widget.accountTitle ?? 'ЛС №${widget.accountId}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
        if (account) ...[
          if (period != null)
            IosSectionHeader('Начисления · ${formatMonthYearRu(period)}'),
          if (lines.isEmpty)
            const Text('В последнем документе нет расшифровок начислений.'),
          for (final line in lines.values) ChargeBreakdownCard(line),
        ],
        const SizedBox(height: 12),
        Text(
          account
              ? 'Индивидуальный режим имеет приоритет над настройками дома и организации.'
              : 'Домовые правила имеют приоритет над общими. Для ХВС, электроэнергии, газа и стоков сначала подключите дополнительные услуги к счетам.',
        ),
        if (offline)
          const Text('Создание версии доступно при подключении к серверу.'),
        if (canCreate && !offline)
          for (final e in resourceRuleKinds.entries)
            if (!account || e.key == 'policy')
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.add),
                  label: Text(e.value),
                  onPressed: () => _create(e.key),
                ),
              ),
        const SizedBox(height: 18),
      ],
    );
    final split = MediaQuery.sizeOf(context).width >= 960;
    final history = ListView.builder(
      primary: false,
      padding: const EdgeInsets.all(14),
      itemCount: _rules.length + 1,
      itemBuilder: (_, i) => i > 0
          ? _rule(_rules[i - 1])
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!split) controls,
                const IosSectionHeader('Версии правил'),
                if (_rules.isEmpty) const Text('Правила ещё не заданы.'),
              ],
            ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(account ? 'Расчёт по счёту' : 'Тарифы и нормативы'),
        actions: [
          const AccountantHelpButton(AccountantTopic.tariffs),
          IconButton(
            onPressed: _load,
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: SingleChildScrollView(
                child: IosEmptyState(
                  icon: Icons.error_outline,
                  iconColor: AppTheme.red(context),
                  title: 'Не удалось получить правила',
                  subtitle: _error!,
                  action: TextButton(
                    onPressed: _load,
                    child: const Text('Повторить'),
                  ),
                ),
              ),
            )
          : split
          ? Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    primary: false,
                    padding: const EdgeInsets.all(14),
                    child: controls,
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(child: history),
              ],
            )
          : history,
    );
  }
}
