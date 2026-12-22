import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/ai_report.dart';
import '../../models/location_models.dart';
import '../../models/permission_key.dart';
import '../../models/pulse_query_result.dart';
import '../../models/pulse_search.dart';
import '../../screens/account_details_screen.dart';
import '../../screens/incident_detail_screen.dart';
import '../../screens/boiler_digital_twin_screen.dart';
import '../../screens/meters/meter_detail_screen.dart';
import '../../services/base_api_service.dart';
import '../../services/permission_service.dart';
import '../../services/pulse_query_export.dart';
import '../../services/pulse_search_service.dart';
import '../../services/tenant_service.dart';
import '../house_detail/house_info_card.dart';
import '../pulse_query/number_card.dart';
import '../pulse_query/result_chart.dart';
import '../pulse_query/result_view.dart';
import '../pulse_table_export.dart';
import 'notice.dart';
import 'suggestions.dart';

part 'results.dart';
part 'panels.dart';

/// All routes below the analytics screen belong to one user and organization.
/// Removing this subtree also closes any visible record, dialog or saved query.
class PulseSearchWorkspace extends ConsumerStatefulWidget {
  const PulseSearchWorkspace({
    super.key,
    required this.compose,
    required this.onDenied,
    this.settingsOnly = false,
  });

  final Widget Function(
    BuildContext,
    PulseSearchCatalog,
    Widget tools,
    Future<void> Function(AssistantTask, String?),
  )
  compose;
  final VoidCallback onDenied;
  final bool settingsOnly;

  @override
  ConsumerState<PulseSearchWorkspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends ConsumerState<PulseSearchWorkspace> {
  final _navigator = GlobalKey<NavigatorState>();
  late final _api = PulseSearchService(ref.read(dioProvider), widget.onDenied);
  late Future<PulseSearchCatalog> _catalog = _fetch();

  Future<PulseSearchCatalog> _fetch() =>
      _api.catalog(ref.read(permissionStateProvider).permissions);

  void _reload() => setState(() => _catalog = _fetch());

  @override
  void dispose() {
    _api.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _catalog,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return Scaffold(
          appBar: AppBar(title: const Text('Pulse AI')),
          body: const Center(child: CircularProgressIndicator()),
        );
      }
      final catalog = snapshot.data;
      if (catalog == null || !catalog.allows(PermissionKey.pulseSearchRead)) {
        return Scaffold(
          appBar: AppBar(title: const Text('Pulse AI')),
          body: _Failure(snapshot.error, _reload),
        );
      }
      final session = _Session(_api, catalog, _reload);
      return NavigatorPopHandler<void>(
        onPopWithResult: (_) => _navigator.currentState?.maybePop(),
        child: Navigator(
          key: _navigator,
          onGenerateRoute: (settings) => MaterialPageRoute<void>(
            settings: settings,
            builder: (inner) {
              final back = BackButton(
                onPressed: () => Navigator.of(context).maybePop(),
              );
              if (widget.settingsOnly) {
                return _Panel(session, SearchPanel.settings, back: back);
              }
              return Scaffold(
                appBar: AppBar(
                  leading: back,
                  title: const Text('Pulse AI'),
                  actions: [_Menu(session)],
                ),
                body: widget.compose(
                  inner,
                  catalog,
                  Row(
                    children: [
                      for (final panel in [
                        SearchPanel.history,
                        SearchPanel.saved,
                        SearchPanel.dashboard,
                      ])
                        if (panel.visible(catalog))
                          Expanded(
                            child: TextButton(
                              onPressed: () => session.openPanel(inner, panel),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(_icon(panel), size: 20),
                                  const SizedBox(height: 4),
                                  Text(
                                    panel.title,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(inner).textTheme.labelMedium
                                        ?.copyWith(
                                          color: Theme.of(
                                            inner,
                                          ).colorScheme.primary,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                    ],
                  ),
                  (task, source) => session.open(inner, {
                    'question': task.question,
                    'source': ?source,
                    'view': task.view.name,
                    'google_raw': catalog.raw,
                  }, heading: task.question),
                ),
              );
            },
          ),
        ),
      );
    },
  );
}

class _Session {
  const _Session(this.api, this.catalog, this.reload);
  final PulseSearchService api;
  final PulseSearchCatalog catalog;
  final VoidCallback reload;

  Future<void> open(
    BuildContext context,
    Map<String, dynamic> request, {
    String? heading,
    String? selectedSource,
    String action = 'preview',
  }) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => _Results(
        this,
        request,
        heading,
        action,
        selectedSource ?? request['source'] as String?,
      ),
    ),
  );

  Future<void> openPanel(BuildContext context, SearchPanel panel) =>
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => _Panel(this, panel)));
}

IconData _icon(SearchPanel panel) => switch (panel) {
  SearchPanel.history => Icons.history,
  SearchPanel.saved => Icons.star_outline_rounded,
  SearchPanel.dashboard => Icons.dashboard_outlined,
  SearchPanel.schedules => Icons.schedule,
  SearchPanel.alerts => Icons.notifications_active_outlined,
  SearchPanel.notifications => Icons.notifications_outlined,
  SearchPanel.settings => Icons.settings_outlined,
};

class _Menu extends StatelessWidget {
  const _Menu(this.session);
  final _Session session;
  @override
  Widget build(BuildContext context) => PopupMenuButton<SearchPanel>(
    tooltip: 'Разделы поиска',
    icon: const Icon(Icons.more_vert),
    onSelected: (panel) => session.openPanel(context, panel),
    itemBuilder: (_) => [
      for (final panel in SearchPanel.values)
        if (panel.visible(session.catalog))
          PopupMenuItem(
            value: panel,
            child: Row(
              children: [
                Icon(_icon(panel), size: 20),
                const SizedBox(width: 12),
                Flexible(child: Text(panel.title)),
              ],
            ),
          ),
    ],
  );
}

class _Failure extends StatelessWidget {
  const _Failure(this.error, this.retry);
  final Object? error;
  final VoidCallback retry;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(pulseSearchError(error), textAlign: TextAlign.center),
          TextButton(onPressed: retry, child: const Text('Повторить')),
        ],
      ),
    ),
  );
}

void _notice(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String message,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

class _Body extends StatelessWidget {
  const _Body(this.children);
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
          children: children,
        ),
      ),
    ),
  );
}
