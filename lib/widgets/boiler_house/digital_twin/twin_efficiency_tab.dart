/// Вкладка «Эффективность» Цифрового двойника котельной (Фаза 3, Слайды 2, 3, 8, 12 PDF v2).
///
/// Стиль iOS 27.2.1 Liquid Glass, адаптивно для Mobile (`375×812`), Web, macOS и Windows (`1440×900+`).
/// Отображает:
/// - интегральный КПД и удельные расходы ресурсов на 1 Гкал (газ м³/Гкал + кг у.т./Гкал,
///   электроэнергия кВт·ч/Гкал, вода м³/Гкал) в сравнении с нормативами и визуальной шкалой;
/// - баланс ресурсов за период (24 ч / 7 д / 30 д / Сезон / Произвольный диапазон) и денежную оценку
///   экономии / перерасхода (₽);
/// - интерактивный график динамики по дням с hover/tap-инспектором и линией норматива (CustomPainter);
/// - рейтинг эффективности всех котельных организации (`/telemetry/efficiency/summary`);
/// - iOS-диалог настройки нормативов/тарифов с валидацией и выгрузку Excel (.xlsx).
///
/// 100% Web-совместим, 0 `dart:io`, честные прочерки при отсутствии датчиков.
library;

import '../../../utils/error_message_mapper.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../services/file_export_helper.dart';
import '../../../providers/boiler_digital_twin_provider.dart';
import '../../../services/equipment_service.dart';
import '../../../services/telemetry_service.dart';
import '../../../utils/realtime_screen_mixin.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';

class TwinEfficiencyTab extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final String boilerHouseAddress;
  final bool canWrite;
  final VoidCallback? onOpenTrends;
  final BoilerEfficiencyReportModel? initialReport;
  final List<BoilerEfficiencySummaryItemModel>? initialSummary;

  const TwinEfficiencyTab({
    super.key,
    required this.boilerHouseId,
    required this.boilerHouseAddress,
    this.canWrite = false,
    this.onOpenTrends,
    this.initialReport,
    this.initialSummary,
  });

  @override
  ConsumerState<TwinEfficiencyTab> createState() => _TwinEfficiencyTabState();
}

enum _EfficiencyChartMetric {
  efficiency('КПД', 'КПД, %', '%'),
  gas('Газ', 'Газ, м³/Гкал', 'м³/Гкал'),
  electric('Эл-во', 'Эл-во, кВт·ч/Гкал', 'кВт·ч/Гкал'),
  water('Вода', 'Вода, м³/Гкал', 'м³/Гкал');

  final String shortLabel;
  final String label;
  final String unit;
  const _EfficiencyChartMetric(this.shortLabel, this.label, this.unit);
}

enum _EfficiencyViewMode {
  boiler,
  rating,
}

class _TwinEfficiencyTabState extends ConsumerState<TwinEfficiencyTab>
    with RealtimeScreenMixin<TwinEfficiencyTab> {
  String _period = '7d';
  DateTime? _customFrom;
  DateTime? _customTo;
  _EfficiencyViewMode _viewMode = _EfficiencyViewMode.boiler;
  int _reportRequest = 0;
  int _summaryRequest = 0;

  BoilerEfficiencyReportModel? _report;
  List<BoilerEfficiencySummaryItemModel>? _summary;
  bool _loading = false;
  bool _loadingSummary = false;
  bool _exporting = false;
  String? _error;
  String? _summaryError;

  static const _periods = <String, String>{
    '24h': '24 ч',
    '7d': '7 д',
    '30d': '30 д',
    'season': 'Сезон',
  };

  @override
  void initState() {
    super.initState();
    _report = widget.initialReport;
    _summary = widget.initialSummary;
    subscribeRealtime(
      twinEvents,
      where: (e) => _viewMode == _EfficiencyViewMode.rating || affectsBoilerHouse(e, widget.boilerHouseId),
      readsFromServer: true,
      onEvents: (_) {
        if (_viewMode == _EfficiencyViewMode.rating) {
          _loadSummary(silent: true);
        } else {
          _load(silent: true);
        }
      },
    );
    if (widget.initialReport != null) {
      _period = widget.initialReport!.period;
    } else {
      Future.microtask(_load);
    }
  }

  @override
  void didUpdateWidget(covariant TwinEfficiencyTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialReport != null && widget.initialReport != oldWidget.initialReport) {
      _report = widget.initialReport;
    } else if (widget.boilerHouseId != oldWidget.boilerHouseId && widget.initialReport == null) {
      _load();
    }
    if (widget.initialSummary != null && widget.initialSummary != oldWidget.initialSummary) {
      _summary = widget.initialSummary;
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!mounted || widget.initialReport != null) return;
    final request = ++_reportRequest;
    setState(() {
      if (!silent) _report = null;
      _loading = _report == null;
      _error = null;
    });
    try {
      final rep = await ref.read(telemetryServiceProvider).fetchEfficiencyReport(
            widget.boilerHouseId,
            period: _period,
            dateFrom: _period == 'custom' ? _customFrom : null,
            dateTo: _period == 'custom' ? _customTo : null,
          );
      if (mounted && request == _reportRequest) {
        setState(() {
          _report = rep;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted && request == _reportRequest) {
        setState(() {
          if (!silent || _report == null) _error = ErrorMessageMapper.map(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadSummary({bool silent = false}) async {
    if (!mounted || widget.initialSummary != null) return;
    final request = ++_summaryRequest;
    setState(() {
      if (!silent) _summary = null;
      _loadingSummary = _summary == null;
      _summaryError = null;
    });
    try {
      final list = await ref.read(telemetryServiceProvider).fetchEfficiencySummary(
            period: _period,
            dateFrom: _period == 'custom' ? _customFrom : null,
            dateTo: _period == 'custom' ? _customTo : null,
          );
      if (mounted && request == _summaryRequest) {
        setState(() {
          _summary = list;
          _loadingSummary = false;
        });
      }
    } catch (e) {
      if (mounted && request == _summaryRequest) {
        setState(() {
          if (!silent || _summary == null) _summaryError = ErrorMessageMapper.map(e);
          _loadingSummary = false;
        });
      }
    }
  }

  Future<void> _refreshActiveView() async {
    if (_viewMode == _EfficiencyViewMode.rating) {
      await _loadSummary();
    } else {
      await _load();
    }
  }

  void _selectPeriod(String code) {
    HapticFeedback.selectionClick();
    setState(() {
      _period = code;
      if (code != 'custom') {
        _customFrom = null;
        _customTo = null;
      }
    });
    if (widget.initialSummary == null) {
      ++_summaryRequest;
      _summary = null;
      if (_viewMode == _EfficiencyViewMode.rating) _loadSummary();
    }
    _load();
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final initialRange = DateTimeRange(
      start: _customFrom ?? now.subtract(const Duration(days: 7)),
      end: _customTo ?? now,
    );
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 2, 1, 1),
      lastDate: now,
      initialDateRange: initialRange,
      helpText: 'Выберите период расчёта',
      saveText: 'Применить',
      cancelText: 'Отмена',
    );
    if (picked == null || !mounted) return;
    HapticFeedback.selectionClick();
    setState(() {
      _period = 'custom';
      _customFrom = DateTime(picked.start.year, picked.start.month, picked.start.day);
      _customTo = DateTime(picked.end.year, picked.end.month, picked.end.day, 23, 59, 59);
    });
    if (widget.initialSummary == null) {
      ++_summaryRequest;
      _summary = null;
      if (_viewMode == _EfficiencyViewMode.rating) _loadSummary();
    }
    _load();
  }

  Future<void> _exportXlsx() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await ref.read(telemetryServiceProvider).downloadEfficiencyXlsx(
            widget.boilerHouseId,
            period: _period,
            dateFrom: _period == 'custom' ? _customFrom : null,
            dateTo: _period == 'custom' ? _customTo : null,
          );
      if (bytes.isNotEmpty) {
        await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: 'boiler_efficiency_${widget.boilerHouseId}_$_period.xlsx',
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
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _openBenchmarksDialog(BoilerEfficiencyBenchmarkModel current) async {
    final updated = await showDialog<BoilerEfficiencyBenchmarkModel>(
      context: context,
      builder: (_) => _BenchmarksEditorDialog(
        initial: current,
        boilerHouseAddress: widget.boilerHouseAddress,
      ),
    );
    if (updated == null || !mounted) return;
    try {
      await ref.read(telemetryServiceProvider).updateEfficiencyBenchmarks(
            widget.boilerHouseId,
            updated,
            ifUnmodifiedSince: current.updatedAt?.toUtc().toIso8601String(),
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Нормативы и тарифы сохранены')),
        );
      }
      if (!mounted) return;
      await _load();
      if (mounted && _summary != null) {
        await _loadSummary();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка сохранения нормативов: $e')),
        );
      }
    }
  }

  static String _formatRub(double? rub, {bool signed = false}) {
    if (rub == null) return '—';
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

  static String _shortDate(String isoDate) {
    final parts = isoDate.split('-');
    if (parts.length == 3) return '${parts[2]}.${parts[1]}';
    return isoDate;
  }

  static String _formatDateDdMm(DateTime dt) {
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    return '$d.$m';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final report = _report;
    final showRatingSwitch = widget.initialReport == null || widget.initialSummary != null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 680;

        return Column(
          key: const ValueKey('twin_tab_efficiency_body'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Шапка + панель управления iOS 27.2.1 Liquid Glass
            _buildHeaderBar(
              context,
              report: report,
              isCompact: isCompact,
              showRatingSwitch: showRatingSwitch,
              accent: accent,
              green: green,
              orange: orange,
            ),
            const SizedBox(height: 12),

            if (_viewMode == _EfficiencyViewMode.rating)
              _buildOrgRatingView(
                context,
                isCompact: isCompact,
                accent: accent,
                green: green,
                orange: orange,
                red: red,
              )
            else if (_loading && report == null)
              const Padding(
                padding: EdgeInsets.all(36),
                child: Center(child: CircularProgressIndicator.adaptive()),
              )
            else if (_error != null && report == null)
              IosGlassCard(
                child: IosEmptyState(
                  icon: Icons.cloud_off_rounded,
                  iconColor: red,
                  title: 'Не удалось загрузить отчёт',
                  subtitle: _error!,
                  action: FilledButton.tonalIcon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('Повторить'),
                  ),
                ),
              )
            else if (report == null || !report.hasData)
              IosGlassCard(
                child: IosEmptyState(
                  icon: Icons.bolt_rounded,
                  iconColor: accent,
                  title: 'Недостаточно телеметрии за выбранный период',
                  subtitle:
                      'Для расчёта интегрального КПД и удельных расходов на 1 Гкал требуется минимум 2 точки замеров и отпуск тепла > 0,01 Гкал. Подключите контроллер котельной или запустите сценарий «Суточный ход».',
                  action: widget.onOpenTrends != null
                      ? FilledButton.tonalIcon(
                          onPressed: widget.onOpenTrends,
                          icon: const Icon(Icons.show_chart_rounded, size: 17),
                          label: const Text('Перейти к параметрам и трендам'),
                        )
                      : null,
                ),
              )
            else ...[
              // 4 KPI-карточки удельных расходов и КПД (выровненная высота в ряду)
              _buildKpiGrid(context, report, accent, green, orange, red, onSurface),
              const SizedBox(height: 12),

              // Карточка баланса ресурсов и финансового эффекта (₽)
              _buildResourceBalanceCard(context, report, accent, green, orange, red),
              const SizedBox(height: 12),

              // Интерактивный график динамики по дням
              DailyEfficiencyChart(series: report.dailySeries, benchmark: report.benchmark),
            ],
          ],
        );
      },
    );
  }

  Widget _buildHeaderBar(
    BuildContext context, {
    required BoilerEfficiencyReportModel? report,
    required bool isCompact,
    required bool showRatingSwitch,
    required Color accent,
    required Color green,
    required Color orange,
  }) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;

    final titleBlock = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        IosSquircleIcon(
          icon: Icons.bolt_rounded,
          color: accent,
          size: 38,
        ),
        const SizedBox(width: 11),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Энергоэффективность и удельные расходы',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.25,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                'Расход газа, электроэнергии и воды на 1 Гкал · ГОСТ 5542-2014',
                style: TextStyle(
                  fontSize: 12,
                  color: onSurface.withValues(alpha: 0.60),
                ),
              ),
            ],
          ),
        ),
      ],
    );

    final periodControl = ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: isCompact ? 0 : 240,
        maxWidth: isCompact ? double.infinity : 290,
      ),
      child: _IosKeyedSegmentedControl<String>(
        segments: _periods,
        selected: _periods.containsKey(_period) ? _period : null,
        keyBuilder: (code) => ValueKey('eff_period_$code'),
        onChanged: _selectPeriod,
      ),
    );

    final actionButtons = Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (widget.initialReport == null)
          IosCircleIconButton(
            key: const ValueKey('eff_custom_range_btn'),
            icon: Icons.date_range_rounded,
            tooltip: 'Произвольный период',
            iconColor: _period == 'custom' ? accent : null,
            size: 34,
            iconSize: 17,
            onPressed: _pickCustomRange,
          ),
        if (widget.canWrite && report != null)
          _IosActionPillButton(
            key: const ValueKey('eff_benchmarks_btn'),
            icon: Icons.tune_rounded,
            label: 'Нормативы',
            color: accent,
            onTap: () => _openBenchmarksDialog(report.benchmark),
          ),
        if (widget.initialReport == null)
          _IosActionPillButton(
            key: const ValueKey('eff_export_xlsx_btn'),
            icon: Icons.table_view_rounded,
            label: 'Excel',
            color: green,
            isLoading: _exporting,
            onTap: _exporting ? null : _exportXlsx,
          ),
        if (widget.initialReport == null)
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить отчёт',
            size: 34,
            iconSize: 18,
            onPressed: (_loading || _loadingSummary) ? null : _refreshActiveView,
          ),
      ],
    );

    final viewSwitcher = showRatingSwitch
        ? ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: isCompact ? 0 : 220,
              maxWidth: isCompact ? double.infinity : 260,
            ),
            child: _IosKeyedSegmentedControl<_EfficiencyViewMode>(
              segments: const {
                _EfficiencyViewMode.boiler: 'Котельная',
                _EfficiencyViewMode.rating: 'Рейтинг сети',
              },
              selected: _viewMode,
              keyBuilder: (mode) => ValueKey(
                mode == _EfficiencyViewMode.boiler ? 'eff_view_boiler' : 'eff_view_rating',
              ),
              onChanged: (mode) {
                HapticFeedback.selectionClick();
                setState(() => _viewMode = mode);
                if (mode == _EfficiencyViewMode.rating && _summary == null) {
                  _loadSummary();
                }
              },
            ),
          )
        : null;

    final statusPills = <Widget>[
      if (report != null)
        IosStatusPill(
          label: report.sourceMode == 'simulator' ? 'Тренажёр' : 'Реальная телеметрия',
          color: report.sourceMode == 'simulator' ? orange : green,
          showDot: true,
        ),
      if (report != null && report.hasData)
        IosStatusPill(
          label:
              'Охват ${TelemetryFormat.numRu(report.coveredHours, decimals: 1)} ч · ${report.samplesCount} точек',
          color: accent,
          icon: Icons.schedule_rounded,
        ),
      if (_period == 'custom' && _customFrom != null && _customTo != null)
        IosStatusPill(
          label: '${_formatDateDdMm(_customFrom!)} — ${_formatDateDdMm(_customTo!)}',
          color: accent,
          icon: Icons.date_range_rounded,
        ),
    ];

    return IosGlassCard(
      padding: EdgeInsets.all(isCompact ? 12 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isCompact) ...[
            titleBlock,
            if (statusPills.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(spacing: 6, runSpacing: 6, children: statusPills),
            ],
            if (viewSwitcher != null) ...[
              const SizedBox(height: 10),
              viewSwitcher,
            ],
            const SizedBox(height: 10),
            periodControl,
            const SizedBox(height: 10),
            actionButtons,
          ] else ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: titleBlock),
                const SizedBox(width: 12),
                actionButtons,
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ?viewSwitcher,
                    periodControl,
                  ],
                ),
                if (statusPills.isNotEmpty)
                  Wrap(spacing: 6, runSpacing: 6, children: statusPills),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildKpiGrid(
    BuildContext context,
    BoilerEfficiencyReportModel report,
    Color accent,
    Color green,
    Color orange,
    Color red,
    Color onSurface,
  ) {
    final neutral = onSurface.withValues(alpha: 0.45);
    final b = report.benchmark;

    double? ratioHigherIsBetter(double? actual, double norm) {
      if (actual == null || norm <= 0) return null;
      return (actual / norm).clamp(0.0, 1.15);
    }

    double? ratioLowerIsBetter(double? actual, double norm) {
      if (actual == null || norm <= 0) return null;
      return (actual / norm).clamp(0.0, 1.4);
    }

    final etaColor = report.efficiencyDeltaPct == null
        ? neutral
        : (report.efficiencyDeltaPct! >= 0
            ? green
            : (report.efficiencyDeltaPct! >= -2.5 ? orange : red));

    final gasColor = report.gasDeltaM3PerGcal == null
        ? neutral
        : (report.gasDeltaM3PerGcal! <= 0
            ? green
            : (report.gasDeltaM3PerGcal! <= 5.0 ? orange : red));

    final elColor = report.electricDeltaKwhPerGcal == null
        ? neutral
        : (report.electricDeltaKwhPerGcal! <= 0
            ? green
            : (report.electricDeltaKwhPerGcal! <= 3.0 ? orange : red));

    final waterColor = report.waterDeltaM3PerGcal == null
        ? neutral
        : (report.waterDeltaM3PerGcal! <= 0
            ? green
            : (report.waterDeltaM3PerGcal! <= 0.25 ? orange : red));

    final cards = [
      _EfficiencyKpiCard(
        key: const ValueKey('eff_kpi_eta'),
        icon: Icons.speed_rounded,
        title: 'Интегральный КПД',
        value: report.efficiencyPct != null ? '${TelemetryFormat.numRu(report.efficiencyPct)}%' : '—',
        normLabel: 'Норма: ≥ ${TelemetryFormat.numRu(b.normEfficiencyPct)}%',
        deltaLabel: report.efficiencyDeltaPct != null
            ? '${report.efficiencyDeltaPct! >= 0 ? '+' : ''}${TelemetryFormat.numRu(report.efficiencyDeltaPct)} п.п.'
            : null,
        isGood: (report.efficiencyDeltaPct ?? 0) >= 0,
        hasSensor: report.efficiencyPct != null,
        accentColor: etaColor,
        normRatio: ratioHigherIsBetter(report.efficiencyPct, b.normEfficiencyPct),
      ),
      _EfficiencyKpiCard(
        key: const ValueKey('eff_kpi_gas'),
        icon: Icons.local_fire_department_rounded,
        title: 'Удельный газ на 1 Гкал',
        value: report.specificGasM3PerGcal != null
            ? '${TelemetryFormat.numRu(report.specificGasM3PerGcal)} м³/Гкал'
            : '—',
        secondaryValue: report.specificGasKgcePerGcal != null
            ? '${TelemetryFormat.numRu(report.specificGasKgcePerGcal)} кг у.т./Гкал'
            : null,
        normLabel:
            'Норма: ${TelemetryFormat.numRu(b.normGasM3PerGcal)} м³ (${TelemetryFormat.numRu(b.normGasKgcePerGcal)} кг у.т.)',
        deltaLabel: report.gasDeltaM3PerGcal != null
            ? '${report.gasDeltaM3PerGcal! > 0 ? '+' : ''}${TelemetryFormat.numRu(report.gasDeltaM3PerGcal)} м³'
            : null,
        isGood: (report.gasDeltaM3PerGcal ?? 0) <= 0,
        hasSensor: report.specificGasM3PerGcal != null,
        accentColor: gasColor,
        normRatio: ratioLowerIsBetter(report.specificGasM3PerGcal, b.normGasM3PerGcal),
      ),
      _EfficiencyKpiCard(
        key: const ValueKey('eff_kpi_electric'),
        icon: Icons.electric_bolt_rounded,
        title: 'Электроэнергия на 1 Гкал',
        value: report.specificElectricKwhPerGcal != null
            ? '${TelemetryFormat.numRu(report.specificElectricKwhPerGcal, decimals: 2)} кВт·ч/Гкал'
            : '—',
        normLabel: 'Норма: ${TelemetryFormat.numRu(b.normElectricKwhPerGcal)} кВт·ч/Гкал',
        deltaLabel: report.electricDeltaKwhPerGcal != null
            ? '${report.electricDeltaKwhPerGcal! > 0 ? '+' : ''}${TelemetryFormat.numRu(report.electricDeltaKwhPerGcal, decimals: 2)} кВт·ч'
            : null,
        isGood: (report.electricDeltaKwhPerGcal ?? 0) <= 0,
        hasSensor: report.specificElectricKwhPerGcal != null,
        accentColor: elColor,
        normRatio: ratioLowerIsBetter(report.specificElectricKwhPerGcal, b.normElectricKwhPerGcal),
      ),
      _EfficiencyKpiCard(
        key: const ValueKey('eff_kpi_water'),
        icon: Icons.water_drop_rounded,
        title: 'Вода на 1 Гкал',
        value: report.specificWaterM3PerGcal != null
            ? '${TelemetryFormat.numRu(report.specificWaterM3PerGcal, decimals: 2)} м³/Гкал'
            : '—',
        normLabel: 'Норма: ${TelemetryFormat.numRu(b.normWaterM3PerGcal, decimals: 2)} м³/Гкал',
        deltaLabel: report.waterDeltaM3PerGcal != null
            ? '${report.waterDeltaM3PerGcal! > 0 ? '+' : ''}${TelemetryFormat.numRu(report.waterDeltaM3PerGcal, decimals: 2)} м³'
            : null,
        isGood: (report.waterDeltaM3PerGcal ?? 0) <= 0,
        hasSensor: report.specificWaterM3PerGcal != null,
        accentColor: waterColor,
        normRatio: ratioLowerIsBetter(report.specificWaterM3PerGcal, b.normWaterM3PerGcal),
      ),
    ];

    return LayoutBuilder(
      builder: (ctx, box) {
        final cols = box.maxWidth >= 960 ? 4 : (box.maxWidth >= 520 ? 2 : 1);
        if (cols == 1) {
          return Column(
            children: [
              for (int i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                cards[i],
              ],
            ],
          );
        }
        if (cols == 2) {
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
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (int i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(child: cards[i]),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildResourceBalanceCard(
    BuildContext context,
    BoilerEfficiencyReportModel report,
    Color accent,
    Color green,
    Color orange,
    Color red,
  ) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final hasFinancial = report.totalOverrunRub != null;
    final overrun = report.totalOverrunRub ?? 0.0;
    final isOverrun = overrun > 0;
    final effectColor = !hasFinancial ? onSurface.withValues(alpha: 0.5) : (isOverrun ? red : green);
    final effectLabel = !hasFinancial
        ? 'Нет данных для оценки ₽'
        : '${isOverrun ? 'Перерасход к нормативу' : 'Экономия к нормативу'}: ${_formatRub(overrun, signed: true)}';

    final tiles = [
      _BalanceStatTile(
        icon: Icons.whatshot_rounded,
        iconColor: orange,
        label: 'Отпущено тепла',
        value: '${TelemetryFormat.numRu(report.totalHeatGcal, decimals: 2)} Гкал',
        sub: 'Qнр ${report.benchmark.gasLhvKcalM3.toStringAsFixed(0)} ккал/м³',
      ),
      _BalanceStatTile(
        icon: Icons.local_fire_department_rounded,
        iconColor: accent,
        label: 'Потреблено газа',
        value: report.specificGasM3PerGcal != null
            ? '${TelemetryFormat.numRu(report.totalGasM3, decimals: 1)} м³'
            : 'Нет датчика',
        sub: report.gasOverrunRub != null
            ? '${_formatRub(report.gasCostRub)} · ${_formatRub(report.gasOverrunRub, signed: true)}'
            : null,
        subColor: report.gasOverrunRub != null
            ? (report.gasOverrunRub! > 0 ? red : green)
            : null,
      ),
      _BalanceStatTile(
        icon: Icons.electric_bolt_rounded,
        iconColor: orange,
        label: 'Электроэнергия',
        value: report.specificElectricKwhPerGcal != null
            ? '${TelemetryFormat.numRu(report.totalElectricKwh, decimals: 1)} кВт·ч'
            : 'Нет датчика',
        sub: report.electricOverrunRub != null
            ? '${_formatRub(report.electricCostRub)} · ${_formatRub(report.electricOverrunRub, signed: true)}'
            : null,
        subColor: report.electricOverrunRub != null
            ? (report.electricOverrunRub! > 0 ? red : green)
            : null,
      ),
      _BalanceStatTile(
        icon: Icons.water_drop_rounded,
        iconColor: const Color(0xFF32ADE6),
        label: 'Исходная / подпит. вода',
        value: report.specificWaterM3PerGcal != null
            ? '${TelemetryFormat.numRu(report.totalWaterM3, decimals: 2)} м³'
            : 'Нет датчика',
        sub: report.waterOverrunRub != null
            ? '${_formatRub(report.waterCostRub)} · ${_formatRub(report.waterOverrunRub, signed: true)}'
            : null,
        subColor: report.waterOverrunRub != null
            ? (report.waterOverrunRub! > 0 ? red : green)
            : null,
      ),
      _BalanceStatTile(
        icon: Icons.payments_rounded,
        iconColor: green,
        label: 'Стоимость ресурсов',
        value: _formatRub(report.totalCostRub),
        sub: 'Охват: ${TelemetryFormat.numRu(report.coveredHours, decimals: 1)} ч (${report.samplesCount} точек)',
      ),
    ];

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IosSquircleIcon(
                    icon: Icons.account_balance_wallet_rounded,
                    color: effectColor,
                    size: 30,
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      'Баланс ресурсов и финансовый эффект',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                        color: onSurface,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                ],
              ),
              IosStatusPill(
                key: const ValueKey('eff_financial_badge'),
                label: effectLabel,
                color: effectColor,
                icon: hasFinancial
                    ? (isOverrun ? Icons.trending_up_rounded : Icons.savings_rounded)
                    : Icons.info_outline_rounded,
              ),
            ],
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, box) {
              final cols = box.maxWidth >= 980 ? 5 : (box.maxWidth >= 560 ? 3 : 2);
              const spacing = 8.0;
              final tileWidth = (box.maxWidth - spacing * (cols - 1)) / cols;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final tile in tiles)
                    SizedBox(width: tileWidth, child: tile),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildOrgRatingView(
    BuildContext context, {
    required bool isCompact,
    required Color accent,
    required Color green,
    required Color orange,
    required Color red,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (_loadingSummary && _summary == null) {
      return const Padding(
        padding: EdgeInsets.all(36),
        child: Center(child: CircularProgressIndicator.adaptive()),
      );
    }
    if (_summaryError != null && _summary == null) {
      return IosGlassCard(
        child: IosEmptyState(
          icon: Icons.leaderboard_rounded,
          iconColor: red,
          title: 'Не удалось загрузить рейтинг котельных',
          subtitle: _summaryError!,
          action: FilledButton.tonalIcon(
            onPressed: _loadSummary,
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('Повторить'),
          ),
        ),
      );
    }
    final items = _summary ?? const <BoilerEfficiencySummaryItemModel>[];
    if (items.isEmpty) {
      return IosGlassCard(
        child: IosEmptyState(
          icon: Icons.leaderboard_rounded,
          iconColor: accent,
          title: 'Нет данных по котельным',
          subtitle: 'По мере поступления телеметрии здесь появится рейтинг эффективности всех котельных организации.',
        ),
      );
    }

    (String, Color) statusMeta(String st) {
      switch (st) {
        case 'overrun':
          return ('Перерасход', red);
        case 'warning':
          return ('Внимание', orange);
        case 'efficient':
          return ('В норме', green);
        default:
          return ('Нет данных', onSurface.withValues(alpha: 0.45));
      }
    }

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.leaderboard_rounded,
                color: accent,
                size: 30,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Рейтинг эффективности котельных организации',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                        color: onSurface,
                      ),
                    ),
                    Text(
                      'Сортировка по перерасходу к нормативу (сначала проблемные)',
                      style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.58)),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (!isCompact)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
                      'КПД',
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
                      'ГАЗ м³/Гкал',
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
                      'ЭЛ-ВО',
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
                  const SizedBox(width: 110),
                ],
              ),
            ),
          for (int i = 0; i < items.length; i++) ...[
            if (i > 0)
              Divider(height: 1, thickness: 0.6, color: onSurface.withValues(alpha: 0.08)),
            Builder(
              builder: (_) {
                final it = items[i];
                final isCurrent = it.boilerHouseId == widget.boilerHouseId;
                final (stLabel, stColor) = statusMeta(it.status);
                final rowBg = isCurrent
                    ? accent.withValues(alpha: isDark ? 0.14 : 0.08)
                    : Colors.transparent;

                if (isCompact) {
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                    decoration: BoxDecoration(
                      color: rowBg,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${it.address}${isCurrent ? ' (текущая)' : ''}',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
                                  color: onSurface,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IosStatusPill(label: stLabel, color: stColor, showDot: true),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            Text(
                              'КПД: ${it.efficiencyPct != null ? '${TelemetryFormat.numRu(it.efficiencyPct)}%' : '—'}',
                              style: TextStyle(
                                fontSize: 12,
                                color: onSurface.withValues(alpha: 0.78),
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                            Text(
                              'Газ: ${it.specificGasM3PerGcal != null ? '${TelemetryFormat.numRu(it.specificGasM3PerGcal)} м³' : '—'}',
                              style: TextStyle(
                                fontSize: 12,
                                color: onSurface.withValues(alpha: 0.78),
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                            Text(
                              'Эффект: ${_formatRub(it.totalOverrunRub, signed: true)}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: it.totalOverrunRub == null
                                    ? onSurface.withValues(alpha: 0.55)
                                    : (it.totalOverrunRub! > 0 ? red : green),
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }

                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  decoration: BoxDecoration(
                    color: rowBg,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${it.address}${isCurrent ? ' · текущая' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
                                color: onSurface,
                              ),
                            ),
                            Text(
                              'Отпуск: ${TelemetryFormat.numRu(it.totalHeatGcal, decimals: 2)} Гкал · охват ${TelemetryFormat.numRu(it.coveredHours, decimals: 1)} ч',
                              style: TextStyle(
                                fontSize: 11,
                                color: onSurface.withValues(alpha: 0.55),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Text(
                          it.efficiencyPct != null ? '${TelemetryFormat.numRu(it.efficiencyPct)}%' : '—',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: onSurface,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          it.specificGasM3PerGcal != null
                              ? TelemetryFormat.numRu(it.specificGasM3PerGcal)
                              : '—',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 13,
                            color: onSurface,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          it.specificElectricKwhPerGcal != null
                              ? TelemetryFormat.numRu(it.specificElectricKwhPerGcal, decimals: 1)
                              : '—',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 13,
                            color: onSurface,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          _formatRub(it.totalOverrunRub, signed: true),
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: it.totalOverrunRub == null
                                ? onSurface.withValues(alpha: 0.5)
                                : (it.totalOverrunRub! > 0 ? red : green),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 100,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: IosStatusPill(label: stLabel, color: stColor, showDot: true),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

/// Норматив задаётся для одной котельной. В сводном отчёте объекты
/// могут иметь разные нормативы, поэтому общей линии нормы нет.
class DailyEfficiencyChart extends StatefulWidget {
  final List<EfficiencyDailyPointModel> series;
  final BoilerEfficiencyBenchmarkModel? benchmark;

  const DailyEfficiencyChart({super.key, required this.series, this.benchmark});

  @override
  State<DailyEfficiencyChart> createState() => _DailyEfficiencyChartState();
}

class _DailyEfficiencyChartState extends State<DailyEfficiencyChart> {
  _EfficiencyChartMetric _chartMetric = _EfficiencyChartMetric.efficiency;
  int? _hoveredDayIdx;

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final series = widget.series;

    double? pickValue(EfficiencyDailyPointModel p) {
      switch (_chartMetric) {
        case _EfficiencyChartMetric.efficiency:
          return p.efficiencyPct;
        case _EfficiencyChartMetric.gas:
          return p.specificGasM3Gcal;
        case _EfficiencyChartMetric.electric:
          return p.specificElectricKwhGcal;
        case _EfficiencyChartMetric.water:
          return p.specificWaterM3Gcal;
      }
    }

    double? pickNorm() {
      switch (_chartMetric) {
        case _EfficiencyChartMetric.efficiency:
          return widget.benchmark?.normEfficiencyPct;
        case _EfficiencyChartMetric.gas:
          return widget.benchmark?.normGasM3PerGcal;
        case _EfficiencyChartMetric.electric:
          return widget.benchmark?.normElectricKwhPerGcal;
        case _EfficiencyChartMetric.water:
          return widget.benchmark?.normWaterM3PerGcal;
      }
    }

    final normVal = pickNorm();
    final higherIsBetter = _chartMetric == _EfficiencyChartMetric.efficiency;
    final values = series.map(pickValue).toList();
    final hasAnyMetricValues = values.any((v) => v != null);
    final decimals = _chartMetric == _EfficiencyChartMetric.water ? 2 : 1;

    final selectedPoint = (_hoveredDayIdx != null &&
            _hoveredDayIdx! >= 0 &&
            _hoveredDayIdx! < series.length)
        ? series[_hoveredDayIdx!]
        : null;

    void updateHover(Offset localPos, double width) {
      if (series.isEmpty) return;
      const leftPad = 46.0;
      const rightPad = 16.0;
      final plotW = math.max(10.0, width - leftPad - rightPad);
      final clampedX = (localPos.dx - leftPad).clamp(0.0, plotW);
      final idx = series.length == 1
          ? 0
          : ((clampedX / plotW) * (series.length - 1)).round().clamp(0, series.length - 1);
      if (idx != _hoveredDayIdx) {
        setState(() => _hoveredDayIdx = idx);
      }
    }

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: LayoutBuilder(
        builder: (context, box) {
          final isCompact = box.maxWidth < 620;
          final metricSelector = ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: isCompact ? 0 : 260,
              maxWidth: isCompact ? double.infinity : 320,
            ),
            child: _IosKeyedSegmentedControl<_EfficiencyChartMetric>(
              segments: {
                for (final m in _EfficiencyChartMetric.values) m: m.shortLabel,
              },
              selected: _chartMetric,
              keyBuilder: (m) => ValueKey('eff_chart_${m.name}'),
              onChanged: (m) {
                HapticFeedback.selectionClick();
                setState(() {
                  _chartMetric = m;
                  _hoveredDayIdx = null;
                });
              },
            ),
          );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isCompact) ...[
                Row(
                  children: [
                    IosSquircleIcon(
                      icon: Icons.stacked_line_chart_rounded,
                      color: accent,
                      size: 30,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Динамика по дням (${_chartMetric.label})',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                metricSelector,
              ] else
                Row(
                  children: [
                    IosSquircleIcon(
                      icon: Icons.stacked_line_chart_rounded,
                      color: accent,
                      size: 30,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Динамика по дням (${_chartMetric.label})',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    metricSelector,
                  ],
                ),
              const SizedBox(height: 10),

              if (selectedPoint != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.06)
                        : Colors.black.withValues(alpha: 0.035),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.glassBorder(context), width: 0.7),
                  ),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        _TwinEfficiencyTabState._shortDate(selectedPoint.date),
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: accent,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      Text(
                        'Факт: ${TelemetryFormat.numRu(pickValue(selectedPoint), decimals: decimals)} ${_chartMetric.unit}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: onSurface,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      Text(
                        'Тепло: ${TelemetryFormat.numRu(selectedPoint.heatGcal, decimals: 2)} Гкал',
                        style: TextStyle(
                          fontSize: 12,
                          color: onSurface.withValues(alpha: 0.72),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (selectedPoint.overrunRub != null)
                        Text(
                          'Эффект: ${_TwinEfficiencyTabState._formatRub(selectedPoint.overrunRub, signed: true)}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: selectedPoint.overrunRub! > 0 ? red : green,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      if (selectedPoint.coveredHours > 0) Text(
                        'Охват: ${TelemetryFormat.numRu(selectedPoint.coveredHours, decimals: 1)} ч',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: onSurface.withValues(alpha: 0.56),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],

              if (series.isEmpty || !hasAnyMetricValues)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: Text(
                      series.isEmpty
                          ? 'Нет суточных точек за выбранный период'
                          : 'Нет данных датчика «${_chartMetric.shortLabel}» за выбранный период',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: onSurface.withValues(alpha: 0.58),
                      ),
                    ),
                  ),
                )
              else ...[
                LayoutBuilder(
                  builder: (context, chartBox) {
                    return MouseRegion(
                      onHover: (ev) => updateHover(ev.localPosition, chartBox.maxWidth),
                      onExit: (_) => setState(() => _hoveredDayIdx = null),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (d) => updateHover(d.localPosition, chartBox.maxWidth),
                        onHorizontalDragUpdate: (d) =>
                            updateHover(d.localPosition, chartBox.maxWidth),
                        onHorizontalDragEnd: (_) => setState(() => _hoveredDayIdx = null),
                        child: SizedBox(
                          height: 200,
                          width: double.infinity,
                          child: CustomPaint(
                            painter: _DailyEfficiencyChartPainter(
                              labels: series.map((e) => _TwinEfficiencyTabState._shortDate(e.date)).toList(),
                              values: values,
                              normValue: normVal,
                              higherIsBetter: higherIsBetter,
                              selectedIndex: _hoveredDayIdx,
                              lineColor: accent,
                              goodColor: green,
                              badColor: red,
                              gridColor: onSurface.withValues(alpha: 0.10),
                              textColor: onSurface.withValues(alpha: 0.62),
                              normColor: orange,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 14,
                  runSpacing: 4,
                  children: [
                    if (normVal != null) Text(
                      '— Пунктир: норматив ${TelemetryFormat.numRu(normVal, decimals: decimals)} ${_chartMetric.unit}',
                      style: TextStyle(fontSize: 11.5, color: orange, fontWeight: FontWeight.w600),
                    ),
                    Text(
                      'Наведите или нажмите на график для деталей по дню',
                      style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.52)),
                    ),
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }

}

/// iOS 27.2.1 Liquid Glass Segmented Control с поддержкой ValueKey на каждом сегменте.
class _IosKeyedSegmentedControl<T> extends StatelessWidget {
  final Map<T, String> segments;
  final T? selected;
  final Key Function(T value) keyBuilder;
  final ValueChanged<T> onChanged;

  const _IosKeyedSegmentedControl({
    required this.segments,
    required this.selected,
    required this.keyBuilder,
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
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: 0.7,
        ),
      ),
      child: Row(
        children: segments.entries.map((entry) {
          final isSelected = entry.key == selected;
          return Expanded(
            child: GestureDetector(
              key: keyBuilder(entry.key),
              behavior: HitTestBehavior.opaque,
              onTap: () => onChanged(entry.key),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
                decoration: BoxDecoration(
                  color: isSelected
                      ? (isDark ? AppTheme.quaternaryDarkBackground : Colors.white)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                  border: isSelected && isDark
                      ? Border.all(color: Colors.white.withAlpha(24), width: 0.75)
                      : null,
                  boxShadow: isSelected && !isDark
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
                    entry.value,
                    maxLines: 1,
                    style: TextStyle(
                      color: isSelected ? onSurface : onSurface.withAlpha(145),
                      fontSize: 12.5,
                      fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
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

class _IosActionPillButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool isLoading;
  final VoidCallback? onTap;

  const _IosActionPillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    this.isLoading = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: color.withAlpha(isDark ? 34 : 22),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: color.withAlpha(isDark ? 72 : 52), width: 0.8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isLoading)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: color),
                )
              else
                Icon(icon, size: 15, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EfficiencyKpiCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String value;
  final String? secondaryValue;
  final String normLabel;
  final String? deltaLabel;
  final bool isGood;
  final bool hasSensor;
  final Color accentColor;
  final double? normRatio;

  const _EfficiencyKpiCard({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    this.secondaryValue,
    required this.normLabel,
    required this.deltaLabel,
    required this.isGood,
    required this.hasSensor,
    required this.accentColor,
    this.normRatio,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return IosGlassCard(
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IosSquircleIcon(
                    icon: icon,
                    color: accentColor,
                    size: 28,
                    iconSize: 15,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: onSurface.withValues(alpha: 0.68),
                        height: 1.2,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                value,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: hasSensor ? onSurface : onSurface.withValues(alpha: 0.4),
                  letterSpacing: -0.35,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (secondaryValue != null) ...[
                const SizedBox(height: 2),
                Text(
                  secondaryValue!,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: onSurface.withValues(alpha: 0.68),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IosStatusPill(
                label: hasSensor && deltaLabel != null
                    ? '${isGood ? 'Норма' : 'Откл.'} $deltaLabel'
                    : 'Нет датчика',
                color: accentColor,
                showDot: hasSensor,
              ),
              if (normRatio != null) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: SizedBox(
                    height: 5,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.08)
                              : Colors.black.withValues(alpha: 0.07),
                        ),
                        FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: (normRatio! / 1.2).clamp(0.06, 1.0),
                          child: ColoredBox(color: accentColor),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Text(
                normLabel,
                style: TextStyle(
                  fontSize: 11,
                  color: onSurface.withValues(alpha: 0.56),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BalanceStatTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;
  final String? sub;
  final Color? subColor;

  const _BalanceStatTile({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
    this.sub,
    this.subColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.045)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppTheme.glassBorder(context).withValues(alpha: 0.7),
          width: 0.7,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: iconColor),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: onSurface.withValues(alpha: 0.62),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
              color: onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (sub != null) ...[
            const SizedBox(height: 2),
            Text(
              sub!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: subColor ?? onSurface.withValues(alpha: 0.58),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DailyEfficiencyChartPainter extends CustomPainter {
  final List<String> labels;
  final List<double?> values;
  final double? normValue;
  final bool higherIsBetter;
  final int? selectedIndex;
  final Color lineColor;
  final Color goodColor;
  final Color badColor;
  final Color gridColor;
  final Color textColor;
  final Color normColor;

  const _DailyEfficiencyChartPainter({
    required this.labels,
    required this.values,
    required this.normValue,
    required this.higherIsBetter,
    this.selectedIndex,
    required this.lineColor,
    required this.goodColor,
    required this.badColor,
    required this.gridColor,
    required this.textColor,
    required this.normColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 46.0;
    const rightPad = 16.0;
    const topPad = 14.0;
    const bottomPad = 24.0;
    final plotW = math.max(10.0, size.width - leftPad - rightPad);
    final plotH = math.max(10.0, size.height - topPad - bottomPad);

    final nums = values.whereType<double>().toList();
    if (nums.isEmpty) return;

    final norm = normValue;
    final allVals = [...nums, ?norm];
    double minV = allVals.reduce(math.min);
    double maxV = allVals.reduce(math.max);
    final span = math.max(1.0, maxV - minV);
    minV = math.max(0.0, minV - span * 0.18);
    maxV = maxV + span * 0.18;

    double yFor(double v) =>
        topPad + plotH * (1.0 - ((v - minV) / math.max(0.0001, maxV - minV)));

    // Сетка 4 линии
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (int i = 0; i <= 3; i++) {
      final frac = i / 3.0;
      final y = topPad + plotH * frac;
      canvas.drawLine(Offset(leftPad, y), Offset(leftPad + plotW, y), gridPaint);
      final v = maxV - (maxV - minV) * frac;
      final tp = TextPainter(
        text: TextSpan(
          text: v >= 10 ? v.toStringAsFixed(0) : v.toStringAsFixed(1),
          style: TextStyle(
            fontSize: 10,
            color: textColor,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(leftPad - tp.width - 7, y - tp.height / 2));
    }

    // Линия норматива (пунктир)
    if (norm != null) {
      final normY = yFor(norm).clamp(topPad, topPad + plotH);
      final normPaint = Paint()
        ..color = normColor
        ..strokeWidth = 1.6;
      double x = leftPad;
      while (x < leftPad + plotW) {
        canvas.drawLine(
          Offset(x, normY),
          Offset(math.min(x + 6, leftPad + plotW), normY),
          normPaint,
        );
        x += 10;
      }
    }

    // Точки и траектория
    final count = values.length;
    if (count == 0) return;
    final path = Path();
    final fillPath = Path();
    bool started = false;
    double? lastX;
    final dotOffsets = <(int, Offset, bool)>[];

    for (int i = 0; i < count; i++) {
      final cx = count == 1 ? leftPad + plotW / 2 : leftPad + (plotW * i) / (count - 1);
      final v = values[i];
      if (v != null) {
        final cy = yFor(v).clamp(topPad, topPad + plotH);
        final isOk = norm == null || (higherIsBetter ? v >= norm : v <= norm);
        dotOffsets.add((i, Offset(cx, cy), isOk));
        if (!started) {
          path.moveTo(cx, cy);
          fillPath.moveTo(cx, topPad + plotH);
          fillPath.lineTo(cx, cy);
          started = true;
        } else {
          path.lineTo(cx, cy);
          fillPath.lineTo(cx, cy);
        }
        lastX = cx;
      } else if (started) {
        // Разрыв в данных не соединяем с соседними измерениями.
        fillPath.lineTo(lastX!, topPad + plotH);
        fillPath.close();
        started = false;
      }

      final step = math.max(1, (count / 6).ceil());
      if (i % step == 0 || i == count - 1) {
        final isSel = selectedIndex == i;
        final tp = TextPainter(
          text: TextSpan(
            text: labels[i],
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: isSel ? FontWeight.w800 : FontWeight.w500,
              color: isSel ? lineColor : textColor,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(
          canvas,
          Offset((cx - tp.width / 2).clamp(leftPad, size.width - tp.width), topPad + plotH + 6),
        );
      }
    }

    if (dotOffsets.length >= 2) {
      if (started && lastX != null) {
        fillPath.lineTo(lastX, topPad + plotH);
        fillPath.close();
      }
      canvas.drawPath(
        fillPath,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              lineColor.withValues(alpha: 0.22),
              lineColor.withValues(alpha: 0.01),
            ],
          ).createShader(Rect.fromLTWH(leftPad, topPad, plotW, plotH)),
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = lineColor
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
      );
    }

    // Вертикальный курсор при hover / tap
    if (selectedIndex != null && selectedIndex! >= 0 && selectedIndex! < count) {
      final selX = count == 1
          ? leftPad + plotW / 2
          : leftPad + (plotW * selectedIndex!) / (count - 1);
      canvas.drawLine(
        Offset(selX, topPad),
        Offset(selX, topPad + plotH),
        Paint()
          ..color = lineColor.withValues(alpha: 0.45)
          ..strokeWidth = 1.2,
      );
    }

    for (final (idx, pos, isOk) in dotOffsets) {
      final isSel = idx == selectedIndex;
      final dotColor = norm == null ? lineColor : (isOk ? goodColor : badColor);
      if (isSel) {
        canvas.drawCircle(pos, 9.0, Paint()..color = dotColor.withValues(alpha: 0.22));
      }
      canvas.drawCircle(pos, isSel ? 5.4 : 4.2, Paint()..color = dotColor);
      canvas.drawCircle(
        pos,
        isSel ? 5.4 : 4.2,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DailyEfficiencyChartPainter oldDelegate) {
    return oldDelegate.values != values ||
        oldDelegate.normValue != normValue ||
        oldDelegate.higherIsBetter != higherIsBetter ||
        oldDelegate.selectedIndex != selectedIndex;
  }
}

class _BenchmarksEditorDialog extends StatefulWidget {
  final BoilerEfficiencyBenchmarkModel initial;
  final String boilerHouseAddress;

  const _BenchmarksEditorDialog({
    required this.initial,
    required this.boilerHouseAddress,
  });

  @override
  State<_BenchmarksEditorDialog> createState() => _BenchmarksEditorDialogState();
}

class _BenchmarksEditorDialogState extends State<_BenchmarksEditorDialog> {
  late final TextEditingController _effCtrl;
  late final TextEditingController _gasCtrl;
  late final TextEditingController _elCtrl;
  late final TextEditingController _waterCtrl;
  late final TextEditingController _lhvCtrl;
  late final TextEditingController _gasTariffCtrl;
  late final TextEditingController _elTariffCtrl;
  late final TextEditingController _waterTariffCtrl;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final b = widget.initial;
    _effCtrl = TextEditingController(text: b.normEfficiencyPct.toStringAsFixed(1));
    _gasCtrl = TextEditingController(text: b.normGasM3PerGcal.toStringAsFixed(1));
    _elCtrl = TextEditingController(text: b.normElectricKwhPerGcal.toStringAsFixed(1));
    _waterCtrl = TextEditingController(text: b.normWaterM3PerGcal.toStringAsFixed(2));
    _lhvCtrl = TextEditingController(text: b.gasLhvKcalM3.toStringAsFixed(0));
    _gasTariffCtrl = TextEditingController(text: b.gasTariffRubM3.toStringAsFixed(2));
    _elTariffCtrl = TextEditingController(text: b.electricTariffRubKwh.toStringAsFixed(2));
    _waterTariffCtrl = TextEditingController(text: b.waterTariffRubM3.toStringAsFixed(2));
  }

  @override
  void dispose() {
    _effCtrl.dispose();
    _gasCtrl.dispose();
    _elCtrl.dispose();
    _waterCtrl.dispose();
    _lhvCtrl.dispose();
    _gasTariffCtrl.dispose();
    _elTariffCtrl.dispose();
    _waterTariffCtrl.dispose();
    super.dispose();
  }

  double? _parseStrict(TextEditingController c) {
    return double.tryParse(c.text.trim().replaceAll(',', '.'));
  }

  void _submit() {
    final b = widget.initial;
    final eff = _parseStrict(_effCtrl);
    final gas = _parseStrict(_gasCtrl);
    final el = _parseStrict(_elCtrl);
    final water = _parseStrict(_waterCtrl);
    final lhv = _parseStrict(_lhvCtrl);
    final gasT = _parseStrict(_gasTariffCtrl);
    final elT = _parseStrict(_elTariffCtrl);
    final waterT = _parseStrict(_waterTariffCtrl);

    String? err;
    if (eff == null || eff < 40 || eff > 100) {
      err = 'Норматив КПД должен быть от 40 до 100%';
    } else if (gas == null || gas <= 50 || gas > 400) {
      err = 'Норматив газа должен быть от 50 до 400 м³/Гкал';
    } else if (el == null || el < 0 || el > 300) {
      err = 'Норматив электроэнергии должен быть от 0 до 300 кВт·ч/Гкал';
    } else if (water == null || water < 0 || water > 50) {
      err = 'Норматив воды должен быть от 0 до 50 м³/Гкал';
    } else if (lhv == null || lhv < 6000 || lhv > 12000) {
      err = 'Теплота сгорания Qнр должна быть от 6000 до 12000 ккал/м³';
    } else if (gasT == null || gasT < 0 || gasT > 1000) {
      err = 'Тариф на газ должен быть от 0 до 1000 ₽/м³';
    } else if (elT == null || elT < 0 || elT > 1000) {
      err = 'Тариф на электроэнергию должен быть от 0 до 1000 ₽/кВт·ч';
    } else if (waterT == null || waterT < 0 || waterT > 5000) {
      err = 'Тариф на воду должен быть от 0 до 5000 ₽/м³';
    }

    if (err != null) {
      setState(() => _validationError = err);
      return;
    }

    Navigator.of(context).pop(
      BoilerEfficiencyBenchmarkModel(
        boilerHouseId: b.boilerHouseId,
        normEfficiencyPct: eff!,
        normGasM3PerGcal: gas!,
        normElectricKwhPerGcal: el!,
        normWaterM3PerGcal: water!,
        gasLhvKcalM3: lhv!,
        gasTariffRubM3: gasT!,
        electricTariffRubKwh: elT!,
        waterTariffRubM3: waterT!,
      ),
    );
  }

  Widget _field(String label, String suffix, TextEditingController ctrl) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return TextField(
      controller: ctrl,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      onChanged: (_) {
        if (_validationError != null) {
          setState(() => _validationError = null);
        }
      },
      decoration: InputDecoration(
        labelText: label,
        suffixText: suffix,
        isDense: true,
        filled: true,
        fillColor: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : Colors.black.withValues(alpha: 0.035),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: AppTheme.glassBorder(context)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: AppTheme.glassBorder(context)),
        ),
      ),
    );
  }

  Widget _responsivePair(bool twoCols, Widget left, Widget right) {
    if (!twoCols) {
      return Column(
        children: [
          left,
          const SizedBox(height: 10),
          right,
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: left),
        const SizedBox(width: 10),
        Expanded(child: right),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return IosDialogShell(
      maxWidth: 560,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IosSheetHeader(
            title: 'Нормативы и тарифы',
            subtitle: widget.boilerHouseAddress,
            icon: Icons.tune_rounded,
            iconColor: accent,
            showHandle: false,
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: LayoutBuilder(
                builder: (context, box) {
                  final twoCols = box.maxWidth >= 430;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_validationError != null) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: red.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: red.withValues(alpha: 0.35)),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.error_outline_rounded, size: 17, color: red),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _validationError!,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: red,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const IosSectionHeader(
                        'Нормативы удельных расходов',
                        padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                      ),
                      IosGlassCard(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          children: [
                            _responsivePair(
                              twoCols,
                              _field('Норматив КПД', '%', _effCtrl),
                              _field('Удельный газ', 'м³/Гкал', _gasCtrl),
                            ),
                            const SizedBox(height: 10),
                            _responsivePair(
                              twoCols,
                              _field('Электроэнергия', 'кВт·ч/Гкал', _elCtrl),
                              _field('Вода', 'м³/Гкал', _waterCtrl),
                            ),
                            const SizedBox(height: 10),
                            _field('Теплота сгорания газа Qнр', 'ккал/м³', _lhvCtrl),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      const IosSectionHeader(
                        'Тарифы ресурсов (для расчёта ₽)',
                        padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                      ),
                      IosGlassCard(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          children: [
                            _responsivePair(
                              twoCols,
                              _field('Тариф на газ', '₽/м³', _gasTariffCtrl),
                              _field('Тариф на эл-во', '₽/кВт·ч', _elTariffCtrl),
                            ),
                            const SizedBox(height: 10),
                            _field('Тариф на воду', '₽/м³', _waterTariffCtrl),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
          Divider(height: 0.75, thickness: 0.75, color: onSurface.withAlpha(18)),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Отмена'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _submit,
                  icon: const Icon(Icons.check_rounded, size: 17),
                  label: const Text('Сохранить'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
