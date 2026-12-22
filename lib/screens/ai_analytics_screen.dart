import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/ai_analytics.dart';
import '../models/ai_report.dart';
import '../models/permission_key.dart';
import '../models/pulse_query_result.dart';
import '../models/pulse_search.dart';
import '../providers/ai_analytics_provider.dart';
import '../providers/connectivity_provider.dart';
import '../services/incident_ai_reply_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ai_report_sheet.dart';
import '../widgets/ios_ui.dart';
import '../widgets/month_year_picker_dialog.dart';
import '../widgets/pulse_assistant_composer.dart';
import '../widgets/pulse_search/workspace.dart';
import '../widgets/pulse_house_coordinates.dart';
import 'reports/report_scope.dart';
import '../utils/directory_search.dart';

bool _canUpdateAllHouses(PermissionSnapshot rights) =>
    rights.isLoaded &&
    rights.hasPermission(PermissionKey.savedLocationRead) &&
    rights.hasPermission(PermissionKey.savedLocationUpdate) &&
    rights.hasPermission(PermissionKey.scopeAllObjects);

bool canOpenAiAnalytics(
  PermissionSnapshot rights, {
  required bool hasUk,
  required bool hasRso,
}) {
  final has = rights.hasPermission;
  return rights.isLoaded &&
      (TenantService.isSuperadmin ||
          rights.canSearchAiRecords ||
          _canUpdateAllHouses(rights) ||
          rights.hasReportAccess ||
          has(PermissionKey.incidentRead) ||
          has(PermissionKey.meterRead) ||
          has(PermissionKey.actionLogRead) ||
          (hasUk && has(PermissionKey.savedLocationRead)) ||
          (hasRso &&
              (has(PermissionKey.boilerHouseRead) ||
                  has(PermissionKey.equipmentRead))));
}

class _OrganizationChoice extends ConsumerWidget {
  const _OrganizationChoice();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(aiAllOrganizationsProvider);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final option in [false, true])
            ChoiceChip(
              label: Text(option ? 'Все организации' : 'Текущая организация'),
              selected: all == option,
              onSelected: (_) =>
                  ref.read(aiAllOrganizationsProvider.notifier).select(option),
            ),
        ],
      ),
    );
  }
}

List<AnalysisType> _reports(
  AiAnalyticsCatalog data,
  PermissionSnapshot rights,
) => data.reports
    .where((item) => item.allows(rights.hasPermission))
    .where((item) => data.assistant || !item.forecast)
    .where((item) => !data.allOrganizations || !item.requiresObject)
    .toList();

const _icons = {
  'executive': Icons.dashboard_rounded,
  'collection': Icons.trending_up_rounded,
  'charges': Icons.fact_check_outlined,
  'appeals': Icons.forum_outlined,
  'meters': Icons.speed_rounded,
  'recovery': Icons.receipt_long_rounded,
  'audit': Icons.manage_search_rounded,
  'benefits': Icons.volunteer_activism_outlined,
  'works': Icons.construction_rounded,
  'houses': Icons.apartment_rounded,
  'efficiency': Icons.energy_savings_leaf_outlined,
  'maintenance': Icons.handyman_outlined,
  'debt_forecast': Icons.trending_up_rounded,
  'heat_forecast': Icons.thermostat_rounded,
};

class AiAnalyticsScreen extends ConsumerWidget {
  const AiAnalyticsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offline = ref.watch(isOfflineProvider);
    final current = offline ? null : ref.watch(aiCatalogProvider).asData?.value;
    final canChoose =
        current?.canQueryAllOrganizations == true &&
        TenantService.isSuperadmin &&
        ref.watch(permissionStateProvider).isLoaded;
    final all = canChoose && ref.watch(aiAllOrganizationsProvider);
    final provider = all ? aiGlobalCatalogProvider : aiCatalogProvider;
    return Scaffold(
      appBar: AppBar(
        title: const Text('ИИ-аналитика'),
        actions: [
          IconButton(
            tooltip: 'Обновить список отчётов',
            onPressed: offline ? null : () => ref.invalidate(provider),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: offline
          ? const Center(
              child: Text('Для аналитики нужно подключение к серверу.'),
            )
          : ref
                .watch(provider)
                .when(
                  skipLoadingOnRefresh: false,
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (error, _) => Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (all) const _OrganizationChoice(),
                            Text(
                              error is DioException &&
                                      error.response?.statusCode == 404
                                  ? 'Для ИИ-аналитики обновите сервер Pulse.'
                                  : 'Не удалось получить список отчётов.',
                              textAlign: TextAlign.center,
                            ),
                            TextButton(
                              onPressed: () => ref.invalidate(provider),
                              child: const Text('Повторить'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  data: (data) {
                    final rights = ref.watch(permissionStateProvider);
                    final reports = _reports(data, rights);
                    final canSearch = all
                        ? data.recordSearch && rights.canSearchAiRecords
                        : (data.searchV2 && rights.canSearchAiRecords) ||
                              (data.assistant &&
                                  data.direct &&
                                  data.recordSearch &&
                                  rights.canSearchLegacyAiRecords);
                    final canLocate =
                        !all &&
                        data.assistant &&
                        data.houseCoordinates &&
                        _canUpdateAllHouses(rights);
                    final empty = reports.isEmpty && !canSearch && !canLocate;
                    final groups = <String, List<AnalysisType>>{};
                    for (final item in reports) {
                      final group = switch (item.kind) {
                        'debt_forecast' || 'heat_forecast' => 'Прогнозы',
                        'executive' => 'Руководителю',
                        'appeals' || 'meters' => 'Обращения и учёт',
                        'works' || 'houses' => 'Управление домами',
                        'efficiency' || 'maintenance' => 'Котельные',
                        _ => 'Финансы',
                      };
                      groups.putIfAbsent(group, () => []).add(item);
                    }
                    return Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 800),
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 36),
                          children: [
                            if (canChoose) const _OrganizationChoice(),
                            if (empty)
                              const Center(
                                child: Text('Нет доступных отчётов.'),
                              )
                            else if (all)
                              const Text(
                                'Отчёты охватывают все активные организации в пределах ваших прав. Данные остаются в Pulse.',
                              )
                            else
                              Text(
                                data.function.title,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            const SizedBox(height: 4),
                            if (!empty && (all || data.assistant || canSearch))
                              IosGlassCard(
                                tintColor: AppTheme.accent(context),
                                margin: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                child: ListTile(
                                  leading: IosSquircleIcon(
                                    icon: Icons.auto_awesome_rounded,
                                    color: AppTheme.accent(context),
                                  ),
                                  title: const Text(
                                    'Pulse AI',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  subtitle: Text(
                                    all
                                        ? 'Задать вопрос по всем организациям'
                                        : canLocate &&
                                              reports.isEmpty &&
                                              !canSearch
                                        ? 'Заполнить координаты домов организации'
                                        : canSearch
                                        ? data.searchV2
                                              ? 'Поиск по базе, расчёты и избранные запросы'
                                              : 'Найти данные по жильцам, сотрудникам и другим разделам организации'
                                        : 'Задать вопрос, составить отчёт или служебную записку',
                                  ),
                                  trailing: const Icon(
                                    Icons.chevron_right_rounded,
                                  ),
                                  onTap: () => _ask(context, current!),
                                ),
                              ),
                            if (!all &&
                                data.searchV2 &&
                                canSearch &&
                                rights.isAdmin &&
                                rights.hasPermission(
                                  PermissionKey.pulseSearchManage,
                                ))
                              ListTile(
                                leading: const Icon(Icons.settings_outlined),
                                title: const Text('Настройки поиска'),
                                subtitle: const Text(
                                  'Передача вопросов в Google',
                                ),
                                onTap: () =>
                                    _ask(context, current!, settingsOnly: true),
                              ),
                            if (reports.isNotEmpty && !all)
                              const Text(
                                'Выберите отчёт и проверьте показатели перед отправкой в Pulse AI.',
                              ),
                            for (final group in groups.entries) ...[
                              const SizedBox(height: 20),
                              IosSectionHeader(group.key),
                              IosGlassCard(
                                padding: EdgeInsets.zero,
                                margin: EdgeInsets.zero,
                                child: Column(
                                  children: [
                                    for (final item in group.value) ...[
                                      if (item != group.value.first)
                                        const Divider(height: 1, indent: 64),
                                      ListTile(
                                        key: ValueKey('analytics_${item.kind}'),
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 14,
                                              vertical: 6,
                                            ),
                                        leading: IosSquircleIcon(
                                          icon:
                                              _icons[item.kind] ??
                                              Icons.assessment,
                                          color: AppTheme.accent(context),
                                          soft: true,
                                        ),
                                        title: Text(
                                          item.title,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        subtitle: Text(item.description),
                                        trailing: const Icon(
                                          Icons.chevron_right_rounded,
                                          size: 18,
                                        ),
                                        onTap: () => Navigator.push(
                                          context,
                                          MaterialPageRoute<void>(
                                            builder: (_) => _Selection(
                                              type: item,
                                              allOrganizations: all,
                                              today: data.today,
                                              assistant: !all && item.forecast
                                                  ? const AssistantTask(
                                                      '',
                                                      AssistantFormat.report,
                                                    )
                                                  : null,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }

  void _ask(
    BuildContext context,
    AiAnalyticsCatalog current, {
    bool settingsOnly = false,
  }) {
    final session = TenantService.sessionGeneration;
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (context) => Consumer(
          builder: (context, ref, _) {
            // Перезагрузка каталога после смены организации, прав или сессии
            // уничтожает черновик и прерывает активную диктовку.
            if (ref.watch(aiCatalogProvider).asData?.value != current ||
                ref.watch(isOfflineProvider) ||
                session != TenantService.sessionGeneration) {
              return Scaffold(
                appBar: AppBar(title: const Text('Pulse AI')),
                body: const Center(child: Text('Откройте каталог заново.')),
              );
            }
            final rights = ref.watch(permissionStateProvider);
            final canChoose =
                !settingsOnly &&
                current.canQueryAllOrganizations &&
                TenantService.isSuperadmin &&
                rights.isLoaded;
            final all = canChoose && ref.watch(aiAllOrganizationsProvider);
            final result = all ? ref.watch(aiGlobalCatalogProvider) : null;
            final catalog = all ? result?.asData?.value : current;
            if (catalog == null) {
              return Scaffold(
                appBar: AppBar(title: const Text('Pulse AI')),
                body: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      children: [
                        const _OrganizationChoice(),
                        if (result?.hasError == true) ...[
                          const Text('Не удалось загрузить общие отчёты.'),
                          TextButton(
                            onPressed: () =>
                                ref.invalidate(aiGlobalCatalogProvider),
                            child: const Text('Повторить'),
                          ),
                        ] else
                          const CircularProgressIndicator(),
                      ],
                    ),
                  ),
                ),
              );
            }
            final topics = _reports(catalog, rights);
            final canLocate =
                !all && catalog.houseCoordinates && _canUpdateAllHouses(rights);
            Widget compose(
              BuildContext context, [
              PulseSearchCatalog? search,
              Widget? tools,
              Future<void> Function(AssistantTask, String?)? onSearch,
            ]) => PulseAssistantComposer(
              key: ValueKey(all),
              organizationChoice: canChoose
                  ? const _OrganizationChoice()
                  : null,
              allOrganizations: all,
              searchCatalog: search,
              searchTools: tools,
              onSearch: onSearch,
              voice: !all && catalog.voice,
              topics: topics,
              recordSearch:
                  search != null ||
                  (catalog.recordSearch &&
                      (all
                          ? rights.canSearchAiRecords
                          : rights.canSearchLegacyAiRecords)),
              recordSources: catalog.recordSources,
              queryEngine: !all && catalog.queryEngine,
              queryMode: all ? null : catalog.queryMode,
              onHouseCoordinates: canLocate
                  ? () => _houseCoordinates(context, catalog)
                  : null,
              onHouseCoordinateIntent:
                  canLocate && catalog.houseCoordinateIntent
                  ? (question, token) async {
                      bool active() =>
                          context.mounted &&
                          !token.isCancelled &&
                          session == TenantService.sessionGeneration &&
                          !ref.read(isOfflineProvider) &&
                          ref.read(aiCatalogProvider).asData?.value == catalog;
                      if (!active()) return null;
                      final result = await ref
                          .read(incidentAiReplyServiceProvider)
                          .houseCoordinateIntent(question, token);
                      return active() ? result : null;
                    }
                  : null,
              onDirect: all || catalog.direct || search != null
                  ? (items, task, send, token) =>
                        _direct(context, ref, items, task, send, token, all)
                  : null,
              onContinue: (topic, assistant) => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => _Selection(
                    type: topic,
                    allOrganizations: all,
                    today: catalog.today,
                    assistant: assistant,
                  ),
                ),
              ),
            );
            if (!all && catalog.searchV2 && rights.canSearchAiRecords) {
              return PulseSearchWorkspace(
                settingsOnly: settingsOnly,
                compose: compose,
                onDenied: () {
                  if (context.mounted) ref.invalidate(aiCatalogProvider);
                },
              );
            }
            return Scaffold(
              appBar: AppBar(title: const Text('Pulse AI')),
              body: compose(context),
            );
          },
        ),
      ),
    );
  }

  void _houseCoordinates(BuildContext context, AiAnalyticsCatalog catalog) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('Координаты домов')),
          body: Consumer(
            builder: (_, ref, _) {
              if (ref.watch(aiCatalogProvider).asData?.value != catalog ||
                  !_canUpdateAllHouses(ref.watch(permissionStateProvider))) {
                return const Center(child: Text('Откройте каталог заново.'));
              }
              if (ref.watch(isOfflineProvider)) {
                return const Center(child: Text('Нет подключения к серверу.'));
              }
              return PulseHouseCoordinates(
                api: ref.watch(incidentAiReplyServiceProvider),
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _direct(
    BuildContext context,
    WidgetRef ref,
    List<AnalysisType> topics,
    AssistantTask task,
    bool send,
    CancelToken token,
    bool allOrganizations,
  ) async {
    ReportScope? scope;
    if (topics.any((topic) => topic.requiresObject)) {
      if (allOrganizations) return;
      // Only offer objects accessible for every selected source.
      final api = ref.read(incidentAiReplyServiceProvider);
      Map<(int?, int?), ReportScope>? common;
      try {
        for (final topic in topics) {
          final data = await api.analyticsFilters(topic, token);
          if (!context.mounted || token.isCancelled) return;
          final options = <(int?, int?), ReportScope>{
            for (final h in data['locations'] as List)
              (h['id'] as int, null): ReportScope(
                locationId: h['id'] as int,
                locationName: h['name'] as String,
              ),
            for (final b in data['boiler_houses'] as List)
              (null, b['id'] as int): ReportScope(
                boilerHouseId: b['id'] as int,
                boilerHouseName: b['name'] as String,
              ),
          };
          common ??= options;
          common.removeWhere((key, _) => !options.containsKey(key));
        }
      } catch (_) {
        if (context.mounted && !token.isCancelled) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Не удалось загрузить доступные объекты.'),
            ),
          );
        }
        return;
      }
      if (!context.mounted || token.isCancelled) return;
      final objects = common!.values.toList();
      if (objects.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Нет общего объекта для выбранных тем. Измените набор тем.',
            ),
          ),
        );
        return;
      }
      if (objects.length == 1) {
        scope = objects.single;
      } else {
        ModalRoute<ReportScope>? picker;
        token.whenCancel.then((_) {
          final route = picker;
          if (route != null && route.isActive) {
            route.navigator?.removeRoute(route);
          }
        });
        scope = await showModalBottomSheet<ReportScope>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (context) {
            picker = ModalRoute.of<ReportScope>(context);
            return _Objects(objects, allowAll: false);
          },
        );
        if (scope == null || !context.mounted || token.isCancelled) return;
      }
    }
    await showDirectPulse(
      context,
      topics: topics,
      task: task,
      scope: scope,
      send: !allOrganizations && send,
      allOrganizations: allOrganizations,
      autoRephrase:
          !allOrganizations &&
          ref.read(aiCatalogProvider).asData?.value.queryMode ==
              QueryMode.chromium,
    );
  }
}

class _Selection extends ConsumerStatefulWidget {
  const _Selection({
    required this.type,
    required this.today,
    required this.allOrganizations,
    this.assistant,
  });
  final bool allOrganizations;
  final AnalysisType type;
  final DateTime today;
  final AssistantTask? assistant;

  @override
  ConsumerState<_Selection> createState() => _SelectionState();
}

class _SelectionState extends ConsumerState<_Selection> {
  static const _history = {
    '3 месяца': 3,
    '6 месяцев': 6,
    '12 месяцев': 12,
    '24 месяца': 24,
  };
  late DateTime _from, _to;
  String? _preset;
  ReportScope? _scope;
  late bool _compare;
  bool _expired = false;
  ModalRoute<ReportScope>? _objectPicker;
  CancelToken? _filterRequest;
  AnalysisType get type => widget.type;
  DateTime get today => widget.today;

  @override
  void initState() {
    super.initState();
    _compare = !type.forecast;
    _select(_initialPreset());
    ref.listenManual(tenantSessionProvider, (_, _) => _expire());
    if (widget.allOrganizations) {
      ref.listenManual(aiAllOrganizationsProvider, (_, all) {
        if (!all) _expire();
      });
    }
    ref.listenManual(currentOrganizationProvider, (_, _) => _expire());
    ref.listenManual(currentOrganizationFunctionProvider, (_, _) => _expire());
    ref.listenManual(offlineIdentityProvider, (_, _) => _expire());
    ref.listenManual(incidentAiReplyServiceProvider, (_, _) => _expire());
    ref.listenManual(permissionStateProvider, (before, rights) {
      if (!rights.isLoaded ||
          !type.allows(rights.hasPermission) ||
          !mapEquals(before?.permissions, rights.permissions)) {
        _expire();
      }
    });
  }

  String _initialPreset() {
    if (type.forecast) return '12 месяцев';
    final text = widget.assistant?.question.toLowerCase() ?? '';
    if (RegExp(r'(прошл|предыдущ)[а-я]+ месяц').hasMatch(text)) {
      return 'Прошлый месяц';
    }
    if (RegExp(r'(этот|текущий) месяц').hasMatch(text)) return 'Месяц';
    if (!type.monthly && text.contains('сегодня')) return 'Сегодня';
    return type.monthly ? 'Прошлый месяц' : '7 дней';
  }

  void _expire() {
    _filterRequest?.cancel();
    final picker = _objectPicker;
    if (picker != null && picker.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (picker.isActive) picker.navigator?.removeRoute(picker);
      });
    }
    if (mounted) {
      setState(() {
        _scope = null;
        _expired = true;
      });
    }
  }

  @override
  void dispose() {
    _filterRequest?.cancel();
    super.dispose();
  }

  void _select(String value) {
    _preset = value;
    final y = today.year, m = today.month;
    if (_history[value] case final months?) {
      _from = DateTime(y, m - months);
      _to = DateTime(y, m - 1);
      return;
    }
    _from = switch (value) {
      'Сегодня' => today,
      '7 дней' => DateTime(y, m, today.day - 6),
      'Прошлый месяц' => DateTime(y, m - 1),
      'Квартал' => DateTime(y, ((m - 1) ~/ 3) * 3 + 1),
      'Год' => DateTime(y),
      _ => DateTime(y, m),
    };
    _to = value == 'Прошлый месяц' ? DateTime(y, m, 0) : today;
    if (type.monthly) _to = DateTime(_to.year, _to.month);
  }

  String _label(DateTime d) => type.monthly
      ? formatMonthYearRu(d)
      : '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

  Future<void> _pick(bool start) async {
    final initial = start ? _from : _to;
    final picker = type.monthly
        ? showMonthYearPickerDialog(
            context: context,
            initialDate: initial,
            currentDate: today,
            firstYear: 1900,
            lastYear: today.year,
            title: start ? 'Первый месяц' : 'Последний месяц',
          )
        : showDatePicker(
            context: context,
            initialDate: initial,
            firstDate: DateTime(1900),
            lastDate: today,
            currentDate: today,
          );
    final date = await picker;
    if (!mounted || _expired || date == null) return;
    if (type.forecast && !date.isBefore(DateTime(today.year, today.month))) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Для прогноза выберите завершённый месяц.'),
        ),
      );
      return;
    }
    if (date.isAfter(today)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Выберите уже начавшийся месяц.')),
      );
      return;
    }
    setState(() {
      _preset = null;
      if (start || date.isBefore(_from)) _from = date;
      if (!start || date.isAfter(_to)) _to = date;
    });
  }

  Future<void> _chooseObject() async {
    final token = CancelToken();
    setState(() => _filterRequest = token);
    try {
      final result = await ref
          .read(incidentAiReplyServiceProvider)
          .analyticsFilters(type, token);
      if (!mounted || token.isCancelled) return;
      setState(() => _filterRequest = null);
      final options = [
        for (final b in result['boiler_houses'] as List)
          ReportScope(
            boilerHouseId: b['id'] as int,
            boilerHouseName: b['name'] as String,
          ),
        for (final h in result['locations'] as List)
          ReportScope(
            locationId: h['id'] as int,
            locationName: h['name'] as String,
          ),
      ];
      final selected = await showModalBottomSheet<ReportScope>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) {
          _objectPicker = ModalRoute.of<ReportScope>(context);
          return _expired
              ? const SizedBox.shrink()
              : _Objects(options, allowAll: !type.requiresObject);
        },
      );
      _objectPicker = null;
      if (mounted && !_expired && !token.isCancelled && selected != null) {
        setState(
          () => _scope =
              selected.locationId == null && selected.boilerHouseId == null
              ? null
              : selected,
        );
      }
    } catch (_) {
      if (mounted && !token.isCancelled) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Не удалось загрузить список объектов.'),
          ),
        );
      }
    } finally {
      if (mounted && _filterRequest == token) {
        setState(() => _filterRequest = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final disabled = _filterRequest != null || ref.watch(isOfflineProvider);
    final missingObject = type.requiresObject && _scope == null;
    final months = (_to.year - _from.year) * 12 + _to.month - _from.month + 1;
    final tooLong =
        (widget.allOrganizations || widget.assistant != null) &&
        (type.monthly ? months > 24 : _to.difference(_from).inDays > 731);
    final invalid = tooLong || (type.forecast && months < 3);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.assistant == null ? 'Параметры отчёта' : 'Pulse AI'),
      ),
      body: _expired
          ? const Center(
              child: Text('Доступ изменился. Откройте каталог заново.'),
            )
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 660),
                child: ListView(
                  padding: const EdgeInsets.all(18),
                  children: [
                    Text(
                      type.title,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(type.description),
                    if (widget.allOrganizations) const Text('Все организации'),
                    if (widget.assistant case final task?) ...[
                      const SizedBox(height: 10),
                      Text(
                        task.format.label,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      if (task.question.isNotEmpty) Text(task.question),
                    ],
                    const SizedBox(height: 24),
                    IosSectionHeader(
                      type.monthly ? 'Расчётные месяцы' : 'Период по Москве',
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final item
                            in type.forecast
                                ? _history.keys
                                : [
                                    if (!type.monthly) ...['Сегодня', '7 дней'],
                                    'Месяц',
                                    'Прошлый месяц',
                                    'Квартал',
                                    'Год',
                                  ])
                          ChoiceChip(
                            label: Text(item),
                            selected: item == _preset,
                            onSelected: (_) => setState(() => _select(item)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (type.forecast || tooLong)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          type.forecast
                              ? 'Выберите от 3 до 24 завершённых месяцев подряд для прогноза на следующий месяц.'
                              : 'Для Pulse AI выберите период не длиннее двух лет.',
                          style: TextStyle(
                            color: invalid
                                ? Theme.of(context).colorScheme.error
                                : null,
                          ),
                        ),
                      ),
                    IosGlassCard(
                      padding: EdgeInsets.zero,
                      margin: EdgeInsets.zero,
                      child: Column(
                        children: [
                          for (final start in [true, false])
                            ListTile(
                              leading: const Icon(
                                Icons.calendar_today_outlined,
                              ),
                              title: Text(start ? 'Начало' : 'Окончание'),
                              subtitle: Text(_label(start ? _from : _to)),
                              trailing: const Icon(
                                Icons.edit_calendar_outlined,
                              ),
                              onTap: () => _pick(start),
                            ),
                          if (!widget.allOrganizations &&
                              (type.canFilter || type.requiresObject)) ...[
                            const Divider(height: 1),
                            ListTile(
                              leading: Icon(
                                type.boilersOnly
                                    ? Icons.factory_outlined
                                    : Icons.domain_rounded,
                              ),
                              title: Text(
                                type.boilersOnly ? 'Котельная' : 'Объект',
                              ),
                              subtitle: Text(
                                _scope?.label ??
                                    (type.requiresObject
                                        ? type.boilersOnly
                                              ? 'Выберите доступную котельную'
                                              : 'Выберите доступный объект'
                                        : 'Вся организация'),
                              ),
                              trailing: _filterRequest == null
                                  ? const Icon(Icons.chevron_right_rounded)
                                  : const SizedBox.square(
                                      dimension: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                              onTap: disabled ? null : _chooseObject,
                            ),
                          ],
                          if (!type.forecast)
                            SwitchListTile(
                              value: _compare,
                              onChanged: (v) => setState(() => _compare = v),
                              title: const Text(
                                'Сравнить с предыдущим периодом',
                              ),
                              subtitle: Text(
                                type.monthly
                                    ? 'Столько же предыдущих месяцев'
                                    : 'Столько же предыдущих дней',
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      icon: const Icon(Icons.preview_outlined),
                      label: const Text('Проверить показатели'),
                      onPressed: disabled || invalid || missingObject
                          ? null
                          : () => showAiReport(
                              context,
                              kind: type.kind,
                              analysis: type,
                              allOrganizations: widget.allOrganizations,
                              assistant: widget.assistant,
                              compare: _compare,
                              scope: _scope,
                              dateFrom: _from.toIso8601String().substring(
                                0,
                                10,
                              ),
                              dateTo: _to.toIso8601String().substring(0, 10),
                            ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      ref.watch(isOfflineProvider)
                          ? 'Требуется подключение к серверу.'
                          : widget.allOrganizations
                          ? 'Все показатели рассчитываются в Pulse.'
                          : widget.assistant != null
                          ? 'Сервер Pulse подготовит показатели и текст запроса для проверки. На этом шаге данные останутся в Pulse.'
                          : 'На этом шаге данные останутся в Pulse.',
                      style: Theme.of(context).textTheme.bodySmall,
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _Objects extends StatefulWidget {
  const _Objects(this.options, {required this.allowAll});
  final List<ReportScope> options;
  final bool allowAll;
  @override
  State<_Objects> createState() => _ObjectsState();
}

class _ObjectsState extends State<_Objects> {
  String _query = '';
  @override
  Widget build(BuildContext context) {
    final items = AddressSearchQuery(_query).ranked(
      widget.options,
      (item) => item.label,
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .85,
        child: Column(
          children: [
            const IosSheetHeader(title: 'Объект отчёта'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Поиск по названию или адресу',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (v) =>
                    setState(() => _query = v.trim().toLowerCase()),
              ),
            ),
            if (widget.allowAll)
              ListTile(
                leading: const Icon(Icons.public),
                title: const Text('Вся организация'),
                onTap: () => Navigator.pop(context, const ReportScope()),
              ),
            if (items.isEmpty) const Text('Нет подходящих объектов.'),
            Expanded(
              child: ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final item = items[index];
                  return ListTile(
                    leading: Icon(
                      item.locationId != null
                          ? Icons.apartment
                          : Icons.factory_outlined,
                    ),
                    title: Text(item.label),
                    onTap: () => Navigator.pop(context, item),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
