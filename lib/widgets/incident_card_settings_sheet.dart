import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/incident_card_settings.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// Тумблеры «какие поля показывать в карточке инцидента».
///
/// Стиль повторяет [IncidentFilterSheet]: та же ручка, тот же заголовок со
/// «Сбросить», та же кнопка внизу — чтобы два листа с соседних кнопок в
/// AppBar не выглядели из разных приложений.
class IncidentCardSettingsSheet extends ConsumerWidget {
  const IncidentCardSettingsSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final visibility = ref.watch(incidentCardSettingsProvider);
    final notifier = ref.read(incidentCardSettingsProvider.notifier);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    const rsoOnlyKeys = {
      'location',
      'stoppedServices',
      'boilerChips',
      'population',
      'telemetryVerification',
    };
    final visibleFields = hasRso
        ? kIncidentCardFields
        : kIncidentCardFields
            .where((f) => !rsoOnlyKeys.contains(f.key))
            .toList(growable: false);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.9,
      ),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            IosSheetHeader(
              title: 'Поля карточки',
              subtitle: 'Заголовок и статус показываются всегда',
              icon: Icons.tune_rounded,
              iconColor: accent,
              actions: [
                TextButton(
                  onPressed: notifier.resetToDefaults,
                  child: const Text('Сбросить'),
                ),
              ],
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                children: [
                  IosGroupedSection(
                    dividerIndent: 56,
                    children: [
                      for (final field in visibleFields)
                        SwitchListTile.adaptive(
                          value: visibility[field.key] ?? true,
                          onChanged: (value) => notifier.toggle(field.key, value),
                          title: Text(
                            field.label,
                            style: TextStyle(
                              color: onSurface,
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          subtitle: Text(
                            field.description,
                            style: TextStyle(
                              color: onSurface.withAlpha(135),
                              fontSize: 12,
                            ),
                          ),
                          secondary: IosSquircleIcon(
                            icon: field.icon,
                            color: accent,
                            size: 30,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Готово'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
