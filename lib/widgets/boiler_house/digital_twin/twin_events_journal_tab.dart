/// Полноценный раздел «Журнал» Цифрового двойника котельной (Слайд 9 PDF v2).
///
/// Возможности:
/// - 3-уровневая классификация (`Предупреждение` | `Авария` | `Критическая`) со счётчиками и быстрым фильтром;
/// - цепочка реагирования: Событие → Уведомление → Квитирование (с комментарием и фиксацией MTTA) → Эскалация;
/// - переключатель охвата: `Эта котельная` | `Все котельные`;
/// - сводка SLA: среднее время реакции (`MTTA`), среднее устранение (`MTTR`), число эскалаций;
/// - выгрузка журнала в Excel (`.xlsx`) через [FileExportHelper] (Web / Desktop / Mobile, 0 `dart:io`).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../services/file_export_helper.dart';
import '../../../services/telemetry_service.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';

class TwinEventsJournalTab extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final String boilerHouseAddress;
  final List<BoilerTelemetryEventModel> fallbackEvents;
  final TelemetryEventsJournalModel? initialJournal;
  final bool canAck;
  final bool canCreateIncident;
  final Future<void> Function(BoilerTelemetryEventModel ev, String? comment)? onAck;
  final Future<void> Function(BoilerTelemetryEventModel ev)? onEscalate;
  final Future<void> Function(BoilerTelemetryEventModel ev)? onCreateOrOpenIncident;

  const TwinEventsJournalTab({
    super.key,
    required this.boilerHouseId,
    required this.boilerHouseAddress,
    this.fallbackEvents = const [],
    this.initialJournal,
    this.canAck = false,
    this.canCreateIncident = false,
    this.onAck,
    this.onEscalate,
    this.onCreateOrOpenIncident,
  });

  @override
  ConsumerState<TwinEventsJournalTab> createState() => _TwinEventsJournalTabState();
}

class _TwinEventsJournalTabState extends ConsumerState<TwinEventsJournalTab> {
  TelemetryEventsJournalModel? _journal;
  bool _loading = false;
  bool _exporting = false;
  bool _allBoilerHouses = false;
  String? _severityFilter; // null | warning | alarm | critical
  String _statusFilter = 'all'; // all | open | active | acknowledged | escalated | resolved
  String _search = '';

  @override
  void initState() {
    super.initState();
    if (widget.initialJournal != null) {
      _journal = widget.initialJournal;
    } else {
      _journal = _buildFallbackJournal(widget.fallbackEvents);
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant TwinEventsJournalTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialJournal != null && widget.initialJournal != oldWidget.initialJournal) {
      _journal = widget.initialJournal;
    } else if (widget.initialJournal == null &&
        widget.fallbackEvents != oldWidget.fallbackEvents &&
        !_allBoilerHouses) {
      _journal = _buildFallbackJournal(widget.fallbackEvents);
    }
  }

  TelemetryEventsJournalModel _buildFallbackJournal(List<BoilerTelemetryEventModel> list) {
    final mttas = list.where((e) => e.mttaSeconds != null).map((e) => e.mttaSeconds!).toList();
    final mttrs = list.where((e) => e.mttrSeconds != null).map((e) => e.mttrSeconds!).toList();
    return TelemetryEventsJournalModel(
      total: list.length,
      warningCount: list.where((e) => e.severity == 'warning').length,
      alarmCount: list.where((e) => e.severity == 'alarm').length,
      criticalCount: list.where((e) => e.severity == 'critical').length,
      activeCount: list.where((e) => e.isActive).length,
      escalatedCount: list.where((e) => e.isEscalated).length,
      avgMttaSeconds: mttas.isEmpty
          ? null
          : (mttas.reduce((a, b) => a + b) / mttas.length).round(),
      avgMttrSeconds: mttrs.isEmpty
          ? null
          : (mttrs.reduce((a, b) => a + b) / mttrs.length).round(),
      items: list,
    );
  }

  Future<void> _load() async {
    if (widget.initialJournal != null) return;
    setState(() => _loading = true);
    try {
      final res = await ref.read(telemetryServiceProvider).fetchEventsJournal(
            boilerHouseId: _allBoilerHouses ? null : widget.boilerHouseId,
            severity: _severityFilter,
            status: (_statusFilter == 'all' || _statusFilter == 'escalated')
                ? null
                : _statusFilter,
            escalatedOnly: _statusFilter == 'escalated',
            search: _search.trim().isEmpty ? null : _search.trim(),
          );
      if (mounted) {
        setState(() {
          _journal = res;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  List<BoilerTelemetryEventModel> _visibleItems(TelemetryEventsJournalModel j) {
    if (widget.initialJournal == null) return j.items;
    final needle = _search.trim().toLowerCase();
    return j.items.where((e) {
      if (_severityFilter != null && e.severity != _severityFilter) return false;
      if (_statusFilter == 'open' && !e.isActive) return false;
      if (_statusFilter == 'active' && e.status != 'active') return false;
      if (_statusFilter == 'acknowledged' && e.status != 'acknowledged') return false;
      if (_statusFilter == 'resolved' && e.status != 'resolved') return false;
      if (_statusFilter == 'escalated' && !e.isEscalated) return false;
      if (needle.isNotEmpty &&
          !e.title.toLowerCase().contains(needle) &&
          !(e.description ?? '').toLowerCase().contains(needle) &&
          !(e.boilerHouseAddress ?? widget.boilerHouseAddress).toLowerCase().contains(needle)) {
        return false;
      }
      return true;
    }).toList();
  }

  Future<void> _handleAckDialog(BoilerTelemetryEventModel ev) async {
    final ctrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Квитировать событие'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(ev.title, style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Комментарий диспетчера (опционально)',
                hintText: 'Например: направлена бригада №2',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Принять в работу')),
        ],
      ),
    );
    final comment = ctrl.text.trim();
    ctrl.dispose();
    if (confirmed != true) return;
    if (widget.onAck != null) {
      await widget.onAck!(ev, comment.isEmpty ? null : comment);
    } else {
      await ref.read(telemetryServiceProvider).acknowledgeEvent(
            ev.boilerHouseId,
            ev.id,
            comment: comment.isEmpty ? null : comment,
          );
    }
    await _load();
  }

  Future<void> _handleEscalate(BoilerTelemetryEventModel ev) async {
    if (widget.onEscalate != null) {
      await widget.onEscalate!(ev);
    } else {
      await ref.read(telemetryServiceProvider).escalateEvent(ev.boilerHouseId, ev.id);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Событие «${ev.title}» эскалировано руководителю')),
      );
    }
    await _load();
  }

  Future<void> _handleExportXlsx() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await ref.read(telemetryServiceProvider).downloadEventsJournalXlsx(
            boilerHouseId: _allBoilerHouses ? null : widget.boilerHouseId,
            severity: _severityFilter,
            status: (_statusFilter == 'all' || _statusFilter == 'escalated')
                ? null
                : _statusFilter,
          );
      if (bytes.isNotEmpty) {
        await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: 'telemetry_journal_${_allBoilerHouses ? 'all' : widget.boilerHouseId}.xlsx',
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

  String _formatDateTime(DateTime dt) {
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.hour)}:${two(l.minute)}:${two(l.second)}\n${two(l.day)}.${two(l.month)}.${l.year}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final brightness = theme.brightness;
    final isDark = brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final warnColor = TelemetryFormat.statusColor('warning', brightness);
    final alarmColor = TelemetryFormat.statusColor('alarm', brightness);
    final critColor = TelemetryFormat.statusColor('critical', brightness);

    final journal = _journal ?? _buildFallbackJournal(widget.fallbackEvents);
    final items = _visibleItems(journal);

    return Column(
      key: const ValueKey('twin_tab_journal_body'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Заголовок + охват + кнопка Excel
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Журнал событий и реагирования',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
                Text(
                  'Событие → Уведомление → Квитирование → Эскалация',
                  style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.6)),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('Эта котельная', style: TextStyle(fontSize: 11.5))),
                    ButtonSegment(value: true, label: Text('Все котельные', style: TextStyle(fontSize: 11.5))),
                  ],
                  selected: {_allBoilerHouses},
                  onSelectionChanged: (set) {
                    setState(() => _allBoilerHouses = set.first);
                    _load();
                  },
                ),
                if (widget.initialJournal == null)
                  OutlinedButton.icon(
                    key: const ValueKey('journal_export_xlsx_btn'),
                    onPressed: _exporting ? null : _handleExportXlsx,
                    icon: _exporting
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.table_view_rounded, size: 16),
                    label: const Text('Excel', style: TextStyle(fontSize: 12)),
                  ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),

        // 3 карточки-уровня (Слайд 9 PDF) + SLA метрики
        LayoutBuilder(
          builder: (ctx, box) {
            final compact = box.maxWidth < 680;
            final cards = [
              _LevelFilterCard(
                key: const ValueKey('journal_level_warning'),
                title: 'Предупреждение',
                subtitle: 'Отклонение от графика > 3°C, КПД',
                count: journal.warningCount,
                color: warnColor,
                selected: _severityFilter == 'warning',
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _severityFilter = _severityFilter == 'warning' ? null : 'warning');
                  _load();
                },
              ),
              _LevelFilterCard(
                key: const ValueKey('journal_level_alarm'),
                title: 'Авария',
                subtitle: 'Останов котла, давление, утечка',
                count: journal.alarmCount,
                color: alarmColor,
                selected: _severityFilter == 'alarm',
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _severityFilter = _severityFilter == 'alarm' ? null : 'alarm');
                  _load();
                },
              ),
              _LevelFilterCard(
                key: const ValueKey('journal_level_critical'),
                title: 'Критическая',
                subtitle: 'Загазованность, потеря питания',
                count: journal.criticalCount,
                color: critColor,
                selected: _severityFilter == 'critical',
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _severityFilter = _severityFilter == 'critical' ? null : 'critical');
                  _load();
                },
              ),
            ];
            if (compact) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (int i = 0; i < cards.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    cards[i],
                  ],
                ],
              );
            }
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: cards[0]),
                  const SizedBox(width: 10),
                  Expanded(child: cards[1]),
                  const SizedBox(width: 10),
                  Expanded(child: cards[2]),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 10),

        // Полоса SLA + фильтры статуса + поиск
        IosGlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          borderRadius: 15,
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 6,
                children: [
                  _SlaBadge(
                    label: 'Ср. реакция (MTTA)',
                    value: TelemetryFormat.durationRu(journal.avgMttaSeconds),
                    color: accent,
                  ),
                  _SlaBadge(
                    label: 'Ср. устранение (MTTR)',
                    value: TelemetryFormat.durationRu(journal.avgMttrSeconds),
                    color: green,
                  ),
                  _SlaBadge(
                    label: 'Эскалировано',
                    value: '${journal.escalatedCount}',
                    color: journal.escalatedCount > 0 ? critColor : onSurface.withValues(alpha: 0.6),
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final st in const [
                    ('all', 'Все'),
                    ('open', 'Открытые'),
                    ('escalated', 'Эскалация'),
                    ('resolved', 'Устранено'),
                  ])
                    ChoiceChip(
                      key: ValueKey('journal_status_${st.$1}'),
                      label: Text(st.$2, style: const TextStyle(fontSize: 11.5)),
                      selected: _statusFilter == st.$1,
                      onSelected: (_) {
                        setState(() => _statusFilter = st.$1);
                        _load();
                      },
                    ),
                  SizedBox(
                    width: 170,
                    height: 34,
                    child: TextField(
                      onChanged: (v) {
                        setState(() => _search = v);
                        if (widget.initialJournal == null) _load();
                      },
                      style: const TextStyle(fontSize: 12),
                      decoration: InputDecoration(
                        hintText: 'Поиск события...',
                        prefixIcon: const Icon(Icons.search_rounded, size: 15),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        if (_loading)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (items.isEmpty)
          IosGlassCard(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text(
                'Событий по выбранным фильтрам нет — режим штатный',
                style: TextStyle(color: onSurface.withValues(alpha: 0.6)),
              ),
            ),
          )
        else
          Column(
            children: [
              for (final ev in items) ...[
                _JournalEventRow(
                  key: ValueKey('journal_event_${ev.id}'),
                  event: ev,
                  fallbackAddress: widget.boilerHouseAddress,
                  formattedTime: _formatDateTime(ev.triggeredAt),
                  isDark: isDark,
                  canAck: widget.canAck && ev.source != 'incident',
                  canCreateIncident: widget.canCreateIncident,
                  onAck: () => _handleAckDialog(ev),
                  onEscalate: () => _handleEscalate(ev),
                  onIncident: widget.onCreateOrOpenIncident != null
                      ? () => widget.onCreateOrOpenIncident!(ev)
                      : null,
                ),
                const SizedBox(height: 8),
              ],
            ],
          ),
      ],
    );
  }
}

class _LevelFilterCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final int count;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  const _LevelFilterCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.count,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
        decoration: BoxDecoration(
          color: selected
              ? color.withValues(alpha: isDark ? 0.24 : 0.13)
              : (isDark ? const Color(0xFF1C2026) : Colors.white),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? color : onSurface.withValues(alpha: isDark ? 0.09 : 0.08),
            width: selected ? 1.6 : 1.0,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 4,
              height: 40,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Уровень: $title',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: onSurface),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.6)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$count',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SlaBadge extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _SlaBadge({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          '$label: ',
          style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.62)),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 12.2,
            fontWeight: FontWeight.w800,
            color: color,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _JournalEventRow extends StatelessWidget {
  final BoilerTelemetryEventModel event;
  final String fallbackAddress;
  final String formattedTime;
  final bool isDark;
  final bool canAck;
  final bool canCreateIncident;
  final VoidCallback onAck;
  final VoidCallback onEscalate;
  final VoidCallback? onIncident;

  const _JournalEventRow({
    super.key,
    required this.event,
    required this.fallbackAddress,
    required this.formattedTime,
    required this.isDark,
    required this.canAck,
    required this.canCreateIncident,
    required this.onAck,
    required this.onEscalate,
    this.onIncident,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final brightness = Theme.of(context).brightness;
    final sevColor = TelemetryFormat.statusColor(event.severity, brightness);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);

    final statusLabel = event.status == 'resolved'
        ? 'Устранено'
        : (event.status == 'acknowledged' ? 'В работе (квитировано)' : 'Активно');
    final statusColor = event.status == 'resolved'
        ? green
        : (event.status == 'acknowledged' ? AppTheme.accent(context) : sevColor);

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: event.isActive
            ? sevColor.withValues(alpha: isDark ? 0.10 : 0.05)
            : (isDark ? const Color(0xFF1C2026) : Colors.white),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: event.isActive
              ? sevColor.withValues(alpha: 0.30)
              : onSurface.withValues(alpha: isDark ? 0.08 : 0.07),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 9,
                height: 9,
                margin: const EdgeInsets.only(top: 5),
                decoration: BoxDecoration(color: sevColor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: sevColor.withValues(alpha: isDark ? 0.25 : 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            event.severityLabel,
                            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: sevColor),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: isDark ? 0.22 : 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            statusLabel,
                            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: statusColor),
                          ),
                        ),
                        if (event.isEscalated)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: red.withValues(alpha: isDark ? 0.28 : 0.14),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Эскалация ур. ${event.escalationLevel}',
                              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: red),
                            ),
                          ),
                        Text(
                          event.boilerHouseAddress ?? fallbackAddress,
                          style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.56)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      event.title,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                    ),
                    if (event.description != null && event.description!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        event.description!,
                        style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.78)),
                      ),
                    ],
                    if (event.recommendation != null && event.recommendation!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Рекомендация: ${event.recommendation}',
                        style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.65)),
                      ),
                    ],
                    if (event.ackComment != null && event.ackComment!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Комментарий диспетчера: ${event.ackComment}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.accent(context),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formattedTime,
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 10.5,
                  color: onSurface.withValues(alpha: 0.54),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (event.mttaSeconds != null)
                Text(
                  'Реакция: ${TelemetryFormat.durationRu(event.mttaSeconds)}',
                  style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.6)),
                ),
              if (event.mttrSeconds != null)
                Text(
                  'Устранение: ${TelemetryFormat.durationRu(event.mttrSeconds)}',
                  style: TextStyle(fontSize: 11, color: green, fontWeight: FontWeight.w700),
                ),
              if (canAck && event.status == 'active')
                FilledButton.tonal(
                  key: ValueKey('journal_ack_${event.id}'),
                  onPressed: onAck,
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Text('Квитировать', style: TextStyle(fontSize: 11.5)),
                ),
              if (canAck && event.isActive && event.isSevere)
                OutlinedButton(
                  key: ValueKey('journal_escalate_${event.id}'),
                  onPressed: onEscalate,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Text('Эскалировать', style: TextStyle(fontSize: 11.5)),
                ),
              if (canCreateIncident && onIncident != null)
                OutlinedButton.icon(
                  onPressed: onIncident,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  icon: const Icon(Icons.campaign_outlined, size: 14),
                  label: Text(
                    event.linkedIncidentId != null
                        ? 'Инцидент #${event.linkedIncidentId}'
                        : 'Создать инцидент',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
