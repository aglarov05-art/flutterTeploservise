import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/location_models.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';
import '../property_note.dart';
import '../../utils/gis_registry.dart';

/// Карточка «Информация о доме» в стиле iOS 27.2.1 Liquid Glass.
class HouseInfoCard extends StatelessWidget {
  final SavedLocationResponse location;
  final VoidCallback? onEdit;
  final bool showThermalServices;

  const HouseInfoCard({
    super.key,
    required this.location,
    this.onEdit,
    this.showThermalServices = true,
  });

  void _copy(BuildContext context, String text, String message) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  String _formatArea(double value) {
    if (value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return value.toStringAsFixed(1);
  }

  String? _formatNonliving(SavedLocationResponse loc) {
    final count = loc.nonlivingCount;
    final area = loc.nonlivingArea;
    final hasCount = count != null && count > 0;
    final hasArea = area != null && area > 0;
    if (hasCount && hasArea) return '$count (${_formatArea(area)} м²)';
    if (hasCount) return '$count';
    if (hasArea) return '${_formatArea(area)} м²';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final glassBorder = AppTheme.glassBorder(context);
    final subtleFill = AppTheme.subtleFill(context);

    final registry = location.additionalData?['gis_registry'];
    final premisesSource = registry is Map
        ? gisRegistrySourceLabel(registry['premises_source'], registry['premises_date'])
        : null;

    final hasHotWater = showThermalServices && location.providesHotWater == true;
    final hasHeating = showThermalServices && location.providesHeating == true;
    final ukName = location.managementCompanyName?.trim() ?? '';
    final hasUk = ukName.isNotEmpty;
    final fiasHouse = location.fiasHouseGuid?.trim() ?? '';
    final hasFiasHouse = fiasHouse.isNotEmpty;
    final fiasAO = location.fiasAOGuid?.trim() ?? '';
    final hasFiasAO = fiasAO.isNotEmpty;
    final cadastral = location.cadastralNumber?.trim() ?? '';
    final commissioning = location.commissioningDate?.trim() ?? '';
    final nonliving = _formatNonliving(location);

    final metrics = <_HouseMetric>[
      _HouseMetric(
        icon: Icons.people_outline_rounded,
        iconColor: accent,
        label: 'Жильцов',
        value: location.residentsCount?.toString(),
      ),
      _HouseMetric(
        icon: Icons.square_foot_rounded,
        iconColor: AppTheme.systemTeal,
        label: 'Площадь',
        value: location.totalArea != null
            ? '${_formatArea(location.totalArea!)} м²'
            : null,
      ),
      _HouseMetric(
        icon: Icons.layers_rounded,
        iconColor: AppTheme.systemIndigo,
        label: 'Этажей',
        value: location.floors?.toString(),
      ),
      _HouseMetric(
        icon: Icons.door_front_door_outlined,
        iconColor: green,
        label: 'Помещений',
        value: location.rooms?.toString(),
      ),
      _HouseMetric(
        icon: Icons.calendar_month_rounded,
        iconColor: orange,
        label: 'Год постройки',
        value: location.yearBuilt?.toString(),
      ),
      if (location.entrancesCount != null && location.entrancesCount! > 0)
        _HouseMetric(
          icon: Icons.meeting_room_outlined,
          iconColor: AppTheme.systemTeal,
          label: 'Подъездов',
          value: location.entrancesCount.toString(),
        ),
      if (nonliving != null)
        _HouseMetric(
          icon: Icons.storefront_rounded,
          iconColor: AppTheme.systemPurple,
          label: 'Нежилых',
          value: nonliving,
        ),
      if (cadastral.isNotEmpty)
        _HouseMetric(
          icon: Icons.pin_rounded,
          iconColor: AppTheme.systemIndigo,
          label: 'Кадастр',
          value: cadastral,
          copyMessage: 'Кадастровый номер скопирован',
        ),
      if (commissioning.isNotEmpty)
        _HouseMetric(
          icon: Icons.event_available_rounded,
          iconColor: green,
          label: 'Ввод в экспл.',
          value: commissioning,
        ),
    ];

    final coordsDisplay =
        '${location.latitude.toStringAsFixed(6)}, ${location.longitude.toStringAsFixed(6)}';
    final coordsCopy =
        '${location.latitude.toStringAsFixed(7)}, ${location.longitude.toStringAsFixed(7)}';

    return BaseCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Шапка карточки с подключёнными услугами
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: LayoutBuilder(
              builder: (ctx, constraints) {
                final pills = Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (location.isOffBalance == true)
                      IosStatusPill(
                        label: 'Снят с баланса',
                        color: orange,
                        icon: Icons.domain_disabled_rounded,
                      ),
                    if (hasHotWater)
                      IosStatusPill(
                        label: 'ГВС',
                        color: accent,
                        icon: Icons.water_drop_rounded,
                      ),
                    if (hasHeating)
                      IosStatusPill(
                        label: 'Отопление',
                        color: orange,
                        icon: Icons.local_fire_department_rounded,
                      ),
                    if (showThermalServices && !hasHotWater && !hasHeating)
                      IosStatusPill(
                        label: 'Услуги не указаны',
                        color: cs.onSurfaceVariant,
                      ),
                  ],
                );

                final titleRow = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IosSquircleIcon(
                      icon: Icons.apartment_rounded,
                      color: accent,
                      size: 32,
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        'Информация о доме',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                  ],
                );

                if (constraints.maxWidth >= 380) {
                  return Row(
                    children: [
                      Expanded(child: titleRow),
                      const SizedBox(width: 8),
                      pills,
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    titleRow,
                    const SizedBox(height: 10),
                    pills,
                  ],
                );
              },
            ),
          ),

          Divider(height: 0.75, thickness: 0.75, color: glassBorder),

          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Название / адрес дома + копирование
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'АДРЕС',
                            style: TextStyle(
                              color: cs.onSurfaceVariant,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.5,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            location.name,
                            style: TextStyle(
                              color: cs.onSurface,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              height: 1.25,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    IosCircleIconButton(
                      icon: Icons.copy_rounded,
                      tooltip: 'Скопировать адрес',
                      size: 34,
                      iconSize: 17,
                      onPressed: () =>
                          _copy(context, location.name, 'Адрес скопирован'),
                    ),
                  ],
                ),

                const SizedBox(height: 14),

                Text(
                  houseRegistryLabel(location),
                  semanticsLabel: 'Тип дома. ${houseRegistryLabel(location)}',
                  style: TextStyle(
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                if (premisesSource != null)
                  Text('Помещения · $premisesSource',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                PropertyNote(location.additionalData?['notes']),
                const SizedBox(height: 12),

                // Сетка характеристик (2–3 колонки адаптивно)
                LayoutBuilder(
                  builder: (ctx, constraints) {
                    final cols = constraints.maxWidth >= 440 ? 3 : 2;
                    const gap = 8.0;
                    final tileWidth =
                        (constraints.maxWidth - gap * (cols - 1)) / cols;

                    return Wrap(
                      spacing: gap,
                      runSpacing: gap,
                      children: metrics.map((m) {
                        final hasVal = m.value != null && m.value!.isNotEmpty;
                        return SizedBox(
                          width: tileWidth,
                          child: _MetricTile(
                            metric: m,
                            hasValue: hasVal,
                            fill: subtleFill,
                            borderColor: glassBorder,
                            onTap: hasVal && m.copyMessage != null
                                ? () => _copy(context, m.value!, m.copyMessage!)
                                : null,
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),

                const SizedBox(height: 12),

                // Секция «УК / УО»
                Container(
                  decoration: BoxDecoration(
                    color: subtleFill,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: glassBorder,
                      width: AppTheme.cardBorderWidth,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: hasUk
                          ? () => _copy(context, ukName, 'УК скопирована')
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 11,
                        ),
                        child: Row(
                          children: [
                            IosSquircleIcon(
                              icon: Icons.business_center_rounded,
                              color: green,
                              size: 28,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'УК / УО',
                                    style: TextStyle(
                                      color: cs.onSurfaceVariant,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    hasUk ? ukName : 'Не указана',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: hasUk
                                          ? cs.onSurface
                                          : cs.onSurfaceVariant.withAlpha(170),
                                      fontSize: 14.5,
                                      fontWeight: hasUk
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (hasUk) ...[
                              const SizedBox(width: 8),
                              Icon(
                                Icons.copy_rounded,
                                size: 16,
                                color: cs.onSurfaceVariant.withAlpha(160),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 12),

                // Технический блок: Координаты, ФИАС Дом, ФИАС АО
                Container(
                  decoration: BoxDecoration(
                    color: subtleFill,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: glassBorder,
                      width: AppTheme.cardBorderWidth,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      _TechCopyRow(
                        icon: Icons.navigation_rounded,
                        iconColor: red,
                        label: 'Координаты',
                        value: coordsDisplay,
                        isFilled: true,
                        monospace: true,
                        onTap: () =>
                            _copy(context, coordsCopy, 'Скопировано'),
                      ),
                      Divider(
                        height: 0.75,
                        thickness: 0.75,
                        indent: 38,
                        endIndent: 12,
                        color: glassBorder,
                      ),
                      _TechCopyRow(
                        icon: Icons.fingerprint_rounded,
                        iconColor: AppTheme.systemPurple,
                        label: 'ФИАС Дом',
                        value: hasFiasHouse ? fiasHouse : 'Не указан',
                        isFilled: hasFiasHouse,
                        monospace: hasFiasHouse,
                        onTap: hasFiasHouse
                            ? () => _copy(context, fiasHouse, 'Скопировано')
                            : null,
                      ),
                      Divider(
                        height: 0.75,
                        thickness: 0.75,
                        indent: 38,
                        endIndent: 12,
                        color: glassBorder,
                      ),
                      _TechCopyRow(
                        icon: Icons.map_outlined,
                        iconColor: accent,
                        label: 'ФИАС АО',
                        value: hasFiasAO ? fiasAO : 'Не указан',
                        isFilled: hasFiasAO,
                        monospace: hasFiasAO,
                        onTap: hasFiasAO
                            ? () => _copy(context, fiasAO, 'Скопировано')
                            : null,
                      ),
                    ],
                  ),
                ),

                if (onEdit != null) ...[
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.tonalIcon(
                      onPressed: onEdit,
                      icon: const Icon(Icons.edit_rounded, size: 18),
                      label: const Text('Редактировать дом'),
                      style: FilledButton.styleFrom(
                        backgroundColor:
                            accent.withAlpha(isDark ? 44 : 24),
                        foregroundColor: accent,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 13,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: accent.withAlpha(isDark ? 75 : 55),
                            width: 0.75,
                          ),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.15,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HouseMetric {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String? value;
  final String? copyMessage;

  const _HouseMetric({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
    this.copyMessage,
  });
}

class _MetricTile extends StatelessWidget {
  final _HouseMetric metric;
  final bool hasValue;
  final Color fill;
  final Color borderColor;
  final VoidCallback? onTap;

  const _MetricTile({
    required this.metric,
    required this.hasValue,
    required this.fill,
    required this.borderColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    final inner = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                metric.icon,
                size: 14,
                color: hasValue
                    ? metric.iconColor
                    : cs.onSurfaceVariant.withAlpha(140),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  metric.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: cs.onSurfaceVariant,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (onTap != null)
                Icon(
                  Icons.copy_rounded,
                  size: 12,
                  color: cs.onSurfaceVariant.withAlpha(140),
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            hasValue ? metric.value! : '—',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: hasValue
                  ? cs.onSurface
                  : cs.onSurfaceVariant.withAlpha(130),
              fontSize: 15,
              fontWeight: hasValue ? FontWeight.w700 : FontWeight.w500,
              letterSpacing: -0.2,
            ),
          ),
        ],
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: borderColor,
          width: AppTheme.cardBorderWidth,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap != null
          ? Material(
              color: Colors.transparent,
              child: InkWell(onTap: onTap, child: inner),
            )
          : inner,
    );
  }
}

class _TechCopyRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;
  final bool isFilled;
  final bool monospace;
  final VoidCallback? onTap;

  const _TechCopyRow({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
    required this.isFilled,
    this.monospace = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    final inner = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            icon,
            size: 16,
            color: isFilled ? iconColor : cs.onSurfaceVariant.withAlpha(135),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: cs.onSurfaceVariant,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isFilled
                        ? cs.onSurface
                        : cs.onSurfaceVariant.withAlpha(140),
                    fontSize: monospace ? 12.5 : 13,
                    fontFamily: monospace ? 'monospace' : null,
                    fontWeight: isFilled ? FontWeight.w500 : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(width: 8),
            Icon(
              Icons.copy_rounded,
              size: 15,
              color: cs.onSurfaceVariant.withAlpha(160),
            ),
          ],
        ],
      ),
    );

    if (onTap == null) return inner;
    return Material(
      color: Colors.transparent,
      child: InkWell(onTap: onTap, child: inner),
    );
  }
}
