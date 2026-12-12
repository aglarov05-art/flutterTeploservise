/// Экран «Сравнение котельных» Цифрового двойника (iOS 27.2.1 Liquid Glass).
///
/// Единая витрина всех котельных организации:
/// - итоговая полоса KPI (всего котельных, онлайн, суммарная мощность, средний КПД, активные аварии);
/// - фильтры (`Все` | `Аварии` | `Отклонения` | `Онлайн`) и сортировка (`Статус`, `КПД`, `Мощность`, `Откл. T`, `Подпитка`);
/// - адаптивное представление: таблица на Desktop/Web (`>= 860px`), компактные iOS-карточки на Mobile;
/// - переход в Цифровой двойник любой котельной в 1 клик.
///
/// 0 `dart:io`, 100% Web-совместим.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/telemetry_models.dart';
import '../services/telemetry_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import 'boiler_digital_twin_screen.dart';

class BoilerHousesComparisonScreen extends ConsumerStatefulWidget {
  final List<BoilerHouseComparisonItemModel>? initialItems;
  final void Function(BoilerHouseComparisonItemModel item)? onSelectBoilerHouse;

  const BoilerHousesComparisonScreen({
    super.key,
    this.initialItems,
    this.onSelectBoilerHouse,
  });

  @override
  ConsumerState<BoilerHousesComparisonScreen> createState() =>
      _BoilerHousesComparisonScreenState();
}

class _BoilerHousesComparisonScreenState extends ConsumerState<BoilerHousesComparisonScreen> {
  List<BoilerHouseComparisonItemModel> _items = const [];
  bool _loading = true;
  String? _error;

  String _filter = 'all'; // all | alerts | deviation | online
  String _sortBy = 'status'; // status | eff | power | dev | makeup
  String _query = '';

  @override
  void initState() {
    super.initState();
    if (widget.initialItems != null) {
      _items = widget.initialItems!;
      _loading = false;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await ref.read(telemetryServiceProvider).fetchComparison();
      if (mounted) {
        setState(() {
          _items = list;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Не удалось загрузить сравнение котельных: $e';
        });
      }
    }
  }

  int _statusWeight(String st) {
    switch (st) {
      case 'critical':
        return 0;
      case 'warning':
        return 1;
      case 'offline':
        return 2;
      default:
        return 3;
    }
  }

  List<BoilerHouseComparisonItemModel> get _filteredSorted {
    final q = _query.trim().toLowerCase();
    final filtered = _items.where((it) {
      if (q.isNotEmpty &&
          !it.address.toLowerCase().contains(q) &&
          !(it.siteNumber?.toLowerCase().contains(q) ?? false)) {
        return false;
      }
      switch (_filter) {
        case 'alerts':
          return it.overallStatus == 'critical' ||
              it.overallStatus == 'warning' ||
              it.activeAlertsCount > 0 ||
              it.activeIncidentsCount > 0;
        case 'deviation':
          return it.tempDeviationC != null && it.tempDeviationC!.abs() > 3.0;
        case 'online':
          return it.isOnline;
        case 'all':
        default:
          return true;
      }
    }).toList();

    filtered.sort((a, b) {
      switch (_sortBy) {
        case 'eff':
          return (a.efficiencyPct ?? 999).compareTo(b.efficiencyPct ?? 999);
        case 'power':
          return (b.thermalPowerGcalH ?? -1).compareTo(a.thermalPowerGcalH ?? -1);
        case 'dev':
          return (b.tempDeviationC?.abs() ?? -1).compareTo(a.tempDeviationC?.abs() ?? -1);
        case 'makeup':
          return (b.makeupFlowTH ?? -1).compareTo(a.makeupFlowTH ?? -1);
        case 'status':
        default:
          final cmp = _statusWeight(a.overallStatus).compareTo(_statusWeight(b.overallStatus));
          if (cmp != 0) return cmp;
          return b.activeAlertsCount.compareTo(a.activeAlertsCount);
      }
    });
    return filtered;
  }

  void _openItem(BoilerHouseComparisonItemModel item) {
    if (widget.onSelectBoilerHouse != null) {
      widget.onSelectBoilerHouse!(item);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BoilerDigitalTwinScreen(
          boilerHouseId: item.boilerHouseId,
          initialTitle: item.address,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final brightness = theme.brightness;
    final isDark = brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);

    final screenW = MediaQuery.sizeOf(context).width;
    final isDesktop = screenW >= 900;
    final hPad = AppTheme.pageHorizontalPadding(screenW);

    final list = _filteredSorted;
    final onlineCount = _items.where((e) => e.isOnline).length;
    final totalPower = _items.fold<double>(0.0, (s, e) => s + (e.thermalPowerGcalH ?? 0.0));
    final withEff = _items.where((e) => e.efficiencyPct != null).toList();
    final avgEff = withEff.isEmpty
        ? null
        : withEff.fold<double>(0.0, (s, e) => s + e.efficiencyPct!) / withEff.length;
    final totalAlerts = _items.fold<int>(0, (s, e) => s + e.activeAlertsCount);

    return Scaffold(
      key: const ValueKey('boiler_houses_comparison_screen'),
      backgroundColor: theme.scaffoldBackgroundColor,
      body: SafeArea(
        child: Column(
          children: [
            // Шапка
            Padding(
              padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 8),
              child: Row(
                children: [
                  IosMapLiquidGlass(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => Navigator.of(context).pop(),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.arrow_back_ios_new_rounded, size: 14, color: onSurface),
                          const SizedBox(width: 4),
                          Text(
                            'Назад',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: onSurface,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Сравнение котельных',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.25,
                          ),
                        ),
                        Text(
                          'Единая сводка режимов, КПД, расхода газа и аварий',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (widget.initialItems == null)
                    IosCircleIconButton(
                      icon: Icons.refresh_rounded,
                      tooltip: 'Обновить сводку',
                      onPressed: _load,
                    ),
                ],
              ),
            ),

            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                  : _error != null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error!, textAlign: TextAlign.center),
                                const SizedBox(height: 12),
                                FilledButton(onPressed: _load, child: const Text('Повторить')),
                              ],
                            ),
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: widget.initialItems == null ? _load : () async {},
                          child: ListView(
                            padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 24),
                            children: [
                              // Итоговая KPI-полоса
                              Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 1240),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Wrap(
                                        spacing: 10,
                                        runSpacing: 10,
                                        children: [
                                          _SummaryPill(
                                            label: 'Котельных',
                                            value: '${_items.length}',
                                            sub: 'онлайн: $onlineCount',
                                            color: accent,
                                          ),
                                          _SummaryPill(
                                            label: 'Суммарная мощность',
                                            value: totalPower > 0
                                                ? '${TelemetryFormat.numRu(totalPower, decimals: 1)} Гкал/ч'
                                                : '—',
                                            sub: 'текущий отпуск',
                                            color: orange,
                                          ),
                                          _SummaryPill(
                                            label: 'Средний КПД',
                                            value: avgEff != null
                                                ? '${TelemetryFormat.numRu(avgEff, decimals: 1)}%'
                                                : '—',
                                            sub: 'по объектам с данными',
                                            color: green,
                                          ),
                                          _SummaryPill(
                                            label: 'Активные тревоги',
                                            value: '$totalAlerts',
                                            sub: totalAlerts > 0 ? 'требуют внимания' : 'штатно',
                                            color: totalAlerts > 0 ? red : green,
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 12),

                                      // Фильтры, поиск и сортировка
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 8,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          for (final f in const [
                                            ('all', 'Все'),
                                            ('alerts', 'Аварии и тревоги'),
                                            ('deviation', 'Отклонение > 3°C'),
                                            ('online', 'Онлайн'),
                                          ])
                                            ChoiceChip(
                                              key: ValueKey('cmp_filter_${f.$1}'),
                                              label: Text(f.$2, style: const TextStyle(fontSize: 12)),
                                              selected: _filter == f.$1,
                                              onSelected: (_) {
                                                HapticFeedback.selectionClick();
                                                setState(() => _filter = f.$1);
                                              },
                                            ),
                                          SizedBox(
                                            width: isDesktop ? 220 : 180,
                                            height: 36,
                                            child: TextField(
                                              onChanged: (v) => setState(() => _query = v),
                                              style: const TextStyle(fontSize: 12.5),
                                              decoration: InputDecoration(
                                                hintText: 'Поиск по адресу...',
                                                prefixIcon: const Icon(Icons.search_rounded, size: 16),
                                                isDense: true,
                                                contentPadding: const EdgeInsets.symmetric(
                                                  horizontal: 10,
                                                  vertical: 8,
                                                ),
                                                border: OutlineInputBorder(
                                                  borderRadius: BorderRadius.circular(12),
                                                ),
                                              ),
                                            ),
                                          ),
                                          DropdownButton<String>(
                                            key: const ValueKey('cmp_sort_dropdown'),
                                            value: _sortBy,
                                            underline: const SizedBox.shrink(),
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                              color: onSurface,
                                            ),
                                            items: const [
                                              DropdownMenuItem(value: 'status', child: Text('Сорт: Статус')),
                                              DropdownMenuItem(value: 'eff', child: Text('Сорт: Низкий КПД')),
                                              DropdownMenuItem(value: 'power', child: Text('Сорт: Мощность')),
                                              DropdownMenuItem(value: 'dev', child: Text('Сорт: Откл. T')),
                                              DropdownMenuItem(value: 'makeup', child: Text('Сорт: Подпитка')),
                                            ],
                                            onChanged: (v) {
                                              if (v != null) setState(() => _sortBy = v);
                                            },
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 12),

                                      if (list.isEmpty)
                                        IosGlassCard(
                                          padding: const EdgeInsets.all(24),
                                          child: Center(
                                            child: Text(
                                              'Нет котельных по выбранному фильтру',
                                              style: TextStyle(
                                                color: onSurface.withValues(alpha: 0.6),
                                              ),
                                            ),
                                          ),
                                        )
                                      else if (isDesktop)
                                        _buildDesktopTable(context, list, isDark, onSurface)
                                      else
                                        Column(
                                          children: [
                                            for (final it in list) ...[
                                              _buildMobileCard(context, it, isDark, onSurface),
                                              const SizedBox(height: 10),
                                            ],
                                          ],
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopTable(
    BuildContext context,
    List<BoilerHouseComparisonItemModel> list,
    bool isDark,
    Color onSurface,
  ) {
    final brightness = Theme.of(context).brightness;
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);

    return IosGlassCard(
      padding: const EdgeInsets.symmetric(vertical: 6),
      borderRadius: 18,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              children: [
                const Expanded(flex: 3, child: _ColHeader('Котельная')),
                const Expanded(flex: 1, child: _ColHeader('Котлы', alignRight: true)),
                const Expanded(flex: 1, child: _ColHeader('Мощность', alignRight: true)),
                const Expanded(flex: 1, child: _ColHeader('КПД', alignRight: true)),
                const Expanded(flex: 2, child: _ColHeader('Подача / Откл.', alignRight: true)),
                const Expanded(flex: 1, child: _ColHeader('Подпитка', alignRight: true)),
                const Expanded(flex: 1, child: _ColHeader('Газ / Гкал', alignRight: true)),
                const Expanded(flex: 1, child: _ColHeader('События', alignRight: true)),
              ],
            ),
          ),
          Divider(height: 1, color: onSurface.withValues(alpha: 0.08)),
          for (int i = 0; i < list.length; i++) ...[
            if (i > 0) Divider(height: 1, color: onSurface.withValues(alpha: 0.06)),
            Builder(
              builder: (_) {
                final it = list[i];
                final stColor = TelemetryFormat.statusColor(it.overallStatus, brightness);
                final isLeak = it.makeupFlowTH != null && it.makeupFlowTH! > it.maxMakeupFlowTH;
                final isDev = it.tempDeviationC != null && it.tempDeviationC!.abs() > 3.0;
                return InkWell(
                  key: ValueKey('cmp_row_${it.boilerHouseId}'),
                  onTap: () => _openItem(it),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Row(
                            children: [
                              Container(
                                width: 9,
                                height: 9,
                                decoration: BoxDecoration(color: stColor, shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      it.address,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      '${it.isOnline ? 'Онлайн' : 'Паспорт / офлайн'} · домов: ${it.connectedHousesCount}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: onSurface.withValues(alpha: 0.56),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          flex: 1,
                          child: Text(
                            '${it.runningBoilersCount}/${it.totalBoilersCount}',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: it.faultyBoilersCount > 0 ? red : onSurface,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 1,
                          child: Text(
                            it.thermalPowerGcalH != null
                                ? '${TelemetryFormat.numRu(it.thermalPowerGcalH, decimals: 1)} Гкал/ч'
                                : '—',
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 1,
                          child: Text(
                            it.efficiencyPct != null
                                ? '${TelemetryFormat.numRu(it.efficiencyPct, decimals: 1)}%'
                                : '—',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: it.efficiencyPct == null
                                  ? onSurface.withValues(alpha: 0.45)
                                  : (it.efficiencyPct! < 80
                                      ? red
                                      : (it.efficiencyPct! < 90 ? orange : green)),
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            it.supplyTempC != null
                                ? '${TelemetryFormat.numRu(it.supplyTempC)}°C${it.tempDeviationC != null ? ' (${TelemetryFormat.signedTemp(it.tempDeviationC)})' : ''}'
                                : '—',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontSize: 12.2,
                              fontWeight: FontWeight.w700,
                              color: isDev ? red : onSurface,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 1,
                          child: Text(
                            it.makeupFlowTH != null
                                ? '${TelemetryFormat.numRu(it.makeupFlowTH)} т/ч'
                                : '—',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontSize: 12.2,
                              fontWeight: FontWeight.w700,
                              color: isLeak ? red : onSurface,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 1,
                          child: Text(
                            it.specificGasM3PerGcal != null
                                ? '${TelemetryFormat.numRu(it.specificGasM3PerGcal, decimals: 0)} м³'
                                : '—',
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                              fontSize: 12.2,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 1,
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: (it.activeAlertsCount > 0 ? red : green)
                                    .withValues(alpha: isDark ? 0.22 : 0.12),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                it.activeAlertsCount > 0 ? '${it.activeAlertsCount}' : 'Норма',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: it.activeAlertsCount > 0 ? red : green,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMobileCard(
    BuildContext context,
    BoilerHouseComparisonItemModel it,
    bool isDark,
    Color onSurface,
  ) {
    final brightness = Theme.of(context).brightness;
    final stColor = TelemetryFormat.statusColor(it.overallStatus, brightness);
    final red = AppTheme.red(context);

    return IosGlassCard(
      padding: EdgeInsets.zero,
      borderRadius: 16,
      child: InkWell(
        key: ValueKey('cmp_row_${it.boilerHouseId}'),
        borderRadius: BorderRadius.circular(16),
        onTap: () => _openItem(it),
        child: Padding(
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(color: stColor, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      it.address,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, size: 18, color: onSurface.withValues(alpha: 0.4)),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 6,
                children: [
                  _MiniMetric('Котлы', '${it.runningBoilersCount}/${it.totalBoilersCount}'),
                  _MiniMetric(
                    'Мощность',
                    it.thermalPowerGcalH != null
                        ? '${TelemetryFormat.numRu(it.thermalPowerGcalH)} Гкал/ч'
                        : '—',
                  ),
                  _MiniMetric(
                    'КПД',
                    it.efficiencyPct != null ? '${TelemetryFormat.numRu(it.efficiencyPct)}%' : '—',
                  ),
                  _MiniMetric(
                    'Подача',
                    it.supplyTempC != null ? '${TelemetryFormat.numRu(it.supplyTempC)}°C' : '—',
                  ),
                  _MiniMetric(
                    'Подпитка',
                    it.makeupFlowTH != null ? '${TelemetryFormat.numRu(it.makeupFlowTH)} т/ч' : '—',
                    valueColor: (it.makeupFlowTH != null && it.makeupFlowTH! > it.maxMakeupFlowTH)
                        ? red
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ColHeader extends StatelessWidget {
  final String text;
  final bool alignRight;
  const _ColHeader(this.text, {this.alignRight = false});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Text(
      text,
      textAlign: alignRight ? TextAlign.right : TextAlign.left,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: onSurface.withValues(alpha: 0.56),
      ),
    );
  }
}

class _SummaryPill extends StatelessWidget {
  final String label;
  final String value;
  final String sub;
  final Color color;

  const _SummaryPill({
    required this.label,
    required this.value,
    required this.sub,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      borderRadius: 15,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.6)),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          Text(
            sub,
            style: TextStyle(fontSize: 10.5, color: onSurface.withValues(alpha: 0.5)),
          ),
        ],
      ),
    );
  }
}

class _MiniMetric extends StatelessWidget {
  final String label;
  final String value;
  final Color? valueColor;
  const _MiniMetric(this.label, this.value, {this.valueColor});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 10, color: onSurface.withValues(alpha: 0.55))),
        Text(
          value,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: valueColor ?? onSurface,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
