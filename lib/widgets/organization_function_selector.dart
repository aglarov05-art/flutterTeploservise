import 'package:flutter/material.dart';

import '../models/organization_models.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// Цвет-акцент для каждого режима функции организации.
Color organizationFunctionColor(BuildContext context, OrganizationFunction fn) {
  return switch (fn) {
    OrganizationFunction.uk => AppTheme.accent(context),
    OrganizationFunction.rso => AppTheme.orange(context),
    OrganizationFunction.both => AppTheme.green(context),
  };
}

/// Иконка для каждого режима функции организации.
IconData organizationFunctionIcon(OrganizationFunction fn) {
  return switch (fn) {
    OrganizationFunction.uk => Icons.apartment_rounded,
    OrganizationFunction.rso => Icons.local_fire_department_rounded,
    OrganizationFunction.both => Icons.hub_rounded,
  };
}

/// Единый iOS-селектор функции организации (УК / РСО / УК + РСО).
///
/// Используется и в форме организации (суперадмин), и в настройках организации
/// (админ текущей компании или read-only для обычных сотрудников).
class OrganizationFunctionSelector extends StatelessWidget {
  final OrganizationFunction value;
  final ValueChanged<OrganizationFunction>? onChanged;
  final bool isSaving;
  final bool showDescriptions;

  const OrganizationFunctionSelector({
    super.key,
    required this.value,
    this.onChanged,
    this.isSaving = false,
    this.showDescriptions = true,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final enabled = onChanged != null && !isSaving;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showDescriptions && onChanged != null) ...[
          Text(
            'Изменение применяется мгновенно для всех сотрудников организации. '
            'В режиме «Только РСО» дома без котельной автоматически снимаются '
            'с баланса и исключаются из начислений и отчётов. '
            'При переходе в «УК + РСО» или «Только УК» '
            'дома, снятые по этой причине, вернутся на баланс. '
            'Ручное решение о снятии или возврате сохраняется.',
            style: TextStyle(
              color: cs.onSurfaceVariant,
              fontSize: 13,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 12),
        ],
        for (int i = 0; i < OrganizationFunction.values.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _buildOptionTile(
            context,
            fn: OrganizationFunction.values[i],
            selected: value == OrganizationFunction.values[i],
            enabled: enabled,
            cs: cs,
          ),
        ],
      ],
    );
  }

  Widget _buildOptionTile(
    BuildContext context, {
    required OrganizationFunction fn,
    required bool selected,
    required bool enabled,
    required ColorScheme cs,
  }) {
    final color = organizationFunctionColor(context, fn);
    final icon = organizationFunctionIcon(fn);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('org_function_option_${fn.apiValue}'),
        onTap: enabled && !selected ? () => onChanged!(fn) : null,
        borderRadius: BorderRadius.circular(14),
        mouseCursor:
            enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: selected
                ? color.withAlpha(isDark ? 38 : 22)
                : AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? color : AppTheme.glassBorder(context),
              width: selected ? 1.5 : 0.85,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IosSquircleIcon(
                icon: icon,
                color: selected ? color : cs.onSurfaceVariant,
                size: 34,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            fn.title,
                            style: TextStyle(
                              color: cs.onSurface,
                              fontSize: 14.5,
                              fontWeight:
                                  selected ? FontWeight.w700 : FontWeight.w600,
                              letterSpacing: -0.15,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (isSaving && selected)
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: color,
                            ),
                          )
                        else
                          Icon(
                            selected
                                ? Icons.check_circle_rounded
                                : Icons.radio_button_unchecked_rounded,
                            size: 20,
                            color: selected
                                ? color
                                : cs.onSurface.withAlpha(85),
                          ),
                      ],
                    ),
                    if (showDescriptions) ...[
                      const SizedBox(height: 3),
                      Text(
                        fn.description,
                        style: TextStyle(
                          color: cs.onSurface.withAlpha(155),
                          fontSize: 12.2,
                          height: 1.32,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
