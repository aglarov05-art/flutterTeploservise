import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import '../services/incident_schedule_manager.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import '../providers/cached_tile_provider.dart';
import '../providers/app_update_provider.dart';
import 'incident_detail_screen.dart';
import 'boiler_digital_twin_screen.dart';
import 'incident_form_screen.dart';
import 'incident_list_screen.dart';
import 'action_log_list_screen.dart';
import 'profile_screen.dart';
import 'settings_screen.dart';
import 'incident_reports_screen.dart';
import 'reports_screen.dart';
import 'custom_report_screen.dart';
import '../providers/offline_edit_permission.dart';
import '../providers/boiler_digital_twin_provider.dart';
import '../providers/map_providers.dart';
import '../providers/network_editor_controller.dart';
import '../providers/incident_providers.dart';
import '../models/boiler_house_models.dart';
import '../models/heating_network_models.dart';
import '../models/location_models.dart';
import '../models/location_directory.dart';
import '../widgets/paged_house_list.dart';
import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../services/location_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';
import '../utils/address_search_helper.dart';
import '../utils/app_theme.dart';
import '../utils/boiler_hover_scope.dart';
import '../utils/constants.dart';
import '../utils/heating_network_geometry.dart';
import '../utils/heating_network_styles.dart';
import '../utils/incident_service_impact.dart';
import '../widgets/heating_network/network_editor_overlay.dart';
import '../widgets/heating_network/network_legend_pill.dart';
import '../widgets/heating_network/network_map_layers.dart';
import '../widgets/heating_network/network_node_sheet.dart';
import '../widgets/heating_network/pipe_segment_mini_card.dart';
import '../widgets/heating_network/pipe_segment_sheet.dart';
import '../widgets/heating_network/schematic_line_mini_card.dart';
import '../widgets/heating_network/segment_end_node_picker.dart';
import '../widgets/heating_network/temporary_repair_mini_card.dart';
import '../providers/map_tile_provider.dart';
import '../services/chat_read_service.dart';
import '../widgets/ios_ui.dart';
import '../widgets/map_trackpad_zoom_wrapper.dart';
import '../widgets/boiler_house/boiler_3d_map_layer.dart';
import '../widgets/boiler_house/boiler_house_detail_sheet.dart';
import '../widgets/boiler_house/boiler_house_mini_card.dart';
import '../widgets/boiler_house_form_dialog.dart';
import '../widgets/house_form_dialog.dart';
import '../widgets/house_detail/house_detail_sheet.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import '../services/boiler_house_service.dart';
import '../services/equipment_service.dart';
import '../services/heating_network_service.dart';
import '../providers/user_presence_provider.dart';
import '../repositories/sync_repository.dart';
import '../providers/connectivity_provider.dart';
import '../utils/offline_write.dart';
import '../widgets/sync_status_badge.dart';
import '../widgets/offline_guard.dart';
import '../widgets/map_floating_menu.dart';
import 'boiler_houses_comparison_screen.dart';
import 'digital_twin_pilot_kpi_screen.dart';

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

// TickerProviderStateMixin нужен для плавного приближения к объекту:
// MapController.move() переносит камеру мгновенно, без анимации.
class _MapScreenState extends ConsumerState<MapScreen>
    with TickerProviderStateMixin {
  final TextEditingController _searchController = TextEditingController();
  final MapController _mapController = MapController();

  /// Currently selected boiler house for filtering the bottom list
  BoilerHouseResponse? _selectedBoilerHouse;

  /// Локальный фильтр «Только с инцидентами» внутри списка домов выбранной котельной
  bool _onlyHousesWithIncidents = false;

  /// Currently tapped item for the info popup
  dynamic _tappedItem; // BoilerHouseResponse or SavedLocationResponse
  LatLng? _tappedPosition;

  final DraggableScrollableController _sheetController = DraggableScrollableController();
  ScrollController? _sheetScrollController;
  String _savedBoilerHouseSearchQuery = '';
  bool _isMenuOpen = false;

  /// Предзагрузка тайлов соседних уровней зума (throttled + cancellable)
  Timer? _preloadTimer;
  Timer? _resizeTileRecoveryTimer;
  int _tileRevision = 0;
  int _tileErrorCount = 0;
  DateTime? _lastTileErrorAt;
  bool _showTileRetryPill = false;
  StreamSubscription? _mapEventSubscription;
  int _preloadGeneration = 0;
  final Set<String> _prefetchedTileUrls = <String>{};

  /// Собственное местоположение пользователя на карте (Apple Maps blue dot)
  LatLng? _myLocation;
  double? _myLocationAccuracy;
  bool _isLocatingMe = false;

  /// Кэш активных инцидентов по дому и котельной — O(1) вместо O(N*M)
  List<IncidentResponse>? _indexedIncidentsRef;
  Map<int, List<IncidentResponse>> _activeIncidentsByHouseCache = const {};
  Map<int, List<IncidentResponse>> _activeIncidentsByBoilerCache = const {};

  /// Cached markers to avoid rebuilding the entire list on unrelated state changes
  List<Marker> _cachedMarkers = [];
  List<Polyline> _cachedPolylines = [];
  /// Tracks which boiler house is selected for marker filtering (to invalidate cache)
  int? _cachedSelectedBhId;
  /// Tracks which item is tapped (to invalidate cache for selection highlight)
  dynamic _cachedTappedItem;
  /// Tracks marker-relevant data to avoid rebuilding on unrelated state changes
  List<BoilerHouseResponse> _routeBoilers = const [];
  List<SavedLocationResponse> _routeHouses = const [];
  bool _hadRealPipes = false;

  // Перенос дома или его перепривязка не меняет число объектов и статусы.
  // При кадре телеметрии списки Drift обычно остаются теми же.
  bool _routesChanged(MapDataState data) {
    final boilers = data.boilerHouses;
    final houses = data.locations;
    if (_routeBoilers.length != boilers.length || _routeHouses.length != houses.length ||
        _hadRealPipes != data.pipeSegments.isNotEmpty) {
      return true;
    }
    if (!identical(_routeBoilers, boilers)) {
      for (var i = 0; i < boilers.length; i++) {
        final a = _routeBoilers[i], b = boilers[i];
        if (a.id != b.id || a.latitude != b.latitude || a.longitude != b.longitude) {
          return true;
        }
      }
    }
    if (!identical(_routeHouses, houses)) {
      for (var i = 0; i < houses.length; i++) {
        final a = _routeHouses[i], b = houses[i];
        if (a.id != b.id || a.boilerHouseId != b.boilerHouseId ||
            a.latitude != b.latitude || a.longitude != b.longitude) {
          return true;
        }
      }
    }
    return false;
  }

  Set<int> _cachedBhIncidentIds = {};
  Set<int> _cachedLocIncidentIds = {};
  /// Отслеживаем цветовые статусы котельных (включаем в условие needsRebuild)
  Map<int, String> _cachedBhColorStatuses = {};
  /// Отслеживаем цветовые статусы домов per-location (iOS-паритет)
  Map<int, String> _cachedLocColorStatuses = {};

  // ─── ГИС-слой тепловых сетей ───
  NetworkColorMode _networkColorMode = NetworkColorMode.supplyReturn;
  PipeContour? _networkContourFilter;
  PipeContour? _cachedContourFilter;
  bool _showTemporaryRepairs = true;
  bool _showProtectionZone = false;
  IncidentResponse? _selectedTemporaryRepairIncident;
  bool _resolvingTempRepair = false;
  String? _selectedSegmentUuid;
  String? _selectedNodeUuid;
  String? _hoveredSegmentUuid;
  int? _hoveredBoilerHouseId;
  int? _cachedHoveredBoilerHouseId;
  int? _hoveredHouseId;
  final Map<int, List<LatLng>> _autoDetectedBuildingPolygons = {};
  final Map<int, double> _autoDetectedBuildingHeightsM = {};
  final Map<int, LatLng> _buildingFootprintAttemptedCoords = {};
  bool _isFootprintAutoQueueRunning = false;
  final Map<int, List<LatLng>> _autoDetectedHousePolygons = {};
  final Map<int, double> _autoDetectedHouseHeightsM = {};
  final Map<int, LatLng> _houseFootprintAttemptedCoords = {};
  final _buildingLayerKey = GlobalKey<Boiler3DBuildingLayerState>();
  final _footprintRetry = <(bool, int)>{};
  Timer? _footprintTimer;
  bool _footprintsRescheduled = false;
  bool _isAutoDetectingDraftBuilding = false;
  double _currentMapZoom = 13.0;
  bool _initialAreaChosen = false;

  /// На первом запуске без сети исходная точка карты может оказаться
  /// в другом городе, далеко от сохранённых подложек и объектов.
  void _chooseInitialArea(MapDataState data, bool offline) {
    if (_initialAreaChosen) return;
    if (!offline) {
      _initialAreaChosen = true;
      return;
    }
    Iterable<LatLng> coordinates() sync* {
      for (final b in data.boilerHouses) {
        yield LatLng(b.latitude, b.longitude);
      }
      for (final h in data.locations) {
        yield LatLng(h.latitude, h.longitude);
      }
      for (final n in data.networkNodes) {
        yield n.latLng;
      }
    }

    final target = coordinates().where((p) =>
        p.latitude != 0 && p.longitude != 0 && p.latitude.abs() < 85 && p.longitude.abs() < 180).firstOrNull;
    if (target == null) return;
    _initialAreaChosen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !ref.read(isOfflineProvider) || _isDraggingMap) return;
      final camera = _mapController.camera;
      if (camera.center == const LatLng(42.9849, 47.5047) &&
          !camera.visibleBounds.contains(target)) {
        _mapController.move(target, camera.zoom);
      }
    });
  }
  int _zoomBucket = 1;
  int _zoomHalfStep = 26;
  int _cachedZoomHalfStep = -1;
  List<Polyline> _cachedNetworkPolylines = [];
  List<Marker> _cachedNetworkNodeMarkers = [];
  int _cachedNetworkHash = 0;
  Map<String, bool> _flowDirections = const {};
  NetworkColorMode _cachedNetworkColorMode = NetworkColorMode.supplyReturn;
  String? _cachedSelectedSegmentUuid;
  String? _cachedSelectedNodeUuid;
  String? _cachedHoveredSegmentUuid;
  int _cachedZoomBucket = -1;
  Brightness? _cachedBrightness;
  Set<int> _cachedConnectedLocIds = {};
  int _lastHoverTsMs = 0;
  bool _isDraggingMap = false;
  bool _isInteractingWithEditorHandle = false;
  bool _isSegmentSheetOpen = false;
  SchematicConnectionHit? _selectedSchematicHit;
  bool _loggedMissingNetworkPerm = false;
  int _lastEditorTapMs = 0;
  Offset? _lastEditorTapScreenPt;
  bool _liveNetworkTelemetryOverlay = false;

  static int _computeZoomBucket(double zoom) {
    if (zoom < 13.0) return 0;
    if (zoom < 14.0) return 1;
    if (zoom < 15.0) return 2;
    if (zoom < 16.0) return 3;
    return 4;
  }

  static int _computeNetworkHash(MapDataState data) {
    return Object.hash(
      data.networkNodes.length,
      data.pipeSegments.length,
      Object.hashAll(data.networkNodes.map((n) => Object.hash(n.localUuid, n.latLng, n.nodeType, n.updatedAt, n.valves.length, n.hasClosedValves, n.syncStatus))),
      Object.hashAll(data.pipeSegments.map((s) => Object.hash(s.localUuid, s.updatedAt, s.contour, s.dnSupplyMm, s.material, s.insulationType, s.layingMethod, s.manualLengthM, s.isDraft, s.syncStatus, s.coordinates.length, s.startNodeLocalUuid, s.endNodeLocalUuid, s.calculatedLengthM, s.coordinates.firstOrNull, s.coordinates.lastOrNull))),
      Object.hashAll(data.emergencySegmentIds),
      Object.hashAll(data.emergencyNodeIds),
      data.incidents.where((i) => i.hasActiveTemporaryRepair).length,
    );
  }

  /// Value-based set equality check
  bool _setsEqual(Set<int> a, Set<int> b) {
    if (a.length != b.length) return false;
    return a.containsAll(b);
  }

  /// Value-based map equality check (для сравнения colorStatuses)
  bool _mapsEqual(Map<int, String> a, Map<int, String> b) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (a[key] != b[key]) return false;
    }
    return true;
  }

  void _openDigitalTwinHubMenu(BuildContext context) {
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      constraints: const BoxConstraints(maxWidth: 480),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.88,
          ),
          child: Container(
            decoration: BoxDecoration(
              color: Theme.of(ctx).scaffoldBackgroundColor,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
              border: Border.all(color: AppTheme.glassBorder(ctx), width: 0.8),
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  IosSheetHeader(
                    title: 'Цифровой двойник котельных',
                    subtitle: 'Аналитика, сравнение и живой слой теплосети',
                    icon: Icons.hub_rounded,
                    iconColor: accent,
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IosGroupedSection(
                            children: [
                              IosNavTile(
                                icon: Icons.compare_arrows_rounded,
                                iconColor: accent,
                                title: 'Сравнение котельных',
                                subtitle: 'Единая витрина режимов, КПД и аварий',
                                onTap: () {
                                  Navigator.of(ctx).pop();
                                  Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => const BoilerHousesComparisonScreen(),
                                    ),
                                  );
                                },
                              ),
                              IosNavTile(
                                icon: Icons.analytics_rounded,
                                iconColor: AppTheme.green(ctx),
                                title: 'Эффекты и KPI (Пилот)',
                                subtitle: 'Мониторинг, обращения, выезды, энергоэффективность + Excel/PDF',
                                onTap: () {
                                  Navigator.of(ctx).pop();
                                  Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => DigitalTwinPilotKpiScreen(
                                        onOpenBoilerHouse: (bhId, addr) {
                                          Navigator.of(context).push(
                                            MaterialPageRoute<void>(
                                              builder: (_) => BoilerDigitalTwinScreen(
                                                boilerHouseId: bhId,
                                                initialTitle: addr,
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          IosGlassCard(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                            child: SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              secondary: IosSquircleIcon(
                                icon: Icons.sensors_rounded,
                                color: orange,
                                size: 32,
                              ),
                              title: const Text(
                                'Живой режим теплосети',
                                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                              ),
                              subtitle: const Text(
                                'Подсвечивать ветки от котельных в аварии, тревоге или недотопе',
                                style: TextStyle(fontSize: 12),
                              ),
                              value: _liveNetworkTelemetryOverlay,
                              onChanged: (v) {
                                HapticFeedback.selectionClick();
                                setState(() => _liveNetworkTelemetryOverlay = v);
                                setSheetState(() {});
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _onBoilerHouseMarkerTap(BoilerHouseResponse bh) {
    final editorState = ref.read(networkEditorProvider);
    if (isNetworkEditorBlockingBoilerTap(editorState)) {
      return;
    }
    HapticFeedback.selectionClick();
    _collapseSheet();
    setState(() {
      _selectedSegmentUuid = null;
      _selectedNodeUuid = null;
      _hoveredSegmentUuid = null;
      _hoveredBoilerHouseId = null;
      _hoveredHouseId = null;
      _selectedSchematicHit = null;
      _selectedTemporaryRepairIncident = null;
      _tappedItem = bh;
      _tappedPosition = LatLng(bh.latitude, bh.longitude);
    });
    // Шаг 1: выделяем котельную на карте и показываем компактную мини-карточку.
  }

  // Одна выборка для рендера, выбора, привязок и подбора OSM.
  late MapDataState _visibleMapData;
  BoilerHoverScope? _selectedScope;

  void _scheduleFootprints({bool cameraChanged = false}) {
    if (cameraChanged) {
      _footprintTimer?.cancel();
      _footprintRetry.clear();
    } else if (_footprintTimer?.isActive == true || _isFootprintAutoQueueRunning) {
      return;
    }
    _footprintTimer = Timer(const Duration(milliseconds: 400), _loadVisibleFootprints);
  }

  Future<void> _loadVisibleFootprints() async {
    if (!mounted || ref.read(isOfflineProvider)) return;
    if (_isFootprintAutoQueueRunning) {
      _footprintsRescheduled = true;
      return;
    }
    final camera = _mapController.camera;
    final bounds = camera.visibleBounds;
    final data = _visibleMapData;
    final candidates = <FootprintRequest>[];
    final editor = ref.read(networkEditorProvider);
    void consider(bool house, int id, LatLng point, String address, Map<String, dynamic>? extra) {
      if (id <= 0 || (point.latitude == 0 && point.longitude == 0)) return;
      if (id == (house ? editor.editingBuildingHouseId : editor.editingBuildingBoilerHouseId)) return;
      final attempted = house ? _houseFootprintAttemptedCoords : _buildingFootprintAttemptedCoords;
      final old = attempted[id];
      if (old != null) {
        if (haversineDistanceM(old, point) < 1.5) return;
        attempted.remove(id);
        (house ? _autoDetectedHousePolygons : _autoDetectedBuildingPolygons).remove(id);
        (house ? _autoDetectedHouseHeightsM : _autoDetectedBuildingHeightsM).remove(id);
      }
      if (!bounds.contains(point) || _footprintRetry.contains((house, id))) return;
      final saved = cachedBuildingPolygon(extra);
      final detached = saved != null &&
          const {'osm_map_api', 'osm_nominatim'}.contains(extra?['building_footprint_source']) &&
          minDistanceToGeoRingM(point, saved) > 20;
      if (!detached && (saved != null || extra?['building_footprint_checked'] == true)) return;
      candidates.add(FootprintRequest(isHouse: house, id: id, point: point, address: address));
    }
    for (final bh in data.boilerHouses) {
      consider(false, bh.id, LatLng(bh.latitude, bh.longitude), bh.address, bh.additionalData);
    }
    for (final house in data.locations) {
      consider(true, house.id, LatLng(house.latitude, house.longitude), house.name, house.additionalData);
    }
    if (candidates.isEmpty) return;
    candidates.sort((a,b) => haversineDistanceM(camera.center, a.point)
        .compareTo(haversineDistanceM(camera.center, b.point)));
    final batch = candidates.take(45).toList();
    _isFootprintAutoQueueRunning = true;
    try {
      final results = await ref.read(boilerHouseServiceProvider).detectBuildingFootprintsBatch(batch);
      if (!mounted) return;
      setState(() {
        for (final item in batch) {
          final key = (item.isHouse, item.id);
          final result = results[key];
          if (result == null) {
            _footprintRetry.add(key);
            continue;
          }
          (item.isHouse ? _houseFootprintAttemptedCoords : _buildingFootprintAttemptedCoords)[item.id] = item.point;
          if (!result.found) continue;
          (item.isHouse ? _autoDetectedHousePolygons : _autoDetectedBuildingPolygons)[item.id] = result.polygon!;
          if (result.heightM != null) {
            (item.isHouse ? _autoDetectedHouseHeightsM : _autoDetectedBuildingHeightsM)[item.id] = result.heightM!;
          }
        }
      });
      _footprintsRescheduled |= candidates.length > batch.length && results.isNotEmpty;
    } on DioException {
      // Повтор только после следующего движения камеры, без цикла при отказе OSM.
      _footprintRetry.addAll(batch.map((item) => (item.isHouse, item.id)));
    } catch (error) {
      _footprintRetry.addAll(batch.map((item) => (item.isHouse, item.id)));
      debugPrint('Ошибка пакетного подбора контуров: $error');
    } finally {
      _isFootprintAutoQueueRunning = false;
      if (mounted && _footprintsRescheduled) {
        _footprintsRescheduled = false;
        _scheduleFootprints();
      }
    }
  }

  Future<void> _onAutoDetectDraftBuilding() async {
    if (_isAutoDetectingDraftBuilding) return;
    if (ref.read(isOfflineProvider)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Автоподбор контура с карты требует интернета — отметьте углы вручную'),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      }
      return;
    }

    final edState = ref.read(networkEditorProvider);
    LatLng targetPt = _mapController.camera.center;
    String? targetAddressHint;
    if (edState.editingBuildingBoilerHouseId != null) {
      for (final bh in ref.read(mapDataProvider).boilerHouses) {
        if (bh.id == edState.editingBuildingBoilerHouseId) {
          targetPt = LatLng(bh.latitude, bh.longitude);
          targetAddressHint = bh.address;
          break;
        }
      }
    } else if (edState.editingBuildingHouseId != null) {
      for (final loc in ref.read(mapDataProvider).locations) {
        if (loc.id == edState.editingBuildingHouseId) {
          targetPt = LatLng(loc.latitude, loc.longitude);
          targetAddressHint = loc.name;
          break;
        }
      }
    } else if (edState.draftBuildingPoints.isNotEmpty) {
      targetPt = edState.draftBuildingPoints.first;
    }

    setState(() => _isAutoDetectingDraftBuilding = true);
    try {
      final res = await ref.read(boilerHouseServiceProvider).detectBuildingFootprintAt(
            targetPt.latitude,
            targetPt.longitude,
            addressHint: targetAddressHint,
          );
      if (!mounted) return;
      final current = ref.read(networkEditorProvider);
      if (!current.isActive || current.tool != edState.tool ||
          current.editingBuildingHouseId != edState.editingBuildingHouseId ||
          current.editingBuildingBoilerHouseId != edState.editingBuildingBoilerHouseId ||
          current.draftBuildingPoints != edState.draftBuildingPoints) {
        return;
      }
      if (res.found && res.polygon != null && res.polygon!.length >= 3) {
        HapticFeedback.mediumImpact();
        ref.read(networkEditorProvider.notifier).setDraftBuildingPolygon(
              res.polygon!,
              heightM: res.heightM,
            );
        _focusBuilding(polygonCentroid(res.polygon!), res.polygon);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Контур дома подобран (${res.polygon!.length} углов${res.areaM2 != null ? ' · ${res.areaM2!.round()} м²' : ''})',
            ),
            backgroundColor: AppTheme.green(context),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('В этой точке нет контура дома в OSM — отметьте углы здания вручную'),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Не удалось получить контур с карты — отметьте углы вручную'),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isAutoDetectingDraftBuilding = false);
      }
    }
  }

  /// Вычисляет изолированную область подсветки для котельной [boilerHouseId]:
  /// сама котельная, только её дома, только её теплотрасса и узлы сети.
  BoilerHoverScope _computeHoverScopeForBoilerHouse(
    MapDataState data,
    int boilerHouseId,
  ) {
    return computeBoilerHoverScope(
      boilerHouseId: boilerHouseId,
      locations: data.locations,
      nodes: data.networkNodes,
      segments: data.pipeSegments,
    );
  }

  BoilerHouseResponse? _resolveBoilerHouseById(
    int? boilerHouseId,
    List<BoilerHouseResponse> boilerHouses,
  ) {
    if (boilerHouseId == null) return null;
    for (final bh in boilerHouses) {
      if (bh.id == boilerHouseId) return bh;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    final initialQuery = ref.read(mapSearchQueryProvider);
    if (initialQuery.isNotEmpty) {
      _searchController.text = initialQuery;
    }
    Future.microtask(() {
      ref.read(unreadCountsProvider.notifier).fetchAll();
    });
    // MapData уже подписан на 3 Drift-потока (boilerHouses, savedLocations, incidents) —
    // НЕ дёргаем ref.invalidate(mapDataProvider) на каждое WS-событие, чтобы не вызывать
    // HTTP-шторм полной перезагрузки карты.

    // Предзагрузка тайлов: когда карта перестаёт двигаться на 1200мс,
    // мягко батчами подгружаем ближайшие тайлы соседнего зума.
    _mapEventSubscription = _mapController.mapEventStream.listen((event) {
      // Сбрасываем hover при начале перетаскивания/инерции карты, чтобы подсветка не залипала
      if (event is MapEventMoveStart ||
          event is MapEventMove ||
          event is MapEventFlingAnimationStart) {
        // Программный move() не гарантирует последующий MoveEnd.
        if (event is! MapEventMove) _isDraggingMap = true;
        if ((_hoveredSegmentUuid != null || _hoveredBoilerHouseId != null || _hoveredHouseId != null) && mounted) {
          setState(() {
            _hoveredSegmentUuid = null;
            _hoveredBoilerHouseId = null;
            _hoveredHouseId = null;
          });
        }
      } else if (event is MapEventMoveEnd ||
          event is MapEventFlingAnimationEnd ||
          event is MapEventFlingAnimationNotStarted) {
        _isDraggingMap = false;
      }
      if (event is MapEventNonRotatedSizeChange) {
        // V46: при изменении размера окна (например 1366→320) отменённые тайлы
        // могут оставить серую область; после стабилизации размера перезапрашиваем слой.
        _resizeTileRecoveryTimer?.cancel();
        _resizeTileRecoveryTimer = Timer(
          const Duration(milliseconds: 260),
          _refreshMapTiles,
        );
      }
      if (event is MapEventWithMove || event is MapEventMoveEnd ||
          event is MapEventFlingAnimationEnd || event is MapEventRotateEnd) {
        _scheduleFootprints(cameraChanged: true);
      }

      final nextZoom = event.camera.zoom;
      final nextBucket = _computeZoomBucket(nextZoom);
      final nextHalfStep = (nextZoom * 2.0).round();
      _currentMapZoom = nextZoom;
      final halfStepChanged = _networkColorMode == NetworkColorMode.supplyReturn &&
          nextHalfStep != _zoomHalfStep;
      if ((nextBucket != _zoomBucket || halfStepChanged) && mounted) {
        setState(() {
          _zoomBucket = nextBucket;
          _zoomHalfStep = nextHalfStep;
        });
      } else {
        _zoomHalfStep = nextHalfStep;
      }
      // Обновляем прицел и магнитное прилипание (Snapping 20 pt) в режиме конструктора
      if (mounted) {
        final edState = ref.read(networkEditorProvider);
        if (edState.isActive && edState.aimMode == AimInputMode.centerCrosshair) {
          // Геометрия слоя соответствует новой камере после построения кадра.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _mapController.camera != event.camera) return;
            final state = ref.read(networkEditorProvider);
            if (state.isActive && state.aimMode == AimInputMode.centerCrosshair) {
              _updateEditorCrosshairSnap(event.camera);
            }
          });
        }
      }
      _preloadGeneration++;
      _preloadTimer?.cancel();
      _preloadTimer = Timer(
        const Duration(milliseconds: 1200),
        _preloadAdjacentZoomTiles,
      );
    });
  }

  void _refreshMapTiles() {
    if (!mounted) return;
    _resizeTileRecoveryTimer?.cancel();
    setState(() {
      _tileRevision++;
      _tileErrorCount = 0;
      _lastTileErrorAt = null;
      _showTileRetryPill = false;
    });
  }

  void _onTileLoadError(TileImage tile, Object error, StackTrace? stackTrace) {
    if (!mounted || ref.read(isOfflineProvider)) return;
    final now = DateTime.now();
    if (_lastTileErrorAt != null &&
        now.difference(_lastTileErrorAt!) > const Duration(seconds: 20)) {
      _tileErrorCount = 0;
    }
    _lastTileErrorAt = now;
    _tileErrorCount++;
    if (_tileErrorCount == 3 && !_showTileRetryPill) {
      final revision = _tileRevision;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && revision == _tileRevision && !_showTileRetryPill) {
          setState(() => _showTileRetryPill = true);
        }
      });
      // Ошибка тайла без errorImage сама по себе не запрашивает кадр.
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _preloadGeneration++;
    _preloadTimer?.cancel();
    _resizeTileRecoveryTimer?.cancel();
    _footprintTimer?.cancel();
    _mapEventSubscription?.cancel();
    _zoomAnimation?.dispose();
    _searchController.dispose();
    _mapController.dispose();
    _sheetController.dispose();
    super.dispose();
  }

  /// Контроллер плавного приближения. Храним, чтобы прервать предыдущую
  /// анимацию, если пользователь сразу зажал другой объект или начал зум жестом.
  AnimationController? _zoomAnimation;

  void _stopZoomAnimation() {
    _zoomAnimation?.stop();
    _zoomAnimation?.dispose();
    _zoomAnimation = null;
  }

  /// Плавно приближает камеру к точке в стиле Apple Maps.
  void _animateCameraTo(
    LatLng target,
    double targetZoom, {
    Duration duration = const Duration(milliseconds: 620),
  }) {
    _stopZoomAnimation();

    final camera = _mapController.camera;
    final startCenter = camera.center;
    final startZoom = camera.zoom;

    final controller = AnimationController(
      duration: duration,
      vsync: this,
    );
    _zoomAnimation = controller;

    final curve = CurvedAnimation(
      parent: controller,
      curve: Curves.easeInOutCubic,
    );

    controller.addListener(() {
      if (!mounted) return;
      final t = curve.value;
      _mapController.move(
        LatLng(
          startCenter.latitude + (target.latitude - startCenter.latitude) * t,
          startCenter.longitude + (target.longitude - startCenter.longitude) * t,
        ),
        startZoom + (targetZoom - startZoom) * t,
      );
    });

    controller.addStatusListener((status) {
      if (status == AnimationStatus.completed ||
          status == AnimationStatus.dismissed) {
        if (_zoomAnimation == controller) {
          _zoomAnimation = null;
        }
        controller.dispose();
      }
    });

    controller.forward();
  }

  /// Долгое удержание на доме в таблице — свернуть шторку, плавно
  /// приблизить карту к пину и подсветить карточку на карте.
  void _flyToLocationFromTable(SavedLocationResponse loc) {
    if (!hasHouseCoordinates(loc.latitude, loc.longitude)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('У дома «${loc.name}» не заданы координаты'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }
    HapticFeedback.mediumImpact();
    _collapseSheet();
    final target = LatLng(loc.latitude, loc.longitude);
    setState(() {
      _tappedItem = loc;
      _tappedPosition = target;
    });
    _animateCameraTo(target, 17.5);
  }

  /// Долгое удержание на котельной в таблице — свернуть шторку, плавно
  /// приблизить карту к пину и подсветить котельную на карте.
  void _flyToBoilerHouseFromTable(BoilerHouseResponse bh) {
    if (bh.latitude == 0 && bh.longitude == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('У котельной «${bh.address}» не заданы координаты'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }
    HapticFeedback.mediumImpact();
    _collapseSheet();
    final target = LatLng(bh.latitude, bh.longitude);
    setState(() {
      _tappedItem = bh;
      _tappedPosition = target;
    });
    _animateCameraTo(target, 15.5);
  }

  /// Определить своё местоположение на карте и плавно приблизить камеру.
  Future<void> _locateMe() async {
    if (_isLocatingMe) return;
    HapticFeedback.selectionClick();
    setState(() => _isLocatingMe = true);

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Службы геолокации отключены'),
              backgroundColor: AppTheme.orange(context),
              action: SnackBarAction(
                label: 'Настройки',
                textColor: Colors.white,
                onPressed: () {
                  Geolocator.openLocationSettings();
                },
              ),
            ),
          );
        }
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Нет разрешения на определение местоположения'),
              backgroundColor: AppTheme.orange(context),
              action: SnackBarAction(
                label: 'Настройки',
                textColor: Colors.white,
                onPressed: () {
                  Geolocator.openAppSettings();
                },
              ),
            ),
          );
        }
        return;
      }
      if (permission == LocationPermission.deniedForever) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Доступ к геолокации запрещён в настройках'),
              backgroundColor: AppTheme.red(context),
              action: SnackBarAction(
                label: 'Настройки',
                textColor: Colors.white,
                onPressed: () {
                  Geolocator.openAppSettings();
                },
              ),
            ),
          );
        }
        return;
      }

      // Быстрый отклик по последней известной точке, затем уточнение по GPS
      Position? quickPos;
      try {
        quickPos = await Geolocator.getLastKnownPosition();
      } catch (_) {}

      if (quickPos != null && mounted) {
        final quickLatLng = LatLng(quickPos.latitude, quickPos.longitude);
        setState(() {
          _myLocation = quickLatLng;
          _myLocationAccuracy = quickPos!.accuracy;
        });
        _collapseSheet();
        _animateCameraTo(quickLatLng, 16.5);
      }

      Position? freshPos;
      try {
        freshPos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 10),
          ),
        );
      } catch (_) {
        freshPos = quickPos;
      }

      if (freshPos == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Не удалось определить текущие координаты'),
              backgroundColor: AppTheme.orange(context),
            ),
          );
        }
        return;
      }

      if (mounted) {
        final target = LatLng(freshPos.latitude, freshPos.longitude);
        setState(() {
          _myLocation = target;
          _myLocationAccuracy = freshPos!.accuracy;
        });
        _collapseSheet();
        _animateCameraTo(target, 16.5);
      }
    } on UnsupportedError {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Геолокация не поддерживается на этой платформе'),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      }
    } on MissingPluginException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Геолокация недоступна на этом устройстве'),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось определить местоположение: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLocatingMe = false);
      }
    }
  }

  /// Долгое удержание на котельной — плавно приблизиться к ней.
  void _onBoilerHouseMarkerLongPress(BoilerHouseResponse bh) {
    HapticFeedback.mediumImpact();
    _animateCameraTo(LatLng(bh.latitude, bh.longitude), 16);
  }

  /// Долгое удержание на доме — приближаем сильнее: дома стоят плотнее,
  /// и на зуме котельной соседние дома сливаются.
  void _onLocationMarkerLongPress(SavedLocationResponse loc) {
    if (loc.latitude == 0 && loc.longitude == 0) return;
    HapticFeedback.mediumImpact();
    _animateCameraTo(LatLng(loc.latitude, loc.longitude), 18);
  }

  void _onLocationMarkerTap(SavedLocationResponse loc) {
    _collapseSheet();
    setState(() {
      _selectedSegmentUuid = null;
      _selectedNodeUuid = null;
      _hoveredSegmentUuid = null;
      _hoveredBoilerHouseId = null;
      _hoveredHouseId = null;
      _selectedSchematicHit = null;
      _selectedTemporaryRepairIncident = null;
      _tappedItem = loc;
      _tappedPosition = LatLng(loc.latitude, loc.longitude);
    });
    // Не двигаем карту при нажатии — только показываем popup
  }

  void _resetSheetScrollToTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final sc = _sheetScrollController;
      if (mounted && sc != null && sc.hasClients && sc.offset > 0) {
        sc.jumpTo(0);
      }
    });
  }

  /// Открывает список домов выбранной котельной.
  ///
  /// Сбрасывает строку поиска списка котельных (сохраняя её для возврата по
  /// кнопке «Назад»): иначе запрос вида «Даганова 19А, школа №40» или «школа»
  /// оставался в поле и применялся уже к названиям домов внутри котельной,
  /// скрывая дома, у которых в адресе нет названия котельной.
  void _enterBoilerHouse(
    BoilerHouseResponse bh, {
    bool animateCamera = false,
    bool expandSheet = false,
  }) {
    if (_selectedBoilerHouse == null) {
      _savedBoilerHouseSearchQuery = ref.read(mapSearchQueryProvider);
    }
    if (_searchController.text.isNotEmpty ||
        ref.read(mapSearchQueryProvider).isNotEmpty) {
      _searchController.clear();
      ref.read(mapSearchQueryProvider.notifier).update('');
    }
    setState(() {
      _selectedBoilerHouse = bh;
      _onlyHousesWithIncidents = false;
      _tappedItem = null;
      _tappedPosition = null;
    });
    _resetSheetScrollToTop();
    if (animateCamera && (bh.latitude != 0 || bh.longitude != 0)) {
      _animateCameraTo(LatLng(bh.latitude, bh.longitude), 14.5);
    }
    if (expandSheet) {
      _expandSheet();
    }
  }

  /// Переход из мини-карточки котельной к просмотру её домов на карте:
  /// фильтрует карту только на эту котельную и её дома, плавно подгоняет камеру
  /// (fitCamera по bounds котельной и всех её домов) и показывает плашку сброса.
  void _showHousesForBoilerHouseOnMap(BoilerHouseResponse bh) {
    HapticFeedback.selectionClick();
    final rawData = ref.read(mapDataProvider);
    final linked = _computeHoverScopeForBoilerHouse(rawData, bh.id);
    final linkedHouses = rawData.locations
        .where((loc) => linked.houseIds.contains(loc.id))
        .toList();

    _enterBoilerHouse(bh, animateCamera: false, expandSheet: false);
    if (_sheetController.isAttached) {
      try {
        _sheetController.animateTo(
          _sheetCollapsedSize,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        );
      } catch (_) {}
    }

    if (linkedHouses.isEmpty) {
      if ((rawData.directory?.boilerCounts[bh.id] ?? 0) > 0) {
        _expandSheet();
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('У этой котельной пока нет привязанных домов'),
          ),
        );
      }
      if (bh.latitude != 0 || bh.longitude != 0) {
        _animateCameraTo(LatLng(bh.latitude, bh.longitude), 15.5);
      }
      return;
    }

    final points = <LatLng>[
      if (bh.latitude != 0 || bh.longitude != 0)
        LatLng(bh.latitude, bh.longitude),
      for (final h in linkedHouses)
        if (h.latitude != 0 || h.longitude != 0) LatLng(h.latitude, h.longitude),
    ];

    if (points.length >= 2) {
      final bounds = LatLngBounds.fromPoints(points);
      final spanLat = (bounds.north - bounds.south).abs();
      final spanLng = (bounds.east - bounds.west).abs();
      if (spanLat > 1e-6 || spanLng > 1e-6) {
        try {
          _mapController.fitCamera(
            CameraFit.bounds(
              bounds: bounds,
              padding: const EdgeInsets.fromLTRB(56, 112, 56, 132),
              maxZoom: 16.8,
            ),
          );
        } catch (_) {
          _animateCameraTo(points.first, 15.5);
        }
      } else {
        _animateCameraTo(points.first, 15.8);
      }
    } else if (points.length == 1) {
      _animateCameraTo(points.first, 15.8);
    }
  }

  void _onPopupTap() {
    if (_tappedItem is BoilerHouseResponse) {
      _showBoilerHouseDetailSheet(_tappedItem as BoilerHouseResponse);
    } else if (_tappedItem is SavedLocationResponse) {
      final loc = _tappedItem as SavedLocationResponse;
      setState(() {
        _tappedItem = null;
        _tappedPosition = null;
      });
      _showHouseDetailSheet(loc);
    }
  }

  void _dismissPopup() {
    setState(() {
      _tappedItem = null;
      _tappedPosition = null;
      _selectedSchematicHit = null;
      _selectedTemporaryRepairIncident = null;
    });
  }

  /// Единая проекция `LatLng -> локальный Offset виджета FlutterMap` (macOS / Web / Mobile,
  /// с учётом поворота карты и независимо от AppBar/боковых панелей).
  Offset _projectLatLng(MapCamera camera, LatLng p) {
    final sp = camera.latLngToScreenPoint(p);
    return Offset(sp.x, sp.y);
  }

  LatLng _unprojectOffset(MapCamera camera, Offset o) => camera.offsetToCrs(o);

  Iterable<List<LatLng>> _visibleBuildingRings() sync* {
    final data = _visibleMapData;
    for (final bh in data.boilerHouses) {
      final poly = cachedBuildingPolygon(bh.additionalData) ?? _autoDetectedBuildingPolygons[bh.id];
      if (poly != null) yield poly;
    }
    for (final loc in data.locations) {
      final poly = cachedBuildingPolygon(loc.additionalData) ?? _autoDetectedHousePolygons[loc.id];
      if (poly != null) yield poly;
    }
  }

  SnapTarget? _networkSnap(Offset cursor, MapCamera camera, MapDataState data,
      List<PipeSegmentModel> segments) {
    final hit = _buildingLayerKey.currentState?.hitTestBuilding(cursor);
    final id = _selectedBoilerHouse?.id;
    return findSnapTargetAtScreenPoint(
      cursorScreenPoint: cursor,
      project: (p) => _projectLatLng(camera, p),
      unproject: (o) => _unprojectOffset(camera, o),
      nodes: id == null ? data.networkNodes :
          data.networkNodes.where((n) => n.boilerHouseId == null || n.boilerHouseId == id).toList(),
      boilerHouses: data.boilerHouses,
      locations: data.locations,
      boilerPolygons: _autoDetectedBuildingPolygons,
      housePolygons: _autoDetectedHousePolygons,
      hitBoilerId: hit?.boilerHouse?.id,
      hitHouseId: hit?.house?.id,
      roofLiftPx: hit != null && hit.onRoof ? hit.extrudePx : 0,
      segments: segments.where((s) => s.contour.matchesFilter(_networkContourFilter) &&
          (id == null || s.boilerHouseId == null || s.boilerHouseId == id)).toList(),
      allowSnapToSegmentEdge: true,
    );
  }

  bool _isOrthoSnapActive(NetworkEditorState edState) =>
      edState.orthoSnapEnabled || HardwareKeyboard.instance.isShiftPressed;

  /// Применяет орто-привязку `0° / 45° / 90°` в screen-space (только когда нет магнита 20 pt).
  ({LatLng point, int? angleDeg}) _resolveDrawGeoPoint({
    required Offset rawScreenPt,
    required LatLng rawGeoPt,
    required SnapTarget? snap,
    required NetworkEditorState edState,
    required MapCamera camera,
  }) {
    if (snap != null) {
      return (point: snap.point, angleDeg: null);
    }
    final activePoints = edState.isDrawingAny3DBuilding
        ? edState.draftBuildingPoints
        : edState.draftPoints;
    if (activePoints.isEmpty || !_isOrthoSnapActive(edState)) {
      return (point: rawGeoPt, angleDeg: null);
    }
    final anchorPt = _projectLatLng(camera, activePoints.last);
    if (edState.tool == NetworkEditorTool.drawSegment) {
      final guide = snapToParallelWallOrSegment(
        anchor: activePoints.last,
        previous: activePoints.length > 1 ? activePoints[activePoints.length - 2] : null,
        cursor: rawScreenPt,
        cursorPoint: rawGeoPt,
        project: (p) => _projectLatLng(camera, p),
        rings: _visibleBuildingRings(),
      );
      if (guide != null) {
        return (point: _unprojectOffset(camera, guide.snappedScreenPoint),
            angleDeg: guide.snappedAngleDeg);
      }
    }
    double refAngleRad = 0.0;
    if (edState.isDrawingAny3DBuilding && activePoints.length >= 2) {
      // Привязываем 90°/45° к углу первой стены здания (удобно для повёрнутых домов на карте).
      final p0 = _projectLatLng(camera, activePoints[0]);
      final p1 = _projectLatLng(camera, activePoints[1]);
      if ((p1 - p0).distance > 1.0) {
        refAngleRad = math.atan2(p1.dy - p0.dy, p1.dx - p0.dx);
      }
    }
    final ortho = snapScreenPointToOrthoAngles(
      anchorScreenPoint: anchorPt,
      rawScreenPoint: rawScreenPt,
      referenceAngleRad: refAngleRad,
    );
    return (
      point: _unprojectOffset(camera, ortho.snappedScreenPoint),
      angleDeg: ortho.snappedAngleDeg,
    );
  }

  AimInputMode _defaultAimMode() {
    return defaultAimModeForPlatform(
      isWeb: kIsWeb,
      platform: Theme.of(context).platform,
      screenWidth: MediaQuery.sizeOf(context).width,
    );
  }

  bool _onHardwareKey(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    // Не перехватываем Esc, если поверх карты открыт диалог или шторка
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    if (ref.read(networkEditorProvider.notifier).handleShortcut(event)) return true;
    if (event.logicalKey != LogicalKeyboardKey.escape) return false;

    final edState = ref.read(networkEditorProvider);
    if (edState.isActive) {
      final edCtrl = ref.read(networkEditorProvider.notifier);
      if (edState.showBrushPicker) {
        edCtrl.toggleBrushPicker(false);
        return true;
      }
      if (edState.draftPoints.isNotEmpty ||
          edState.draftBuildingPoints.isNotEmpty ||
          edState.scissorsCuts.isNotEmpty ||
          edState.tool == NetworkEditorTool.editVertices) {
        edCtrl.cancelCurrentChain();
        return true;
      }
      edCtrl.exitEditor();
      return true;
    }

    if (_selectedSegmentUuid != null ||
        _selectedNodeUuid != null ||
        _selectedSchematicHit != null ||
        _selectedTemporaryRepairIncident != null) {
      setState(() {
        _selectedSegmentUuid = null;
        _selectedNodeUuid = null;
        _selectedSchematicHit = null;
        _selectedTemporaryRepairIncident = null;
      });
      return true;
    }
    if (_tappedItem != null) {
      _dismissPopup();
      return true;
    }
    return false;
  }

  bool _canSnapCloseDraft(NetworkEditorState edState, SnapTarget snap) {
    if (edState.draftPoints.isEmpty) return false;
    if (edState.draftPoints.length < 2 &&
        haversineDistanceM(edState.draftPoints.first, snap.point) < 0.3) {
      return false;
    }
    if (snap.node != null &&
        edState.startNode != null &&
        snap.node!.localUuid == edState.startNode!.localUuid) {
      return false;
    }
    if (snap.boilerHouse != null) {
      if (edState.startNode?.nodeType == NetworkNodeType.boilerHouse &&
          edState.startNode?.boilerHouseId == snap.boilerHouse!.id) {
        return false;
      }
      if (edState.startSnap?.boilerHouse?.id == snap.boilerHouse!.id) {
        return false;
      }
    }
    if (snap.location != null) {
      if (edState.startNode?.nodeType == NetworkNodeType.buildingEntry &&
          edState.startNode?.locationId == snap.location!.id) {
        return false;
      }
      if (edState.startSnap?.location?.id == snap.location!.id) {
        return false;
      }
    }
    return true;
  }

  void _onMapPointerHover(PointerHoverEvent event) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _lastHoverTsMs < 20) return;
    _lastHoverTsMs = nowMs;

    final editorState = ref.read(networkEditorProvider);
    final MapCamera camera;
    try {
      camera = _mapController.camera;
    } catch (_) {
      return;
    }

    final data = _visibleMapData;
    final visibleSegs = _selectedBoilerHouse == null
        ? data.pipeSegments
        : data.pipeSegments
            .where((s) => s.boilerHouseId == null || s.boilerHouseId == _selectedBoilerHouse!.id)
            .toList();

    // 1. В режиме конструктора (directTap + рисование): живая «резиновая» линия / 3D-предпросмотр
    if (editorState.isActive) {
      if (_hoveredSegmentUuid != null ||
          _hoveredBoilerHouseId != null ||
          _hoveredHouseId != null) {
        setState(() {
          _hoveredSegmentUuid = null;
          _hoveredBoilerHouseId = null;
          _hoveredHouseId = null;
        });
      }
      if (editorState.isDrawingAny3DBuilding &&
          editorState.aimMode == AimInputMode.directTap) {
        if (editorState.isBuildingContourClosed) return;
        final cursorPt = event.localPosition;
        final rawGeoPt = _unprojectOffset(camera, cursorPt);
        final resolved = _resolveDrawGeoPoint(
          rawScreenPt: cursorPt,
          rawGeoPt: rawGeoPt,
          snap: null,
          edState: editorState,
          camera: camera,
        );
        ref.read(networkEditorProvider.notifier).updateAim(
              resolved.point,
              null,
              orthoAngleDeg: resolved.angleDeg,
            );
        return;
      }
      if (editorState.tool == NetworkEditorTool.drawSegment &&
          editorState.aimMode == AimInputMode.directTap) {
        final cursorPt = event.localPosition;
        final rawGeoPt = _unprojectOffset(camera, cursorPt);
        final bounds = camera.visibleBounds;
        final culledSegs = visibleSegs
            .where((s) => !s.isDeleted && segmentIntersectsBounds(s.coordinates, bounds))
            .toList();

        final snap = _networkSnap(cursorPt, camera, data, culledSegs);
        final effectiveSnap = (snap != null &&
                (editorState.draftPoints.isEmpty || _canSnapCloseDraft(editorState, snap)))
            ? snap
            : null;
        final resolved = _resolveDrawGeoPoint(
          rawScreenPt: cursorPt,
          rawGeoPt: rawGeoPt,
          snap: effectiveSnap,
          edState: editorState,
          camera: camera,
        );
        final hint = effectiveSnap != null
            ? computeSnapActionHint(
                snap: effectiveSnap,
                hasDraftStart: editorState.draftPoints.isNotEmpty,
                startNode: editorState.startNode,
                startSnap: editorState.startSnap,
                existingNodes: data.networkNodes,
                existingSegments: data.pipeSegments,
              )
            : null;
        final newlySnapped = ref.read(networkEditorProvider.notifier).updateAim(
              resolved.point,
              effectiveSnap,
              actionHint: hint,
              orthoAngleDeg: resolved.angleDeg,
            );
        if (newlySnapped) {
          HapticFeedback.selectionClick();
        }
      }
      return;
    }

    // 2. В обычном режиме просмотра: сначала проверяем наведение на 3D-котельную
    // (при наведении подсвечивается само 3D-здание, вся её теплосеть и подключённые дома),
    // затем — hover-подсветку участка трассы.
    final canReadNetwork = ref.read(currentOrganizationFunctionProvider).hasRso && ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.heatingNetworkRead);
    final allowHover = shouldComputeSegmentHover(
      isEditorActive: editorState.isActive,
      isMenuOpen: _isMenuOpen,
      isDraggingMap: _isDraggingMap,
      pointerButtons: event.buttons,
      hasOpenMiniCard: _selectedSegmentUuid != null ||
          _tappedItem != null ||
          _selectedSchematicHit != null ||
          _selectedTemporaryRepairIncident != null,
      canReadNetwork: true,
    );
    if (!allowHover) {
      if (_hoveredSegmentUuid != null ||
          _hoveredBoilerHouseId != null ||
          _hoveredHouseId != null) {
        setState(() {
          _hoveredSegmentUuid = null;
          _hoveredBoilerHouseId = null;
          _hoveredHouseId = null;
        });
      }
      return;
    }

    final hit = _buildingLayerKey.currentState?.hitTestBuilding(event.localPosition);
    final hoveredBh = hit?.boilerHouse;
    if (hoveredBh != null) {
      if (_hoveredBoilerHouseId != hoveredBh.id ||
          _hoveredSegmentUuid != null ||
          _hoveredHouseId != null) {
        setState(() {
          _hoveredBoilerHouseId = hoveredBh.id;
          _hoveredHouseId = null;
          _hoveredSegmentUuid = null;
        });
      }
      return;
    }

    final hoveredHouse = hit?.house;
    if (hoveredHouse != null) {
      if (_hoveredHouseId != hoveredHouse.id ||
          _hoveredBoilerHouseId != null ||
          _hoveredSegmentUuid != null) {
        setState(() {
          _hoveredHouseId = hoveredHouse.id;
          _hoveredBoilerHouseId = null;
          _hoveredSegmentUuid = null;
        });
      }
      return;
    }

    if (!canReadNetwork || visibleSegs.isEmpty) {
      if (_hoveredSegmentUuid != null ||
          _hoveredBoilerHouseId != null ||
          _hoveredHouseId != null) {
        setState(() {
          _hoveredSegmentUuid = null;
          _hoveredBoilerHouseId = null;
          _hoveredHouseId = null;
        });
      }
      return;
    }

    final bounds = camera.visibleBounds;
    final culledSegs = visibleSegs
        .where((s) =>
            !s.isDeleted &&
            s.contour.matchesFilter(_networkContourFilter) &&
            segmentIntersectsBounds(s.coordinates, bounds))
        .toList();
    if (culledSegs.isEmpty) {
      if (_hoveredSegmentUuid != null ||
          _hoveredBoilerHouseId != null ||
          _hoveredHouseId != null) {
        setState(() {
          _hoveredSegmentUuid = null;
          _hoveredBoilerHouseId = null;
          _hoveredHouseId = null;
        });
      }
      return;
    }

    final hits = hitTestNetworkAtScreenPoint(
      tapScreenPoint: event.localPosition,
      project: (p) => _projectLatLng(camera, p),
      nodes: const [],
      segments: culledSegs,
      segmentHitRadiusPt: 19.0,
    );
    final nextHoverUuid = hits.isNotEmpty ? hits.first.segment?.localUuid : null;
    if (nextHoverUuid != _hoveredSegmentUuid ||
        _hoveredBoilerHouseId != null ||
        _hoveredHouseId != null) {
      setState(() {
        _hoveredSegmentUuid = nextHoverUuid;
        _hoveredBoilerHouseId = null;
        _hoveredHouseId = null;
      });
    }
  }

  void _onMapPointerExit(PointerExitEvent event) {
    if (_hoveredSegmentUuid != null ||
        _hoveredBoilerHouseId != null ||
        _hoveredHouseId != null) {
      setState(() {
        _hoveredSegmentUuid = null;
        _hoveredBoilerHouseId = null;
        _hoveredHouseId = null;
      });
    }
    final editorState = ref.read(networkEditorProvider);
    if (editorState.isActive && editorState.aimMode == AimInputMode.directTap) {
      ref.read(networkEditorProvider.notifier).clearAimCursor();
    }
  }

  void _updateEditorCrosshairSnap(MapCamera camera) {
    final centerPt = Offset(
      camera.nonRotatedSize.x / 2,
      camera.nonRotatedSize.y / 2,
    );
    final data = _visibleMapData;
    final edState = ref.read(networkEditorProvider);
    if (edState.isDrawingAny3DBuilding) {
      if (edState.isBuildingContourClosed) return;
      final resolved = _resolveDrawGeoPoint(
        rawScreenPt: centerPt,
        rawGeoPt: camera.center,
        snap: null,
        edState: edState,
        camera: camera,
      );
      ref.read(networkEditorProvider.notifier).updateAim(
            resolved.point,
            null,
            orthoAngleDeg: resolved.angleDeg,
          );
      return;
    }
    final bounds = camera.visibleBounds;
    final culledSegs = data.pipeSegments
        .where((s) => !s.isDeleted && segmentIntersectsBounds(s.coordinates, bounds))
        .toList();
    final snap = _networkSnap(centerPt, camera, data, culledSegs);
    final effectiveSnap = (snap != null &&
            (edState.draftPoints.isEmpty || _canSnapCloseDraft(edState, snap)))
        ? snap
        : null;
    final resolved = _resolveDrawGeoPoint(
      rawScreenPt: centerPt,
      rawGeoPt: camera.center,
      snap: effectiveSnap,
      edState: edState,
      camera: camera,
    );
    final hint = effectiveSnap != null
        ? computeSnapActionHint(
            snap: effectiveSnap,
            hasDraftStart: edState.draftPoints.isNotEmpty,
            startNode: edState.startNode,
            startSnap: edState.startSnap,
            existingNodes: data.networkNodes,
            existingSegments: data.pipeSegments,
          )
        : null;
    final newlySnapped = ref.read(networkEditorProvider.notifier).updateAim(
          resolved.point,
          effectiveSnap,
          actionHint: hint,
          orthoAngleDeg: resolved.angleDeg,
        );
    if (newlySnapped) {
      HapticFeedback.selectionClick();
    }
  }

  void _enterNetworkEditor({NetworkEditorTool? initialTool}) {
    final mode = _defaultAimMode();
    final perms = ref.read(permissionStateProvider);
    final hasRso = ref.read(currentOrganizationFunctionProvider).hasRso;
    final canWriteNet = hasRso && perms.hasPermission(PermissionKey.heatingNetworkWrite);
    if (initialTool == NetworkEditorTool.drawHouseBuilding || !hasRso ||
        (!canWriteNet && !perms.hasPermission(PermissionKey.boilerHouseCreate) &&
            !perms.hasPermission(PermissionKey.boilerHouseUpdate))) {
      _startDraw3DHouseBuilding();
      return;
    }
    setState(() {
      _isMenuOpen = false;
      _tappedItem = null;
      _tappedPosition = null;
      _selectedSegmentUuid = null;
      _selectedNodeUuid = null;
      _hoveredSegmentUuid = null;
      _hoveredBoilerHouseId = null;
      _hoveredHouseId = null;
      _selectedSchematicHit = null;
      _selectedTemporaryRepairIncident = null;
    });
    _collapseSheet();
    final ctrl = ref.read(networkEditorProvider.notifier);
    if (initialTool == NetworkEditorTool.drawBoilerBuilding || !canWriteNet) {
      ctrl.startDrawBoilerBuilding(initialAimMode: mode);
    } else {
      ctrl.enterEditor(initialAimMode: mode);
    }
    if (mode == AimInputMode.centerCrosshair) {
      try {
        _updateEditorCrosshairSnap(_mapController.camera);
      } catch (_) {}
    }
  }

  // Версия фиксируется при открытии черновика. Нельзя отправлять чужую
  // более свежую версию как основание для своей старой геометрии.
  String? _buildingBaseVersion;
  String? _initialBuildingGeometry;

  String _geometrySignature(double latitude, double longitude, Map<String, dynamic>? extra) =>
      jsonEncode([latitude, longitude, extra?[kBoilerBuildingPolygonKey],
        extra?[kBoilerBuildingHeightMKey], extra?[kHouseBuildingKindKey]]);

  bool _draftIsCurrent(String? version, String geometry, VoidCallback reload) {
    if (version == _buildingBaseVersion && geometry == _initialBuildingGeometry) return true;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: const Text('Карточка изменилась во время правки. Черновик сохранён в редакторе.'),
      action: SnackBarAction(label: 'Загрузить заново', onPressed: reload),
    ));
    return false;
  }

  void _focusBuilding(LatLng center, List<LatLng>? ring) {
    if (ring == null || ring.length < 3) {
      _animateCameraTo(center, math.max(_currentMapZoom, 18));
      return;
    }
    final camera = _mapController.camera;
    final height = camera.nonRotatedSize.y;
    final side = math.min(60.0, camera.nonRotatedSize.x * .16);
    final fitted = CameraFit.coordinates(
      coordinates: ring,
      padding: EdgeInsets.fromLTRB(side, math.min(152, height * .22),
          side, math.min(280, height * .36)),
      maxZoom: 20,
    ).fit(camera);
    _animateCameraTo(fitted.center, fitted.zoom);
  }

  void _startDraw3DBoilerBuilding({BoilerHouseResponse? existingBoilerHouse}) {
    _buildingBaseVersion = existingBoilerHouse?.updatedAt;
    _initialBuildingGeometry = existingBoilerHouse == null ? null : _geometrySignature(
        existingBoilerHouse.latitude, existingBoilerHouse.longitude, existingBoilerHouse.additionalData);
    final mode = _defaultAimMode();
    setState(() {
      _isMenuOpen = false;
      _tappedItem = null;
      _tappedPosition = null;
      _selectedSegmentUuid = null;
      _selectedNodeUuid = null;
      _hoveredSegmentUuid = null;
      _hoveredBoilerHouseId = null;
      _hoveredHouseId = null;
      _selectedSchematicHit = null;
      _selectedTemporaryRepairIncident = null;
    });
    _collapseSheet();
    final existingTitle = existingBoilerHouse != null
        ? ((existingBoilerHouse.siteNumber?.trim().isNotEmpty ?? false)
            ? 'Котельная №${existingBoilerHouse.siteNumber!.trim()}'
            : existingBoilerHouse.address)
        : null;
    final rawPreloadedPoly = existingBoilerHouse != null
        ? (cachedBuildingPolygon(existingBoilerHouse.additionalData) ??
            _autoDetectedBuildingPolygons[existingBoilerHouse.id])
        : null;
    final center = existingBoilerHouse == null ? null :
        LatLng(existingBoilerHouse.latitude, existingBoilerHouse.longitude);
    final preloadedPoly = rawPreloadedPoly != null && center != null &&
            (minDistanceToGeoRingM(center, rawPreloadedPoly) <= 20 ||
             haversineDistanceM(center, polygonCentroid(rawPreloadedPoly)) < 1)
        ? rawPreloadedPoly
        : null;
    final preloadedHeight = existingBoilerHouse != null
        ? (cachedBuildingPolygon(existingBoilerHouse.additionalData) != null
            ? parseBoilerBuildingHeightM(existingBoilerHouse.additionalData)
            : (_autoDetectedBuildingHeightsM[existingBoilerHouse.id] ??
                parseBoilerBuildingHeightM(existingBoilerHouse.additionalData)))
        : null;
    ref.read(networkEditorProvider.notifier).startDrawBoilerBuilding(
          forBoilerHouseId: existingBoilerHouse?.id,
          boilerHouseTitle: existingTitle,
          initialPoints: preloadedPoly,
          initialHeightM: preloadedHeight,
          initialAimMode: mode,
        );
    if (center != null) _focusBuilding(center, preloadedPoly);
  }

  /// Запуск рисования/подгонки 3D-здания дома (МКД или частный дом) — 1-в-1 как у котельных.
  void _startDraw3DHouseBuilding({SavedLocationResponse? existingHouse}) {
    _buildingBaseVersion = existingHouse?.updatedAt;
    _initialBuildingGeometry = existingHouse == null ? null : _geometrySignature(
        existingHouse.latitude, existingHouse.longitude, existingHouse.additionalData);
    final mode = _defaultAimMode();
    setState(() {
      _isMenuOpen = false;
      _tappedItem = null;
      _tappedPosition = null;
      _selectedSegmentUuid = null;
      _selectedNodeUuid = null;
      _hoveredSegmentUuid = null;
      _hoveredBoilerHouseId = null;
      _hoveredHouseId = null;
      _selectedSchematicHit = null;
      _selectedTemporaryRepairIncident = null;
    });
    _collapseSheet();
    final rawPreloadedPoly = existingHouse != null
        ? (cachedBuildingPolygon(existingHouse.additionalData) ??
            _autoDetectedHousePolygons[existingHouse.id])
        : null;
    final center = existingHouse == null ? null :
        LatLng(existingHouse.latitude, existingHouse.longitude);
    final preloadedPoly = rawPreloadedPoly != null && center != null &&
            (minDistanceToGeoRingM(center, rawPreloadedPoly) <= 20 ||
             haversineDistanceM(center, polygonCentroid(rawPreloadedPoly)) < 1)
        ? rawPreloadedPoly
        : null;
    final resolvedKind = existingHouse != null
        ? resolveHouseBuildingKind(existingHouse)
        : HouseBuildingKind.mkd;
    final preloadedHeight = existingHouse != null
        ? (existingHouse.additionalData?[kBoilerBuildingHeightMKey] != null
            ? parseBoilerBuildingHeightM(existingHouse.additionalData, maxHeightM: 75)
            : (_autoDetectedHouseHeightsM[existingHouse.id] ??
                resolveHouseDefaultHeightM(existingHouse)))
        : null;
    ref.read(networkEditorProvider.notifier).startDrawHouseBuilding(
          forHouseId: existingHouse?.id,
          houseTitle: existingHouse?.name,
          initialKind: resolvedKind,
          initialFloors: existingHouse?.floors,
          initialPoints: preloadedPoly,
          initialHeightM: preloadedHeight,
          initialAimMode: mode,
        );
    if (center != null) _focusBuilding(center, preloadedPoly);
  }

  Future<void> _onFinishHouseBuilding() async {
    final edState = ref.read(networkEditorProvider);
    final edCtrl = ref.read(networkEditorProvider.notifier);
    if (!edState.canSaveBuilding) return;
    final pts = normalizePolygonWinding(edState.draftBuildingPoints);

    final centroid = polygonCentroid(pts);
    final serializedPoly = serializeBoilerBuildingPolygon(pts);
    final heightM = edState.draftBuildingHeightM;
    final houseKind = edState.draftHouseKind;
    final editingId = edState.editingBuildingHouseId;

    if (editingId != null) {
      final rawData = ref.read(mapDataProvider);
      SavedLocationResponse? existing;
      for (final loc in rawData.locations) {
        if (loc.id == editingId) {
          existing = loc;
          break;
        }
      }
      if (existing == null) {
        edCtrl.clearBuildingDraft();
        edCtrl.exitEditor();
        return;
      }

      if (!_draftIsCurrent(existing.updatedAt,
          _geometrySignature(existing.latitude, existing.longitude, existing.additionalData),
          () => _startDraw3DHouseBuilding(existingHouse: existing))) {
        return;
      }

      final mergedAdditional = <String, dynamic>{
        if (existing.additionalData != null) ...existing.additionalData!,
        kBoilerBuildingPolygonKey: serializedPoly,
        kBoilerBuildingHeightMKey: heightM,
        kHouseBuildingKindKey: houseKind.additionalDataKey,
        'building_footprint_source': 'manual',
        'building_footprint_checked': true,
      };

      final update = SavedLocationUpdate(
        name: existing.name,
        latitude: centroid.latitude,
        longitude: centroid.longitude,
        boilerHouseId: existing.boilerHouseId,
        managementCompanyId: existing.managementCompanyId,
        floors: edState.draftHouseFloors,
        residentsCount: existing.residentsCount,
        rooms: existing.rooms,
        totalArea: existing.totalArea,
        yearBuilt: existing.yearBuilt,
        fiasHouseGuid: existing.fiasHouseGuid,
        fiasAOGuid: existing.fiasAOGuid,
        providesHeating: existing.providesHeating,
        providesHotWater: existing.providesHotWater,
        heatLoadHeatingGcalH: existing.heatLoadHeatingGcalH,
        heatLoadDhwGcalH: existing.heatLoadDhwGcalH,
        cadastralNumber: existing.cadastralNumber,
        commissioningDate: existing.commissioningDate,
        stoveType: existing.stoveType,
        housingType: existing.housingType,
        entrancesCount: existing.entrancesCount,
        nonlivingCount: existing.nonlivingCount,
        nonlivingArea: existing.nonlivingArea,
        gisHouseKind: houseKind.gisCode,
        additionalData: mergedAdditional,
      );

      try {
        final buildingId = existing.id;
        final baseVersion = _buildingBaseVersion;
        final repo = ref.read(syncRepositoryProvider);
        final service = ref.read(locationServiceProvider);
        final outcome = await offlineAwareWrite(
          isOffline: ref.read(isOfflineProvider),
          canEditOffline: ref.read(canEditOfflineProvider),
          online: () async {
            await service.updateSavedLocation(
              buildingId,
              update,
              ifUnmodifiedSince: baseVersion,
            );
          },
          offline: () => repo.applyBuildingFootprint(
            isHouse: true,
            id: buildingId,
            center: centroid,
            additionalData: mergedAdditional,
            offlineUpdate: update.toJson(),
            floors: edState.draftHouseFloors,
            houseKind: houseKind.gisCode,
            baseVersion: baseVersion,
          ),
        );
        _autoDetectedHousePolygons.remove(existing.id);
        _autoDetectedHouseHeightsM.remove(existing.id);
        _houseFootprintAttemptedCoords.remove(existing.id);
        edCtrl.clearBuildingDraft();
        edCtrl.exitEditor();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                outcome == WriteOutcome.queued
                    ? '3D-контур дома сохранён локально (офлайн)'
                    : '3D-контур дома (${houseKind.label}) сохранён',
              ),
              backgroundColor: AppTheme.green(context),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Ошибка сохранения 3D-контура дома: $e'),
              backgroundColor: AppTheme.red(context),
            ),
          );
        }
      }
      return;
    }

    // Создание нового 3D-дома (выбираем котельную: текущая выбранная или ближайшая)
    final perms = ref.read(permissionStateProvider);
    if (!perms.hasPermission(PermissionKey.savedLocationCreate)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Нет прав на создание домов'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }

    int targetBoilerHouseId = _selectedBoilerHouse?.id ?? 0;
    if (targetBoilerHouseId == 0 && ref.read(currentOrganizationFunctionProvider).isRsoOnly) {
      final bhs = ref.read(mapDataProvider).boilerHouses;
      if (bhs.length == 1) {
        targetBoilerHouseId = bhs.first.id;
      } else if (bhs.length > 1) {
        BoilerHouseResponse nearest = bhs.first;
        double bestDist = double.infinity;
        for (final bh in bhs) {
          final d = haversineDistanceM(centroid, LatLng(bh.latitude, bh.longitude));
          if (d < bestDist) {
            bestDist = d;
            nearest = bh;
          }
        }
        targetBoilerHouseId = nearest.id;
      }
    }

    final initialAdditional = <String, dynamic>{
      kBoilerBuildingPolygonKey: serializedPoly,
      kBoilerBuildingHeightMKey: heightM,
      kHouseBuildingKindKey: houseKind.additionalDataKey,
      'building_footprint_source': 'manual',
      'building_footprint_checked': true,
    };
    final result = await showDialog<SavedLocationResponse>(
      context: context,
      builder: (context) => HouseFormDialog(
        position: centroid,
        boilerHouseId: targetBoilerHouseId,
        initialAdditionalData: initialAdditional,
        initialHouseKind: houseKind,
        initialFloors: edState.draftHouseFloors,
      ),
    );
    if (result != null) {
      edCtrl.clearBuildingDraft();
      edCtrl.exitEditor();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(result.isOffBalanceFor(isRsoOnly: ref.read(currentOrganizationFunctionProvider).isRsoOnly)
                ? '3D-дом добавлен в «Снятые с баланса»'
                : '3D-дом (${houseKind.label}) добавлен на карту'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    }
  }

  bool _savingBuilding = false;

  Future<void> _onFinishBoilerBuilding() async {
    if (_savingBuilding) return;
    _savingBuilding = true;
    try {
      await _saveBuilding();
    } finally {
      _savingBuilding = false;
    }
  }

  Future<void> _saveBuilding() async {
    final edState = ref.read(networkEditorProvider);
    if (edState.tool == NetworkEditorTool.drawHouseBuilding) {
      await _onFinishHouseBuilding();
      return;
    }
    final edCtrl = ref.read(networkEditorProvider.notifier);
    if (!edState.canSaveBuilding) return;
    final pts = normalizePolygonWinding(edState.draftBuildingPoints);

    final centroid = polygonCentroid(pts);
    final serializedPoly = serializeBoilerBuildingPolygon(pts);
    final heightM = edState.draftBuildingHeightM;
    final editingId = edState.editingBuildingBoilerHouseId;

    if (editingId != null) {
      final rawData = ref.read(mapDataProvider);
      BoilerHouseResponse? existing;
      for (final bh in rawData.boilerHouses) {
        if (bh.id == editingId) {
          existing = bh;
          break;
        }
      }
      if (existing == null) {
        edCtrl.clearBuildingDraft();
        edCtrl.exitEditor();
        return;
      }

      if (!_draftIsCurrent(existing.updatedAt,
          _geometrySignature(existing.latitude, existing.longitude, existing.additionalData),
          () => _startDraw3DBoilerBuilding(existingBoilerHouse: existing))) {
        return;
      }

      final mergedAdditional = <String, dynamic>{
        if (existing.additionalData != null) ...existing.additionalData!,
        kBoilerBuildingPolygonKey: serializedPoly,
        kBoilerBuildingHeightMKey: heightM,
        'building_footprint_source': 'manual',
        'building_footprint_checked': true,
      };

      final update = BoilerHouseUpdate(
        address: existing.address,
        managementCompanyId: existing.managementCompanyId,
        latitude: centroid.latitude,
        longitude: centroid.longitude,
        siteNumber: existing.siteNumber,
        siteManager: existing.siteManager,
        siteManagerId: existing.siteManagerId,
        totalBoilersCount: existing.totalBoilersCount,
        additionalData: mergedAdditional,
      );
      try {
        final buildingId = existing.id;
        final baseVersion = _buildingBaseVersion;
        final repo = ref.read(syncRepositoryProvider);
        final service = ref.read(boilerHouseServiceProvider);
        final outcome = await offlineAwareWrite(
          isOffline: ref.read(isOfflineProvider),
          canEditOffline: ref.read(canEditOfflineProvider),
          online: () async {
            await service.updateBoilerHouse(
              buildingId,
              update,
              ifUnmodifiedSince: baseVersion,
            );
          },
          offline: () => repo.applyBuildingFootprint(
            isHouse: false,
            id: buildingId,
            center: centroid,
            additionalData: mergedAdditional,
            offlineUpdate: update.toJson(),
            baseVersion: baseVersion,
          ),
        );
        _autoDetectedBuildingPolygons.remove(existing.id);
        _autoDetectedBuildingHeightsM.remove(existing.id);
        _buildingFootprintAttemptedCoords.remove(existing.id);
        edCtrl.clearBuildingDraft();
        edCtrl.exitEditor();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                outcome == WriteOutcome.queued
                    ? '3D-контур котельной сохранён локально (офлайн)'
                    : '3D-контур котельной сохранён',
              ),
              backgroundColor: AppTheme.green(context),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Ошибка сохранения 3D-контура: $e'),
              backgroundColor: AppTheme.red(context),
            ),
          );
        }
      }
      return;
    }

    // Создание новой 3D-котельной
    final perms = ref.read(permissionStateProvider);
    if (!perms.hasPermission(PermissionKey.boilerHouseCreate)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Нет прав на создание котельных'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }

    final initialAdditional = <String, dynamic>{
      kBoilerBuildingPolygonKey: serializedPoly,
      kBoilerBuildingHeightMKey: heightM,
      'building_footprint_source': 'manual',
      'building_footprint_checked': true,
    };
    final result = await showDialog<BoilerHouseResponse>(
      context: context,
      builder: (context) => BoilerHouseFormDialog(
        position: centroid,
        initialAdditionalData: initialAdditional,
      ),
    );
    if (result != null) {
      edCtrl.clearBuildingDraft();
      edCtrl.exitEditor();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('3D-котельная добавлена на карту'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    }
  }

  void _startRealRouteFromSchematic(SchematicConnectionHit hit) {
    final mode = _defaultAimMode();
    final data = ref.read(mapDataProvider);
    setState(() {
      _isMenuOpen = false;
      _tappedItem = null;
      _tappedPosition = null;
      _selectedSegmentUuid = null;
      _selectedNodeUuid = null;
      _hoveredSegmentUuid = null;
      _hoveredBoilerHouseId = null;
      _hoveredHouseId = null;
      _selectedSchematicHit = null;
      _selectedTemporaryRepairIncident = null;
    });
    _collapseSheet();
    final ring = cachedBuildingPolygon(hit.boilerHouse.additionalData) ??
        _autoDetectedBuildingPolygons[hit.boilerHouse.id];
    ref.read(networkEditorProvider.notifier).startFromBoilerHouse(
          hit.boilerHouse,
          exitPoint: ring == null ? null : projectPointOntoPolyline(
            LatLng(hit.location.latitude, hit.location.longitude), [...ring, ring.first]).point,
          existingNodes: data.networkNodes,
          initialAimMode: mode,
        );
    final mid = LatLng(
      (hit.boilerHouse.latitude + hit.location.latitude) / 2,
      (hit.boilerHouse.longitude + hit.location.longitude) / 2,
    );
    if (_currentMapZoom < 15.5) {
      _animateCameraTo(mid, 16.0);
    }
    if (mode == AimInputMode.centerCrosshair) {
      try {
        _updateEditorCrosshairSnap(_mapController.camera);
      } catch (_) {}
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 3),
        content: Text(
          'Старт от «${boilerHouseDisplayTitle(hit.boilerHouse)}» — кликайте повороты до «${hit.location.name}»',
        ),
      ),
    );
  }

  void _handleStartBranchFromSegmentEdge(
    PipeSegmentModel targetSegment,
    LatLng cutPoint,
  ) {
    final started = ref
        .read(networkEditorProvider.notifier)
        .startBranchFromSegmentEdge(targetSegment: targetSegment, cutPoint: cutPoint);
    if (!mounted || !started) return;
    HapticFeedback.mediumImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        duration: Duration(seconds: 2),
        content: Text('Точка врезки отмечена — ведите ветку дальше (Esc отменит без разреза)'),
      ),
    );
  }

  Future<void> _handleCompleteSegmentToSnap(SnapTarget snap) async {
    final data = ref.read(mapDataProvider);
    final res = await ref.read(networkEditorProvider.notifier).completeSegmentToSnap(
          endSnap: snap,
          existingNodes: data.networkNodes,
          existingSegments: data.pipeSegments,
        );
    if (!mounted) return;
    if (res == null) {
      final err = ref.read(networkEditorProvider).errorMessage;
      if (err != null && err.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
      return;
    }
    HapticFeedback.mediumImpact();
    final msg = res.closedRing
        ? (res.insertedTee
            ? 'Тройник врезан и кольцо замкнуто!'
            : 'Кольцо замкнуто к ${res.endNode.displayName}!')
        : (res.insertedTee
            ? 'Тройник врезан, участок сохранён'
            : 'Участок соединён с ${res.endNode.displayName}');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(duration: const Duration(seconds: 2), content: Text(msg)),
    );
    // Сразу автоматически открываем шторку задания свойств завершённого участка
    setState(() => _selectedSegmentUuid = res.savedSegment.localUuid);
    await _openSegmentSheet(
      res.savedSegment,
      explicitEndNode: res.endNode,
    );
  }

  Future<void> _onEditorCommitJunctionAndSwitchPipe() async {
    final edState = ref.read(networkEditorProvider);
    final edCtrl = ref.read(networkEditorProvider.notifier);
    final data = ref.read(mapDataProvider);
    final fallbackEnd = edState.aimMode == AimInputMode.centerCrosshair
        ? (edState.aimCoordinate ?? _mapController.camera.center)
        : null;

    final res = await edCtrl.commitJunctionAndContinue(
      existingNodes: data.networkNodes,
      junctionType: NetworkNodeType.junction,
      fallbackEndPoint: fallbackEnd,
    );
    if (!mounted) return;
    if (res == null) {
      final err = ref.read(networkEditorProvider).errorMessage;
      if (err != null && err.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
      return;
    }
    HapticFeedback.mediumImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text(
          '${res.junctionNode.displayName} сохранён — выберите следующую трубу и ведите дальше',
        ),
      ),
    );
  }

  void _continueSegmentFromEnd(PipeSegmentModel seg) {
    final allNodes = ref.read(mapDataProvider).networkNodes;
    NetworkNodeModel? endNode;
    for (final n in allNodes) {
      if (n.localUuid == seg.endNodeLocalUuid ||
          (seg.endNodeId != null && n.backendId == seg.endNodeId)) {
        endNode = n;
        break;
      }
    }
    if (endNode == null) return;
    final mode = _defaultAimMode();
    final edCtrl = ref.read(networkEditorProvider.notifier);
    setState(() {
      _selectedSegmentUuid = null;
      _selectedNodeUuid = null;
      _hoveredSegmentUuid = null;
      _hoveredBoilerHouseId = null;
      _hoveredHouseId = null;
      _tappedItem = null;
      _tappedPosition = null;
    });
    _collapseSheet();
    edCtrl.enterEditor(initialAimMode: mode);
    edCtrl.startContinueFromNode(endNode, templateSegment: seg);
    if (mode == AimInputMode.centerCrosshair) {
      try {
        _updateEditorCrosshairSnap(_mapController.camera);
      } catch (_) {}
    }
  }

  void _onMapTap(TapPosition tapPosition, LatLng latLng) {
    if (_isMenuOpen) {
      _closeMenu();
      return;
    }

    final editorState = ref.read(networkEditorProvider);
    final editorCtrl = ref.read(networkEditorProvider.notifier);
    final canReadNetwork = ref.read(currentOrganizationFunctionProvider).hasRso && ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.heatingNetworkRead);
    final data = _visibleMapData;
    final camera = _mapController.camera;
    final tapPt = tapPosition.relative ??
        (() {
          final p = camera.latLngToScreenPoint(latLng);
          return Offset(p.x, p.y);
        })();

    // Обработка тапов в активном «Режиме конструктора сетей»
    if (editorState.isActive) {
      if (editorState.tool == NetworkEditorTool.drawSegment &&
          editorState.aimMode == AimInputMode.directTap) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final isDoubleTap = _lastEditorTapScreenPt != null &&
            (nowMs - _lastEditorTapMs) <= 340 &&
            (tapPt - _lastEditorTapScreenPt!).distance <= 14.0;
        _lastEditorTapMs = nowMs;
        _lastEditorTapScreenPt = tapPt;

        if (isDoubleTap && editorState.draftPoints.length >= 2) {
          _lastEditorTapScreenPt = null;
          _onEditorFinishSegment();
          return;
        }

        final visibleSegs = _selectedBoilerHouse == null
            ? data.pipeSegments
            : data.pipeSegments
                .where((s) => s.boilerHouseId == null || s.boilerHouseId == _selectedBoilerHouse!.id)
                .toList();
        final snap = _networkSnap(tapPt, camera, data, visibleSegs);
        final effectiveSnap = (snap != null &&
                (editorState.draftPoints.isEmpty || _canSnapCloseDraft(editorState, snap)))
            ? snap
            : null;
        if (effectiveSnap != null) HapticFeedback.selectionClick();
        final resolved = _resolveDrawGeoPoint(
          rawScreenPt: tapPt,
          rawGeoPt: latLng,
          snap: effectiveSnap,
          edState: editorState,
          camera: camera,
        );
        final hint = effectiveSnap != null
            ? computeSnapActionHint(
                snap: effectiveSnap,
                hasDraftStart: editorState.draftPoints.isNotEmpty,
                startNode: editorState.startNode,
                startSnap: editorState.startSnap,
                existingNodes: data.networkNodes,
                existingSegments: data.pipeSegments,
              )
            : null;
        editorCtrl.updateAim(
          resolved.point,
          effectiveSnap,
          actionHint: hint,
          orthoAngleDeg: resolved.angleDeg,
        );

        if (editorState.draftPoints.isEmpty) {
          if (effectiveSnap?.kind == SnapTargetKind.segmentEdge &&
              effectiveSnap?.segment != null) {
            _handleStartBranchFromSegmentEdge(effectiveSnap!.segment!, effectiveSnap.point);
          } else {
            editorCtrl.addDrawPoint(resolved.point, effectiveSnap, data.networkNodes);
          }
          return;
        }

        // Есть старт: клик по захваченному магнитом узлу / котельной / дому / участку сразу замыкает или врезает тройник
        if (effectiveSnap != null) {
          _handleCompleteSegmentToSnap(effectiveSnap);
          return;
        }

        editorCtrl.addDrawPoint(resolved.point, null, data.networkNodes);
        return;
      }

      if (editorState.isDrawingAny3DBuilding &&
          editorState.aimMode == AimInputMode.directTap) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final isDoubleTap = _lastEditorTapScreenPt != null &&
            (nowMs - _lastEditorTapMs) <= 340 &&
            (tapPt - _lastEditorTapScreenPt!).distance <= 14.0;
        _lastEditorTapMs = nowMs;
        _lastEditorTapScreenPt = tapPt;

        // Если черновик пуст и пользователь кликнул по существующему 3D-объекту —
        // сразу открываем его для живой подгонки углов, положения и высоты 1-в-1!
        if (editorState.draftBuildingPoints.isEmpty) {
          final existing = _buildingLayerKey.currentState?.hitTestBuilding(tapPt);
          final perms = ref.read(permissionStateProvider);
          if (editorState.tool == NetworkEditorTool.drawBoilerBuilding &&
              editorState.editingBuildingBoilerHouseId == null &&
              existing?.boilerHouse != null && perms.hasPermission(PermissionKey.boilerHouseUpdate)) {
            HapticFeedback.selectionClick();
            _startDraw3DBoilerBuilding(existingBoilerHouse: existing!.boilerHouse);
            return;
          }
          if (editorState.tool == NetworkEditorTool.drawHouseBuilding &&
              editorState.editingBuildingHouseId == null &&
              existing?.house != null && perms.hasPermission(PermissionKey.savedLocationUpdate)) {
            HapticFeedback.selectionClick();
            _startDraw3DHouseBuilding(existingHouse: existing!.house);
            return;
          }
        }

        if (isDoubleTap && editorState.draftBuildingPoints.length >= 3) {
          _lastEditorTapScreenPt = null;
          editorCtrl.closeBuildingContour();
          return;
        }

        // Когда контур уже замкнут (загруженный или автоподобранный OSM-полигон),
        // правка формы идёт через перетаскиваемые углы и «+» на стенах.
        // Пока пользователь обводит здание с нуля — можно ставить сколько угодно углов (4, 5, 6, 7...).
        if (editorState.isBuildingContourClosed &&
            editorState.draftBuildingPoints.length >= 3) {
          return;
        }

        // Клик по первому углу при >= 3 точках замыкает полигон для точной подгонки.
        if (editorState.draftBuildingPoints.length >= 3) {
          final firstPt = _projectLatLng(camera, editorState.draftBuildingPoints.first);
          if ((tapPt - firstPt).distance <= 16.0) {
            HapticFeedback.mediumImpact();
            editorCtrl.closeBuildingContour();
            return;
          }
        }

        final resolved = _resolveDrawGeoPoint(
          rawScreenPt: tapPt,
          rawGeoPt: latLng,
          snap: null,
          edState: editorState,
          camera: camera,
        );
        HapticFeedback.selectionClick();
        editorCtrl.addBuildingVertex(resolved.point);
        return;
      }

      if (editorState.tool == NetworkEditorTool.placeChamber &&
          editorState.aimMode == AimInputMode.directTap) {
        _placeChamberAt(latLng);
        return;
      }

      if (editorState.tool == NetworkEditorTool.splitScissors) {
        if (editorState.editingSegment == null) {
          final hits = hitTestNetworkAtScreenPoint(
            tapScreenPoint: tapPt,
            project: (p) {
              final sp = camera.latLngToScreenPoint(p);
              return Offset(sp.x, sp.y);
            },
            nodes: const [],
            segments: data.pipeSegments,
          );
          if (hits.isNotEmpty && hits.first.segment != null) {
            HapticFeedback.selectionClick();
            editorCtrl.startScissors(hits.first.segment!);
          }
          return;
        }
        if (editorState.aimMode == AimInputMode.directTap) {
          final ok = editorCtrl.addScissorsCutPoint(latLng);
          if (ok) HapticFeedback.selectionClick();
          return;
        }
        return;
      }

      if (editorState.tool == NetworkEditorTool.editVertices ||
          editorState.aimMode == AimInputMode.centerCrosshair) {
        return;
      }
    }

    // Приоритет котельной / 3D-дома + Hit-testing ГИС тепловых сетей (буфер 26 pt по линиям, 22 pt по узлам)
    final hit = _buildingLayerKey.currentState?.hitTestBuilding(tapPt,
        fallbackRadiusPt: camera.zoom < 14 ? 9 : 0);
    final hitBoiler = hit?.boilerHouse;
    final hitHouse = hit?.house;

    if (canReadNetwork && (data.pipeSegments.isNotEmpty || data.networkNodes.isNotEmpty)) {
      final visibleNodes = _selectedBoilerHouse == null
          ? data.networkNodes
          : data.networkNodes
              .where((n) => n.boilerHouseId == null || n.boilerHouseId == _selectedBoilerHouse!.id)
              .toList();
      final visibleSegs = (_selectedBoilerHouse == null
              ? data.pipeSegments
              : data.pipeSegments
                  .where((s) => s.boilerHouseId == null || s.boilerHouseId == _selectedBoilerHouse!.id))
          .where((s) => s.contour.matchesFilter(_networkContourFilter))
          .toList();

      final rawHits = hitTestNetworkAtScreenPoint(
        tapScreenPoint: tapPt,
        project: (p) {
          final sp = camera.latLngToScreenPoint(p);
          return Offset(sp.x, sp.y);
        },
        nodes: visibleNodes,
        segments: visibleSegs,
      );

      if (hitBoiler != null) {
        // Не дублируем «Узел котельной» рядом с самой котельной
        final overlappingHits = rawHits.where((h) {
          if (h.kind == NetworkHitKind.node &&
              h.node?.nodeType == NetworkNodeType.boilerHouse &&
              h.node?.boilerHouseId == hitBoiler.id) {
            return false;
          }
          return true;
        }).toList();
        if (overlappingHits.isEmpty) {
          _onBoilerHouseMarkerTap(hitBoiler);
        } else {
          _showNetworkHitDisambiguationMenu(
            overlappingHits,
            priorityBoilerHouse: hitBoiler,
          );
        }
        return;
      }

      if (hitHouse != null) {
        final overlapping = rawHits.where((h) =>
            h.node?.nodeType != NetworkNodeType.buildingEntry ||
            h.node?.locationId != hitHouse.id).toList();
        if (overlapping.isEmpty) {
          _onLocationMarkerTap(hitHouse);
        } else {
          _showNetworkHitDisambiguationMenu(overlapping, priorityHouse: hitHouse);
        }
        return;
      }

      if (rawHits.length == 1) {
        final single = rawHits.first;
        // Если попали точно в NetworkNode типа boiler_house — открываем мини-карточку котельной
        if (single.kind == NetworkHitKind.node &&
            single.node?.nodeType == NetworkNodeType.boilerHouse) {
          final matchedBh = _resolveBoilerHouseById(
            single.node!.boilerHouseId,
            data.boilerHouses,
          );
          if (matchedBh != null) {
            _onBoilerHouseMarkerTap(matchedBh);
            return;
          }
        }
        _selectNetworkHit(single);
        return;
      } else if (rawHits.length > 1) {
        // Если среди наложенных узлов есть узел котельной — ставим саму котельную первой
        BoilerHouseResponse? embeddedBh;
        for (final h in rawHits) {
          if (h.kind == NetworkHitKind.node &&
              h.node?.nodeType == NetworkNodeType.boilerHouse) {
            embeddedBh = _resolveBoilerHouseById(
              h.node!.boilerHouseId,
              data.boilerHouses,
            );
            if (embeddedBh != null) break;
          }
        }
        final filteredHits = embeddedBh == null
            ? rawHits
            : rawHits
                .where((h) => !(h.kind == NetworkHitKind.node &&
                    h.node?.nodeType == NetworkNodeType.boilerHouse &&
                    h.node?.boilerHouseId == embeddedBh!.id))
                .toList();
        if (embeddedBh != null && filteredHits.isEmpty) {
          _onBoilerHouseMarkerTap(embeddedBh);
        } else {
          _showNetworkHitDisambiguationMenu(
            filteredHits,
            priorityBoilerHouse: embeddedBh,
          );
        }
        return;
      }
    } else if (hitBoiler != null) {
      _onBoilerHouseMarkerTap(hitBoiler);
      return;
    }

    if (hitHouse != null) {
      _onLocationMarkerTap(hitHouse);
      return;
    }

    // Если не попали в котельную или реальный сегмент — проверяем клик по старой схематической прямой «Котельная → Дом»
    final schematicHit = hitTestSchematicLinesAtScreenPoint(
      tapScreenPoint: tapPt,
      project: (p) => _projectLatLng(camera, p),
      boilerHouses: data.boilerHouses,
      locations: data.locations,
      connectedLocationIds: data.connectedLocationIds,
      filterBoilerHouseId: _selectedBoilerHouse?.id,
    );
    if (schematicHit != null) {
      HapticFeedback.selectionClick();
      _collapseSheet();
      setState(() {
        _tappedItem = null;
        _tappedPosition = null;
        _selectedSegmentUuid = null;
        _selectedNodeUuid = null;
        _hoveredSegmentUuid = null;
        _selectedSchematicHit = schematicHit;
        _selectedTemporaryRepairIncident = null;
      });
      return;
    }

    if (_selectedSegmentUuid != null ||
        _selectedNodeUuid != null ||
        _selectedSchematicHit != null ||
        _selectedTemporaryRepairIncident != null) {
      setState(() {
        _selectedSegmentUuid = null;
        _selectedNodeUuid = null;
        _selectedSchematicHit = null;
        _selectedTemporaryRepairIncident = null;
      });
      return;
    }

    if (_tappedItem != null) {
      _dismissPopup();
    } else if (!editorState.isActive) {
      _toggleSheet();
    }
  }

  void _selectNetworkHit(NetworkHitCandidate hit) {
    HapticFeedback.selectionClick();
    _collapseSheet();
    if (hit.kind == NetworkHitKind.node && hit.node != null) {
      setState(() {
        _tappedItem = null;
        _tappedPosition = null;
        _selectedSegmentUuid = null;
        _selectedSchematicHit = null;
        _selectedTemporaryRepairIncident = null;
        _selectedNodeUuid = hit.node!.localUuid;
      });
      _openNodeSheet(hit.node!);
    } else if (hit.kind == NetworkHitKind.segment && hit.segment != null) {
      // Шаг 1 двухшагового UX: выделяем участок и показываем компактный квадратик-превью
      setState(() {
        _tappedItem = null;
        _tappedPosition = null;
        _selectedNodeUuid = null;
        _hoveredSegmentUuid = null;
        _selectedSchematicHit = null;
        _selectedTemporaryRepairIncident = null;
        _selectedSegmentUuid = hit.segment!.localUuid;
      });
    }
  }

  Future<void> _showNetworkHitDisambiguationMenu(
    List<NetworkHitCandidate> hits, {
    BoilerHouseResponse? priorityBoilerHouse,
    SavedLocationResponse? priorityHouse,
  }) async {
    HapticFeedback.selectionClick();
    final chosen = await showModalBottomSheet<Object>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return Container(
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          child: SafeArea(
            top: false,
            child: ListView(
              shrinkWrap: true,
              children: [
                Text(
                  priorityBoilerHouse != null || priorityHouse != null
                      ? 'Выберите объект на карте'
                      : 'Выберите объект теплосети',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                if (priorityBoilerHouse != null)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      Icons.factory_rounded,
                      color: AppTheme.orange(ctx),
                    ),
                    title: Text(
                      boilerHouseDisplayTitle(priorityBoilerHouse),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      '${priorityBoilerHouse.address} • мини-карточка котельной',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => Navigator.pop(ctx, priorityBoilerHouse),
                  ),
                if (priorityHouse != null)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.apartment_rounded),
                    title: Text(priorityHouse.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: const Text('Карточка дома'),
                    onTap: () => Navigator.pop(ctx, priorityHouse),
                  ),
                ...hits.map((h) {
                  if (h.kind == NetworkHitKind.node && h.node != null) {
                    final n = h.node!;
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.crop_square_rounded),
                      title: Text(n.displayName),
                      subtitle: Text(n.nodeType.title),
                      onTap: () => Navigator.pop(ctx, h),
                    );
                  }
                  final s = h.segment!;
                  final swatchColor = resolveNormalPipeColor(s, _networkColorMode);
                  return ListTile(
                    dense: true,
                    leading: Container(
                      width: 24,
                      height: 6,
                      decoration: BoxDecoration(
                        color: swatchColor,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    title: Text(s.name?.isNotEmpty == true ? s.name! : s.shortMapLabel),
                    subtitle: Text(
                      '${s.shortMapLabel} • ${PipeSegmentModel.formatLengthMeters(s.effectiveLengthM)} м${s.isManualLength ? ' (вруч.)' : ''} • ${s.layingMethod.shortTitle}',
                    ),
                    onTap: () => Navigator.pop(ctx, h),
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;
    if (chosen is BoilerHouseResponse) {
      _onBoilerHouseMarkerTap(chosen);
    } else if (chosen is SavedLocationResponse) {
      _onLocationMarkerTap(chosen);
    } else if (chosen is NetworkHitCandidate) {
      _selectNetworkHit(chosen);
    }
  }

  Future<void> _onEditorAddPointAtCrosshair() async {
    final edState = ref.read(networkEditorProvider);
    final edCtrl = ref.read(networkEditorProvider.notifier);
    final camera = _mapController.camera;
    final data = ref.read(mapDataProvider);
    final targetPt = edState.aimCoordinate ?? camera.center;

    if (edState.isDrawingAny3DBuilding) {
      if (edState.isBuildingContourClosed) return;
      HapticFeedback.selectionClick();
      edCtrl.addBuildingVertex(targetPt);
      return;
    }

    if (edState.tool == NetworkEditorTool.splitScissors) {
      final ok = edCtrl.addScissorsCutPoint(targetPt);
      if (ok) HapticFeedback.selectionClick();
      return;
    }

    HapticFeedback.selectionClick();
    if (edState.draftPoints.isEmpty &&
        edState.currentSnap?.kind == SnapTargetKind.segmentEdge &&
        edState.currentSnap?.segment != null) {
      _handleStartBranchFromSegmentEdge(
        edState.currentSnap!.segment!,
        edState.currentSnap!.point,
      );
      return;
    }
    edCtrl.addDrawPoint(targetPt, edState.currentSnap, data.networkNodes);
  }

  Future<void> _onEditorFinishSegment() async {
    final edState = ref.read(networkEditorProvider);
    final edCtrl = ref.read(networkEditorProvider.notifier);
    final data = ref.read(mapDataProvider);
    final camera = _mapController.camera;

    final endSnap = edState.aimMode == AimInputMode.centerCrosshair ? edState.currentSnap : null;
    if (endSnap != null && endSnap.kind == SnapTargetKind.segmentEdge) {
      await _handleCompleteSegmentToSnap(endSnap);
      return;
    }
    final fallbackEnd = edState.aimMode == AimInputMode.centerCrosshair
        ? (edState.aimCoordinate ?? camera.center)
        : null;

    // Проверяем трассу ДО выбора типа узла: иначе после выбора ничего не происходило
    // (ошибка «слишком короткий участок» терялась), и казалось, что выбрать ничего нельзя.
    final effectivePts = List<LatLng>.from(edState.draftPoints);
    final endPt = endSnap?.point ?? fallbackEnd;
    if (endPt != null &&
        (effectivePts.isEmpty || haversineDistanceM(effectivePts.last, endPt) >= 0.3)) {
      effectivePts.add(endPt);
    }
    if (effectivePts.length < 2 || calculatePolylineLengthM(effectivePts) < 0.3) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            edState.draftPoints.isEmpty
                ? 'Сначала поставьте начальную точку трассы'
                : 'Поставьте ещё хотя бы одну точку трассы, затем нажмите «Завершить»',
          ),
        ),
      );
      return;
    }

    NetworkNodeType? chosenEndType;
    if (endSnap?.node != null) {
      chosenEndType = endSnap!.node!.nodeType;
    } else if (endSnap?.boilerHouse != null) {
      chosenEndType = NetworkNodeType.boilerHouse;
    } else if (endSnap?.location != null) {
      chosenEndType = NetworkNodeType.buildingEntry;
    } else {
      setState(() => _isSegmentSheetOpen = true);
      try {
        chosenEndType = await showSegmentEndNodePicker(context);
      } finally {
        if (mounted) setState(() => _isSegmentSheetOpen = false);
      }
      if (chosenEndType == null || !mounted) return;
    }

    final draft = edCtrl.buildFinishedSegmentDraft(
      endNodeType: chosenEndType,
      existingNodes: data.networkNodes,
      endSnap: endSnap,
      fallbackEndPoint: fallbackEnd,
    );
    if (!mounted) return;
    if (draft == null) {
      final err = ref.read(networkEditorProvider).errorMessage;
      if (err != null && err.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
      return;
    }

    await _openSegmentSheet(
      draft.segment,
      isNew: true,
      upsertNodes: draft.newlyCreatedNodes,
      explicitEndNode: draft.endNode,
      pendingStartEdgeCut: draft.pendingStartEdgeCut,
    );
  }

  Future<void> _placeChamberAt(LatLng point) async {
    final data = ref.read(mapDataProvider);
    final node = await ref.read(networkEditorProvider.notifier).placeStandaloneChamber(
          point: point,
          existingNodes: data.networkNodes,
          boilerHouseId: _selectedBoilerHouse?.id,
        );
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    await _openNodeSheet(node);
  }

  Future<void> _executeScissorsSplit() async {
    final res = await ref.read(networkEditorProvider.notifier).executeScissorsSplit();
    if (res == null || !mounted || res.createdSegments.isEmpty) return;
    HapticFeedback.mediumImpact();
    // При разрезе на 3 части автоматически открываем средний ремонтный кусок!
    final focusSeg =
        res.createdSegments.length == 3 ? res.createdSegments[1] : res.createdSegments.last;
    setState(() => _selectedSegmentUuid = focusSeg.localUuid);
    await _openSegmentSheet(focusSeg);
  }

  Future<void> _openSegmentSheet(
    PipeSegmentModel seg, {
    bool isNew = false,
    List<NetworkNodeModel> upsertNodes = const [],
    NetworkNodeModel? explicitEndNode,
    PendingEdgeCut? pendingStartEdgeCut,
  }) async {
    final canWrite = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.heatingNetworkWrite);
    final canCreateIncident = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.incidentCreate);
    final edState = ref.read(networkEditorProvider);
    final edCtrl = ref.read(networkEditorProvider.notifier);

    final activeClampsCount = seg.backendId == null
        ? 0
        : ref
            .read(mapDataProvider)
            .incidents
            .where((i) => i.hasActiveTemporaryRepair && i.pipeSegmentId == seg.backendId)
            .length;

    setState(() => _isSegmentSheetOpen = true);
    PipeSegmentSheetResult? result;
    try {
      result = await showModalBottomSheet<PipeSegmentSheetResult>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => PipeSegmentSheet(
          segment: seg,
          previousTemplate: edState.lastSavedTemplate,
          canWrite: canWrite,
          isNewSegment: isNew,
          activeTemporaryRepairsCount: activeClampsCount,
          onCreateIncidentHere: canCreateIncident && !isNew
              ? () => _openCreateIncidentFromSegment(seg)
              : null,
          onEditVertices: canWrite && !isNew
              ? () {
                  setState(() => _selectedSegmentUuid = null);
                  edCtrl.startEditVertices(seg);
                }
              : null,
          onStartScissors: canWrite && !isNew
              ? () {
                  setState(() => _selectedSegmentUuid = seg.localUuid);
                  edCtrl.startScissors(seg);
                }
              : null,
          onDelete: canWrite && !isNew
              ? () async {
                  await edCtrl.deleteSegment(seg);
                  if (mounted) {
                    setState(() => _selectedSegmentUuid = null);
                  }
                }
              : null,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSegmentSheetOpen = false);
      }
    }

    if (!mounted) return;
    if (result == null) {
      if (_selectedSegmentUuid == seg.localUuid) {
        setState(() => _selectedSegmentUuid = null);
      }
      return;
    }

    final saved = await edCtrl.saveSegmentAndNodes(
      segment: result.savedSegment,
      upsertNodes: upsertNodes,
      clearDrawing: isNew,
      pendingStartEdgeCut: pendingStartEdgeCut,
    );
    if (!mounted) return;
    setState(() => _selectedSegmentUuid = null);

    if (result.continueFromEnd) {
      NetworkNodeModel? endNode = explicitEndNode;
      if (endNode == null) {
        final allNodes = ref.read(mapDataProvider).networkNodes;
        for (final n in allNodes) {
          if (n.localUuid == saved.endNodeLocalUuid ||
              (saved.endNodeId != null && n.backendId == saved.endNodeId)) {
            endNode = n;
            break;
          }
        }
      }
      if (endNode != null) {
        _collapseSheet();
        if (!ref.read(networkEditorProvider).isActive) {
          edCtrl.enterEditor(initialAimMode: _defaultAimMode());
        }
        edCtrl.startContinueFromNode(
          endNode,
          templateSegment: saved,
          openBrushPicker: true,
        );
        if (ref.read(networkEditorProvider).aimMode == AimInputMode.centerCrosshair) {
          try {
            _updateEditorCrosshairSnap(_mapController.camera);
          } catch (_) {}
        }
      }
    }
  }

  Future<void> _openNodeSheet(NetworkNodeModel node) async {
    final canWrite = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.heatingNetworkWrite);
    final canCreateIncident = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.incidentCreate);
    final edCtrl = ref.read(networkEditorProvider.notifier);

    final mapDataNow = ref.read(mapDataProvider);
    final adjacentSegs = mapDataNow.pipeSegments.where((s) {
      if (s.isDeleted) return false;
      final matchStart = s.startNodeLocalUuid == node.localUuid ||
          (node.backendId != null && s.startNodeId == node.backendId);
      final matchEnd = s.endNodeLocalUuid == node.localUuid ||
          (node.backendId != null && s.endNodeId == node.backendId);
      return matchStart || matchEnd;
    }).toList();

    final result = await showModalBottomSheet<NetworkNodeSheetResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => NetworkNodeSheet(
        node: node,
        canWrite: canWrite,
        adjacentSegments: adjacentSegs,
        allNodes: mapDataNow.networkNodes,
        onCreateIncidentHere: canCreateIncident
            ? () => _openCreateIncidentFromNode(node)
            : null,
        onDelete: canWrite
            ? () async {
                try {
                  final segs = ref.read(mapDataProvider).pipeSegments;
                  await edCtrl.deleteNode(node, segs);
                  if (mounted) setState(() => _selectedNodeUuid = null);
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(e.toString().replaceFirst('Bad state: ', ''))),
                    );
                  }
                }
              }
            : null,
      ),
    );

    if (!mounted) return;
    setState(() => _selectedNodeUuid = null);
    if (result == null) return;

    final saved = await edCtrl.saveNode(result.savedNode);
    if (result.continueFromHere && mounted) {
      _collapseSheet();
      if (!ref.read(networkEditorProvider).isActive) {
        edCtrl.enterEditor(initialAimMode: _defaultAimMode());
      }
      edCtrl.startContinueFromNode(saved);
      if (ref.read(networkEditorProvider).aimMode == AimInputMode.centerCrosshair) {
        try {
          _updateEditorCrosshairSnap(_mapController.camera);
        } catch (_) {}
      }
    }
  }

  /// Переход из шторки участка теплотрассы к созданию инцидента с автоподбором
  /// затронутых домов вниз по графу теплосети.
  void _openCreateIncidentFromSegment(PipeSegmentModel seg) {
    final mid = polylineMidpoint(seg.coordinates);
    final defaultTitle = seg.contour == PipeContour.dhw
        ? 'Отключение ГВС (порыв на теплотрассе)'
        : 'Порыв на теплотрассе';
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => IncidentFormScreen(
          presetTitle: defaultTitle,
          presetBoilerHouseId: seg.boilerHouseId,
          presetPipeSegmentId: seg.backendId,
          presetPipeSegmentLocalUuid: seg.localUuid,
          presetContour: seg.contour,
          presetDefectLatitude: mid?.latitude,
          presetDefectLongitude: mid?.longitude,
          autoPickDownstream: true,
        ),
      ),
    );
  }

  /// Переход из шторки узла / ТК к созданию инцидента с автоподбором домов по графу.
  void _openCreateIncidentFromNode(NetworkNodeModel node) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => IncidentFormScreen(
          presetTitle: 'Авария в тепловой камере',
          presetBoilerHouseId: node.boilerHouseId,
          presetNetworkNodeId: node.backendId,
          presetNetworkNodeLocalUuid: node.localUuid,
          presetDefectLatitude: node.latitude,
          presetDefectLongitude: node.longitude,
          autoPickDownstream: true,
        ),
      ),
    );
  }

  /// Фокус карты на конкретном участке теплосети (переход из отчёта аварийности).
  void _focusNetworkSegmentById(int segmentId) {
    final segs = ref.read(mapDataProvider).pipeSegments;
    PipeSegmentModel? target;
    for (final s in segs) {
      if (!s.isDeleted && s.backendId == segmentId) {
        target = s;
        break;
      }
    }
    if (target == null) return;
    final mid = polylineMidpoint(target.coordinates);
    setState(() {
      _selectedSegmentUuid = target!.localUuid;
      _selectedNodeUuid = null;
    });
    if (mid != null) {
      _animateCameraTo(mid, 16.5);
    }
    _openSegmentSheet(target);
  }

  /// Радиус попадания по пину при долгом удержании, в пикселях экрана.
  /// Чуть больше самого маркера: палец закрывает пин, и требовать точного
  /// попадания в 28 px неудобно.
  static const double _longPressHitRadius = 26;

  /// Ищет пин под точкой удержания.
  ///
  /// Нужно потому, что в flutter_map маркеры — дети карты, и
  /// `MapOptions.onLongPress` забирает жест раньше, чем до него доходит
  /// `GestureDetector` внутри маркера. Поэтому попадание в пин считаем
  /// сами: переводим координаты объектов в точки экрана и берём
  /// ближайший в радиусе.
  Object? _objectUnderPoint(Offset screenPoint) {
    final hit = _buildingLayerKey.currentState?.hitTestBuilding(
        screenPoint, fallbackRadiusPt: _longPressHitRadius);
    return hit?.house ?? hit?.boilerHouse;
  }

  Future<void> _onMapLongPress(TapPosition tapPosition, LatLng point) async {
    if (ref.read(networkEditorProvider).isActive) return;
    // Удержание на пине — приблизиться к нему, а не создавать объект.
    //
    // relative, а не global: latLngToScreenPoint возвращает координаты
    // внутри виджета карты, а карта занимает не весь экран (сверху
    // панель, снизу лист) — с global радиус попадания съехал бы.
    final hit = _objectUnderPoint(tapPosition.relative ?? tapPosition.global);
    if (hit is SavedLocationResponse) {
      _onLocationMarkerLongPress(hit);
      return;
    }
    if (hit is BoilerHouseResponse) {
      _onBoilerHouseMarkerLongPress(hit);
      return;
    }

    final perms = ref.read(permissionStateProvider);
    final hasRso = ref.read(currentOrganizationFunctionProvider).hasRso;
    if (hasRso && _selectedBoilerHouse == null) {
      // Create Boiler House
      if (!perms.hasPermission(PermissionKey.boilerHouseCreate)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: const Text('Нет прав на создание котельных'), backgroundColor: AppTheme.red(context)),
          );
        }
        return;
      }
      final result = await showDialog<BoilerHouseResponse>(
        context: context,
        builder: (context) => BoilerHouseFormDialog(position: point),
      );
      
      if (result != null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Котельная успешно добавлена')),
          );
        }
      }
    } else {
      // Create House (linked to selected Boiler House or standalone in UK-only mode)
      if (!perms.hasPermission(PermissionKey.savedLocationCreate)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: const Text('Нет прав на создание адресов'), backgroundColor: AppTheme.red(context)),
          );
        }
        return;
      }
      final result = await showDialog<SavedLocationResponse>(
        context: context,
        builder: (context) => HouseFormDialog(
          position: point,
          boilerHouseId: hasRso ? (_selectedBoilerHouse?.id ?? 0) : 0,
        ),
      );
      
      if (result != null && mounted) {
        final offBalance = result.isOffBalanceFor(
          isRsoOnly: ref.read(currentOrganizationFunctionProvider).isRsoOnly,
        );
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(offBalance
              ? 'Дом добавлен в «Снятые с баланса»'
              : 'Дом успешно добавлен')),
        );
        if (!offBalance) _showHouseDetailSheet(result);
      }
    }
  }

  static const double _sheetCollapsedSize = 0.0;

  void _toggleSheet() {
    if (!_sheetController.isAttached) return;
    if (_sheetController.size > 0.12) {
      _collapseSheet();
    } else {
      _expandSheet();
    }
  }

  void _collapseSheet() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_sheetController.isAttached && _sheetController.size > 0.01) {
      _sheetController.animateTo(
        _sheetCollapsedSize,
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _expandSheet() {
    if (_sheetController.isAttached) {
      _sheetController.animateTo(
        0.5,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _toggleMenu() {
    final willOpen = !_isMenuOpen;
    setState(() {
      _isMenuOpen = willOpen;
      if (willOpen) {
        _tappedItem = null;
        _tappedPosition = null;
      }
    });
    if (willOpen) {
      _collapseSheet();
    }
  }

  void _closeMenu() {
    if (!_isMenuOpen) return;
    setState(() => _isMenuOpen = false);
  }

  void _clearBoilerHouseFilter() {
    final restoredQuery = _savedBoilerHouseSearchQuery;
    _savedBoilerHouseSearchQuery = '';
    _searchController.text = restoredQuery;
    _searchController.selection = TextSelection.collapsed(
      offset: restoredQuery.length,
    );
    ref.read(mapSearchQueryProvider.notifier).update(restoredQuery);
    setState(() {
      _selectedBoilerHouse = null;
      _onlyHousesWithIncidents = false;
    });
    _resetSheetScrollToTop();
  }

  @override
  Widget build(BuildContext context) {
    // Инициализируем менеджер расписания для автообновления пинов
    ref.watch(incidentScheduleManagerProvider);

    final rawMapData = ref.watch(mapDataProvider);
    final mapData = _selectedBoilerHouse == null ? ref.watch(filteredMapDataProvider) : rawMapData;
    final sections = ref.watch(mapSectionsProvider);
    final editorState = ref.watch(networkEditorProvider);
    final permState = ref.watch(permissionStateProvider);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    final canReadNetwork =
        hasRso && permState.hasPermission(PermissionKey.heatingNetworkRead);
    final canReadTwin = hasRso && (permState.hasPermission(PermissionKey.boilerHouseRead) ||
        permState.hasPermission(PermissionKey.equipmentRead));
    final showLiveNetwork = canReadTwin && _liveNetworkTelemetryOverlay;
    if (showLiveNetwork) ref.watch(mapTelemetryRefreshProvider);
    final canWriteNetwork =
        hasRso && permState.hasPermission(PermissionKey.heatingNetworkWrite);
    final canEditBoilers = hasRso && (permState.hasPermission(PermissionKey.boilerHouseCreate) ||
        permState.hasPermission(PermissionKey.boilerHouseUpdate));
    final canEditHouses = permState.hasPermission(PermissionKey.savedLocationCreate) ||
        permState.hasPermission(PermissionKey.savedLocationUpdate);
    if (!hasRso && _selectedBoilerHouse != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedBoilerHouse != null) {
          _clearBoilerHouseFilter();
        }
      });
    }
    if (!hasRso &&
        editorState.isActive &&
        editorState.tool != NetworkEditorTool.drawHouseBuilding) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(networkEditorProvider.notifier).exitEditor();
        }
      });
    }
    if (permState.isLoaded &&
        !canWriteNetwork &&
        !_loggedMissingNetworkPerm &&
        !permState.permissions.containsKey(PermissionKey.heatingNetworkWrite)) {
      _loggedMissingNetworkPerm = true;
      debugPrint(
        '⚠️ [MapScreen] Кнопка «Редактор сетей» скрыта: сервер ${AppConstants.baseUrl} '
        'не вернул ключ heating_network.write (вероятно, клиент подключён к старому бэкенду без миграции 202612110001).',
      );
    }

    // Внутри выбранной котельной карта/трубы строятся по полному набору домов
    // этой котельной из rawMapData (с учётом тумблера «С инцидентами»), чтобы
    // ввод поискового запроса по домам не стирал котельную и трубы с карты.
    _selectedScope = !hasRso || _selectedBoilerHouse == null ? null
        : _computeHoverScopeForBoilerHouse(rawMapData, _selectedBoilerHouse!.id);
    var mapVisualData = _selectedScope == null
        ? mapData
        : rawMapData.copyWith(
            boilerHouses: rawMapData.boilerHouses
                .where((b) => b.id == _selectedBoilerHouse!.id)
                .toList(),
            locations: rawMapData.locations
                .where(
                  (loc) =>
                      _selectedScope!.houseIds.contains(loc.id) &&
                      (!_onlyHousesWithIncidents ||
                          rawMapData.locationIdsWithIncidents.contains(loc.id)),
                )
                .toList(),
          );

    // A house in an incident can be in the list without a real map point.
    if (mapVisualData.locations.any((h) => !hasHouseCoordinates(h.latitude, h.longitude))) {
      mapVisualData = mapVisualData.copyWith(locations: mapVisualData.locations
          .where((h) => hasHouseCoordinates(h.latitude, h.longitude)).toList());
    }
    _visibleMapData = mapVisualData;

    // Синхронизируем выбранную котельную с живыми данными Drift (обновление/удаление).
    if (_selectedBoilerHouse != null) {
      BoilerHouseResponse? freshSelected;
      for (final b in rawMapData.boilerHouses) {
        if (b.id == _selectedBoilerHouse!.id) {
          freshSelected = b;
          break;
        }
      }
      if (freshSelected != null) {
        _selectedBoilerHouse = freshSelected;
      } else if (!rawMapData.isLoading) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _selectedBoilerHouse != null) {
            _clearBoilerHouseFilter();
          }
        });
      }
    }


    final tileConfig = ref.watch(resolvedMapTileSourceProvider);

    final offlineTiles = ref.watch(isOfflineProvider);
    _chooseInitialArea(rawMapData, offlineTiles);
    if (!rawMapData.isLoading && !offlineTiles) {
      _scheduleFootprints();
    }

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          // 1. FlutterMap Layer (один RepaintBoundary на всю карту,
          // без лишнего внешнего GestureDetector и без перестроения на presence)
          Positioned.fill(
            child: Builder(builder: (context) {
              // Rebuild markers only when marker-RELEVANT data actually changed,
              // not on every MapDataState reference change. This prevents
              // rapid rebuilds from multiple WebSocket updates.
              final selectedBhId = _selectedBoilerHouse?.id;
              final brightness = Theme.of(context).brightness;
              final networkHash = Object.hash(_computeNetworkHash(mapVisualData), canReadNetwork, selectedBhId);
              final hoveredBoilerChanged = _cachedHoveredBoilerHouseId != _hoveredBoilerHouseId;
              final hoveredBoilerScope = _hoveredBoilerHouseId != null
                  ? _computeHoverScopeForBoilerHouse(mapVisualData, _hoveredBoilerHouseId!)
                  : null;
              final hoveredBoilerSegUuids =
                  hoveredBoilerScope?.segmentUuids ?? const <String>{};
              final hoveredBoilerNodeUuids =
                  hoveredBoilerScope?.nodeUuids ?? const <String>{};
              final hoveredConnectedHouseIds =
                  hoveredBoilerScope?.houseIds ?? const <int>{};
              final needsRebuild = _routesChanged(mapVisualData) ||
                  _cachedSelectedBhId != selectedBhId ||
                  _cachedHoveredBoilerHouseId != _hoveredBoilerHouseId ||
                  !identical(_cachedTappedItem, _tappedItem) ||
                  !_setsEqual(_cachedBhIncidentIds, mapVisualData.boilerHouseIdsWithIncidents) ||
                  !_setsEqual(_cachedLocIncidentIds, mapVisualData.locationIdsWithIncidents) ||
                  !_setsEqual(_cachedConnectedLocIds, mapVisualData.connectedLocationIds) ||
                  !_mapsEqual(_cachedBhColorStatuses, mapVisualData.boilerHouseColorStatuses) ||
                  !_mapsEqual(_cachedLocColorStatuses, mapVisualData.locationColorStatuses);
              if (needsRebuild) {
                _cachedMarkers = _buildMarkers(mapVisualData);
                _cachedPolylines = _buildPolylines(
                  mapVisualData,
                  hoverScope: hoveredBoilerScope,
                );
                _cachedSelectedBhId = selectedBhId;
                _cachedTappedItem = _tappedItem;
                _cachedBhIncidentIds = Set.of(mapVisualData.boilerHouseIdsWithIncidents);
                _cachedLocIncidentIds = Set.of(mapVisualData.locationIdsWithIncidents);
                _cachedConnectedLocIds = Set.of(mapVisualData.connectedLocationIds);
                _cachedBhColorStatuses = Map.of(mapVisualData.boilerHouseColorStatuses);
                _cachedLocColorStatuses = Map.of(mapVisualData.locationColorStatuses);
              }

              _routeBoilers = mapVisualData.boilerHouses;
              _routeHouses = mapVisualData.locations;
              _hadRealPipes = mapVisualData.pipeSegments.isNotEmpty;

              final supplyReturnZoomChanged =
                  _networkColorMode == NetworkColorMode.supplyReturn &&
                  _cachedZoomHalfStep != _zoomHalfStep;
              final needsNetworkRebuild = _cachedNetworkHash != networkHash ||
                  _cachedSelectedBhId != selectedBhId ||
                  _cachedNetworkColorMode != _networkColorMode ||
                  _cachedContourFilter != _networkContourFilter ||
                  _cachedSelectedSegmentUuid != _selectedSegmentUuid ||
                  _cachedSelectedNodeUuid != _selectedNodeUuid ||
                  _cachedZoomBucket != _zoomBucket ||
                  supplyReturnZoomChanged ||
                  _cachedBrightness != brightness;
              final needsHoverPolylineRebuild = !needsNetworkRebuild &&
                  (_cachedHoveredSegmentUuid != _hoveredSegmentUuid ||
                      hoveredBoilerChanged);
              Set<String> collectSelectedEndpoints() {
                final highlightedEndpoints = <String>{};
                if (_selectedSegmentUuid != null) {
                  for (final s in mapVisualData.pipeSegments) {
                    if (s.localUuid == _selectedSegmentUuid) {
                      if (s.startNodeLocalUuid.isNotEmpty) {
                        highlightedEndpoints.add(s.startNodeLocalUuid);
                      }
                      if (s.endNodeLocalUuid.isNotEmpty) {
                        highlightedEndpoints.add(s.endNodeLocalUuid);
                      }
                      break;
                    }
                  }
                }
                return highlightedEndpoints;
              }
              if (needsNetworkRebuild) {
                if (_cachedNetworkHash != networkHash || _cachedNetworkColorMode != _networkColorMode) {
                  _flowDirections = canReadNetwork && _networkColorMode == NetworkColorMode.supplyReturn
                      ? segmentReversedByFlow(nodes: mapVisualData.networkNodes, segments: mapVisualData.pipeSegments)
                      : const {};
                }
                if (canReadNetwork) {
                  _cachedNetworkPolylines = buildHeatingNetworkPolylines(
                    flowDirections: _flowDirections,
                    segments: mapVisualData.pipeSegments,
                    colorMode: _networkColorMode,
                    brightness: brightness,
                    currentZoom: _currentMapZoom,
                    filterBoilerHouseId: selectedBhId,
                    contourFilter: _networkContourFilter,
                    selectedSegmentLocalUuid: _selectedSegmentUuid,
                    hoveredSegmentLocalUuid: _hoveredSegmentUuid,
                    hoveredBoilerHouseId: _hoveredBoilerHouseId,
                    hoveredBoilerSegmentUuids: hoveredBoilerSegUuids,
                    emergencySegmentIds: mapVisualData.emergencySegmentIds,
                    emergencySegmentColorStatuses: mapVisualData.emergencySegmentColorStatuses,
                  );

                  final highlightedEndpoints = collectSelectedEndpoints();

                  _cachedNetworkNodeMarkers = buildHeatingNetworkNodeMarkers(
                    nodes: mapVisualData.networkNodes,
                    currentZoom: _currentMapZoom,
                    brightness: brightness,
                    filterBoilerHouseId: selectedBhId,
                    selectedNodeLocalUuid: _selectedNodeUuid,
                    highlightedEndpointUuids: highlightedEndpoints,
                    hoveredBoilerHouseId: _hoveredBoilerHouseId,
                    hoveredBoilerNodeUuids: hoveredBoilerNodeUuids,
                    emergencyNodeIds: mapVisualData.emergencyNodeIds,
                    onNodeTap: (node) => _selectNetworkHit(
                      NetworkHitCandidate.node(distancePx: 0, node: node),
                    ),
                  );
                } else {
                  _cachedNetworkPolylines = const [];
                  _cachedNetworkNodeMarkers = const [];
                }
                _cachedNetworkHash = networkHash;
                _cachedNetworkColorMode = _networkColorMode;
                _cachedContourFilter = _networkContourFilter;
                _cachedSelectedSegmentUuid = _selectedSegmentUuid;
                _cachedSelectedNodeUuid = _selectedNodeUuid;
                _cachedHoveredSegmentUuid = _hoveredSegmentUuid;
                _cachedHoveredBoilerHouseId = _hoveredBoilerHouseId;
                _cachedZoomBucket = _zoomBucket;
                _cachedZoomHalfStep = _zoomHalfStep;
                _cachedBrightness = brightness;
              } else if (needsHoverPolylineRebuild) {
                if (canReadNetwork) {
                  _cachedNetworkPolylines = buildHeatingNetworkPolylines(
                    flowDirections: _flowDirections,
                    segments: mapVisualData.pipeSegments,
                    colorMode: _networkColorMode,
                    brightness: brightness,
                    currentZoom: _currentMapZoom,
                    filterBoilerHouseId: selectedBhId,
                    contourFilter: _networkContourFilter,
                    selectedSegmentLocalUuid: _selectedSegmentUuid,
                    hoveredSegmentLocalUuid: _hoveredSegmentUuid,
                    hoveredBoilerHouseId: _hoveredBoilerHouseId,
                    hoveredBoilerSegmentUuids: hoveredBoilerSegUuids,
                    emergencySegmentIds: mapVisualData.emergencySegmentIds,
                    emergencySegmentColorStatuses: mapVisualData.emergencySegmentColorStatuses,
                  );
                  if (hoveredBoilerChanged) {
                    _cachedNetworkNodeMarkers = buildHeatingNetworkNodeMarkers(
                      nodes: mapVisualData.networkNodes,
                      currentZoom: _currentMapZoom,
                      brightness: brightness,
                      filterBoilerHouseId: selectedBhId,
                      selectedNodeLocalUuid: _selectedNodeUuid,
                      highlightedEndpointUuids: collectSelectedEndpoints(),
                      hoveredBoilerHouseId: _hoveredBoilerHouseId,
                      hoveredBoilerNodeUuids: hoveredBoilerNodeUuids,
                      emergencyNodeIds: mapVisualData.emergencyNodeIds,
                      onNodeTap: (node) => _selectNetworkHit(
                        NetworkHitCandidate.node(distancePx: 0, node: node),
                      ),
                    );
                  }
                }
                _cachedHoveredSegmentUuid = _hoveredSegmentUuid;
                _cachedHoveredBoilerHouseId = _hoveredBoilerHouseId;
              }
              if (needsRebuild && !needsNetworkRebuild && !needsHoverPolylineRebuild) {
                _cachedHoveredBoilerHouseId = _hoveredBoilerHouseId;
              }
              final isDirectTapDrawing = editorState.isActive &&
                  (editorState.tool == NetworkEditorTool.drawSegment ||
                      editorState.isDrawingAny3DBuilding) &&
                  editorState.aimMode == AimInputMode.directTap;
              final mapMouseCursor = !editorState.isActive &&
                      (_hoveredSegmentUuid != null ||
                          _hoveredBoilerHouseId != null ||
                          _hoveredHouseId != null)
                  ? SystemMouseCursors.click
                  : (isDirectTapDrawing
                      ? SystemMouseCursors.precise
                      : MouseCursor.defer);
              final editorLayers = buildNetworkEditorMapLayers(
                editorController: ref.read(networkEditorProvider.notifier),
                editorState: editorState,
                mapController: _mapController,
                onMoveVertex: (idx, pos) => ref
                    .read(networkEditorProvider.notifier)
                    .moveIntermediateVertex(idx, pos),
                onInsertVertex: (afterIdx, pos) => ref
                    .read(networkEditorProvider.notifier)
                    .insertIntermediateVertex(afterIdx, pos),
                onRemoveVertex: (idx) => ref
                    .read(networkEditorProvider.notifier)
                    .removeIntermediateVertex(idx),
                onMoveBuildingVertex: (idx, pos) => ref
                    .read(networkEditorProvider.notifier)
                    .moveBuildingVertex(idx, pos),
                onInsertBuildingVertex: (afterIdx, pos) => ref
                    .read(networkEditorProvider.notifier)
                    .insertBuildingVertex(afterIdx, pos),
                onRemoveBuildingVertex: (idx) => ref
                    .read(networkEditorProvider.notifier)
                    .removeBuildingVertex(idx),
                onTranslateBuilding: (dLat, dLon) => ref
                    .read(networkEditorProvider.notifier)
                    .translateBuilding(dLat, dLon),
                onHandleInteractionChanged: (active) {
                  if (_isInteractingWithEditorHandle != active && mounted) {
                    setState(() => _isInteractingWithEditorHandle = active);
                  }
                },
              );
              return RepaintBoundary(
                child: MapTrackpadZoomWrapper(
                  mapController: _mapController,
                  minZoom: 3,
                  maxZoom: 20,
                  onZoomStart: _stopZoomAnimation,
                  child: Listener(
                    onPointerDown: (_) {
                      if (_hoveredSegmentUuid != null ||
                          _hoveredBoilerHouseId != null ||
                          _hoveredHouseId != null) {
                        setState(() {
                          _hoveredSegmentUuid = null;
                          _hoveredBoilerHouseId = null;
                          _hoveredHouseId = null;
                        });
                      }
                    },
                    child: MouseRegion(
                      cursor: mapMouseCursor,
                      onHover: _onMapPointerHover,
                      onExit: _onMapPointerExit,
                      child: FlutterMap(
                      key: const ValueKey('main_map'),
                      mapController: _mapController,
                      options: MapOptions(
                        backgroundColor: Theme.of(context).brightness == Brightness.dark
                            ? const Color(0xFF1A222B)
                            : const Color(0xFFE9EEF2),
                        initialCenter: const LatLng(42.9849, 47.5047),
                        initialZoom: 13,
                        minZoom: 3,
                        maxZoom: 20,
                        // В directTap рисования отключаем doubleTapZoom, чтобы двойной клик завершал участок.
                        // При наведении/захвате ручки 3D-угла или сдвига отключаем drag карты,
                        // чтобы карта никогда не перехватывала перетаскивание кружочков.
                        interactionOptions: InteractionOptions(
                          flags: () {
                            var flags = isDirectTapDrawing
                                ? (InteractiveFlag.all & ~InteractiveFlag.doubleTapZoom)
                                : InteractiveFlag.all;
                            if (editorState.isActive && _isInteractingWithEditorHandle) {
                              flags &= ~InteractiveFlag.drag;
                            }
                            return flags;
                          }(),
                        ),
                        onTap: _onMapTap,
                        onLongPress: _onMapLongPress,
                      ),
                      children: [
                        TileLayer(
                          // НЕ используем ValueKey(urlTemplate) — при смене темы
                          // ключ меняется → Flutter уничтожает TileLayer целиком
                          // → все тайлы из памяти пропадают и грузятся заново.
                          // didUpdateWidget сам обработает смену URL корректно.
                          urlTemplate: tileConfig.urlTemplate,
                          subdomains: tileConfig.subdomains,
                          userAgentPackageName: 'com.example.teploservice',
                          // В flutter_map 7.0.2 подписка на reset создаётся только
                          // при dispose. Пересоздаём слой, сохраняя камеру и кэш.
                          key: ValueKey((offlineTiles, _tileRevision)),
                          tileProvider: offlineTiles
                              ? CachedTileProviderManager.instance.offlineTileProvider
                              : CachedTileProviderManager.instance.tileProvider,
                          // Оптимальный буфер тайлов: ~6x меньше GPU-памяти и
                          // сетевой нагрузки при плавном панорамировании на любых устройствах.
                          keepBuffer: 4,
                          panBuffer: 2,
                          maxZoom: 20,
                          maxNativeZoom: offlineTiles
                              ? math.min(tileConfig.maxNativeZoom, 16)
                              : tileConfig.maxNativeZoom,
                          evictErrorTileStrategy:
                              EvictErrorTileStrategy.notVisibleRespectMargin,
                          errorTileCallback: _onTileLoadError,
                          tileDisplay: const TileDisplay.instantaneous(),
                          tileBuilder: tileConfig.needsDarkFilter
                              ? _darkModeTileBuilder
                              : (Theme.of(context).brightness == Brightness.light
                                  ? _lightModeTileBuilder
                                  : null),
                        ),
                        if ((ref.watch(mapShowPipesProvider) || editorState.isActive) &&
                            _cachedPolylines.isNotEmpty &&
                            !(editorState.isActive && editorState.hideSchematicLines))
                          PolylineLayer(polylines: _cachedPolylines),
                        if ((ref.watch(mapShowPipesProvider) || editorState.isActive) &&
                            canReadNetwork &&
                            _showProtectionZone &&
                            _currentMapZoom >= 15.0)
                          ProtectionZoneLayer(
                            segments: mapVisualData.pipeSegments,
                            filterBoilerHouseId: selectedBhId,
                            contourFilter: _networkContourFilter,
                          ),
                        if ((ref.watch(mapShowPipesProvider) || editorState.isActive) &&
                            canReadNetwork &&
                            mapVisualData.emergencySegmentIds.isNotEmpty)
                          EmergencyPipePulseLayer(
                            segments: mapVisualData.pipeSegments,
                            emergencySegmentIds: mapVisualData.emergencySegmentIds,
                            emergencyColorStatuses: mapVisualData.emergencySegmentColorStatuses,
                            filterBoilerHouseId: selectedBhId,
                            contourFilter: _networkContourFilter,
                            onlySegmentUuids: _hoveredBoilerHouseId != null
                                ? hoveredBoilerSegUuids
                                : null,
                          ),
                        if ((ref.watch(mapShowPipesProvider) || editorState.isActive) &&
                            _cachedNetworkPolylines.isNotEmpty)
                          PolylineLayer(polylines: _cachedNetworkPolylines),
                        if ((ref.watch(mapShowPipesProvider) || editorState.isActive) &&
                            showLiveNetwork &&
                            canReadNetwork &&
                            mapVisualData.pipeSegments.isNotEmpty)
                          Consumer(
                            builder: (ctx, ref, _) {
                              final telMap = ref.watch(telemetryOverviewProvider);
                              final liveLines = <Polyline>[];
                              // Ветка может быть привязана к источнику через узлы,
                              // без прямого boilerHouseId на каждом отрезке.
                              final severityBySegment = <String, String>{};
                              for (final status in ['warning', 'alarm', 'critical']) {
                                for (final house in mapVisualData.boilerHouses) {
                                  final reading = telMap[house.id];
                                  if (reading == null || !reading.isLive ||
                                      reading.overallStatus != status ||
                                      (_hoveredBoilerHouseId != null && _hoveredBoilerHouseId != house.id)) {
                                    continue;
                                  }
                                  final scope = _computeHoverScopeForBoilerHouse(mapVisualData, house.id);
                                  for (final uuid in scope.segmentUuids) {
                                    severityBySegment[uuid] = status;
                                  }
                                }
                              }
                              for (final seg in mapVisualData.pipeSegments) {
                                final status = severityBySegment[seg.localUuid];
                                if (status == null || seg.isDeleted || seg.coordinates.length < 2 ||
                                    !seg.contour.matchesFilter(_networkContourFilter)) {
                                  continue;
                                }
                                final isCrit = status == 'critical';
                                final isAlarm = status == 'alarm';
                                final lineColor = isCrit
                                    ? AppTheme.red(ctx)
                                    : (isAlarm
                                        ? const Color(0xFFFF6938)
                                        : AppTheme.orange(ctx));
                                liveLines.add(
                                  Polyline(
                                    points: seg.coordinates,
                                    strokeWidth: isCrit ? 9.5 : (isAlarm ? 8.0 : 6.8),
                                    color: lineColor.withValues(alpha: isCrit ? 0.52 : 0.44),
                                  ),
                                );
                              }
                              if (liveLines.isEmpty) return const SizedBox.shrink();
                              return PolylineLayer(polylines: liveLines);
                            },
                          ),
                        if ((ref.watch(mapShowPipesProvider) || editorState.isActive) &&
                            canReadNetwork &&
                            mapVisualData.pipeSegments.isNotEmpty &&
                            (_zoomBucket >= 3 ||
                                _selectedSegmentUuid != null ||
                                _hoveredSegmentUuid != null))
                          PipeSegmentLabelsLayer(
                            coversLabel: (box) => _buildingLayerKey.currentState?.coversPipeLabel(box) ?? false,
                            flowDirections: _flowDirections,
                            segments: mapVisualData.pipeSegments,
                            filterBoilerHouseId: selectedBhId,
                            contourFilter: _networkContourFilter,
                            selectedSegmentLocalUuid: _selectedSegmentUuid,
                            hoveredSegmentLocalUuid: _hoveredSegmentUuid,
                            onlySegmentUuids: _hoveredBoilerHouseId != null
                                ? hoveredBoilerSegUuids
                                : null,
                            colorMode: _networkColorMode,
                          ),
                        if ((ref.watch(mapShowPipesProvider) || editorState.isActive) &&
                            _cachedNetworkNodeMarkers.isNotEmpty)
                          IgnorePointer(
                            // Выбор узла проходит через общий hit-test карты:
                            // жест скрытого маркера не должен перехватывать фасад.
                            ignoring: true,
                            child: MarkerLayer(
                              markers: _cachedNetworkNodeMarkers,
                              rotate: true,
                            ),
                          ),
                        if (canReadNetwork && _showTemporaryRepairs && _currentMapZoom >= 13.0)
                          IgnorePointer(
                            ignoring: isNetworkEditorBlockingBoilerTap(editorState),
                            child: MarkerLayer(
                              rotate: true,
                              markers: buildTemporaryRepairMarkers(
                                incidents: mapVisualData.incidents,
                                segments: mapVisualData.pipeSegments,
                                nodes: mapVisualData.networkNodes,
                                currentZoom: _currentMapZoom,
                                visible: _showTemporaryRepairs,
                                filterBoilerHouseId: selectedBhId,
                                contourFilter: _networkContourFilter,
                                hoveredBoilerHouseId: _hoveredBoilerHouseId,
                                hoveredBoilerSegmentUuids: hoveredBoilerSegUuids,
                                hoveredBoilerNodeUuids: hoveredBoilerNodeUuids,
                                onTapClamp: (inc) {
                                  HapticFeedback.selectionClick();
                                  _collapseSheet();
                                  setState(() {
                                    _tappedItem = null;
                                    _tappedPosition = null;
                                    _selectedSegmentUuid = null;
                                    _selectedNodeUuid = null;
                                    _hoveredSegmentUuid = null;
                                    _selectedSchematicHit = null;
                                    _selectedTemporaryRepairIncident = inc;
                                  });
                                },
                              ),
                            ),
                          ),
                    if (canReadNetwork &&
                        (mapVisualData.emergencySegmentIds.isNotEmpty ||
                            mapVisualData.emergencyNodeIds.isNotEmpty))
                      MarkerLayer(
                        rotate: true,
                        markers: buildEmergencyDefectMarkers(
                          activeIncidents: mapVisualData.incidents,
                          segments: mapVisualData.pipeSegments,
                          nodes: mapVisualData.networkNodes,
                          filterBoilerHouseId: selectedBhId,
                          hoveredBoilerHouseId: _hoveredBoilerHouseId,
                          hoveredBoilerSegmentUuids: hoveredBoilerSegUuids,
                          hoveredBoilerNodeUuids: hoveredBoilerNodeUuids,
                          onTapDefect: (inc) {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => IncidentDetailScreen(incidentId: inc.id),
                              ),
                            );
                          },
                        ),
                      ),
                    if (_myLocation != null)
                      CircleLayer(
                        circles: [
                          CircleMarker(
                            point: _myLocation!,
                            radius: (_myLocationAccuracy ?? 35).clamp(15.0, 120.0),
                            useRadiusInMeter: true,
                            color: AppTheme.accent(context).withValues(alpha: 0.14),
                            borderColor: AppTheme.accent(context).withValues(alpha: 0.42),
                            borderStrokeWidth: 1.2,
                          ),
                        ],
                      ),
                    IgnorePointer(
                      ignoring: isNetworkEditorBlockingBoilerTap(editorState),
                      child: MarkerLayer(markers: _cachedMarkers, rotate: true),
                    ),
                    // Труба в режиме прокладки, правки или вырезки лежит
                    // в той же плоскости, что и сохранённая сеть.
                    ...editorLayers.whereType<PolylineLayer>(),
                    Boiler3DBuildingLayer(
                      key: _buildingLayerKey,
                      telemetry: showLiveNetwork && !editorState.isActive
                          ? ref.watch(telemetryOverviewProvider) : const {},
                      isDraftRectangle: editorState.isDraftRectangle,
                      boilerHouses: mapVisualData.boilerHouses,
                      colorStatuses: mapVisualData.boilerHouseColorStatuses,
                      autoDetectedPolygons: _autoDetectedBuildingPolygons,
                      autoDetectedHeightsM: _autoDetectedBuildingHeightsM,
                      houses: mapVisualData.locations,
                      houseColorStatuses: mapVisualData.locationColorStatuses,
                      autoDetectedHousePolygons: _autoDetectedHousePolygons,
                      autoDetectedHouseHeightsM: _autoDetectedHouseHeightsM,
                      selectedBoilerHouseId: _tappedItem is BoilerHouseResponse
                          ? (_tappedItem as BoilerHouseResponse).id
                          : selectedBhId,
                      hoveredBoilerHouseId: _hoveredBoilerHouseId,
                      hoveredConnectedHouseIds: hoveredConnectedHouseIds,
                      selectedHouseId: _tappedItem is SavedLocationResponse
                          ? (_tappedItem as SavedLocationResponse).id
                          : null,
                      hoveredHouseId: _hoveredHouseId,
                      editingBoilerHouseId: editorState.editingBuildingBoilerHouseId,
                      editingHouseId: editorState.editingBuildingHouseId,
                      draftBuildingPoints: editorState.draftBuildingPoints,
                      draftAimPoint: (editorState.isDrawingAny3DBuilding &&
                              !editorState.isBuildingContourClosed)
                          ? editorState.aimCoordinate
                          : null,
                      draftBuildingHeightM: editorState.draftBuildingHeightM,
                      isDrawingBuilding: editorState.isActive &&
                          editorState.isDrawingAny3DBuilding,
                      isDrawingHouse: editorState.tool == NetworkEditorTool.drawHouseBuilding,
                      draftHouseKind: editorState.draftHouseKind,
                      isDraftBuildingClosed: editorState.isBuildingContourClosed,
                    ),
                    // Подписи, прицел и ручки остаются доступны поверх здания.
                    ...editorLayers.where((layer) => layer is! PolylineLayer),
                    if (_myLocation != null)
                      MarkerLayer(
                        rotate: true,
                        markers: [
                          Marker(
                            key: const ValueKey('my_location_dot'),
                            point: _myLocation!,
                            width: 34,
                            height: 34,
                            child: _MyLocationDot(color: AppTheme.accent(context)),
                          ),
                        ],
                      ),
                    // Изолированный слой сотрудников: обновления GPS/presence
                    // не перестраивают карту, тайлы и шторку.
                      Consumer(
                        builder: (ctx, ref, _) {
                          if (!ref.watch(mapShowUsersOnMapProvider)) {
                            return const SizedBox.shrink();
                          }
                          final usersState = ref.watch(usersWithPresenceProvider);
                          final markers = _buildUserMarkers(usersState);
                          if (markers.isEmpty) return const SizedBox.shrink();
                          return MarkerLayer(markers: markers, rotate: true);
                        },
                      ),
                    ],
                  ),
                ),
              ),
              ),
              );
            }),
          ),

          // Глобальный баннер статуса связи монтируется в MaterialApp.builder
          // (над всеми экранами, не перекрывая элементы управления).

          // 3. Top-Left Control Buttons (Journal & Incidents & Profile) — скрываем в режиме конструктора
          if (!editorState.isActive)
            SafeArea(
            child: RepaintBoundary(
              child: Padding(
                padding: const EdgeInsets.only(left: 12.0, top: 12.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.actionLogRead))
                      _buildTopButton(
                        label: 'Журнал действий',
                        icon: Icons.assignment_outlined,
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (context) => const ActionLogListScreen()),
                          );
                        },
                      ),
                    const SizedBox(height: 8),
                    Consumer(
                      builder: (context, ref, _) {
                        // M11 & M12: разделяем текущие активные и будущие запланированные,
                        // а при загрузке/ошибке показываем нейтральную индикацию вместо зелёной.
                        final incidentsAsync = ref.watch(allIncidentsProvider);
                        final unresolved = incidentsAsync.whenOrNull(
                          data: (incidents) => incidents.where((i) {
                            final s = i.status;
                            if (s == IncidentStatus.resolved || s == IncidentStatus.closed) {
                              return false;
                            }
                            if (!hasRso && isBoilerOnlyIncident(i)) {
                              return false;
                            }
                            return true;
                          }).toList(),
                        );
                        final activeCount = unresolved
                                ?.where((i) => !i.isScheduledLocal)
                                .length ??
                            0;
                        final scheduledCount = unresolved
                                ?.where((i) => i.isScheduledLocal)
                                .length ??
                            0;

                        final unreadCounts = ref.watch(unreadCountsProvider);
                        final int totalUnread;
                        if (unresolved != null) {
                          final openIds = unresolved.map((i) => i.id).toSet();
                          totalUnread = unreadCounts.entries
                              .where((e) => e.value > 0 && openIds.contains(e.key))
                              .fold(0, (a, e) => a + e.value);
                        } else {
                          totalUnread = unreadCounts.values.fold(0, (a, b) => a + b);
                        }

                        final hasActive = activeCount > 0;
                        final red = AppTheme.red(context);
                        final Color? dotColor;
                        if (hasActive) {
                          dotColor = null;
                        } else if (unresolved == null) {
                          dotColor = incidentsAsync.hasError
                              ? AppTheme.orange(context)
                              : Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withAlpha(110);
                        } else if (scheduledCount > 0) {
                          dotColor = null;
                        } else {
                          dotColor = AppTheme.green(context);
                        }

                        Widget button = _buildTopButton(
                          label: 'Инциденты',
                          icon: hasActive
                              ? Icons.mark_chat_unread_rounded
                              : Icons.chat_outlined,
                          iconColor: hasActive ? red : null,
                          statusDotColor: dotColor,
                          glassTint: hasActive ? red : null,
                          badgeCount: activeCount,
                          scheduledCount: scheduledCount,
                          unreadChatCount: totalUnread,
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (context) => const IncidentListScreen()),
                            ).then((_) {
                              if (mounted) {
                                ref.read(unreadCountsProvider.notifier).fetchAll();
                              }
                            });
                          },
                        );

                        final shakeEnabled =
                            ref.watch(mapUnreadShakeEnabledProvider) &&
                                !MediaQuery.disableAnimationsOf(context);
                        if (totalUnread > 0 && shakeEnabled) {
                          button = _UnreadShakeWrapper(
                            unreadCount: totalUnread,
                            child: button,
                          );
                        }

                        return button;
                      },
                    ),
                    if (_showTileRetryPill && !ref.watch(isOfflineProvider)) ...[
                      const SizedBox(height: 8),
                      _buildTopButton(
                        label: 'Обновить карту',
                        icon: Icons.refresh_rounded,
                        iconColor: AppTheme.orange(context),
                        glassTint: AppTheme.orange(context),
                        onTap: _refreshMapTiles,
                      ),
                    ],
                    if (canReadTwin) ...[
                      const SizedBox(height: 8),
                      _buildTopButton(
                        label: 'Двойник',
                        icon: Icons.hub_outlined,
                        iconColor: _liveNetworkTelemetryOverlay ? AppTheme.orange(context) : null,
                        glassTint: _liveNetworkTelemetryOverlay ? AppTheme.orange(context) : null,
                        onTap: () => _openDigitalTwinHubMenu(context),
                      ),
                    ],
                    // OFFLINE: очередь неотправленных изменений (скрыт, если пуста).
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: SyncStatusBadge(),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // 3b. Переключатель режимов раскраски и легенда теплосети (только когда есть трассы)
          if (!editorState.isActive &&
              canReadNetwork &&
              mapVisualData.pipeSegments.isNotEmpty)
            Positioned(
              top: MediaQuery.of(context).padding.top + 68,
              right: 12,
              child: RepaintBoundary(
                child: NetworkLegendPill(
                  mode: _networkColorMode,
                  segmentsCount: mapVisualData.pipeSegments.length,
                  showEditorButton: false,
                  onModeChanged: (mode) => setState(() => _networkColorMode = mode),
                  contourFilter: _networkContourFilter,
                  onContourFilterChanged: (c) => setState(() {
                    _networkContourFilter = c;
                    _hoveredSegmentUuid = null;
                  }),
                  showTemporaryRepairs: _showTemporaryRepairs,
                  onToggleTemporaryRepairs: () => setState(() {
                    _showTemporaryRepairs = !_showTemporaryRepairs;
                    if (!_showTemporaryRepairs) {
                      _selectedTemporaryRepairIncident = null;
                    }
                  }),
                  activeTemporaryRepairsCount: mapVisualData.incidents
                      .where((i) => i.hasActiveTemporaryRepair)
                      .length,
                  showProtectionZone: _showProtectionZone,
                  onToggleProtectionZone: () => setState(() {
                    _showProtectionZone = !_showProtectionZone;
                  }),
                ),
              ),
            ),

          // 3c. Плашка активного фильтра «Дома котельной» с быстрым сбросом на всю карту
          if (!editorState.isActive && _selectedBoilerHouse != null)
            _buildBoilerHousesFilterBanner(
              _selectedBoilerHouse!,
              housesCount: !_onlyHousesWithIncidents
                  ? rawMapData.directory?.boilerCounts[_selectedBoilerHouse?.id] ?? mapVisualData.locations.length
                  : mapVisualData.locations.length,
            ),

          // 3d. Оверлей «Режима конструктора тепловых сетей» (подсказки, прицел, кисть, стык, счётчик L)
          if (editorState.isActive)
            NetworkEditorOverlay(
              editorController: ref.read(networkEditorProvider.notifier),
              canEditNetwork: canWriteNetwork,
              canEditHouses: canEditHouses,
              canEditBoilers: canEditBoilers,
              state: editorState,
              onExit: () => ref.read(networkEditorProvider.notifier).exitEditor(),
              onSelectTool: (tool) {
                ref.read(networkEditorProvider.notifier).setTool(tool);
                if (ref.read(networkEditorProvider).aimMode == AimInputMode.centerCrosshair) {
                  try {
                    _updateEditorCrosshairSnap(_mapController.camera);
                  } catch (_) {}
                }
              },
              onToggleAimMode: () {
                ref.read(networkEditorProvider.notifier).toggleAimMode();
                if (ref.read(networkEditorProvider).aimMode == AimInputMode.centerCrosshair) {
                  try {
                    _updateEditorCrosshairSnap(_mapController.camera);
                  } catch (_) {}
                }
              },
              onToggleHideSchematicLines: () =>
                  ref.read(networkEditorProvider.notifier).toggleHideSchematicLines(),
              onToggleOrthoSnap: () =>
                  ref.read(networkEditorProvider.notifier).toggleOrthoSnap(),
              onUndo: () => ref.read(networkEditorProvider.notifier).undoLastStep(),
              onCancelChain: () => ref.read(networkEditorProvider.notifier).cancelCurrentChain(),
              onAddPointAtCrosshair: _onEditorAddPointAtCrosshair,
              onCommitJunctionAndSwitchPipe: _onEditorCommitJunctionAndSwitchPipe,
              onFinishSegment: _onEditorFinishSegment,
              onPlaceChamberAtCrosshair: () {
                final pt = editorState.aimCoordinate ?? _mapController.camera.center;
                _placeChamberAt(pt);
              },
              onCommitVertices: () async {
                await ref.read(networkEditorProvider.notifier).commitEditedVertices();
              },
              onExecuteScissorsSplit: _executeScissorsSplit,
              onSelectBrush: (brush) =>
                  ref.read(networkEditorProvider.notifier).setActiveBrush(brush),
              onToggleBrushPicker: () =>
                  ref.read(networkEditorProvider.notifier).toggleBrushPicker(),
              onSelectBuildingHeight: (h) =>
                  ref.read(networkEditorProvider.notifier).setBuildingHeightM(h),
              onSelectHouseKind: (kind) =>
                  ref.read(networkEditorProvider.notifier).setDraftHouseKind(kind),
              onFinishBoilerBuilding: _onFinishBoilerBuilding,
              onAutoDetectBuilding: _onAutoDetectDraftBuilding,
              isAutoDetectingBuilding: _isAutoDetectingDraftBuilding,
              floatingActionAbovePanel: RepaintBoundary(
                child: _buildBottomRightMapControls(
                  isCompact: MediaQuery.sizeOf(context).width < 600,
                  showNetworkEditor: false,
                ),
              ),
            ),

          // 3d-empty. Если на карте ещё нет ни одной котельной — быстрая кнопка «Нарисовать 3D-котельную»
          if (!editorState.isActive &&
              hasRso && permState.hasPermission(PermissionKey.boilerHouseCreate) &&
              !rawMapData.isLoading &&
              rawMapData.boilerHouses.isEmpty)
            Positioned(
              left: 16,
              right: 16,
              bottom: MediaQuery.of(context).padding.bottom + 92,
              child: Center(
                child: IosMapLiquidGlass(
                  borderRadius: BorderRadius.circular(22),
                  inkWellKey: const ValueKey('map_empty_draw_3d_boiler_btn'),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    _startDraw3DBoilerBuilding();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.view_in_ar_rounded,
                          size: 19,
                          color: HeatingNetworkPalette.boiler3dNormal,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Нарисовать 3D-котельную на карте',
                          style: TextStyle(
                            fontSize: 13.2,
                            fontWeight: FontWeight.w700,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // 3e. Нижний правый угол: «Моё местоположение» + единая кнопка «Редактор сетей» (компактно на Mobile).
          // В активном редакторе «Моё местоположение» передаётся внутрь NetworkEditorOverlay строго НАД нижней панелью.
          if (!editorState.isActive)
            Builder(
              builder: (context) {
                final isCompact = MediaQuery.sizeOf(context).width < 600;
                final bottomPad =
                    MediaQuery.of(context).padding.bottom + (isCompact ? 76.0 : 78.0);
                return Positioned(
                  right: isCompact ? 12 : 16,
                  bottom: bottomPad,
                  child: RepaintBoundary(
                    child: _buildBottomRightMapControls(
                      isCompact: isCompact,
                      showNetworkEditor: canWriteNetwork || canEditBoilers || canEditHouses,
                    ),
                  ),
                );
              },
            ),

          // 3f. Единый взаимоисключающий слот центрированной мини-карточки поверх карты
          // (BoilerHouseMiniCard / HouseCallout / PipeSegmentMiniCard — строго по центру экрана)
          _buildActiveMiniCardSlot(
            mapVisualData,
            editorState,
            canReadNetwork: canReadNetwork,
            canWriteNetwork: canWriteNetwork,
          ),

          // 4. Draggable Bottom Sheet with Search Bar Inside (скрывается во время работы конструктора)
          if (!editorState.isActive) _buildDraggableSheet(mapData, sections),

          // 4b. Apple Maps iOS 27.2.1 Liquid Glass пилюля возврата скрытой шторки
          if (!editorState.isActive)
            Positioned(
            left: 16,
            right: 16,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Center(
                  child: _CollapsedSheetPill(
                    sheetController: _sheetController,
                    label: !hasRso
                        ? 'Дома'
                        : ((_selectedBoilerHouse?.address.trim().isNotEmpty ??
                                false)
                            ? _selectedBoilerHouse!.address.trim()
                            : 'Объекты'),
                    // В режиме УК число инцидентов уже есть на кнопке
                    // «Инциденты». Рядом с «Дома» оно выглядит числом домов.
                    incidentCount: !hasRso ? 0 : _selectedBoilerHouse != null
                        ? _activeIncidentsForBoilerHouse(
                            mapData,
                            _selectedBoilerHouse!.id,
                          ).length
                        : mapData.incidents
                            .where(
                              (inc) =>
                                  inc.status != IncidentStatus.resolved &&
                                  inc.status != IncidentStatus.closed &&
                                  !inc.isScheduledLocal &&
                                  (hasRso || !isBoilerOnlyIncident(inc)),
                            )
                            .length,
                    onExpand: _expandSheet,
                  ),
                ),
              ),
            ),
          ),

          // 5. Menu Backdrop — закрывает меню тапом вне панели, не дёргая карту
          if (!editorState.isActive)
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !_isMenuOpen,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _closeMenu,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    color: _isMenuOpen
                        ? Colors.black.withValues(alpha: 0.22)
                        : Colors.transparent,
                  ),
                ),
              ),
            ),

          // 6. Top-Right Floating Menu Button (скрываем в режиме конструктора, чтобы не закрывать «Выйти»)
          if (!editorState.isActive)
            Positioned(
              top: MediaQuery.of(context).padding.top + 12,
              right: 12,
              child: Consumer(
                builder: (_, menuRef, _) => _buildFloatingMenu(
                  menuRef.watch(appUpdateVersionProvider),
                  menuRef.watch(permissionStateProvider),
                ),
              ),
            ),

          if (mapData.isLoading)
            const Center(child: CircularProgressIndicator())
          else if (!offlineTiles &&
              !editorState.isActive &&
              !_isMenuOpen &&
              rawMapData.error != null &&
              rawMapData.locations.isEmpty &&
              rawMapData.boilerHouses.isEmpty)
            Center(
              child: FilledButton.tonalIcon(
                onPressed: () => ref.invalidate(mapDataProvider),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить загрузку объектов'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTopButton({
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    Color? iconColor,
    Color? statusDotColor,
    Color? glassTint,
    int badgeCount = 0,
    int scheduledCount = 0,
    int unreadChatCount = 0,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final radius = BorderRadius.circular(AppTheme.pillCornerRadius);

    return IosMapLiquidGlass(
      borderRadius: radius,
      tint: glassTint,
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: SizedBox(
        height: 38,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: iconColor ?? onSurface, size: 16.5),
              if (label.isNotEmpty) ...[
                const SizedBox(width: 6.5),
                Text(
                  label,
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.15,
                  ),
                ),
              ],
              if (statusDotColor != null) ...[
                const SizedBox(width: 7),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: statusDotColor,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
              if (badgeCount > 0) ...[
                const SizedBox(width: 7),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppTheme.red(context),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$badgeCount',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
              if (scheduledCount > 0) ...[
                const SizedBox(width: 5),
                Tooltip(
                  message: 'Запланировано: $scheduledCount',
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppTheme.systemIndigo,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.schedule_rounded,
                            size: 10, color: Colors.white),
                        const SizedBox(width: 3),
                        Text(
                          '$scheduledCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (unreadChatCount > 0) ...[
                const SizedBox(width: 5),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppTheme.accent(context),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.chat_bubble_rounded, size: 9.5, color: Colors.white),
                      const SizedBox(width: 3),
                      Text(
                        '$unreadChatCount',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Компактная группа кнопок в нижнем правом углу карты:
  /// «Моё местоположение» + единая точка входа «Редактор сетей».
  /// На узких экранах (`width < 600`) кнопки компактные (42×42 px, только иконки).
  Widget _buildBottomRightMapControls({
    required bool isCompact,
    required bool showNetworkEditor,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final btnSize = isCompact ? 42.0 : 44.0;
    final editorLabel = ref.watch(currentOrganizationFunctionProvider).hasRso
        ? 'Редактор сетей' : 'Редактор 3D-домов';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        IosMapLiquidGlass(
          borderRadius: BorderRadius.circular(btnSize / 2),
          child: Tooltip(
            message: 'Моё местоположение',
            child: InkWell(
              key: const ValueKey('map_my_location_btn'),
              borderRadius: BorderRadius.circular(btnSize / 2),
              onTap: _isLocatingMe ? null : _locateMe,
              child: SizedBox(
                width: btnSize,
                height: btnSize,
                child: Center(
                  child: _isLocatingMe
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: accent,
                          ),
                        )
                      : Icon(
                          Icons.near_me_rounded,
                          size: 19,
                          color: _myLocation != null ? accent : onSurface,
                        ),
                ),
              ),
            ),
          ),
        ),
        if (showNetworkEditor) ...[
          SizedBox(height: isCompact ? 8 : 10),
          IosMapLiquidGlass(
            borderRadius: BorderRadius.circular(isCompact ? btnSize / 2 : 21),
            child: Tooltip(
              message: editorLabel,
              child: InkWell(
                key: const ValueKey('map_network_editor_btn'),
                borderRadius: BorderRadius.circular(isCompact ? btnSize / 2 : 21),
                onTap: () {
                  HapticFeedback.selectionClick();
                  _enterNetworkEditor();
                },
                child: isCompact
                    ? SizedBox(
                        width: btnSize,
                        height: btnSize,
                        child: const Center(
                          child: Icon(
                            Icons.polyline_rounded,
                            size: 19,
                            color: HeatingNetworkPalette.steelPpuPe,
                          ),
                        ),
                      )
                    : Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 10,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.polyline_rounded,
                              size: 18,
                              color: HeatingNetworkPalette.steelPpuPe,
                            ),
                            const SizedBox(width: 7),
                            Text(
                              editorLabel,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: onSurface,
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// Компактная плашка активного режима «Дома котельной» на карте с кнопкой сброса.
  /// На Desktop/Web — сверху по центру; на Mobile — внизу слева (не перекрывая «Инциденты», «Журнал» и нижний правый угол).
  Widget _buildBoilerHousesFilterBanner(
    BoilerHouseResponse bh, {
    required int housesCount,
  }) {
    final screenSize = MediaQuery.sizeOf(context);
    final isCompact = screenSize.width < 600;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final bhLabel = formatMapBoilerRoofLabel(bh);
    final label = 'Дома: ${bhLabel.isNotEmpty ? bhLabel : boilerHouseDisplayTitle(bh)} ($housesCount)';

    final pill = IosMapLiquidGlass(
      key: const ValueKey('map_boiler_houses_filter_banner'),
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(11, 6, 6, 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.home_work_rounded, size: 15, color: accent),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                softWrap: true,
                style: TextStyle(
                  fontSize: isCompact ? 11.5 : 12.2,
                  height: 1.18,
                  fontWeight: FontWeight.w700,
                  color: onSurface,
                ),
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              key: const ValueKey('map_boiler_houses_filter_reset_btn'),
              borderRadius: BorderRadius.circular(14),
              onTap: () {
                HapticFeedback.selectionClick();
                _clearBoilerHouseFilter();
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.close_rounded, size: 14, color: accent),
                    if (!isCompact) ...[
                      const SizedBox(width: 3),
                      Text(
                        'Сбросить',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: accent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (isCompact) {
      return Positioned(
        left: 12,
        right: 64,
        bottom: MediaQuery.of(context).padding.bottom + 76,
        child: Align(
          alignment: Alignment.bottomLeft,
          child: pill,
        ),
      );
    }

    return Positioned(
      top: MediaQuery.of(context).padding.top + 12,
      left: 180,
      right: 180,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: pill,
        ),
      ),
    );
  }

  Widget _buildFloatingMenu(String? updateVersion, PermissionSnapshot perms) {
    final entries = <MapMenuEntry>[
      MapMenuEntry(
        icon: Icons.person_rounded,
        label: 'Профиль',
        accentColor: const Color(0xFF6C5CE7),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ProfileScreen()),
          );
        },
      ),
      if (perms.hasPermission(PermissionKey.accountRead))
        MapMenuEntry(
          icon: Icons.receipt_long_rounded,
          label: 'Документы и оплаты',
          accentColor: const Color(0xFF5856D6),
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const SettingsScreen(standaloneCategoryId: 'documents'),
              ),
            );
          },
        ),
      // Подменю отчётов: отчёты по инцидентам/сменам + реестры и конструктор из настроек.
      if (perms.hasReportAccess)
        MapMenuEntry(
          icon: Icons.assignment_outlined,
          label: 'Отчёты',
          accentColor: const Color(0xFFFDAA1D),
          children: [
            if (perms.hasPermission(PermissionKey.reportRead))
              MapMenuEntry(
                icon: Icons.event_note_outlined,
                label: 'По инцидентам',
                accentColor: const Color(0xFFFDAA1D),
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => OfflineGuard(
                        feature: 'Отчёты по инцидентам',
                        child: IncidentReportsScreen(
                          onFocusSegment: _focusNetworkSegmentById,
                        ),
                      ),
                    ),
                  );
                },
              ),
            MapMenuEntry(
              icon: Icons.assessment_outlined,
              label: 'Реестры и отчёты',
              accentColor: const Color(0xFF78909C),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => OfflineGuard(
                      feature: 'Отчёты',
                      child: const ReportsScreen(),
                    ),
                  ),
                );
              },
            ),
            MapMenuEntry(
              icon: Icons.auto_graph,
              label: 'Конструктор отчётов',
              accentColor: const Color(0xFF7C4DFF),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => OfflineGuard(
                      feature: 'Конструктор отчётов',
                      child: const CustomReportScreen(),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      MapMenuEntry(
        icon: Icons.settings_rounded,
        label: 'Настройки',
        updateVersion: updateVersion,
        accentColor: const Color(0xFF8E8E93),
        sectionBreakBefore: true,
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const SettingsScreen()),
          );
        },
      ),
    ];

    return MapFloatingMenu(
      isOpen: _isMenuOpen,
      onToggle: _toggleMenu,
      onClose: _closeMenu,
      entries: entries,
    );
  }


  // --------------------------------------------------------------------------
  // Draggable Bottom Sheet (iOS 27.2.1 Liquid Glass, адаптивная сетка 1/2/3 кол.)
  // --------------------------------------------------------------------------
  Widget _buildDraggableSheet(MapDataState mapData, List<String> sections) {
    return DraggableScrollableSheet(
      // При первой загрузке меняются слои карты над и под панелью.
      // Сохраняем её State, чтобы прежняя панель не отсоединила общий
      // контроллер после создания новой и не заблокировала меню.
      key: const ValueKey('map_objects_sheet'),
      controller: _sheetController,
      initialChildSize: 0.5,
      minChildSize: _sheetCollapsedSize,
      maxChildSize: 0.85,
      snap: true,
      snapSizes: const [_sheetCollapsedSize, 0.5, 0.85],
      builder: (context, scrollController) {
        _sheetScrollController = scrollController;
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final viewportHeight = MediaQuery.sizeOf(context).height;
        final sheetContainer = Container(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
            border: Border(
              top: BorderSide(
                color: AppTheme.glassBorder(context),
                width: 0.8,
              ),
            ),
            boxShadow: [
              BoxShadow(
                color: Theme.of(context)
                    .colorScheme
                    .shadow
                    .withValues(alpha: isDark ? 0.45 : 0.16),
                blurRadius: 24,
                offset: const Offset(0, -4),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final sheetWidth = constraints.maxWidth;
              final hPad = AppTheme.pageHorizontalPadding(sheetWidth);
              final columns = sheetWidth >= 1360
                  ? 3
                  : sheetWidth >= 840
                      ? 2
                      : 1;
              final isWide = sheetWidth >= 840;

              return CustomScrollView(
                controller: scrollController,
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // 1. Draggable Handle (тап и перетаскивание мышью/пальцем)
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _toggleSheet,
                          onVerticalDragUpdate: (details) {
                            if (!_sheetController.isAttached ||
                                viewportHeight <= 0) {
                              return;
                            }
                            final next = (_sheetController.size -
                                    details.delta.dy / viewportHeight)
                                .clamp(_sheetCollapsedSize, 0.85);
                            _sheetController.jumpTo(next);
                          },
                          onVerticalDragEnd: (details) {
                            if (!_sheetController.isAttached) return;
                            final v = details.primaryVelocity ?? 0;
                            final cur = _sheetController.size;
                            double target;
                            if (v > 300) {
                              target = cur > 0.55 ? 0.5 : _sheetCollapsedSize;
                            } else if (v < -300) {
                              target = cur < 0.45 ? 0.5 : 0.85;
                            } else if (cur < 0.25) {
                              target = _sheetCollapsedSize;
                            } else if (cur < 0.68) {
                              target = 0.5;
                            } else {
                              target = 0.85;
                            }
                            if (target == _sheetCollapsedSize) {
                              FocusManager.instance.primaryFocus?.unfocus();
                            }
                            _sheetController.animateTo(
                              target,
                              duration: const Duration(milliseconds: 240),
                              curve: Curves.easeOutCubic,
                            );
                          },
                          child: SizedBox(
                            width: double.infinity,
                            height: 28,
                            child: Center(
                              child: Container(
                                width: 40,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurface
                                      .withAlpha(65),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                          ),
                        ),

                        // 2. Search Bar & Filter Capsules
                        Padding(
                          padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 10),
                          child: _buildSearchBar(sections, sheetWidth),
                        ),

                        // 3. Header when viewing a selected boiler house
                        if (_selectedBoilerHouse != null)
                          _buildFilterHeader(
                            mapData,
                            hPad: hPad,
                            isWide: isWide,
                          ),
                      ],
                    ),
                  ),

                  // 4. Adaptive List / Grid Content
                  if (mapData.isLoading)
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    )
                  else
                    ..._buildListSlivers(
                      mapData,
                      hPad: hPad,
                      columns: columns,
                      isWide: isWide,
                    ),
                ],
              );
            },
          ),
        );

        return AnimatedBuilder(
          animation: _sheetController,
          child: sheetContainer,
          builder: (context, child) {
            final size =
                _sheetController.isAttached ? _sheetController.size : 0.5;
            final isHidden = size <= 0.005;
            final opacity = ((size - 0.005) / 0.025).clamp(0.0, 1.0);
            return IgnorePointer(
              ignoring: isHidden,
              child: Opacity(
                opacity: opacity,
                child: child,
              ),
            );
          },
        );
      },
    );
  }

  // --------------------------------------------------------------------------
  // Search Bar & Incident Toggle Capsule
  // --------------------------------------------------------------------------
  Widget _buildSearchBar(List<String> sections, double sheetWidth) {
    final searchQuery = ref.watch(mapSearchQueryProvider);
    final filter = ref.watch(mapFilterProvider);
    final rawMapData = ref.watch(mapDataProvider);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final showBoilerFilters = hasRso && _selectedBoilerHouse == null;
    final showInlineToggle = showBoilerFilters && sheetWidth >= 560;
    final problemCount = showBoilerFilters
        ? rawMapData.boilerHouses
            .where((bh) =>
                (filter.selectedSection == null ||
                    bh.siteNumber == filter.selectedSection) &&
                rawMapData.boilerHouseIdsWithIncidents.contains(bh.id))
            .length
        : 0;

    final searchField = Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: 0.9,
        ),
        boxShadow: AppTheme.cardShadow(context),
      ),
      child: Row(
        children: [
          Icon(Icons.search_rounded, color: onSurface.withAlpha(125), size: 19),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _searchController,
              onChanged: (value) =>
                  ref.read(mapSearchQueryProvider.notifier).update(value),
              style: TextStyle(color: onSurface, fontSize: 14),
              decoration: InputDecoration(
                filled: false,
                hintText: (!hasRso || _selectedBoilerHouse != null)
                    ? 'Адрес дома, УК, кадастровый номер…'
                    : 'Название, адрес дома, начальник, участок…',
                hintStyle: TextStyle(
                  color: onSurface.withAlpha(105),
                  fontSize: 13.5,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                isDense: true,
              ),
            ),
          ),
          if (searchQuery.isNotEmpty)
            IconButton(
              icon: Icon(
                Icons.cancel_rounded,
                color: onSurface.withAlpha(115),
                size: 18,
              ),
              tooltip: 'Очистить поиск',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              onPressed: () {
                _searchController.clear();
                ref.read(mapSearchQueryProvider.notifier).update('');
              },
            ),
        ],
      ),
    );

    final showSectionChips = showBoilerFilters && sections.isNotEmpty;
    final showMobileFilterRow = showBoilerFilters && !showInlineToggle;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showInlineToggle)
          Row(
            children: [
              Expanded(child: searchField),
              const SizedBox(width: 10),
              _buildIncidentsToggleCapsule(
                isSelected: filter.showOnlyIncidents,
                problemCount: problemCount,
                onTap: () =>
                    ref.read(mapFilterProvider.notifier).toggleOnlyIncidents(),
                height: 42,
              ),
            ],
          )
        else
          searchField,
        if (showSectionChips || showMobileFilterRow)
          SizedBox(
            height: 46,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(top: 8),
              children: [
                if (showMobileFilterRow) ...[
                  _buildIncidentsToggleCapsule(
                    isSelected: filter.showOnlyIncidents,
                    problemCount: problemCount,
                    onTap: () => ref
                        .read(mapFilterProvider.notifier)
                        .toggleOnlyIncidents(),
                    height: 36,
                  ),
                  if (showSectionChips) const SizedBox(width: 8),
                ],
                if (showSectionChips) ...[
                  _buildFilterChip(
                    label: 'Все участки',
                    isSelected: filter.selectedSection == null,
                    onSelected: () =>
                        ref.read(mapFilterProvider.notifier).setSection(null),
                  ),
                  ...sections.map(
                    (section) => _buildFilterChip(
                      label: 'Уч. $section',
                      isSelected: filter.selectedSection == section,
                      onSelected: () => ref
                          .read(mapFilterProvider.notifier)
                          .setSection(section),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildIncidentsToggleCapsule({
    required bool isSelected,
    required int problemCount,
    required VoidCallback onTap,
    double height = 42,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final surface = Theme.of(context).colorScheme.surface;
    final red = AppTheme.red(context);
    final hasProblems = problemCount > 0;

    final bgColor = isSelected
        ? Color.alphaBlend(red.withValues(alpha: 0.16), surface)
        : hasProblems
            ? Color.alphaBlend(
                red.withValues(alpha: isDark ? 0.08 : 0.05),
                surface,
              )
            : surface;
    final borderColor = isSelected
        ? red.withValues(alpha: 0.60)
        : hasProblems
            ? red.withValues(alpha: isDark ? 0.36 : 0.28)
            : AppTheme.glassBorder(context);
    final fgColor = (isSelected || hasProblems)
        ? red
        : onSurface.withValues(alpha: 0.88);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
            border: Border.all(color: borderColor, width: 0.9),
            boxShadow: AppTheme.cardShadow(context),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isSelected
                    ? Icons.check_rounded
                    : Icons.warning_amber_rounded,
                color: isSelected
                    ? red
                    : (hasProblems ? red : onSurface.withValues(alpha: 0.55)),
                size: isSelected ? 15 : 15.5,
              ),
              const SizedBox(width: 5.5),
              Text(
                'С инцидентами',
                style: TextStyle(
                  color: fgColor,
                  fontSize: 12.5,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  letterSpacing: -0.1,
                ),
              ),
              if (hasProblems) ...[
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: red.withValues(alpha: isDark ? 0.20 : 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$problemCount',
                    style: TextStyle(
                      color: red,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Dark mode tile overlay
  // --------------------------------------------------------------------------
  Widget _darkModeTileBuilder(BuildContext context, Widget tileWidget, TileImage tile) {
    return ColorFiltered(
      colorFilter: const ColorFilter.matrix(<double>[
        -0.2126, -0.7152, -0.0722, 0, 255,
        -0.2126, -0.7152, -0.0722, 0, 255,
        -0.2126, -0.7152, -0.0722, 0, 255,
         0,       0,       0,      1,   0,
      ]),
      child: tileWidget,
    );
  }

  // Subtle darkening for light theme: reduce brightness by ~12%, boost contrast
  Widget _lightModeTileBuilder(BuildContext context, Widget tileWidget, TileImage tile) {
    return ColorFiltered(
      colorFilter: const ColorFilter.matrix(<double>[
        1.1,  0,    0,    0, -20,
        0,    1.1,  0,    0, -20,
        0,    0,    1.1,  0, -20,
        0,    0,    0,    1,   0,
      ]),
      child: tileWidget,
    );
  }

  // --------------------------------------------------------------------------
  // Green polylines: boiler house → linked houses (O(BH + LOC) single pass)
  // --------------------------------------------------------------------------
  List<Polyline> _buildPolylines(
    MapDataState data, {
    BoilerHoverScope? hoverScope,
  }) {
    final bhPoints = <int, LatLng>{};
    for (final bh in data.boilerHouses) {
      if (_selectedBoilerHouse != null && bh.id != _selectedBoilerHouse!.id) {
        continue;
      }
      if (bh.latitude == 0 && bh.longitude == 0) continue;
      bhPoints[bh.id] = LatLng(bh.latitude, bh.longitude);
    }
    if (bhPoints.isEmpty) return const [];

    // Мягкая миграция: старые прямые связи «Котельная → Дом» рисуем тонким
    // полупрозрачным пунктиром, а как только к дому подведён реальный участок
    // `PipeSegment` (через `building_entry`) — схематическая прямая скрывается.
    final hasAnyRealNetwork = data.pipeSegments.isNotEmpty;
    final green = AppTheme.green(context);
    final normalColor = green.withValues(
      alpha: hasAnyRealNetwork ? 0.32 : 0.48,
    );
    final dimmedColor = green.withValues(alpha: 0.07);
    final hoveredHaloColor = HeatingNetworkPalette.boiler3dConnectedHouse
        .withValues(alpha: 0.28);
    final hoveredColor = green.withValues(alpha: 0.92);

    final basePolylines = <Polyline>[];
    final highlightedHaloPolylines = <Polyline>[];
    final highlightedPolylines = <Polyline>[];

    for (final loc in data.locations) {
      if (data.connectedLocationIds.contains(loc.id)) {
        continue;
      }
      final bhId = loc.boilerHouseId;
      if (bhId == null) continue;
      final bhPoint = bhPoints[bhId];
      if (bhPoint == null || (loc.latitude == 0 && loc.longitude == 0)) {
        continue;
      }
      final pts = [bhPoint, LatLng(loc.latitude, loc.longitude)];
      if (hoverScope != null) {
        final belongs = bhId == hoverScope.boilerHouseId;
        if (belongs) {
          highlightedHaloPolylines.add(Polyline(
            points: pts,
            color: hoveredHaloColor,
            strokeWidth: 6.5,
          ));
          highlightedPolylines.add(Polyline(
            points: pts,
            color: hoveredColor,
            strokeWidth: 2.6,
            pattern: StrokePattern.dashed(segments: const [8, 5]),
          ));
        } else {
          basePolylines.add(Polyline(
            points: pts,
            color: dimmedColor,
            strokeWidth: 1.0,
            pattern: StrokePattern.dashed(segments: const [6, 6]),
          ));
        }
      } else {
        basePolylines.add(Polyline(
          points: pts,
          color: normalColor,
          strokeWidth: hasAnyRealNetwork ? 1.5 : 2.0,
          pattern: StrokePattern.dashed(segments: const [6, 6]),
        ));
      }
    }
    return [
      ...basePolylines,
      ...highlightedHaloPolylines,
      ...highlightedPolylines,
    ];
  }

  // --------------------------------------------------------------------------
  // User location markers
  // --------------------------------------------------------------------------
  List<Marker> _buildUserMarkers(UsersState usersState) {
    final markers = <Marker>[];
    final green = AppTheme.green(context);
    
    for (final user in usersState.users) {
      if (!usersState.hasLocationFor(user.id)) continue;
      
      final lat = usersState.lastLatFor(user.id)!;
      final lng = usersState.lastLngFor(user.id)!;
      final isOnline = usersState.isUserOnline(user.id);
      final initials = _getUserInitials(user.formattedDisplayName);
      
      markers.add(
        Marker(
          point: LatLng(lat, lng),
          width: 40,
          height: 40,
          child: GestureDetector(
            onTap: () => _showUserLocationPopup(user, isOnline, usersState.lastSeenFor(user.id)),
            child: Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isOnline ? green : Colors.grey.shade600,
                border: Border.all(
                  color: Colors.white,
                  width: 2.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: (isOnline ? green : Colors.grey).withAlpha(100),
                    blurRadius: 8,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: Center(
                child: Text(
                  initials,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    
    return markers;
  }

  String _getUserInitials(String name) {
    final parts = name.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts[0].substring(0, 1).toUpperCase();
    return '${parts[0].substring(0, 1)}${parts[1].substring(0, 1)}'.toUpperCase();
  }

  void _showUserLocationPopup(dynamic user, bool isOnline, DateTime? lastSeen) {
    final theme = Theme.of(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final statusLabel = isOnline
        ? 'Онлайн'
        : (lastSeen != null ? 'Был(а) ${_formatLastSeen(lastSeen)}' : 'Оффлайн');

    showModalBottomSheet(
      context: context,
      backgroundColor: theme.colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IosSheetHeader(
              title: user.formattedDisplayName,
              subtitle: statusLabel,
              icon: Icons.person_pin_circle_rounded,
              iconColor: isOnline ? green : Colors.grey,
              onClose: () => Navigator.pop(ctx),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 28,
                    backgroundColor: isOnline ? green : Colors.grey.shade600,
                    child: Text(
                      _getUserInitials(user.formattedDisplayName),
                      style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700),
                    ),
                  ),
                  const SizedBox(height: 10),
                  IosStatusPill(
                    label: statusLabel,
                    color: isOnline ? green : Colors.grey,
                    showDot: true,
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.my_location_rounded, size: 18),
                          label: const Text('Запросить GPS'),
                          onPressed: () async {
                            final messenger = ScaffoldMessenger.of(context);
                            Navigator.pop(ctx);
                            try {
                              final res = await ref.read(userServiceProvider).pingUserLocation(user.id as int);
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text('📍 ${res['message'] ?? 'Запрос GPS отправлен'}'),
                                  backgroundColor: Colors.teal,
                                ),
                              );
                            } catch (e) {
                              messenger.showSnackBar(
                                SnackBar(content: Text('Не удалось запросить GPS: $e'), backgroundColor: orange),
                              );
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          icon: const Icon(Icons.refresh, size: 18),
                          label: const Text('Обновить'),
                          onPressed: () async {
                            final messenger = ScaffoldMessenger.of(context);
                            Navigator.pop(ctx);
                            try {
                              final loc = await ref.read(userServiceProvider).getLatestUserLocation(user.id as int);
                              final newLat = (loc['latitude'] as num?)?.toDouble();
                              final newLng = (loc['longitude'] as num?)?.toDouble();
                              if (newLat != null && newLng != null) {
                                ref.read(usersWithPresenceProvider.notifier).updateUserLocation(
                                      user.id as int,
                                      newLat,
                                      newLng,
                                      timestamp: loc['timestamp'] != null
                                          ? DateTime.tryParse(loc['timestamp'].toString())
                                          : null,
                                    );
                                messenger.showSnackBar(
                                  SnackBar(
                                    content: Text('📍 ${newLat.toStringAsFixed(5)}, ${newLng.toStringAsFixed(5)}'),
                                    backgroundColor: green,
                                  ),
                                );
                              }
                            } catch (e) {
                              messenger.showSnackBar(
                                SnackBar(content: Text('Координаты недоступны: $e'), backgroundColor: orange),
                              );
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatLastSeen(DateTime dt) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return 'только что';
    if (diff.inMinutes < 60) return '${diff.inMinutes} мин. назад';
    if (diff.inHours < 24) return '${diff.inHours} ч. назад';
    return '${diff.inDays} дн. назад';
  }

  // --------------------------------------------------------------------------
  // Markers (котельные и жилые дома рендерятся единым 3D-слоем Boiler3DBuildingLayer)
  // --------------------------------------------------------------------------
  List<Marker> _buildMarkers(MapDataState data) => const [];

  // --------------------------------------------------------------------------
  // Info Popup (floating callout on pin tap)
  // --------------------------------------------------------------------------
  /// Единый взаимоисключающий слот позиционирования для плавающих мини-карточек:
  /// одновременно на карте может отображаться либо карточка котельной/дома, либо карточка участка.
  Widget _buildActiveMiniCardSlot(
    MapDataState mapVisualData,
    NetworkEditorState editorState, {
    required bool canReadNetwork,
    required bool canWriteNetwork,
  }) {
    if (editorState.isActive) return const SizedBox.shrink();
    if (_tappedItem != null && _tappedPosition != null) {
      return _buildInfoPopup(canReadNetwork: canReadNetwork);
    }
    if (_selectedSegmentUuid != null && !_isSegmentSheetOpen) {
      return _buildPipeSegmentCallout(mapVisualData, canWriteNetwork);
    }
    if (_selectedTemporaryRepairIncident != null) {
      return _buildTemporaryRepairCallout(
        mapVisualData,
        canWriteNetwork: canWriteNetwork,
      );
    }
    if (_selectedSchematicHit != null) {
      final hit = _selectedSchematicHit!;
      return _positionMiniCardSlot(
        SchematicLineMiniCard(
          hit: hit,
          onClose: () => setState(() => _selectedSchematicHit = null),
          onStartRealRoute: canWriteNetwork
              ? () => _startRealRouteFromSchematic(hit)
              : null,
        ),
      );
    }
    return const SizedBox.shrink();
  }

  /// Общая геометрия слота для всех плавающих мини-карточек (Котельная, Дом, Участок трассы, Хомут, Схематическая линия):
  /// строго по центру экрана карты с адаптивной шириной и ограничением высоты (Mobile, Web, macOS, Windows).
  Widget _positionMiniCardSlot(Widget card) {
    final screenSize = MediaQuery.sizeOf(context);
    final isCompact = screenSize.width < 600;
    final maxW = isCompact
        ? math.min(screenSize.width - 32.0, 320.0)
        : math.min(screenSize.width - 48.0, 340.0);
    final maxH = screenSize.height * (isCompact ? 0.65 : 0.72);
    return Positioned.fill(
      child: SafeArea(
        child: Center(
          key: const ValueKey('map_centered_mini_card_slot'),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: maxW,
                maxHeight: maxH,
              ),
              child: SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                child: card,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInfoPopup({required bool canReadNetwork}) {
    final rawData = ref.watch(mapDataProvider);
    final data = _selectedBoilerHouse == null ? ref.watch(filteredMapDataProvider) : rawData;
    final isBoilerHouse = _tappedItem is BoilerHouseResponse;

    if (isBoilerHouse) {
      final tappedBh = _tappedItem as BoilerHouseResponse;
      BoilerHouseResponse? fresh;
      for (final b in rawData.boilerHouses) {
        if (b.id == tappedBh.id) {
          fresh = b;
          break;
        }
      }
      if (fresh == null && !rawData.isLoading) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _tappedItem != null) {
            setState(() {
              _tappedItem = null;
              _tappedPosition = null;
            });
          }
        });
        return const SizedBox.shrink();
      }
      if (fresh != null) {
        _tappedItem = fresh;
      }
      return _buildBoilerHouseCallout(data, canReadNetwork: canReadNetwork);
    } else if (_tappedItem is SavedLocationResponse) {
      final tappedLoc = _tappedItem as SavedLocationResponse;
      SavedLocationResponse? fresh;
      for (final l in rawData.locations) {
        if (l.id == tappedLoc.id) {
          fresh = l;
          break;
        }
      }
      if (fresh == null && !rawData.isLoading) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _tappedItem != null) {
            setState(() {
              _tappedItem = null;
              _tappedPosition = null;
            });
          }
        });
        return const SizedBox.shrink();
      }
      if (fresh != null) {
        _tappedItem = fresh;
      }
      return _buildHouseCallout(data);
    }
    return const SizedBox.shrink();
  }

  Widget _buildBoilerHouseCallout(MapDataState data, {required bool canReadNetwork}) {
    final bh = _tappedItem as BoilerHouseResponse;
    final rawData = ref.watch(mapDataProvider);
    final metrics = BoilerHouseMetrics.fromMapData(bh, rawData);
    final isFilteredHere = _selectedBoilerHouse?.id == bh.id;
    final eqSummary =
        ref.watch(boilerHouseEquipmentSummaryProvider(bh.id)).asData?.value;
    final permissions = ref.watch(permissionStateProvider);
    final liveOverview = permissions.hasPermission(PermissionKey.boilerHouseRead) ||
            permissions.hasPermission(PermissionKey.equipmentRead)
        ? ref.watch(telemetryOverviewProvider.select((items) => items[bh.id]))
        : null;

    return _positionMiniCardSlot(
      BoilerHouseMiniCard(
        boilerHouse: bh,
        metrics: metrics,
        equipmentSummary: eqSummary,
        telemetryOverview: liveOverview,
        isFilteredToThisBoiler: isFilteredHere,
        onOpenFullCard: () => _showBoilerHouseDetailSheet(bh),
        onDraw3DBuilding: permissions.hasPermission(PermissionKey.boilerHouseUpdate)
            ? () => _startDraw3DBoilerBuilding(existingBoilerHouse: bh) : null,
        onClose: _dismissPopup,
        onShowHouses: () => _showHousesForBoilerHouseOnMap(bh),
        onOpenDigitalTwin: () => _openBoilerDigitalTwin(bh),
        onToggleFilterNetwork: canReadNetwork
            ? () {
                HapticFeedback.selectionClick();
                if (isFilteredHere) {
                  setState(() {
                    _selectedBoilerHouse = null;
                    _onlyHousesWithIncidents = false;
                  });
                } else {
                  setState(() {
                    _selectedBoilerHouse = bh;
                    _onlyHousesWithIncidents = false;
                  });
                  if (bh.latitude != 0 || bh.longitude != 0) {
                    _animateCameraTo(LatLng(bh.latitude, bh.longitude), 15.2);
                  }
                }
              }
            : null,
      ),
    );
  }

  Future<void> _resolveTemporaryRepairFromMap(IncidentResponse inc) async {
    if (_resolvingTempRepair) return;
    setState(() => _resolvingTempRepair = true);
    try {
      final isOffline = ref.read(isOfflineProvider);
      final nowIso = DateTime.now().toUtc().toIso8601String();
      if (!isOffline && inc.id > 0) {
        await ref.read(heatingNetworkServiceProvider).resolveTemporaryRepair(inc.id);
      } else {
        await ref.read(syncRepositoryProvider).updateIncidentOffline(
              IncidentUpdate(
                id: inc.id,
                temporaryRepairResolvedAt: nowIso,
              ),
            );
      }
      if (mounted) {
        setState(() => _selectedTemporaryRepairIncident = null);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Перекладка отмечена — хомут снят с карты')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось снять хомут: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _resolvingTempRepair = false);
    }
  }

  Widget _buildTemporaryRepairCallout(
    MapDataState data, {
    required bool canWriteNetwork,
  }) {
    final tapped = _selectedTemporaryRepairIncident!;
    IncidentResponse fresh = tapped;
    for (final i in data.incidents) {
      if (i.id == tapped.id) {
        fresh = i;
        break;
      }
    }
    if (!fresh.hasActiveTemporaryRepair) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedTemporaryRepairIncident != null) {
          setState(() => _selectedTemporaryRepairIncident = null);
        }
      });
      return const SizedBox.shrink();
    }
    PipeSegmentModel? seg;
    if (fresh.pipeSegmentId != null) {
      for (final s in data.pipeSegments) {
        if (!s.isDeleted && s.backendId == fresh.pipeSegmentId) {
          seg = s;
          break;
        }
      }
    }
    final canResolve = canWriteNetwork ||
        ref.read(permissionStateProvider).hasPermission(PermissionKey.incidentUpdate);

    return _positionMiniCardSlot(
      TemporaryRepairMiniCard(
        incident: fresh,
        segment: seg,
        canResolve: canResolve,
        resolving: _resolvingTempRepair,
        onClose: () => setState(() => _selectedTemporaryRepairIncident = null),
        onOpenIncident: () {
          setState(() => _selectedTemporaryRepairIncident = null);
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => IncidentDetailScreen(incidentId: fresh.id),
            ),
          );
        },
        onResolveClamp: canResolve ? () => _resolveTemporaryRepairFromMap(fresh) : null,
      ),
    );
  }

  Widget _buildPipeSegmentCallout(MapDataState data, bool canWriteNetwork) {
    PipeSegmentModel? selectedSeg;
    for (final s in data.pipeSegments) {
      if (!s.isDeleted && s.localUuid == _selectedSegmentUuid) {
        selectedSeg = s;
        break;
      }
    }
    if (selectedSeg == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedSegmentUuid != null) {
          setState(() => _selectedSegmentUuid = null);
        }
      });
      return const SizedBox.shrink();
    }
    final seg = selectedSeg;
    final isEmergency =
        seg.backendId != null && data.emergencySegmentIds.contains(seg.backendId);
    final severity = seg.backendId != null
        ? (data.emergencySegmentColorStatuses[seg.backendId] ?? 'full')
        : 'full';
    final activeClamps = seg.backendId == null
        ? 0
        : data.incidents
            .where((i) => i.hasActiveTemporaryRepair && i.pipeSegmentId == seg.backendId)
            .length;

    return _positionMiniCardSlot(
      PipeSegmentMiniCard(
        segment: seg,
        colorMode: _networkColorMode,
        isEmergency: isEmergency,
        emergencySeverity: severity,
        activeTemporaryRepairsCount: activeClamps,
        onOpenFullCard: () => _openSegmentSheet(seg),
        onClose: () => setState(() => _selectedSegmentUuid = null),
        onContinueFromEnd: canWriteNetwork ? () => _continueSegmentFromEnd(seg) : null,
      ),
    );
  }

  Widget _buildHouseCallout(MapDataState data) {
    final loc = _tappedItem as SavedLocationResponse;
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    
    final linkedBH = (hasRso && loc.boilerHouseId != null)
        ? data.boilerHouses.cast<BoilerHouseResponse?>().firstWhere(
            (bh) => bh!.id == loc.boilerHouseId, 
            orElse: () => null,
          )
        : null;
    
    final houseIncidents = _activeIncidentsForHouse(data, loc.id);
    final outage = HouseOutageSummary.fromActiveIncidents(
      houseIncidents,
      residentsCount: loc.residentsCount ?? 0,
    );

    final accountsCount = loc.accountsCount ?? loc.accounts?.length ?? 0;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final calloutWidth = math.min(screenWidth - 32.0, screenWidth < 600 ? 320.0 : 340.0);

    return _positionMiniCardSlot(
      GestureDetector(
        key: const ValueKey('house_mini_card_surface'),
        onTap: _onPopupTap,
        child: Material(
          color: Colors.transparent,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: calloutWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // Title label
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.96),
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
                    border: Border(
                      top: BorderSide(color: AppTheme.glassBorder(context), width: 0.8),
                      left: BorderSide(color: AppTheme.glassBorder(context), width: 0.8),
                      right: BorderSide(color: AppTheme.glassBorder(context), width: 0.8),
                    ),
                  ),
                  child: Text(
                    loc.name,
                    softWrap: true,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontSize: 12.6,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.15,
                    ),
                  ),
                ),
                // Main card
                Stack(
                  children: [
                    Container(
                      padding: const EdgeInsets.only(left: 14, right: 44, top: 12, bottom: 14),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.97),
                        borderRadius: const BorderRadius.only(
                          topRight: Radius.circular(18),
                          bottomLeft: Radius.circular(18),
                          bottomRight: Radius.circular(18),
                        ),
                        border: Border.all(
                          color: AppTheme.glassBorder(context),
                          width: 0.9,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.28),
                            blurRadius: 18,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (accountsCount > 0) ...[
                            _buildCalloutRow(Icons.receipt_long_rounded, 'Лицевых счетов: $accountsCount'),
                            const SizedBox(height: 4),
                          ],
                          _buildCalloutRow(Icons.people_outline_rounded, 'Жильцов: ${loc.residentsCount ?? 0}'),
                          const SizedBox(height: 7),
                          if (houseIncidents.isEmpty)
                            _buildStatusRow(
                              Icons.check_circle_rounded,
                              hasRso
                                  ? 'Отопление и ГВС подаются'
                                  : 'Нет активных инцидентов',
                              AppTheme.green(context),
                            )
                          else ...[
                            _buildStatusRow(
                              Icons.warning_amber_rounded,
                              _formatIncidentCount(houseIncidents.length),
                              (hasRso && outage.isFullOutage)
                                  ? AppTheme.red(context)
                                  : AppTheme.orange(context),
                            ),
                            if (hasRso) ...[
                              const SizedBox(height: 3),
                              if (outage.hotWaterStopped) ...[
                                _buildStatusRow(
                                  Icons.water_drop_rounded,
                                  'ГВС отключено',
                                  AppTheme.red(context),
                                ),
                                const SizedBox(height: 3),
                              ],
                              if (outage.heatingStopped) ...[
                                _buildStatusRow(
                                  Icons.local_fire_department_rounded,
                                  'Отопление отключено',
                                  AppTheme.red(context),
                                ),
                                const SizedBox(height: 3),
                              ],
                              if (outage.workingServicesLabel != null) ...[
                                _buildStatusRow(
                                  Icons.check_circle_rounded,
                                  outage.workingServicesLabel!,
                                  AppTheme.green(context),
                                ),
                                const SizedBox(height: 3),
                              ],
                              if (outage.affectedResidentsLabel != null) ...[
                                _buildStatusRow(
                                  Icons.people_rounded,
                                  outage.affectedResidentsLabel!,
                                  outage.isFullOutage
                                      ? AppTheme.red(context)
                                      : AppTheme.orange(context),
                                ),
                                const SizedBox(height: 3),
                              ],
                              if (outage.hasActiveTemporaryRepair) ...[
                                _buildStatusRow(
                                  Icons.build_rounded,
                                  'Врем. ремонт: ${outage.temporaryRepairTitle ?? 'Хомут'}',
                                  const Color(0xFFD97706),
                                ),
                                const SizedBox(height: 3),
                              ],
                            ],
                          ],
                          if (linkedBH != null) ...[
                            const SizedBox(height: 4),
                            _buildCalloutRow(
                              Icons.factory_rounded,
                              'Котельная: ${linkedBH.address}',
                            ),
                          ],
                          // Кнопка 2GIS + 3D-контур дома
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              _build2GISButton(loc.latitude, loc.longitude),
                              if (ref
                                  .read(permissionStateProvider)
                                  .hasPermission(PermissionKey.savedLocationUpdate))
                                InkWell(
                                  key: const ValueKey('house_mini_card_edit_3d_btn'),
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    _startDraw3DHouseBuilding(existingHouse: loc);
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: (resolveHouseBuildingKind(loc) ==
                                                  HouseBuildingKind.privateHouse
                                              ? const Color(0xFFD97706)
                                              : const Color(0xFF059669))
                                          .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: (resolveHouseBuildingKind(loc) ==
                                                    HouseBuildingKind.privateHouse
                                                ? const Color(0xFFD97706)
                                                : const Color(0xFF059669))
                                            .withValues(alpha: 0.35),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          resolveHouseBuildingKind(loc) ==
                                                  HouseBuildingKind.privateHouse
                                              ? Icons.cottage_rounded
                                              : Icons.apartment_rounded,
                                          size: 14,
                                          color: resolveHouseBuildingKind(loc) ==
                                                  HouseBuildingKind.privateHouse
                                              ? const Color(0xFFD97706)
                                              : const Color(0xFF059669),
                                        ),
                                        const SizedBox(width: 5),
                                        Text(
                                          '3D · ${resolveHouseBuildingKind(loc).label}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: resolveHouseBuildingKind(loc) ==
                                                    HouseBuildingKind.privateHouse
                                                ? const Color(0xFFD97706)
                                                : const Color(0xFF059669),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    // Close & Open buttons
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          InkWell(
                            key: const ValueKey('house_mini_card_close_btn'),
                            borderRadius: BorderRadius.circular(14),
                            onTap: _dismissPopup,
                            child: Container(
                              width: 28,
                              height: 28,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerHighest
                                    .withValues(alpha: 0.75),
                              ),
                              child: Icon(
                                Icons.close_rounded,
                                size: 16,
                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: AppTheme.accent(context),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.chevron_right_rounded, color: Colors.white, size: 18),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCalloutRow(IconData icon, String text) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: onSurface.withAlpha(140)),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            style: TextStyle(
              color: onSurface.withAlpha(220),
              fontSize: 13,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  Widget _buildStatusRow(IconData icon, String text, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _build2GISButton(double lat, double lng) {
    final accent = AppTheme.accent(context);
    return GestureDetector(
      onTap: () => _open2GIS(lat, lng),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: accent.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.map_rounded, size: 14, color: accent),
            const SizedBox(width: 5),
            Text(
              'Найти в 2ГИС',
              style: TextStyle(
                color: accent,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Подходит ли дом под поисковый запрос.
  ///
  /// Через `AddressSearchHelper`: адрес сверяется нечётко, поэтому
  /// «Айвазовского 2» находит дом «ул. Айвазовского, д. 2А». Простой
  /// `contains` такой дом не нашёл бы. Плюс кадастровый номер — по нему
  /// дом ищут, когда сверяют выгрузку с порталом, а название в
  /// приложении и в Росреестре расходится.
  bool _houseMatches(SavedLocationResponse loc, String query) =>
      AddressSearchHelper.matchesHouse(
        query,
        name: loc.name,
        managementCompany: loc.managementCompanyName,
        cadastralNumber: loc.cadastralNumber,
        fiasHouseGuid: loc.fiasHouseGuid,
      );

  void _open2GIS(double lat, double lng) async {
    final url = Uri.parse('https://2gis.ru/search/$lat,$lng');
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    }
  }

  // --------------------------------------------------------------------------
  // Incident helpers for bottom sheet table/grid
  // --------------------------------------------------------------------------

  DateTime _incidentTimestamp(IncidentResponse inc) {
    final raw = inc.startedAt ?? inc.createdAt;
    if (raw != null) {
      final dt = DateTime.tryParse(raw);
      if (dt != null) return dt;
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  /// Индексирует активные инциденты один раз на снапшот — O(INC) вместо O(LOC * INC).
  void _ensureIncidentIndexes(MapDataState data) {
    if (identical(_indexedIncidentsRef, data.incidents)) return;
    _indexedIncidentsRef = data.incidents;

    final byHouse = <int, List<IncidentResponse>>{};
    final byBoiler = <int, List<IncidentResponse>>{};

    for (final inc in data.incidents) {
      if (inc.status == IncidentStatus.resolved ||
          inc.status == IncidentStatus.closed ||
          inc.isScheduledLocal) {
        continue;
      }

      if (inc.boilerHouseId != null) {
        (byBoiler[inc.boilerHouseId!] ??= <IncidentResponse>[]).add(inc);
      }

      final houseIds = <int>{};
      if (inc.affectedHouseIds != null) {
        houseIds.addAll(inc.affectedHouseIds!);
      }
      if (inc.affectedHouseDetails != null) {
        for (final d in inc.affectedHouseDetails!) {
          houseIds.add(d.savedLocationId);
        }
      }
      for (final locId in houseIds) {
        (byHouse[locId] ??= <IncidentResponse>[]).add(inc);
      }
    }

    int cmpNewest(IncidentResponse a, IncidentResponse b) {
      final tCmp = _incidentTimestamp(b).compareTo(_incidentTimestamp(a));
      if (tCmp != 0) return tCmp;
      return b.id.compareTo(a.id);
    }

    for (final list in byHouse.values) {
      if (list.length > 1) list.sort(cmpNewest);
    }
    for (final list in byBoiler.values) {
      if (list.length > 1) list.sort(cmpNewest);
    }

    _activeIncidentsByHouseCache = byHouse;
    _activeIncidentsByBoilerCache = byBoiler;
  }

  List<IncidentResponse> _activeIncidentsForHouse(
    MapDataState data,
    int locationId,
  ) {
    _ensureIncidentIndexes(data);
    return _activeIncidentsByHouseCache[locationId] ?? const <IncidentResponse>[];
  }

  List<IncidentResponse> _activeIncidentsForBoilerHouse(
    MapDataState data,
    int boilerHouseId,
  ) {
    _ensureIncidentIndexes(data);
    return _activeIncidentsByBoilerCache[boilerHouseId] ?? const <IncidentResponse>[];
  }

  bool _isCriticalIncident(IncidentResponse inc) =>
      inc.supplyFullyStopped == true ||
      inc.resourceHotWaterStopped == 1 ||
      inc.resourceHeatingStopped == 1 ||
      inc.severity == '1';

  Color _statusColorForIncidents(
    BuildContext context,
    List<IncidentResponse> incidents, {
    String? fallbackColorStatus,
  }) {
    if (incidents.any(_isCriticalIncident) || fallbackColorStatus == 'full') {
      return AppTheme.red(context);
    }
    return AppTheme.orange(context);
  }

  /// Правильное русское склонение: «1 инцидент», «2 инцидента», «5 инцидентов».
  String _formatIncidentCount(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod100 >= 11 && mod100 <= 19) return '$count инцидентов';
    if (mod10 == 1) return '$count инцидент';
    if (mod10 >= 2 && mod10 <= 4) return '$count инцидента';
    return '$count инцидентов';
  }

  String _buildBoilerHouseMetaLine(BoilerHouseResponse bh) {
    final parts = <String>[];
    final manager = bh.siteManager?.trim();
    if (manager != null && manager.isNotEmpty && manager != '?') {
      parts.add('Нач.: $manager');
    }
    final section = bh.siteNumber?.trim();
    if (section != null && section.isNotEmpty && section != '?') {
      parts.add('Участок $section');
    }
    return parts.join(' · ');
  }

  Widget _buildMetaChip(
    BuildContext context,
    String text, {
    IconData? icon,
    double? maxWidth,
  }) {
    final cs = Theme.of(context).colorScheme;
    final onSurface = cs.onSurface;
    return Container(
      constraints: maxWidth != null ? BoxConstraints(maxWidth: maxWidth) : null,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: 0.7,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: onSurface.withAlpha(140)),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: onSurface.withAlpha(180),
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResourceMiniPill(
    BuildContext context,
    String label,
    IconData icon,
    Color color,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(isDark ? 48 : 30),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: color.withAlpha(isDark ? 95 : 70),
          width: 0.6,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdaptiveSliverGrid({
    required int itemCount,
    required int columns,
    required double hPad,
    required Widget Function(BuildContext context, int index) itemBuilder,
  }) {
    final gap = columns == 1 ? 8.0 : 10.0;
    final rowCount = (itemCount + columns - 1) ~/ columns;

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 40),
      sliver: SliverList.builder(
        itemCount: rowCount,
        itemBuilder: (context, rowIndex) {
          final isLastRow = rowIndex == rowCount - 1;
          if (columns == 1) {
            return Padding(
              padding: EdgeInsets.only(bottom: isLastRow ? 0 : gap),
              child: itemBuilder(context, rowIndex),
            );
          }

          final start = rowIndex * columns;
          return Padding(
            padding: EdgeInsets.only(bottom: isLastRow ? 0 : gap),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (int c = 0; c < columns; c++) ...[
                  if (c > 0) SizedBox(width: gap),
                  Expanded(
                    child: start + c < itemCount
                        ? itemBuilder(context, start + c)
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  List<Widget> _buildListSlivers(
    MapDataState data, {
    required double hPad,
    required int columns,
    required bool isWide,
  }) {
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    if (!hasRso || _selectedBoilerHouse != null) {
      // В режиме «Только УК» показываем сразу все дома организации; в режиме РСО
      // при выбранной котельной — дома этой котельной.
      final rawData = ref.watch(mapDataProvider);
      final mapFilter = ref.watch(mapFilterProvider);
      final query = ref.watch(mapSearchQueryProvider).trim().toLowerCase();
      final queryFiltered = rawData.locations
          .where((loc) =>
              !hasRso || _selectedScope?.houseIds.contains(loc.id) == true)
          .where((loc) => query.isEmpty || _houseMatches(loc, query))
          .toList();

      // Предвычисляем активные инциденты для каждого дома один раз
      final incidentsByHouse = <int, List<IncidentResponse>>{};
      for (final loc in queryFiltered) {
        final houseIncs = _activeIncidentsForHouse(rawData, loc.id);
        if (houseIncs.isNotEmpty) {
          incidentsByHouse[loc.id] = houseIncs;
        }
      }
      final incidentHousesCount = incidentsByHouse.length;

      final onlyIncidents = hasRso
          ? _onlyHousesWithIncidents
          : mapFilter.showOnlyIncidents;
      final displayedLocations = onlyIncidents
          ? queryFiltered
              .where((loc) => incidentsByHouse.containsKey(loc.id))
              .toList()
          : queryFiltered.toList();

      // Дома с активными инцидентами ВСЕГДА сортируются в начало списка:
      // 1) с инцидентами выше спокойных
      // 2) по убыванию количества активных инцидентов
      // 3) критические (красные) выше предупреждений (оранжевых)
      // 4) по свежести последнего инцидента
      // 5) по названию дома и id
      displayedLocations.sort((a, b) {
        final aIncs = incidentsByHouse[a.id] ?? const <IncidentResponse>[];
        final bIncs = incidentsByHouse[b.id] ?? const <IncidentResponse>[];
        final aHas = aIncs.isNotEmpty;
        final bHas = bIncs.isNotEmpty;
        if (aHas != bHas) return aHas ? -1 : 1;

        if (aHas && bHas) {
          final countCmp = bIncs.length.compareTo(aIncs.length);
          if (countCmp != 0) return countCmp;

          final aCrit = aIncs.any(_isCriticalIncident);
          final bCrit = bIncs.any(_isCriticalIncident);
          if (aCrit != bCrit) return aCrit ? -1 : 1;

          final timeCmp = _incidentTimestamp(bIncs.first)
              .compareTo(_incidentTimestamp(aIncs.first));
          if (timeCmp != 0) return timeCmp;
        }

        final nameCmp = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        if (nameCmp != 0) return nameCmp;
        return a.id.compareTo(b.id);
      });

      final slivers = <Widget>[];
      final count = rawData.directory == null || query.isNotEmpty
          ? queryFiltered.length
          : hasRso ? rawData.directory!.boilerCounts[_selectedBoilerHouse?.id] ?? 0
                   : rawData.directory!.activeCount;

      if (incidentHousesCount > 0 || onlyIncidents) {
        slivers.add(
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: IosSegmentedControl<bool>(
                    segments: {
                      false: 'Все ($count)',
                      true: 'С инцидентами ($incidentHousesCount)',
                    },
                    selected: onlyIncidents,
                    onChanged: (val) {
                      // УК использует один фильтр для списка и карты.
                      // Внутри котельной сохраняем локальную фильтрацию домов.
                      if (!hasRso && mapFilter.showOnlyIncidents != val) {
                        ref.read(mapFilterProvider.notifier).toggleOnlyIncidents();
                      }
                      if (hasRso) setState(() => _onlyHousesWithIncidents = val);
                    },
                  ),
                ),
              ),
            ),
          ),
        );
      }

      if (rawData.directory != null && !onlyIncidents) {
        slivers.add(SliverPadding(
          padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 40),
          sliver: PagedHouseList(
            boilerHouseId: hasRso ? _selectedBoilerHouse?.id : null,
            query: query,
            itemBuilder: (context, loc) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _buildLocationItem(
                context, loc, _activeIncidentsForHouse(rawData, loc.id), isWide: isWide,
              ),
            ),
          ),
        ));
        return slivers;
      }
      if (displayedLocations.isEmpty) {
        final Widget emptyWidget;
        if (onlyIncidents) {
          emptyWidget = IosEmptyState(
            icon: Icons.check_circle_outline_rounded,
            iconColor: AppTheme.green(context),
            title: 'Нет домов с инцидентами',
            subtitle: query.isEmpty
                ? (hasRso
                    ? 'По выбранной котельной нет домов с активными инцидентами'
                    : 'Нет домов с активными инцидентами')
                : 'По запросу «$query» нет домов с активными инцидентами',
            action: FilledButton.tonal(
              onPressed: () {
                if (!hasRso && mapFilter.showOnlyIncidents) {
                  ref.read(mapFilterProvider.notifier).toggleOnlyIncidents();
                }
                _searchController.clear();
                ref.read(mapSearchQueryProvider.notifier).update('');
                setState(() => _onlyHousesWithIncidents = false);
              },
              child: const Text('Показать все дома'),
            ),
          );
        } else if (query.isNotEmpty) {
          emptyWidget = IosEmptyState(
            icon: Icons.search_off_rounded,
            iconColor: AppTheme.accent(context),
            title: 'Дома не найдены',
            subtitle: hasRso
                ? 'По запросу «$query» нет совпадений в этой котельной'
                : 'По запросу «$query» дома не найдены',
          );
        } else {
          emptyWidget = IosEmptyState(
            icon: Icons.home_work_outlined,
            iconColor: AppTheme.accent(context),
            title: hasRso ? 'Нет привязанных домов' : 'Список домов пока пуст',
            subtitle: hasRso
                ? 'Удерживайте точку на карте, чтобы добавить дом к котельной'
                : 'Удерживайте точку на карте, чтобы добавить дом',
          );
        }
        slivers.add(SliverToBoxAdapter(child: emptyWidget));
        return slivers;
      }

      slivers.add(
        _buildAdaptiveSliverGrid(
          itemCount: displayedLocations.length,
          columns: columns,
          hPad: hPad,
          itemBuilder: (context, index) {
            final loc = displayedLocations[index];
            return _buildLocationItem(
              context,
              loc,
              incidentsByHouse[loc.id] ?? const <IncidentResponse>[],
              isWide: isWide,
            );
          },
        ),
      );
      return slivers;
    }

    // ── Список котельных ──
    final totalItems = data.boilerHouses.length;
    if (totalItems == 0) {
      final filter = ref.watch(mapFilterProvider);
      final query = ref.watch(mapSearchQueryProvider).trim();
      final hasFilters = filter.showOnlyIncidents ||
          filter.selectedSection != null ||
          query.isNotEmpty;

      return [
        SliverToBoxAdapter(
          child: IosEmptyState(
            icon: filter.showOnlyIncidents
                ? Icons.check_circle_outline_rounded
                : Icons.search_off_rounded,
            iconColor: filter.showOnlyIncidents
                ? AppTheme.green(context)
                : AppTheme.accent(context),
            title: filter.showOnlyIncidents
                ? 'Нет котельных с инцидентами'
                : 'Ничего не найдено',
            subtitle: hasFilters
                ? 'Попробуйте изменить поисковый запрос или сбросить фильтры'
                : 'Список котельных пока пуст',
            action: hasFilters
                ? FilledButton.tonal(
                    onPressed: () {
                      _searchController.clear();
                      ref.read(mapSearchQueryProvider.notifier).update('');
                      if (filter.selectedSection != null) {
                        ref.read(mapFilterProvider.notifier).setSection(null);
                      }
                      if (filter.showOnlyIncidents) {
                        ref
                            .read(mapFilterProvider.notifier)
                            .toggleOnlyIncidents();
                      }
                    },
                    child: const Text('Сбросить фильтры'),
                  )
                : null,
          ),
        ),
      ];
    }

    return [
      _buildAdaptiveSliverGrid(
        itemCount: totalItems,
        columns: columns,
        hPad: hPad,
        itemBuilder: (context, index) => _buildBoilerHouseItem(
          context,
          data,
          data.boilerHouses[index],
          isWide: isWide,
        ),
      ),
    ];
  }

  Widget _buildBoilerHouseItem(
    BuildContext context,
    MapDataState data,
    BoilerHouseResponse bh, {
    required bool isWide,
  }) {
    final activeIncidents = _activeIncidentsForBoilerHouse(data, bh.id);
    final incidentCount = activeIncidents.length;
    final hasIncident = incidentCount > 0;
    final houseCount = data.directory?.boilerCounts[bh.id] ??
        data.locations.where((loc) => loc.boilerHouseId == bh.id).length;
    final statusColor = hasIncident
        ? _statusColorForIncidents(
            context,
            activeIncidents,
            fallbackColorStatus: data.colorStatusForBoilerHouse(bh.id),
          )
        : AppTheme.orange(context);

    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final metaLine = _buildBoilerHouseMetaLine(bh);

    void openBoilerHouse() {
      _enterBoilerHouse(bh, animateCamera: true);
    }

    final latestIncident = hasIncident ? activeIncidents.first : null;
    final latestTitle = latestIncident != null
        ? ((latestIncident.title != null &&
                latestIncident.title!.trim().isNotEmpty)
            ? latestIncident.title!.trim()
            : 'Инцидент #${latestIncident.id}')
        : null;

    final card = IosGlassCard(
      tintColor: hasIncident ? statusColor : null,
      padding: EdgeInsets.zero,
      onTap: openBoilerHouse,
      onLongPress: () => _flyToBoilerHouseFromTable(bh),
      child: Stack(
        children: [
          if (hasIncident)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: Container(width: 3.5, color: statusColor),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(hasIncident ? 15.5 : 14, 13, 12, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    IosSquircleIcon(
                      icon: Icons.local_fire_department_rounded,
                      color: statusColor,
                      size: 40,
                      soft: true,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            bh.address,
                            softWrap: true,
                            style: TextStyle(
                              color: onSurface,
                              fontSize: isWide ? 14.5 : 14.0,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.2,
                              height: 1.2,
                            ),
                          ),
                          if (metaLine.isNotEmpty) ...[
                            const SizedBox(height: 3),
                            Text(
                              metaLine,
                              softWrap: true,
                              style: TextStyle(
                                color: onSurface.withAlpha(145),
                                fontSize: 12.0,
                                height: 1.22,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (isWide)
                      IosCirclePopupMenuButton<String>(
                        icon: Icons.more_horiz_rounded,
                        tooltip: 'Действия',
                        size: 30,
                        iconSize: 17,
                        onSelected: (action) {
                          switch (action) {
                            case 'open':
                              openBoilerHouse();
                            case 'locate':
                              _flyToBoilerHouseFromTable(bh);
                            case 'incidents':
                              _showBoilerHouseIncidents(bh);
                            case 'edit':
                              _editBoilerHouse(bh);
                            case 'delete':
                              _deleteBoilerHouse(bh);
                          }
                        },
                        itemBuilder: (ctx) => [
                          PopupMenuItem(
                            value: 'open',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.home_work_outlined,
                                  size: 18,
                                  color: AppTheme.accent(ctx),
                                ),
                                const SizedBox(width: 10),
                                const Text('Открыть дома'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'locate',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.location_searching_rounded,
                                  size: 18,
                                  color: AppTheme.green(ctx),
                                ),
                                const SizedBox(width: 10),
                                const Text('Показать на карте'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'incidents',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.warning_amber_rounded,
                                  size: 18,
                                  color: hasIncident
                                      ? statusColor
                                      : AppTheme.accent(ctx),
                                ),
                                const SizedBox(width: 10),
                                const Text('Инциденты'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'edit',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.edit_rounded,
                                  size: 18,
                                  color: AppTheme.orange(ctx),
                                ),
                                const SizedBox(width: 10),
                                const Text('Редактировать'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                  color: AppTheme.red(ctx),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  'Удалить',
                                  style: TextStyle(color: AppTheme.red(ctx)),
                                ),
                              ],
                            ),
                          ),
                        ],
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Icon(
                          Icons.chevron_right_rounded,
                          color: onSurface.withAlpha(80),
                          size: 20,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (hasIncident)
                      Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => _showBoilerHouseIncidents(bh),
                          borderRadius: BorderRadius.circular(12),
                          child: IosStatusPill(
                            label: _formatIncidentCount(incidentCount),
                            color: statusColor,
                            showDot: true,
                          ),
                        ),
                      ),
                    IosStatusPill(
                      label: 'Домов: $houseCount',
                      color: AppTheme.accent(context),
                      icon: Icons.home_rounded,
                    ),
                    if (bh.totalBoilersCount != null &&
                        bh.totalBoilersCount! > 0)
                      _buildMetaChip(
                        context,
                        'Котлов: ${bh.totalBoilersCount}',
                        icon: Icons.heat_pump_outlined,
                      ),
                  ],
                ),
                if (latestTitle != null) ...[
                  const SizedBox(height: 9),
                  Container(
                    width: double.infinity,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: statusColor.withAlpha(isDark ? 28 : 18),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: statusColor.withAlpha(isDark ? 60 : 42),
                        width: 0.6,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 14,
                          color: statusColor,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            latestTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: onSurface,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );

    if (isWide) return card;

    return Slidable(
      key: ValueKey('bh_${bh.id}'),
      endActionPane: ActionPane(
        motion: const ScrollMotion(),
        extentRatio: 0.65,
        children: [
          CustomSlidableAction(
            onPressed: (_) => _deleteBoilerHouse(bh),
            backgroundColor: Colors.transparent,
            padding: EdgeInsets.zero,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppTheme.red(context),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: const Icon(
                    Icons.delete_outline_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Удалить',
                  style: TextStyle(
                    color: onSurface.withAlpha(180),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          CustomSlidableAction(
            onPressed: (_) => _editBoilerHouse(bh),
            backgroundColor: Colors.transparent,
            padding: EdgeInsets.zero,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppTheme.orange(context),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: const Icon(
                    Icons.edit_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Редакт.',
                  style: TextStyle(
                    color: onSurface.withAlpha(180),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          CustomSlidableAction(
            onPressed: (_) => _showBoilerHouseIncidents(bh),
            backgroundColor: Colors.transparent,
            padding: EdgeInsets.zero,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppTheme.accent(context),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: const Icon(
                    Icons.warning_amber_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Инциденты',
                  style: TextStyle(
                    color: onSurface.withAlpha(180),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      child: card,
    );
  }

  Widget _buildLocationItem(
    BuildContext context,
    SavedLocationResponse loc,
    List<IncidentResponse> houseIncidents, {
    required bool isWide,
  }) {
    final hasIncident = houseIncidents.isNotEmpty;
    final statusColor = hasIncident
        ? _statusColorForIncidents(context, houseIncidents)
        : AppTheme.green(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accountsCount = loc.accountsCount ?? loc.accounts?.length ?? 0;

    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    final hotWaterStopped = hasRso &&
        houseIncidents.any(
          (i) => i.resourceHotWaterStopped == 1 || i.supplyFullyStopped == true,
        );
    final heatingStopped = hasRso &&
        houseIncidents.any(
          (i) => i.resourceHeatingStopped == 1 || i.supplyFullyStopped == true,
        );

    final latestIncident = hasIncident ? houseIncidents.first : null;
    final latestTitle = latestIncident != null
        ? ((latestIncident.title != null &&
                latestIncident.title!.trim().isNotEmpty)
            ? latestIncident.title!.trim()
            : 'Инцидент #${latestIncident.id}')
        : null;

    void openHouse() {
      if (hasHouseCoordinates(loc.latitude, loc.longitude)) {
        _animateCameraTo(LatLng(loc.latitude, loc.longitude), 16.5);
      }
      _showHouseDetailSheet(loc);
    }

    final hasMetaChips = (loc.floors != null && loc.floors! > 0) ||
        (loc.residentsCount != null && loc.residentsCount! > 0) ||
        (loc.managementCompanyName != null &&
            loc.managementCompanyName!.trim().isNotEmpty) ||
        accountsCount > 0;

    final card = IosGlassCard(
      tintColor: hasIncident ? statusColor : null,
      padding: EdgeInsets.zero,
      onTap: openHouse,
      onLongPress: () => _flyToLocationFromTable(loc),
      child: Stack(
        children: [
          if (hasIncident)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: Container(width: 3.5, color: statusColor),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(hasIncident ? 15.5 : 14, 13, 12, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // Top row: icon + address + incident pill + menu/chevron
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    IosSquircleIcon(
                      icon: hasIncident
                          ? Icons.warning_amber_rounded
                          : Icons.home_rounded,
                      color: statusColor,
                      size: 40,
                      soft: true,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            loc.name,
                            softWrap: true,
                            style: TextStyle(
                              color: onSurface,
                              fontSize: isWide ? 14.2 : 13.8,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.2,
                              height: 1.2,
                            ),
                          ),
                          if (hasIncident) ...[
                            const SizedBox(height: 5),
                            IosStatusPill(
                              label: _formatIncidentCount(houseIncidents.length),
                              color: statusColor,
                              showDot: true,
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (isWide)
                      IosCirclePopupMenuButton<String>(
                        icon: Icons.more_horiz_rounded,
                        tooltip: 'Действия',
                        size: 30,
                        iconSize: 17,
                        onSelected: (action) {
                          switch (action) {
                            case 'open':
                              openHouse();
                            case 'locate':
                              _flyToLocationFromTable(loc);
                            case 'edit':
                              _editLocation(loc);
                            case 'incidents':
                              _showLocationIncidents(loc);
                            case 'delete':
                              _deleteLocation(loc);
                          }
                        },
                        itemBuilder: (ctx) => [
                          PopupMenuItem(
                            value: 'open',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.open_in_new_rounded,
                                  size: 18,
                                  color: AppTheme.accent(ctx),
                                ),
                                const SizedBox(width: 10),
                                const Text('Открыть карточку'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'locate',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.location_searching_rounded,
                                  size: 18,
                                  color: AppTheme.green(ctx),
                                ),
                                const SizedBox(width: 10),
                                const Text('Показать на карте'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'edit',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.edit_rounded,
                                  size: 18,
                                  color: AppTheme.orange(ctx),
                                ),
                                const SizedBox(width: 10),
                                const Text('Редактировать'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'incidents',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.warning_amber_rounded,
                                  size: 18,
                                  color: hasIncident
                                      ? statusColor
                                      : AppTheme.accent(ctx),
                                ),
                                const SizedBox(width: 10),
                                const Text('Инциденты'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                  color: AppTheme.red(ctx),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  'Удалить',
                                  style: TextStyle(color: AppTheme.red(ctx)),
                                ),
                              ],
                            ),
                          ),
                        ],
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Icon(
                          Icons.chevron_right_rounded,
                          color: onSurface.withAlpha(80),
                          size: 20,
                        ),
                      ),
                  ],
                ),

                // Preview of latest active incident + stopped resource pills
                if (latestTitle != null) ...[
                  const SizedBox(height: 9),
                  Container(
                    width: double.infinity,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: statusColor.withAlpha(isDark ? 30 : 18),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: statusColor.withAlpha(isDark ? 65 : 46),
                        width: 0.65,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              size: 14,
                              color: statusColor,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                latestTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: onSurface,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (hotWaterStopped || heatingStopped) ...[
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 5,
                            runSpacing: 4,
                            children: [
                              if (hotWaterStopped)
                                _buildResourceMiniPill(
                                  context,
                                  'ГВС',
                                  Icons.water_drop_rounded,
                                  AppTheme.red(context),
                                ),
                              if (heatingStopped)
                                _buildResourceMiniPill(
                                  context,
                                  'Отопление',
                                  Icons.local_fire_department_rounded,
                                  AppTheme.red(context),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                // Meta pills: floors, residents, management company, accounts count
                if (hasMetaChips) ...[
                  const SizedBox(height: 9),
                  Wrap(
                    spacing: 6,
                    runSpacing: 5,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (loc.floors != null && loc.floors! > 0)
                        _buildMetaChip(
                          context,
                          '${loc.floors} эт.',
                          icon: Icons.layers_outlined,
                        ),
                      if (loc.residentsCount != null && loc.residentsCount! > 0)
                        _buildMetaChip(
                          context,
                          '${loc.residentsCount} жил.',
                          icon: Icons.people_outline_rounded,
                        ),
                      if (loc.managementCompanyName != null &&
                          loc.managementCompanyName!.trim().isNotEmpty)
                        _buildMetaChip(
                          context,
                          loc.managementCompanyName!.trim(),
                          icon: Icons.business_outlined,
                          maxWidth: 180,
                        ),
                      if (accountsCount > 0)
                        IosStatusPill(
                          label: 'ЛС: $accountsCount',
                          color: AppTheme.accent(context),
                          icon: Icons.receipt_long_rounded,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );

    if (isWide) return card;

    return Slidable(
      key: ValueKey('loc_${loc.id}'),
      endActionPane: ActionPane(
        motion: const ScrollMotion(),
        extentRatio: 0.65,
        children: [
          CustomSlidableAction(
            onPressed: (_) => _deleteLocation(loc),
            backgroundColor: Colors.transparent,
            padding: EdgeInsets.zero,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppTheme.red(context),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: const Icon(
                    Icons.delete_outline_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Удалить',
                  style: TextStyle(
                    color: onSurface.withAlpha(180),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          CustomSlidableAction(
            onPressed: (_) => _editLocation(loc),
            backgroundColor: Colors.transparent,
            padding: EdgeInsets.zero,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppTheme.orange(context),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: const Icon(
                    Icons.edit_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Редакт.',
                  style: TextStyle(
                    color: onSurface.withAlpha(180),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          CustomSlidableAction(
            onPressed: (_) => _showLocationIncidents(loc),
            backgroundColor: Colors.transparent,
            padding: EdgeInsets.zero,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppTheme.accent(context),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: const Icon(
                    Icons.warning_amber_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Инциденты',
                  style: TextStyle(
                    color: onSurface.withAlpha(180),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      child: card,
    );
  }

  Widget _buildFilterChip({
    required String label,
    required bool isSelected,
    required VoidCallback onSelected,
  }) {
    final accent = AppTheme.accent(context);
    final surface = Theme.of(context).colorScheme.surface;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.only(right: 8.0),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onSelected,
          borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: isSelected
                  ? Color.alphaBlend(accent.withValues(alpha: 0.16), surface)
                  : surface,
              borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
              border: Border.all(
                color: isSelected
                    ? accent.withValues(alpha: 0.60)
                    : AppTheme.glassBorder(context),
                width: 0.9,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isSelected) ...[
                  Icon(Icons.check_rounded, size: 13.5, color: accent),
                  const SizedBox(width: 4.5),
                ],
                Text(
                  label,
                  style: TextStyle(
                    color: isSelected ? accent : onSurface.withValues(alpha: 0.88),
                    fontSize: 12.5,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Selected Boiler House Glass Header
  // --------------------------------------------------------------------------
  Widget _buildFilterHeader(
    MapDataState data, {
    required double hPad,
    required bool isWide,
  }) {
    final bh = _selectedBoilerHouse!;
    final rawData = ref.watch(mapDataProvider);
    final activeIncidents = _activeIncidentsForBoilerHouse(rawData, bh.id);
    final incidentCount = activeIncidents.length;
    final houseCount = (!_onlyHousesWithIncidents ? rawData.directory?.boilerCounts[bh.id] : null) ??
        rawData.locations
        .where(
          (loc) =>
              loc.boilerHouseId == bh.id &&
              (!_onlyHousesWithIncidents ||
                  rawData.locationIdsWithIncidents.contains(loc.id)),
        )
        .length;
    final hasIncident = incidentCount > 0;
    final bhStatusColor = hasIncident
        ? _statusColorForIncidents(
            context,
            activeIncidents,
            fallbackColorStatus: data.colorStatusForBoilerHouse(bh.id),
          )
        : AppTheme.orange(context);

    final onSurface = Theme.of(context).colorScheme.onSurface;
    final metaLine = _buildBoilerHouseMetaLine(bh);

    final statusPills = Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IosStatusPill(
          label: 'Домов: $houseCount',
          color: AppTheme.accent(context),
          icon: Icons.home_rounded,
        ),
        if (hasIncident)
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => _showBoilerHouseIncidents(bh),
              borderRadius: BorderRadius.circular(12),
              child: IosStatusPill(
                label: 'Инцидентов: $incidentCount',
                color: AppTheme.red(context),
                showDot: true,
              ),
            ),
          ),
      ],
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 10),
      child: IosGlassCard(
        tintColor: hasIncident ? bhStatusColor : null,
        padding: EdgeInsets.zero,
        child: Stack(
          children: [
            if (hasIncident)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                child: Container(width: 3.5, color: bhStatusColor),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(hasIncident ? 15.5 : 14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      IosCircleIconButton(
                        icon: Icons.arrow_back_ios_new_rounded,
                        tooltip: 'К списку котельных',
                        size: 34,
                        iconSize: 16,
                        onPressed: _clearBoilerHouseFilter,
                      ),
                      const SizedBox(width: 10),
                      IosSquircleIcon(
                        icon: Icons.local_fire_department_rounded,
                        color: bhStatusColor,
                        size: 36,
                        soft: true,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              bh.address,
                              softWrap: true,
                              style: TextStyle(
                                color: onSurface,
                                fontWeight: FontWeight.w700,
                                fontSize: isWide ? 14.5 : 14.0,
                                height: 1.2,
                                letterSpacing: -0.2,
                              ),
                            ),
                            if (metaLine.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                metaLine,
                                softWrap: true,
                                style: TextStyle(
                                  color: onSurface.withAlpha(145),
                                  fontSize: 12.0,
                                  height: 1.22,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (isWide) ...[
                        const SizedBox(width: 12),
                        statusPills,
                      ],
                    ],
                  ),
                  if (!isWide) ...[
                    const SizedBox(height: 10),
                    statusPills,
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Boiler House Detail Bottom Sheet (Шаг 2: полная карточка котельной)
  // --------------------------------------------------------------------------
  void _openBoilerDigitalTwin(BoilerHouseResponse bh) {
    setState(() {
      _tappedItem = null;
      _tappedPosition = null;
    });
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => BoilerDigitalTwinScreen(
          boilerHouseId: bh.id,
          initialTitle: boilerHouseDisplayTitle(bh),
          onOpenIncidentById: (incidentId) {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => IncidentDetailScreen(incidentId: incidentId),
              ),
            );
          },
        ),
      ),
    );
  }

  void _showBoilerHouseDetailSheet(BoilerHouseResponse bh) {
    setState(() {
      _tappedItem = null;
      _tappedPosition = null;
    });
    showBoilerHouseDetailSheet(
      context,
      initialBoilerHouse: bh,
      onOpenHouse: _showHouseDetailSheet,
      onEditBoilerHouse: _editBoilerHouse,
      onDeleteBoilerHouse: _deleteBoilerHouse,
      onShowNetworkOnMap: (targetBh) {
        _enterBoilerHouse(targetBh, animateCamera: true, expandSheet: false);
      },
      onOpenNetworkEditor: (targetBh) {
        _enterBoilerHouse(targetBh, animateCamera: true, expandSheet: false);
        _enterNetworkEditor();
      },
      onDraw3DBuilding: (targetBh) {
        _startDraw3DBoilerBuilding(existingBoilerHouse: targetBh);
      },
      onOpenDigitalTwin: _openBoilerDigitalTwin,
      onCreateIncident: (targetBh) {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => IncidentFormScreen(
              presetBoilerHouseId: targetBh.id,
            ),
          ),
        );
      },
      onOpenIncident: (inc) {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => IncidentDetailScreen(incidentId: inc.id),
          ),
        );
      },
      onOpenAllIncidents: _showBoilerHouseIncidents,
    );
  }

  // --------------------------------------------------------------------------
  // House Detail Bottom Sheet
  // --------------------------------------------------------------------------
  void _showHouseDetailSheet(SavedLocationResponse initialLoc) {
    showHouseDetailSheet(
      context,
      initialLocation: initialLoc,
      onEditLocation: _editLocation,
      onDraw3DBuilding: (loc) => _startDraw3DHouseBuilding(existingHouse: loc),
      onDeleteLocation: _deleteLocation,
      onOpenBoilerIncidents: _showBoilerHouseIncidents,
      onOpenLocationIncidents: _showLocationIncidents,
      onEditBoilerHouse: _editBoilerHouse,
    );
  }

  Future<void> _deleteBoilerHouse(BoilerHouseResponse bh) async {
    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: const Text(offlineNotPermittedMessage), backgroundColor: AppTheme.red(context)),
        );
      }
      return;
    }
    // Сервер снимает привязки домов и удаляет инциденты котельной.
    if (ref.read(isOfflineProvider)) {
      _showOnlineOnly('Удаление котельной');
      return;
    }
    final isRsoOnly = ref.read(currentOrganizationFunctionProvider).isRsoOnly;
    final confirm = await showIosConfirmDialog(
      context,
      title: 'Удалить котельную?',
      message: 'Котельная «${bh.address}» и её инциденты будут удалены.\n\n'
          'Дома и лицевые счета сохранятся. '
          '${isRsoOnly ? 'Дома без ручного решения о возврате будут сняты с баланса и исключены из расчётов и отчётов.' : 'У домов больше не будет привязки к этой котельной.'}',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    
    if (confirm && mounted) {
      try {
        await ref.read(boilerHouseServiceProvider).deleteBoilerHouse(bh.id);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Котельная удалена')));
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка удаления: $e')));
        }
      }
    }
  }

  void _showOnlineOnly(String action) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('$action доступно только при связи с сервером'),
      backgroundColor: AppTheme.orange(context),
    ));
  }

  Future<void> _editBoilerHouse(BoilerHouseResponse bh) async {
    final result = await showDialog<BoilerHouseResponse>(
      context: context,
      builder: (context) => BoilerHouseFormDialog(
        position: LatLng(bh.latitude, bh.longitude),
        initialBoilerHouse: bh,
      ),
    );
    
    if (result != null && mounted) {
      setState(() {
        _autoDetectedBuildingPolygons.remove(result.id);
        _autoDetectedBuildingHeightsM.remove(result.id);
        _buildingFootprintAttemptedCoords.remove(result.id);
      });
      _scheduleFootprints();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Котельная успешно обновлена')),
      );
    }
  }

  void _showBoilerHouseIncidents(BoilerHouseResponse bh) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => IncidentListScreen(
          boilerHouseId: bh.id,
          boilerHouseName: bh.address,
        ),
      ),
    );
  }

  Future<void> _deleteLocation(SavedLocationResponse loc) async {
    // 1. Проверяем, привязан ли дом к инцидентам
    final syncRepo = ref.read(syncRepositoryProvider);
    final linkedIncidents = await syncRepo.getIncidentsForLocation(loc.id);

    if (linkedIncidents.isNotEmpty) {
      // Показываем предупреждение с информацией об инцидентах
      if (!mounted) return;
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Дом привязан к инцидентам'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Дом «${loc.name}» привязан к ${linkedIncidents.length} инцидент${_incidentDeclension(linkedIncidents.length)}:',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                ...linkedIncidents.map((inc) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        inc.status == IncidentStatus.resolved || inc.status == IncidentStatus.closed
                            ? Icons.check_circle_outline
                            : Icons.warning_amber_rounded,
                        size: 18,
                        color: inc.status == IncidentStatus.resolved || inc.status == IncidentStatus.closed
                            ? AppTheme.green(ctx)
                            : AppTheme.orange(ctx),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${inc.title ?? "№${inc.id}"} (${inc.status?.title ?? "?"})',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                )),
                const SizedBox(height: 8),
                Text(
                  'Вы можете отсоединить дом от этих инцидентов и удалить его, либо отменить удаление.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(150),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Отмена'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
              onPressed: () => Navigator.pop(ctx, 'detach_delete'),
              child: const Text('Отсоединить и удалить'),
            ),
          ],
        ),
      );

      if (action != 'detach_delete') return;
    } else {
      // Обычный диалог подтверждения без инцидентов.
      // Проверка mounted нужна и здесь: getIncidentsForLocation выше — await,
      // в ветке с инцидентами такая проверка есть, в этой её забыли.
      if (!mounted) return;
      final confirm = await showIosConfirmDialog(
        context,
        title: 'Удалить дом?',
        message: 'Вы уверены, что хотите удалить дом ${loc.name}?',
        confirmLabel: 'Удалить',
        isDestructive: true,
        icon: Icons.delete_outline_rounded,
      );
      if (!confirm) return;
    }

    // 2. Выполняем удаление
    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: const Text(offlineNotPermittedMessage), backgroundColor: AppTheme.red(context)),
        );
      }
      return;
    }
    // OFFLINE: сервер может отказать (у дома счета и тарифы) и спросить
    // подтверждение — без связи этот диалог невозможен.
    if (ref.read(isOfflineProvider)) {
      _showOnlineOnly('Удаление дома');
      return;
    }
    try {
      await ref.read(locationServiceProvider).deleteSavedLocation(loc.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Дом удален')));
      }
    } on DioException catch (e) {
      if (e.response?.statusCode == 409 && mounted) {
        // Дом с привязанными данными — показываем предупреждение.
        final data = e.response?.data;
        final blockers = data is Map ? data['blockers'] as Map? : null;
        final accounts = blockers?['accounts'] ?? 0;
        final tariffs = blockers?['tariffs'] ?? 0;

        final forceConfirm = await showIosConfirmDialog(
          context,
          title: 'Дом с данными',
          message: 'У дома ${loc.name} привязаны:\n'
              '• Лицевых счетов: $accounts\n'
              '• Тарифов: $tariffs\n\n'
              'Удаление уничтожит все связанные данные безвозвратно.',
          confirmLabel: 'Удалить всё',
          isDestructive: true,
          icon: Icons.warning_amber_rounded,
        );
        if (forceConfirm) {
          try {
            await ref.read(locationServiceProvider).deleteSavedLocation(loc.id, force: true);
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Дом и все данные удалены')),
              );
            }
          } catch (e2) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Ошибка удаления: $e2')),
              );
            }
          }
        }
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка удаления: $e')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка удаления: $e')));
      }
    }
  }

  /// Склонение слова «инцидент» для числительных
  String _incidentDeclension(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod100 >= 11 && mod100 <= 19) return 'ам';
    if (mod10 == 1) return 'у';
    if (mod10 >= 2 && mod10 <= 4) return 'ам';
    return 'ам';
  }

  Future<void> _editLocation(SavedLocationResponse loc) async {
    final result = await showDialog<SavedLocationResponse>(
      context: context,
      builder: (context) => HouseFormDialog(
        position: LatLng(loc.latitude, loc.longitude),
        boilerHouseId: loc.boilerHouseId ?? 0,
        initialLocation: loc,
      ),
    );
    
    if (result != null && mounted) {
      setState(() {
        _autoDetectedHousePolygons.remove(result.id);
        _autoDetectedHouseHeightsM.remove(result.id);
        _houseFootprintAttemptedCoords.remove(result.id);
      });
      _scheduleFootprints();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Дом успешно обновлен')),
      );
    }
  }

  void _showLocationIncidents(SavedLocationResponse loc) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => IncidentListScreen(
          locationId: loc.id,
          locationName: loc.name,
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Предзагрузка тайлов соседних уровней зума (мягко батчами + отмена при движении)
  // --------------------------------------------------------------------------

  /// Вызывается когда карта «успокоилась» (1200мс без движения).
  /// Бережно предзагружает до 18 ближайших тайлов соседних зумов батчами по 3,
  /// прерываясь сразу при новом движении карты и полностью пропуская работу офлайн.
  Future<void> _preloadAdjacentZoomTiles() async {
    if (!mounted || ref.read(isOfflineProvider)) return;

    final generation = _preloadGeneration;
    final camera = _mapController.camera;
    final currentZoom = camera.zoom.round();
    final bounds = camera.visibleBounds;
    final tileConfig = ref.read(resolvedMapTileSourceProvider);

    final urls = <String>[];
    for (final targetZoom in [currentZoom + 1, currentZoom - 1]) {
      if (targetZoom < 3 || targetZoom > tileConfig.maxNativeZoom) continue;

      final minX = _lngToTileX(bounds.west, targetZoom);
      final maxX = _lngToTileX(bounds.east, targetZoom);
      final minY = _latToTileY(bounds.north, targetZoom);
      final maxY = _latToTileY(bounds.south, targetZoom);

      final tileCount = (maxX - minX + 1) * (maxY - minY + 1);
      if (tileCount > 24) continue;

      for (var x = minX; x <= maxX; x++) {
        for (var y = minY; y <= maxY; y++) {
          final url = _buildTileUrl(
            tileConfig.urlTemplate,
            targetZoom,
            x,
            y,
            tileConfig.subdomains,
          );
          if (_prefetchedTileUrls.contains(url)) continue;
          urls.add(url);
          if (urls.length >= 18) break;
        }
        if (urls.length >= 18) break;
      }
      if (urls.length >= 18) break;
    }

    if (urls.isEmpty) return;

    const batchSize = 3;
    for (var i = 0; i < urls.length; i += batchSize) {
      if (!mounted || generation != _preloadGeneration || ref.read(isOfflineProvider)) return;
      final end = math.min(i + batchSize, urls.length);
      final batch = urls.sublist(i, end);
      await Future.wait(
        batch.map((url) async {
          final ok = await CachedTileProviderManager.instance.prefetchTile(url);
          if (ok) {
            if (_prefetchedTileUrls.length > 500) {
              _prefetchedTileUrls.clear();
            }
            _prefetchedTileUrls.add(url);
          }
        }),
      );
    }
  }

  /// Конвертирует долготу → номер тайла по X (Slippy Map Tilenames)
  int _lngToTileX(double lng, int zoom) {
    return ((lng + 180.0) / 360.0 * (1 << zoom))
        .floor()
        .clamp(0, (1 << zoom) - 1);
  }

  /// Конвертирует широту → номер тайла по Y (Slippy Map Tilenames)
  int _latToTileY(double lat, int zoom) {
    final latRad = lat * math.pi / 180.0;
    return ((1.0 -
                    math.log(math.tan(latRad) + 1.0 / math.cos(latRad)) /
                        math.pi) /
                2.0 *
                (1 << zoom))
        .floor()
        .clamp(0, (1 << zoom) - 1);
  }

  /// Строит URL тайла из шаблона (заменяет {z}, {x}, {y}, {s})
  String _buildTileUrl(
    String template, int z, int x, int y, List<String> subdomains,
  ) {
    var url = template
        .replaceAll('{z}', z.toString())
        .replaceAll('{x}', x.toString())
        .replaceAll('{y}', y.toString());
    if (subdomains.isNotEmpty) {
      url = url.replaceAll('{s}', subdomains[(x + y) % subdomains.length]);
    }
    return url;
  }

}

/// Shake-обёртка для кнопки при наличии непрочитанных сообщений
class _UnreadShakeWrapper extends StatefulWidget {
  final Widget child;
  final int unreadCount;
  const _UnreadShakeWrapper({required this.child, required this.unreadCount});

  @override
  State<_UnreadShakeWrapper> createState() => _UnreadShakeWrapperState();
}

class _UnreadShakeWrapperState extends State<_UnreadShakeWrapper>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    // M30: короткий разовый сигнал при появлении/росте непрочитанных,
    // без бесконечного встряхивания каждые 2,2 сек.
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 620),
    );
    _animation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0, end: -3.5), weight: 18),
      TweenSequenceItem(tween: Tween(begin: -3.5, end: 3.5), weight: 22),
      TweenSequenceItem(tween: Tween(begin: 3.5, end: -2.2), weight: 22),
      TweenSequenceItem(tween: Tween(begin: -2.2, end: 2.2), weight: 20),
      TweenSequenceItem(tween: Tween(begin: 2.2, end: 0), weight: 18),
    ]).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    _controller.forward(from: 0);
  }

  @override
  void didUpdateWidget(covariant _UnreadShakeWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.unreadCount > oldWidget.unreadCount) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Transform.translate(
          offset: Offset(_animation.value, 0),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}

/// Синяя пульсирующая точка текущего местоположения в стиле Apple Maps iOS.
class _MyLocationDot extends StatefulWidget {
  final Color color;

  const _MyLocationDot({required this.color});

  @override
  State<_MyLocationDot> createState() => _MyLocationDotState();
}

class _MyLocationDotState extends State<_MyLocationDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final pulseScale = 0.85 + _controller.value * 0.35;
          final pulseAlpha = ((1 - _controller.value) * 90 + 30).round();
          return Stack(
            alignment: Alignment.center,
            children: [
              Transform.scale(
                scale: pulseScale,
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.color.withAlpha(pulseAlpha),
                  ),
                ),
              ),
              child!,
            ],
          );
        },
        child: Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.color,
            border: Border.all(color: Colors.white, width: 2.6),
            boxShadow: [
              BoxShadow(
                color: widget.color.withAlpha(110),
                blurRadius: 6,
                spreadRadius: 1,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Плавающая iOS 27.2.1 Liquid Glass пилюля Apple Maps внизу по центру.
/// Появляется только когда нижняя шторка полностью скрыта (`size <= 0.04`),
/// изолируя подписку на [DraggableScrollableController] от [MapScreen].
class _CollapsedSheetPill extends StatelessWidget {
  final DraggableScrollableController sheetController;
  final String label;
  final int incidentCount;
  final VoidCallback onExpand;

  const _CollapsedSheetPill({
    required this.sheetController,
    required this.label,
    required this.incidentCount,
    required this.onExpand,
  });

  void _triggerExpand() {
    HapticFeedback.selectionClick();
    onExpand();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final pillRadius = BorderRadius.circular(AppTheme.pillCornerRadius);

    final pillBody = Semantics(
      button: true,
      label: 'Показать таблицу: $label',
      child: Tooltip(
        message: 'Показать список объектов',
        child: GestureDetector(
          onVerticalDragEnd: (details) {
            if ((details.primaryVelocity ?? 0) < 0) {
              _triggerExpand();
            }
          },
          child: IosMapLiquidGlass(
            borderRadius: pillRadius,
            inkWellKey: const ValueKey('collapsed_sheet_pill'),
            onTap: _triggerExpand,
            child: SizedBox(
              height: 40,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 15),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.keyboard_arrow_up_rounded,
                      size: 19,
                      color: colorScheme.onSurface.withValues(alpha: 0.85),
                    ),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 200),
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colorScheme.onSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    if (incidentCount > 0) ...[
                      const SizedBox(width: 8),
                      Tooltip(
                        message: 'Активных инцидентов: $incidentCount',
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.red(context),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.warning_amber_rounded,
                                size: 11,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                'Инцид.: $incidentCount',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  height: 1.15,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: sheetController,
        child: pillBody,
        builder: (context, child) {
          final size = sheetController.isAttached ? sheetController.size : 0.5;
          final isVisible = size <= 0.04;
          return IgnorePointer(
            ignoring: !isVisible,
            child: AnimatedSlide(
              offset: isVisible ? Offset.zero : const Offset(0, 0.35),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              child: AnimatedOpacity(
                opacity: isVisible ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                child: child,
              ),
            ),
          );
        },
      ),
    );
  }
}
