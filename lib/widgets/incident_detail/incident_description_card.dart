import 'package:flutter/material.dart';
import '../base_card.dart';
import '../ios_ui.dart';

class IncidentDescriptionCard extends StatelessWidget {
  final String? description;

  const IncidentDescriptionCard({super.key, this.description});

  @override
  Widget build(BuildContext context) {
    return BaseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IosSquircleIcon(
                icon: Icons.description_rounded,
                color: Colors.purple,
                size: 30,
              ),
              const SizedBox(width: 10),
              Text(
                'Описание',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            description != null && description!.isNotEmpty ? description! : 'Нет описания',
            style: TextStyle(
              fontSize: 15,
              color: Theme.of(context).colorScheme.onSurface,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }
}
