import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/meter_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../services/base_api_service.dart';
import '../services/permission_service.dart';
import '../services/resource_billing_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/charge_breakdown.dart';
import '../widgets/ios_ui.dart';
import '../widgets/month_year_picker_dialog.dart';
import '../widgets/skipped_charges_report.dart';
import 'accountant_help_screen.dart';
import 'account_details_screen.dart';
import 'meters/meter_bulk_readings_screen.dart';

/// Только явное подтверждение превращает предварительный расчёт в проводки.
class ChargePreviewScreen extends ConsumerStatefulWidget {
  final BillingRow selection;
  final String scope;
  final ValueChanged<ChargePreview>? onLoaded;
  const ChargePreviewScreen({
    super.key,
    required this.selection,
    required this.scope,
    this.onLoaded,
  });

  @override
  ConsumerState<ChargePreviewScreen> createState() =>
      _ChargePreviewScreenState();
}

class _ChargePreviewScreenState extends ConsumerState<ChargePreviewScreen>
    with RealtimeScreenMixin<ChargePreviewScreen> {
  ChargePreview? _preview;
  String? _error;
  bool _saving = false, _stale = false, _loading = false;

  bool get _single => widget.selection['account_id'] != null;
  DateTime get _period => DateTime.parse(widget.selection['period_date']);

  @override
  void initState() {
    super.initState();
    subscribeRealtime(
      const {
        'meter',
        'meter_value',
        'account',
        'tariff',
        'extra_service',
        'account_extra_service',
        'payment_document',
        'billing_period',
      },
      where: (e) =>
          widget.selection['location_id'] == null ||
          e.locationId == null ||
          e.locationId == widget.selection['location_id'],
      onEvents: (_) {
        if (!_saving && _preview != null) setState(() => _stale = true);
      },
    );
    _load();
  }

  Future<void> _load({bool readyOnly = false}) async {
    if (_loading || _saving) return;
    if (readyOnly && (_stale || _preview?.canPreviewReady != true)) return;
    final selection = {...widget.selection, if (readyOnly) 'ready_only': true};
    final priorRevision = _preview?.revision;
    setState(() {
      _loading = true;
      _error = null;
      _preview = null;
      _stale = false;
    });
    try {
      final result = await ResourceBillingService(
        ref.read(dioProvider),
      ).preview(selection);
      if (!mounted) return;
      if (readyOnly && priorRevision == result.revision) {
        throw const FormatException();
      }
      _preview = result;
      // Частичный расчёт подтверждается только здесь и никогда не становится
      // подготовленной командой обычного запуска в BillingScreen.
      if (!result.readyOnly) widget.onLoaded?.call(result);
    } catch (e) {
      if (mounted) _error = ErrorMessageMapper.map(e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _apply() async {
    final preview = _preview;
    if (preview == null || !preview.canApply || _stale || _saving) return;
    setState(() => _saving = true);
    try {
      final result = await ResourceBillingService(
        ref.read(dioProvider),
      ).apply(preview.toCommand());
      if (mounted) Navigator.pop(context, result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorMessageMapper.map(e);
        _stale = true;
        _saving = false;
      });
    }
  }

  Future<void> _open(Widget page) async {
    if (_saving) return;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) await _load();
  }

  // При общедомовом распределении одна замена показания затрагивает соседей.
  // У дома собственный предпросмотр, ревизия и явное подтверждение.
  Future<void> _previewHouse(int location, String resource) async {
    final result = await Navigator.of(context).push<BillingRow>(
      MaterialPageRoute(
        builder: (_) => ChargePreviewScreen(
          selection: billingSelection(
            month: _period,
            locationId: location,
            resource: resource,
          ),
          scope: 'Дом №$location · ${MeterUiHelper.resourceLabel(resource)}',
        ),
      ),
    );
    if (mounted && result != null) Navigator.pop(context, result);
  }

  Widget _issue(BillingRow issue, bool error) {
    final id = issue['account_id'];
    final label = 'ЛС ${issue['account_number'] ?? id}';
    final location = issue['location_id'];
    final permissions = ref.watch(permissionStateProvider);
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      tintColor: error ? AppTheme.red(context) : AppTheme.orange(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              if (location != null) 'Дом №$location',
              if (id != null) label,
              if (error) 'Ошибка' else 'Предупреждение',
            ].join(' · '),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          Text(issue['message']?.toString() ?? 'Проверьте исходные данные'),
          Wrap(
            children: [
              if (id is int &&
                  permissions.hasPermission(PermissionKey.accountRead))
                TextButton(
                  onPressed: () => _open(
                    AccountDetailsScreen(accountId: id, accountTitle: label),
                  ),
                  child: const Text('Открыть ЛС'),
                ),
              if (location is int &&
                  permissions.hasPermission(PermissionKey.meterRead))
                TextButton(
                  onPressed: () => _open(
                    MeterBulkReadingsScreen(
                      initialLocationId: location,
                      initialPeriod: _period,
                      initialScope: 'all',
                      fromChargePreview: true,
                    ),
                  ),
                  child: const Text('Ведомость'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _summary(ChargePreview preview) {
    final data = preview.data;
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${formatMonthYearRu(_period)} · ${widget.scope}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Text(
            billingNumber(
              data['payable_exact'] ?? data['total_exact'],
              money: true,
            ),
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          if (preview.chargeChange case final change?) Text(change),
          if (data['recalc_exact'] != null)
            Text(
              'Начислено ${billingNumber(data['total_exact'], money: true)} · '
              'Перерасчёт ${billingNumber(data['recalc_exact'], money: true)}',
            ),
          Text(
            'Лицевых счетов ${data['accounts_processed']} · Начислений ${data['charges_made']}',
          ),
          if (preview.readyOnly)
            Text(
              'Только готовые ЛС · ${data['accounts_processed']}',
              style: TextStyle(
                color: AppTheme.orange(context),
                fontWeight: FontWeight.w700,
              ),
            )
          else if (preview.canPreviewReady)
            Text('Готово ЛС · ${preview.readyCount}'),
          if (preview.readiness.isNotEmpty) Text(preview.readinessText),
          if (preview.errors.isNotEmpty || preview.warnings.isNotEmpty)
            Text(
              'Ошибок ${preview.errors.length} · Предупреждений ${preview.warnings.length}',
            ),
          SkippedChargesReport(data),
          const Divider(),
          Text(
            preview.canPreviewReady
                ? 'Документы не изменены. Можно проверить готовые счета отдельно. При общем балансе пропускается весь связанный дом.'
                : preview.readyOnly && preview.canApply
                ? 'Суммы пересчитаны для готовых счетов. Пропущенные счета останутся без изменений.'
                : _single && data['house_required'] == true
                ? 'Этот расход влияет на другие счета. Нужен отдельный расчёт по дому.'
                : preview.errors.isNotEmpty
                ? 'Исправьте ошибки и обновите расчёт. Документы не изменены.'
                : !preview.canApply
                ? 'Нет начислений для записи.'
                : _single
                ? 'Обновятся только расчёты по ресурсам этого счёта. Платёж не проводится.'
                : widget.selection['resource_only'] == true
                ? 'Обновятся только расчёты по ресурсам дома. Оплаты сохранятся.'
                : 'После подтверждения суммы выбранных услуг будут заменены. Оплаты сохранятся.',
          ),
        ],
      ),
    );
  }

  Widget _group(BillingRow group) {
    final counts = group['counts'] as Map? ?? {};
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${group['location_name'] ?? 'Дом №${group['location_id']}'} · ${chargeLabel(group)}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          Text(billingNumber(group['total'], money: true)),
          Text(
            [
              for (final e in counts.entries)
                '${billingModeLabel(e.key)} ${e.value}',
            ].join(' · '),
          ),
          if (group['missing_percent'] != null)
            Text(
              'Без показаний ИПУ ${billingNumber(group['missing_percent'])}%',
            ),
        ],
      ),
    );
  }

  Widget _body(ChargePreview preview) {
    final issues = [
      for (final issue in preview.errors) (issue, true),
      for (final issue in preview.warnings) (issue, false),
    ];
    final left = <Widget>[
      SliverToBoxAdapter(child: _summary(preview)),
      SliverList.builder(
        itemCount: issues.length,
        itemBuilder: (_, i) => _issue(issues[i].$1, issues[i].$2),
      ),
      if (!_single)
        SliverList.builder(
          itemCount: preview.groups.length,
          itemBuilder: (_, i) => _group(preview.groups[i]),
        ),
    ];
    final right = <Widget>[
      if (preview.lines.isNotEmpty)
        const SliverToBoxAdapter(
          child: IosSectionHeader('Расшифровка по услугам'),
        ),
      SliverList.builder(
        itemCount: preview.lines.length,
        itemBuilder: (_, i) =>
            ChargeBreakdownCard(preview.lines[i], includeAccount: !_single),
      ),
    ];
    Widget pane(List<Widget> slivers) => CustomScrollView(
      primary: false,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.all(12),
          sliver: SliverMainAxisGroup(slivers: slivers),
        ),
      ],
    );
    if (MediaQuery.sizeOf(context).width < 960 || preview.lines.isEmpty) {
      return pane([...left, ...right]);
    }
    return Row(
      children: [
        Expanded(child: pane(left)),
        const VerticalDivider(width: 1),
        Expanded(child: pane(right)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final canCreate = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.accountCreate);
    final offline = ref.watch(isOfflineProvider);
    final house = preview?.data['location_id'];
    final resource = widget.selection['resource'];
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Предпросмотр расчёта'),
          actions: [
            if (!_saving) const AccountantHelpButton(AccountantTopic.billing),
            IconButton(
              onPressed: offline || _loading || _saving ? null : _load,
              tooltip: 'Обновить расчёт',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : preview == null
            ? Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Text(_error ?? 'Нет данных'),
                ),
              )
            : AbsorbPointer(absorbing: _saving, child: _body(preview)),
        bottomNavigationBar: preview == null
            ? null
            : SafeArea(
                minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_stale || offline)
                      Text(
                        offline
                            ? ErrorMessageMapper.noInternet
                            : _error ??
                                  'Исходные данные изменились. Обновите расчёт.',
                        style: TextStyle(color: AppTheme.red(context)),
                      ),
                    if (!_stale &&
                        canCreate &&
                        _single &&
                        preview.data['house_required'] == true &&
                        house is int &&
                        house > 0 &&
                        resource is String)
                      FilledButton.icon(
                        onPressed: offline
                            ? null
                            : () => _previewHouse(house, resource),
                        icon: const Icon(Icons.apartment),
                        label: const Text('Проверить расчёт по дому'),
                      ),
                    if (!_stale && canCreate && preview.canPreviewReady)
                      FilledButton.icon(
                        onPressed: offline
                            ? null
                            : () => _load(readyOnly: true),
                        icon: const Icon(Icons.preview_outlined),
                        label: const Text('Проверить готовые ЛС'),
                      ),
                    if (preview.readyOnly && !_saving && !_stale)
                      TextButton(
                        onPressed: offline ? null : _load,
                        child: const Text('Вернуться ко всем ЛС'),
                      ),
                    if (_stale || _saving || canCreate && preview.canApply)
                      FilledButton.icon(
                        onPressed: offline || _saving
                            ? null
                            : _stale
                            ? _load
                            : _apply,
                        icon: Icon(_stale ? Icons.refresh : Icons.check),
                        label: Text(
                          _saving
                              ? 'Сохранение…'
                              : _stale
                              ? 'Обновить расчёт'
                              : preview.readyOnly
                              ? 'Провести готовые ЛС'
                              : _single
                              ? 'Обновить начисление ЛС'
                              : 'Подтвердить начисление',
                        ),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}
