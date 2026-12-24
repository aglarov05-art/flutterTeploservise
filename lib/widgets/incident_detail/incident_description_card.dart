import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';
import 'appeal_topic.dart';

class IncidentDescriptionCard extends StatelessWidget {
  final String? description;

  final String? topic;
  final String? summary;
  final String? source;

  const IncidentDescriptionCard({
    super.key,
    this.description,
    this.topic,
    this.summary,
    this.source,
  });

  void _copyDescription(BuildContext context, String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Описание скопировано'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final note = description?.trim() ?? '';
    final brief = summary?.trim() ?? '';
    final hasNote = note.isNotEmpty && note != brief;
    final trimmed = [
      if (brief.isNotEmpty) brief,
      if (hasNote) note,
    ].join('\n\n');
    final hasText = trimmed.isNotEmpty;

    return BaseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IosSquircleIcon(
                icon: Icons.description_rounded,
                color: AppTheme.systemPurple,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  topic == null && brief.isEmpty
                      ? 'Описание'
                      : 'Суть обращения',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: cs.onSurface,
                  ),
                ),
              ),
              if (hasText)
                IosCircleIconButton(
                  icon: Icons.copy_rounded,
                  tooltip: 'Копировать описание',
                  size: 32,
                  iconSize: 16,
                  onPressed: () => _copyDescription(context, trimmed),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Divider(
            height: 0.75,
            thickness: 0.75,
            color: AppTheme.glassBorder(context),
          ),
          const SizedBox(height: 12),
          if (topic != null || brief.isNotEmpty) ...[
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (topic case final label? when label.isNotEmpty)
                  AppealTopic(label),
                if (brief.isNotEmpty)
                  Text(
                    source == 'pulse' ? 'Pulse AI' : 'Из текста обращения',
                    style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
                  ),
              ],
            ),
            if (hasText) const SizedBox(height: 10),
          ],
          if (brief.isNotEmpty)
            SelectableText(
              brief,
              style: TextStyle(
                fontSize: 14.5,
                color: cs.onSurface,
                height: 1.45,
              ),
            ),
          if (hasNote) ...[
            if (brief.isNotEmpty || topic != null) ...[
              const SizedBox(height: 10),
              Text(
                'Заметка сотрудника',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
            ],
            SelectableText(
              note,
              style: TextStyle(
                fontSize: 14.5,
                color: cs.onSurface,
                height: 1.5,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
