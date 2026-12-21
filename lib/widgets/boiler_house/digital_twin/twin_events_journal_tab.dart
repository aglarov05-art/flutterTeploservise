/// Полноценный раздел «Журнал» Цифрового двойника котельной в стиле **iOS 27.2.1 Liquid Glass** (Слайд 9 PDF v2).
///
/// Возможности:
/// - 3-уровневая классификация (`Предупреждение` | `Авария` | `Критическая`) со счётчиками и быстрым фильтром;
/// - цепочка реагирования: `Событие → Уведомление → Квитирование (MTTA) → Эскалация`;
/// - переключатель охвата (`Эта котельная` | `Все котельные`) и периода (`Все | 24 ч | 7 д | 30 д`);
/// - сводка SLA: `MTTA`, `MTTR`, число эскалаций;
/// - адаптивное представление: таблица на Desktop/Web (`>= 960px`), стеклянные iOS-карточки на Mobile;
/// - выгрузка отфильтрованного журнала в Excel (`.xlsx`) через [FileExportHelper] (0 `dart:io`).
library;

import '../../../utils/error_message_mapper.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../providers/boiler_digital_twin_provider.dart';
import '../../../services/file_export_helper.dart';
import '../../../services/equipment_service.dart';
import '../../../services/telemetry_service.dart';
import '../../../utils/realtime_screen_mixin.dart';
import '../../../utils/app_theme.dart';
import '../../controlled_dialog.dart';
import '../../ios_ui.dart';
import '../../../utils/directory_search.dart';

class TwinEventsJournalTab extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final String boilerHouseAddress;
  final List<BoilerTelemetryEventModel> fallbackEvents;
  final TelemetryEventsJournalModel? initialJournal;
  final bool visible;
  final Future<void> Function()? onChanged;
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
    this.visible = true,
    this.onChanged,
    this.canAck = false,
    this.canCreateIncident = false,
    this.onAck,
    this.onEscalate,
    this.onCreateOrOpenIncident,
  });

  @override
  ConsumerState<TwinEventsJournalTab> createState() => _TwinEventsJournalTabState();
}

class _TwinEventsJournalTabState extends ConsumerState<TwinEventsJournalTab>
    with RealtimeScreenMixin<TwinEventsJournalTab> {
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;

  TelemetryEventsJournalModel? _journal;
  static const _pageSize = 100;
  int _offset = 0;
  int _request = 0;
  bool _loading = false;
  bool _backgroundRefresh = false;
  bool _exporting = false;
  String? _loadError;
  final Set<int> _busyEventIds = <int>{};

  bool _allBoilerHouses = false;
  String? _severityFilter; // null | warning | alarm | critical
  String _statusFilter = 'all'; // all | open | active | acknowledged | escalated | resolved
  String _periodFilter = 'all'; // all | 24h | 7d | 30d
  String _search = '';

  @override
  void initState() {
    super.initState();
    subscribeRealtime(
      const {'boiler_telemetry_alert', 'incident'},
      where: (e) => _allBoilerHouses || affectsBoilerHouse(e, widget.boilerHouseId),
      readsFromServer: true,
      onEvents: (_) {
        if (widget.initialJournal == null && widget.visible) _load(offset: _offset, background: true);
      },
    );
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
    } else if (widget.initialJournal == null && widget.visible) {
      // Снимок двойника содержит лишь последние события, без сводки и истории.
      // Обновляем текущую страницу, сохраняя все фильтры и охват.
      if (widget.boilerHouseId != oldWidget.boilerHouseId) {
        _load();
      } else if (!oldWidget.visible ||
          (!identical(widget.fallbackEvents, oldWidget.fallbackEvents) &&
              !listEquals(_versions(widget.fallbackEvents), _versions(oldWidget.fallbackEvents)))) {
        _load(offset: _offset, background: true);
      }
    }
  }

  static List<Object> _versions(List<BoilerTelemetryEventModel> events) => [
    for (final e in events)
      (e.id, e.status, e.severity, e.escalationLevel, e.linkedIncidentId, e.acknowledgedAt, e.resolvedAt),
  ];

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  DateTime? get _computedDateFrom {
    final now = DateTime.now().toUtc();
    switch (_periodFilter) {
      case '24h':
        return now.subtract(const Duration(hours: 24));
      case '7d':
        return now.subtract(const Duration(days: 7));
      case '30d':
        return now.subtract(const Duration(days: 30));
      default:
        return null;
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

  Future<void> _load({int offset = 0, bool background = false}) async {
    if (!mounted || widget.initialJournal != null) return;
    if (background && (_loading || _backgroundRefresh || (_searchDebounce?.isActive ?? false))) return;
    _searchDebounce?.cancel();
    final request = ++_request;
    setState(() {
      _backgroundRefresh = background;
      _loading = !background;
      if (!background) _journal = const TelemetryEventsJournalModel();
      _loadError = null;
    });
    try {
      final res = await ref.read(telemetryServiceProvider).fetchEventsJournal(
            boilerHouseId: _allBoilerHouses ? null : widget.boilerHouseId,
            limit: _pageSize,
            offset: offset,
            severity: _severityFilter,
            status: (_statusFilter == 'all' || _statusFilter == 'escalated')
                ? null
                : _statusFilter,
            escalatedOnly: _statusFilter == 'escalated',
            dateFrom: _computedDateFrom,
            search: _search.trim().isEmpty ? null : _search.trim(),
          );
      if (mounted && request == _request) {
        if (offset > 0 && res.items.isEmpty) {
          await _load(offset: ((res.total - 1).clamp(0, offset - 1) ~/ _pageSize) * _pageSize);
          return;
        }
        setState(() {
          _offset = offset;
          _backgroundRefresh = false;
          _journal = res;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted && request == _request) {
        setState(() {
          _loading = false;
          _backgroundRefresh = false;
          _loadError = ErrorMessageMapper.map(e, fallback: 'Не удалось обновить журнал');
        });
      }
    }
  }

  void _onSearchChanged(String val) {
    setState(() => _search = val);
    if (widget.initialJournal != null) return;
    _request++;
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _load();
    });
  }

  List<BoilerTelemetryEventModel> _visibleItems(TelemetryEventsJournalModel j) {
    if (widget.initialJournal == null) return j.items;
    final needle = _search.trim().toLowerCase();
    final search = AddressSearchQuery(needle);
    final minDate = _computedDateFrom;
    return j.items.where((e) {
      if (_severityFilter != null && e.severity != _severityFilter) return false;
      if (_statusFilter == 'open' && !e.isActive) return false;
      if (_statusFilter == 'active' && e.status != 'active') return false;
      if (_statusFilter == 'acknowledged' && e.status != 'acknowledged') return false;
      if (_statusFilter == 'resolved' && e.status != 'resolved') return false;
      if (_statusFilter == 'escalated' && !e.isEscalated) return false;
      if (minDate != null && e.triggeredAt.toUtc().isBefore(minDate)) return false;
      if (needle.isNotEmpty &&
          !e.title.toLowerCase().contains(needle) &&
          !(e.description ?? '').toLowerCase().contains(needle) &&
          !search.matches(e.boilerHouseAddress ?? widget.boilerHouseAddress)) {
        return false;
      }
      return true;
    }).toList();
  }

  Future<void> _handleAckDialog(BoilerTelemetryEventModel ev) async {
    if (_busyEventIds.contains(ev.id)) return;
    final ctrl = TextEditingController();
    final confirmed = await showControlledDialog<bool>(
      controllers: [ctrl],
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            IosSquircleIcon(
              icon: Icons.done_all_rounded,
              color: AppTheme.accent(ctx),
              size: 32,
            ),
            const SizedBox(width: 10),
            const Expanded(child: Text('Квитировать событие')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(ev.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Комментарий диспетчера (опционально)',
                hintText: 'Например: направлена бригада №2',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Принять в работу'),
          ),
        ],
      ),
    );
    final comment = ctrl.text.trim();
    if (!mounted || confirmed != true) return;

    setState(() => _busyEventIds.add(ev.id));
    try {
      if (widget.onAck != null) {
        await widget.onAck!(ev, comment.isEmpty ? null : comment);
      } else {
        await ref.read(telemetryServiceProvider).acknowledgeEvent(
              ev.boilerHouseId,
              ev.id,
              comment: comment.isEmpty ? null : comment,
            );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Событие квитировано и принято в работу')),
        );
      }
      if (mounted) {
        if (widget.onChanged != null) unawaited(widget.onChanged!());
        await _load(offset: _offset);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка квитирования: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyEventIds.remove(ev.id));
    }
  }

  Future<void> _handleEscalate(BoilerTelemetryEventModel ev) async {
    if (_busyEventIds.contains(ev.id)) return;
    setState(() => _busyEventIds.add(ev.id));
    try {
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
      if (mounted) {
        if (widget.onChanged != null) unawaited(widget.onChanged!());
        await _load(offset: _offset);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка эскалации: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyEventIds.remove(ev.id));
    }
  }

  Future<void> _handleIncident(BoilerTelemetryEventModel ev) async {
    if (!_busyEventIds.add(ev.id)) return;
    setState(() {});
    try {
      await widget.onCreateOrOpenIncident!(ev);
      if (ev.linkedIncidentId == null) await _load(offset: _offset);
    } finally {
      if (mounted) setState(() => _busyEventIds.remove(ev.id));
    }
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
            escalatedOnly: _statusFilter == 'escalated',
            dateFrom: _computedDateFrom,
            search: _search.trim().isEmpty ? null : _search.trim(),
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
    if (widget.initialJournal == null && widget.visible) {
      ref.listen(telemetryAlertsProvider, (_, next) {
        final data = next.asData?.value;
        if (data != null && (_allBoilerHouses || data['boiler_house_id'] == widget.boilerHouseId)) {
          _load(offset: _offset, background: true);
        }
      });
    }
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

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final isDesktop = w >= 920;
        final isCompact = w < 640;

        return Column(
          key: const ValueKey('twin_tab_journal_body'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Шапка журнала + iOS Segmented охвата + Excel ──
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const IosSquircleIcon(
                      icon: Icons.event_note_rounded,
                      color: AppTheme.errorRedLight,
                      size: 34,
                      iconSize: 18,
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Журнал событий и реагирования',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.25,
                            ),
                          ),
                          Text(
                            'Событие → Уведомление → Квитирование → Эскалация',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: onSurface.withValues(alpha: 0.6),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 244,
                      child: IosSegmentedControl<bool>(
                        segments: const {
                          false: 'Эта котельная',
                          true: 'Все котельные',
                        },
                        selected: _allBoilerHouses,
                        onChanged: (val) {
                          HapticFeedback.selectionClick();
                          setState(() => _allBoilerHouses = val);
                          _load();
                        },
                      ),
                    ),
                    if (widget.initialJournal == null) ...[
                      IosCircleIconButton(
                        icon: Icons.refresh_rounded,
                        tooltip: 'Обновить журнал',
                        size: 36,
                        onPressed: _loading ? null : () => _load(offset: _offset),
                      ),
                      FilledButton.tonalIcon(
                        key: const ValueKey('journal_export_xlsx_btn'),
                        onPressed: _exporting ? null : _handleExportXlsx,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        icon: _exporting
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.table_view_rounded, size: 16),
                        label: const Text('Excel', style: TextStyle(fontSize: 12.2)),
                      ),
                    ],
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),

            // ── 3 карточки-фильтра уровней (Слайд 9 PDF, iOS 27.2.1 Liquid Glass) ──
            _buildLevelCards(
              compact: isCompact,
              journal: journal,
              warnColor: warnColor,
              alarmColor: alarmColor,
              critColor: critColor,
            ),
            const SizedBox(height: 10),

            // ── Стеклянная панель SLA + фильтры статуса/периода + IosSearchBar ──
            IosGlassCard(
              padding: const EdgeInsets.all(12),
              borderRadius: AppTheme.cardCornerRadius,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Строка 1: SLA KPI + период
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 6,
                        children: [
                          _SlaPill(
                            icon: Icons.timer_outlined,
                            label: 'MTTA',
                            value: TelemetryFormat.durationRu(journal.avgMttaSeconds),
                            color: accent,
                          ),
                          _SlaPill(
                            icon: Icons.verified_outlined,
                            label: 'MTTR',
                            value: TelemetryFormat.durationRu(journal.avgMttrSeconds),
                            color: green,
                          ),
                          _SlaPill(
                            icon: Icons.trending_up_rounded,
                            label: 'Эскалаций',
                            value: '${journal.escalatedCount}',
                            color: journal.escalatedCount > 0
                                ? critColor
                                : onSurface.withValues(alpha: 0.6),
                          ),
                        ],
                      ),
                      SizedBox(
                        width: isCompact ? double.infinity : 250,
                        child: IosSegmentedControl<String>(
                          segments: const {
                            'all': 'Все',
                            '24h': '24 ч',
                            '7d': '7 д',
                            '30d': '30 д',
                          },
                          selected: _periodFilter,
                          onChanged: (v) {
                            HapticFeedback.selectionClick();
                            setState(() => _periodFilter = v);
                            _load();
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Строка 2: статусные iOS-пилюли + поиск
                  if (w >= 760)
                    Row(
                      children: [
                        Expanded(
                          child: _buildStatusPills(accent, onSurface, isDark),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 240,
                          child: IosSearchBar(
                            controller: _searchCtrl,
                            hintText: 'Поиск события или объекта...',
                            height: 36,
                            onChanged: _onSearchChanged,
                          ),
                        ),
                      ],
                    )
                  else ...[
                    IosSearchBar(
                      controller: _searchCtrl,
                      hintText: 'Поиск события или объекта...',
                      height: 38,
                      onChanged: _onSearchChanged,
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      child: _buildStatusPills(accent, onSurface, isDark),
                    ),
                  ],
                ],
              ),
            ),

            if (_loadError != null) ...[
              const SizedBox(height: 8),
              IosGlassCard(
                borderRadius: 14,
                tintColor: critColor,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Text(
                  _loadError!,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: critColor),
                ),
              ),
            ],
            const SizedBox(height: 10),

            if (_loading)
              const Padding(
                padding: EdgeInsets.all(28),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (items.isEmpty && _loadError != null)
              TextButton(onPressed: _load, child: const Text('Повторить загрузку'))
            else if (items.isEmpty)
              IosGlassCard(
                borderRadius: AppTheme.cardCornerRadius,
                child: IosEmptyState(
                  icon: Icons.verified_user_rounded,
                  iconColor: green,
                  title: 'Событий нет',
                  subtitle: 'По выбранным фильтрам событий не найдено.',
                  action: (_severityFilter != null ||
                          _statusFilter != 'all' ||
                          _periodFilter != 'all' ||
                          _search.isNotEmpty)
                      ? OutlinedButton(
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() {
                              _severityFilter = null;
                              _statusFilter = 'all';
                              _periodFilter = 'all';
                              _search = '';
                            });
                            _load();
                          },
                          child: const Text('Сбросить фильтры'),
                        )
                      : null,
                ),
              )
            else if (isDesktop)
              IosGlassCard(
                borderRadius: AppTheme.cardCornerRadius,
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 92,
                            child: Text(
                              'Время',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: onSurface.withValues(alpha: 0.55),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 20,
                            child: Text(
                              'Объект и уровень',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: onSurface.withValues(alpha: 0.55),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            flex: 42,
                            child: Text(
                              'Событие и инженерная рекомендация',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: onSurface.withValues(alpha: 0.55),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            flex: 24,
                            child: Text(
                              'Состояние, SLA и действия',
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: onSurface.withValues(alpha: 0.55),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 0.75, color: onSurface.withValues(alpha: 0.08)),
                    for (int i = 0; i < items.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: 0.75,
                          indent: 16,
                          endIndent: 16,
                          color: onSurface.withValues(alpha: 0.06),
                        ),
                      _JournalDesktopRow(
                        key: ValueKey('journal_event_${items[i].id}'),
                        event: items[i],
                        fallbackAddress: widget.boilerHouseAddress,
                        formattedTime: _formatDateTime(items[i].triggeredAt),
                        isBusy: _busyEventIds.contains(items[i].id),
                        canAck: widget.canAck && items[i].source != 'incident',
                        canCreateIncident: widget.canCreateIncident,
                        onAck: () => _handleAckDialog(items[i]),
                        onEscalate: () => _handleEscalate(items[i]),
                        onIncident: widget.onCreateOrOpenIncident != null
                            ? () => _handleIncident(items[i])
                            : null,
                      ),
                    ],
                  ],
                ),
              )
            else
              Column(
                children: [
                  for (final ev in items) ...[
                    _JournalMobileCard(
                      key: ValueKey('journal_event_${ev.id}'),
                      event: ev,
                      fallbackAddress: widget.boilerHouseAddress,
                      formattedTime: _formatDateTime(ev.triggeredAt),
                      isBusy: _busyEventIds.contains(ev.id),
                      canAck: widget.canAck && ev.source != 'incident',
                      canCreateIncident: widget.canCreateIncident,
                      onAck: () => _handleAckDialog(ev),
                      onEscalate: () => _handleEscalate(ev),
                      onIncident: widget.onCreateOrOpenIncident != null
                          ? () => _handleIncident(ev)
                          : null,
                    ),
                    const SizedBox(height: 9),
                  ],
                ],
              ),
            if (!_loading && widget.initialJournal == null && journal.total > _pageSize)
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Предыдущая страница',
                    icon: const Icon(Icons.chevron_left),
                    onPressed: _offset == 0 ? null : () => _load(offset: _offset - _pageSize),
                  ),
                  Text('${_offset + 1}–${_offset + items.length} из ${journal.total}'),
                  IconButton(
                    tooltip: 'Следующая страница',
                    icon: const Icon(Icons.chevron_right),
                    onPressed: _offset + _pageSize >= journal.total
                        ? null : () => _load(offset: _offset + _pageSize),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _buildLevelCards({
    required bool compact,
    required TelemetryEventsJournalModel journal,
    required Color warnColor,
    required Color alarmColor,
    required Color critColor,
  }) {
    final cards = [
      _LevelFilterCard(
        key: const ValueKey('journal_level_warning'),
        icon: Icons.warning_amber_rounded,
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
        icon: Icons.error_outline_rounded,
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
        icon: Icons.gpp_maybe_rounded,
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
  }

  Widget _buildStatusPills(Color accent, Color onSurface, bool isDark) {
    const statuses = [
      ('all', 'Все'),
      ('open', 'Открытые'),
      ('escalated', 'Эскалация'),
      ('resolved', 'Устранено'),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final st in statuses) ...[
          GestureDetector(
            key: ValueKey('journal_status_${st.$1}'),
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _statusFilter = st.$1);
              _load();
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6.5),
              decoration: BoxDecoration(
                color: _statusFilter == st.$1
                    ? accent
                    : onSurface.withValues(alpha: isDark ? 0.08 : 0.05),
                borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                border: Border.all(
                  color: _statusFilter == st.$1
                      ? accent.withValues(alpha: 0.7)
                      : onSurface.withValues(alpha: isDark ? 0.1 : 0.06),
                  width: 0.75,
                ),
              ),
              child: Text(
                st.$2,
                style: TextStyle(
                  fontSize: 11.8,
                  fontWeight: _statusFilter == st.$1 ? FontWeight.w700 : FontWeight.w600,
                  color: _statusFilter == st.$1
                      ? Colors.white
                      : onSurface.withValues(alpha: 0.82),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
        ],
      ],
    );
  }
}

class _LevelFilterCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final int count;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  const _LevelFilterCard({
    super.key,
    required this.icon,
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
    return IosGlassCard(
      borderRadius: 18,
      tintColor: selected ? color : null,
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(12, 11, 13, 11),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 42,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(width: 10),
          IosSquircleIcon(
            icon: icon,
            color: color,
            size: 32,
            iconSize: 17,
            soft: !selected,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  'Уровень: $title',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: FontWeight.w800,
                    color: onSurface,
                    letterSpacing: -0.15,
                  ),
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
              fontSize: 22,
              fontWeight: FontWeight.w900,
              color: color,
              letterSpacing: -0.5,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _SlaPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _SlaPill({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.16 : 0.09),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: color.withValues(alpha: isDark ? 0.3 : 0.2), width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: color),
          const SizedBox(width: 5),
          Text(
            '$label: ',
            style: TextStyle(fontSize: 11.2, color: onSurface.withValues(alpha: 0.65)),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _JournalDesktopRow extends StatelessWidget {
  final BoilerTelemetryEventModel event;
  final String fallbackAddress;
  final String formattedTime;
  final bool isBusy;
  final bool canAck;
  final bool canCreateIncident;
  final VoidCallback onAck;
  final VoidCallback onEscalate;
  final VoidCallback? onIncident;

  const _JournalDesktopRow({
    super.key,
    required this.event,
    required this.fallbackAddress,
    required this.formattedTime,
    required this.isBusy,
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
    final isDark = brightness == Brightness.dark;
    final sevColor = TelemetryFormat.statusColor(event.severity, brightness);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);

    final statusLabel = event.status == 'resolved'
        ? 'Устранено'
        : (event.status == 'acknowledged' ? 'В работе' : 'Активно');
    final statusColor = event.status == 'resolved'
        ? green
        : (event.status == 'acknowledged' ? AppTheme.accent(context) : sevColor);

    return Container(
      color: event.isActive ? sevColor.withValues(alpha: isDark ? 0.08 : 0.04) : null,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(top: 4),
                  decoration: BoxDecoration(color: sevColor, shape: BoxShape.circle),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    formattedTime,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.35,
                      color: onSurface.withValues(alpha: 0.65),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  event.source == 'simulator' ? 'Тренажёр · ${event.boilerHouseAddress ?? fallbackAddress}' : event.boilerHouseAddress ?? fallbackAddress,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.2, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  children: [
                    IosStatusPill(label: event.severityLabel, color: sevColor),
                    if (event.isEscalated)
                      IosStatusPill(label: 'Эскалация ур. ${event.escalationLevel}', color: red),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 42,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  event.title,
                  style: const TextStyle(
                    fontSize: 13.4,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.15,
                  ),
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
                    style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.62)),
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
          const SizedBox(width: 12),
          Expanded(
            flex: 24,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IosStatusPill(showDot: true, label: statusLabel, color: statusColor),
                if (event.mttaSeconds != null || event.mttrSeconds != null) ...[
                  const SizedBox(height: 5),
                  Text(
                    [
                      if (event.mttaSeconds != null)
                        'Реакция ${TelemetryFormat.durationRu(event.mttaSeconds)}',
                      if (event.mttrSeconds != null)
                        'Устр. ${TelemetryFormat.durationRu(event.mttrSeconds)}',
                    ].join(' · '),
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 10.8,
                      color: onSurface.withValues(alpha: 0.6),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                const SizedBox(height: 7),
                _EventActionsWrap(
                  event: event,
                  alignment: WrapAlignment.end,
                  isBusy: isBusy,
                  canAck: canAck,
                  canCreateIncident: canCreateIncident,
                  onAck: onAck,
                  onEscalate: onEscalate,
                  onIncident: onIncident,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _JournalMobileCard extends StatelessWidget {
  final BoilerTelemetryEventModel event;
  final String fallbackAddress;
  final String formattedTime;
  final bool isBusy;
  final bool canAck;
  final bool canCreateIncident;
  final VoidCallback onAck;
  final VoidCallback onEscalate;
  final VoidCallback? onIncident;

  const _JournalMobileCard({
    super.key,
    required this.event,
    required this.fallbackAddress,
    required this.formattedTime,
    required this.isBusy,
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

    return IosGlassCard(
      borderRadius: 18,
      tintColor: event.isActive ? sevColor : null,
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IosStatusPill(showDot: true, label: event.severityLabel, color: sevColor),
                    IosStatusPill(label: statusLabel, color: statusColor),
                    if (event.isEscalated)
                      IosStatusPill(label: 'Эскалация ур. ${event.escalationLevel}', color: red),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formattedTime,
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 10.5,
                  color: onSurface.withValues(alpha: 0.56),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            event.source == 'simulator' ? 'Тренажёр · ${event.boilerHouseAddress ?? fallbackAddress}' : event.boilerHouseAddress ?? fallbackAddress,
            style: TextStyle(fontSize: 11.2, color: onSurface.withValues(alpha: 0.58)),
          ),
          const SizedBox(height: 3),
          Text(
            event.title,
            style: const TextStyle(fontSize: 13.8, fontWeight: FontWeight.w800),
          ),
          if (event.description != null && event.description!.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              event.description!,
              style: TextStyle(fontSize: 12.2, color: onSurface.withValues(alpha: 0.78)),
            ),
          ],
          if (event.recommendation != null && event.recommendation!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Рекомендация: ${event.recommendation}',
              style: TextStyle(fontSize: 11.6, color: onSurface.withValues(alpha: 0.65)),
            ),
          ],
          if (event.ackComment != null && event.ackComment!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Комментарий диспетчера: ${event.ackComment}',
              style: TextStyle(
                fontSize: 11.6,
                fontWeight: FontWeight.w600,
                color: AppTheme.accent(context),
              ),
            ),
          ],
          if (event.mttaSeconds != null || event.mttrSeconds != null) ...[
            const SizedBox(height: 7),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                if (event.mttaSeconds != null)
                  Text(
                    'Реакция: ${TelemetryFormat.durationRu(event.mttaSeconds)}',
                    style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.62)),
                  ),
                if (event.mttrSeconds != null)
                  Text(
                    'Устранение: ${TelemetryFormat.durationRu(event.mttrSeconds)}',
                    style: TextStyle(fontSize: 11, color: green, fontWeight: FontWeight.w700),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          _EventActionsWrap(
            event: event,
            alignment: WrapAlignment.start,
            isBusy: isBusy,
            canAck: canAck,
            canCreateIncident: canCreateIncident,
            onAck: onAck,
            onEscalate: onEscalate,
            onIncident: onIncident,
          ),
        ],
      ),
    );
  }
}

class _EventActionsWrap extends StatelessWidget {
  final BoilerTelemetryEventModel event;
  final WrapAlignment alignment;
  final bool isBusy;
  final bool canAck;
  final bool canCreateIncident;
  final VoidCallback onAck;
  final VoidCallback onEscalate;
  final VoidCallback? onIncident;

  const _EventActionsWrap({
    required this.event,
    required this.alignment,
    required this.isBusy,
    required this.canAck,
    required this.canCreateIncident,
    required this.onAck,
    required this.onEscalate,
    this.onIncident,
  });

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);
    return Wrap(
      alignment: alignment,
      spacing: 6,
      runSpacing: 6,
      children: [
        if (canAck && event.status == 'active')
          FilledButton.tonal(
            key: ValueKey('journal_ack_${event.id}'),
            onPressed: isBusy ? null : onAck,
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Квитировать', style: TextStyle(fontSize: 11.5)),
          ),
        if (canAck && event.isActive)
          OutlinedButton(
            key: ValueKey('journal_escalate_${event.id}'),
            onPressed: isBusy ? null : onEscalate,
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              foregroundColor: red,
              side: BorderSide(color: red.withValues(alpha: 0.45)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Эскалировать', style: TextStyle(fontSize: 11.5)),
          ),
        if (canCreateIncident && onIncident != null)
          OutlinedButton(
            onPressed: isBusy ? null : onIncident,
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: Text(
              event.linkedIncidentId != null
                  ? 'Инцидент #${event.linkedIncidentId}'
                  : 'Создать инцидент',
              style: const TextStyle(fontSize: 11.5),
            ),
          ),
      ],
    );
  }
}
