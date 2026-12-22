import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../database/offline_identity.dart';
import '../models/boiler_house_models.dart';
import '../models/heating_network_models.dart';
import '../models/location_models.dart';
import '../models/location_directory.dart';
import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../repositories/sync_repository.dart';
import '../services/boiler_house_service.dart';
import '../services/heating_network_service.dart';
import '../services/location_service.dart';
import '../services/incident_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../utils/directory_search.dart';
import '../utils/app_logger.dart';
import '../utils/ui_update_coalescer.dart';
import 'connectivity_provider.dart';
import 'house_directory_providers.dart';

part 'map_providers.g.dart';

class MapDataState {
  final List<BoilerHouseResponse> boilerHouses;
  final List<SavedLocationResponse> locations;
  final LocationDirectory? directory;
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
    this.directory,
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
    Object? directory = _sentinel,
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
      directory: directory == _sentinel ? this.directory : directory as LocationDirectory?,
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
  final HouseBuildingKind? houseKind;

  MapFilterState({
    this.selectedSection,
    this.houseKind,
    this.showOnlyIncidents = false,
  });

  MapFilterState copyWith({
    Object? selectedSection = _sentinel,
    Object? houseKind = _sentinel,
    bool? showOnlyIncidents,
  }) {
    return MapFilterState(
      houseKind: houseKind == _sentinel ? this.houseKind : houseKind as HouseBuildingKind?,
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
    final coalescer = UIUpdateCoalescer(window: Duration.zero);
    _uiCoalescer = coalescer;
    _pendingUpdater = null;
    // Riverpod сохраняет Notifier при смене базы. Каждая подписка и загрузка
    // принадлежат Ref конкретной сборки, даже при быстром входе A → B → A.
    final owner = ref;
    final identity = ref.watch(offlineIdentityProvider);
    _fetching = null;
    _fetchRetryCount = 0;
    final syncRepo = ref.watch(syncRepositoryProvider);
    final isRsoOnly = ref.watch(currentOrganizationFunctionProvider.select((fn) => fn.isRsoOnly));
    
    // 1. Subscribe to local DB streams for reactive updates
    final bhSub = syncRepo.watchAllBoilerHouses().listen((bhs) {
      if (!owner.mounted) return;
      _applyBatchUpdate((s) => _withRecomputedHighlights(
        s.copyWith(boilerHouses: bhs, isLoading: s.isLoading && _fetching != null && bhs.isEmpty),
      ));
    }, onError: (e) {
      if (!owner.mounted) return;
      state = state.copyWith(error: e.toString(), isLoading: false);
    });
    
    final directorySub = syncRepo.watchMapDirectory().listen((directory) {
      if (!owner.mounted) return;
      _applyBatchUpdate((s) => s.copyWith(directory: directory));
    });
    final locSub = syncRepo.watchAllLocations(forMap: true).listen((locs) {
      // До поиска и отбора по графу, чтобы ни один слой карты не включал
      // снятые дома, в том числе из кэша до миграции.
      final activeLocs = locs.where((l) => !l.isOffBalanceFor(isRsoOnly: isRsoOnly)).toList();
      if (!owner.mounted) return;
      _applyBatchUpdate((s) => _withRecomputedHighlights(
        s.copyWith(locations: activeLocs, isLoading: s.isLoading && _fetching != null && activeLocs.isEmpty),
      ));
    }, onError: (e) {
      if (!owner.mounted) return;
      state = state.copyWith(error: e.toString(), isLoading: false);
    });

    // 2. Subscribe to incidents stream for reactive pin coloring
    final incSub = syncRepo.watchAllIncidents().listen((incidents) {
      if (!owner.mounted) return;
      _applyBatchUpdate((s) => _withRecomputedHighlights(
        s.copyWith(incidents: incidents, isLoading: s.isLoading && _fetching != null),
      ));
    }, onError: (e) {
      if (!owner.mounted) return;
      state = state.copyWith(error: e.toString(), isLoading: false);
    });

    // 2.5. Подписка на граф тепловых сетей (в одном такте с домами и котельными)
    final netNodesSub = syncRepo.watchActiveNetworkNodes().listen((nodes) {
      if (!owner.mounted) return;
      _applyBatchUpdate((s) => _withRecomputedHighlights(
        s.copyWith(
          networkNodes: nodes,
          connectedLocationIds: computeConnectedLocationIds(nodes, s.pipeSegments),
        ),
      ));
    }, onError: (_) {});

    final netSegsSub = syncRepo.watchActivePipeSegments().listen((segments) {
      if (!owner.mounted) return;
      _applyBatchUpdate((s) => _withRecomputedHighlights(
        s.copyWith(
          pipeSegments: segments,
          connectedLocationIds: computeConnectedLocationIds(s.networkNodes, segments),
        ),
      ));
    }, onError: (_) {});

    
    ref.onDispose(() {
      _disposed = true;
      _fetching = null;
      _retryTimer?.cancel();
      coalescer.dispose();
      if (identical(_uiCoalescer, coalescer)) {
        _uiCoalescer = null;
      }
      _pendingUpdater = null;
      bhSub.cancel();
      directorySub.cancel();
      locSub.cancel();
      incSub.cancel();
      netNodesSub.cancel();
      netSegsSub.cancel();
    });

    // При выходе ещё смонтированная карта может перестроиться на гостевой БД.
    // Защищённые запросы разрешены только после активации новой учётной записи.
    if (identity.user != null) {
      // Register before the first await (including SQLite preparation).
      // A failed request or a sign-out must also release queued changes.
      final finish = syncRepo.beginMapLoad();
      ref.onDispose(finish);
      unawaited(_fetchInitialData().whenComplete(finish));
    }

    return MapDataState(isLoading: true);
  }

  bool _isOfflineSafe() {
    try {
      return ref.read(isOfflineProvider);
    } catch (_) {
      return false;
    }
  }

  /// Объединяем обновления карты одного такта.
  /// - при первом кадре (`isLoading`) или офлайн-режиме применяем немедленно
  ///   (мгновенный отклик локальных правок из SQLite/Drift);
  /// - при серии онлайн-обновлений (WS / синк) схлопываем в один перерендер.
  void _applyBatchUpdate(MapDataState Function(MapDataState) updater) {
    if (_disposed) return;
    final prev = _pendingUpdater;
    _pendingUpdater = prev == null ? updater : (s) => updater(prev(s));

    final coalescer = _uiCoalescer ??= UIUpdateCoalescer(window: Duration.zero);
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

  Future<void>? _fetching;
  int _fetchRetryCount = 0;
  static const _maxFetchRetries = 2;

  /// История изменений могла опередить полную загрузку новой базы.
  /// Если она всё ещё идёт, сначала дожидаемся её и повторяем только пропуски.
  Future<void> reconcileAfterSync() async {
    final owner = ref;
    await _fetching;
    if (!owner.mounted || owner.read(offlineIdentityProvider).user == null) return;
    await _fetchInitialData(missingOnly: true);
  }

  Future<void> _fetchInitialData({bool missingOnly = false}) {
    if (_disposed || _isOfflineSafe()) return Future.value();
    final owner = ref;
    return _fetching ??= _loadCollections(owner, missingOnly: missingOnly)
        .whenComplete(() {
          if (!owner.mounted) return;
          _fetching = null;
          // Пустые первые события Drift ещё не означают, что у новой
          // организации нет объектов. Снимаем индикатор и для пустого ответа.
          if (state.isLoading) state = state.copyWith(isLoading: false);
        });
  }

  Future<void> _loadCollections(Ref owner, {required bool missingOnly}) async {
    _retryTimer?.cancel();
    try {
      final repo = owner.read(syncRepositoryProvider);
      if (!missingOnly) await repo.deduplicateSavedLocations();
      if (!owner.mounted || _isOfflineSafe()) return;

      final permissions = owner.read(permissionStateProvider);
      bool needed(String scope, String permission) =>
          (!missingOnly || !repo.hasInstalledSnapshot(scope)) &&
          (!permissions.isLoaded || permissions.hasPermission(permission));
      await Future.wait<void>([
        if (needed('boiler_house', PermissionKey.boilerHouseRead))
          owner.read(boilerHouseServiceProvider).getAllBoilerHouses().then<void>((_) {}),
        if (needed('saved_location', PermissionKey.savedLocationRead))
          owner.read(locationServiceProvider).refreshMapLocations().then<void>((_) {}),
        if (needed('incident', PermissionKey.incidentRead))
          owner.read(incidentServiceProvider).getAllIncidents().then<void>((_) {}),
        if (needed('heating_network', PermissionKey.heatingNetworkRead))
          owner.read(heatingNetworkServiceProvider).fetchFullNetwork().then<void>((_) {}),
      ]);
      if (!owner.mounted) return;
      _fetchRetryCount = 0;
      if (state.error != null) state = state.copyWith(error: null);
    } catch (e) {
      if (!owner.mounted) return;
      logDebug('⚠️ [MapData] Initial data fetch failed: $e');
      state = state.copyWith(error: e.toString(), isLoading: false);
      if (++_fetchRetryCount <= _maxFetchRetries) {
        _retryTimer = Timer(Duration(seconds: _fetchRetryCount * 5), () {
          if (owner.mounted) unawaited(_fetchInitialData(missingOnly: true));
        });
      }
    }
  }

  static MapDataState _withRecomputedHighlights(MapDataState s) {
    final h = computeMapIncidentHighlights(
      incidents: s.incidents,
      boilerHouses: s.boilerHouses,
      locations: s.locations,
      pipeSegments: s.pipeSegments,
      networkNodes: s.networkNodes,
    );
    return s.copyWith(
      boilerHouseIdsWithIncidents: h.boilerHouseIdsWithIncidents,
      locationIdsWithIncidents: h.locationIdsWithIncidents,
      boilerHouseColorStatuses: h.boilerHouseColorStatuses,
      locationColorStatuses: h.locationColorStatuses,
      emergencySegmentIds: h.emergencySegmentIds,
      emergencySegmentColorStatuses: h.emergencySegmentColorStatuses,
      emergencyNodeIds: h.emergencyNodeIds,
    );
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
  Timer? _timer;

  @override
  String build() {
    ref.onDispose(() => _timer?.cancel());
    return '';
  }

  void input(String value) {
    _timer?.cancel();
    if (value.trim().isEmpty) {
      update('');
      return;
    }
    // Paged lists already debounce remote requests. Delay only a costly
    // local pass over many map objects, not a second time for small maps.
    final map = ref.read(mapDataProvider);
    if (map.locations.length + map.boilerHouses.length <= 500) {
      update(value);
      return;
    }
    _timer = Timer(const Duration(milliseconds: 180), () => update(value));
  }

  void update(String query) {
    _timer?.cancel();
    state = query;
  }
}

// Markers and the bottom sheet share these scores even during camera moves.
final mapAddressSearchProvider = Provider((ref) =>
    AddressSearchQuery(ref.watch(mapSearchQueryProvider)));

final mapHouseScoresProvider = Provider((ref) {
  final search = ref.watch(mapAddressSearchProvider);
  if (search.isEmpty) return const <int, double>{};
  final houses = ref.watch(mapDataProvider.select((data) => data.locations));
  final scores = <int, double>{};
  for (final house in houses) {
    final score = search.houseScore(house);
    if (score > 0) scores[house.id] = score;
  }
  return scores;
});

@Riverpod(keepAlive: true)
class MapFilter extends _$MapFilter {
  @override
  MapFilterState build() => MapFilterState();

  void setSection(String? section) => state = state.copyWith(selectedSection: section);
  void setHouseKind(HouseBuildingKind? kind) {
    if (kind != state.houseKind) state = state.copyWith(houseKind: kind);
  }
  void toggleOnlyIncidents() => state = state.copyWith(showOnlyIncidents: !state.showOnlyIncidents);
}

// Only complete local maps use this. Keep camera moves and address edits
// from repeating the same classification pass over the directory.
final localMapHouseKindCountsProvider =
    Provider.autoDispose.family<Map<HouseBuildingKind, int>, int?>((ref, boilerId) {
  final houses = ref.watch(mapDataProvider.select((data) => data.locations));
  final counts = <HouseBuildingKind, int>{};
  for (final house in houses) {
    if (boilerId != null &&
        (house.boilerHouseId != boilerId || house.isOffBalanceFor(isRsoOnly: true))) {
      continue;
    }
    final kind = resolveHouseBuildingKind(house);
    counts[kind] = (counts[kind] ?? 0) + 1;
  }
  return counts;
});

final matchingHouseCountsProvider = FutureProvider.autoDispose
    .family<LocationDirectory?, ({String query, HouseBuildingKind? kind})>((ref, search) async {
  final service = ref.watch(locationServiceProvider);
  watchHouseDirectoryChanges(ref);
  await Future<void>.delayed(const Duration(milliseconds: 300));
  if (!ref.mounted) return null;
  return service.directoryCounts(query: search.query, houseKind: search.kind);
});

@Riverpod(keepAlive: true)
MapDataState filteredMapData(Ref ref) {
  final dataState = ref.watch(mapDataProvider);
  final query = ref.watch(mapSearchQueryProvider).trim().toLowerCase();
  final filter = ref.watch(mapFilterProvider);
  final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;

  var boilerHouses = hasRso
      ? dataState.boilerHouses.toList()
      : <BoilerHouseResponse>[];
  var locations = dataState.locations;
  if (!hasRso && filter.houseKind != null) {
    locations = locations.where((h) => resolveHouseBuildingKind(h) == filter.houseKind).toList();
  }

  final boilerScores = <int, double>{};
  // 1. Filter by Query
  if (query.isNotEmpty) {
    // Собираем котельные, у которых хотя бы один дом совпадает с запросом
    // (учитываем нечёткий поиск адреса, УК и кадастровый номер — паритет
    // с фильтром внутри котельной).
    final matchedBhIdsByHouse = <int>{};
    if (hasRso && dataState.directory != null) {
      final counts = ref.watch(matchingHouseCountsProvider((query: query, kind: null))).asData?.value;
      if (counts != null) matchedBhIdsByHouse.addAll(counts.boilerCounts.keys);
    }
    final houseScores = ref.watch(mapHouseScoresProvider);
    if (hasRso) {
      for (final loc in locations) {
        final score = houseScores[loc.id];
        final boiler = loc.boilerHouseId;
        if (score != null && boiler != null) {
          matchedBhIdsByHouse.add(boiler);
          if (score > (boilerScores[boiler] ?? 0)) boilerScores[boiler] = score;
        }
      }
      final search = ref.watch(mapAddressSearchProvider);
      boilerHouses = boilerHouses.where((bh) {
        final direct = search.score(bh.address, extra: [bh.siteManager, bh.siteNumber]);
        if (direct > (boilerScores[bh.id] ?? 0)) boilerScores[bh.id] = direct;
        return direct > 0 || matchedBhIdsByHouse.contains(bh.id);
      }).toList();
    }

    // Собрать ID всех найденных котельных, чтобы включить их дома в результат
    final matchedBhIds = boilerHouses.map((bh) => bh.id).toSet();

    locations = locations.where((loc) =>
      houseScores.containsKey(loc.id) ||
      // Включаем дома, принадлежащие найденным котельным (только в РСО-режимах)
      (hasRso && loc.boilerHouseId != null && matchedBhIds.contains(loc.boilerHouseId))
    ).toList();
  }

  // 2. Filter by Section (только при наличии РСО)
  if (hasRso && filter.selectedSection != null) {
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
  final activeIncidents = dataState.incidents.where((inc) => inc.isActiveNow);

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

    if (query.isNotEmpty) {
      final score = (boilerScores[b.id] ?? 0).compareTo(boilerScores[a.id] ?? 0);
      if (score != 0) return score;
    }
    // 3. Локализованное сравнение по названию (кириллица)
    final cmp = a.address.toLowerCase().compareTo(b.address.toLowerCase());
    if (cmp != 0) return cmp;

    // 4. Tie-breaker по id
    return a.id.compareTo(b.id);
  });

  if (!hasRso) {
    return dataState.copyWith(
      boilerHouses: const [],
      locations: locations,
      pipeSegments: const [],
      networkNodes: const [],
      boilerHouseIdsWithIncidents: const {},
      boilerHouseColorStatuses: const {},
      emergencySegmentIds: const {},
      emergencyNodeIds: const {},
    );
  }
  return dataState.copyWith(boilerHouses: boilerHouses, locations: locations);
}

@Riverpod(keepAlive: true)
List<String> mapSections(Ref ref) {
  final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
  if (!hasRso) return const [];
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
    StreamProvider.autoDispose.family<List<PhotoInfo>, int>((ref, houseId) {
  return ref.watch(syncRepositoryProvider).watchHousePhotos(houseId);
});

/// Реактивный поток фотографий котельной из Drift (`BoilerPhotos`).
final boilerPhotosProvider =
    StreamProvider.autoDispose.family<List<PhotoInfo>, int>((ref, boilerHouseId) {
  return ref.watch(syncRepositoryProvider).watchBoilerPhotos(boilerHouseId);
});

/// Возвращает статус с максимальным приоритетом (`full > partial > normal`).
String maxIncidentColorStatus(String a, String b) {
  const priority = {'normal': 0, 'partial': 1, 'full': 2};
  return (priority[a] ?? 0) >= (priority[b] ?? 0) ? a : b;
}

/// Определяет, относится ли инцидент к теплоснабжению / котлам / теплосети
/// (в отличие от чисто УК-инцидента на доме без отключения ресурсов).
bool isThermalOrSupplyIncident(IncidentResponse inc) {
  return (inc.boilerHouseId != null && inc.boilerHouseId! > 0) ||
      inc.supplyFullyStopped == true ||
      inc.resourceHotWaterStopped == 1 ||
      inc.resourceHeatingStopped == 1 ||
      (inc.inactiveBoilerNumbers?.isNotEmpty ?? false) ||
      inc.boilerStopped ||
      inc.equipmentUnitId != null ||
      inc.pipeSegmentId != null ||
      inc.networkNodeId != null ||
      inc.isTemporaryRepair;
}

/// Инцидент относится исключительно к котельной / теплосети (нет ни одного
/// привязанного дома) — скрывается в режиме организации «Только УК».
bool isBoilerOnlyIncident(IncidentResponse inc) {
  final hasHouses = (inc.affectedHouseIds?.isNotEmpty ?? false) ||
      (inc.affectedHouseDetails?.isNotEmpty ?? false);
  return !hasHouses && isThermalOrSupplyIncident(inc);
}

/// Вычисляет цветовой статус активного инцидента (`normal` | `partial` | `full`):
/// - `full` (красный): полная остановка подачи, остановка ОБОИХ ресурсов (ГВС + отопление),
///   либо остановка ВСЕХ котлов котельной;
/// - `partial` (оранжевый): остановка части котлов, одного ресурса (ГВС или отопление),
///   либо активный инцидент БЕЗ отключения подачи/ресурсов;
/// - `normal`: закрытый, решённый или ещё не начавшийся запланированный инцидент.
String computeIncidentColorStatus(
  IncidentResponse inc, {
  int? totalBoilersCount,
}) {
  if (!inc.isActiveNow) return 'normal';
  if (inc.supplyFullyStopped == true) return 'full';

  final hotWaterStopped = inc.resourceHotWaterStopped == 1;
  final heatingStopped = inc.resourceHeatingStopped == 1;
  if (hotWaterStopped && heatingStopped) return 'full';

  final stoppedBoilers = inc.inactiveBoilerNumbers?.length ?? 0;
  final effectiveStoppedBoilers =
      stoppedBoilers > 0 ? stoppedBoilers : (inc.boilerStopped ? 1 : 0);
  if (effectiveStoppedBoilers > 0) {
    final total = totalBoilersCount ?? inc.boilerHouse?.totalBoilersCount;
    if (total != null && total > 0) {
      return effectiveStoppedBoilers >= total ? 'full' : 'partial';
    }
    return inc.colorStatus == 'full' ? 'full' : 'partial';
  }

  // Один ресурс остановлен или инцидент без отключения — строго оранжевый (`partial`).
  return 'partial';
}

/// Снимок цветовых статусов и активных маркеров карты по всем активным инцидентам.
class MapIncidentHighlights {
  final Set<int> boilerHouseIdsWithIncidents;
  final Set<int> locationIdsWithIncidents;
  final Map<int, String> boilerHouseColorStatuses;
  final Map<int, String> locationColorStatuses;
  final Set<int> emergencySegmentIds;
  final Map<int, String> emergencySegmentColorStatuses;
  final Set<int> emergencyNodeIds;

  const MapIncidentHighlights({
    required this.boilerHouseIdsWithIncidents,
    required this.locationIdsWithIncidents,
    required this.boilerHouseColorStatuses,
    required this.locationColorStatuses,
    required this.emergencySegmentIds,
    required this.emergencySegmentColorStatuses,
    required this.emergencyNodeIds,
  });
}

/// Единый расчёт подсветки котельных, домов, труб и узлов по активным инцидентам.
/// Гарантирует, что котельная красится в `full` (красный) при аварии / полной остановке
/// и в `partial` (оранжевый) при частичном отключении или инциденте без отключения —
/// как при прямом `inc.boilerHouseId`, так и когда инцидент привязан к участку/узлу
/// теплосети или к домам этой котельной с отключением ресурсов.
MapIncidentHighlights computeMapIncidentHighlights({
  required List<IncidentResponse> incidents,
  required List<BoilerHouseResponse> boilerHouses,
  required List<SavedLocationResponse> locations,
  required List<PipeSegmentModel> pipeSegments,
  required List<NetworkNodeModel> networkNodes,
}) {
  final activeIncidents = incidents.where((inc) => inc.isActiveNow);

  final totalBoilersByBhId = <int, int>{
    for (final bh in boilerHouses)
      if ((bh.totalBoilersCount ?? 0) > 0) bh.id: bh.totalBoilersCount!,
  };
  final locBoilerById = <int, int>{
    for (final loc in locations)
      if (loc.boilerHouseId != null && loc.boilerHouseId! > 0)
        loc.id: loc.boilerHouseId!,
  };
  final segBoilerById = <int, int>{
    for (final s in pipeSegments)
      if (!s.isDeleted &&
          s.backendId != null &&
          s.boilerHouseId != null &&
          s.boilerHouseId! > 0)
        s.backendId!: s.boilerHouseId!,
  };
  final nodeBoilerById = <int, int>{
    for (final n in networkNodes)
      if (!n.isDeleted &&
          n.backendId != null &&
          n.boilerHouseId != null &&
          n.boilerHouseId! > 0)
        n.backendId!: n.boilerHouseId!,
  };

  final bhIds = <int>{};
  final locIds = <int>{};
  final bhColorStatuses = <int, String>{};
  final locColorStatuses = <int, String>{};
  final emergencySegIds = <int>{};
  final emergencySegColors = <int, String>{};
  final emergencyNdIds = <int>{};

  for (final inc in activeIncidents) {
    final incHouseIds = <int>{
      ...?inc.affectedHouseIds,
      if (inc.affectedHouseDetails != null)
        for (final d in inc.affectedHouseDetails!) d.savedLocationId,
    };
    locIds.addAll(incHouseIds);

    final incBhIds = <int>{};
    if (inc.boilerHouseId != null && inc.boilerHouseId! > 0) {
      incBhIds.add(inc.boilerHouseId!);
    }
    if (inc.pipeSegmentId != null) {
      final segBh = segBoilerById[inc.pipeSegmentId!];
      if (segBh != null) incBhIds.add(segBh);
    }
    if (inc.networkNodeId != null) {
      final nodeBh = nodeBoilerById[inc.networkNodeId!];
      if (nodeBh != null) incBhIds.add(nodeBh);
    }
    if (incBhIds.isEmpty && isThermalOrSupplyIncident(inc)) {
      for (final locId in incHouseIds) {
        final locBh = locBoilerById[locId];
        if (locBh != null) incBhIds.add(locBh);
      }
    }

    for (final bhId in incBhIds) {
      final bhStatus = computeIncidentColorStatus(
        inc,
        totalBoilersCount: totalBoilersByBhId[bhId],
      );
      if (bhStatus == 'normal') continue;
      bhIds.add(bhId);
      bhColorStatuses[bhId] = maxIncidentColorStatus(
        bhColorStatuses[bhId] ?? 'normal',
        bhStatus,
      );
    }

    final primaryTotalBoilers = inc.boilerHouseId != null
        ? totalBoilersByBhId[inc.boilerHouseId!]
        : (incBhIds.length == 1 ? totalBoilersByBhId[incBhIds.first] : null);
    final incStatus = computeIncidentColorStatus(
      inc,
      totalBoilersCount: primaryTotalBoilers,
    );
    if (incStatus == 'normal') continue;

    for (final locId in incHouseIds) {
      locColorStatuses[locId] = maxIncidentColorStatus(
        locColorStatuses[locId] ?? 'normal',
        incStatus,
      );
    }
    if (inc.pipeSegmentId != null) {
      emergencySegIds.add(inc.pipeSegmentId!);
      emergencySegColors[inc.pipeSegmentId!] = maxIncidentColorStatus(
        emergencySegColors[inc.pipeSegmentId!] ?? 'normal',
        incStatus,
      );
    }
    if (inc.networkNodeId != null) {
      emergencyNdIds.add(inc.networkNodeId!);
    }
  }

  return MapIncidentHighlights(
    boilerHouseIdsWithIncidents: bhIds,
    locationIdsWithIncidents: locIds,
    boilerHouseColorStatuses: bhColorStatuses,
    locationColorStatuses: locColorStatuses,
    emergencySegmentIds: emergencySegIds,
    emergencySegmentColorStatuses: emergencySegColors,
    emergencyNodeIds: emergencyNdIds,
  );
}
