/// Раздел «Заявки» (5-шаговый замкнутый контур «Обращения жителей ↔ Телеметрия»)
/// и встраиваемая карточка верификации [IncidentTelemetryVerificationCard] для экрана инцидента.
///
/// Охват PDF v2: Слайды 2, 3, 10, 11, 12.
/// 100% Web-совместим, 0 `dart:io`, адаптивно для Desktop (`1440×900`) и Mobile (`375×812`).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../services/telemetry_service.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';

class TwinAppealsTab extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final bool canWrite;
  final void Function(int incidentId)? onOpenIncidentById;
  final BoilerHouseAppealsModel? initialAppeals;
  final Future<void> Function(int incidentId)? onReverifyOverride;

  const TwinAppealsTab({
    super.key,
    required this.boilerHouseId,
    this.canWrite = false,
    this.onOpenIncidentById,
    this.initialAppeals,
    this.onReverifyOverride,
  });

  @override
  ConsumerState<TwinAppealsTab> createState() => _TwinAppealsTabState();
}

class _TwinAppealsTabState extends ConsumerState<TwinAppealsTab> {
  BoilerHouseAppealsModel? _data;
  bool _loading = false;
  String? _error;
  String? _verdictFilter; // null | confirmed | not_confirmed | insufficient_data
  String _statusFilter = 'all'; // all | open | resolved

  @override
  void initState() {
    super.initState();
    _data = widget.initialAppeals;
    if (widget.initialAppeals == null) {
      Future.microtask(_load);
    }
  }

  @override
  void didUpdateWidget(covariant TwinAppealsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialAppeals != null && widget.initialAppeals != oldWidget.initialAppeals) {
      _data = widget.initialAppeals;
    } else if (widget.boilerHouseId != oldWidget.boilerHouseId && widget.initialAppeals == null) {
      _load();
    }
  }

  Future<void> _load() async {
    if (widget.initialAppeals != null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await ref.read(telemetryServiceProvider).fetchBoilerHouseAppeals(
            widget.boilerHouseId,
          );
      if (mounted) {
        setState(() {
          _data = res;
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

  Future<void> _reverify(int incidentId) async {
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
    }
  }

  Future<void> _applyDraftToGis(int incidentId) async {
    try {
      await ref.read(telemetryServiceProvider).updateAppealTelemetryDecision(
            incidentId,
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
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    final data = _data;
    final filtered = (data?.items ?? const <AppealVerificationItemModel>[]).where((item) {
      final vCode = item.verification?.verdict ?? 'insufficient_data';
      if (_verdictFilter != null && vCode != _verdictFilter) return false;
      if (_statusFilter == 'open' && !const {'open', 'in_progress'}.contains(item.status)) {
        return false;
      }
      if (_statusFilter == 'resolved' && !const {'resolved', 'closed'}.contains(item.status)) {
        return false;
      }
      return true;
    }).toList();

    return Column(
      key: const ValueKey('twin_tab_appeals_body'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Обращения жителей и верификация по телеметрии',
          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
        ),
        Text(
          '01 Привязка → 02 Анализ → 03 Вердикт → 04 Устранение → 05 Пост-контроль',
          style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.6)),
        ),
        const SizedBox(height: 12),

        if (_loading && data == null)
          const Padding(
            padding: EdgeInsets.all(28),
            child: Center(child: CircularProgressIndicator.adaptive()),
          )
        else if (_error != null && data == null)
          IosGlassCard(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Не удалось загрузить обращения: $_error', style: TextStyle(color: red)),
                  const SizedBox(height: 8),
                  FilledButton.tonal(onPressed: _load, child: const Text('Повторить')),
                ],
              ),
            ),
          )
        else if (data != null) ...[
          // Полоса счётчиков (Слайд 10–11 PDF)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _AppealCounterChip(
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
              _AppealCounterChip(
                key: const ValueKey('appeals_cnt_confirmed'),
                label: 'Подтверждено данными',
                count: data.confirmedCount,
                color: red,
                selected: _verdictFilter == 'confirmed',
                onTap: () => setState(() {
                  _verdictFilter = _verdictFilter == 'confirmed' ? null : 'confirmed';
                }),
              ),
              _AppealCounterChip(
                key: const ValueKey('appeals_cnt_not_confirmed'),
                label: 'Не подтверждено',
                count: data.notConfirmedCount,
                color: green,
                selected: _verdictFilter == 'not_confirmed',
                onTap: () => setState(() {
                  _verdictFilter = _verdictFilter == 'not_confirmed' ? null : 'not_confirmed';
                }),
              ),
              _AppealCounterChip(
                label: 'В работе',
                count: data.inProgressCount,
                color: orange,
                selected: _statusFilter == 'open',
                onTap: () => setState(() {
                  _statusFilter = _statusFilter == 'open' ? 'all' : 'open';
                }),
              ),
              _AppealCounterChip(
                label: 'Устранено',
                count: data.resolvedCount,
                color: green,
                selected: _statusFilter == 'resolved',
                onTap: () => setState(() {
                  _statusFilter = _statusFilter == 'resolved' ? 'all' : 'resolved';
                }),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // SLA и пост-контроль сводка
          IosGlassCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
              child: Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  _MiniLabelVal(
                    label: 'Ср. реакция',
                    value: data.avgResponseSlaMinutes != null ? '${data.avgResponseSlaMinutes} мин' : '—',
                    color: accent,
                  ),
                  _MiniLabelVal(
                    label: 'Ср. устранение',
                    value: data.avgResolutionSlaMinutes != null
                        ? '${data.avgResolutionSlaMinutes} мин'
                        : '—',
                    color: accent,
                  ),
                  _MiniLabelVal(
                    label: 'Восстановление OK',
                    value: '${data.verifiedRecoveryCount}',
                    color: green,
                  ),
                  _MiniLabelVal(
                    label: 'Рецидивы',
                    value: '${data.relapseCount}',
                    color: data.relapseCount > 0 ? red : onSurface.withValues(alpha: 0.6),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          if (filtered.isEmpty)
            IosGlassCard(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'Нет обращений по домам котельной в выбранном фильтре.',
                  style: TextStyle(fontSize: 13, color: onSurface.withValues(alpha: 0.65)),
                ),
              ),
            )
          else
            for (final item in filtered) ...[
              _AppealCard(
                item: item,
                canWrite: widget.canWrite,
                accent: accent,
                green: green,
                orange: orange,
                red: red,
                fmtDateTime: _fmtDateTime,
                fmtTime: _fmtTime,
                onReverify: () => _reverify(item.incidentId),
                onApplyDraft: () => _applyDraftToGis(item.incidentId),
                onOpenIncident: widget.onOpenIncidentById != null
                    ? () => widget.onOpenIncidentById!(item.incidentId)
                    : null,
              ),
              const SizedBox(height: 10),
            ],
        ],
      ],
    );
  }
}

class _AppealCounterChip extends StatelessWidget {
  final String label;
  final int count;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  const _AppealCounterChip({
    super.key,
    required this.label,
    required this.count,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(
        '$label: $count',
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: selected ? color : null,
        ),
      ),
      selected: selected,
      selectedColor: color.withValues(alpha: 0.16),
      onSelected: (_) {
        HapticFeedback.selectionClick();
        onTap();
      },
    );
  }
}

class _MiniLabelVal extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _MiniLabelVal({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('$label: ', style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.6))),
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
    );
  }
}

class _AppealCard extends StatelessWidget {
  final AppealVerificationItemModel item;
  final bool canWrite;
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
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final v = item.verification;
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
            : (v?.recoveryStatus == 'pending' ? orange : onSurface.withValues(alpha: 0.55)));

    final evSup = (v?.telemetryEvidence['avg_supply_temp_c'] as num?)?.toDouble();
    final evTgt = (v?.telemetryEvidence['avg_supply_temp_target_c'] as num?)?.toDouble();
    final evDp = (v?.telemetryEvidence['min_delta_p_kgf'] as num?)?.toDouble();

    return IosGlassCard(
      key: ValueKey('appeal_card_${item.incidentId}'),
      child: Padding(
        padding: const EdgeInsets.all(13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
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
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: accent),
                    ),
                    Text(
                      '· ${fmtDateTime(item.createdAt)}',
                      style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.58)),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: verdictColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    v?.verdictLabel ?? 'Не проверено',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: verdictColor),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(item.title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
            if (addrLine.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  addrLine,
                  style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.72)),
                ),
              ),
            if (item.description != null && item.description!.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  item.description!,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.68)),
                ),
              ),

            // Блок «Сопоставление с данными»
            if (v != null) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: verdictColor.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: verdictColor.withValues(alpha: 0.24)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Сопоставление с данными'
                      '${(v.checkedFromAt != null && v.checkedToAt != null) ? ' (${fmtTime(v.checkedFromAt!)}–${fmtTime(v.checkedToAt!)})' : ''}',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: verdictColor),
                    ),
                    if (v.verdictSummary != null) ...[
                      const SizedBox(height: 3),
                      Text(v.verdictSummary!, style: const TextStyle(fontSize: 12, height: 1.35)),
                    ],
                    if (evSup != null || evDp != null) ...[
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        children: [
                          if (evSup != null)
                            Text(
                              'Подача: ${TelemetryFormat.numRu(evSup)}°C (график ${TelemetryFormat.numRu(evTgt)}°C)',
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: onSurface),
                            ),
                          if (evDp != null)
                            Text(
                              'Мин. ΔP: ${TelemetryFormat.numRu(evDp, decimals: 2)} кгс/см²',
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: onSurface),
                            ),
                        ],
                      ),
                    ],
                    if (v.disclaimerText != null && v.disclaimerText!.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        v.disclaimerText!,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontStyle: FontStyle.italic,
                          color: onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 8),

              // SLA и Пост-контроль восстановления (Шаг 05)
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: recColor.withValues(alpha: 0.13),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Пост-контроль: ${v.recoveryLabel}',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: recColor),
                    ),
                  ),
                  if (v.responseSlaMinutes != null)
                    Text(
                      'Реакция: ${v.responseSlaMinutes} мин',
                      style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.65)),
                    ),
                  if (v.resolutionSlaMinutes != null)
                    Text(
                      'Устранение: ${v.resolutionSlaMinutes} мин',
                      style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.65)),
                    ),
                ],
              ),
            ],

            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (canWrite)
                  OutlinedButton.icon(
                    key: ValueKey('appeal_reverify_${item.incidentId}'),
                    onPressed: onReverify,
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 15),
                    label: const Text('Перепроверить', style: TextStyle(fontSize: 11.5)),
                  ),
                if (canWrite && v?.draftResidentReply != null && item.isGisAppeal)
                  FilledButton.tonalIcon(
                    onPressed: onApplyDraft,
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    ),
                    icon: const Icon(Icons.edit_note_rounded, size: 15),
                    label: const Text('Подставить ответ в ГИС', style: TextStyle(fontSize: 11.5)),
                  ),
                if (onOpenIncident != null)
                  TextButton.icon(
                    onPressed: onOpenIncident,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    ),
                    icon: const Icon(Icons.open_in_new_rounded, size: 14),
                    label: const Text('Открыть инцидент', style: TextStyle(fontSize: 11.5)),
                  ),
              ],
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
  final bool canEdit;
  final VoidCallback? onAppliedToGis;
  final IncidentTelemetryVerificationModel? initialVerification;

  const IncidentTelemetryVerificationCard({
    super.key,
    required this.incidentId,
    this.isGisAppeal = false,
    this.canEdit = false,
    this.onAppliedToGis,
    this.initialVerification,
  });

  @override
  ConsumerState<IncidentTelemetryVerificationCard> createState() =>
      _IncidentTelemetryVerificationCardState();
}

class _IncidentTelemetryVerificationCardState
    extends ConsumerState<IncidentTelemetryVerificationCard> {
  IncidentTelemetryVerificationModel? _verif;
  bool _loading = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _verif = widget.initialVerification;
    if (widget.initialVerification == null && widget.incidentId > 0) {
      Future.microtask(_load);
    }
  }

  Future<void> _load() async {
    if (widget.initialVerification != null) return;
    setState(() => _loading = true);
    try {
      final v = await ref
          .read(telemetryServiceProvider)
          .fetchIncidentTelemetryVerification(widget.incidentId);
      if (mounted) {
        setState(() {
          _verif = v;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _reverify() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final v = await ref
          .read(telemetryServiceProvider)
          .verifyIncidentTelemetry(widget.incidentId);
      if (mounted) {
        setState(() {
          _verif = v;
          _busy = false;
        });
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

  Future<void> _setJustification(String justification) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final v = await ref.read(telemetryServiceProvider).updateAppealTelemetryDecision(
            widget.incidentId,
            dispatchJustification: justification,
          );
      if (mounted) {
        setState(() {
          _verif = v;
          _busy = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyDraft() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final v = await ref.read(telemetryServiceProvider).updateAppealTelemetryDecision(
            widget.incidentId,
            applyDraftToGisAnswer: true,
          );
      if (mounted) {
        setState(() {
          _verif = v;
          _busy = false;
        });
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
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final accent = AppTheme.accent(context);

    final v = _verif;
    final vColor = v == null || v.verdict == 'insufficient_data'
        ? onSurface.withValues(alpha: 0.55)
        : (v.verdict == 'confirmed' ? red : green);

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
                  Icon(Icons.fact_check_rounded, size: 18, color: accent),
                  const SizedBox(width: 6),
                  const Flexible(
                    child: Text(
                      'Сопоставление с телеметрией',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              if (v != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: vColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    v.verdictLabel,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: vColor),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),

          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: LinearProgressIndicator(minHeight: 2),
            )
          else if (v == null) ...[
            Text(
              'Сопоставление с данными котельной ещё не выполнялось.',
              style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.65)),
            ),
            if (widget.canEdit) ...[
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _reverify,
                icon: const Icon(Icons.radar_rounded, size: 16),
                label: const Text('Сверить с телеметрией', style: TextStyle(fontSize: 12)),
              ),
            ],
          ] else ...[
            if (v.verdictSummary != null)
              Text(v.verdictSummary!, style: const TextStyle(fontSize: 12.2, height: 1.35)),
            if (v.disclaimerText != null && v.disclaimerText!.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                v.disclaimerText!,
                style: TextStyle(
                  fontSize: 10.8,
                  fontStyle: FontStyle.italic,
                  color: onSurface.withValues(alpha: 0.58),
                ),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Пост-контроль: ${v.recoveryLabel}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: v.recoveryStatus == 'verified'
                        ? green
                        : (v.recoveryStatus == 'relapse' ? red : orange),
                  ),
                ),
              ],
            ),
            if (widget.canEdit) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (code, label) in const [
                    ('confirmed_network', 'Сетевая проблема'),
                    ('in_house_issue', 'Внутридомовая / УК'),
                    ('false_call', 'Холостой выезд'),
                  ])
                    ChoiceChip(
                      label: Text(label, style: const TextStyle(fontSize: 11)),
                      selected: v.dispatchJustification == code,
                      onSelected: _busy ? null : (_) => _setJustification(code),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _reverify,
                    icon: const Icon(Icons.refresh_rounded, size: 15),
                    label: const Text('Перепроверить', style: TextStyle(fontSize: 11.5)),
                  ),
                  if (widget.isGisAppeal && v.draftResidentReply != null)
                    FilledButton.tonalIcon(
                      onPressed: _busy ? null : _applyDraft,
                      icon: const Icon(Icons.edit_note_rounded, size: 15),
                      label: const Text('Подставить в ответ ГИС', style: TextStyle(fontSize: 11.5)),
                    ),
                  if (v.draftResidentReply != null)
                    TextButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: v.draftResidentReply!));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Черновик ответа скопирован')),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 14),
                      label: const Text('Копировать ответ', style: TextStyle(fontSize: 11.5)),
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
