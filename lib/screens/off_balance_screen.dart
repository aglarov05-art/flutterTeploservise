import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/location_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../services/base_api_service.dart';
import '../services/snapshot_pagination.dart';
import '../services/boiler_house_service.dart';
import '../services/location_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/money_format.dart';
import '../utils/offline_write.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/review_common_widgets.dart';
import 'account_details_screen.dart';
import 'cashier_detail_screen.dart';

/// Отдельный раздел «Снятые с баланса».
///
/// Содержит 3 вкладки:
/// - **Дома** — список снятых домов с причиной, долгом, кнопкой «Вернуть на баланс»
///   и ручным добавлением дома в снятые;
/// - **Лицевые счета** — все ЛС снятых домов (`GET /accounts/?off_balance=only`);
/// - **Платёжные документы** — ПД снятых домов (`GET /payment-documents/?off_balance=only`)
///   с открытием карточки кассира и приёмом оплаты старого долга.
class OffBalanceScreen extends ConsumerStatefulWidget {
  final String initialTab;

  const OffBalanceScreen({
    super.key,
    this.initialTab = 'houses',
  });

  @override
  ConsumerState<OffBalanceScreen> createState() => _OffBalanceScreenState();
}

class _OffBalanceScreenState extends ConsumerState<OffBalanceScreen>
    with RealtimeScreenMixin<OffBalanceScreen> {
  late String _activeTab;
  bool _loadingSummary = true;
  bool _detecting = false;
  int? _assigningHouseId;
  int _summaryRequest = 0;
  String? _error;

  Map<String, dynamic> _summary = {};
  List<Map<String, dynamic>> _houses = [];

  // Вкладка «Лицевые счета»
  bool _loadingAccounts = false;
  bool _accountsLoaded = false;
  String? _accountsError;
  List<Map<String, dynamic>> _accounts = [];

  // Вкладка «Платёжные документы»
  static const int _docsPageSize = 500;
  bool _loadingDocs = false;
  bool _loadingMoreDocs = false;
  bool _docsLoaded = false;
  String? _docsError;
  int _docsRequestId = 0;
  int _accountsRequestId = 0;
  List<Map<String, dynamic>> _docs = [];
  int _docsTotal = 0;
  bool _onlyDebtors = false;

  // Фильтры
  int? _selectedLocationId;
  String? _selectedLocationName;
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _activeTab = const {'houses', 'accounts', 'documents'}.contains(widget.initialTab)
        ? widget.initialTab
        : 'houses';
    _loadAll();
    subscribeRealtime(
      const {'saved_location', 'account', 'payment_document', 'cashier_operation'},
      readsFromServer: true,
      onEvents: (_) => _loadAll(silent: true),
    );
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAll({bool silent = false}) async {
    await _loadSummary(silent: silent);
    if (!mounted) return;
    if (_activeTab == 'accounts' || _accountsLoaded) {
      await _loadAccounts(silent: silent);
    }
    if (!mounted) return;
    if (_activeTab == 'documents' || _docsLoaded) {
      await _loadDocuments(silent: silent);
    }
  }

  Future<void> _loadSummary({bool silent = false}) async {
    final request = ++_summaryRequest;
    if (!silent) {
      setState(() {
        _loadingSummary = true;
        _error = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/locations/off-balance/summary');
      final data = resp.data is Map ? Map<String, dynamic>.from(resp.data as Map) : <String, dynamic>{};
      final rawHouses = (data['houses'] as List?) ?? const [];
      final parsedHouses = rawHouses
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (!mounted || request != _summaryRequest) return;
      setState(() {
        _summary = data;
        _houses = parsedHouses;
        if (_selectedLocationId != null &&
            !parsedHouses.any((h) => h['id'] == _selectedLocationId)) {
          _invalidateHouseLists();
          _selectedLocationId = null;
          _selectedLocationName = null;
        }
        _loadingSummary = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || request != _summaryRequest) return;
      setState(() {
        _loadingSummary = false;
        if (!silent || _houses.isEmpty) {
          _error = ErrorMessageMapper.map(e);
        }
      });
    }
  }

  // Общие фильтры меняют и скрытую вкладку. Старый ответ не должен
  // возвращать кассиру документы другого дома или предыдущего поиска.
  void _invalidateDocuments() {
    _searchDebounce?.cancel();
    ++_docsRequestId;
    _loadingMoreDocs = false;
    _docsLoaded = false;
    _loadingDocs = false;
    _docsError = null;
    _docs = [];
    _docsTotal = 0;
  }

  void _invalidateHouseLists() {
    _invalidateDocuments();
    ++_accountsRequestId;
    _accountsLoaded = false;
    _loadingAccounts = false;
    _accountsError = null;
    _accounts = [];
  }

  Future<void> _loadAccounts({bool silent = false}) async {
    final reqId = ++_accountsRequestId;
    if (!silent || !_accountsLoaded) {
      setState(() {
        _loadingAccounts = true;
        _accountsError = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{
        'off_balance': 'only',
        'limit': 10000,
        if (_selectedLocationId != null) 'location_id': _selectedLocationId,
      };
      final resp = await dio.get('/accounts/', queryParameters: params);
      final rawList = resp.data is List ? resp.data as List : const [];
      final parsed = rawList
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (!mounted || reqId != _accountsRequestId) return;
      setState(() {
        _accounts = parsed;
        _accountsLoaded = true;
        _accountsError = null;
        _loadingAccounts = false;
      });
    } catch (e) {
      if (!mounted || reqId != _accountsRequestId) return;
      setState(() {
        _loadingAccounts = false;
        if (!_accountsLoaded) _accountsError = ErrorMessageMapper.map(e);
      });
      if (!silent && _accountsLoaded) {
        _toast('Ошибка загрузки ЛС: ${ErrorMessageMapper.map(e)}', AppTheme.red(context));
      }
    }
  }

  Future<void> _loadDocuments({bool silent = false, bool append = false}) async {
    if (append && (_loadingMoreDocs || _loadingDocs || _docs.length >= _docsTotal)) {
      return;
    }
    _searchDebounce?.cancel();
    final reqId = ++_docsRequestId;
    final skip = append ? _docs.length : 0;
    if (append) {
      setState(() => _loadingMoreDocs = true);
    } else if (!silent || !_docsLoaded) {
      setState(() {
        _docsError = null;
        _loadingDocs = true;
        _loadingMoreDocs = false;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final q = _searchCtrl.text.trim();
      final params = <String, dynamic>{
        'off_balance': 'only',
        'latest_only': true,
        'skip': skip,
        'limit': _docsPageSize,
        if (_selectedLocationId != null) 'location_id': _selectedLocationId,
        if (_onlyDebtors) 'has_debt': true,
        if (q.isNotEmpty) 'search': q,
      };
      final resp = await dio.get('/payment-documents/', queryParameters: params);
      final body = resp.data is Map ? Map<String, dynamic>.from(resp.data as Map) : <String, dynamic>{};
      final rawItems = (body['items'] as List?) ?? const [];
      final parsed = rawItems
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (!mounted || reqId != _docsRequestId) return;
      setState(() {
        if (append) {
          final existingIds = _docs.map((e) => e['id']).toSet();
          final deduped = parsed.where((e) => !existingIds.contains(e['id'])).toList();
          _docs = [..._docs, ...deduped];
        } else {
          _docs = parsed;
        }
        _docsTotal = (body['total'] as num?)?.toInt() ?? _docs.length;
        _docsLoaded = true;
        _docsError = null;
        _loadingDocs = false;
        _loadingMoreDocs = false;
      });
    } catch (e) {
      if (!mounted || reqId != _docsRequestId) return;
      setState(() {
        _loadingDocs = false;
        _loadingMoreDocs = false;
        if (!_docsLoaded) _docsError = ErrorMessageMapper.map(e);
      });
      if (!silent && _docsLoaded) {
        _toast('Ошибка загрузки ПД: ${ErrorMessageMapper.map(e)}', AppTheme.red(context));
      }
    }
  }

  Future<void> _runAutoDetect() async {
    if (_detecting) return;
    setState(() => _detecting = true);
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.post(
        '/locations/off-balance/detect',
        data: {'dry_run': false},
      );
      final body = resp.data is Map ? Map<String, dynamic>.from(resp.data as Map) : <String, dynamic>{};
      final marked = (body['marked_off_balance'] as num?)?.toInt() ?? 0;
      final restored = (body['restored_active'] as num?)?.toInt() ?? 0;
      final totalOff = (body['total_off_balance'] as num?)?.toInt() ?? 0;
      if (!mounted) return;
      _refreshMainScreenLocationsCache();
      await _loadAll();
      if (!mounted) return;
      final msg = marked == 0 && restored == 0
          ? 'Проверка завершена: снятых домов — $totalOff (изменений нет)'
          : 'Найдено снятых: +$marked, возвращено на баланс: $restored (всего снято: $totalOff)';
      _toast(msg, AppTheme.green(context));
    } catch (e) {
      if (!mounted) return;
      _toast('Ошибка авто-проверки: ${ErrorMessageMapper.map(e)}', AppTheme.red(context));
    } finally {
      if (mounted) {
        setState(() => _detecting = false);
      }
    }
  }

  Future<void> _toggleHouseOffBalance({
    required int locationId,
    required String name,
    required bool targetOffBalance,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(targetOffBalance ? 'Снять дом с баланса?' : 'Вернуть дом на баланс?'),
        content: Text(
          targetOffBalance
              ? 'Дом «$name» и все его ЛС/платёжки будут скрыты из обычных списков, автоначислений и отчётов и перенесены в «Снятые с баланса».'
              : 'Дом «$name» снова появится в обычных платёжных документах, лицевых счетах, расчётах и отчётах.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(targetOffBalance ? 'Снять с баланса' : 'Вернуть на баланс'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await ref.read(locationServiceProvider).setOffBalance(
        locationId,
        isOffBalance: targetOffBalance,
      );
      if (!mounted) return;
      _toast(
        targetOffBalance
            ? 'Дом «$name» перенесён в снятые с баланса'
            : 'Дом «$name» возвращён на баланс',
        AppTheme.green(context),
      );
      await _loadAll();
    } catch (e) {
      if (!mounted) return;
      _toast('Ошибка: ${ErrorMessageMapper.map(e)}', AppTheme.red(context));
      if (e is DioException && e.response?.statusCode == 409) {
        await _loadAll(silent: true);
      }
    }
  }

  Future<void> _assignBoilerHouse(Map<String, dynamic> house) async {
    if (_assigningHouseId != null) return;
    if (ref.read(isOfflineProvider)) {
      _toast('Для назначения котельной нужно подключение к серверу.', AppTheme.orange(context));
      return;
    }
    final id = (house['id'] as num).toInt();
    final name = house['name'].toString().trim();
    final autoRestore = house['off_balance_reason'] == noBoilerBalanceReason &&
        house['off_balance_manual'] != true;
    setState(() => _assigningHouseId = id);
    try {
      final service = ref.read(locationServiceProvider);
      final boilers = (await ref.read(boilerHouseServiceProvider).getAllBoilerHouses())
          .where((b) => b.id > 0)
          .toList()
        ..sort((a, b) => a.address.compareTo(b.address));
      if (!mounted) return;
      if (boilers.isEmpty) {
        _toast('Нет доступных котельных для привязки.', AppTheme.orange(context));
        return;
      }
      int? selected;
      final boilerId = await showDialog<int>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: const Text('Назначить котельную'),
            scrollable: true,
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: Theme.of(ctx).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    key: const Key('balance_boiler_picker'),
                    isExpanded: true,
                    initialValue: selected,
                    decoration: const InputDecoration(
                      labelText: 'Котельная',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final b in boilers)
                        DropdownMenuItem(
                          value: b.id,
                          child: Text(
                            '${b.address} · №${b.id}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) => update(() => selected = value),
                  ),
                  const SizedBox(height: 14),
                  Text(autoRestore
                      ? 'Дом вернётся на баланс. Его лицевые счета снова войдут в расчёты и отчёты.'
                      : 'Дом останется снятым с баланса. После назначения котельной его можно вернуть на баланс отдельно.'),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
              FilledButton(
                onPressed: selected == null ? null : () => Navigator.pop(ctx, selected),
                child: Text(autoRestore ? 'Назначить и вернуть на баланс' : 'Назначить'),
              ),
            ],
          ),
        ),
      );
      if (!mounted || boilerId == null) return;
      // Не отправлять выбор из предыдущей организации при смене сессии.
      if (!identical(service, ref.read(locationServiceProvider))) return;
      final result = await service.assignBoilerHouse(
        id,
        boilerHouseId: boilerId,
        ifUnmodifiedSince: serverVersionOf(house),
      );
      if (!mounted) return;
      _toast(
        result.isOffBalance == true
            ? 'Котельная назначена. Дом «$name» остаётся снятым с баланса.'
            : 'Котельная назначена. Дом «$name» возвращён на баланс.',
        AppTheme.green(context),
      );
      await _loadAll();
    } catch (e) {
      if (!mounted) return;
      _toast('Не удалось назначить котельную. ${ErrorMessageMapper.map(e)}', AppTheme.red(context));
      if (e is DioException && e.response?.statusCode == 409) {
        await _loadAll(silent: true);
      }
    } finally {
      if (mounted) setState(() => _assigningHouseId = null);
    }
  }

  /// Обновляет локальный кэш активных домов, чтобы на главном экране и карте
  /// снятый дом исчез (или возвращённый появился) мгновенно без перезапуска.
  void _refreshMainScreenLocationsCache() {
    final locService = ref.read(locationServiceProvider);
    locService.invalidateAllLocationsCache();
    unawaited(
      locService.getAllSavedLocations(forceRefresh: true).then<void>((_) {}, onError: (_) {}),
    );
  }

  Future<void> _pickHouseToMarkOffBalance() async {
    try {
      final activeHouses = await readDirectoryRows(
        ref.read(dioProvider),
        '/locations/',
        isCurrent: () => mounted,
      );
      if (!mounted) return;
      if (activeHouses.isEmpty) {
        _toast('Нет активных домов для переноса', AppTheme.orange(context));
        return;
      }

      String filter = '';
      final picked = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setModalState) {
            final q = filter.trim().toLowerCase();
            final list = q.isEmpty
                ? activeHouses
                : activeHouses
                    .where((h) => (h['name'] ?? '').toString().toLowerCase().contains(q))
                    .toList();
            return SafeArea(
              child: SizedBox(
                height: MediaQuery.of(ctx).size.height * 0.72,
                child: Column(
                  children: [
                    IosSheetHeader(
                      title: 'Снять дом с баланса',
                      icon: Icons.domain_disabled_rounded,
                      iconColor: AppTheme.orange(ctx),
                      onClose: () => Navigator.pop(ctx),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: TextField(
                        decoration: InputDecoration(
                          hintText: 'Поиск дома по адресу…',
                          prefixIcon: const Icon(Icons.search_rounded, size: 18),
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onChanged: (v) => setModalState(() => filter = v),
                      ),
                    ),
                    Expanded(
                      child: ListView.separated(
                        itemCount: list.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final h = list[i];
                          final name = (h['name'] ?? '').toString().replaceAll('\r', '').trim();
                          final accs = (h['accounts_count'] as num?)?.toInt() ?? 0;
                          return ListTile(
                            leading: IosSquircleIcon(
                              icon: Icons.apartment_rounded,
                              color: AppTheme.accent(ctx),
                              size: 32,
                            ),
                            title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text('Лицевых счетов: $accs'),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => Navigator.pop(ctx, h),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
      if (picked != null && mounted) {
        await _toggleHouseOffBalance(
          locationId: (picked['id'] as num).toInt(),
          name: (picked['name'] ?? '').toString().replaceAll('\r', '').trim(),
          targetOffBalance: true,
        );
      }
    } catch (e) {
      if (!mounted) return;
      _toast('Ошибка загрузки домов: ${ErrorMessageMapper.map(e)}', AppTheme.red(context));
    }
  }

  void _selectTab(String tab) {
    setState(() => _activeTab = tab);
    if (tab == 'accounts' && !_accountsLoaded && !_loadingAccounts) {
      _loadAccounts();
    } else if (tab == 'documents' && !_docsLoaded && !_loadingDocs) {
      _loadDocuments();
    }
  }

  void _openHouseInTab(Map<String, dynamic> house, String tab) {
    setState(() {
      _invalidateHouseLists();
      _selectedLocationId = (house['id'] as num?)?.toInt();
      _selectedLocationName = (house['name'] ?? '').toString().replaceAll('\r', '').trim();
      _activeTab = tab;
    });
    if (tab == 'accounts') {
      _loadAccounts();
    } else if (tab == 'documents') {
      _loadDocuments();
    }
  }

  void _clearHouseFilter() {
    setState(() {
      _invalidateHouseLists();
      _selectedLocationId = null;
      _selectedLocationName = null;
    });
    if (_activeTab == 'accounts') {
      _loadAccounts();
    } else if (_activeTab == 'documents') {
      _loadDocuments();
    }
  }

  void _onSearchChanged(String _) {
    setState(() {
      _invalidateDocuments();
      _loadingDocs = _activeTab == 'documents';
    });
    if (_activeTab == 'documents') {
      _searchDebounce = Timer(const Duration(milliseconds: 300), () {
        if (mounted) _loadDocuments();
      });
    }
  }

  void _toast(String msg, Color bg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: bg),
    );
  }

  String _reasonLabel(String? reason, bool manual) {
    final trimmed = reason?.trim() ?? '';
    if (trimmed == noBoilerBalanceReason) return 'Нет привязки к котельной';
    if (trimmed == 'auto_name') return 'Авто: по названию';
    if (trimmed == 'auto_zero_charges') return 'Авто: 0 ₽ начислений';
    if (trimmed.isNotEmpty && trimmed != 'manual') {
      return manual ? 'Вручную: $trimmed' : trimmed;
    }
    if (manual || trimmed == 'manual') return 'Вручную';
    return 'Снят с баланса';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final perms = ref.watch(permissionStateProvider);
    final canManage = perms.hasPermission(PermissionKey.savedLocationUpdate);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    final canAssign = canManage && perms.hasPermission(PermissionKey.boilerHouseRead);

    final housesCount = (_summary['houses_count'] as num?)?.toInt() ?? _houses.length;
    final accountsCount = (_summary['accounts_count'] as num?)?.toInt() ?? _accounts.length;
    final docsCount = _docsLoaded
        ? _docsTotal
        : ((_summary['docs_count'] as num?)?.toInt() ?? 0);
    final grossDebt = (_summary['gross_debt'] as num?)?.toDouble() ?? 0.0;
    final totalOverpay = (_summary['total_overpayment'] as num?)?.toDouble() ?? 0.0;

    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 700;
    final tiles = [
      _kpiTile(context, 'Домов', '$housesCount', Colors.blueGrey, Icons.domain_disabled_rounded),
      _kpiTile(context, 'Лицевых счетов', '$accountsCount', accent, Icons.people_outline_rounded),
      _kpiTile(context, 'Остаток долга', formatRub(grossDebt, trimZeroCents: true), red,
          Icons.account_balance_wallet_outlined),
      _kpiTile(context, 'Переплата', formatRub(totalOverpay, trimZeroCents: true), green,
          Icons.savings_outlined),
    ];
    final tabs = [
      ReviewFilterTab(
        keyValue: 'houses', label: 'Дома', count: housesCount, color: Colors.blueGrey,
        widgetKey: const Key('off_balance_tab_houses'),
      ),
      ReviewFilterTab(
        keyValue: 'accounts', label: 'Лицевые счета',
        count: accountsCount, color: accent,
        widgetKey: const Key('off_balance_tab_accounts'),
      ),
      ReviewFilterTab(
        keyValue: 'documents', label: 'Платёжные документы',
        count: docsCount, color: orange,
        widgetKey: const Key('off_balance_tab_documents'),
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        titleSpacing: width < 420 ? 4 : null,
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          child: Text('Снятые с баланса'),
        ),
        actions: [
          if (canManage) ...[
            IosCircleIconButton(
              key: const Key('off_balance_add_manual_btn'),
              icon: Icons.add_home_outlined,
              tooltip: 'Снять дом с баланса вручную',
              size: 34,
              iconSize: 18,
              onPressed: _pickHouseToMarkOffBalance,
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              key: const Key('off_balance_detect_btn'),
              icon: _detecting ? Icons.hourglass_top_rounded : Icons.auto_fix_high_rounded,
              iconColor: orange,
              tooltip: 'Вычислить снятые с баланса дома автоматически',
              size: 34,
              iconSize: 18,
              onPressed: _detecting ? null : _runAutoDetect,
            ),
            const SizedBox(width: 6),
          ],
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            size: 34,
            iconSize: 18,
            onPressed: _loadAll,
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: _loadingSummary && _houses.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(builder: (context, constraints) {
              final controls = Column(
                children: [
                  // Сводку нельзя заменять нулевыми итогами при неполном снимке.
                  if (_error == null || _houses.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                      child: LayoutBuilder(builder: (context, box) {
                        final columns = compact ? 2 : 4;
                        final w = (box.maxWidth - 8 * (columns - 1)) / columns;
                        return Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [for (final tile in tiles) SizedBox(width: w, child: tile)],
                        );
                      }),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    child: ReviewFilterPillBar(
                      activeKey: _activeTab,
                      tabs: tabs,
                      onSelected: _selectTab,
                      wrap: compact,
                    ),
                  ),
                  // ── Поиск и фильтр по выбранному дому ──
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _searchCtrl,
                            style: const TextStyle(fontSize: 13.5),
                            decoration: InputDecoration(
                              hintText: _activeTab == 'houses'
                                  ? 'Адрес дома'
                                  : 'ФИО, ЛС, адрес',
                              prefixIcon: const Icon(Icons.search_rounded, size: 18),
                              suffixIcon: _searchCtrl.text.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.clear_rounded, size: 17),
                                      onPressed: () {
                                        _searchCtrl.clear();
                                        _onSearchChanged('');
                                      },
                                    )
                                  : null,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onChanged: _onSearchChanged,
                          ),
                        ),
                        if (_activeTab == 'documents') ...[
                          const SizedBox(width: 8),
                          FilterChip(
                            label: const Text('С долгом', style: TextStyle(fontSize: 12)),
                            selected: _onlyDebtors,
                            visualDensity: VisualDensity.compact,
                            onSelected: (v) {
                              setState(() {
                                _invalidateDocuments();
                                _onlyDebtors = v;
                              });
                              _loadDocuments();
                            },
                          ),
                        ],
                      ],
                    ),
                  ),

                  if (_selectedLocationId != null && _activeTab != 'houses')
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: InputChip(
                          avatar: Icon(Icons.apartment_rounded, size: 16, color: accent),
                          label: Text(
                            _selectedLocationName ?? 'Дом #$_selectedLocationId',
                            overflow: TextOverflow.ellipsis,
                          ),
                          onDeleted: _clearHouseFilter,
                        ),
                      ),
                    ),
                ],
              );
              final content = _error != null && _houses.isEmpty &&
                      !(_activeTab == 'accounts' && _accountsLoaded) &&
                      !(_activeTab == 'documents' && _docsLoaded)
                  ? IosEmptyState(
                      icon: Icons.cloud_off_rounded,
                      iconColor: orange,
                      title: 'Сводка пока недоступна',
                      subtitle: _error!,
                      action: FilledButton.tonal(
                        onPressed: _loadAll,
                        child: const Text('Повторить'),
                      ),
                    )
                  : switch (_activeTab) {
                'accounts' => _buildAccountsTab(cs, accent),
                'documents' => _buildDocumentsTab(cs, red, green, orange),
                _ => _buildHousesTab(cs, accent, red, orange, canManage, hasRso, canAssign),
              };
              final body = content is IosEmptyState
                  ? SingleChildScrollView(primary: true, child: content)
                  : content;
              if (compact || constraints.maxHeight < 450) {
                return NestedScrollView(
                  headerSliverBuilder: (_, _) => [SliverToBoxAdapter(child: controls)],
                  body: body,
                );
              }
              return Column(children: [controls, Expanded(child: body)]);
            }),
    );
  }

  Widget _kpiTile(
    BuildContext context,
    String title,
    String value,
    Color color,
    IconData icon,
  ) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withAlpha(90),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: AppTheme.glassBorder(context)),
      ),
      child: Row(
        children: [
          if (MediaQuery.sizeOf(context).width >= 920) ...[
            IosSquircleIcon(icon: icon, color: color, size: 28),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(title, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    value,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHousesTab(
    ColorScheme cs,
    Color accent,
    Color red,
    Color orange,
    bool canManage,
    bool hasRso,
    bool canAssign,
  ) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _houses
        : _houses
            .where((h) => (h['name'] ?? '').toString().toLowerCase().contains(q))
            .toList();

    if (filtered.isEmpty) {
      return IosEmptyState(
        icon: Icons.domain_disabled_rounded,
        title: _houses.isEmpty ? 'Нет снятых с баланса домов' : 'Ничего не найдено',
        subtitle: _houses.isEmpty
            ? 'Нажмите кнопку авто-проверки вверху, чтобы программа вычислила дома без начислений, либо добавьте дом вручную.'
            : 'Измените поисковый запрос.',
        action: _houses.isEmpty && canManage
            ? FilledButton.tonal(
                onPressed: _runAutoDetect,
                child: const Text('Вычислить автоматически'),
              )
            : null,
      );
    }

    return ListView.separated(
      primary: true,
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
      itemCount: filtered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) {
        final h = filtered[i];
        final locId = (h['id'] as num).toInt();
        final name = (h['name'] ?? '').toString().replaceAll('\r', '').trim();
        final accs = (h['accounts_count'] as num?)?.toInt() ?? 0;
        final debtors = (h['debtors_count'] as num?)?.toInt() ?? 0;
        final grossDebt = (h['gross_debt'] as num?)?.toDouble() ?? 0.0;
        final reason = h['off_balance_reason']?.toString();
        final manual = h['off_balance_manual'] == true;
        final canLink = hasRso && canAssign &&
            (h.containsKey('boiler_house_id') || reason == noBoilerBalanceReason) &&
            ((h['boiler_house_id'] as num?)?.toInt() ?? 0) == 0;
        final since = h['off_balance_since']?.toString();
        final lastChg = h['last_charged_period']?.toString();

        final stackDebt = MediaQuery.sizeOf(ctx).width < 500;
        final debt = Column(
          crossAxisAlignment: stackDebt ? CrossAxisAlignment.start : CrossAxisAlignment.end,
          children: [
            Text(
              formatRub(grossDebt),
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: grossDebt > 0.01 ? red : cs.onSurface,
              ),
            ),
            Text(
              'долг ($debtors из $accs ЛС)',
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
            ),
          ],
        );

        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withAlpha(80),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppTheme.glassBorder(ctx)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IosSquircleIcon(
                    icon: Icons.domain_disabled_rounded,
                    color: Colors.blueGrey,
                    size: 34,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            IosStatusPill(
                              label: _reasonLabel(reason, manual),
                              color: manual ? orange : Colors.blueGrey,
                            ),
                            if (since != null && since.isNotEmpty)
                              IosStatusPill(
                                label: 'с ${formatShortPeriodRu(since)}',
                                color: accent,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (!stackDebt) ...[const SizedBox(width: 8), debt],
                ],
              ),
              if (stackDebt) ...[const SizedBox(height: 8), debt],
              if (lastChg != null && lastChg.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  'Последнее начисление в базе: ${formatPeriodRu(lastChg)}',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _openHouseInTab(h, 'accounts'),
                    icon: const Icon(Icons.people_outline_rounded, size: 16),
                    label: Text('Лицевые счета ($accs)'),
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _openHouseInTab(h, 'documents'),
                    icon: const Icon(Icons.receipt_long_outlined, size: 16),
                    label: const Text('Платёжные документы'),
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                  ),
                  if (canLink)
                    TextButton.icon(
                      key: ValueKey('balance_assign_$locId'),
                      onPressed: _assigningHouseId == null ? () => _assignBoilerHouse(h) : null,
                      icon: Icon(
                        _assigningHouseId == locId ? Icons.hourglass_top : Icons.local_fire_department_outlined,
                        size: 16,
                      ),
                      label: const Text('Назначить котельную'),
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    ),
                  if (canManage)
                    TextButton.icon(
                      onPressed: () => _toggleHouseOffBalance(
                        locationId: locId,
                        name: name,
                        targetOffBalance: false,
                      ),
                      icon: const Icon(Icons.restore_rounded, size: 16),
                      label: const Text('Вернуть на баланс'),
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildAccountsTab(ColorScheme cs, Color accent) {
    if (_accountsError != null) {
      return IosEmptyState(
        icon: Icons.cloud_off_rounded,
        title: 'Не удалось загрузить лицевые счета',
        subtitle: _accountsError!,
        action: FilledButton.tonal(onPressed: _loadAccounts, child: const Text('Повторить')),
      );
    }
    if (_loadingAccounts && _accounts.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _accounts
        : _accounts.where((a) {
            final hay = '${a['account_number'] ?? ''} ${a['fio'] ?? ''} ${a['address'] ?? ''}'
                .toLowerCase();
            return hay.contains(q);
          }).toList();

    if (filtered.isEmpty) {
      return const IosEmptyState(
        icon: Icons.people_outline_rounded,
        title: 'Лицевых счетов нет',
        subtitle: 'В снятых с баланса домах не найдено подходящих лицевых счетов.',
      );
    }

    return ListView.separated(
      primary: true,
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
      itemCount: filtered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (ctx, i) {
        final a = filtered[i];
        final accId = (a['id'] as num?)?.toInt();
        final accNum = (a['account_number'] ?? '—').toString();
        final fio = (a['fio'] ?? 'Без ФИО').toString();
        final addr = (a['address'] ?? '').toString();
        final area = (a['area'] as num?)?.toDouble();

        return ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(13),
            side: BorderSide(color: AppTheme.glassBorder(ctx)),
          ),
          tileColor: cs.surfaceContainerHighest.withAlpha(70),
          leading: IosSquircleIcon(
            icon: Icons.person_outline_rounded,
            color: accent,
            size: 32,
          ),
          title: Text(
            addr.isNotEmpty ? addr : 'Л/С $accNum',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            'Л/С $accNum · $fio${area != null ? ' · ${area.toStringAsFixed(1)} м²' : ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          trailing: const Icon(Icons.chevron_right_rounded, size: 18),
          onTap: accId == null
              ? null
              : () => Navigator.of(ctx).push(
                    MaterialPageRoute(
                      builder: (_) => AccountDetailsScreen(
                        accountId: accId,
                        accountTitle: addr.isNotEmpty ? addr : 'Л/С $accNum',
                        premisesType: a['gis_premises_type']?.toString(),
                      ),
                    ),
                  ),
        );
      },
    );
  }

  Widget _buildDocumentsTab(
    ColorScheme cs,
    Color red,
    Color green,
    Color orange,
  ) {
    if (_docsError != null) {
      return IosEmptyState(
        icon: Icons.cloud_off_rounded,
        title: 'Не удалось загрузить документы',
        subtitle: _docsError!,
        action: FilledButton.tonal(onPressed: _loadDocuments, child: const Text('Повторить')),
      );
    }
    if (_loadingDocs && _docs.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_docs.isEmpty) {
      return const IosEmptyState(
        icon: Icons.receipt_long_outlined,
        title: 'Платёжных документов нет',
        subtitle: 'В снятых с баланса домах не найдено документов по заданным фильтрам.',
      );
    }

    final hasMoreDocs = _docs.length < _docsTotal;

    return ListView.separated(
      primary: true,
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
      itemCount: _docs.length + (hasMoreDocs ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (ctx, i) {
        if (i >= _docs.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              children: [
                Text(
                  'Показано ${_docs.length} из $_docsTotal',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  key: const Key('off_balance_load_more_docs'),
                  onPressed: _loadingMoreDocs ? null : () => _loadDocuments(append: true),
                  icon: _loadingMoreDocs
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.expand_more_rounded, size: 18),
                  label: Text(_loadingMoreDocs ? 'Загрузка…' : 'Загрузить ещё'),
                ),
              ],
            ),
          );
        }
        final d = _docs[i];
        final docId = (d['id'] as num?)?.toInt();
        final addr = (d['address'] ?? '').toString();
        final fio = (d['fio'] ?? '—').toString();
        final accNum = (d['account_number'] ?? '').toString();
        final period = d['period_date']?.toString();
        final debtEnd = (d['total_debt_end'] as num?)?.toDouble() ?? 0.0;
        final paid = (d['total_paid'] as num?)?.toDouble() ?? 0.0;

        final amountColor = debtEnd >= 0.01
            ? red
            : (debtEnd <= -0.01 ? green : cs.onSurfaceVariant);

        final compact = MediaQuery.sizeOf(ctx).width < 500;
        final status = debtEnd >= 0.01 ? 'долг' : (debtEnd <= -0.01 ? 'переплата' : 'закрыт');
        final details = [
          fio,
          'Л/С $accNum',
          formatShortPeriodRu(period),
          if (paid > 0.01) 'опл. ${formatRub(paid)}',
        ].join(' · ');

        return ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(13),
            side: BorderSide(color: AppTheme.glassBorder(ctx)),
          ),
          tileColor: cs.surfaceContainerHighest.withAlpha(70),
          leading: IosSquircleIcon(
            icon: Icons.receipt_long_rounded,
            color: debtEnd >= 0.01 ? orange : Colors.blueGrey,
            size: 32,
          ),
          title: Text(
            addr.isNotEmpty ? addr : 'Л/С $accNum',
            maxLines: compact ? null : 1,
            overflow: compact ? null : TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                details,
                maxLines: compact ? null : 1,
                overflow: compact ? null : TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
              ),
              if (compact)
                Text(
                  '$status · ${formatRub(debtEnd)}',
                  style: TextStyle(color: amountColor, fontWeight: FontWeight.w700),
                ),
            ],
          ),
          trailing: compact ? null : Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                formatRub(debtEnd),
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: amountColor,
                ),
              ),
              Text(
                status,
                style: TextStyle(fontSize: 10.5, color: amountColor),
              ),
            ],
          ),
          onTap: docId == null
              ? null
              : () async {
                  await Navigator.of(ctx).push(
                    MaterialPageRoute(
                      builder: (_) => CashierDetailScreen(docId: docId),
                    ),
                  );
                  if (mounted) _loadAll(silent: true);
                },
        );
      },
    );
  }
}
