import 'package:flutter/material.dart';

import '../../models/pulse_query_result.dart';

class QueryNumberCard extends StatelessWidget {
  const QueryNumberCard(this.result, {super.key});

  final PulseQueryResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: accent.withAlpha(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, label) in result.displayRows.single.indexed) ...[
            if (i > 0) const Divider(height: 20),
            if (result.columns.length > 1)
              Text(result.columns[i].label, style: theme.textTheme.titleSmall),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: theme.textTheme.headlineLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: accent,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Text(result.coverageLabel, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}
