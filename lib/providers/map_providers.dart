import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../models/boiler_house_models.dart';
import '../models/heating_network_models.dart';
import '../models/location_models.dart';
import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../repositories/sync_repository.dart';
import '../services/boiler_house_service.dart';
import '../services/heating_network_service.dart';
import '../services/location_service.dart';
import '../services/incident_service.dart';
import '../services/permission_service.dart';
import '../utils/address_search_helper.dart';
import '../utils/app_logger.dart';
import '../utils/ui_update_coalescer.dart';
import 'connectivity_provider.dart';

part 'map_providers.g.dart';

class MapDataState {
  final List<BoilerHouseResponse> boilerHouses;
  final List<SavedLocationResponse> locations;
  final List<IncidentResponse> incidents;
  /// Boiler house IDs that have at least one active (non-resolved/closed) incident.
  final Set<int> boilerHouseIdsWithIncidents;
  /// Location IDs that are affected by at least one active incident.
  final Set<int> locationIdsWithIncidents;
  /// Цветовой статус котельной: "normal" / "partial" / "full"
  /// Приоритет: full > partial > normal
  final Map<int, String> boilerHouseColorStatuses;
  /// Цветовой статус каждого дома: "normal" / "partial" / "full"
  /// Идентично iOS HouseAnnotation — по инцидентам, которые затрагивают конкретный дом
  final Map<int, String> locationColorStatuses;
  /// Узлы графа тепловой сети (ТК, стыки, тройники, источники, вводы в дома).
  final List<NetworkNodeModel> networkNodes;
  /// Разнородные участки теплотрасс (рёбра графа).
  final List<PipeSegmentModel> pipeSegments;
  /// ID домов (`SavedLocation.id`), к которым подведён реальный граф `PipeSegment`.
  /// Для этих домов старые схематические прямые лучи скрываются автоматически.
  final Set<int> connectedLocationIds;
  /// ID участков теплотрасс, на которых есть активный не-запланированный инцидент.
  final Set<int> emergencySegmentIds;
  /// Цветовой статус аварийного участка (`full` красный / `partial` красно-оранжевый).
  final Map<int, String> emergencySegmentColorStatuses;
  /// ID узлов (ТК), на которых есть активный не-запланированный инцидент.
  final Set<int> emergencyNodeIds;
  final bool isLoading;
  final String? error;

  MapDataState({
    this.boilerHouses = const [],
    this.locations = const [],
    this.incidents = const [],
    this.boilerHouseIdsWithIncidents = const {},
    this.locationIdsWithIncidents = const {},
    this.boilerHouseColorStatuses = const {},
    this.locationColorStatuses = const {},
    this.networkNodes = const [],
    this.pipeSegments = const [],
    this.connectedLocationIds = const {},
    this.emergencySegmentIds = const {},
    this.emergencySegmentColorStatuses = const {},
    this.emergencyNodeIds = const {},
    this.isLoading = false,
    this.error,
  });

  MapDataState copyWith({
    List<BoilerHouseResponse>? boilerHouses,
    List<SavedLocationResponse>? locations,
    List<IncidentResponse>? incidents,
    Set<int>? boilerHouseIdsWithIncidents,
    Set<int>? locationIdsWithIncidents,
    Map<int, String>? boilerHouseColorStatuses,
    Map<int, String>? locationColorStatuses,
    List<NetworkNodeModel>? networkNodes,
    List<PipeSegmentModel>? pipeSegments,
    Set<int>? connectedLocationIds,
    Set<int>? emergencySegmentIds,
    Map<int, String>? emergencySegmentColorStatuses,
    Set<int>? emergencyNodeIds,
    bool? isLoading,
    Object? error = _sentinel,
  }) {
    return MapDataState(
      boilerHouses: boilerHouses ?? this.boilerHouses,
      locations: locations ?? this.locations,
      incidents: incidents ?? this.incidents,
      boilerHouseIdsWithIncidents: boilerHouseIdsWithIncidents ?? this.boilerHouseIdsWithIncidents,
      locationIdsWithIncidents: locationIdsWithIncidents ?? this.locationIdsWithIncidents,
      boilerHouseColorStatuses: boilerHouseColorStatuses ?? this.boilerHouseColorStatuses,
      locationColorStatuses: locationColorStatuses ?? this.locationColorStatuses,
      networkNodes: networkNodes ?? this.networkNodes,
      pipeSegments: pipeSegments ?? this.pipeSegments,
      connectedLocationIds: connectedLocationIds ?? this.connectedLocationIds,
      emergencySegmentIds: emergencySegmentIds ?? this.emergencySegmentIds,
      emergencySegmentColorStatuses: emergencySegmentColorStatuses ?? this.emergencySegmentColorStatuses,
      emergencyNodeIds: emergencyNodeIds ?? this.emergencyNodeIds,
      isLoading: isLoading ?? this.isLoading,
      error: error == _sentinel ? this.error : (error as String?),
    );
  }

  /// Цвет пина для конкретной котельной
  String colorStatusForBoilerHouse(int bhId) {
    return boilerHouseColorStatuses[bhId] ?? 'normal';
  }

  /// Цвет пина дома — по инцидентам, затрагивающим его конкретно (iOS-паритет)
  String colorStatusForLocation(int locationId) {
    return locationColorStatuses[locationId] ?? 'normal';
  }
}


class MapFilterState {
  final String? selectedSection;
  final bool showOnlyIncidents;

  MapFilterState({
    this.selectedSection,
    this.showOnlyIncidents = false,
  });

  MapFilterState copyWith({
    Object? selectedSection = _sentinel,
    bool? showOnlyIncidents,
  }) {
    return MapFilterState(
      selectedSection: selectedSection == _sentinel ? this.selectedSection : (selectedSection as String?),
      showOnlyIncidents: showOnlyIncidents ?? this.showOnlyIncidents,
    );
  }
}

const Object _sentinel = Object();

@Riverpod(keepAlive: true)
class MapData extends _$MapData {
  bool _disposed = false;
  Timer? _retryTimer;
  // КРИТИЧНО: НЕ `final`! В Riverpod 3 при rebuild/invalidate (напр. смена организации)
  // `ref.onDispose` вызывается на том же экземпляре `MapData`, после чего снова
  // запускается `build()`. Финальный `UIUpdateCoalescer` после `dispose()` навсегда
  // отбрасывал бы все обновления → вечный спиннер `isLoading: true` на карте!
  UIUpdateCoalescer? _uiCoalescer;
  MapDataState Function(MapDataState)? _pendingUpdater;

  @override
  MapDataState build() {
    _disposed = false;
    _uiCoalescer?.dispose();
    final coalescer = UIUpdateCoalescer();
    _uiCoalescer = coalescer;
    _pendingUpdater = null;
    // КРИТИЧНО сбросить флаг загрузки.
    //
    // При смене организации провайдер пересоздаётся (его цепочка зависит
    // от currentOrganizationProvider → databaseProvider). Если прошлый
    // экземпляр был уничтожен В СЕРЕДИНЕ загрузки, _isFetching оставался
    // true, и _fetchInitialData() нового экземпляра сразу выходил по
    // проверке «уже загружаю». Новая БД оставалась пустой: дома и
    // котельные появлялись только после перезапуска приложения.
    _isFetching = false;
    _fetchRetryCount = 0;
    final syncRepo = ref.watch(syncRepositoryProvider);
    
    // 1. Subscribe to local DB streams for reactive updates
    final bhSub = syncRepo.watchAllBoilerHouses().listen((bhs) {
      _applyBatchUpdate((s) => s.copyWith(boilerHouses: bhs, isLoading: false));
    }, onError: (e) {
      state = state.copyWith(error: e.toString(), isLoading: false);
    });
    
    final locSub = syncRepo.watchAllLocations().listen((locs) {
      // Дома, снятые с баланса, не показываем на главном экране и карте —
      // они перенесены в отдельный раздел «Снятые с баланса».
      final activeLocs = locs.where((l) => l.isOffBalance != true).toList();
      _applyBatchUpdate((s) => s.copyWith(locations: activeLocs, isLoading: false));
    }, onError: (e) {
      state = state.copyWith(error: e.toString(), isLoading: false);
    });

    // 2. Subscribe to incidents stream for reactive pin coloring
    final incSub = syncRepo.watchAllIncidents().listen((incidents) {
      final activeIncidents = incidents.where((inc) =>
        inc.status != IncidentStatus.resolved &&
        inc.status != IncidentStatus.closed &&
        !inc.isScheduledLocal
      ).toList();

      // Compute which boiler houses have active incidents
      final bhIds = <int>{};
      for (final inc in activeIncidents) {
        if (inc.boilerHouseId != null) {
          bhIds.add(inc.boilerHouseId!);
        }
      }

      // Compute which locations are affected by active incidents
      final locIds = <int>{};
      for (final inc in activeIncidents) {
        if (inc.affectedHouseIds != null) {
          locIds.addAll(inc.affectedHouseIds!);
        }
      }

      // Вычисляем цветовой статус каждой котельной (приоритет: full > partial > normal)
      final colorStatuses = <int, String>{};
      for (final inc in activeIncidents) {
        final bhId = inc.boilerHouseId;
        if (bhId == null) continue;
        final incStatus = _computeIncidentColorStatus(inc);
        final current = colorStatuses[bhId] ?? 'normal';
        colorStatuses[bhId] = _maxColorStatus(current, incStatus);
      }

      // Вычисляем цвет каждого дома — идентично iOS HouseAnnotation.updateStatus():
      // цвет дома = наихудший статус инцидентов, которые его затрагивают (affectedHouseIds)
      final locColorStatuses = <int, String>{};
      for (final inc in activeIncidents) {
        final incStatus = _computeIncidentColorStatus(inc);
        if (incStatus == 'normal') continue;
        for (final locId in (inc.affectedHouseIds ?? [])) {
          final current = locColorStatuses[locId] ?? 'normal';
          locColorStatuses[locId] = _maxColorStatus(current, incStatus);
        }
      }

      final emergencySegIds = <int>{};
      final emergencySegColors = <int, String>{};
      final emergencyNdIds = <int>{};
      for (final inc in activeIncidents) {
        final incStatus = _computeIncidentColorStatus(inc);
        if (incStatus == 'normal') continue;
        if (inc.pipeSegmentId != null) {
          emergencySegIds.add(inc.pipeSegmentId!);
          final cur = emergencySegColors[inc.pipeSegmentId!] ?? 'normal';
          emergencySegColors[inc.pipeSegmentId!] = _maxColorStatus(cur, incStatus);
        }
        if (inc.networkNodeId != null) {
          emergencyNdIds.add(inc.networkNodeId!);
        }
      }

      _applyBatchUpdate((s) => s.copyWith(
        incidents: incidents,
        boilerHouseIdsWithIncidents: bhIds,
        locationIdsWithIncidents: locIds,
        boilerHouseColorStatuses: colorStatuses,
        locationColorStatuses: locColorStatuses,
        emergencySegmentIds: emergencySegIds,
        emergencySegmentColorStatuses: emergencySegColors,
        emergencyNodeIds: emergencyNdIds,
        isLoading: false,
      ));

    }, onError: (e) {
      state = state.copyWith(error: e.toString(), isLoading: false);
    });

    // 2.5. Подписка на граф тепловых сетей (с тем же 200ms UIUpdateCoalescer)
    final netNodesSub = syncRepo.watchActiveNetworkNodes().listen((nodes) {
      _applyBatchUpdate((s) => s.copyWith(
        networkNodes: nodes,
        connectedLocationIds: computeConnectedLocationIds(nodes, s.pipeSegments),
      ));
    }, onError: (_) {});

    final netSegsSub = syncRepo.watchActivePipeSegments().listen((segments) {
      _applyBatchUpdate((s) => s.copyWith(
        pipeSegments: segments,
        connectedLocationIds: computeConnectedLocationIds(s.networkNodes, segments),
      ));
    }, onError: (_) {});

    
    ref.onDispose(() {
      _disposed = true;
      // Снимаем флаг: иначе следующий экземпляр решит, что загрузка идёт.
      _isFetching = false;
      _retryTimer?.cancel();
      coalescer.dispose();
      if (identical(_uiCoalescer, coalescer)) {
        _uiCoalescer = null;
      }
      _pendingUpdater = null;
      bhSub.cancel();
      locSub.cancel();
      incSub.cancel();
      netNodesSub.cancel();
      netSegsSub.cancel();
    });

    // 3. Kick off initial fetch from the backend API to populate the local DB
    _fetchInitialData();

    return MapDataState(isLoading: true);
  }

  bool _isOfflineSafe() {
    try {
      return ref.read(isOfflineProvider);
    } catch (_) {
      return false;
    }
  }

  /// Коалесинг обновлений карты (200ms, паритет с iOS Pulse UIUpdateCoalescer):
  /// - при первом кадре (`isLoading`) или офлайн-режиме применяем немедленно
  ///   (мгновенный отклик локальных правок из SQLite/Drift);
  /// - при серии онлайн-обновлений (WS / синк) схлопываем в один перерендер.
  void _applyBatchUpdate(MapDataState Function(MapDataState) updater) {
    if (_disposed) return;
    final prev = _pendingUpdater;
    _pendingUpdater = prev == null ? updater : (s) => updater(prev(s));

    final coalescer = _uiCoalescer ??= UIUpdateCoalescer();
    final shouldFlushImmediately = state.isLoading || _isOfflineSafe();
    coalescer.schedule(() {
      if (_disposed) return;
      final fn = _pendingUpdater;
      _pendingUpdater = null;
      if (fn != null) {
        state = fn(state);
      }
    });
    if (shouldFlushImmediately) {
      coalescer.flushNow();
    }
  }

  bool _isFetching = false;
  int _fetchRetryCount = 0;
  static const _maxFetchRetries = 2;

  Future<void> _fetchInitialData() async {
    if (_isFetching) {
      logDebug('⏭️ [MapData] _fetchInitialData already in progress, skipping');
      return;
    }
    if (_disposed) return;
    if (_isOfflineSafe()) {
      logDebug('📴 [MapData] Offline — serving map straight from Drift without network fetch');
      return;
    }
    _isFetching = true;

    try {
      final syncRepo = ref.read(syncRepositoryProvider);
      await syncRepo.deduplicateSavedLocations();

      final bhService = ref.read(boilerHouseServiceProvider);
      final locService = ref.read(locationServiceProvider);
      final incService = ref.read(incidentServiceProvider);

      // Граф теплосети подгружаем параллельно и изолированно только если есть право
      // heating_network.read (либо права ещё не загружены), чтобы не слать лишний 403.
      bool canReadNetwork = true;
      try {
        final perms = ref.read(permissionStateProvider);
        if (perms.isLoaded && !perms.hasPermission(PermissionKey.heatingNetworkRead)) {
          canReadNetwork = false;
        }
      } catch (_) {}
      HeatingNetworkService? netService;
      if (canReadNetwork) {
        try {
          netService = ref.read(heatingNetworkServiceProvider);
        } catch (_) {}
      }
      if (netService != null) {
        unawaited(
          netService.fetchFullNetwork().catchError(
                (_) => (nodes: const <NetworkNodeModel>[], segments: const <PipeSegmentModel>[]),
              ),
        );
      }

      await Future.wait([
        bhService.getAllBoilerHouses(),
        locService.getAllSavedLocations(),
        incService.getAllIncidents(),
      ]);
      _fetchRetryCount = 0; // Reset on success
      logDebug('✅ [MapData] Initial data fetch complete');
    } catch (e) {
      if (_disposed) return; // Provider уничтожен (logout) — не ретраим
      logDebug('⚠️ [MapData] Initial data fetch failed: $e');
      _fetchRetryCount++;
      if (_fetchRetryCount <= _maxFetchRetries) {
        final delay = Duration(seconds: _fetchRetryCount * 5);
        logDebug('🔄 [MapData] Retry $_fetchRetryCount/$_maxFetchRetries in ${delay.inSeconds}s');
        _retryTimer?.cancel();
        _retryTimer = Timer(delay, () {
          _isFetching = false;
          if (!_disposed) _fetchInitialData();
        });
        return; // Don't reset _isFetching yet
      } else {
        logDebug('❌ [MapData] Max retries reached, giving up');
      }
    } finally {
      if (_fetchRetryCount == 0 || _fetchRetryCount > _maxFetchRetries) {
        _isFetching = false;
      }
    }
  }

  /// Вычисляет colorStatus инцидента — ИДЕНТИЧНО iOS Incident.colorStatus computed property.
  ///
  /// iOS логика (Database/Incident.swift):
  ///   supplyFullyStopped             → "full"
  ///   hotWater && heating stopped    → "full"   (ОБА ресурса)
  ///   colorStatus == "full" (сервер) → "full"   (все котлы нерабочие)
  ///   colorStatus == "partial"       → "partial" (часть котлов)
  ///   hotWater || heating stopped    → "partial" (ОДИН ресурс)
  ///   нет деталей                   → "partial" (iOS default)
  static String _computeIncidentColorStatus(IncidentResponse inc) {
    // 1. supplyFullyStopped — наивысший приоритет
    if (inc.supplyFullyStopped == true) return 'full';

    final hotWaterStopped = inc.resourceHotWaterStopped == 1;
    final heatingStopped  = inc.resourceHeatingStopped == 1;

    // 2. ОБА ресурса остановлены → full (iOS: if resourceHotWaterStopped && resourceHeatingStopped)
    if (hotWaterStopped && heatingStopped) return 'full';

    // 3. Сервер посчитал full — значит все котлы нерабочие
    if (inc.colorStatus == 'full') return 'full';

    // 4. Сервер посчитал partial — часть котлов нерабочая
    if (inc.colorStatus == 'partial') return 'partial';

    // 5. ОДИН ресурс остановлен → partial (iOS: if resourceHotWaterStopped || resourceHeatingStopped)
    if (hotWaterStopped || heatingStopped) return 'partial';

    // 6. Нет деталей — iOS возвращает "partial" по умолчанию
    return 'partial';
  }

  /// Возвращает статус с максимальным приоритетом (full > partial > normal)
  static String _maxColorStatus(String a, String b) {
    const priority = {'normal': 0, 'partial': 1, 'full': 2};
    return (priority[a] ?? 0) >= (priority[b] ?? 0) ? a : b;
  }

  /// Вычисляет ID домов (`SavedLocation.id`), подключённых к реальному графу `PipeSegment`
  /// через узел `building_entry` (или любой узел с `locationId != null`), имеющий хотя бы
  /// один активный подключённый участок.
  static Set<int> computeConnectedLocationIds(
    List<NetworkNodeModel> nodes,
    List<PipeSegmentModel> segments,
  ) {
    if (nodes.isEmpty || segments.isEmpty) return const {};
    final connectedNodeUuids = <String>{};
    final connectedNodeIds = <int>{};
    for (final seg in segments) {
      if (seg.isDeleted) continue;
      if (seg.startNodeLocalUuid.isNotEmpty) connectedNodeUuids.add(seg.startNodeLocalUuid);
      if (seg.endNodeLocalUuid.isNotEmpty) connectedNodeUuids.add(seg.endNodeLocalUuid);
      if (seg.startNodeId != null) connectedNodeIds.add(seg.startNodeId!);
      if (seg.endNodeId != null) connectedNodeIds.add(seg.endNodeId!);
    }

    final result = <int>{};
    for (final node in nodes) {
      if (node.isDeleted || node.locationId == null) continue;
      final isAttached = connectedNodeUuids.contains(node.localUuid) ||
          (node.backendId != null && connectedNodeIds.contains(node.backendId));
      if (isAttached) {
        result.add(node.locationId!);
      }
    }
    return result;
  }
}

@Riverpod(keepAlive: true)
class MapSearchQuery extends _$MapSearchQuery {
  @override
  String build() => '';

  void update(String query) => state = query;
}

@Riverpod(keepAlive: true)
class MapFilter extends _$MapFilter {
  @override
  MapFilterState build() => MapFilterState();

  void setSection(String? section) => state = state.copyWith(selectedSection: section);
  void toggleOnlyIncidents() => state = state.copyWith(showOnlyIncidents: !state.showOnlyIncidents);
}

@Riverpod(keepAlive: true)
MapDataState filteredMapData(Ref ref) {
  final dataState = ref.watch(mapDataProvider);
  final query = ref.watch(mapSearchQueryProvider).trim().toLowerCase();
  final filter = ref.watch(mapFilterProvider);

  var boilerHouses = dataState.boilerHouses.toList();
  var locations = dataState.locations.toList();

  // 1. Filter by Query
  if (query.isNotEmpty) {
    // Собираем котельные, у которых хотя бы один дом совпадает с запросом
    // (учитываем нечёткий поиск адреса, УК и кадастровый номер — паритет
    // с фильтром внутри котельной).
    final matchedBhIdsByHouse = <int>{};
    final directlyMatchedLocIds = <int>{};
    for (final loc in locations) {
      final matches = AddressSearchHelper.matchesHouse(
        query,
        name: loc.name,
        managementCompany: loc.managementCompanyName,
        cadastralNumber: loc.cadastralNumber,
      );
      if (matches) {
        directlyMatchedLocIds.add(loc.id);
        if (loc.boilerHouseId != null) {
          matchedBhIdsByHouse.add(loc.boilerHouseId!);
        }
      }
    }

    boilerHouses = boilerHouses.where((bh) {
      // Прямое совпадение по полям котельной (подстрока или нечёткий адрес)
      final directMatch = bh.address.toLowerCase().contains(query) ||
             AddressSearchHelper.fuzzyMatch(query, bh.address) ||
             (bh.siteManager?.toLowerCase().contains(query) ?? false) ||
             (bh.siteNumber?.toLowerCase().contains(query) ?? false);
      // Косвенное совпадение: найден привязанный дом
      final houseMatch = matchedBhIdsByHouse.contains(bh.id);
      return directMatch || houseMatch;
    }).toList();

    // Собрать ID всех найденных котельных, чтобы включить их дома в результат
    final matchedBhIds = boilerHouses.map((bh) => bh.id).toSet();

    locations = locations.where((loc) =>
      directlyMatchedLocIds.contains(loc.id) ||
      // Включаем дома, принадлежащие найденным котельным
      (loc.boilerHouseId != null && matchedBhIds.contains(loc.boilerHouseId))
    ).toList();
  }

  // 2. Filter by Section
  if (filter.selectedSection != null) {
    boilerHouses = boilerHouses.where((bh) => bh.siteNumber == filter.selectedSection).toList();
  }

  // 3. Filter by Incidents
  if (filter.showOnlyIncidents) {
    boilerHouses = boilerHouses.where((bh) => dataState.boilerHouseIdsWithIncidents.contains(bh.id)).toList();
    locations = locations.where((loc) => dataState.locationIdsWithIncidents.contains(loc.id)).toList();
  }

  // 4. Sort — идентично iOS applyStandardSorting:
  //    1) котельные с активными инцидентами — наверху
  //    2) среди инцидентных: самые новые инциденты первыми
  //    3) по названию (locale-aware)
  //    4) по id как tie-breaker
  final activeIncidents = dataState.incidents.where((inc) =>
    inc.status != IncidentStatus.resolved &&
    inc.status != IncidentStatus.closed &&
    !inc.isScheduledLocal
  ).toList();

  // Вычисляем дату самого свежего инцидента для каждой котельной
  final mostRecentDate = <int, DateTime>{};
  for (final inc in activeIncidents) {
    if (inc.boilerHouseId == null) continue;
    final raw = inc.startedAt ?? inc.createdAt; // плановые имеют startedAt, обычные — createdAt
    if (raw == null) continue;
    final dt = DateTime.tryParse(raw);
    if (dt == null) continue;
    final current = mostRecentDate[inc.boilerHouseId!];
    if (current == null || dt.isAfter(current)) {
      mostRecentDate[inc.boilerHouseId!] = dt;
    }
  }

  boilerHouses.sort((a, b) {
    final aHas = dataState.boilerHouseIdsWithIncidents.contains(a.id);
    final bHas = dataState.boilerHouseIdsWithIncidents.contains(b.id);

    // 1. Инцидентные котельные — наверху
    if (aHas != bHas) return aHas ? -1 : 1;

    // 2. Среди инцидентных: самый свежий инцидент первым (desc)
    if (aHas && bHas) {
      final tA = mostRecentDate[a.id] ?? DateTime(1970);
      final tB = mostRecentDate[b.id] ?? DateTime(1970);
      if (tA != tB) return tB.compareTo(tA); // desc
    }

    // 3. Локализованное сравнение по названию (кириллица)
    final cmp = a.address.toLowerCase().compareTo(b.address.toLowerCase());
    if (cmp != 0) return cmp;

    // 4. Tie-breaker по id
    return a.id.compareTo(b.id);
  });

  return dataState.copyWith(boilerHouses: boilerHouses, locations: locations);
}

@Riverpod(keepAlive: true)
List<String> mapSections(Ref ref) {
  final dataState = ref.watch(mapDataProvider);
  final sections = dataState.boilerHouses
      .map((bh) => bh.siteNumber)
      .whereType<String>()
      .toSet()
      .toList();
  sections.sort();
  return sections;
}

// flutter_map MapController is managed outside Riverpod since it has its own lifecycle

/// Реактивный поток фотографий дома из Drift (`HousePhotos`).
final housePhotosProvider =
    StreamProvider.family<List<PhotoInfo>, int>((ref, houseId) {
  return ref.watch(syncRepositoryProvider).watchHousePhotos(houseId);
});

/// Реактивный поток фотографий котельной из Drift (`BoilerPhotos`).
final boilerPhotosProvider =
    StreamProvider.family<List<PhotoInfo>, int>((ref, boilerHouseId) {
  return ref.watch(syncRepositoryProvider).watchBoilerPhotos(boilerHouseId);
});
