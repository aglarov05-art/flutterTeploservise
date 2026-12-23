import 'package:flutter/material.dart';

/// Служебное примечание дома или помещения, отдельно от сведений ГИС ЖКХ.
class PropertyNote extends StatelessWidget {
  const PropertyNote(this.value, {super.key});

  final Object? value;

  @override
  Widget build(BuildContext context) {
    final raw = value;
    if (raw is! String || raw.trim().isEmpty) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.notes_rounded,
            color: colors.onSurfaceVariant,
            size: 16,
            semanticLabel: 'Примечание',
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              raw.trim(),
              style: TextStyle(
                fontSize: 13,
                height: 1.3,
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
