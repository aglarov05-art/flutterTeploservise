import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';

class IncidentDescriptionCard extends StatelessWidget {
  final String? description;

  const IncidentDescriptionCard({super.key, this.description});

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
    final trimmed = description?.trim() ?? '';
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
                  'Описание',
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
          SelectableText(
            hasText ? description! : 'Нет описания',
            style: TextStyle(
              fontSize: 14.5,
              color: hasText ? cs.onSurface : cs.onSurfaceVariant,
              fontStyle: hasText ? FontStyle.normal : FontStyle.italic,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}
