/// Экран «Эффекты и KPI (Пилот)» Цифрового двойника котельных (Фаза 6, Слайд 12 PDF v2).
///
/// 4 измеримых направления эффективности пилота:
/// 1. Мониторинг (MTTA / MTTR, ранние предупреждения, достоверность данных);
/// 2. Обращения жителей (доля подтверждённых, пост-контроль восстановления, рецидивы, SLA);
/// 3. Эксплуатация (подтверждённые сетевые vs внутридомовые/УК vs холостые выезды, % экономии);
/// 4. Энергоэффективность (отпуск Гкал, КПД, удельный газ/эл-во/вода, ₽ эффект).
///
/// Поддерживает выбор периода (`7 д | 30 д | Сезон`), разбивку по котельным и экспорт
/// в Excel (`.xlsx`) и PDF (`.pdf` с кириллицей) через [FileExportHelper].
///
/// 100% Web-совместим, 0 `dart:io`, адаптивно для Desktop (`1440×900`) и Mobile (`375×812`).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/telemetry_models.dart';
import '../services/file_export_helper.dart';
import '../services/telemetry_service.dart';
import '../utils/app_theme.dart';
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

class _DigitalTwinPilotKpiScreenState extends ConsumerState<DigitalTwinPilotKpiScreen> {
  String _period = '30d';
  PilotKpiReportModel? _report;
  bool _loading = false;
  bool _exportingXlsx = false;
  bool _exportingPdf = false;
  String? _error;

  static const _periods = <(String, String)>[
    ('7d', '7 д'),
    ('30d', '30 д'),
    ('season', 'Сезон'),
  ];

  @override
  void initState() {
    super.initState();
    _report = widget.initialReport;
    if (widget.initialReport != null) {
      _period = widget.initialReport!.period;
    } else {
      Future.microtask(_load);
    }
  }

  Future<void> _load() async {
    if (widget.initialReport != null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rep = await ref.read(telemetryServiceProvider).fetchPilotKpi(
            period: _period,
            boilerHouseId: widget.boilerHouseId,
          );
      if (mounted) {
        setState(() {
          _report = rep;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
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
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Эффекты и KPI (Пилот)'),
        actions: [
          if (widget.initialReport == null) ...[
            IconButton(
              key: const ValueKey('pilot_kpi_xlsx_btn'),
              tooltip: 'Выгрузить Excel (.xlsx)',
              onPressed: _exportingXlsx ? null : _exportXlsx,
              icon: _exportingXlsx
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.table_view_rounded),
            ),
            IconButton(
              key: const ValueKey('pilot_kpi_pdf_btn'),
              tooltip: 'Выгрузить PDF (.pdf)',
              onPressed: _exportingPdf ? null : _exportPdf,
              icon: _exportingPdf
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.picture_as_pdf_rounded),
            ),
          ],
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Период и охват котельных
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Измеримые эффекты Цифрового двойника',
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          if (rep != null)
                            Text(
                              'Подключено котельных: ${rep.connectedBoilerHousesCount} из ${rep.boilerHousesCount}',
                              style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.62)),
                            ),
                        ],
                      ),
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final (code, label) in _periods)
                            ChoiceChip(
                              key: ValueKey('pilot_period_$code'),
                              label: Text(label, style: const TextStyle(fontSize: 12)),
                              selected: _period == code,
                              onSelected: (_) {
                                HapticFeedback.selectionClick();
                                setState(() => _period = code);
                                _load();
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  if (_loading && rep == null)
                    const Padding(
                      padding: EdgeInsets.all(36),
                      child: Center(child: CircularProgressIndicator.adaptive()),
                    )
                  else if (_error != null && rep == null)
                    IosGlassCard(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Ошибка загрузки KPI: $_error', style: TextStyle(color: red)),
                          const SizedBox(height: 8),
                          FilledButton.tonal(onPressed: _load, child: const Text('Повторить')),
                        ],
                      ),
                    )
                  else if (rep != null) ...[
                    // 4 блока пилотных KPI (2×2 на Desktop, 1 колонка на Mobile)
                    LayoutBuilder(
                      builder: (ctx, box) {
                        final twoCols = box.maxWidth >= 700;
                        final cards = [
                          _KpiSectionCard(
                            key: const ValueKey('pilot_block_monitoring'),
                            icon: Icons.radar_rounded,
                            color: accent,
                            title: '1. Мониторинг и скорость реакции',
                            rows: [
                              ('Событий / ранних предупреждений',
                                  '${rep.monitoring.totalEvents} / ${rep.monitoring.earlyWarningsCount}'),
                              ('Аварии / Критические / Эскалации',
                                  '${rep.monitoring.alarmsCount} / ${rep.monitoring.criticalsCount} / ${rep.monitoring.escalatedCount}'),
                              ('Среднее время реакции (MTTA)',
                                  TelemetryFormat.durationRu(rep.monitoring.avgMttaSeconds)),
                              ('Среднее устранение (MTTR)',
                                  TelemetryFormat.durationRu(rep.monitoring.avgMttrSeconds)),
                              ('Индекс достоверности данных',
                                  rep.monitoring.avgDataQualityScore != null
                                      ? '${TelemetryFormat.numRu(rep.monitoring.avgDataQualityScore)}%'
                                      : '—'),
                            ],
                          ),
                          _KpiSectionCard(
                            key: const ValueKey('pilot_block_appeals'),
                            icon: Icons.forum_rounded,
                            color: orange,
                            title: '2. Обращения жителей и пост-контроль',
                            rows: [
                              ('Всего обращений за период', '${rep.appeals.totalAppeals}'),
                              ('Подтверждено данными котельной',
                                  '${rep.appeals.confirmedCount} (${TelemetryFormat.numRu(rep.appeals.confirmedPct)}%)'),
                              ('Не подтверждено (параметры в норме)',
                                  '${rep.appeals.notConfirmedCount} (${TelemetryFormat.numRu(rep.appeals.notConfirmedPct)}%)'),
                              ('Восстановление подтверждено / Рецидивы',
                                  '${rep.appeals.verifiedRecoveryCount} (${TelemetryFormat.numRu(rep.appeals.verifiedRecoveryPct)}%) / ${rep.appeals.relapseCount}'),
                              ('Средний SLA реакции / устранения',
                                  '${rep.appeals.avgResponseSlaMinutes ?? '—'} мин / ${rep.appeals.avgResolutionSlaMinutes ?? '—'} мин'),
                            ],
                          ),
                          _KpiSectionCard(
                            key: const ValueKey('pilot_block_operations'),
                            icon: Icons.engineering_rounded,
                            color: green,
                            title: '3. Эксплуатация и выезды бригад',
                            rows: [
                              ('Подтверждённые сетевые выезды',
                                  '${rep.operations.confirmedNetworkDispatches}'),
                              ('Перенаправлено во внутридомовые / УК',
                                  '${rep.operations.inHouseUkDispatches}'),
                              ('Выявлено холостых выездов', '${rep.operations.falseCallsCount}'),
                              ('Ожидают классификации', '${rep.operations.pendingDispatches}'),
                              ('Экономия холостых выездов',
                                  '${TelemetryFormat.numRu(rep.operations.avoidedFalseVisitsPct)}%'),
                            ],
                          ),
                          _KpiSectionCard(
                            key: const ValueKey('pilot_block_efficiency'),
                            icon: Icons.bolt_rounded,
                            color: rep.efficiency.totalOverrunRub > 0 ? red : green,
                            title: '4. Энергоэффективность на 1 Гкал',
                            rows: [
                              ('Отпущено тепла за период',
                                  '${TelemetryFormat.numRu(rep.efficiency.totalHeatGcal, decimals: 2)} Гкал'),
                              ('Взвешенный КПД котельных',
                                  rep.efficiency.weightedEfficiencyPct != null
                                      ? '${TelemetryFormat.numRu(rep.efficiency.weightedEfficiencyPct)}%'
                                      : '—'),
                              ('Удельный газ',
                                  rep.efficiency.avgSpecificGasM3Gcal != null
                                      ? '${TelemetryFormat.numRu(rep.efficiency.avgSpecificGasM3Gcal)} м³ (${TelemetryFormat.numRu(rep.efficiency.avgSpecificGasKgceGcal)} кг у.т.)'
                                      : '—'),
                              ('Удельная эл-энергия / Вода',
                                  '${TelemetryFormat.numRu(rep.efficiency.avgSpecificElectricKwhGcal, decimals: 2)} кВт·ч / ${TelemetryFormat.numRu(rep.efficiency.avgSpecificWaterM3Gcal, decimals: 2)} м³'),
                              ('Финансовый итог к нормативам',
                                  '${rep.efficiency.totalOverrunRub > 0 ? '+' : ''}${rep.efficiency.totalOverrunRub.round()} ₽'),
                            ],
                          ),
                        ];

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
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: cards[0]),
                                const SizedBox(width: 10),
                                Expanded(child: cards[1]),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: cards[2]),
                                const SizedBox(width: 10),
                                Expanded(child: cards[3]),
                              ],
                            ),
                          ],
                        );
                      },
                    ),

                    if (rep.byBoilerHouse.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      IosGlassCard(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Сводка по котельным (${rep.byBoilerHouse.length})',
                              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 10),
                            for (int i = 0; i < rep.byBoilerHouse.length; i++) ...[
                              if (i > 0) Divider(height: 14, color: onSurface.withValues(alpha: 0.08)),
                              _BoilerHouseKpiRow(
                                row: rep.byBoilerHouse[i],
                                accent: accent,
                                green: green,
                                orange: orange,
                                red: red,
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
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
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
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final (k, v) in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      k,
                      style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.68)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      v,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 12.2,
                        fontWeight: FontWeight.w800,
                        color: onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _BoilerHouseKpiRow extends StatelessWidget {
  final PilotKpiBoilerHouseRowModel row;
  final Color accent;
  final Color green;
  final Color orange;
  final Color red;
  final VoidCallback? onTap;

  const _BoilerHouseKpiRow({
    required this.row,
    required this.accent,
    required this.green,
    required this.orange,
    required this.red,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final dqColor = row.dataQualityScore >= 85
        ? green
        : (row.dataQualityScore >= 60 ? orange : onSurface.withValues(alpha: 0.55));
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(row.address, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: dqColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    'Этап ${row.commissioningStage}/4 · Достоверность ${row.dataQualityScore}%',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: dqColor),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text('Событий: ${row.eventsCount}',
                    style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.7))),
                Text('Обращений: ${row.appealsCount} (подтв. ${TelemetryFormat.numRu(row.appealsConfirmedPct)}%)',
                    style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.7))),
                Text(
                  'КПД: ${row.efficiencyPct != null ? '${TelemetryFormat.numRu(row.efficiencyPct)}%' : '—'}',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: accent),
                ),
                Text(
                  'Газ: ${row.specificGasM3Gcal != null ? '${TelemetryFormat.numRu(row.specificGasM3Gcal)} м³/Гкал' : '—'}',
                  style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.75)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
