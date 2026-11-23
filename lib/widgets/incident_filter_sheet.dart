import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/incident_providers.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

class IncidentFilterSheet extends ConsumerWidget {
  const IncidentFilterSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filterState = ref.watch(incidentFilterProvider);
    final filterNotifier = ref.read(incidentFilterProvider.notifier);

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
                  onPressed: () {
                    filterNotifier.setPeriod(IncidentPeriod.allTime);
                    filterNotifier.setStoppedHotWater(null);
                    filterNotifier.setStoppedHeating(null);
                    filterNotifier.setQuickFilter(IncidentQuickFilter.all);
                    filterNotifier.updateSearchQuery('');
                  },
                  child: const Text('Сбросить'),
                ),
              ],
            ),
            Padding(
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
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Применить'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
