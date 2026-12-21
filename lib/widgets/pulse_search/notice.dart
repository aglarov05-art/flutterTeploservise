import 'package:flutter/material.dart';

import '../../models/pulse_search.dart';

class SearchNotice extends StatelessWidget {
  const SearchNotice(this.catalog, {super.key});
  final PulseSearchCatalog catalog;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final raw = catalog.raw;
    if (!catalog.googleEnabled) return const SizedBox.shrink();
    final tone = raw
        ? (theme.brightness == Brightness.dark
              ? Colors.amber.shade200
              : Colors.brown.shade800)
        : theme.colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(top: 6, bottom: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(13),
        color: raw
            ? Colors.amber.withAlpha(35)
            : theme.colorScheme.surfaceContainerHighest,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            raw ? Icons.privacy_tip_outlined : Icons.info_outline,
            size: 18,
            color: tone,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              raw
                  ? 'Если Pulse не поймёт вопрос, Google Поиск в режиме ИИ автоматически получит исходный текст целиком. Не вводите личные данные.'
                  : 'Если Pulse не поймёт вопрос, Google Поиск в режиме ИИ автоматически получит текст после маскировки. Уберите из вопроса личные данные.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: tone,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
