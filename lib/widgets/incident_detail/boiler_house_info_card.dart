import 'package:flutter/material.dart';
import '../../models/incident_models.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';

class BoilerHouseInfoCard extends StatelessWidget {
  final BoilerHouseSummary? boilerHouse;

  const BoilerHouseInfoCard({super.key, this.boilerHouse});

  @override
  Widget build(BuildContext context) {
    return BaseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.factory_rounded,
                color: AppTheme.orange(context),
                size: 30,
              ),
              const SizedBox(width: 10),
              Text(
                'Информация о котельной',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildInfoRow(context, 'Котельная', boilerHouse?.address ?? '—'),
          Divider(color: Theme.of(context).colorScheme.onSurface.withAlpha(20)),
          _buildInfoRow(context, 'Номер участка', boilerHouse?.siteNumber ?? '—'),
          Divider(color: Theme.of(context).colorScheme.onSurface.withAlpha(20)),
          _buildInfoRow(context, 'Начальник участка', boilerHouse?.siteManager ?? '—'),
        ],
      ),
    );
  }

  Widget _buildInfoRow(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 14,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(153),
            ),
          ),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
