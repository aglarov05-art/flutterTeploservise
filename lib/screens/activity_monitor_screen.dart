import 'dart:async';
import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/legal_case_models.dart';
import '../models/permission_key.dart';
import '../services/base_api_service.dart';
import '../services/file_export_helper.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/money_format.dart' show formatRub;
import '../utils/network_errors.dart';
import '../utils/offline_write.dart';
import '../utils/platform_info.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/legal_case_badge.dart';
import '../widgets/legal_case_sheet.dart';
import 'payment_documents_screen.dart';

/// Монитор активности жильцов — анализ платёжной дисциплины
class ActivityMonitorScreen extends ConsumerStatefulWidget {
  const ActivityMonitorScreen({super.key});

  @override
  ConsumerState<ActivityMonitorScreen> createState() =>
      _ActivityMonitorScreenState();
}

class _ActivityMonitorScreenState extends ConsumerState<ActivityMonitorScreen>
    with SingleTickerProviderStateMixin, RealtimeScreenMixin<ActivityMonitorScreen> {
  late TabController _tabController;
  Map<String, dynamic> _data = {};
  bool _isLoading = true;
  bool _showShortSummary = false;
  int _request = 0;
  bool _loadingData = false;
  bool _pending = false;
  String? _error;
  final _searchController = TextEditingController();
  Timer? _searchDebounce;
  int? _locationId;

  final _tabs = const [
    Tab(icon: Icon(Icons.warning_amber_rounded, size: 19), text: 'Злостные'),
    Tab(icon: Icon(Icons.trending_down_rounded, size: 19), text: 'Нерегулярные'),
    Tab(icon: Icon(Icons.check_circle_rounded, size: 19), text: 'Стабильные'),
    Tab(icon: Icon(Icons.handshake_rounded, size: 19), text: 'Обещали'),
    Tab(icon: Icon(Icons.balance_rounded, size: 19), text: 'Досудебка / Суд'),
    Tab(icon: Icon(Icons.gavel_rounded, size: 19), text: 'Суд. решение'),
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _tabs.length, vsync: this);
    _loadData();
    subscribeRealtime(
      {
        'payment_promise',
        'session_event',
        'action_log',
        'payment_document',
        'saved_location',
        'receipt_reconcile',
        'cashier_shift',
        'cashier_operation',
        'account',
        'user',
        'presence',
        'legal_case',
      },
      readsFromServer: true,
      onEvents: _handleRealtimeEvents,
    );
  }

  void _handleRealtimeEvents(List<RealtimeDomainEvent> events) {
    if (!mounted || events.isEmpty) return;

    final hasNonLegalOrBulk = events.any(
      (e) =>
          e.isBulkReload ||
          e.entityType != 'legal_case' ||
          e.entityData == null,
    );
    if (hasNonLegalOrBulk || _data.isEmpty || _loadingData) {
      unawaited(_loadData(silent: true));
      return;
    }

    var patchedAny = false;
    for (final event in events) {
      final ed = event.entityData;
      if (ed == null) continue;
      final accountId = _extractAccountIdFromEvent(event, ed);
      if (accountId == null) continue;
      _applyLegalCasePatch(accountId, ed);
      patchedAny = true;
    }

    if (!patchedAny) {
      unawaited(_loadData(silent: true));
    }
  }

  int? _extractAccountIdFromEvent(
    RealtimeDomainEvent event,
    Map<String, dynamic> entityData,
  ) {
    final fromData = entityData['account_id'];
    if (fromData is num) return fromData.toInt();
    if (fromData is String) {
      final parsed = int.tryParse(fromData);
      if (parsed != null) return parsed;
    }
    if (event.parentType == 'account' && event.parentId != null) {
      return event.parentId;
    }
    final rawId = event.entityId;
    return rawId == null ? null : int.tryParse(rawId);
  }

  /// Точечное in-place обновление карточки ЛС, списков вкладок и KPI-счётчиков
  /// по событию `legal_case` (без перезагрузки HTTP и без сброса скролла/поиска/вкладки).
  void _applyLegalCasePatch(int accountId, Map<String, dynamic> summaryJson) {
    if (!mounted || _data.isEmpty) return;

    final summary = LegalCaseSummary.fromJson(summaryJson);
    final normalizedJson = summary.toJson();
    final isActiveDecision = summary.isActiveCourtDecision;
    final isInWork = summary.isInWork;

    final rawCategories = _data['categories'];
    if (rawCategories is! Map) return;

    final updatedCategories = <String, List<Map<String, dynamic>>>{};
    for (final entry in rawCategories.entries) {
      final list = entry.value;
      if (list is List) {
        updatedCategories[entry.key.toString()] = list
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
      }
    }

    Map<String, dynamic>? canonicalEntry;
    const baseCategoryKeys = ['chronic', 'irregular', 'stable', 'promised'];
    for (final key in baseCategoryKeys) {
      final list = updatedCategories[key];
      if (list == null) continue;
      for (var i = 0; i < list.length; i++) {
        final itemAccId = (list[i]['account_id'] as num?)?.toInt();
        if (itemAccId == accountId) {
          final patched = Map<String, dynamic>.from(list[i])
            ..['legal_case'] = normalizedJson
            ..['has_court_decision'] = isActiveDecision;
          list[i] = patched;
          canonicalEntry ??= patched;
        }
      }
    }

    // Fallback: если ЛС присутствовал только в legal_in_work / court_decision
    if (canonicalEntry == null) {
      for (final key in const ['legal_in_work', 'court_decision']) {
        final list = updatedCategories[key];
        if (list == null) continue;
        for (final item in list) {
          if ((item['account_id'] as num?)?.toInt() == accountId) {
            canonicalEntry = Map<String, dynamic>.from(item)
              ..['legal_case'] = normalizedJson
              ..['has_court_decision'] = isActiveDecision;
            break;
          }
        }
        if (canonicalEntry != null) break;
      }
    }

    final legalInWorkList =
        updatedCategories['legal_in_work'] ?? <Map<String, dynamic>>[];
    final courtDecisionList =
        updatedCategories['court_decision'] ?? <Map<String, dynamic>>[];

    legalInWorkList.removeWhere(
      (item) => (item['account_id'] as num?)?.toInt() == accountId,
    );
    courtDecisionList.removeWhere(
      (item) => (item['account_id'] as num?)?.toInt() == accountId,
    );

    if (canonicalEntry != null) {
      if (isInWork) {
        legalInWorkList.add(Map<String, dynamic>.from(canonicalEntry));
        legalInWorkList.sort(
          (a, b) => ((b['current_debt'] as num?)?.toDouble() ?? 0).compareTo(
            (a['current_debt'] as num?)?.toDouble() ?? 0,
          ),
        );
      }
      if (isActiveDecision) {
        courtDecisionList.add(Map<String, dynamic>.from(canonicalEntry));
        courtDecisionList.sort(
          (a, b) => ((b['current_debt'] as num?)?.toDouble() ?? 0).compareTo(
            (a['current_debt'] as num?)?.toDouble() ?? 0,
          ),
        );
      }
    }

    updatedCategories['legal_in_work'] = legalInWorkList;
    updatedCategories['court_decision'] = courtDecisionList;

    // Пересчитываем сводные счётчики по уникальным ЛС
    final seenAccountIds = <int>{};
    var pretrialSentCount = 0;
    var pretrialDeliveredCount = 0;
    var courtFiledCount = 0;
    var recoveredCount = 0;

    for (final key in const [
      'chronic',
      'irregular',
      'stable',
      'legal_in_work',
      'court_decision',
    ]) {
      final list = updatedCategories[key];
      if (list == null) continue;
      for (final item in list) {
        final id = (item['account_id'] as num?)?.toInt();
        if (id == null || !seenAccountIds.add(id)) continue;
        final lc = LegalCaseSummary.tryFromDynamic(item['legal_case']);
        if (lc == null) continue;
        if (lc.stage == LegalCaseStage.pretrialSent) {
          pretrialSentCount++;
        } else if (lc.stage == LegalCaseStage.pretrialDelivered) {
          pretrialDeliveredCount++;
        } else if (lc.stage == LegalCaseStage.courtFiled) {
          courtFiledCount++;
        }
        if (lc.isRecovered) {
          recoveredCount++;
        }
      }
    }

    final updatedSummary = Map<String, dynamic>.from(_summary)
      ..['legal_in_work_count'] = legalInWorkList.length
      ..['court_decision_count'] = courtDecisionList.length
      ..['pretrial_sent_count'] = pretrialSentCount
      ..['pretrial_delivered_count'] = pretrialDeliveredCount
      ..['court_filed_count'] = courtFiledCount
      ..['recovered_count'] = recoveredCount;

    setState(() {
      _data = {
        ..._data,
        'summary': updatedSummary,
        'categories': updatedCategories,
      };
    });
  }

  Future<void> _openLegalCaseSheet(Map<String, dynamic> item) async {
    final accountId = (item['account_id'] as num?)?.toInt();
    if (accountId == null) return;
    final initialSummary = LegalCaseSummary.tryFromDynamic(item['legal_case']);
    final updated = await showLegalCaseSheet(
      context,
      accountId: accountId,
      accountNumber: item['account_number']?.toString(),
      fio: item['fio']?.toString(),
      address: item['address']?.toString(),
      initialSummary: initialSummary,
    );
    if (!mounted || updated == null) return;
    _applyLegalCasePatch(accountId, updated.summary.toJson());
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadData({bool silent = false}) async {
    if (silent && _loadingData) {
      _pending = true;
      return;
    }
    _searchDebounce?.cancel();
    final request = ++_request;
    _pending = false;
    _loadingData = true;
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{};
      if (_locationId != null) params['location_id'] = _locationId;
      final q = _searchController.text.trim();
      if (q.isNotEmpty) params['search'] = q;

      final response =
          await dio.get('/activity-monitor/', queryParameters: params);
      if (!mounted || request != _request) return;
      if (response.statusCode == 200) {
        setState(() {
          _data = response.data as Map<String, dynamic>;
          _error = null;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted || request != _request) return;
      if (!silent || _data.isEmpty) {
        setState(() {
          if (!silent) _data = {};
          _error = isNetworkError(e)
              ? 'Данные об оплатах ещё не загружены. Завершите синхронизацию при подключении.'
              : ErrorMessageMapper.map(e);
          _isLoading = false;
        });
      }
    } finally {
      if (mounted && request == _request) {
        _loadingData = false;
        if (_pending) unawaited(_loadData(silent: true));
      }
    }
  }

  void _onSearchChanged() {
    ++_request;
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _loadData();
    });
  }

  Future<void> _exportPdf() async {
    final currentTab = _tabController.index;
    const tabCategories = [
      'chronic',
      'irregular',
      'stable',
      'promised',
      'legal_in_work',
      'court_decision',
    ];
    final cat = (currentTab >= 0 && currentTab < tabCategories.length)
        ? tabCategories[currentTab]
        : 'chronic';
    final defaultName =
        'monitor_${cat}_${DateTime.now().millisecondsSinceEpoch}.pdf';

    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{'category': cat};
      if (_locationId != null) params['location_id'] = _locationId;
      final q = _searchController.text.trim();
      if (q.isNotEmpty) params['search'] = q;

      final response = await dio.get(
        '/activity-monitor/export/pdf',
        queryParameters: params,
        options: Options(responseType: ResponseType.bytes),
      );

      if (response.statusCode != 200) return;
      final bytes = response.data as List<int>;

      if (kIsWeb) {
        await FileExportHelper.exportBytes(
          bytes: Uint8List.fromList(bytes),
          fileName: defaultName,
          mimeType: 'application/pdf',
          subject: defaultName,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Скачано: $defaultName'),
            backgroundColor: AppTheme.green(context),
          ));
        }
        return;
      }

      if (AppPlatform.isMobile) {
        final tempDir = await getTemporaryDirectory();
        final tempFile = File('${tempDir.path}/$defaultName');
        await tempFile.writeAsBytes(bytes);
        if (!mounted) return;
        final box = context.findRenderObject() as RenderBox?;
        final shareOrigin = box != null
            ? box.localToGlobal(Offset.zero) & box.size
            : const Rect.fromLTWH(0, 0, 100, 100);
        await SharePlus.instance.share(ShareParams(
          files: [XFile(tempFile.path, mimeType: 'application/pdf')],
          subject: defaultName,
          sharePositionOrigin: shareOrigin,
        ));
        return;
      }

      String? savePath;
      try {
        savePath = await FilePicker.saveFile(
            dialogTitle: 'Сохранить PDF', fileName: defaultName);
      } catch (_) {
        try {
          final dir =
              await FilePicker.getDirectoryPath(dialogTitle: 'Выберите папку');
          if (dir != null) savePath = '$dir/$defaultName';
        } catch (_) {}
      }
      if (savePath == null) return;

      final filePath = savePath.endsWith('.pdf') ? savePath : '$savePath.pdf';
      await File(filePath).writeAsBytes(bytes);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Сохранено: $filePath'),
          backgroundColor: AppTheme.green(context),
          duration: const Duration(seconds: 5),
        ));
      }
    } on DioException catch (e) {
      if (!mounted) return;
      final statusCode = e.response?.statusCode;
      String msg;
      if (statusCode == 404) {
        msg =
            'Функция экспорта PDF ещё не доступна на сервере. Требуется обновление бэкенда.';
      } else if (statusCode == 500) {
        msg = 'Ошибка сервера при генерации PDF. Обратитесь к администратору.';
      } else {
        msg = 'Ошибка сети ($statusCode). Проверьте подключение.';
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(msg),
        backgroundColor:
            statusCode == 404 ? AppTheme.orange(context) : AppTheme.red(context),
        duration: const Duration(seconds: 4),
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Ошибка: $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Map<String, dynamic> get _summary =>
      (_data['summary'] as Map<String, dynamic>?) ?? {};
  Map<String, dynamic> get _categories =>
      (_data['categories'] as Map<String, dynamic>?) ?? {};

  List<Map<String, dynamic>> _getList(String key) {
    final list = _categories[key];
    if (list is List) return list.cast<Map<String, dynamic>>();
    return [];
  }

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);

    final size = MediaQuery.sizeOf(context);
    final short = size.height < 500;
    final tabs = TabBar(
      controller: _tabController,
      tabs: short
          ? [for (final tab in _tabs) Tab(text: tab.text)]
          : _tabs,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      labelPadding: const EdgeInsets.symmetric(horizontal: 12),
    );
    return Scaffold(
      appBar: AppBar(
        titleSpacing: size.width < 420 ? 4 : null,
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          child: Text('Монитор активности'),
        ),
        actions: [
          IosCircleIconButton(
            icon: Icons.picture_as_pdf_rounded,
            tooltip: 'Экспорт PDF',
            onPressed: _exportPdf,
          ),
          const SizedBox(width: 8),
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _loadData,
          ),
          const SizedBox(width: 12),
        ],
        bottom: size.width >= 900
            ? tabs
            : PreferredSize(
                preferredSize: tabs.preferredSize,
                child: Row(
                  children: [
                    Expanded(child: tabs),
                    PopupMenuButton<int>(
                      tooltip: 'Все категории',
                      icon: const Icon(Icons.expand_more_rounded),
                      onSelected: _tabController.animateTo,
                      itemBuilder: (_) => [
                        for (var i = 0; i < _tabs.length; i++)
                          CheckedPopupMenuItem(
                            value: i,
                            checked: i == _tabController.index,
                            child: Text(_tabs[i].text!),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
      ),
      body: LayoutBuilder(builder: (context, constraints) {
        final isWide = constraints.maxWidth > 720;
        final pad = isWide ? 20.0 : 14.0;

        final search = IosSearchBar(
          controller: _searchController,
          hintText: 'ФИО, ЛС или адрес',
          onChanged: (_) {
            setState(() {});
            _onSearchChanged();
          },
          onClear: _loadData,
        );
        final header = Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(pad, short ? 4 : 10, pad, 6),
              child: short && _error == null && _summary.isNotEmpty
                  ? Row(
                      children: [
                        Expanded(child: search),
                        TextButton.icon(
                          icon: Icon(_showShortSummary
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded),
                          label: Text('Всего ${_summary['total_accounts'] ?? 0}'),
                          onPressed: () => setState(
                            () => _showShortSummary = !_showShortSummary,
                          ),
                        ),
                      ],
                    )
                  : search,
            ),
            if (!_isLoading &&
                _error == null &&
                _summary.isNotEmpty &&
                (!short || _showShortSummary))
              _buildSummaryBar(context, isWide, pad),
          ],
        );
        final content = _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? IosEmptyState(
                    icon: Icons.error_outline_rounded,
                    iconColor: red,
                    title: 'Ошибка загрузки',
                    subtitle: _error!,
                    action: FilledButton.icon(
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Повторить'),
                      onPressed: _loadData,
                    ),
                  )
                : TabBarView(
                    controller: _tabController,
                    children: [
                      _buildList(
                        _getList('chronic'),
                        red,
                        Icons.warning_amber_rounded,
                        isWide,
                        pad,
                      ),
                      _buildList(
                        _getList('irregular'),
                        orange,
                        Icons.trending_down_rounded,
                        isWide,
                        pad,
                      ),
                      _buildList(
                        _getList('stable'),
                        green,
                        Icons.check_circle_rounded,
                        isWide,
                        pad,
                      ),
                      _buildList(
                        _getList('promised'),
                        accent,
                        Icons.handshake_rounded,
                        isWide,
                        pad,
                      ),
                      _buildList(
                        _getList('legal_in_work'),
                        AppTheme.systemPurple,
                        Icons.balance_rounded,
                        isWide,
                        pad,
                      ),
                      _buildList(
                        _getList('court_decision'),
                        red,
                        Icons.gavel_rounded,
                        isWide,
                        pad,
                      ),
                    ],
                  );
        return Center(
          child: IosAdaptiveBody(
            child: constraints.maxHeight < 500 || !isWide
                ? NestedScrollView(
                    headerSliverBuilder: (_, _) => [SliverToBoxAdapter(child: header)],
                    body: content,
                  )
                : Column(children: [header, Expanded(child: content)]),
          ),
        );
      }),
    );
  }

  Widget _buildSummaryBar(BuildContext context, bool isWide, double pad) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final accent = AppTheme.accent(context);
    final legalInWorkCount =
        (_summary['legal_in_work_count'] as num?)?.toInt() ??
            _getList('legal_in_work').length;
    final courtDecisionCount =
        (_summary['court_decision_count'] as num?)?.toInt() ??
            _getList('court_decision').length;
    final pretrialSent =
        (_summary['pretrial_sent_count'] as num?)?.toInt() ?? 0;
    final pretrialDelivered =
        (_summary['pretrial_delivered_count'] as num?)?.toInt() ?? 0;
    final courtFiled = (_summary['court_filed_count'] as num?)?.toInt() ?? 0;
    final stageBreakdown =
        (pretrialSent + pretrialDelivered + courtFiled) > 0
            ? 'Отпр: $pretrialSent · Вруч: $pretrialDelivered · Суд: $courtFiled'
            : null;

    if (isWide) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: pad, vertical: 6),
        child: Column(
          children: [
            Row(children: [
              Expanded(
                child: _summaryCard(
                  context,
                  'Всего',
                  '${_summary['total_accounts'] ?? 0}',
                  cs.onSurface,
                  Icons.people_rounded,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _summaryCard(
                  context,
                  'Стабильные',
                  '${_summary['stable_count'] ?? 0}',
                  green,
                  Icons.check_circle_rounded,
                  onTap: () => _tabController.animateTo(2),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _summaryCard(
                  context,
                  'Нерегулярные',
                  '${_summary['irregular_count'] ?? 0}',
                  orange,
                  Icons.trending_down_rounded,
                  onTap: () => _tabController.animateTo(1),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _summaryCard(
                  context,
                  'Злостные',
                  '${_summary['chronic_count'] ?? 0}',
                  red,
                  Icons.warning_amber_rounded,
                  onTap: () => _tabController.animateTo(0),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _summaryCard(
                  context,
                  'Обещали',
                  '${_summary['promised_count'] ?? 0}',
                  accent,
                  Icons.handshake_rounded,
                  onTap: () => _tabController.animateTo(3),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: _summaryCard(
                  context,
                  'Досудебка / Суд',
                  '$legalInWorkCount',
                  AppTheme.systemPurple,
                  Icons.balance_rounded,
                  key: const ValueKey('kpi_legal_in_work'),
                  subtitle: stageBreakdown,
                  onTap: () => _tabController.animateTo(4),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _summaryCard(
                  context,
                  'Судебные решения',
                  '$courtDecisionCount',
                  red,
                  Icons.gavel_rounded,
                  key: const ValueKey('kpi_court_decision'),
                  subtitle: courtDecisionCount > 0
                      ? 'Активные невзысканные'
                      : 'Нет активных',
                  onTap: () => _tabController.animateTo(5),
                ),
              ),
            ]),
          ],
        ),
      );
    }

    return IosGlassCard(
      margin: EdgeInsets.symmetric(horizontal: pad, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              Expanded(child: _summaryItem(
                'Всего',
                '${_summary['total_accounts'] ?? 0}',
                cs.onSurface,
              )),
              Expanded(child: _summaryItem(
                'Стабильные',
                '${_summary['stable_count'] ?? 0}',
                green,
                onTap: () => _tabController.animateTo(2),
              )),
              Expanded(child: _summaryItem(
                'Нерегулярные',
                '${_summary['irregular_count'] ?? 0}',
                orange,
                onTap: () => _tabController.animateTo(1),
              )),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(child: _summaryItem(
                'Злостные',
                '${_summary['chronic_count'] ?? 0}',
                red,
                onTap: () => _tabController.animateTo(0),
              )),
              Expanded(child: _summaryItem(
                'Обещали',
                '${_summary['promised_count'] ?? 0}',
                accent,
                onTap: () => _tabController.animateTo(3),
              )),
            ],
          ),
          Divider(height: 14, color: cs.onSurface.withAlpha(20)),
          Row(
            children: [
              Expanded(
                child: _compactLegalKpiPill(
                  context,
                  key: const ValueKey('kpi_legal_in_work'),
                  icon: Icons.balance_rounded,
                  label: 'Досудебка / Суд',
                  value: '$legalInWorkCount',
                  color: AppTheme.systemPurple,
                  onTap: () => _tabController.animateTo(4),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _compactLegalKpiPill(
                  context,
                  key: const ValueKey('kpi_court_decision'),
                  icon: Icons.gavel_rounded,
                  label: 'Суд. решения',
                  value: '$courtDecisionCount',
                  color: red,
                  onTap: () => _tabController.animateTo(5),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _compactLegalKpiPill(
    BuildContext context, {
    Key? key,
    required IconData icon,
    required String label,
    required String value,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withAlpha(24),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withAlpha(80), width: 0.8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 15, color: color),
                const SizedBox(width: 6),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      value,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: color,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _summaryCard(
    BuildContext context,
    String label,
    String value,
    Color color,
    IconData icon, {
    Key? key,
    String? subtitle,
    VoidCallback? onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    final tint = color == cs.onSurface ? AppTheme.systemIndigo : color;
    return IosGlassCard(
      key: key,
      onTap: onTap,
      tintColor: tint,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      child: Row(children: [
        IosSquircleIcon(icon: icon, color: tint, size: 34),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140)),
              ),
              Text(
                value,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
              if (subtitle != null)
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    color: cs.onSurface.withAlpha(125),
                  ),
                ),
            ],
          ),
        ),
      ]),
    );
  }

  Widget _summaryItem(
    String label,
    String value,
    Color color, {
    VoidCallback? onTap,
  }) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
        const SizedBox(height: 1),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label, style: TextStyle(fontSize: 11, color: color.withAlpha(200))),
        ),
      ],
    );
    if (onTap == null) return content;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: content,
      ),
    );
  }

  Widget _buildList(List<Map<String, dynamic>> items, Color color,
      IconData icon, bool isWide, double pad) {
    if (items.isEmpty) {
      return SingleChildScrollView(
        primary: true,
        child: IosEmptyState(
          icon: icon,
          iconColor: color,
          title: 'Нет записей',
          subtitle: 'В этой категории пока нет лицевых счетов',
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView.separated(
        primary: true,
        padding: EdgeInsets.fromLTRB(pad, 8, pad, 24),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) =>
            _buildResidentCard(items[index], color, isWide),
      ),
    );
  }

  Widget _buildResidentCard(
      Map<String, dynamic> item, Color color, bool isWide) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final accent = AppTheme.accent(context);
    final canReadLegal = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.legalCaseRead);

    final accountId = (item['account_id'] as num?)?.toInt();
    final fio = item['fio'] ?? 'Не указано';
    final address = item['address'] ?? '';
    final debt = (item['current_debt'] as num?)?.toDouble() ?? 0;
    final payRatio = (item['pay_ratio'] as num?)?.toDouble() ?? 0;
    final totalPeriods = item['total_periods'] ?? 0;
    final paidPeriods = item['paid_periods'] ?? 0;
    final hasPromise = item['has_active_promise'] == true;
    final neverPaid = item['never_paid'] == true;
    final unpaidStreak = (item['unpaid_streak'] as num?)?.toInt() ?? 0;
    final legalCase = LegalCaseSummary.tryFromDynamic(item['legal_case']);
    final hasCourtDecision = item['has_court_decision'] == true;
    final isActiveDecision =
        (legalCase?.isActiveCourtDecision ?? false) ||
        (legalCase == null && hasCourtDecision);
    final hasVisibleLegalBadge =
        isActiveDecision ||
        (legalCase != null && (legalCase.isInWork || legalCase.isRecovered));
    final debtColor = debt > 0.01 ? red : green;

    final stackAmount = MediaQuery.sizeOf(context).width < 500;
    final amount = Text(
      debt <= -0.01 ? 'Аванс ${formatRub(-debt)}' : formatRub(debt),
      style: TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: isWide ? 14.5 : 13.5,
        color: debtColor,
      ),
    );

    return IosGlassCard(
      onTap: () => _showResidentDetails(item, color),
      padding: EdgeInsets.symmetric(
          vertical: isWide ? 12 : 10, horizontal: isWide ? 14 : 12),
      child: Row(
        children: [
          Container(
            width: 3.5,
            height: hasVisibleLegalBadge ? (isWide ? 60 : 54) : (isWide ? 46 : 42),
            decoration: BoxDecoration(
              color: isActiveDecision ? red : color,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          SizedBox(width: isWide ? 12 : 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  fio,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: isWide ? 14.5 : 13.5,
                    color: cs.onSurface,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  address,
                  style: TextStyle(
                    fontSize: isWide ? 12 : 11,
                    color: cs.onSurface.withAlpha(140),
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                if (stackAmount) ...[const SizedBox(height: 4), amount],
                if (hasVisibleLegalBadge) ...[
                  const SizedBox(height: 5),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: LegalCaseStatusBadge(
                      legalCase: legalCase,
                      hasCourtDecisionFallback: hasCourtDecision,
                      compact: true,
                      showRecovered: true,
                      onTap: canReadLegal && accountId != null
                          ? () => _openLegalCaseSheet(item)
                          : null,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: isWide ? 120 : (stackAmount ? 56 : 82),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: (payRatio / 100).clamp(0.0, 1.0),
                          backgroundColor: cs.onSurface.withAlpha(22),
                          color: payRatio >= 70
                              ? green
                              : payRatio >= 30
                                  ? orange
                                  : red,
                          minHeight: 5,
                        ),
                      ),
                    ),
                    Text(
                      '$paidPeriods/$totalPeriods',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: cs.onSurface.withAlpha(135),
                      ),
                    ),
                    if (neverPaid || unpaidStreak >= 2)
                      Text(
                        neverPaid ? 'никогда не платил' : 'без опл. $unpaidStreak мес.',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: neverPaid ? red : orange,
                        ),
                      ),
                    if (hasPromise)
                      Icon(Icons.handshake_rounded, size: 13, color: accent),
                  ],
                ),
              ],
            ),
          ),
          if (!stackAmount) ...[const SizedBox(width: 8), amount],
          if (canReadLegal && accountId != null) ...[
            const SizedBox(width: 2),
            IconButton(
              key: ValueKey('legal_case_btn_$accountId'),
              tooltip: 'Судебно-претензионная работа',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              icon: Icon(
                Icons.gavel_rounded,
                size: 18,
                color: isActiveDecision
                    ? red
                    : (legalCase?.isInWork ?? false)
                        ? AppTheme.systemPurple
                        : cs.onSurface.withAlpha(135),
              ),
              onPressed: () => _openLegalCaseSheet(item),
            ),
          ],
          const SizedBox(width: 2),
          Icon(Icons.chevron_right_rounded,
              size: 18, color: cs.onSurface.withAlpha(90)),
        ],
      ),
    );
  }

  void _showResidentDetails(Map<String, dynamic> item, Color color) {
    final accountId = (item['account_id'] as num?)?.toInt();
    final promises =
        (item['promises'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final debt = (item['current_debt'] as num?)?.toDouble() ?? 0;
    final legalCase = LegalCaseSummary.tryFromDynamic(item['legal_case']);
    final hasCourtDecision = item['has_court_decision'] == true;
    final canReadLegal = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.legalCaseRead);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final red = AppTheme.red(ctx);
        final green = AppTheme.green(ctx);
        final orange = AppTheme.orange(ctx);
        final debtColor = debt > 0 ? red : green;

        return DraggableScrollableSheet(
          initialChildSize: 0.68,
          minChildSize: 0.35,
          maxChildSize: 0.92,
          expand: false,
          builder: (ctx, scroll) => Container(
            decoration: BoxDecoration(
              color: Theme.of(ctx).scaffoldBackgroundColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppTheme.sheetCornerRadius),
              ),
            ),
            child: Column(
              children: [
                IosSheetHeader(
                  title: item['fio'] ?? 'Жилец',
                  subtitle:
                      '${item['address'] ?? ''} · Л/С ${item['account_number'] ?? '-'}',
                  icon: Icons.person_rounded,
                  iconColor: color,
                ),
                Expanded(
                  child: SingleChildScrollView(
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        IosGlassCard(
                          tintColor: debtColor,
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              IosSquircleIcon(
                                icon: debt > 0
                                    ? Icons.account_balance_wallet_rounded
                                    : Icons.verified_rounded,
                                color: debtColor,
                                size: 36,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  children: [
                                    Text(
                                      debt > 0 ? 'Текущая задолженность' : 'Баланс',
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        color: cs.onSurface.withAlpha(160),
                                      ),
                                    ),
                                    Text(
                                      formatRub(debt),
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w700,
                                        color: debtColor,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        if (legalCase != null || hasCourtDecision || canReadLegal) ...[
                          IosGlassCard(
                            onTap: canReadLegal && accountId != null
                                ? () {
                                    Navigator.pop(ctx);
                                    _openLegalCaseSheet(item);
                                  }
                                : null,
                            tintColor: (legalCase?.isActiveCourtDecision ??
                                    hasCourtDecision)
                                ? red
                                : AppTheme.systemPurple,
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              children: [
                                IosSquircleIcon(
                                  icon: Icons.gavel_rounded,
                                  color: (legalCase?.isActiveCourtDecision ??
                                          hasCourtDecision)
                                      ? red
                                      : AppTheme.systemPurple,
                                  size: 34,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Судебно-претензионная работа',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: cs.onSurface.withAlpha(145),
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      if (legalCase != null &&
                                          (legalCase.isActiveCourtDecision ||
                                              legalCase.isInWork ||
                                              legalCase.isRecovered))
                                        LegalCaseStatusBadge(
                                          legalCase: legalCase,
                                          hasCourtDecisionFallback:
                                              hasCourtDecision,
                                          showRecovered: true,
                                        )
                                      else
                                        Text(
                                          'Не в работе',
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                            color: cs.onSurface,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                if (canReadLegal && accountId != null)
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 20,
                                    color: cs.onSurface.withAlpha(110),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                        ],
                        IosGlassCard(
                          padding: const EdgeInsets.all(14),
                          child: Column(children: [
                            _detailRow(
                              ctx,
                              'Оплачено периодов',
                              '${item['paid_periods']} из ${item['total_periods']}',
                              icon: Icons.calendar_today_rounded,
                            ),
                            _detailRow(
                              ctx,
                              'Процент оплаты',
                              '${item['pay_ratio']}%',
                              icon: Icons.pie_chart_rounded,
                            ),
                            if (item['never_paid'] == true)
                              _detailRow(
                                ctx,
                                'Давность неоплаты',
                                'Никогда не платил',
                                icon: Icons.warning_amber_rounded,
                                valueColor: red,
                              )
                            else if (((item['unpaid_streak'] as num?)
                                        ?.toInt() ??
                                    0) >
                                0)
                              _detailRow(
                                ctx,
                                'Без оплаты подряд',
                                '${item['unpaid_streak']} мес.',
                                icon: Icons.hourglass_bottom_rounded,
                                valueColor: orange,
                              ),
                            if (item['last_paid_period'] != null)
                              _detailRow(
                                ctx,
                                'Последняя оплата',
                                '${item['last_paid_period']}',
                                icon: Icons.event_available_rounded,
                              ),
                            _detailRow(
                              ctx,
                              'Всего начислено',
                              formatRub((item['total_charged'] as num?) ?? 0),
                              icon: Icons.receipt_long_rounded,
                            ),
                            _detailRow(
                              ctx,
                              'Всего оплачено',
                              formatRub((item['total_paid'] as num?) ?? 0),
                              icon: Icons.payments_rounded,
                            ),
                          ]),
                        ),
                        const SizedBox(height: 16),
                        if (promises.isNotEmpty) ...[
                          const IosSectionHeader('Обещания оплаты'),
                          ...promises.map((p) {
                            String dateStr = p['promised_date'] ?? '-';
                            final parsed = DateTime.tryParse(dateStr);
                            if (parsed != null) {
                              dateStr =
                                  '${parsed.day.toString().padLeft(2, '0')}.${parsed.month.toString().padLeft(2, '0')}.${parsed.year}';
                            }
                            final statusColor = p['status'] == 'fulfilled'
                                ? green
                                : p['status'] == 'broken'
                                    ? red
                                    : orange;
                            final statusIcon = p['status'] == 'fulfilled'
                                ? Icons.check_circle_rounded
                                : p['status'] == 'broken'
                                    ? Icons.cancel_rounded
                                    : Icons.schedule_rounded;

                            return IosGlassCard(
                              tintColor: statusColor,
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
                              child: Row(children: [
                                Icon(statusIcon, color: statusColor, size: 22),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'До $dateStr${p['promised_amount'] != null ? ' — ${p['promised_amount']} ₽' : ''}',
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: cs.onSurface,
                                        ),
                                      ),
                                      if (p['note'] != null)
                                        Text(
                                          p['note'],
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: cs.onSurface.withAlpha(140),
                                          ),
                                          maxLines: 2,
                                        ),
                                    ],
                                  ),
                                ),
                                PopupMenuButton<String>(
                                  icon: Icon(Icons.more_horiz_rounded,
                                      size: 20,
                                      color: cs.onSurface.withAlpha(150)),
                                  onSelected: (v) {
                                    if (v == 'edit') {
                                      Navigator.pop(ctx);
                                      _addPromise(accountId!,
                                          existingPromise: p);
                                    } else {
                                      _updatePromise(p, v, ctx);
                                    }
                                  },
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                        value: 'edit',
                                        child: Text('Редактировать')),
                                    PopupMenuItem(
                                        value: 'fulfilled',
                                        child: Text('Выполнено')),
                                    PopupMenuItem(
                                        value: 'broken',
                                        child: Text('Не выполнено')),
                                    PopupMenuItem(
                                        value: 'delete',
                                        child: Text('Удалить')),
                                  ],
                                ),
                              ]),
                            );
                          }),
                          const SizedBox(height: 10),
                        ],
                        if (canReadLegal && accountId != null) ...[
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.tonalIcon(
                              icon: const Icon(Icons.gavel_rounded, size: 18),
                              label: const Text('Судебно-претензионная работа'),
                              onPressed: () {
                                Navigator.pop(ctx);
                                _openLegalCaseSheet(item);
                              },
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
                        Row(children: [
                          Expanded(
                            child: FilledButton.icon(
                              icon: const Icon(Icons.handshake_rounded,
                                  size: 18),
                              label: const Text('Обещание'),
                              onPressed: () {
                                Navigator.pop(ctx);
                                _addPromise(accountId!);
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.receipt_long_rounded,
                                  size: 18),
                              label: const Text('Документы'),
                              onPressed: () {
                                Navigator.pop(ctx);
                                if (accountId != null) {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => PaymentDocumentsScreen(
                                        accountId: accountId,
                                        accountNumber: item['account_number'],
                                        fio: item['fio'],
                                      ),
                                    ),
                                  );
                                }
                              },
                            ),
                          ),
                        ]),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _detailRow(BuildContext ctx, String label, String value,
      {IconData? icon, Color? valueColor}) {
    final cs = Theme.of(ctx).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        if (icon != null) ...[
          Icon(icon, size: 16, color: cs.onSurface.withAlpha(130)),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Text(
            label,
            style: TextStyle(fontSize: 13.5, color: cs.onSurface.withAlpha(155)),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: valueColor ?? cs.onSurface,
          ),
        ),
      ]),
    );
  }

  Future<void> _addPromise(int accountId,
      {Map<String, dynamic>? existingPromise}) async {
    final amountCtrl = TextEditingController(
        text: existingPromise?['promised_amount']?.toString() ?? '');
    final noteCtrl = TextEditingController(text: existingPromise?['note'] ?? '');
    DateTime selectedDate = DateTime.now();

    if (existingPromise?['promised_date'] != null) {
      final parsed =
          DateTime.tryParse(existingPromise!['promised_date'].toString());
      if (parsed != null) selectedDate = parsed;
    }

    final result = await showModalBottomSheet<Map<String, dynamic>?>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setDialogState) {
          final accent = AppTheme.accent(ctx);
          final cs = Theme.of(ctx).colorScheme;
          return Container(
            padding: EdgeInsets.only(
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 20),
            decoration: BoxDecoration(
              color: Theme.of(ctx).scaffoldBackgroundColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppTheme.sheetCornerRadius),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                IosSheetHeader(
                  title: existingPromise != null
                      ? 'Редактировать обещание'
                      : 'Обещание оплаты',
                  icon: Icons.handshake_rounded,
                  iconColor: accent,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IosGlassCard(
                        onTap: () async {
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: selectedDate,
                            firstDate:
                                DateTime.now().subtract(const Duration(days: 30)),
                            lastDate:
                                DateTime.now().add(const Duration(days: 365)),
                          );
                          if (picked != null) {
                            setDialogState(() => selectedDate = picked);
                          }
                        },
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 12),
                        child: Row(children: [
                          IosSquircleIcon(
                            icon: Icons.calendar_today_rounded,
                            color: accent,
                            size: 32,
                          ),
                          const SizedBox(width: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Дата оплаты',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: cs.onSurface.withAlpha(135),
                                ),
                              ),
                              Text(
                                '${selectedDate.day.toString().padLeft(2, '0')}.${selectedDate.month.toString().padLeft(2, '0')}.${selectedDate.year}',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                            ],
                          ),
                          const Spacer(),
                          Icon(Icons.edit_calendar_rounded,
                              size: 19, color: cs.onSurface.withAlpha(120)),
                        ]),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: amountCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Сумма (необязательно)',
                          suffixText: '₽',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: noteCtrl,
                        maxLines: 2,
                        decoration: const InputDecoration(
                          labelText: 'Комментарий',
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('Отмена'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: FilledButton.icon(
                            onPressed: () => Navigator.pop(ctx, {
                              'date': selectedDate,
                              'amount': amountCtrl.text,
                              'note': noteCtrl.text,
                            }),
                            icon: const Icon(Icons.save_rounded, size: 18),
                            label: const Text('Сохранить'),
                          ),
                        ),
                      ]),
                    ],
                  ),
                ),
              ],
            ),
          );
        });
      },
    );

    if (result == null || !mounted) return;

    try {
      final date = result['date'] as DateTime;
      final isoDate =
          '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

      final dio = ref.read(dioProvider);

      if (existingPromise != null) {
        await dio.put('/activity-monitor/promises/${existingPromise['id']}',
            options: offlineWriteOptions(
              ifUnmodifiedSince: serverVersionOf(existingPromise),
            ),
            data: {
              'promised_date': isoDate,
              if (result['amount'].toString().isNotEmpty)
                'promised_amount': double.tryParse(result['amount']),
              if (result['note'].toString().isNotEmpty) 'note': result['note'],
            });
      } else {
        await dio.post('/activity-monitor/promises', data: {
          'account_id': accountId,
          'promised_date': isoDate,
          if (result['amount'].toString().isNotEmpty)
            'promised_amount': double.tryParse(result['amount']),
          if (result['note'].toString().isNotEmpty) 'note': result['note'],
        });
      }

      try {
        final accResp = await dio
            .get('/accounts', queryParameters: {'skip': 0, 'limit': 5000});
        if (accResp.statusCode == 200) {
          final accounts = accResp.data is List ? accResp.data : [];
          for (final acc in accounts) {
            if (acc['id'] == accountId && acc['resident'] != null) {
              final residentId = acc['resident']['id'];
              await dio.put('/residents/$residentId', data: {
                'promise_to_pay': true,
                'promise_date': isoDate,
              });
              break;
            }
          }
        }
      } catch (_) {}

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(existingPromise != null
              ? 'Обещание обновлено'
              : 'Обещание добавлено'),
          backgroundColor: AppTheme.green(context),
        ));
      }
      if (mounted) _loadData();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ErrorMessageMapper.map(e)),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Future<void> _updatePromise(
      Map<String, dynamic> promise, String action, BuildContext ctx) async {
    try {
      final promiseId = promise['id'];
      final dio = ref.read(dioProvider);
      if (action == 'delete') {
        await dio.delete('/activity-monitor/promises/$promiseId');
      } else {
        await dio.put('/activity-monitor/promises/$promiseId',
            options: offlineWriteOptions(ifUnmodifiedSince: serverVersionOf(promise)),
            data: {'status': action});
      }
      if (ctx.mounted) Navigator.pop(ctx);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('Обновлено'),
          backgroundColor: AppTheme.green(context),
        ));
      }
      if (mounted) _loadData();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ErrorMessageMapper.map(e)),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }
}
