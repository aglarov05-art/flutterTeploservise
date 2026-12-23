/// Карточка приборов учёта квартиры (ИПУ) для окна кассы (`CashierDetailScreen`).
///
/// Имеет собственное состояние и собственную подписку [RealtimeScreenMixin]
/// на `{'meter', 'meter_value'}` по `accountId` — обновления показаний по WebSocket
/// обновляют ТОЛЬКО эту карточку и чип шапки через [onSummaryChanged],
/// не вызывая перестройку формы оплаты и не сбрасывая введённые кассиром суммы.
library;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/meter_models.dart';
import '../../providers/meter_providers.dart';
import '../../services/meter_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../utils/app_theme.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/meters/meter_help_sheet.dart';
import '../../widgets/meters/meter_lifecycle_dialogs.dart';
import '../../widgets/meters/meter_reading_sheet.dart';
import '../../widgets/meters/meter_verification_badge.dart';

class CashierMetersCard extends ConsumerStatefulWidget {
  final int accountId;
  final int? locationId;
  final String? accountNumber;
  final bool canWrite;
  final bool canAddReadings;
  final bool initiallyExpanded;
  final ValueNotifier<int>? expandTrigger;
  final ValueChanged<AccountMetersChipSummary?>? onSummaryChanged;
  final ValueChanged<MeterValueModel>? onReadingSaved;

  const CashierMetersCard({
    super.key,
    required this.accountId,
    this.locationId,
    this.accountNumber,
    this.canWrite = false,
    this.canAddReadings = false,
    this.initiallyExpanded = true,
    this.expandTrigger,
    this.onSummaryChanged,
    this.onReadingSaved,
  });

  @override
  ConsumerState<CashierMetersCard> createState() => _CashierMetersCardState();
}

class _CashierMetersCardState extends ConsumerState<CashierMetersCard>
    with RealtimeScreenMixin<CashierMetersCard> {
  AccountMetersSummary? _summary;
  bool _loading = true;
  String? _error;
  bool _hiddenOnUnsupported = false;
  late bool _expanded;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
    widget.expandTrigger?.addListener(_onExpandTriggered);
    _load();

    subscribeRealtime(
      const {'meter', 'meter_value'},
      readsFromServer: true,
      where: _matchesAccount,
      onEvents: (_) => _load(silent: true),
    );
  }

  @override
  void didUpdateWidget(covariant CashierMetersCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expandTrigger != widget.expandTrigger) {
      oldWidget.expandTrigger?.removeListener(_onExpandTriggered);
      widget.expandTrigger?.addListener(_onExpandTriggered);
    }
    if (oldWidget.accountId != widget.accountId) {
      _summary = null;
      _hiddenOnUnsupported = false;
      _load();
    }
  }

  @override
  void dispose() {
    widget.expandTrigger?.removeListener(_onExpandTriggered);
    super.dispose();
  }

  void _onExpandTriggered() {
    if (mounted && !_expanded) {
      setState(() => _expanded = true);
    }
  }

  bool _matchesAccount(RealtimeDomainEvent e) {
    if (affectsMeterAccount(e, widget.accountId)) return true;
    final known = _summary?.items;
    if (known != null && known.any((m) => affectsMeter(e, m.id))) return true;
    return false;
  }

  void _notifySummary(AccountMetersSummary? summary) {
    final cb = widget.onSummaryChanged;
    if (cb == null) return;
    if (summary == null) {
      cb(null);
    } else {
      cb(
        AccountMetersChipSummary(
          total: summary.total,
          expiredCount: summary.expiredCount,
          expiringCount: summary.expiringCount,
        ),
      );
    }
  }

  Future<void> _load({bool silent = false}) async {
    final seq = ++_loadSeq;
    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final service = ref.read(meterServiceProvider);
      final summary = await service.getByAccount(widget.accountId);
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _summary = summary;
        _loading = false;
        _error = null;
        _hiddenOnUnsupported = false;
      });
      _notifySummary(summary);
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      // 403/404 не должны ломать рабочее место кассира (или старые мок-тесты).
      if (e is DioException) {
        final code = e.response?.statusCode;
        if (code == 404 || code == 403) {
          setState(() {
            _summary = null;
            _loading = false;
            _error = null;
            _hiddenOnUnsupported = true;
          });
          _notifySummary(null);
          return;
        }
      }
      if (silent && _summary != null) return;
      setState(() {
        _loading = false;
        _error = extractMeterError(e).message;
      });
    }
  }

  Future<void> _openReadingSheet(MeterModel meter) async {
    final saved = await showMeterReadingSheet(
      context,
      meter: meter,
      source: 'cashier',
    );
    if (saved != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Показание по ПУ № ${meter.serialNumber} сохранено '
            '(${saved.formatValuesSummary(tariffCount: meter.tariffCount)})',
          ),
          backgroundColor: AppTheme.green(context),
        ),
      );
      widget.onReadingSaved?.call(saved);
      await _load(silent: true);
    }
  }

  Future<void> _openQuickCreate() async {
    final created = await showQuickCreateMeterSheet(
      context,
      accountId: widget.accountId,
      locationId: widget.locationId ?? _summary?.locationId,
      accountNumber: widget.accountNumber ?? _summary?.accountNumber,
    );
    if (created != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Добавлен прибор учёта № ${created.serialNumber}'),
          backgroundColor: AppTheme.green(context),
        ),
      );
      await _load(silent: true);
    }
  }

  Future<void> _openVerify(MeterModel meter) async {
    final res = await showVerifyMeterDialog(context, meter: meter);
    if (res != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Поверка ПУ № ${meter.serialNumber} зафиксирована'
            '${res.meter.nextVerificationDate != null ? ' до ${MeterUiHelper.formatIsoDateRu(res.meter.nextVerificationDate)}' : ''}',
          ),
          backgroundColor: AppTheme.green(context),
        ),
      );
      await _load(silent: true);
    }
  }

  Future<void> _openReplace(MeterModel meter) async {
    final res = await showReplaceMeterDialog(context, meter: meter);
    if (res != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'ПУ № ${meter.serialNumber} заменён на № ${res.newMeter.serialNumber}',
          ),
          backgroundColor: AppTheme.green(context),
        ),
      );
      await _load(silent: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_hiddenOnUnsupported) {
      return const SizedBox.shrink();
    }

    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final items = _summary?.items ?? const <MeterModel>[];
    final alertCount = _summary?.verificationAlertCount ?? 0;
    final loaded = !_loading && _error == null;
    final showReadingsHelp = loaded &&
        widget.canAddReadings &&
        items.any((meter) => meter.isActive);
    final helpLabel = showReadingsHelp
        ? 'Как внести показания'
        : loaded && items.isEmpty && widget.canWrite
            ? 'Как добавить ИПУ'
            : 'Счётчики и поверка';

    return IosGlassCard(
      key: const Key('cashier_meters_card'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // ── Шапка карточки ──
          InkWell(
            key: const Key('cashier_meters_header_toggle'),
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(10),
            child: Row(
              children: [
                IosSquircleIcon(
                  icon: Icons.speed_rounded,
                  color: accent,
                  size: 30,
                  soft: true,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Row(
                    children: [
                      const Flexible(
                        child: Text(
                          'Приборы учёта',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (_summary != null) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: accent.withAlpha(24),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${_summary!.total}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                        ),
                      ],
                      if (alertCount > 0) ...[
                        const SizedBox(width: 6),
                        Icon(
                          Icons.warning_amber_rounded,
                          size: 16,
                          color: (_summary?.expiredCount ?? 0) > 0
                              ? red
                              : orange,
                        ),
                      ],
                    ],
                  ),
                ),
                if (widget.canWrite)
                  TextButton.icon(
                    key: const Key('cashier_meters_add_btn'),
                    onPressed: _openQuickCreate,
                    icon: const Icon(Icons.add_rounded, size: 16),
                    label: const Text('ИПУ', semanticsLabel: 'Добавить ИПУ'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                      textStyle: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 20,
                  color: cs.onSurface.withAlpha(150),
                ),
              ],
            ),
          ),

          if (_expanded) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('meter_help_btn'),
                onPressed: () => showMeterHelpSheet(
                  context,
                  initialSection: showReadingsHelp
                      ? MeterHelpSection.readings
                      : MeterHelpSection.meters,
                ),
                style: TextButton.styleFrom(
                  foregroundColor: accent,
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                icon: const Icon(Icons.help_outline_rounded, size: 16),
                label: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(helpLabel),
                    if (showReadingsHelp)
                      const MeterFieldHint(
                        'Сумма оплаты не сбрасывается.',
                        padding: EdgeInsets.zero,
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else if (_error != null)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _error!,
                      style: TextStyle(fontSize: 12.5, color: red),
                    ),
                  ),
                  TextButton(
                    onPressed: _load,
                    child: const Text('Повторить'),
                  ),
                ],
              )
            else if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  'У лицевого счёта нет активных приборов учёта.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: cs.onSurface.withAlpha(140),
                  ),
                ),
              )
            else
              Column(
                children: [
                  for (int i = 0; i < items.length; i++) ...[
                    _buildMeterRow(context, items[i]),
                    if (i < items.length - 1)
                      Divider(
                        height: 14,
                        thickness: 0.75,
                        color: cs.onSurface.withAlpha(18),
                      ),
                  ],
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildMeterRow(BuildContext context, MeterModel meter) {
    final cs = Theme.of(context).colorScheme;
    final res = meter.primaryResource;
    final resCode = res?.resource ?? 'cold_water';
    final resColor = MeterUiHelper.resourceColor(resCode);
    final unit = res?.shortUnit ?? '';
    final latest = res?.latestValue;
    final tariffCount = res != null ? meter.effectiveTariffCountFor(res) : 1;

    final String readingLine;
    if (latest != null) {
      final valStr = latest.formatValuesSummary(tariffCount: tariffCount);
      final dateStr = MeterUiHelper.formatIsoDateRu(latest.readingDate);
      readingLine = '$valStr $unit · от $dateStr';
    } else if (res?.baseValueT1 != null) {
      readingLine =
          'База: ${MeterUiHelper.displayNumber(res!.baseValueT1)} $unit';
    } else {
      readingLine = 'Показаний ещё нет';
    }

    return Column(
      key: Key('cashier_meter_row_${meter.id}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IosSquircleIcon(
              icon: MeterUiHelper.resourceIcon(resCode),
              color: resColor,
              size: 32,
              soft: true,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          '${MeterUiHelper.resourceShortLabel(resCode)} · № ${meter.serialNumber}',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (meter.resources.length > 1) ...[
                        const SizedBox(width: 4),
                        Text(
                          '+${meter.resources.length - 1}',
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurface.withAlpha(140),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    readingLine,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: cs.onSurface.withAlpha(200),
                    ),
                  ),
                ],
              ),
            ),
            if (widget.canAddReadings && meter.isActive)
              FilledButton.tonal(
                key: Key('cashier_meter_add_reading_${meter.id}'),
                onPressed: () => _openReadingSheet(meter),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                child: const Text('Внести'),
              ),
            if (widget.canWrite && meter.isActive)
              PopupMenuButton<String>(
                key: Key('cashier_meter_actions_${meter.id}'),
                padding: EdgeInsets.zero,
                iconSize: 18,
                tooltip: 'Операции с ПУ',
                onSelected: (action) {
                  if (action == 'verify') {
                    _openVerify(meter);
                  } else if (action == 'replace') {
                    _openReplace(meter);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 'verify',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.verified_outlined, size: 18),
                      title: Text('Поверка'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'replace',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.swap_horiz_rounded, size: 18),
                      title: Text('Заменить ПУ'),
                    ),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            MeterVerificationBadge(
              status: meter.verificationStatus,
              daysLeft: meter.daysUntilVerification,
              nextVerificationDate: meter.nextVerificationDate,
              compact: true,
            ),
            MeterGisBadge(
              hasGisNumber: meter.hasGisNumber,
              gisSyncStatus: meter.gisSyncStatus,
              gisArchivePending: meter.gisArchivePending,
              compact: true,
            ),
          ],
        ),
      ],
    );
  }
}
