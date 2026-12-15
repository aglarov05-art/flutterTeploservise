import 'package:flutter/material.dart';

import '../utils/app_theme.dart';

/// Общий цветной статус-бейдж в стиле iOS 27 (переиспользуется в
/// «Сравнении адресов» и интерактивном предпросмотре Центра импорта).
class ReviewStatusBadge extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final bool compact;

  const ReviewStatusBadge({
    super.key,
    required this.label,
    required this.icon,
    required this.color,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3 : 4,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(isDark ? 34 : 22),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: color.withAlpha(isDark ? 95 : 75),
          width: 0.7,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: compact ? 13 : 14,
            color: color,
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: compact ? 11 : 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Описание одной вкладки-фильтра со счётчиком в [ReviewFilterPillBar].
class ReviewFilterTab {
  final String keyValue;
  final String label;
  final int count;
  final Color color;
  final Key? widgetKey;

  const ReviewFilterTab({
    required this.keyValue,
    required this.label,
    required this.count,
    required this.color,
    this.widgetKey,
  });
}

/// Один pill-фильтр (`ChoiceChip`) в визуальной системе «Сравнения адресов».
class ReviewFilterPillChip extends StatelessWidget {
  final String label;
  final int count;
  final Color color;
  final bool active;
  final VoidCallback onTap;

  const ReviewFilterPillChip({
    super.key,
    required this.label,
    required this.count,
    required this.color,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        selected: active,
        selectedColor: color.withAlpha(38),
        checkmarkColor: color,
        side: BorderSide(
          color: active ? color.withAlpha(140) : AppTheme.glassBorder(context),
          width: active ? 1.1 : 0.75,
        ),
        label: Text(
          '$label ($count)',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active
                ? color
                : Theme.of(context).colorScheme.onSurface.withAlpha(205),
          ),
        ),
        onSelected: (_) => onTap(),
      ),
    );
  }
}

/// Полоса фильтров-вкладок со счётчиками.
class ReviewFilterPillBar extends StatelessWidget {
  final List<ReviewFilterTab> tabs;
  final String activeKey;
  final ValueChanged<String> onSelected;
  final bool wrap;

  const ReviewFilterPillBar({
    super.key,
    required this.tabs,
    required this.activeKey,
    required this.onSelected,
    this.wrap = false,
  });

  @override
  Widget build(BuildContext context) {
    final chips = [
      for (final tab in tabs)
        ReviewFilterPillChip(
          key: tab.widgetKey,
          label: tab.label,
          count: tab.count,
          color: tab.color,
          active: activeKey == tab.keyValue,
          onTap: () => onSelected(tab.keyValue),
        ),
    ];
    if (wrap) return Wrap(children: chips);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: chips),
    );
  }
}
