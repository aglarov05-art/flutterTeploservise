/// Раздел «Заявки» (5-шаговый замкнутый контур «Обращения жителей ↔ Телеметрия → Пост-контроль»)
/// и встраиваемая карточка верификации [IncidentTelemetryVerificationCard] для экрана инцидента.
///
/// Стиль iOS 27.2.1 Liquid Glass, адаптивно для Mobile (`375×812`), Web, macOS и Windows (`1440×900+`).
/// Охват PDF v2: Слайды 2, 3, 10, 11, 12.
/// 100% Web-совместим, 0 `dart:io`.
library;

import '../../../utils/error_message_mapper.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../providers/boiler_digital_twin_provider.dart';
import '../../../services/equipment_service.dart';
import '../../../services/telemetry_service.dart';
import '../../../utils/realtime_screen_mixin.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';
import '../../../utils/directory_search.dart';

String _formatSlaMinutes(int? minutes) {
  if (minutes == null || minutes < 0) return '—';
  if (minutes < 60) return '$minutes мин';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m > 0 ? '$h ч $m мин' : '$h ч';
}

class TwinAppealsTab extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final bool visible;
  final bool canWrite;
  final void Function(int incidentId)? onOpenIncidentById;
  final BoilerHouseAppealsModel? initialAppeals;
  final Future<void> Function(int incidentId)? onReverifyOverride;

  const TwinAppealsTab({
    super.key,
    required this.boilerHouseId,
    this.visible = true,
    this.canWrite = false,
    this.onOpenIncidentById,
    this.initialAppeals,
    this.onReverifyOverride,
  });

  @override
  ConsumerState<TwinAppealsTab> createState() => _TwinAppealsTabState();
}

class _TwinAppealsTabState extends ConsumerState<TwinAppealsTab>
    with RealtimeScreenMixin<TwinAppealsTab> {
  BoilerHouseAppealsModel? _data;
  bool _loading = false;
  String? _error;
  String? _verdictFilter; // null | confirmed | not_confirmed | insufficient_data
  String _statusFilter = 'all'; // all | open | resolved
  final TextEditingController _searchCtrl = TextEditingController();
  String _search = '';
  final Set<int> _busyIds = <int>{};

  @override
  void initState() {
    super.initState();
    subscribeRealtime(
      const {'incident', 'telemetry_verification', 'boiler_telemetry_alert'},
      where: (e) => widget.visible && affectsBoilerHouse(e, widget.boilerHouseId),
      readsFromServer: true,
      onEvents: (_) => _load(),
    );
    _data = widget.initialAppeals;
    if (widget.initialAppeals == null) {
      Future.microtask(_load);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant TwinAppealsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialAppeals != null && widget.initialAppeals != oldWidget.initialAppeals) {
      _data = widget.initialAppeals;
    } else if (widget.initialAppeals == null && widget.visible &&
        (!oldWidget.visible || widget.boilerHouseId != oldWidget.boilerHouseId)) {
      if (widget.boilerHouseId != oldWidget.boilerHouseId) _data = null;
      _load();
    }
  }

  int _request = 0;

  Future<void> _load() async {
    if (!mounted || widget.initialAppeals != null) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      if (_data == null) _error = null;
    });
    try {
      final res = await ref.read(telemetryServiceProvider).fetchBoilerHouseAppeals(
            widget.boilerHouseId,
          );
      if (mounted && request == _request) {
        setState(() {
          _data = res;
          _error = null;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted && request == _request) {
        setState(() {
          _error = ErrorMessageMapper.map(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _reverify(int incidentId) async {
    if (_busyIds.contains(incidentId)) return;
    setState(() => _busyIds.add(incidentId));
    try {
      if (widget.onReverifyOverride != null) {
        await widget.onReverifyOverride!(incidentId);
        return;
      }
      await ref.read(telemetryServiceProvider).verifyIncidentTelemetry(incidentId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Сопоставление с телеметрией обновлено')),
        );
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка проверки телеметрии: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(incidentId));
    }
  }

  Future<void> _applyDraftToGis(int incidentId, String? version) async {
    if (_busyIds.contains(incidentId)) return;
    setState(() => _busyIds.add(incidentId));
    try {
      await ref.read(telemetryServiceProvider).updateAppealTelemetryDecision(
            incidentId,
            ifUnmodifiedSince: version,
            applyDraftToGisAnswer: true,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Черновик ответа подставлен в ГИС ЖКХ')),
        );
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка сохранения ответа: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(incidentId));
    }
  }

  static String _fmtDateTime(DateTime dt) {
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.day)}.${two(l.month)}.${l.year} ${two(l.hour)}:${two(l.minute)}';
  }

  static String _fmtTime(DateTime dt) {
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.hour)}:${two(l.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    if (widget.initialAppeals == null && widget.visible) {
      ref.listen(telemetryAlertsProvider, (_, next) {
        final data = next.asData?.value;
        if (data?['boiler_house_id'] == widget.boilerHouseId &&
            (data?['event_code'] == 'appeal_recovery_verified' ||
             data?['event_code'] == 'appeal_recovery_relapse')) {
          _load();
        }
      });
    }
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    final data = _data;
    final q = _search.trim().toLowerCase();
    final search = AddressSearchQuery(q);
    final filtered = (data?.items ?? const <AppealVerificationItemModel>[]).where((item) {
      final verification = item.verification;
      final vCode = verification == null || verification.isTraining
          ? 'insufficient_data'
          : verification.verdict;
      if (_verdictFilter != null && vCode != _verdictFilter) return false;
      if (_statusFilter == 'open' && !const {'open', 'in_progress'}.contains(item.effectiveStatus)) {
        return false;
      }
      if (_statusFilter == 'resolved' && !const {'resolved', 'closed'}.contains(item.effectiveStatus)) {
        return false;
      }
      if (q.isNotEmpty) {
        final hay = [
          item.title,
          item.description ?? '',
          item.gisAppealNumber ?? '',
          item.gisAddress ?? '',
          item.houseAddresses.join(' '),
          '${item.incidentId}',
        ].join(' ').toLowerCase();
        if (!hay.contains(q) &&
            !search.matches(item.gisAddress ?? '', extra: item.houseAddresses)) {
          return false;
        }
      }
      return true;
    }).toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 680;

        return Column(
          key: const ValueKey('twin_tab_appeals_body'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Шапка iOS 27.2.1 Liquid Glass + поиск + схема 5-шагового контура
            IosGlassCard(
              padding: EdgeInsets.all(isCompact ? 12 : 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isCompact) ...[
                    _buildHeaderTitle(theme, onSurface, accent),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: IosSearchBar(
                            controller: _searchCtrl,
                            hintText: 'Поиск по адресу, ГИС №, жалобе...',
                            height: 40,
                            onChanged: (v) => setState(() => _search = v),
                            onClear: () => setState(() => _search = ''),
                          ),
                        ),
                        if (widget.initialAppeals == null) ...[
                          const SizedBox(width: 8),
                          IosCircleIconButton(
                            icon: Icons.refresh_rounded,
                            tooltip: 'Обновить заявки',
                            size: 36,
                            iconSize: 18,
                            onPressed: _loading ? null : _load,
                          ),
                        ],
                      ],
                    ),
                  ] else
                    Row(
                      children: [
                        Expanded(child: _buildHeaderTitle(theme, onSurface, accent)),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 280,
                          child: IosSearchBar(
                            controller: _searchCtrl,
                            hintText: 'Поиск по адресу, ГИС №, жалобе...',
                            height: 40,
                            onChanged: (v) => setState(() => _search = v),
                            onClear: () => setState(() => _search = ''),
                          ),
                        ),
                        if (widget.initialAppeals == null) ...[
                          const SizedBox(width: 8),
                          IosCircleIconButton(
                            icon: Icons.refresh_rounded,
                            tooltip: 'Обновить заявки',
                            size: 36,
                            iconSize: 18,
                            onPressed: _loading ? null : _load,
                          ),
                        ],
                      ],
                    ),
                  if (data != null) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _AppealFilterPill(
                          key: const ValueKey('appeals_cnt_all'),
                          label: 'Всего',
                          count: data.total,
                          color: accent,
                          selected: _verdictFilter == null && _statusFilter == 'all',
                          onTap: () => setState(() {
                            _verdictFilter = null;
                            _statusFilter = 'all';
                          }),
                        ),
                        _AppealFilterPill(
                          key: const ValueKey('appeals_cnt_confirmed'),
                          label: 'Подтверждено данными',
                          count: data.confirmedCount,
                          color: red,
                          selected: _verdictFilter == 'confirmed',
                          onTap: () => setState(() {
                            _verdictFilter = _verdictFilter == 'confirmed' ? null : 'confirmed';
                          }),
                        ),
                        _AppealFilterPill(
                          key: const ValueKey('appeals_cnt_not_confirmed'),
                          label: 'Не подтверждено',
                          count: data.notConfirmedCount,
                          color: green,
                          selected: _verdictFilter == 'not_confirmed',
                          onTap: () => setState(() {
                            _verdictFilter =
                                _verdictFilter == 'not_confirmed' ? null : 'not_confirmed';
                          }),
                        ),
                        if (data.insufficientCount > 0)
                          _AppealFilterPill(
                            label: 'Нет данных',
                            count: data.insufficientCount,
                            color: onSurface.withValues(alpha: 0.55),
                            selected: _verdictFilter == 'insufficient_data',
                            onTap: () => setState(() {
                              _verdictFilter = _verdictFilter == 'insufficient_data'
                                  ? null
                                  : 'insufficient_data';
                            }),
                          ),
                        _AppealFilterPill(
                          label: 'В работе',
                          count: data.inProgressCount,
                          color: orange,
                          selected: _statusFilter == 'open',
                          onTap: () => setState(() {
                            _statusFilter = _statusFilter == 'open' ? 'all' : 'open';
                          }),
                        ),
                        _AppealFilterPill(
                          label: 'Завершено',
                          count: data.resolvedCount,
                          color: green,
                          selected: _statusFilter == 'resolved',
                          onTap: () => setState(() {
                            _statusFilter = _statusFilter == 'resolved' ? 'all' : 'resolved';
                          }),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),

            if (_error != null && data != null)
              Semantics(
                liveRegion: true,
                child: TextButton.icon(
                  onPressed: _loading ? null : _load,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Не удалось обновить заявки. Показан предыдущий список. Повторить'),
                ),
              ),
            if (_loading && data == null)
              const Padding(
                padding: EdgeInsets.all(36),
                child: Center(child: CircularProgressIndicator.adaptive()),
              )
            else if (_error != null && data == null)
              IosGlassCard(
                child: IosEmptyState(
                  icon: Icons.cloud_off_rounded,
                  iconColor: red,
                  title: 'Не удалось загрузить обращения',
                  subtitle: _error!,
                  action: FilledButton.tonalIcon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('Повторить'),
                  ),
                ),
              )
            else if (data != null) ...[
              // SLA и пост-контроль сводка (адаптивная сетка 4 / 2 колонки)
              IosGlassCard(
                padding: const EdgeInsets.all(12),
                child: LayoutBuilder(
                  builder: (ctx, box) {
                    final cols = box.maxWidth >= 680 ? 4 : 2;
                    const spacing = 8.0;
                    final tileW = (box.maxWidth - spacing * (cols - 1)) / cols;
                    final tiles = [
                      _AppealSlaTile(
                        icon: Icons.bolt_rounded,
                        label: 'Средняя реакция',
                        value: _formatSlaMinutes(data.avgResponseSlaMinutes),
                        color: accent,
                      ),
                      _AppealSlaTile(
                        icon: Icons.timer_outlined,
                        label: 'Среднее устранение',
                        value: _formatSlaMinutes(data.avgResolutionSlaMinutes),
                        color: accent,
                      ),
                      _AppealSlaTile(
                        icon: Icons.verified_rounded,
                        label: 'Восстановление OK',
                        value: '${data.verifiedRecoveryCount}',
                        color: green,
                      ),
                      _AppealSlaTile(
                        icon: Icons.replay_circle_filled_rounded,
                        label: 'Рецидивы',
                        value: '${data.relapseCount}',
                        color: data.relapseCount > 0 ? red : onSurface.withValues(alpha: 0.52),
                      ),
                    ];
                    return Wrap(
                      spacing: spacing,
                      runSpacing: spacing,
                      children: [
                        for (final t in tiles) SizedBox(width: tileW, child: t),
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),

              if (filtered.isEmpty)
                IosGlassCard(
                  child: IosEmptyState(
                    icon: Icons.mark_chat_read_rounded,
                    iconColor: accent,
                    title: 'Обращения не найдены',
                    subtitle: (_verdictFilter != null ||
                            _statusFilter != 'all' ||
                            _search.trim().isNotEmpty)
                        ? 'Нет заявок, соответствующих выбранным фильтрам.'
                        : 'По домам этой котельной ещё нет обращений и заявок.',
                    action: (_verdictFilter != null ||
                            _statusFilter != 'all' ||
                            _search.trim().isNotEmpty)
                        ? FilledButton.tonalIcon(
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() {
                                _search = '';
                                _verdictFilter = null;
                                _statusFilter = 'all';
                              });
                            },
                            icon: const Icon(Icons.filter_alt_off_rounded, size: 17),
                            label: const Text('Сбросить фильтры'),
                          )
                        : null,
                  ),
                )
              else
                for (final item in filtered) ...[
                  _AppealCard(
                    item: item,
                    canWrite: widget.canWrite,
                    isBusy: _busyIds.contains(item.incidentId),
                    accent: accent,
                    green: green,
                    orange: orange,
                    red: red,
                    fmtDateTime: _fmtDateTime,
                    fmtTime: _fmtTime,
                    onReverify: () => _reverify(item.incidentId),
                    onApplyDraft: () => _applyDraftToGis(item.incidentId, item.verification?.updatedAt),
                    onOpenIncident: widget.onOpenIncidentById != null
                        ? () => widget.onOpenIncidentById!(item.incidentId)
                        : null,
                  ),
                  const SizedBox(height: 10),
                ],
            ],
          ],
        );
      },
    );
  }

  Widget _buildHeaderTitle(ThemeData theme, Color onSurface, Color accent) {
    return Row(
      children: [
        IosSquircleIcon(
          icon: Icons.support_agent_rounded,
          color: accent,
          size: 38,
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Обращения жителей и верификация по телеметрии',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.25,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                '01 Привязка → 02 Анализ → 03 Вердикт → 04 Устранение → 05 Пост-контроль',
                style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.60)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AppealFilterPill extends StatelessWidget {
  final String label;
  final int count;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  const _AppealFilterPill({
    super.key,
    required this.label,
    required this.count,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final bg = selected
        ? color.withAlpha(isDark ? 44 : 26)
        : (isDark ? Colors.white.withAlpha(12) : Colors.black.withAlpha(8));
    final border = selected ? color.withAlpha(isDark ? 115 : 88) : AppTheme.glassBorder(context);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: border, width: selected ? 1.0 : 0.7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '$label: $count',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: selected ? color : onSurface.withValues(alpha: 0.78),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AppealSlaTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _AppealSlaTile({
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
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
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
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.58)),
                ),
                const SizedBox(height: 1),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: color,
                    fontFeatures: const [FontFeature.tabularFigures()],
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

/// Визуальный 5-шаговый индикатор замкнутого контура (Слайд 10–11 PDF).
class _FiveStepProgressStrip extends StatelessWidget {
  final IncidentTelemetryVerificationModel? verif;
  final String? incidentStatus;

  const _FiveStepProgressStrip({
    required this.verif,
    this.incidentStatus,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final muted = onSurface.withValues(alpha: 0.35);

    final v = verif;
    final step1Done = v?.boilerHouseId != null;
    final step2Done = v?.checkedToAt != null;
    final step3Color = v == null
        ? muted
        : (v.verdict == 'confirmed'
            ? red
            : (v.verdict == 'not_confirmed' ? green : orange));
    final isResolved = const {'resolved', 'closed'}.contains(incidentStatus) ||
        v?.resolutionSlaMinutes != null ||
        (v != null && v.recoveryStatus != 'not_started');
    final step4Color = isResolved ? green : (v != null ? orange : muted);
    final step5Color = v == null || v.recoveryStatus == 'not_started'
        ? muted
        : (v.recoveryStatus == 'verified'
            ? green
            : (v.recoveryStatus == 'relapse' ? red : orange));

    final steps = <(String, String, Color)>[
      ('01', 'Привязка', step1Done ? green : muted),
      ('02', 'Анализ', step2Done ? green : muted),
      ('03', 'Вердикт', step3Color),
      ('04', 'Работы', step4Color),
      ('05', 'Контроль', step5Color),
    ];

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final (numCode, name, col) in steps)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
            decoration: BoxDecoration(
              color: col.withAlpha(isDark ? 30 : 20),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: col.withAlpha(isDark ? 65 : 48), width: 0.7),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  numCode,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: col,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  name,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: col == muted ? onSurface.withValues(alpha: 0.55) : col,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _AppealCard extends StatelessWidget {
  final AppealVerificationItemModel item;
  final bool canWrite;
  final bool isBusy;
  final Color accent;
  final Color green;
  final Color orange;
  final Color red;
  final String Function(DateTime) fmtDateTime;
  final String Function(DateTime) fmtTime;
  final VoidCallback onReverify;
  final VoidCallback onApplyDraft;
  final VoidCallback? onOpenIncident;

  const _AppealCard({
    required this.item,
    required this.canWrite,
    required this.isBusy,
    required this.accent,
    required this.green,
    required this.orange,
    required this.red,
    required this.fmtDateTime,
    required this.fmtTime,
    required this.onReverify,
    required this.onApplyDraft,
    this.onOpenIncident,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final v = item.verification;
    final reply = v?.residentReplyForUse;
    final verdictColor = v == null || v.verdict == 'insufficient_data'
        ? onSurface.withValues(alpha: 0.55)
        : (v.verdict == 'confirmed' ? red : green);

    final addrLine = [
      if (item.houseAddresses.isNotEmpty)
        item.houseAddresses.join(', ')
      else if (item.gisAddress != null && item.gisAddress!.isNotEmpty)
        item.gisAddress!,
      if (item.gisPremisesNumber != null && item.gisPremisesNumber!.isNotEmpty)
        'кв./пом. ${item.gisPremisesNumber}',
    ].join(' · ');

    final recColor = v?.recoveryStatus == 'verified'
        ? green
        : (v?.recoveryStatus == 'relapse'
            ? red
            : (v?.recoveryStatus == 'pending' ? orange : onSurface.withValues(alpha: 0.52)));

    final evSup = (v?.telemetryEvidence['avg_supply_temp_c'] as num?)?.toDouble();
    final evTgt = (v?.telemetryEvidence['avg_supply_temp_target_c'] as num?)?.toDouble();
    final evRet = (v?.telemetryEvidence['avg_return_temp_c'] as num?)?.toDouble();
    final evDp = (v?.telemetryEvidence['min_delta_p_kgf'] as num?)?.toDouble();
    final evSamples = (v?.telemetryEvidence['samples_count'] as num?)?.toInt();

    return IosGlassCard(
      key: ValueKey('appeal_card_${item.incidentId}'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    item.gisAppealNumber != null
                        ? 'ГИС №${item.gisAppealNumber}'
                        : 'Заявка #${item.incidentId}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: accent),
                  ),
                  Text(
                    '· ${fmtDateTime(item.createdAt)}',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: onSurface.withValues(alpha: 0.58),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              if (item.isGisWithdrawn)
                IosStatusPill(label: 'Отозвано', color: Theme.of(context).colorScheme.onSurfaceVariant),
              if (v?.isTraining == true)
                IosStatusPill(label: 'Тренажёр', color: orange, showDot: true),
              IosStatusPill(
                label: v?.verdictLabel ?? 'Не проверено',
                color: verdictColor,
                showDot: true,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            item.title,
            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, letterSpacing: -0.15),
          ),
          if (addrLine.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.location_on_outlined, size: 14, color: onSurface.withValues(alpha: 0.55)),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      addrLine,
                      style: TextStyle(fontSize: 12.5, color: onSurface.withValues(alpha: 0.74)),
                    ),
                  ),
                ],
              ),
            ),
          if (item.description != null && item.description!.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                item.description!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: onSurface.withValues(alpha: 0.68), height: 1.35),
              ),
            ),
          const SizedBox(height: 10),
          if (!item.isGisWithdrawn)
            _FiveStepProgressStrip(verif: v, incidentStatus: item.effectiveStatus),

          // Блок «Сопоставление с данными»
          if (v != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: verdictColor.withAlpha(isDark ? 24 : 16),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: verdictColor.withAlpha(isDark ? 65 : 48), width: 0.8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Сопоставление с данными'
                    '${(v.checkedFromAt != null && v.checkedToAt != null) ? ' (${fmtTime(v.checkedFromAt!)}–${fmtTime(v.checkedToAt!)})' : ''}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: verdictColor),
                  ),
                  if (v.verdictSummary != null) ...[
                    const SizedBox(height: 4),
                    Text(v.verdictSummary!, style: const TextStyle(fontSize: 12.5, height: 1.35)),
                  ],
                  if (evSup != null || evRet != null || evDp != null || evSamples != null) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (evSup != null)
                          _EvidenceChip(
                            label: 'Подача',
                            value: '${TelemetryFormat.numRu(evSup)}°C (гр. ${TelemetryFormat.numRu(evTgt)}°C)',
                          ),
                        if (evRet != null)
                          _EvidenceChip(
                            label: 'Обратка',
                            value: '${TelemetryFormat.numRu(evRet)}°C',
                          ),
                        if (evDp != null)
                          _EvidenceChip(
                            label: 'Мин. ΔP',
                            value: '${TelemetryFormat.numRu(evDp, decimals: 2)} кгс/см²',
                          ),
                        if (evSamples != null && evSamples > 0)
                          _EvidenceChip(label: 'Замеров', value: '$evSamples'),
                      ],
                    ),
                  ],
                  if (v.disclaimerText != null && v.disclaimerText!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          size: 14,
                          color: onSurface.withValues(alpha: 0.55),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            v.disclaimerText!,
                            style: TextStyle(
                              fontSize: 11,
                              color: onSurface.withValues(alpha: 0.62),
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),

            // SLA и Пост-контроль восстановления (Шаг 05)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (!item.isGisWithdrawn) IosStatusPill(
                  label: 'Пост-контроль: ${v.recoveryLabel}',
                  color: recColor,
                  icon: v.recoveryStatus == 'verified'
                      ? Icons.verified_rounded
                      : (v.recoveryStatus == 'relapse'
                          ? Icons.warning_amber_rounded
                          : Icons.schedule_rounded),
                ),
                if (v.responseSlaMinutes != null)
                  IosStatusPill(
                    label: 'Реакция: ${_formatSlaMinutes(v.responseSlaMinutes)}',
                    color: accent,
                  ),
                if (!item.isGisWithdrawn && v.resolutionSlaMinutes != null)
                  IosStatusPill(
                    label: 'Устранение: ${_formatSlaMinutes(v.resolutionSlaMinutes)}',
                    color: accent,
                  ),
              ],
            ),
          ],

          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (canWrite)
                OutlinedButton.icon(
                  key: ValueKey('appeal_reverify_${item.incidentId}'),
                  onPressed: isBusy ? null : onReverify,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  ),
                  icon: isBusy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 15),
                  label: const Text('Перепроверить', style: TextStyle(fontSize: 12)),
                ),
              if (canWrite && reply != null && item.isGisAppeal && !item.isGisWithdrawn)
                FilledButton.tonalIcon(
                  onPressed: isBusy ? null : onApplyDraft,
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  ),
                  icon: const Icon(Icons.edit_note_rounded, size: 15),
                  label: const Text('Подставить в ГИС', style: TextStyle(fontSize: 12)),
                ),
              if (reply != null)
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: reply));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Черновик ответа скопирован')),
                    );
                  },
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  ),
                  icon: const Icon(Icons.copy_rounded, size: 14),
                  label: const Text('Копировать ответ', style: TextStyle(fontSize: 12)),
                ),
              if (onOpenIncident != null)
                TextButton.icon(
                  onPressed: onOpenIncident,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  ),
                  icon: const Icon(Icons.open_in_new_rounded, size: 14),
                  label: const Text('Открыть инцидент', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EvidenceChip extends StatelessWidget {
  final String label;
  final String value;
  const _EvidenceChip({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.white.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$label: ',
              style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.6)),
            ),
            TextSpan(
              text: value,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: onSurface,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Компактная встраиваемая карточка «Сопоставление с телеметрией» для [IncidentDetailScreen].
class IncidentTelemetryVerificationCard extends ConsumerStatefulWidget {
  final int incidentId;
  final bool isGisAppeal;
  final bool isGisWithdrawn;
  final bool canEdit;
  final String? incidentStatus;
  final int refreshToken;
  final VoidCallback? onAppliedToGis;
  final void Function(int boilerHouseId, String? boilerHouseAddress)?
      onOpenDigitalTwin;
  final IncidentTelemetryVerificationModel? initialVerification;

  const IncidentTelemetryVerificationCard({
    super.key,
    required this.incidentId,
    this.isGisAppeal = false,
    this.isGisWithdrawn = false,
    this.canEdit = false,
    this.incidentStatus,
    this.refreshToken = 0,
    this.onAppliedToGis,
    this.onOpenDigitalTwin,
    this.initialVerification,
  });

  @override
  ConsumerState<IncidentTelemetryVerificationCard> createState() =>
      _IncidentTelemetryVerificationCardState();
}

class _IncidentTelemetryVerificationCardState
    extends ConsumerState<IncidentTelemetryVerificationCard>
    with RealtimeScreenMixin<IncidentTelemetryVerificationCard> {
  IncidentTelemetryVerificationModel? _verif;
  bool _loading = false;
  bool _busy = false;
  int _selectedWindowMin = 120;

  @override
  void initState() {
    super.initState();
    subscribeRealtime(
      const {'telemetry_verification'},
      where: (e) {
        final id = e.entityData?['incident_id'] ?? e.changes?['incident_id'] ??
            (e.parentType == 'incident' ? e.parentId : null);
        return id == null || id.toString() == widget.incidentId.toString();
      },
      readsFromServer: true,
      onEvents: (_) {
        if (widget.initialVerification == null && widget.incidentId > 0) _load();
      },
    );
    _verif = widget.initialVerification;
    if (_verif != null) {
      _selectedWindowMin = _verif!.analysisWindowMinutes;
    }
    if (widget.initialVerification == null && widget.incidentId > 0) {
      Future.microtask(_load);
    }
  }

  @override
  void didUpdateWidget(covariant IncidentTelemetryVerificationCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialVerification != null &&
        widget.initialVerification != oldWidget.initialVerification) {
      _verif = widget.initialVerification;
      _selectedWindowMin = _verif!.analysisWindowMinutes;
      return;
    }
    if (widget.initialVerification == null &&
        widget.incidentId > 0 &&
        (oldWidget.incidentId != widget.incidentId ||
            oldWidget.incidentStatus != widget.incidentStatus ||
            oldWidget.refreshToken != widget.refreshToken)) {
      Future.microtask(_load);
    }
  }

  void _syncSummaryCache(IncidentTelemetryVerificationModel v) {
    try {
      ref.read(incidentVerificationsSummaryProvider.notifier).upsertFromVerification(v);
    } catch (_) {}
  }

  int _request = 0;

  Future<void> _load() async {
    if (!mounted || widget.initialVerification != null) return;
    final request = ++_request;
    setState(() => _loading = true);
    try {
      final v = await ref
          .read(telemetryServiceProvider)
          .fetchIncidentTelemetryVerification(widget.incidentId);
      if (mounted && request == _request) {
        setState(() {
          _verif = v;
          if (v != null) _selectedWindowMin = v.analysisWindowMinutes;
          _loading = false;
        });
        if (v != null) _syncSummaryCache(v);
      }
    } catch (_) {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  Future<void> _reverify({int? windowMinutes}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final v = await ref.read(telemetryServiceProvider).verifyIncidentTelemetry(
            widget.incidentId,
            windowMinutes: windowMinutes ?? _selectedWindowMin,
          );
      if (mounted) {
        setState(() {
          _verif = v;
          _selectedWindowMin = v.analysisWindowMinutes;
          _busy = false;
        });
        _syncSummaryCache(v);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка проверки телеметрии: $e')),
        );
      }
    }
  }

  Future<void> _updateDecision({String? decision, String? justification}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final v = await ref.read(telemetryServiceProvider).updateAppealTelemetryDecision(
            widget.incidentId,
            ifUnmodifiedSince: _verif?.updatedAt,
            dispatchDecision: decision,
            dispatchJustification: justification,
          );
      if (mounted) {
        setState(() {
          _verif = v;
          _busy = false;
        });
        _syncSummaryCache(v);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка сохранения решения: $e')),
        );
      }
    }
  }

  Future<void> _applyDraft() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final v = await ref.read(telemetryServiceProvider).updateAppealTelemetryDecision(
            widget.incidentId,
            ifUnmodifiedSince: _verif?.updatedAt,
            applyDraftToGisAnswer: true,
          );
      if (mounted) {
        setState(() {
          _verif = v;
          _busy = false;
        });
        _syncSummaryCache(v);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Черновик ответа подставлен в ГИС ЖКХ')),
        );
        widget.onAppliedToGis?.call();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось подставить ответ: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.initialVerification == null && widget.incidentId > 0) {
      ref.listen(telemetryAlertsProvider, (_, next) {
        final data = next.asData?.value;
        if ((data?['incident_id'] ?? data?['linked_incident_id']) == widget.incidentId) {
          _load();
        }
      });
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final accent = AppTheme.accent(context);

    final v = _verif;
    final reply = v?.residentReplyForUse;
    final vColor = v == null || v.verdict == 'insufficient_data'
        ? onSurface.withValues(alpha: 0.55)
        : (v.verdict == 'confirmed' ? red : green);
    final recColor = v?.recoveryStatus == 'verified'
        ? green
        : (v?.recoveryStatus == 'relapse'
            ? red
            : (v?.recoveryStatus == 'pending' ? orange : onSurface.withValues(alpha: 0.52)));

    final evSup = (v?.telemetryEvidence['avg_supply_temp_c'] as num?)?.toDouble();
    final evTgt = (v?.telemetryEvidence['avg_supply_temp_target_c'] as num?)?.toDouble();
    final evDp = (v?.telemetryEvidence['min_delta_p_kgf'] as num?)?.toDouble();

    return IosGlassCard(
      key: const ValueKey('incident_telemetry_verification_card'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IosSquircleIcon(
                    icon: Icons.fact_check_rounded,
                    color: accent,
                    size: 30,
                  ),
                  const SizedBox(width: 9),
                  const Flexible(
                    child: Text(
                      'Сопоставление с телеметрией',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              if (v?.isTraining == true)
                IosStatusPill(label: 'Тренажёр', color: orange, showDot: true),
              if (v != null)
                IosStatusPill(label: v.verdictLabel, color: vColor, showDot: true),
            ],
          ),
          const SizedBox(height: 10),
          if (widget.isGisWithdrawn)
            IosStatusPill(label: 'Отозвано', color: Theme.of(context).colorScheme.onSurfaceVariant)
          else
            _FiveStepProgressStrip(verif: v, incidentStatus: widget.incidentStatus),
          const SizedBox(height: 10),

          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: LinearProgressIndicator(minHeight: 2),
            )
          else if (v == null) ...[
            Text(
              'Сопоставление с данными котельной ещё не выполнялось.',
              style: TextStyle(fontSize: 12.5, color: onSurface.withValues(alpha: 0.65)),
            ),
            if (widget.canEdit) ...[
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _reverify,
                icon: const Icon(Icons.radar_rounded, size: 16),
                label: const Text('Сверить с телеметрией', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ] else ...[
            if (v.boilerHouseId != null) ...[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.factory_outlined,
                        size: 14,
                        color: onSurface.withValues(alpha: 0.62),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          v.boilerHouseAddress ?? 'Котельная #${v.boilerHouseId}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: onSurface.withValues(alpha: 0.78),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (widget.onOpenDigitalTwin != null)
                    TextButton.icon(
                      key: ValueKey('verif_card_open_twin_${v.boilerHouseId}'),
                      onPressed: () => widget.onOpenDigitalTwin!(
                        v.boilerHouseId!,
                        v.boilerHouseAddress,
                      ),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(Icons.view_in_ar_rounded, size: 14),
                      label: const Text(
                        'Цифровой двойник',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
            ],
            if (v.verdictSummary != null)
              Text(v.verdictSummary!, style: const TextStyle(fontSize: 12.5, height: 1.38)),
            if (evSup != null || evDp != null) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (evSup != null)
                    _EvidenceChip(
                      label: 'Подача',
                      value: '${TelemetryFormat.numRu(evSup)}°C (гр. ${TelemetryFormat.numRu(evTgt)}°C)',
                    ),
                  if (evDp != null)
                    _EvidenceChip(
                      label: 'Мин. ΔP',
                      value: '${TelemetryFormat.numRu(evDp, decimals: 2)} кгс/см²',
                    ),
                ],
              ),
            ],
            if (v.disclaimerText != null && v.disclaimerText!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.04)
                      : Colors.black.withValues(alpha: 0.03),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: onSurface.withValues(alpha: 0.55),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        v.disclaimerText!,
                        style: TextStyle(
                          fontSize: 11,
                          color: onSurface.withValues(alpha: 0.62),
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (!widget.isGisWithdrawn) IosStatusPill(
                  label: 'Пост-контроль: ${v.recoveryLabel}',
                  color: recColor,
                  icon: v.recoveryStatus == 'verified'
                      ? Icons.verified_rounded
                      : (v.recoveryStatus == 'relapse'
                          ? Icons.warning_amber_rounded
                          : Icons.schedule_rounded),
                ),
                if (v.responseSlaMinutes != null)
                  IosStatusPill(
                    label: 'Реакция: ${_formatSlaMinutes(v.responseSlaMinutes)}',
                    color: accent,
                  ),
                if (!widget.isGisWithdrawn && v.resolutionSlaMinutes != null)
                  IosStatusPill(
                    label: 'Устранение: ${_formatSlaMinutes(v.resolutionSlaMinutes)}',
                    color: accent,
                  ),
              ],
            ),
            if (widget.canEdit) ...[
              const SizedBox(height: 12),
              Text(
                'Обоснованность выезда (Шаг 03–04)',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: onSurface.withValues(alpha: 0.62),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (code, label, col) in [
                    ('confirmed_network', 'Сетевая проблема', red),
                    ('in_house_issue', 'Внутридомовая / УК', orange),
                    ('false_call', 'Холостой выезд', green),
                  ])
                    _InlineChoicePill(
                      label: label,
                      color: col,
                      selected: v.dispatchJustification == code,
                      enabled: !_busy,
                      onTap: () => _updateDecision(justification: code),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'Решение диспетчера',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: onSurface.withValues(alpha: 0.62),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (code, label) in const [
                    ('crew_dispatched', 'Выезд бригады'),
                    ('redirected_uk', 'Передано в УК'),
                    ('explained_remote', 'Разъяснено удалённо'),
                    ('monitoring', 'Наблюдение'),
                  ])
                    _InlineChoicePill(
                      label: label,
                      color: accent,
                      selected: v.dispatchDecision == code,
                      enabled: !_busy,
                      onTap: () => _updateDecision(decision: code),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _reverify,
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 15),
                    label: const Text('Перепроверить', style: TextStyle(fontSize: 12)),
                  ),
                  if (widget.isGisAppeal && !widget.isGisWithdrawn && reply != null)
                    FilledButton.tonalIcon(
                      onPressed: _busy ? null : _applyDraft,
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                      ),
                      icon: const Icon(Icons.edit_note_rounded, size: 15),
                      label: const Text('Подставить в ГИС', style: TextStyle(fontSize: 12)),
                    ),
                  if (reply != null)
                    TextButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: reply));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Черновик ответа скопирован')),
                        );
                      },
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      ),
                      icon: const Icon(Icons.copy_rounded, size: 14),
                      label: const Text('Копировать ответ', style: TextStyle(fontSize: 12)),
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _InlineChoicePill extends StatelessWidget {
  final String label;
  final Color color;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  const _InlineChoicePill({
    required this.label,
    required this.color,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final bg = selected
        ? color.withAlpha(isDark ? 42 : 24)
        : (isDark ? Colors.white.withAlpha(12) : Colors.black.withAlpha(8));
    final border = selected ? color.withAlpha(isDark ? 110 : 85) : AppTheme.glassBorder(context);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: enabled
            ? () {
                HapticFeedback.selectionClick();
                onTap();
              }
            : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: border, width: selected ? 1.0 : 0.7),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? color : onSurface.withValues(alpha: 0.76),
            ),
          ),
        ),
      ),
    );
  }
}
