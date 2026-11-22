import 'package:flutter/material.dart';
import '../../models/incident_models.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';

class AffectedHousesCard extends StatelessWidget {
  final List<int>? houseIds;
  final List<AffectedHouseDetail>? houseDetails;
  final VoidCallback? onEdit;
  final VoidCallback? onShowAll;

  const AffectedHousesCard({
    super.key,
    this.houseIds,
    this.houseDetails,
    this.onEdit,
    this.onShowAll,
  });

  @override
  Widget build(BuildContext context) {
    final count = houseIds?.length ?? 0;

    return BaseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.apartment_rounded,
                color: AppTheme.accent(context),
                size: 30,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Затронутые дома',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              IosStatusPill(label: '$count', color: AppTheme.accent(context)),
              if (onEdit != null) ...[
                const SizedBox(width: 6),
                TextButton(
                  onPressed: onEdit,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 0),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Изменить'),
                ),
              ],
            ],
          ),
          if (count > 0) ...[
            const SizedBox(height: 12),
            Divider(color: Theme.of(context).colorScheme.onSurface.withAlpha(20)),
            const SizedBox(height: 10),
            if (houseDetails != null && houseDetails!.isNotEmpty)
              ...houseDetails!.map((d) => Padding(
                    padding: const EdgeInsets.only(bottom: 5.0),
                    child: Text(
                      '• ${d.savedLocation?.name ?? "ID: ${d.savedLocationId}"}',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ))
            else
              ...houseIds!.map((id) => Padding(
                    padding: const EdgeInsets.only(bottom: 5.0),
                    child: Text(
                      '• Дом ID $id',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  )),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: onShowAll,
                child: const Text('Показать все дома'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
