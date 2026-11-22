import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/chat_read_service.dart';
import '../utils/app_theme.dart';
import '../widgets/connectivity_banner.dart';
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
    final hasUnread = unreadCounts.values.any((c) => c > 0);
    final accent = AppTheme.accent(context);

    return Scaffold(
      body: Column(
        children: [
          const ConnectivityBanner(includeTopPadding: true),
          Expanded(
            child: IndexedStack(
              index: _currentIndex,
              children: _screens,
            ),
          ),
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
            const NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings_rounded),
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
        icon: Icons.construction_rounded,
        title: title,
        subtitle: 'Раздел находится в разработке',
      ),
    );
  }
}
