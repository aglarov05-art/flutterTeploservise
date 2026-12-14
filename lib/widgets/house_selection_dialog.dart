import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/location_models.dart';
import '../services/location_service.dart';
import '../services/tenant_service.dart';
import '../database/database.dart';
import '../utils/address_search_helper.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import 'ios_ui.dart';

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
      onEvents: (_) => _loadHouses(isInitial: true, silent: true),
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
      if (!_isMoreLoading && _hasMore && !_isOfflineMode) {
        _loadMore();
      }
    }
  }

  Future<void> _loadHouses({bool isInitial = true, bool silent = false}) async {
    if (!mounted) return;
    final request = ++_request;
    final targetLimit = isInitial
        ? (_query.isNotEmpty
            ? 500
            : (silent && _houses.length > _limit ? _houses.length.clamp(_limit, 1000) : _limit))
        : (_query.isNotEmpty ? 500 : _limit);
    final requestSkip = isInitial ? 0 : _skip;

    if (isInitial) {
      if (!silent) {
        setState(() {
          _isLoading = true;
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

    try {
      final service = ref.read(locationServiceProvider);
      final results = await service.searchHouses(
        skip: requestSkip,
        limit: targetLimit,
        q: _query,
        unassignedOnly: widget.unassignedOnly,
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

  /// Offline fallback: поиск по локальной Drift БД с AddressSearchHelper
  Future<void> _loadFromLocalDb(int request) async {
    try {
      final db = ref.read(databaseProvider);
      final mode = ref.read(currentOrganizationFunctionProvider);
      final rawLocal = await db.select(db.savedLocations).get();
      if (!mounted || request != _request) return;
      final balances = {
        for (final loc in rawLocal)
          if (!loc.isStub)
            loc.id: houseBalance(
              isRsoOnly: mode.isRsoOnly,
              boilerHouseId: loc.boilerHouseId,
              isOffBalance: loc.isOffBalance,
              manual: loc.offBalanceManual,
              reason: loc.offBalanceReason,
              since: loc.offBalanceSince,
            ),
      };
      final allLocal = rawLocal.where((loc) {
        if (loc.isStub) return false;
        if (widget.unassignedOnly) {
          return (loc.boilerHouseId ?? 0) == 0 && (mode.hasRso || !balances[loc.id]!.off);
        }
        return !balances[loc.id]!.off;
      }).toList();

      List<SavedLocationDb> filtered;
      if (_query.isNotEmpty) {
        // Нечёткий поиск через AddressSearchHelper
        filtered = allLocal.where((loc) {
          final name = loc.name ?? '';
          final mc = loc.managementCompany ?? '';

          // Fuzzy по имени ИЛИ точный по УК
          return AddressSearchHelper.fuzzyMatch(_query, name) ||
              mc.toLowerCase().contains(_query.toLowerCase());
        }).toList();

        // Сортировка по релевантности
        filtered.sort((a, b) {
          final scoreA = AddressSearchHelper.matchScore(_query, a.name ?? '');
          final scoreB = AddressSearchHelper.matchScore(_query, b.name ?? '');
          return scoreB.compareTo(scoreA);
        });
      } else {
        filtered = allLocal;
      }

      // Конвертируем все подходящие Drift-модели в API-модели без жёсткого лимита 100
      final asApiModels = filtered
          .map(
            (loc) => SavedLocationResponse(
              id: loc.backendId ?? loc.id,
              name: loc.name ?? '',
              latitude: loc.latitude ?? 0.0,
              longitude: loc.longitude ?? 0.0,
              fiasHouseGuid: loc.fiasHouseGuid,
              floors: loc.floors,
              rooms: loc.rooms,
              totalArea: loc.totalArea,
              yearBuilt: loc.yearBuilt,
              residentsCount: loc.residentsCount,
              managementCompanyId: loc.managementCompany,
              managementCompanyName: loc.managementCompanyName,
              boilerHouseId: loc.boilerHouseId,
              accountsCount: loc.accounts,
              isOffBalance: balances[loc.id]!.off,
              offBalanceReason: balances[loc.id]!.reason,
              offBalanceManual: loc.offBalanceManual,
              offBalanceSince: balances[loc.id]!.since,
              updatedAt: loc.updatedAt?.toUtc().toIso8601String(),
              createdAt: loc.updatedAt?.toIso8601String() ?? '',
            ),
          )
          .toList();

      if (!mounted || request != _request) return;
      setState(() {
        _houses = asApiModels;
        _isLoading = false;
        _isMoreLoading = false;
        _hasMore = false; // Локальные данные — пагинация не нужна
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
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () {
      if (mounted && _query != value) {
        setState(() {
          _query = value;
        });
        _loadHouses();
      }
    });
  }

  void _clearSearch() {
    _debounce?.cancel();
    if (_searchController.text.isNotEmpty) {
      _searchController.clear();
    }
    if (_query.isNotEmpty) {
      setState(() => _query = '');
      _loadHouses();
    } else {
      setState(() {});
    }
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

    return IosDialogShell(
      maxWidth: 620,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
      child: Column(
        children: [
          IosSheetHeader(
            title: 'Выбрать дом',
            subtitle: _headerSubtitle(),
            icon: Icons.home_work_rounded,
            iconColor: accent,
            showHandle: false,
            actions: [
              if (_isOfflineMode)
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
          if (_isOfflineMode)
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
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: IosSearchBar(
              controller: _searchController,
              hintText: 'Поиск по адресу, УК или ЛС...',
              onChanged: _onSearchChanged,
              onClear: _clearSearch,
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                    ? IosEmptyState(
                        icon: Icons.cloud_off_rounded,
                        iconColor: red,
                        title: 'Ошибка загрузки',
                        subtitle: _errorMessage,
                        action: FilledButton.icon(
                          onPressed: () => _loadHouses(),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Повторить'),
                        ),
                      )
                    : _houses.isEmpty
                        ? IosEmptyState(
                            icon: _query.isNotEmpty
                                ? Icons.search_off_rounded
                                : Icons.home_work_outlined,
                            iconColor: accent,
                            title: _query.isNotEmpty
                                ? 'Дома не найдены'
                                : 'Список домов пуст',
                            subtitle: _query.isNotEmpty
                                ? 'По запросу «$_query» ничего не найдено'
                                : (widget.unassignedOnly
                                    ? 'Все дома уже привязаны к котельным'
                                    : 'Нет доступных домов для выбора'),
                            action: _query.isNotEmpty
                                ? OutlinedButton.icon(
                                    onPressed: _clearSearch,
                                    icon: const Icon(Icons.close_rounded, size: 18),
                                    label: const Text('Сбросить поиск'),
                                  )
                                : OutlinedButton.icon(
                                    onPressed: () => _loadHouses(),
                                    icon: const Icon(Icons.refresh_rounded, size: 18),
                                    label: const Text('Повторить'),
                                  ),
                          )
                        : ListView.builder(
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
                    house.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: cs.onSurface,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.15,
                    ),
                  ),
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
