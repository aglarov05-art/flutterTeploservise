import 'package:flutter/material.dart';

import '../utils/incident_alarm_groups.dart';

class IncidentAlarmSummary extends StatelessWidget {
  const IncidentAlarmSummary({
    super.key,
    required this.group,
    required this.foldable,
    required this.expanded,
    required this.onToggle,
    required this.onOpenFirst,
  });

  final IncidentAlarmGroup group;
  final int foldable;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback onOpenFirst;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sites = group.possibleSocialSites.length;
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(group.firstTime.toLocal()),
      alwaysUse24HourFormat: true,
    );
    return Card(
      elevation: 0,
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${group.sourceLabel} · домов в зоне отключения ${group.houses.length}',
              style: theme.textTheme.titleSmall,
            ),
            Text(
              'Возможная связь с №${group.source.id} · сигналов по домам ${group.related.length}',
            ),
            if (sites > 0)
              Text(
                'Возможные соцобъекты по названию · $sites',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            Wrap(
              children: [
                TextButton(
                  onPressed: onOpenFirst,
                  child: Text('Первый сигнал №${group.first.id} · $time'),
                ),
                if (foldable > 0)
                  TextButton.icon(
                    onPressed: onToggle,
                    icon: Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                    ),
                    label: Text(
                      expanded
                          ? 'Свернуть ($foldable)'
                          : 'Показать ещё ($foldable)',
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
