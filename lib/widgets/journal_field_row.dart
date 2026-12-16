import 'package:flutter/material.dart';
import '../utils/action_log_format.dart';
import '../utils/app_theme.dart';

class JournalFieldRow extends StatelessWidget {
  const JournalFieldRow(this.field, {super.key});

  final JournalField field;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurface;
    Widget value(String prefix, String text, Color labelColor) => Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (prefix.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Text(
                prefix,
                style: TextStyle(fontSize: 14, color: labelColor),
              ),
            ),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 14, color: color)),
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            field.label,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          if (field.before != null)
            value('Было', field.before!, color.withAlpha(165)),
          value(
            field.before == null ? '' : 'Стало',
            field.value,
            AppTheme.accent(context),
          ),
        ],
      ),
    );
  }
}
