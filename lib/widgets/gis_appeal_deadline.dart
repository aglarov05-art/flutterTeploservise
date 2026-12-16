import 'dart:async';

import 'package:flutter/material.dart';

import '../models/incident_models.dart';
import '../utils/app_theme.dart';
import '../utils/gis_appeal_time.dart';

/// У локально закрытого инцидента всё ещё может не быть ответа на портале.
(String, Color)? gisJournalBadge(
  BuildContext context,
  IncidentResponse incident,
) {
  if (!incident.isGisAppeal) return null;
  if (incident.isGisWithdrawn) {
    return ('Отозвано', Theme.of(context).colorScheme.onSurfaceVariant);
  }
  if (incident.isGisCompletionConfirmed) {
    return (incident.gisAppealStatus!.trim(), AppTheme.green(context));
  }
  if (incident.gisAnswerNotRequired) return null;
  if (incident.isDoneInJournal) {
    return ('Закрыт в Teplo4', Theme.of(context).colorScheme.onSurfaceVariant);
  }
  if (incident.isOverdue) return ('Просрочен', AppTheme.red(context));
  return ('Ожидает ответа', AppTheme.accent(context));
}

/// Срок ответа на портале не зависит от кнопки закрытия самого инцидента.
class GisAppealDeadline extends StatelessWidget {
  const GisAppealDeadline({super.key, required this.incident});

  final IncidentResponse incident;

  @override
  Widget build(BuildContext context) {
    if (!incident.needsGisReply) return const SizedBox.shrink();
    final deadline = incident.gisReplyDeadline;
    final overdue = incident.isOverdue;
    final exported = incident.gisAnswerAt?.trim().isNotEmpty ?? false;
    final colors = Theme.of(context).colorScheme;
    final accent = overdue
        ? AppTheme.red(context)
        : deadline == null || exported
        ? AppTheme.orange(context)
        : AppTheme.accent(context);
    final label = deadline == null
        ? 'Срок ответа не рассчитан'
        : overdue
        ? 'Ответ просрочен'
        : 'Ответить до';
    return Semantics(
      container: true,
      liveRegion: overdue,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
        decoration: BoxDecoration(
          color: accent.withAlpha(
            colors.brightness == Brightness.dark ? 32 : 18,
          ),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: accent.withAlpha(55), width: 0.8),
        ),
        child: Row(
          children: [
            if (overdue)
              _DeadlinePulse(color: accent)
            else
              Icon(
                deadline == null
                    ? Icons.info_outline_rounded
                    : Icons.schedule_rounded,
                color: accent,
                size: 20,
              ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          color: overdue ? colors.error : colors.onSurface,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (deadline != null)
                        Text(
                          gisAppealTime(deadline),
                          style: TextStyle(
                            color: colors.onSurface,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                    ],
                  ),
                  if (deadline == null)
                    const Text('Проверьте дату регистрации в ГИС ЖКХ.'),
                  if (exported)
                    Text(
                      'Выгружено. Проверьте отправку в ГИС ЖКХ',
                      style: TextStyle(color: colors.onSurface, fontSize: 12.5),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Меняется только яркость значка, текст и вся остальная карточка неподвижны.
class _DeadlinePulse extends StatefulWidget {
  const _DeadlinePulse({required this.color});
  final Color color;

  @override
  State<_DeadlinePulse> createState() => _DeadlinePulseState();
}

class _DeadlinePulseState extends State<_DeadlinePulse> {
  Timer? _timer;
  bool _dimmed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animate =
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.accessibleNavigationOf(context);
    if (animate) {
      _timer ??= Timer.periodic(const Duration(milliseconds: 1500), (_) {
        setState(() => _dimmed = !_dimmed);
      });
    } else {
      _timer?.cancel();
      _timer = null;
      _dimmed = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    key: const Key('gis_reply_overdue_pulse'),
    opacity: _dimmed ? 0.35 : 1,
    duration: _timer == null
        ? Duration.zero
        : const Duration(milliseconds: 850),
    curve: Curves.easeInOut,
    child: Icon(Icons.error_rounded, size: 20, color: widget.color),
  );
}
