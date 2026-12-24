import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/incident_models.dart';
import '../providers/incident_providers.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/incident_search.dart';
import 'ios_ui.dart';

class IncidentFilterSheet extends ConsumerWidget {
  const IncidentFilterSheet({super.key, this.matchesScope});

  final bool Function(IncidentResponse)? matchesScope;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filterState = ref.watch(incidentFilterProvider);
    final filterNotifier = ref.read(incidentFilterProvider.notifier);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;

    return Container(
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
              title: 'Фильтры',
              icon: Icons.filter_list_rounded,
              iconColor: AppTheme.accent(context),
              actions: [
                TextButton(
                  onPressed: () => filterNotifier.reset(showAll: true),
                  child: const Text('Сбросить'),
                ),
              ],
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const IosSectionHeader('Период', padding: EdgeInsets.fromLTRB(4, 0, 4, 8)),
                    IosSegmentedControl<IncidentPeriod>(
                      segments: const {
                        IncidentPeriod.allTime: 'Всё время',
                        IncidentPeriod.today: 'Сегодня',
                        IncidentPeriod.thisWeek: 'Неделя',
                      },
                      selected: filterState.period,
                      onChanged: filterNotifier.setPeriod,
                    ),
                    _TopicFilter(matchesScope: matchesScope),
                    const SizedBox(height: 12),
                    SwitchListTile.adaptive(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                      secondary: IosSquircleIcon(
                        icon: Icons.schedule_rounded,
                        color: AppTheme.red(context),
                        size: 30,
                      ),
                      title: const Text('Только просроченные', style: TextStyle(fontSize: 15)),
                      value: filterState.overdueOnly,
                      onChanged: filterNotifier.setOverdueOnly,
                    ),
                    if (hasRso) ...[
                      const SizedBox(height: 18),
                      IosGroupedSection(
                        header: 'Остановленные ресурсы',
                        dividerIndent: 56,
                        children: [
                          SwitchListTile.adaptive(
                            secondary: IosSquircleIcon(
                              icon: Icons.water_drop_rounded,
                              color: AppTheme.accent(context),
                              size: 30,
                            ),
                            title: const Text('Горячая вода (ГВС)', style: TextStyle(fontSize: 15)),
                            value: filterState.stoppedHotWater ?? false,
                            onChanged: (value) =>
                                filterNotifier.setStoppedHotWater(value ? true : null),
                          ),
                          SwitchListTile.adaptive(
                            secondary: IosSquircleIcon(
                              icon: Icons.local_fire_department_rounded,
                              color: AppTheme.red(context),
                              size: 30,
                            ),
                            title: const Text('Отопление', style: TextStyle(fontSize: 15)),
                            value: filterState.stoppedHeating ?? false,
                            onChanged: (value) =>
                                filterNotifier.setStoppedHeating(value ? true : null),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      const IosSectionHeader(
                        'Верификация телеметрией',
                        padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final item in [
                            (
                              IncidentTelemetryFilter.all,
                              'Все',
                              AppTheme.accent(context),
                              Icons.all_inclusive_rounded,
                            ),
                            (
                              IncidentTelemetryFilter.confirmed,
                              'Подтверждено',
                              AppTheme.red(context),
                              Icons.sensors_rounded,
                            ),
                            (
                              IncidentTelemetryFilter.notConfirmed,
                              'Норма на кот.',
                              AppTheme.green(context),
                              Icons.verified_outlined,
                            ),
                            (
                              IncidentTelemetryFilter.relapse,
                              'Рецидив!',
                              AppTheme.red(context),
                              Icons.warning_amber_rounded,
                            ),
                          ])
                            _TelemetryFilterPill(
                              label: item.$2,
                              color: item.$3,
                              icon: item.$4,
                              selected: filterState.telemetryFilter == item.$1,
                              onTap: () => filterNotifier.setTelemetryFilter(item.$1),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 18),
                    FilledButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Применить'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopicFilter extends ConsumerWidget {
  const _TopicFilter({this.matchesScope});

  final bool Function(IncidentResponse)? matchesScope;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(incidentFilterProvider.select((s) => s.gisTopic));
    final records = ref.watch(allIncidentsProvider).asData?.value ?? const [];
    final topics = <String, String>{};
    for (final item in records) {
      if (matchesScope?.call(item) == false) continue;
      final key = incidentTopicKey(item.gisTopic);
      if (key.isNotEmpty) {
        topics.putIfAbsent(key, () => incidentTopicLabel(item.gisTopic));
      }
    }
    if (selected.isEmpty && topics.length < 2) return const SizedBox.shrink();
    // Активный фильтр можно снять, даже если его последнее обращение удалено.
    final selectedKey = incidentTopicKey(selected);
    if (selectedKey.isNotEmpty) topics[selectedKey] = selected;
    final keys = topics.keys.toList()..sort();
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: InputDecorator(
        decoration: const InputDecoration(labelText: 'Тема обращения'),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: const Key('incident_topic_filter'),
            value: selectedKey,
            isExpanded: true,
            isDense: true,
            menuMaxHeight: 360,
            borderRadius: BorderRadius.circular(14),
            items: [
              const DropdownMenuItem(value: '', child: Text('Все темы')),
              for (final key in keys)
                DropdownMenuItem(
                  value: key,
                  child: Text(topics[key]!, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (key) =>
                ref.read(incidentFilterProvider.notifier).setGisTopic(topics[key]),
          ),
        ),
      ),
    );
  }
}

class _TelemetryFilterPill extends StatelessWidget {
  final String label;
  final Color color;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _TelemetryFilterPill({
    required this.label,
    required this.color,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Material(
      color: selected
          ? color.withAlpha(isDark ? 48 : 28)
          : (isDark ? Colors.white.withAlpha(14) : Colors.black.withAlpha(9)),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? color.withAlpha(isDark ? 120 : 95)
                  : AppTheme.glassBorder(context),
              width: selected ? 1.0 : 0.75,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected ? color : onSurface.withValues(alpha: 0.65),
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? color : onSurface.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
