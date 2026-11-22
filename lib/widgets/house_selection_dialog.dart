import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/location_models.dart';
import '../services/location_service.dart';
import '../database/database.dart';
import '../utils/address_search_helper.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

class HouseSelectionDialog extends ConsumerStatefulWidget {
  final bool unassignedOnly;

  const HouseSelectionDialog({super.key, this.unassignedOnly = false});

  @override
  ConsumerState<HouseSelectionDialog> createState() => _HouseSelectionDialogState();
}

class _HouseSelectionDialogState extends ConsumerState<HouseSelectionDialog> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  
  List<SavedLocationResponse> _houses = [];
  bool _isLoading = false;
  bool _isMoreLoading = false;
  bool _hasMore = true;
  int _skip = 0;
  final int _limit = 100;
  String _query = '';
  Timer? _debounce;
  bool _isOfflineMode = false;

  @override
  void initState() {
    super.initState();
    _loadHouses();
    _scrollController.addListener(_onScroll);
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

  Future<void> _loadHouses({bool isInitial = true}) async {
    if (isInitial) {
      setState(() {
        _isLoading = true;
        _skip = 0;
        _hasMore = true;
        _houses = [];
        _isOfflineMode = false;
      });
    } else {
      setState(() => _isMoreLoading = true);
    }

    try {
      final service = ref.read(locationServiceProvider);
      final results = await service.searchHouses(
        skip: _skip,
        limit: _query.isNotEmpty ? 500 : _limit,
        q: _query,
        unassignedOnly: widget.unassignedOnly,
      );

      setState(() {
        if (isInitial) {
          _houses = results;
          _isLoading = false;
        } else {
          _houses.addAll(results);
          _isMoreLoading = false;
        }
        _hasMore = results.length == _limit;
        _skip += results.length;
        _isOfflineMode = false;
      });
    } catch (e) {
      // OFFLINE FALLBACK: при сетевой ошибке ищем в локальной Drift БД
      if (_isNetworkError(e)) {
        await _loadFromLocalDb();
      } else {
        setState(() {
          _isLoading = false;
          _isMoreLoading = false;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Ошибка загрузки: $e')),
          );
        }
      }
    }
  }

  /// Offline fallback: поиск по локальной Drift БД с AddressSearchHelper
  Future<void> _loadFromLocalDb() async {
    try {
      final db = ref.read(databaseProvider);
      final allLocal = await db.select(db.savedLocations).get();
      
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

      // Конвертируем Drift модели в API модели для совместимости с UI
      final asApiModels = filtered.take(100).map((loc) => SavedLocationResponse(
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
        managementCompanyName: loc.managementCompany,
        createdAt: loc.updatedAt?.toIso8601String() ?? '',
      )).toList();

      setState(() {
        _houses = asApiModels;
        _isLoading = false;
        _isMoreLoading = false;
        _hasMore = false; // Локальные данные — пагинация не нужна
        _isOfflineMode = true;
      });
    } catch (dbError) {
      setState(() {
        _isLoading = false;
        _isMoreLoading = false;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Нет интернета и ошибка локальной БД: $dbError')),
        );
      }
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
    if (_debounce?.isActive ?? false) _debounce!.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      if (_query != value) {
        setState(() {
          _query = value;
        });
        _loadHouses();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
      child: Container(
        width: 520,
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(AppTheme.sheetCornerRadius),
          border: Border.all(color: AppTheme.glassBorder(context), width: 0.8),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            IosSheetHeader(
              title: 'Выбрать дом',
              subtitle: _isOfflineMode ? 'Офлайн — поиск по локальной базе' : null,
              icon: Icons.home_work_rounded,
              iconColor: AppTheme.accent(context),
              showHandle: false,
            ),
            if (_isOfflineMode)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                color: AppTheme.orange(context).withAlpha(28),
                child: Row(
                  children: [
                    Icon(Icons.wifi_off_rounded, size: 16, color: AppTheme.orange(context)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Оффлайн — поиск по локальной базе',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppTheme.orange(context)),
                      ),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              child: IosSearchBar(
                controller: _searchController,
                hintText: 'Поиск по дому / УК / ЛС...',
                onChanged: _onSearchChanged,
                onClear: () => _onSearchChanged(''),
              ),
            ),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _houses.isEmpty
                      ? const IosEmptyState(
                          icon: Icons.home_work_outlined,
                          title: 'Дома не найдены',
                          subtitle: 'Попробуйте изменить запрос поиска',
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
      ),
    );
  }

  Widget _buildHouseCard(SavedLocationResponse house) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: IosGlassCard(
        onTap: () => Navigator.pop(context, house),
        borderRadius: 18,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            IosSquircleIcon(
              icon: Icons.apartment_rounded,
              color: AppTheme.accent(context),
              size: 36,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    house.name,
                    style: TextStyle(
                      color: cs.onSurface,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.15,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Год: ${house.yearBuilt ?? "Н/Д"} • Этажей: ${house.floors ?? "Н/Д"} • Помещений: ${house.rooms ?? "Н/Д"} • Площадь: ${house.totalArea ?? "Н/Д"}',
                    style: TextStyle(color: cs.onSurface.withAlpha(135), fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, color: cs.onSurface.withAlpha(85), size: 20),
          ],
        ),
      ),
    );
  }
}
