import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/incident_models.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';

class _HouseRowItem {
  final String name;
  final int? residentsCount;

  const _HouseRowItem({required this.name, this.residentsCount});
}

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

  List<_HouseRowItem> _resolveItems() {
    if (houseDetails != null && houseDetails!.isNotEmpty) {
      return houseDetails!
          .map(
            (d) => _HouseRowItem(
              name: d.savedLocation?.name ?? 'Дом ID ${d.savedLocationId}',
              residentsCount: d.residentsCount ?? d.savedLocation?.residentsCount,
            ),
          )
          .toList();
    }
    if (houseIds != null && houseIds!.isNotEmpty) {
      return houseIds!
          .map((id) => _HouseRowItem(name: 'Дом ID $id'))
          .toList();
    }
    return const [];
  }

  void _copyAddress(BuildContext context, String address) {
    Clipboard.setData(ClipboardData(text: address));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Адрес скопирован: $address'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _resolveItems();
    final count = items.length;
    final accent = AppTheme.accent(context);
    final cs = Theme.of(context).colorScheme;
    const previewLimit = 5;
    final visible = items.take(previewLimit).toList();
    final hasMore = items.length > previewLimit;

    return BaseCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 14, 12),
            child: Row(
              children: [
                IosSquircleIcon(
                  icon: Icons.apartment_rounded,
                  color: accent,
                  size: 32,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Затронутые дома',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                IosStatusPill(label: '$count', color: accent),
                if (onEdit != null) ...[
                  const SizedBox(width: 4),
                  TextButton(
                    onPressed: onEdit,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(count == 0 ? 'Добавить' : 'Изменить'),
                  ),
                ],
              ],
            ),
          ),
          if (count == 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Text(
                'Дома не указаны',
                style: TextStyle(fontSize: 13.5, color: cs.onSurfaceVariant),
              ),
            )
          else ...[
            Divider(
              height: 0.75,
              thickness: 0.75,
              color: AppTheme.glassBorder(context),
            ),
            for (int i = 0; i < visible.length; i++) ...[
              Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => _copyAddress(context, visible[i].name),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 11,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.home_rounded,
                          size: 17,
                          color: accent.withAlpha(205),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            visible[i].name,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                        if (visible[i].residentsCount != null &&
                            visible[i].residentsCount! > 0) ...[
                          const SizedBox(width: 8),
                          Text(
                            '${visible[i].residentsCount} чел.',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(width: 8),
                        Icon(
                          Icons.copy_rounded,
                          size: 15,
                          color: cs.onSurface.withAlpha(95),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (i < visible.length - 1)
                Divider(
                  height: 0.75,
                  thickness: 0.75,
                  indent: 43,
                  endIndent: 16,
                  color: AppTheme.glassBorder(context),
                ),
            ],
            if (hasMore && onShowAll != null) ...[
              Divider(
                height: 0.75,
                thickness: 0.75,
                color: AppTheme.glassBorder(context),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                child: SizedBox(
                  width: double.infinity,
                  height: 42,
                  child: OutlinedButton.icon(
                    onPressed: onShowAll,
                    icon: const Icon(Icons.list_alt_rounded, size: 18),
                    label: Text('Показать все дома ($count)'),
                  ),
                ),
              ),
            ] else
              const SizedBox(height: 4),
          ],
        ],
      ),
    );
  }
}
