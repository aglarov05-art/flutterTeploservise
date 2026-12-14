/// Экран «Эффекты и KPI (Пилот)» Цифрового двойника котельных (Фаза 6, Слайд 12 PDF v2).
///
/// Стиль iOS 27.2.1 Liquid Glass, адаптивно для Mobile (`375×812`), Web, macOS и Windows (`1440×900+`).
/// 4 измеримых направления эффективности пилота:
/// 1. Мониторинг (MTTA / MTTR, ранние предупреждения, достоверность данных);
/// 2. Обращения жителей (доля подтверждённых, пост-контроль восстановления, рецидивы, SLA);
/// 3. Эксплуатация (подтверждённые сетевые vs внутридомовые/УК vs холостые выезды, % экономии);
/// 4. Энергоэффективность (отпуск Гкал, КПД, удельный газ/эл-во/вода, ₽ эффект).
///
/// Поддерживает выбор периода (`7 д | 30 д | Сезон`), разбивку по котельным и экспорт
/// в Excel (`.xlsx`) и PDF (`.pdf` с кириллицей) через [FileExportHelper].
///
/// 100% Web-совместим, 0 `dart:io`.
library;

import '../utils/error_message_mapper.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/telemetry_models.dart';
import '../services/file_export_helper.dart';
import '../providers/boiler_digital_twin_provider.dart';
import '../services/equipment_service.dart';
import '../services/telemetry_service.dart';
import '../utils/realtime_screen_mixin.dart';
import '../utils/app_theme.dart';
import '../widgets/boiler_house/digital_twin/twin_efficiency_tab.dart' show DailyEfficiencyChart;
import '../widgets/ios_ui.dart';

class DigitalTwinPilotKpiScreen extends ConsumerStatefulWidget {
  final int? boilerHouseId;
  final PilotKpiReportModel? initialReport;
  final void Function(int boilerHouseId, String address)? onOpenBoilerHouse;

  const DigitalTwinPilotKpiScreen({
    super.key,
    this.boilerHouseId,
    this.initialReport,
    this.onOpenBoilerHouse,
  });

  @override
  ConsumerState<DigitalTwinPilotKpiScreen> createState() =>
      _DigitalTwinPilotKpiScreenState();
}

class _DigitalTwinPilotKpiScreenState extends ConsumerState<DigitalTwinPilotKpiScreen>
    with RealtimeScreenMixin<DigitalTwinPilotKpiScreen> {
  String _period = '30d';
  PilotKpiReportModel? _report;
  bool _loading = false;
  bool _exportingXlsx = false;
  bool _exportingPdf = false;
  String? _error;

  static const _periods = <String, String>{
    '7d': '7 д',
    '30d': '30 д',
    'season': 'Сезон',
  };

  @override
  void initState() {
    super.initState();
    _report = widget.initialReport;
    if (widget.initialReport != null) {
      _period = widget.initialReport!.period;
    } else {
      Future.microtask(_load);
      subscribeRealtime(
        const {...twinEvents, 'incident'},
        where: (event) => widget.boilerHouseId == null || affectsBoilerHouse(event, widget.boilerHouseId!),
        readsFromServer: true,
        onEvents: (_) => _load(silent: true),
      );
    }
  }

  int _request = 0;

  Future<void> _load({bool silent = false}) async {
    if (!mounted || widget.initialReport != null) return;
    final request = ++_request;
    setState(() {
      if (!silent) _report = null;
      _loading = _report == null;
      _error = null;
    });
    try {
      final rep = await ref.read(telemetryServiceProvider).fetchPilotKpi(
            period: _period,
            boilerHouseId: widget.boilerHouseId,
          );
      if (mounted && request == _request) {
        setState(() {
          _report = rep;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted && request == _request) {
        setState(() {
          if (!silent || _report == null) _error = ErrorMessageMapper.map(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _exportXlsx() async {
    if (_exportingXlsx) return;
    setState(() => _exportingXlsx = true);
    try {
      final bytes = await ref.read(telemetryServiceProvider).downloadPilotKpiXlsx(
            period: _period,
            boilerHouseId: widget.boilerHouseId,
          );
      if (bytes.isNotEmpty) {
        await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: 'pilot_kpi_$_period.xlsx',
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка выгрузки Excel: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingXlsx = false);
    }
  }

  Future<void> _exportPdf() async {
    if (_exportingPdf) return;
    setState(() => _exportingPdf = true);
    try {
      final bytes = await ref.read(telemetryServiceProvider).downloadPilotKpiPdf(
            period: _period,
            boilerHouseId: widget.boilerHouseId,
          );
      if (bytes.isNotEmpty) {
        await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: 'pilot_kpi_$_period.pdf',
          mimeType: 'application/pdf',
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка выгрузки PDF: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingPdf = false);
    }
  }

  static String _formatRub(double rub, {bool signed = false}) {
    final absVal = rub.abs().round();
    final raw = absVal.toString();
    final buf = StringBuffer();
    for (int i = 0; i < raw.length; i++) {
      final revIdx = raw.length - i;
      if (i > 0 && revIdx % 3 == 0) buf.write('\u00A0');
      buf.write(raw[i]);
    }
    final sign = signed ? (rub > 0 ? '+' : (rub < 0 ? '−' : '')) : (rub < 0 ? '−' : '');
    return '$sign$buf ₽';
  }

  static String _fmtSlaMin(int? minutes) {
    if (minutes == null || minutes < 0) return '—';
    if (minutes < 60) return '$minutes мин';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return m > 0 ? '$h ч $m мин' : '$h ч';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final rep = _report;

    return Scaffold(
      key: const ValueKey('digital_twin_pilot_kpi_screen'),
      backgroundColor: Colors.transparent,
      extendBodyBehindAppBar: false,
      appBar: AppBar(
        title: const Text('Эффекты и KPI (Пилот)'),
        actions: [
          if (widget.initialReport == null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: IosCircleIconButton(
                key: const ValueKey('pilot_kpi_xlsx_btn'),
                icon: _exportingXlsx ? Icons.hourglass_top_rounded : Icons.table_view_rounded,
                iconColor: green,
                tooltip: 'Выгрузить Excel (.xlsx)',
                onPressed: _exportingXlsx ? null : _exportXlsx,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: IosCircleIconButton(
                key: const ValueKey('pilot_kpi_pdf_btn'),
                icon: _exportingPdf ? Icons.hourglass_top_rounded : Icons.picture_as_pdf_rounded,
                iconColor: red,
                tooltip: 'Выгрузить PDF (.pdf)',
                onPressed: _exportingPdf ? null : _exportPdf,
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 4, right: 12),
              child: IosCircleIconButton(
                icon: Icons.refresh_rounded,
                tooltip: 'Обновить KPI',
                onPressed: _loading ? null : _load,
              ),
            ),
          ],
        ],
      ),
      body: IosAmbientBackdrop(
        child: IosAdaptiveBody(
          maxWidth: 1280,
          useAmbientBackdrop: false,
          child: SafeArea(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                AppTheme.pageHorizontalPadding(MediaQuery.sizeOf(context).width),
                12,
                AppTheme.pageHorizontalPadding(MediaQuery.sizeOf(context).width),
                28,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isCompact = constraints.maxWidth < 680;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Шапка и выбор периода
                      _buildHeaderCard(
                        context,
                        rep: rep,
                        isCompact: isCompact,
                        accent: accent,
                        green: green,
                      ),
                      const SizedBox(height: 12),

                      if (_loading && rep == null)
                        const Padding(
                          padding: EdgeInsets.all(40),
                          child: Center(child: CircularProgressIndicator.adaptive()),
                        )
                      else if (_error != null && rep == null)
                        IosGlassCard(
                          child: IosEmptyState(
                            icon: Icons.analytics_outlined,
                            iconColor: red,
                            title: 'Не удалось загрузить KPI пилота',
                            subtitle: _error!,
                            action: FilledButton.tonalIcon(
                              onPressed: _load,
                              icon: const Icon(Icons.refresh_rounded, size: 17),
                              label: const Text('Повторить'),
                            ),
                          ),
                        )
                      else if (rep != null) ...[
                        // Executive Hero strip (4 главных эффекта пилота)
                        _buildHeroStrip(context, rep, accent, green, orange, red),
                        const SizedBox(height: 12),

                        // 4 блока пилотных KPI (2×2 равной высоты на Desktop, 1 колонка на Mobile)
                        _buildFourKpiBlocks(context, rep, accent, green, orange, red),

                        if (rep.efficiency.dailySeries.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          DailyEfficiencyChart(
                            key: const ValueKey('pilot_daily_series'),
                            series: rep.efficiency.dailySeries,
                          ),
                        ],
                        if (rep.byBoilerHouse.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          _buildBoilerHouseTableCard(
                            context,
                            rep,
                            isCompact: isCompact,
                            accent: accent,
                            green: green,
                            orange: orange,
                            red: red,
                            onSurface: onSurface,
                          ),
                        ],
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderCard(
    BuildContext context, {
    required PilotKpiReportModel? rep,
    required bool isCompact,
    required Color accent,
    required Color green,
  }) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;

    final titleRow = Row(
      children: [
        IosSquircleIcon(
          icon: Icons.analytics_rounded,
          color: accent,
          size: 38,
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Измеримые эффекты Цифрового двойника',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.25,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                rep != null
                    ? 'Подключено котельных: ${rep.connectedBoilerHousesCount} из ${rep.boilerHousesCount}'
                    : 'Мониторинг · Обращения · Эксплуатация · Энергоэффективность',
                style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.60)),
              ),
            ],
          ),
        ),
      ],
    );

    final periodControl = ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: isCompact ? 0 : 210,
        maxWidth: isCompact ? double.infinity : 250,
      ),
      child: _PilotKeyedSegmentedControl(
        segments: _periods,
        selected: _period,
        onChanged: (code) {
          HapticFeedback.selectionClick();
          setState(() => _period = code);
          _load();
        },
      ),
    );

    return IosGlassCard(
      padding: EdgeInsets.all(isCompact ? 12 : 14),
      child: isCompact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                titleRow,
                const SizedBox(height: 10),
                periodControl,
              ],
            )
          : Row(
              children: [
                Expanded(child: titleRow),
                const SizedBox(width: 14),
                periodControl,
              ],
            ),
    );
  }

  Widget _buildHeroStrip(
    BuildContext context,
    PilotKpiReportModel rep,
    Color accent,
    Color green,
    Color orange,
    Color red,
  ) {
    final coveragePct = rep.boilerHousesCount > 0
        ? (rep.connectedBoilerHousesCount / rep.boilerHousesCount) * 100.0
        : 0.0;
    final financial = rep.efficiency.hasFinancialData;
    final overrun = rep.efficiency.totalOverrunRub;
    final finColor = !financial || overrun == 0 ? accent : (overrun > 0 ? red : green);
    final finTitle = !financial || overrun == 0
        ? 'Эффект к норме'
        : (overrun > 0 ? 'Перерасход к норме' : 'Экономия к норме');

    final tiles = [
      _PilotHeroTile(
        icon: Icons.hub_rounded,
        color: accent,
        label: 'Охват пилота',
        value: '${rep.connectedBoilerHousesCount} / ${rep.boilerHousesCount}',
        sub: '${TelemetryFormat.numRu(coveragePct, decimals: 0)}% подключено',
      ),
      _PilotHeroTile(
        icon: Icons.speed_rounded,
        color: orange,
        label: 'Реакция (MTTA)',
        value: TelemetryFormat.durationRu(rep.monitoring.avgMttaSeconds),
        sub: 'Достоверность ${rep.monitoring.avgDataQualityScore != null ? '${TelemetryFormat.numRu(rep.monitoring.avgDataQualityScore)}%' : '—'}',
      ),
      _PilotHeroTile(
        icon: Icons.engineering_rounded,
        color: green,
        label: 'Экономия выездов',
        value: '${TelemetryFormat.numRu(rep.operations.avoidedFalseVisitsPct)}%',
        sub: 'Восст. OK: ${TelemetryFormat.numRu(rep.appeals.verifiedRecoveryPct)}%',
      ),
      _PilotHeroTile(
        icon: Icons.savings_rounded,
        color: finColor,
        label: finTitle,
        value: rep.efficiency.hasFinancialData ? _formatRub(rep.efficiency.totalOverrunRub, signed: true) : '—',
        sub: 'КПД ${rep.efficiency.weightedEfficiencyPct != null ? '${TelemetryFormat.numRu(rep.efficiency.weightedEfficiencyPct)}%' : '—'}',
      ),
    ];

    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth >= 900 ? 4 : 2;
        if (cols == 4) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (int i = 0; i < tiles.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(child: tiles[i]),
                ],
              ],
            ),
          );
        }
        return Column(
          children: [
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: tiles[0]),
                  const SizedBox(width: 8),
                  Expanded(child: tiles[1]),
                ],
              ),
            ),
            const SizedBox(height: 8),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: tiles[2]),
                  const SizedBox(width: 8),
                  Expanded(child: tiles[3]),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildFourKpiBlocks(
    BuildContext context,
    PilotKpiReportModel rep,
    Color accent,
    Color green,
    Color orange,
    Color red,
  ) {
    final cards = [
      _KpiSectionCard(
        key: const ValueKey('pilot_block_monitoring'),
        icon: Icons.radar_rounded,
        color: accent,
        title: '1. Мониторинг и скорость реакции',
        rows: [
          (
            'События / предупреждения / ранние',
            '${rep.monitoring.totalEvents} / ${rep.monitoring.warningsCount ?? '—'} / ${rep.monitoring.earlyWarningsCount}',
          ),
          (
            'Аварии / Критические / Эскалации',
            '${rep.monitoring.alarmsCount} / ${rep.monitoring.criticalsCount} / ${rep.monitoring.escalatedCount}',
          ),
          (
            'Среднее время реакции (MTTA)',
            TelemetryFormat.durationRu(rep.monitoring.avgMttaSeconds),
          ),
          (
            'Среднее устранение (MTTR)',
            TelemetryFormat.durationRu(rep.monitoring.avgMttrSeconds),
          ),
          (
            'Индекс достоверности данных',
            rep.monitoring.avgDataQualityScore != null
                ? '${TelemetryFormat.numRu(rep.monitoring.avgDataQualityScore)}%'
                : '—',
          ),
        ],
      ),
      _KpiSectionCard(
        key: const ValueKey('pilot_block_appeals'),
        icon: Icons.forum_rounded,
        color: orange,
        title: '2. Обращения жителей и пост-контроль',
        rows: [
          ('Всего обращений за период', '${rep.appeals.totalAppeals}'),
          (
            'Подтверждено данными котельной',
            '${rep.appeals.confirmedCount} (${TelemetryFormat.numRu(rep.appeals.confirmedPct)}%)',
          ),
          (
            'Не подтверждено (параметры в норме)',
            '${rep.appeals.notConfirmedCount} (${TelemetryFormat.numRu(rep.appeals.notConfirmedPct)}%)',
          ),
          (
            'Восстановление OK / Рецидивы',
            '${rep.appeals.verifiedRecoveryCount} (${TelemetryFormat.numRu(rep.appeals.verifiedRecoveryPct)}%) / ${rep.appeals.relapseCount} ${rep.appeals.relapsePct != null ? '(${TelemetryFormat.numRu(rep.appeals.relapsePct)}%)' : ''}',
          ),
          (
            'Средний SLA реакции / устранения',
            '${_fmtSlaMin(rep.appeals.avgResponseSlaMinutes)} / ${_fmtSlaMin(rep.appeals.avgResolutionSlaMinutes)}',
          ),
        ],
      ),
      _KpiSectionCard(
        key: const ValueKey('pilot_block_operations'),
        icon: Icons.engineering_rounded,
        color: green,
        title: '3. Эксплуатация и выезды бригад',
        rows: [
          ('Подтверждённые сетевые выезды', '${rep.operations.confirmedNetworkDispatches}'),
          ('Перенаправлено во внутридомовые / УК', '${rep.operations.inHouseUkDispatches}'),
          ('Выявлено холостых выездов', '${rep.operations.falseCallsCount}'),
          ('Ожидают классификации', '${rep.operations.pendingDispatches}'),
          (
            'Экономия холостых выездов',
            '${TelemetryFormat.numRu(rep.operations.avoidedFalseVisitsPct)}%',
          ),
        ],
      ),
      _KpiSectionCard(
        key: const ValueKey('pilot_block_efficiency'),
        icon: Icons.bolt_rounded,
        color: !rep.efficiency.hasFinancialData ? accent : (rep.efficiency.totalOverrunRub > 0 ? red : green),
        title: '4. Энергоэффективность на 1 Гкал',
        rows: [
          (
            'Отпущено тепла за период',
            rep.efficiency.hasData ? '${TelemetryFormat.numRu(rep.efficiency.totalHeatGcal, decimals: 2)} Гкал' : '—',
          ),
          (
            'Взвешенный КПД котельных',
            rep.efficiency.weightedEfficiencyPct != null
                ? '${TelemetryFormat.numRu(rep.efficiency.weightedEfficiencyPct)}%'
                : '—',
          ),
          (
            'Удельный газ',
            rep.efficiency.avgSpecificGasM3Gcal != null
                ? '${TelemetryFormat.numRu(rep.efficiency.avgSpecificGasM3Gcal)} м³ (${TelemetryFormat.numRu(rep.efficiency.avgSpecificGasKgceGcal)} кг у.т.)'
                : '—',
          ),
          (
            'Удельная эл-энергия / Вода',
            '${rep.efficiency.avgSpecificElectricKwhGcal != null ? '${TelemetryFormat.numRu(rep.efficiency.avgSpecificElectricKwhGcal, decimals: 2)} кВт·ч' : '—'} / ${rep.efficiency.avgSpecificWaterM3Gcal != null ? '${TelemetryFormat.numRu(rep.efficiency.avgSpecificWaterM3Gcal, decimals: 2)} м³' : '—'}',
          ),
          (
            'Финансовый итог к нормативам',
            rep.efficiency.hasFinancialData ? _formatRub(rep.efficiency.totalOverrunRub, signed: true) : '—',
          ),
        ],
      ),
    ];

    return LayoutBuilder(
      builder: (ctx, box) {
        final twoCols = box.maxWidth >= 700;
        if (!twoCols) {
          return Column(
            children: [
              for (int i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                cards[i],
              ],
            ],
          );
        }
        return Column(
          children: [
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: cards[0]),
                  const SizedBox(width: 10),
                  Expanded(child: cards[1]),
                ],
              ),
            ),
            const SizedBox(height: 10),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: cards[2]),
                  const SizedBox(width: 10),
                  Expanded(child: cards[3]),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildBoilerHouseTableCard(
    BuildContext context,
    PilotKpiReportModel rep, {
    required bool isCompact,
    required Color accent,
    required Color green,
    required Color orange,
    required Color red,
    required Color onSurface,
  }) {
    final theme = Theme.of(context);
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.apartment_rounded,
                color: accent,
                size: 30,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Сводка по котельным',
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              IosStatusPill(label: '${rep.byBoilerHouse.length}', color: accent),
            ],
          ),
          const SizedBox(height: 10),
          if (!isCompact)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: Text(
                      'КОТЕЛЬНАЯ',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: onSurface.withValues(alpha: 0.52),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'ЭТАП / DQ',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: onSurface.withValues(alpha: 0.52),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'СОБЫТИЯ',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: onSurface.withValues(alpha: 0.52),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'ОБРАЩЕНИЯ',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: onSurface.withValues(alpha: 0.52),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'КПД / ГАЗ\nЭЛ-ВО / ВОДА',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: onSurface.withValues(alpha: 0.52),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'ЭФФЕКТ, ₽',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: onSurface.withValues(alpha: 0.52),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          for (int i = 0; i < rep.byBoilerHouse.length; i++) ...[
            if (i > 0) Divider(height: 12, color: onSurface.withValues(alpha: 0.08)),
            _BoilerHouseKpiRow(
              row: rep.byBoilerHouse[i],
              isCompact: isCompact,
              accent: accent,
              green: green,
              orange: orange,
              red: red,
              formatRub: (v) => _formatRub(v, signed: true),
              onTap: widget.onOpenBoilerHouse != null
                  ? () => widget.onOpenBoilerHouse!(
                        rep.byBoilerHouse[i].boilerHouseId,
                        rep.byBoilerHouse[i].address,
                      )
                  : null,
            ),
          ],
        ],
      ),
    );
  }
}

class _PilotKeyedSegmentedControl extends StatelessWidget {
  final Map<String, String> segments;
  final String selected;
  final ValueChanged<String> onChanged;

  const _PilotKeyedSegmentedControl({
    required this.segments,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withAlpha(13) : Colors.black.withAlpha(12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.glassBorder(context), width: 0.7),
      ),
      child: Row(
        children: segments.entries.map((e) {
          final active = e.key == selected;
          return Expanded(
            child: GestureDetector(
              key: ValueKey('pilot_period_${e.key}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => onChanged(e.key),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
                decoration: BoxDecoration(
                  color: active
                      ? (isDark ? AppTheme.quaternaryDarkBackground : Colors.white)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                  border: active && isDark
                      ? Border.all(color: Colors.white.withAlpha(24), width: 0.75)
                      : null,
                  boxShadow: active && !isDark
                      ? [
                          BoxShadow(
                            color: Colors.black.withAlpha(18),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                alignment: Alignment.center,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    e.value,
                    maxLines: 1,
                    style: TextStyle(
                      color: active ? onSurface : onSurface.withAlpha(145),
                      fontSize: 12.5,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

class _PilotHeroTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String value;
  final String sub;

  const _PilotHeroTile({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
    required this.sub,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              IosSquircleIcon(icon: icon, color: color, size: 28, iconSize: 15),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: onSurface.withValues(alpha: 0.62),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w900,
              color: color,
              letterSpacing: -0.3,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: onSurface.withValues(alpha: 0.58),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _KpiSectionCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final List<(String, String)> rows;

  const _KpiSectionCard({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.rows,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(icon: icon, color: color, size: 30, iconSize: 16),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (int i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 12, color: onSurface.withValues(alpha: 0.06)),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    rows[i].$1,
                    style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.66)),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    rows[i].$2,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: onSurface,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _BoilerHouseKpiRow extends StatelessWidget {
  final PilotKpiBoilerHouseRowModel row;
  final bool isCompact;
  final Color accent;
  final Color green;
  final Color orange;
  final Color red;
  final String Function(double) formatRub;
  final VoidCallback? onTap;

  const _BoilerHouseKpiRow({
    required this.row,
    required this.isCompact,
    required this.accent,
    required this.green,
    required this.orange,
    required this.red,
    required this.formatRub,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final dqColor = row.dataQualityScore >= 85
        ? green
        : (row.dataQualityScore >= 60 ? orange : onSurface.withValues(alpha: 0.55));
    final overColor = row.overrunRub > 0 ? red : (row.overrunRub < 0 ? green : onSurface);

    if (isCompact) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      row.address,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                  if (onTap != null)
                    Icon(Icons.chevron_right_rounded, size: 18, color: onSurface.withAlpha(90)),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  IosStatusPill(
                    label: 'Этап ${row.commissioningStage}/4 · DQ ${row.dataQualityScore}%',
                    color: dqColor,
                    showDot: true,
                  ),
                  if (row.hasFinancialData && row.overrunRub != 0)
                    IosStatusPill(
                      label: formatRub(row.overrunRub),
                      color: overColor,
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  Text('Событий: ${row.eventsCount}',
                      style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.7))),
                  Text(
                    'Обращений: ${row.appealsCount} (${TelemetryFormat.numRu(row.appealsConfirmedPct)}%)',
                    style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.7)),
                  ),
                  Text(
                    'КПД: ${row.efficiencyPct != null ? '${TelemetryFormat.numRu(row.efficiencyPct)}%' : '—'}',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: accent),
                  ),
                  Text(
                    'На 1 Гкал · Газ ${TelemetryFormat.numRu(row.specificGasM3Gcal)} м³ · '
                    'Эл-во ${TelemetryFormat.numRu(row.specificElectricKwhGcal, decimals: 2)} кВт·ч · '
                    'Вода ${TelemetryFormat.numRu(row.specificWaterM3Gcal, decimals: 2)} м³',
                    style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.72)),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      row.address,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (onTap != null)
                    Icon(Icons.chevron_right_rounded, size: 17, color: onSurface.withAlpha(90)),
                ],
              ),
            ),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: IosStatusPill(
                  label: '${row.commissioningStage}/4 · ${row.dataQualityScore}%',
                  color: dqColor,
                ),
              ),
            ),
            Expanded(
              child: Text(
                '${row.eventsCount}',
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Expanded(
              child: Text(
                '${row.appealsCount} (${TelemetryFormat.numRu(row.appealsConfirmedPct, decimals: 0)}%)',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 12.5,
                  color: onSurface.withValues(alpha: 0.8),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Expanded(
              child: Text(
                '${row.efficiencyPct != null ? '${TelemetryFormat.numRu(row.efficiencyPct)}%' : '—'} · ${TelemetryFormat.numRu(row.specificGasM3Gcal)}\n'
                '${TelemetryFormat.numRu(row.specificElectricKwhGcal, decimals: 2)} · ${TelemetryFormat.numRu(row.specificWaterM3Gcal, decimals: 2)}',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: accent,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Expanded(
              child: Text(
                row.hasFinancialData ? formatRub(row.overrunRub) : '—',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: overColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
