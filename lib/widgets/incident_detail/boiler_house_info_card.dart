import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/incident_models.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';

class BoilerHouseInfoCard extends StatelessWidget {
  final BoilerHouseSummary? boilerHouse;

  const BoilerHouseInfoCard({super.key, this.boilerHouse});

  void _copyAddress(BuildContext context, String address) {
    Clipboard.setData(ClipboardData(text: address));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Адрес котельной скопирован'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final mutedColor = cs.onSurfaceVariant;

    final address = boilerHouse?.address.trim() ?? '';
    final hasAddress = address.isNotEmpty;
    final siteNumber = boilerHouse?.siteNumber?.trim() ?? '';
    final hasSiteNumber = siteNumber.isNotEmpty;
    final siteManager = boilerHouse?.siteManager?.trim() ?? '';
    final hasSiteManager = siteManager.isNotEmpty;
    final totalBoilers = boilerHouse?.totalBoilersCount ?? 0;

    return BaseCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Row(
              children: [
                IosSquircleIcon(
                  icon: Icons.factory_rounded,
                  color: orange,
                  size: 32,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Котельная',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                if (totalBoilers > 0)
                  IosStatusPill(
                    label: 'Котлов: $totalBoilers',
                    color: orange,
                    icon: Icons.local_fire_department_rounded,
                  ),
              ],
            ),
          ),
          Divider(
            height: 0.75,
            thickness: 0.75,
            color: AppTheme.glassBorder(context),
          ),
          IosDetailRow(
            icon: Icons.location_on_rounded,
            iconColor: orange,
            label: 'Адрес',
            value: hasAddress ? address : 'Не указан',
            valueColor: hasAddress ? cs.onSurface : mutedColor,
            onTap: hasAddress ? () => _copyAddress(context, address) : null,
          ),
          Divider(
            height: 0.75,
            thickness: 0.75,
            indent: 44,
            endIndent: 16,
            color: AppTheme.glassBorder(context),
          ),
          IosDetailRow(
            icon: Icons.tag_rounded,
            iconColor: accent,
            label: 'Номер участка',
            value: hasSiteNumber ? siteNumber : 'Не указан',
            valueColor: hasSiteNumber ? cs.onSurface : mutedColor,
          ),
          Divider(
            height: 0.75,
            thickness: 0.75,
            indent: 44,
            endIndent: 16,
            color: AppTheme.glassBorder(context),
          ),
          IosDetailRow(
            icon: Icons.person_rounded,
            iconColor: AppTheme.systemIndigo,
            label: 'Начальник участка',
            value: hasSiteManager ? siteManager : 'Не указан',
            valueColor: hasSiteManager ? cs.onSurface : mutedColor,
          ),
        ],
      ),
    );
  }
}
