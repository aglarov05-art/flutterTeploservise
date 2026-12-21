import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/permission_key.dart';
import '../providers/app_update_provider.dart';
import '../providers/incident_providers.dart';
import '../providers/map_providers.dart' show isBoilerOnlyIncident;
import '../providers/resident_registration_providers.dart';
import '../services/chat_read_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import 'incident_list_screen.dart';
import 'map_screen.dart';
import 'settings_screen.dart';

class MainTabsScreen extends ConsumerStatefulWidget {
  const MainTabsScreen({super.key});

  @override
  ConsumerState<MainTabsScreen> createState() => _MainTabsScreenState();
}

class _MainTabsScreenState extends ConsumerState<MainTabsScreen> {
  int _currentIndex = 0;

  final List<Widget> _screens = const [
    MapScreen(),
    IncidentListScreen(),
    SettingsScreen(),
  ];

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      ref.read(unreadCountsProvider.notifier).fetchAll();
    });
  }

  @override
  Widget build(BuildContext context) {
    final unreadCounts = ref.watch(unreadCountsProvider);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    final activeIds = ref.watch(allIncidentsProvider).whenOrNull(
      data: (incidents) => incidents
          .where((i) =>
              !i.isDoneInJournal &&
              (hasRso || !isBoilerOnlyIncident(i)))
          .map((i) => i.id)
          .toSet(),
    );
    final hasUnread = activeIds != null
        ? unreadCounts.entries.any((e) => e.value > 0 && activeIds.contains(e.key))
        : unreadCounts.values.any((c) => c > 0);
    final perms = ref.watch(permissionStateProvider);
    final canResidentRead = perms.hasPermission(PermissionKey.residentRead);
    final pendingRegistrations = canResidentRead
        ? (ref.watch(pendingResidentRegistrationsCountProvider).value ?? 0)
        : 0;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final updateVersion = ref.watch(appUpdateVersionProvider);
    Widget settingsIcon(IconData icon) => Semantics(
      hint: updateVersion != null ? 'Доступно обновление $updateVersion' : null,
      child: Badge(
        isLabelVisible: pendingRegistrations > 0,
        backgroundColor: red,
        label: Text('$pendingRegistrations'),
        child: Badge(
          isLabelVisible: updateVersion != null,
          alignment: pendingRegistrations > 0 ? Alignment.topLeft : Alignment.topRight,
          backgroundColor: red,
          smallSize: 9,
          child: Icon(icon),
        ),
      ),
    );

    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: [
          for (var i = 0; i < _screens.length; i++)
            TickerMode(enabled: i == _currentIndex, child: _screens[i]),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: AppTheme.glassBorder(context), width: 0.75),
          ),
        ),
        child: NavigationBar(
          selectedIndex: _currentIndex,
          onDestinationSelected: (index) => setState(() => _currentIndex = index),
          height: 64,
          destinations: [
            const NavigationDestination(
              icon: Icon(Icons.map_outlined),
              selectedIcon: Icon(Icons.map_rounded),
              label: 'Карта',
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: hasUnread,
                backgroundColor: accent,
                smallSize: 8,
                child: const Icon(Icons.article_outlined),
              ),
              selectedIcon: Badge(
                isLabelVisible: hasUnread,
                backgroundColor: accent,
                smallSize: 8,
                child: const Icon(Icons.article_rounded),
              ),
              label: 'Журнал',
            ),
            NavigationDestination(
              icon: settingsIcon(Icons.settings_outlined),
              selectedIcon: settingsIcon(Icons.settings_rounded),
              label: 'Настройки',
            ),
          ],
        ),
      ),
    );
  }
}

class PlaceholderScreen extends StatelessWidget {
  final String title;
  const PlaceholderScreen({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: IosEmptyState(
        icon: Icons.dashboard_outlined,
        title: title,
        subtitle: 'Выберите нужный раздел в меню',
      ),
    );
  }
}
