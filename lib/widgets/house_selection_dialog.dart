import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/location_models.dart';
import '../services/location_service.dart';
import '../services/tenant_service.dart';
import '../services/offline_cache_store.dart';
import '../utils/compact_house_address.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import 'house_kind_filter.dart';
import 'ios_ui.dart';
import 'paged_house_list.dart';

const houseMenuLimit = 150;
const billingHouseMenuLimit = 600;

/// Preserve compact menus for small organisations. Billing supports a
/// second page of assigned houses, with a fixed upper bound on the menu.
Future<List<Map<String, dynamic>>> firstHouseMenuPage(Dio dio, {bool assignedOnly = false}) async {
  final session = TenantService.sessionGeneration;
  final maxRows = assignedOnly ? billingHouseMenuLimit : houseMenuLimit;
  final result = <Map<String, dynamic>>[];
  while (result.length < maxRows) {
    final limit = (maxRows - result.length).clamp(1, 500);
    final response = await dio.get('/locations/', queryParameters: {
      'directory': true, 'off_balance': 'exclude', 'skip': result.length,
      'after_id': result.isEmpty ? 0 : result.last['id'],
      'limit': limit, if (assignedOnly) 'assigned_only': true,
    });
    if (session != TenantService.sessionGeneration) throw StateError('Session changed during house selection');
    final data = response.data;
    final rows = (data is Map ? data['items'] ?? data['locations'] : data) as List;
    result.addAll(rows.take(limit).map((r) => Map<String, dynamic>.from(r as Map)));
    if (rows.length < limit) break;
  }
  return result;
}

/// Keep the original value in the row and in screen-reader output.
Widget directoryHouseTitle(Map row, {required String query}) {
  final name = row['name']?.toString() ?? 'ID: ${row['id']}';
  return Text(
    compactHouseAddress(name, query: query).label,
    semanticsLabel: name,
    style: const TextStyle(fontSize: 14),
  );
}

/// Подпись не меняет адрес, который уходит в карточку или документ.
String? directoryHouseSubtitle(Map row, {String query = ''}) {
  final details = [
    if (row.containsKey('gis_house_kind') || row['gis_unique_number'] != null)
      houseRegistryText(row['gis_house_kind'], row['gis_unique_number']),
    if (row['address'] != null && row['address'] != row['name'])
      compactHouseAddress(row['address'].toString(), query: query).label,
  ];
  return details.isEmpty ? null : details.join('\n');
}

/// Single-house forms need just one row, even in a very large directory.
Future<Map<String, dynamic>?> pickActiveHouse(BuildContext context) async {
  final house = await showDialog<SavedLocationResponse>(
    context: context,
    builder: (_) => const HouseSelectionDialog(),
  );
  return house == null ? null : {
    'id': house.id,
    'name': house.name,
    'address': house.name,
    'accounts_count': house.accountsCount,
    'gis_house_kind': house.gisHouseKind,
    'gis_unique_number': house.gisUniqueNumber,
  };
}

Future<void> showPagedHouseFilter(
  BuildContext context, {
  required int? selectedId,
  required void Function(int?, String) onSelect,
  bool assignedOnly = false,
  int? boilerHouseId,
}) async {
  var query = '';
  HouseBuildingKind? houseKind;
  final choice = await showDialog<(int?, String)>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        title: const Text('Выбор дома', maxLines: 1, overflow: TextOverflow.ellipsis),
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        content: SizedBox(
          width: 420,
          height: 440,
          child: Column(children: [
            TextField(
              decoration: const InputDecoration(
                hintText: 'Адрес, ФИАС или УК',
                hintMaxLines: 1,
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (v) => update(() => query = v.trim()),
            ),
            HouseKindFilter(
              padding: const EdgeInsets.only(top: 6),
              value: houseKind,
              boilerHouseId: boilerHouseId,
              assignedOnly: assignedOnly,
              onChanged: (kind) => update(() => houseKind = kind),
            ),
            Expanded(
              child: CustomScrollView(
                key: ValueKey((query, houseKind)),
                slivers: [
                  if (query.isEmpty && houseKind == null)
                    SliverToBoxAdapter(
                      child: ListTile(
                        leading: const Icon(Icons.public_rounded),
                        title: const Text('Все дома'),
                        trailing: selectedId == null ? const Icon(Icons.check) : null,
                        onTap: () => Navigator.pop(ctx, (null, 'Все дома')),
                      ),
                    ),
                  PagedHouseList(
                    boilerHouseId: boilerHouseId,
                    assignedOnly: assignedOnly,
                    query: query,
                    houseKind: houseKind,
                    itemBuilder: (_, house) => ListTile(
                      title: Text(
                        compactHouseAddress(house.name, query: query).label,
                        semanticsLabel: house.name,
                      ),
                      subtitle: Text([
                        houseRegistryLabel(house),
                        if (house.fiasHouseGuid != null) house.fiasHouseGuid!,
                      ].join('\n')),
                      trailing: selectedId == house.id ? const Icon(Icons.check) : null,
                      onTap: () => Navigator.pop(ctx, (house.id, house.name)),
                    ),
                  ),
                ],
              ),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть'))],
      ),
    ),
  );
  if (context.mounted && choice != null) onSelect(choice.$1, choice.$2);
}

/// Open the directory only on demand. A nullable callback clears the
/// filter explicitly, whereas dismissing the dialog keeps the selection.
class HousePickerButton extends StatelessWidget {
  final String label;
  final ValueChanged<SavedLocationResponse>? onSelected;
  final VoidCallback? onClear;

  const HousePickerButton({
    super.key,
    required this.label,
    required this.onSelected,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: OutlinedButton.icon(
          onPressed: onSelected == null ? null : () async {
            final house = await showDialog<SavedLocationResponse>(
              context: context,
              builder: (_) => const HouseSelectionDialog(),
            );
            if (context.mounted && house != null) onSelected?.call(house);
          },
          icon: const Icon(Icons.search, size: 18),
          label: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
        ),
      ),
      if (onClear != null)
        IconButton(icon: const Icon(Icons.close), tooltip: 'Сбросить выбор дома', onPressed: onClear),
    ],
  );
}

class HouseSelectionDialog extends ConsumerStatefulWidget {
  final bool unassignedOnly;

  const HouseSelectionDialog({super.key, this.unassignedOnly = false});

  @override
  ConsumerState<HouseSelectionDialog> createState() => _HouseSelectionDialogState();
}

class _HouseSelectionDialogState extends ConsumerState<HouseSelectionDialog>
    with RealtimeScreenMixin<HouseSelectionDialog> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  List<SavedLocationResponse> _houses = [];
  bool _isLoading = false;
  bool _isMoreLoading = false;
  bool _hasMore = true;
  int _skip = 0;
  int _request = 0;
  final int _limit = 100;
  String _query = '';
  HouseBuildingKind? _houseKind;
  Timer? _debounce;
  bool _isOfflineMode = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadHouses();
    _scrollController.addListener(_onScroll);
    subscribeRealtime(
      {'saved_location'},
      onEvents: (_) {
        if (_debounce?.isActive != true) _loadHouses(isInitial: true, silent: true);
      },
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >= _scrollController.position.maxScrollExtent * 0.8) {
      if (!_isMoreLoading && _hasMore && !_isLoading) {
        _loadMore();
      }
    }
  }

  Future<void> _loadHouses({bool isInitial = true, bool silent = false}) async {
    if (!mounted) return;
    final request = ++_request;
    final targetLimit = isInitial && silent && _houses.length > _limit
        ? _houses.length.clamp(_limit, 1000)
        : _limit;
    final requestSkip = isInitial ? 0 : _skip;

    if (isInitial) {
      if (!silent) {
        setState(() {
          _isLoading = true;
          _isMoreLoading = false;
          _skip = 0;
          _hasMore = true;
          _houses = [];
          _isOfflineMode = false;
          _errorMessage = null;
        });
      }
    } else {
      setState(() => _isMoreLoading = true);
    }

    if (!isInitial && _isOfflineMode) {
      await _loadFromLocalDb(request, skip: requestSkip);
      return;
    }
    try {
      final service = ref.read(locationServiceProvider);
      final results = await service.searchHouses(
        skip: requestSkip,
        limit: targetLimit,
        q: _query,
        unassignedOnly: widget.unassignedOnly,
        houseKind: _houseKind,
      );

      if (!mounted || request != _request) return;
      setState(() {
        if (isInitial) {
          _isMoreLoading = false;
          _houses = results;
          _skip = results.length;
          _isLoading = false;
        } else {
          _houses.addAll(results);
          _skip += results.length;
          _isMoreLoading = false;
        }
        _hasMore = results.length >= targetLimit;
        _isOfflineMode = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      // OFFLINE FALLBACK: при сетевой ошибке ищем в локальной Drift БД
      if (_isNetworkError(e)) {
        await _loadFromLocalDb(request);
      } else {
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _isMoreLoading = false;
          if (isInitial && (!silent || _houses.isEmpty)) {
            _errorMessage = 'Не удалось загрузить список домов. Проверьте подключение и попробуйте снова.';
          }
        });
        if (!isInitial) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Ошибка загрузки домов: $e')),
          );
        }
      }
    }
  }

  /// Use the same SQL filters as the offline API. On a network loss
  /// restart from page one, since local and server ordering can differ.
  Future<void> _loadFromLocalDb(int request, {int skip = 0}) async {
    const limit = 150;
    try {
      final mode = ref.read(currentOrganizationFunctionProvider);
      final rows = await ref.read(offlineCacheStoreProvider).locationResponse({
        'limit': '$limit',
        'skip': '$skip',
        'q': _query,
        'gis_house_kind': ?_houseKind?.filterCode,
        'unassigned_only': '${widget.unassignedOnly}',
        'off_balance': widget.unassignedOnly && mode.hasRso ? 'all' : 'exclude',
      }) as List;
      if (!mounted || request != _request) return;
      final models = rows.cast<Map<String, dynamic>>().map(SavedLocationResponse.fromJson);
      setState(() {
        if (skip == 0) _houses = [];
        _houses.addAll(models);
        _skip = _houses.length;
        _isLoading = false;
        _isMoreLoading = false;
        _hasMore = rows.length == limit;
        _isOfflineMode = true;
        _errorMessage = null;
      });
    } catch (dbError) {
      if (!mounted || request != _request) return;
      setState(() {
        _isLoading = false;
        _isMoreLoading = false;
        _errorMessage = 'Нет подключения к серверу и не удалось прочитать локальную базу.';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Нет интернета и ошибка локальной БД: $dbError')),
      );
    }
  }

  bool _isNetworkError(Object e) {
    if (e is DioException) {
      return e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.unknown;
    }
    return false;
  }

  Future<void> _loadMore() async {
    await _loadHouses(isInitial: false);
  }

  void _onSearchChanged(String value) {
    if (_query == value.trim()) return;
    _debounce?.cancel();
    ++_request;
    setState(() {
      _query = value.trim();
      _isLoading = true;
      _isMoreLoading = false;
    });
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _loadHouses();
    });
  }

  void _changeKind(HouseBuildingKind? kind) {
    if (kind == _houseKind) return;
    _debounce?.cancel();
    _houseKind = kind;
    _loadHouses();
  }

  void _clearSearch() {
    _debounce?.cancel();
    _searchController.clear();
    _query = '';
    _loadHouses();
  }

  String? _headerSubtitle() {
    if (widget.unassignedOnly) {
      if (!_isLoading && _errorMessage == null && _houses.isNotEmpty) {
        return 'Без котельной • найдено ${_houses.length}${_hasMore ? '+' : ''}';
      }
      return 'Дома без привязки к котельной';
    }
    if (!_isLoading && _errorMessage == null && _houses.isNotEmpty) {
      return 'Найдено домов: ${_houses.length}${_hasMore ? '+' : ''}';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final compact = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom < 400;
    final shortOfflineNotice = compact ||
        MediaQuery.sizeOf(context).width < 400 * MediaQuery.textScalerOf(context).scale(13) / 13;
    final hasFilters = _query.isNotEmpty || _houseKind != null;

    return IosDialogShell(
      maxWidth: 620,
      insetPadding: EdgeInsets.symmetric(horizontal: 16, vertical: compact ? 8 : 28),
      child: Column(
        children: [
          IosSheetHeader(
            title: 'Выбрать дом',
            subtitle: compact ? null : _headerSubtitle(),
            icon: Icons.home_work_rounded,
            iconColor: accent,
            showHandle: false,
            actions: [
              if (_isOfflineMode && shortOfflineNotice)
                IconButton(
                  icon: Icon(Icons.wifi_off_rounded, color: orange),
                  tooltip: 'Офлайн. Повторить загрузку',
                  onPressed: () => _loadHouses(),
                )
              else if (_isOfflineMode)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: IosStatusPill(
                    label: 'Офлайн',
                    color: orange,
                    showDot: true,
                  ),
                ),
            ],
            onClose: () => Navigator.pop(context),
          ),
          if (_isOfflineMode && !shortOfflineNotice)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: IosGlassCard(
                tintColor: orange,
                borderRadius: 14,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                child: Row(
                  children: [
                    IosSquircleIcon(
                      icon: Icons.wifi_off_rounded,
                      color: orange,
                      size: 28,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Поиск по локальной базе (нет сети)',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: orange,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _loadHouses(),
                      style: TextButton.styleFrom(
                        foregroundColor: orange,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('Повторить'),
                    ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: IosSearchBar(
              controller: _searchController,
              hintText: 'Поиск по адресу, УК или ЛС...',
              onChanged: _onSearchChanged,
              onClear: _clearSearch,
            ),
          ),
          HouseKindFilter(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            value: _houseKind,
            unassignedOnly: widget.unassignedOnly,
            onChanged: _changeKind,
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                    ? SingleChildScrollView(child: IosEmptyState(
                        icon: Icons.cloud_off_rounded,
                        iconColor: red,
                        title: 'Ошибка загрузки',
                        subtitle: _errorMessage,
                        action: FilledButton.icon(
                          onPressed: () => _loadHouses(),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Повторить'),
                        ),
                      ))
                    : _houses.isEmpty
                        ? SingleChildScrollView(child: IosEmptyState(
                            icon: hasFilters
                                ? Icons.search_off_rounded
                                : Icons.home_work_outlined,
                            iconColor: accent,
                            title: hasFilters
                                ? 'Дома не найдены'
                                : 'Список домов пуст',
                            subtitle: hasFilters
                                ? 'Попробуйте изменить адрес или тип дома'
                                : (widget.unassignedOnly
                                    ? 'Все дома уже привязаны к котельным'
                                    : 'Нет доступных домов для выбора'),
                            action: hasFilters
                                ? OutlinedButton.icon(
                                    onPressed: () {
                                      _houseKind = null;
                                      _clearSearch();
                                    },
                                    icon: const Icon(Icons.close_rounded, size: 18),
                                    label: const Text('Сбросить поиск'),
                                  )
                                : OutlinedButton.icon(
                                    onPressed: () => _loadHouses(),
                                    icon: const Icon(Icons.refresh_rounded, size: 18),
                                    label: const Text('Повторить'),
                                  ),
                          ))
                        : ListView.builder(
                            key: ValueKey((_query, _houseKind)),
                            controller: _scrollController,
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                            itemCount: _houses.length + (_hasMore ? 1 : 0),
                            itemBuilder: (context, index) {
                              if (index == _houses.length) {
                                return const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 16),
                                  child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                                );
                              }
                              return _buildHouseCard(_houses[index]);
                            },
                          ),
          ),
        ],
      ),
    );
  }

  Widget _buildHouseCard(SavedLocationResponse house) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final stats = <String>[
      if (house.yearBuilt != null) '${house.yearBuilt} г.',
      if (house.floors != null) '${house.floors} эт.',
      if (house.rooms != null) '${house.rooms} кв.',
      if (house.totalArea != null)
        '${house.totalArea!.toStringAsFixed(house.totalArea! % 1 == 0 ? 0 : 1)} м²',
    ];
    final mcName = house.managementCompanyName?.trim();
    final hasAccounts = house.accountsCount != null;
    final hasResidents = house.residentsCount != null && house.residentsCount! > 0;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: IosGlassCard(
        onTap: () => Navigator.pop(context, house),
        borderRadius: 18,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            IosSquircleIcon(
              icon: Icons.apartment_rounded,
              color: accent,
              size: 38,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    compactHouseAddress(house.name, query: _query).label,
                    semanticsLabel: house.name,
                    style: TextStyle(
                      color: cs.onSurface,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.15,
                    ),
                  ),
                  Text(houseRegistryLabel(house),
                      style: Theme.of(context).textTheme.bodySmall),
                  if (house.fiasHouseGuid?.isNotEmpty == true)
                    Text('ФИАС ${house.fiasHouseGuid}', style: Theme.of(context).textTheme.bodySmall),
                  if (widget.unassignedOnly && house.isOffBalance == true) ...[
                    const SizedBox(height: 4),
                    Text(
                      house.offBalanceReason == noBoilerBalanceReason && house.offBalanceManual != true
                          ? 'Вернётся на баланс после привязки'
                          : 'Останется снятым с баланса после привязки',
                      style: TextStyle(fontSize: 12, color: AppTheme.orange(context)),
                    ),
                  ],
                  if (mcName != null && mcName.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Icon(
                          Icons.business_rounded,
                          size: 13,
                          color: cs.onSurface.withAlpha(125),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            mcName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: cs.onSurface.withAlpha(145),
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (stats.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      stats.join(' • '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: cs.onSurface.withAlpha(130),
                        fontSize: 12,
                      ),
                    ),
                  ],
                  if (hasAccounts || hasResidents) ...[
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (hasAccounts)
                          IosStatusPill(
                            label: '${house.accountsCount} ЛС',
                            color: accent,
                            icon: Icons.receipt_long_rounded,
                          ),
                        if (hasResidents)
                          IosStatusPill(
                            label: '${house.residentsCount} жит.',
                            color: AppTheme.systemIndigo,
                            icon: Icons.people_outline_rounded,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.chevron_right_rounded,
                color: cs.onSurface.withAlpha(120),
                size: 18,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
