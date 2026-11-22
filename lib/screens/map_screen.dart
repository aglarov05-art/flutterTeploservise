import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import '../services/incident_schedule_manager.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:image_picker/image_picker.dart';
import '../providers/cached_tile_provider.dart';
import 'incident_list_screen.dart';
import 'action_log_list_screen.dart';
import 'profile_screen.dart';
import 'settings_screen.dart';
import 'incident_reports_screen.dart';
import 'data_import_screen.dart';
import 'management_company_list_screen.dart';
import 'accounts_list_screen.dart';
import '../providers/offline_edit_permission.dart';
import '../widgets/connectivity_banner.dart';
import '../providers/map_providers.dart';
import '../providers/incident_providers.dart';
import '../models/boiler_house_models.dart';
import '../models/location_models.dart';
import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../services/location_service.dart';
import '../services/permission_service.dart';
import '../services/base_api_service.dart';
import '../services/user_service.dart';
import '../widgets/house_document_upload_dialog.dart';
import '../utils/address_search_helper.dart';
import '../utils/app_theme.dart';
import '../providers/map_tile_provider.dart';
import '../services/chat_read_service.dart';
import '../widgets/base_card.dart';
import '../widgets/fullscreen_image_viewer.dart';
import '../widgets/boiler_house_form_dialog.dart';
import '../widgets/house_form_dialog.dart';
import '../widgets/house_incident_form_dialog.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import '../services/boiler_house_service.dart';
import '../providers/user_presence_provider.dart';
import '../repositories/sync_repository.dart';
import '../providers/connectivity_provider.dart';
import '../utils/offline_write.dart';
import '../widgets/sync_status_badge.dart';
import '../widgets/offline_guard.dart';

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

  /// Currently tapped item for the info popup
  dynamic _tappedItem; // BoilerHouseResponse or SavedLocationResponse
  LatLng? _tappedPosition;

  final DraggableScrollableController _sheetController = DraggableScrollableController();
  bool _isSheetHidden = false;
  bool _isMenuOpen = false;

  /// Предзагрузка тайлов соседних уровней зума
  Timer? _preloadTimer;
  StreamSubscription? _mapEventSubscription;

  /// Cached markers to avoid rebuilding the entire list on unrelated state changes
  List<Marker> _cachedMarkers = [];
  List<Polyline> _cachedPolylines = [];
  /// Tracks which boiler house is selected for marker filtering (to invalidate cache)
  int? _cachedSelectedBhId;
  /// Tracks which item is tapped (to invalidate cache for selection highlight)
  dynamic _cachedTappedItem;
  /// Tracks marker-relevant data to avoid rebuilding on unrelated state changes
  int _cachedBhCount = -1;
  int _cachedLocCount = -1;
  Set<int> _cachedBhIncidentIds = {};
  Set<int> _cachedLocIncidentIds = {};
  /// Отслеживаем цветовые статусы котельных (включаем в условие needsRebuild)
  Map<int, String> _cachedBhColorStatuses = {};
  /// Отслеживаем цветовые статусы домов per-location (iOS-паритет)
  Map<int, String> _cachedLocColorStatuses = {};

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

  void _onBoilerHouseMarkerTap(BoilerHouseResponse bh) {
    setState(() {
      _tappedItem = bh;
      _tappedPosition = LatLng(bh.latitude, bh.longitude);
    });
    // Не двигаем карту при нажатии — только показываем popup
  }

  StreamSubscription<void>? _refreshSubscription;

  @override
  void initState() {
    super.initState();
    // Force a complete rebuild of the map data if a global refresh is triggered
    _refreshSubscription = ref.read(globalRefreshEventControllerProvider).stream.listen((_) {
      if (mounted) {
        ref.invalidate(mapDataProvider);
      }
    });

    // Предзагрузка тайлов: когда карта перестаёт двигаться на 500мс,
    // фоново загружаем тайлы для следующего уровня зума
    _mapEventSubscription = _mapController.mapEventStream.listen((_) {
      _preloadTimer?.cancel();
      _preloadTimer = Timer(const Duration(milliseconds: 500), _preloadAdjacentZoomTiles);
    });
  }

  @override
  void dispose() {
    _preloadTimer?.cancel();
    _mapEventSubscription?.cancel();
    _refreshSubscription?.cancel();
    _zoomAnimation?.dispose();
    _searchController.dispose();
    _mapController.dispose();
    _sheetController.dispose();
    super.dispose();
  }

  /// Контроллер плавного приближения. Храним, чтобы прервать предыдущую
  /// анимацию, если пользователь сразу зажал другой объект.
  AnimationController? _zoomAnimation;

  /// Плавно приближает камеру к точке.
  ///
  /// `MapController.move()` ставит камеру мгновенно — на долгом удержании
  /// это выглядит как рывок. Здесь центр и зум интерполируются за
  /// ~600 мс с замедлением к концу.
  void _animateCameraTo(LatLng target, double targetZoom) {
    _zoomAnimation?.dispose();

    final camera = _mapController.camera;
    final startCenter = camera.center;
    final startZoom = camera.zoom;

    final controller = AnimationController(
      duration: const Duration(milliseconds: 600),
      vsync: this,
    );
    _zoomAnimation = controller;

    final curve = CurvedAnimation(parent: controller, curve: Curves.easeOutCubic);

    controller.addListener(() {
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
      if (status == AnimationStatus.completed) {
        controller.dispose();
        if (_zoomAnimation == controller) _zoomAnimation = null;
      }
    });

    controller.forward();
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
    setState(() {
      _tappedItem = loc;
      _tappedPosition = LatLng(loc.latitude, loc.longitude);
    });
    // Не двигаем карту при нажатии — только показываем popup
  }

  void _onPopupTap() {
    if (_tappedItem is BoilerHouseResponse) {
      setState(() {
        _selectedBoilerHouse = _tappedItem as BoilerHouseResponse;
        _tappedItem = null;
        _tappedPosition = null;
      });
      _expandSheet();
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
    });
  }

  void _onMapTap() {
    setState(() {
      _isMenuOpen = false;
    });

    if (_tappedItem != null) {
      _dismissPopup();
    } else {
      _toggleSheet();
    }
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
    final camera = _mapController.camera;
    final data = ref.read(filteredMapDataProvider);

    Object? best;
    double bestDistance = _longPressHitRadius;

    void consider(Object item, double lat, double lng) {
      if (lat == 0 && lng == 0) return;
      final p = camera.latLngToScreenPoint(LatLng(lat, lng));
      final d = (Offset(p.x, p.y) - screenPoint).distance;
      if (d <= bestDistance) {
        bestDistance = d;
        best = item;
      }
    }

    // Дома проверяем первыми: они мельче котельных, и при наложении
    // выбрать нужно именно дом, иначе до него не добраться.
    for (final loc in data.locations) {
      if (loc.boilerHouseId == null || loc.boilerHouseId == 0) continue;
      if (_selectedBoilerHouse != null &&
          loc.boilerHouseId != _selectedBoilerHouse!.id) {
        continue;
      }
      consider(loc, loc.latitude, loc.longitude);
    }
    for (final bh in data.boilerHouses) {
      if (_selectedBoilerHouse != null && bh.id != _selectedBoilerHouse!.id) {
        continue;
      }
      consider(bh, bh.latitude, bh.longitude);
    }
    return best;
  }

  Future<void> _onMapLongPress(TapPosition tapPosition, LatLng point) async {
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
    if (_selectedBoilerHouse == null) {
      // Create Boiler House
      if (!perms.hasPermission(PermissionKey.boilerHouseCreate)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Нет прав на создание котельных'), backgroundColor: Colors.red),
          );
        }
        return;
      }
      final result = await showDialog<BoilerHouseResponse>(
        context: context,
        builder: (context) => BoilerHouseFormDialog(position: point),
      );
      
      if (result != null) {
        ref.invalidate(mapDataProvider);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Котельная успешно добавлена')),
          );
        }
      }
    } else {
      // Create House linked to selected Boiler House
      if (!perms.hasPermission(PermissionKey.savedLocationCreate)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Нет прав на создание адресов'), backgroundColor: Colors.red),
          );
        }
        return;
      }
      final result = await showDialog<SavedLocationResponse>(
        context: context,
        builder: (context) => HouseFormDialog(
          position: point,
          boilerHouseId: _selectedBoilerHouse!.id,
        ),
      );
      
      if (result != null) {
        ref.invalidate(mapDataProvider);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Дом успешно добавлен')),
          );
          _showHouseDetailSheet(result);
        }
      }
    }
  }

  void _toggleSheet() {
    if (_sheetController.size > 0.1) {
      _sheetController.animateTo(0.05, duration: const Duration(milliseconds: 300), curve: Curves.easeInOut);
      setState(() => _isSheetHidden = true);
    } else {
      _sheetController.animateTo(0.5, duration: const Duration(milliseconds: 300), curve: Curves.easeInOut);
      setState(() => _isSheetHidden = false);
    }
  }

  void _expandSheet() {
    _sheetController.animateTo(0.5, duration: const Duration(milliseconds: 300), curve: Curves.easeInOut);
    setState(() => _isSheetHidden = false);
  }

  void _clearBoilerHouseFilter() {
    setState(() {
      _selectedBoilerHouse = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    // Инициализируем менеджер расписания для автообновления пинов
    ref.watch(incidentScheduleManagerProvider);

    final mapData = ref.watch(filteredMapDataProvider);
    final sections = ref.watch(mapSectionsProvider);


    final tileConfig = ref.watch(resolvedMapTileSourceProvider);
    final usersState = ref.watch(usersWithPresenceProvider);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          // 1. FlutterMap Layer
          Positioned.fill(
            child: GestureDetector(
              onTap: _onMapTap,
              child: Builder(builder: (context) {
                // Rebuild markers only when marker-RELEVANT data actually changed,
                // not on every MapDataState reference change. This prevents
                // rapid rebuilds from multiple WebSocket updates.
                final selectedBhId = _selectedBoilerHouse?.id;
                final needsRebuild = _cachedMarkers.isEmpty ||
                    _cachedSelectedBhId != selectedBhId ||
                    !identical(_cachedTappedItem, _tappedItem) ||
                    _cachedBhCount != mapData.boilerHouses.length ||
                    _cachedLocCount != mapData.locations.length ||
                    !_setsEqual(_cachedBhIncidentIds, mapData.boilerHouseIdsWithIncidents) ||
                    !_setsEqual(_cachedLocIncidentIds, mapData.locationIdsWithIncidents) ||
                    !_mapsEqual(_cachedBhColorStatuses, mapData.boilerHouseColorStatuses) ||
                    !_mapsEqual(_cachedLocColorStatuses, mapData.locationColorStatuses);
                if (needsRebuild) {
                  _cachedMarkers = _buildMarkers(mapData);
                  _cachedPolylines = _buildPolylines(mapData);
                  _cachedSelectedBhId = selectedBhId;
                  _cachedTappedItem = _tappedItem;
                  _cachedBhCount = mapData.boilerHouses.length;
                  _cachedLocCount = mapData.locations.length;
                  _cachedBhIncidentIds = Set.of(mapData.boilerHouseIdsWithIncidents);
                  _cachedLocIncidentIds = Set.of(mapData.locationIdsWithIncidents);
                  _cachedBhColorStatuses = Map.of(mapData.boilerHouseColorStatuses);
                  _cachedLocColorStatuses = Map.of(mapData.locationColorStatuses);
                }
                return RepaintBoundary(
                  child: FlutterMap(
                    key: const ValueKey('main_map'),
                    mapController: _mapController,
                    options: MapOptions(
                      initialCenter: const LatLng(42.9849, 47.5047),
                      initialZoom: 13,
                      maxZoom: 20,
                      // Запрещаем поворот карты — случайный поворот ломает
                      // загрузку тайлов (вся карта становится белой)
                      interactionOptions: const InteractionOptions(
                        flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                      ),
                      onTap: (_, _) => _onMapTap(),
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
                        tileProvider: CachedTileProviderManager.instance.tileProvider,
                        keepBuffer: 15,
                        panBuffer: 3,
                        // CARTO тайлы доступны до zoom 20
                        maxZoom: 20,
                        // Если тайл не загрузился — удаляем его, чтобы не
                        // показывать пустой белый квадрат навсегда
                        evictErrorTileStrategy: EvictErrorTileStrategy.dispose,
                        // Показывать тайлы мгновенно (без мигающей анимации)
                        tileDisplay: const TileDisplay.instantaneous(),
                        tileBuilder: tileConfig.needsDarkFilter 
                          ? _darkModeTileBuilder 
                          : (Theme.of(context).brightness == Brightness.light 
                            ? _lightModeTileBuilder 
                            : null),
                      ),
                      PolylineLayer(polylines: _cachedPolylines),
                      MarkerLayer(markers: _cachedMarkers),
                      // User location markers
                      MarkerLayer(markers: _buildUserMarkers(usersState)),
                    ],
                  ),
                );
              }),
            ),
          ),

          // Offline Banner
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: ConnectivityBanner(includeTopPadding: true),
          ),

          // 2. Info Popup (shows on pin tap)
          if (_tappedItem != null && _tappedPosition != null)
            _buildInfoPopup(),

          // 3. Top-Left Control Buttons (Journal & Incidents & Profile)
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.only(left: 12.0, top: 12.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.actionLogRead))
                    _buildTopButton(
                      label: 'Журнал',
                      icon: Icons.assignment_outlined,
                      color: AppTheme.successGreen,
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (context) => const ActionLogListScreen()),
                        );
                      },
                    ),
                  const SizedBox(height: 12),
                  Builder(
                    builder: (context) {
                      // Live count of active incidents
                      final activeCount = ref.watch(allIncidentsProvider).whenOrNull(
                        data: (incidents) => incidents.where((i) {
                          final s = i.status;
                          return s != IncidentStatus.resolved && s != IncidentStatus.closed;
                        }).length,
                      ) ?? 0;
                      
                      final unreadCounts = ref.watch(unreadCountsProvider);
                      final totalUnread = unreadCounts.values.fold(0, (a, b) => a + b);
                      
                      Widget button = _buildTopButton(
                        label: 'Инциденты',
                        icon: Icons.chat_outlined,
                        color: activeCount > 0 ? AppTheme.errorRed : AppTheme.successGreen,
                        badgeCount: activeCount,
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (context) => const IncidentListScreen()),
                          );
                        },
                      );
                      
                      if (totalUnread > 0) {
                        button = _UnreadShakeWrapper(child: button);
                      }
                      
                      return button;
                    },
                  ),
                  // OFFLINE: очередь неотправленных изменений (скрыт, если пуста).
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: SyncStatusBadge(),
                  ),
                ],
              ),
            ),
          ),

          // 4. Top-Right Floating Menu Button
          Positioned(
            top: MediaQuery.of(context).padding.top + 12,
            right: 12,
            child: _buildFloatingMenu(),
          ),

          // 5. Draggable Bottom Sheet with Search Bar Inside
          _buildDraggableSheet(mapData, sections),

          if (mapData.isLoading)
            const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }

  Widget _buildTopButton({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
    bool isCircle = false,
    int badgeCount = 0,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: label.isNotEmpty ? const EdgeInsets.symmetric(horizontal: 10, vertical: 4) : const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(isCircle ? 24 : 8),
          border: Border.all(color: color.withValues(alpha: 0.3), width: 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 18),
            if (label.isNotEmpty) ...[
              const SizedBox(width: 4),
              Text(label, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.bold)),
            ],
            if (badgeCount > 0) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$badgeCount',
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 11, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFloatingMenu() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // Main trigger button
        GestureDetector(
          onTap: () {
            setState(() {
              _isMenuOpen = !_isMenuOpen;
            });
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOutCubic,
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              gradient: _isMenuOpen
                  ? const LinearGradient(colors: [Color(0xFFFF6B6B), Color(0xFFEE5A24)])
                  : const LinearGradient(colors: [AppTheme.primaryBlue, Color(0xFF4A90D9)]),
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: (_isMenuOpen ? const Color(0xFFFF6B6B) : AppTheme.primaryBlue).withValues(alpha: 0.4),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              transitionBuilder: (child, animation) => RotationTransition(
                turns: Tween(begin: 0.5, end: 1.0).animate(animation),
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: Icon(
                _isMenuOpen ? Icons.close_rounded : Icons.person_outline_rounded,
                key: ValueKey(_isMenuOpen),
                color: Colors.white,
                size: 24,
              ),
            ),
          ),
        ),
        
        // Menu dropdown
        AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOutCubic,
          height: _isMenuOpen ? null : 0,
          clipBehavior: Clip.hardEdge,
          decoration: const BoxDecoration(),
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 200),
            opacity: _isMenuOpen ? 1.0 : 0.0,
            child: Container(
              margin: const EdgeInsets.only(top: 12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(15),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.25),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 4,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
                child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildDropdownItem(
                      Icons.person_rounded,
                      'Профиль',
                      const Color(0xFF6C5CE7),
                      () {
                        Navigator.push(context, MaterialPageRoute(builder: (_) => const ProfileScreen()));
                      },
                    ),
                    if (ref.read(permissionStateProvider).hasPermission(PermissionKey.managementCompanyRead)) ...[
                      _buildDropdownDivider(),
                      _buildDropdownItem(
                        Icons.business_rounded,
                        'Управляющие компании',
                        const Color(0xFF00B894),
                        () {
                          Navigator.push(context, MaterialPageRoute(builder: (_) => const ManagementCompanyListScreen()));
                        },
                      ),
                    ],
                    // Отчёты диспетчера о дежурстве: главный сценарий —
                    // сдача смены главному инженеру.
                    if (ref.read(permissionStateProvider).hasPermission(PermissionKey.reportRead)) ...[
                      _buildDropdownDivider(),
                      _buildDropdownItem(
                        Icons.assignment_outlined,
                        'Отчёты',
                        const Color(0xFFFDAA1D),
                        () {
                          Navigator.push(context, MaterialPageRoute(builder: (_) => OfflineGuard(feature: 'Отчёты по инцидентам', child: const IncidentReportsScreen())));
                        },
                        trailing: Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(60), size: 20),
                      ),
                    ],
                    if (ref.read(permissionStateProvider).hasPermission(PermissionKey.dataImport)) ...[
                      _buildDropdownDivider(),
                      _buildDropdownItem(
                        Icons.cloud_upload_outlined,
                        'Импорт данных',
                        const Color(0xFF00B894),
                        () {
                          Navigator.push(context, MaterialPageRoute(builder: (_) => OfflineGuard(feature: 'Импорт данных', child: const DataImportScreen())));
                        },
                        trailing: Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(60), size: 20),
                      ),
                    ],
                    _buildDropdownDivider(),
                    _buildDropdownItem(
                      Icons.search_rounded,
                      'Найти',
                      const Color(0xFF0984E3),
                      () {
                        if (_isSheetHidden) _toggleSheet();
                      },
                    ),
                    _buildDropdownDivider(),
                    _buildDropdownItem(
                      Icons.settings_rounded,
                      'Настройки',
                      const Color(0xFF636E72),
                      () {
                        Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDropdownItem(IconData icon, String label, Color accentColor, VoidCallback onTap, {Widget? trailing}) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          setState(() => _isMenuOpen = false);
          onTap();
        },
        borderRadius: BorderRadius.circular(12),
        splashColor: accentColor.withValues(alpha: 0.1),
        highlightColor: accentColor.withValues(alpha: 0.05),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: accentColor, size: 19),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    letterSpacing: -0.2,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                trailing,
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDropdownDivider() {
    return Divider(
      height: 1,
      thickness: 0.5,
      color: Theme.of(context).colorScheme.onSurface.withAlpha(15),
      indent: 60,
      endIndent: 14,
    );
  }


  // --------------------------------------------------------------------------
  // Draggable Bottom Sheet
  // --------------------------------------------------------------------------
  Widget _buildDraggableSheet(MapDataState mapData, List<String> sections) {
    return DraggableScrollableSheet(
      controller: _sheetController,
      initialChildSize: 0.5,
      minChildSize: 0.05,
      maxChildSize: 0.5,
      snap: true,
      snapSizes: const [0.05, 0.5],
      builder: (context, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            boxShadow: [
              BoxShadow(color: Colors.black.withValues(alpha: 0.5), blurRadius: 20),
            ],
          ),
          child: SingleChildScrollView(
            controller: scrollController,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 1. Draggable Handle
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 10),
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(50),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),

                // 2. Search Bar ATTACHED to the sheet
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: _buildSearchBar(sections),
                ),

                // 3. Header with back button when filtering
                if (_selectedBoilerHouse != null)
                  _buildFilterHeader(),
                
                // 4. List Content
                mapData.isLoading
                    ? const Padding(
                        padding: EdgeInsets.all(20),
                        child: Center(child: CircularProgressIndicator()))
                    : _buildList(mapData),
              ],
            ),
          ),
        );
      },
    );
  }

  // --------------------------------------------------------------------------
  // Search Bar (Updated style to match screenshot)
  // --------------------------------------------------------------------------
  Widget _buildSearchBar(List<String> sections) {
    final searchQuery = ref.watch(mapSearchQueryProvider);
    final filter = ref.watch(mapFilterProvider);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.onSurface.withAlpha(20),
            borderRadius: BorderRadius.circular(22),
          ),
          child: Row(
            children: [
              Icon(Icons.search, color: Theme.of(context).colorScheme.onSurface.withAlpha(128), size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _searchController,
                  onChanged: (value) => ref.read(mapSearchQueryProvider.notifier).update(value),
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'Название, адрес дома, начальник, участок…',
                    hintStyle: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(77), fontSize: 13),
                    border: InputBorder.none,
                    isDense: true,
                  ),
                ),
              ),
              if (searchQuery.isNotEmpty)
                IconButton(
                  icon: Icon(Icons.clear, color: Theme.of(context).colorScheme.onSurface.withAlpha(77), size: 18),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () {
                    _searchController.clear();
                    ref.read(mapSearchQueryProvider.notifier).update('');
                  },
                ),
              VerticalDivider(width: 16, indent: 8, endIndent: 8, color: Theme.of(context).colorScheme.onSurface.withAlpha(30)),
              IconButton(
                icon: Icon(
                  filter.showOnlyIncidents ? Icons.warning : Icons.warning_amber_outlined,
                  color: filter.showOnlyIncidents ? AppTheme.errorRed : Theme.of(context).colorScheme.onSurface.withAlpha(153),
                  size: 20,
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                onPressed: () => ref.read(mapFilterProvider.notifier).toggleOnlyIncidents(),
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
        if (sections.isNotEmpty)
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(top: 8),
              children: [
                _buildFilterChip(
                  label: 'Все',
                  isSelected: filter.selectedSection == null,
                  onSelected: () => ref.read(mapFilterProvider.notifier).setSection(null),
                ),
                ...sections.map((section) => _buildFilterChip(
                      label: 'Уч. $section',
                      isSelected: filter.selectedSection == section,
                      onSelected: () => ref.read(mapFilterProvider.notifier).setSection(section),
                    )),
              ],
            ),
          ),
      ],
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
  // Green polylines: boiler house → linked houses
  // --------------------------------------------------------------------------
  List<Polyline> _buildPolylines(MapDataState data) {
    final polylines = <Polyline>[];

    for (final bh in data.boilerHouses) {
      if (_selectedBoilerHouse != null && bh.id != _selectedBoilerHouse!.id) continue;

      if (bh.latitude == 0 && bh.longitude == 0) continue;
      final bhPoint = LatLng(bh.latitude, bh.longitude);

      for (final loc in data.locations) {
        if (loc.boilerHouseId == bh.id && loc.latitude != 0 && loc.longitude != 0) {
          polylines.add(Polyline(
            points: [bhPoint, LatLng(loc.latitude, loc.longitude)],
            color: Colors.green.withValues(alpha: 0.6),
            strokeWidth: 2.0,
          ));
        }
      }
    }
    return polylines;
  }

  // --------------------------------------------------------------------------
  // User location markers
  // --------------------------------------------------------------------------
  List<Marker> _buildUserMarkers(UsersState usersState) {
    final markers = <Marker>[];
    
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
                color: isOnline ? Colors.green : Colors.grey.shade600,
                border: Border.all(
                  color: Colors.white,
                  width: 2.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: (isOnline ? Colors.green : Colors.grey).withAlpha(100),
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
    showModalBottomSheet(
      context: context,
      backgroundColor: theme.colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 28,
              backgroundColor: isOnline ? Colors.green : Colors.grey.shade600,
              child: Text(
                _getUserInitials(user.formattedDisplayName),
                style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              user.formattedDisplayName,
              style: TextStyle(
                color: theme.colorScheme.onSurface,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 8, height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isOnline ? Colors.green : Colors.grey,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  isOnline ? 'Онлайн' : (lastSeen != null ? 'Был(а) ${_formatLastSeen(lastSeen)}' : 'Оффлайн'),
                  style: TextStyle(
                    color: theme.colorScheme.onSurface.withAlpha(140),
                    fontSize: 14,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.my_location, size: 18),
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
                          SnackBar(content: Text('Не удалось запросить GPS: $e'), backgroundColor: Colors.orange),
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
                              backgroundColor: Colors.green,
                            ),
                          );
                        }
                      } catch (e) {
                        messenger.showSnackBar(
                          SnackBar(content: Text('Координаты недоступны: $e'), backgroundColor: Colors.orange),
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
  // --------------------------------------------------------------------------
  // Pin Color Helpers — три уровня индикации
  // --------------------------------------------------------------------------

  /// Возвращает цвет пина по colorStatus: normal=синий, partial=оранжевый, full=красный
  Color _pinColorFromStatus(String status) {
    return switch (status) {
      'full'    => const Color(0xFFE53935), // насыщенный красный
      'partial' => const Color(0xFFFB8C00), // насыщенный оранжевый
      _         => AppTheme.primaryBlue,    // стандартный синий (нет инцидента)
    };
  }

  // --------------------------------------------------------------------------
  // Markers
  // --------------------------------------------------------------------------
  List<Marker> _buildMarkers(MapDataState data) {
    final markers = <Marker>[];

    for (final bh in data.boilerHouses) {
      if (_selectedBoilerHouse != null && bh.id != _selectedBoilerHouse!.id) continue;
      
      if (bh.latitude == 0 && bh.longitude == 0) continue;
      final colorStatus = data.colorStatusForBoilerHouse(bh.id);
      final isSelected = _tappedItem is BoilerHouseResponse && (_tappedItem as BoilerHouseResponse).id == bh.id;
      markers.add(Marker(
        key: ValueKey('bh_${bh.id}'),
        point: LatLng(bh.latitude, bh.longitude),
        width: isSelected ? 44 : 36,
        height: isSelected ? 44 : 36,
        child: RepaintBoundary(
          child: GestureDetector(
            onTap: () => _onBoilerHouseMarkerTap(bh),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOut,
              decoration: BoxDecoration(
                color: _pinColorFromStatus(colorStatus),
                shape: BoxShape.circle,
                border: Border.all(
                  color: isSelected ? Colors.yellow : Colors.white,
                  width: isSelected ? 3 : 2,
                ),
                boxShadow: [
                  BoxShadow(color: Colors.black.withValues(alpha: 0.3), blurRadius: 4),
                ],
              ),
              child: Icon(Icons.factory, color: Theme.of(context).colorScheme.onSurface, size: 18),
            ),
          ),
        ),
      ));

    }

    for (final loc in data.locations) {
      // ONLY SHOW HOUSES LINKED TO BOILER HOUSES
      if (loc.boilerHouseId == null || loc.boilerHouseId == 0) continue;

      if (_selectedBoilerHouse != null && loc.boilerHouseId != _selectedBoilerHouse!.id) continue;

      if (loc.latitude == 0 && loc.longitude == 0) continue;
      final locColorStatus = data.colorStatusForLocation(loc.id);
      final isSelected = _tappedItem is SavedLocationResponse && (_tappedItem as SavedLocationResponse).id == loc.id;
      markers.add(Marker(
        key: ValueKey('loc_${loc.id}'),
        point: LatLng(loc.latitude, loc.longitude),
        width: isSelected ? 34 : 28,
        height: isSelected ? 34 : 28,
        child: RepaintBoundary(
          child: GestureDetector(
            onTap: () => _onLocationMarkerTap(loc),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOut,
              decoration: BoxDecoration(
                // Цвет дома — идентично iOS HouseAnnotation (per-location)
                color: locColorStatus == 'normal'
                    ? AppTheme.successGreen
                    : _pinColorFromStatus(locColorStatus),
                shape: BoxShape.circle,
                border: Border.all(
                  color: isSelected ? Colors.yellow : Colors.white,
                  width: isSelected ? 2.5 : 1.5,
                ),
                boxShadow: [
                  BoxShadow(color: Colors.black.withValues(alpha: 0.3), blurRadius: 4),
                ],
              ),
              child: Icon(Icons.home, color: Theme.of(context).colorScheme.onSurface, size: 14),
            ),
          ),
        ),
      ));
    }

    return markers;
  }

  // --------------------------------------------------------------------------
  // Info Popup (floating callout on pin tap)
  // --------------------------------------------------------------------------
  Widget _buildInfoPopup() {
    final isBoilerHouse = _tappedItem is BoilerHouseResponse;
    final data = ref.read(filteredMapDataProvider);

    if (isBoilerHouse) {
      return _buildBoilerHouseCallout(data);
    } else {
      return _buildHouseCallout(data);
    }
  }

  Widget _buildBoilerHouseCallout(MapDataState data) {
    final bh = _tappedItem as BoilerHouseResponse;
    
    final activeIncidents = data.incidents.where((inc) => 
      inc.boilerHouseId == bh.id && 
      inc.status != IncidentStatus.resolved && 
      inc.status != IncidentStatus.closed &&
      !inc.isScheduledLocal
    ).toList();
    final incidentCount = activeIncidents.length;
    final linkedHouses = data.locations.where((loc) => loc.boilerHouseId == bh.id).toList();
    final houseCount = linkedHouses.length;
    final totalResidents = linkedHouses.fold<int>(0, (sum, loc) => sum + (loc.residentsCount ?? 0));
    
    int residentsWithoutHotWater = 0;
    int residentsWithoutHeating = 0;
    for (final inc in activeIncidents) {
      if (inc.resourceHotWaterStopped == 1 && inc.affectedHouseDetails != null) {
        for (final detail in inc.affectedHouseDetails!) {
          residentsWithoutHotWater += detail.residentsCount ?? 0;
        }
      }
      if (inc.resourceHeatingStopped == 1 && inc.affectedHouseDetails != null) {
        for (final detail in inc.affectedHouseDetails!) {
          residentsWithoutHeating += detail.residentsCount ?? 0;
        }
      }
    }

    final hasIncident = incidentCount > 0;
    final screenWidth = MediaQuery.of(context).size.width;

    final calloutWidth = screenWidth * 0.50;

    return Positioned(
      top: MediaQuery.of(context).size.height * 0.20,
      left: (screenWidth - calloutWidth) / 2,
      child: GestureDetector(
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
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.95),
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
                  ),
                  child: Text(
                    'Котельная',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface.withAlpha(128),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                // Main card
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.95),
                    borderRadius: const BorderRadius.only(
                      topRight: Radius.circular(10),
                      bottomLeft: Radius.circular(10),
                      bottomRight: Radius.circular(10),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.4),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        bh.address,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 6),
                      _buildCalloutRow('👤', 'Начальник: ${bh.siteManager ?? "—"}'),
                      const SizedBox(height: 3),
                      _buildCalloutRow('📍', 'Участок: ${bh.siteNumber ?? "—"}'),
                      const SizedBox(height: 3),
                      _buildCalloutRow('🏠', 'Домов: $houseCount'),
                      const SizedBox(height: 3),
                      _buildCalloutRow('👥', 'Жильцов всего: $totalResidents'),
                      const SizedBox(height: 5),
                      if (!hasIncident)
                        _buildStatusRow('✅', 'Норма', AppTheme.successGreen)
                      else ...[
                        _buildStatusRow('⚠️', 'Есть инциденты', AppTheme.warningOrange),
                        if (residentsWithoutHeating > 0) ...[
                          const SizedBox(height: 2),
                          _buildStatusRow('⚠️', 'Без отопл.: $residentsWithoutHeating чел.', AppTheme.errorRed),
                        ],
                        if (residentsWithoutHotWater > 0) ...[
                          const SizedBox(height: 2),
                          _buildStatusRow('⚠️', 'Без ГВС: $residentsWithoutHotWater чел.', AppTheme.errorRed),
                        ],
                      ],
                      // Кнопка 2GIS
                      const SizedBox(height: 6),
                      _build2GISButton(bh.latitude, bh.longitude),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHouseCallout(MapDataState data) {
    final loc = _tappedItem as SavedLocationResponse;
    
    final linkedBH = loc.boilerHouseId != null 
        ? data.boilerHouses.cast<BoilerHouseResponse?>().firstWhere(
            (bh) => bh!.id == loc.boilerHouseId, 
            orElse: () => null,
          )
        : null;
    
    final hasIncident = data.locationIdsWithIncidents.contains(loc.id);
    
    final houseIncidents = data.incidents.where((inc) =>
      (inc.affectedHouseIds?.contains(loc.id) ?? false) &&
      inc.status != IncidentStatus.resolved &&
      inc.status != IncidentStatus.closed
    ).toList();
    
    bool hotWaterStopped = false;
    bool heatingStopped = false;
    
    for (final inc in houseIncidents) {
      if (inc.resourceHotWaterStopped == 1) hotWaterStopped = true;
      if (inc.resourceHeatingStopped == 1) heatingStopped = true;
    }
    
    // Количество жильцов без услуг
    final residentsAffected = (hotWaterStopped || heatingStopped) ? (loc.residentsCount ?? 0) : 0;

    final accountsCount = loc.accountsCount ?? loc.accounts?.length ?? 0;
    final servicesProvided = !hotWaterStopped && !heatingStopped && !hasIncident;
    final screenWidth = MediaQuery.of(context).size.width;
    final calloutWidth = screenWidth * 0.50;

    return Positioned(
      top: MediaQuery.of(context).size.height * 0.20,
      left: (screenWidth - calloutWidth) / 2,
      child: GestureDetector(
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
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.95),
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
                  ),
                  child: Text(
                    loc.name,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                // Main card
                Stack(
                  children: [
                    Container(
                      padding: const EdgeInsets.only(left: 10, right: 36, top: 8, bottom: 10),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.95),
                        borderRadius: const BorderRadius.only(
                          bottomLeft: Radius.circular(10),
                          bottomRight: Radius.circular(10),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.4),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (accountsCount > 0) ...[
                            _buildCalloutRow('📋', 'Лицевых счетов: $accountsCount'),
                            const SizedBox(height: 3),
                          ],
                          _buildCalloutRow('👥', 'Жильцов: ${loc.residentsCount ?? 0}'),
                          const SizedBox(height: 5),
                          if (servicesProvided)
                            _buildStatusRow('✅', 'Услуги подаются', AppTheme.successGreen)
                          else ...[
                            if (hotWaterStopped) ...[
                              _buildStatusRow('🚫', 'ГВС отключено', AppTheme.errorRed),
                              const SizedBox(height: 2),
                            ],
                            if (heatingStopped) ...[
                              _buildStatusRow('🚫', 'Отопление отключено', AppTheme.errorRed),
                              const SizedBox(height: 2),
                            ],
                            if (residentsAffected > 0) ...[
                              _buildStatusRow(
                                '⚠️',
                                hotWaterStopped && heatingStopped
                                    ? 'Без отопления и ГВС: $residentsAffected чел.'
                                    : hotWaterStopped
                                        ? 'Без ГВС: $residentsAffected чел.'
                                        : 'Без отопления: $residentsAffected чел.',
                                AppTheme.warningOrange,
                              ),
                              const SizedBox(height: 2),
                            ],
                          ],
                          if (linkedBH != null) ...[
                            const SizedBox(height: 3),
                            Row(
                              children: [
                                const Text('🏭 ', style: TextStyle(fontSize: 12)),
                                Expanded(
                                  child: Text(
                                    'Котельная: ${linkedBH.address}',
                                    style: TextStyle(
                                      color: Theme.of(context).colorScheme.onSurface.withAlpha(153),
                                      fontSize: 12,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                          // Кнопка 2GIS
                          const SizedBox(height: 4),
                          _build2GISButton(loc.latitude, loc.longitude),
                        ],
                      ),
                    ),
                    // Info button
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: const BoxDecoration(
                          color: AppTheme.primaryBlue,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(Icons.info_outline, color: Theme.of(context).colorScheme.onSurface, size: 14),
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

  Widget _buildCalloutRow(String emoji, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(emoji, style: const TextStyle(fontSize: 12)),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface.withAlpha(217),
              fontSize: 13,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  Widget _buildStatusRow(String emoji, String text, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(emoji, style: const TextStyle(fontSize: 12)),
        const SizedBox(width: 4),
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
    return GestureDetector(
      onTap: () => _open2GIS(lat, lng),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: AppTheme.primaryBlue.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppTheme.primaryBlue.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('🗺', style: TextStyle(fontSize: 12)),
            const SizedBox(width: 4),
            Text(
              'Найти в 2ГИС',
              style: TextStyle(
                color: AppTheme.primaryBlue,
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
      );

  void _open2GIS(double lat, double lng) async {
    final url = Uri.parse('https://2gis.ru/search/$lat,$lng');
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    }
  }

  Widget _buildList(MapDataState data) {
    if (_selectedBoilerHouse != null) {
      // Поиск внутри котельной фильтруем ЗДЕСЬ, по самому запросу.
      //
      // `filteredMapData` оставляет в `locations` ВСЕ дома найденной
      // котельной: на карте так и нужно — нашёл котельную, видишь её
      // дома. Но в списке внутри котельной это выглядело как
      // неработающий поиск: что бы оператор ни набрал, список не
      // менялся, потому что сама котельная уже совпала с запросом.
      final query = ref.watch(mapSearchQueryProvider).trim().toLowerCase();
      final filteredLocations = data.locations
          .where((loc) => loc.boilerHouseId == _selectedBoilerHouse!.id)
          .where((loc) => query.isEmpty || _houseMatches(loc, query))
          .toList();

      if (filteredLocations.isEmpty) {
        return Padding(
          padding: const EdgeInsets.only(top: 40),
          child: Center(
            child: Text(
              query.isEmpty
                  ? 'Нет привязанных домов'
                  : 'Нет домов по запросу «$query»',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
              ),
            ),
          ),
        );
      }

      return ListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 40),
        itemCount: filteredLocations.length,
        itemBuilder: (context, index) => _buildLocationItem(context, filteredLocations[index]),
      );
    }

    final totalItems = data.boilerHouses.length;
    
    if (totalItems == 0) {
      return Padding(
        padding: const EdgeInsets.only(top: 40),
        child: Center(child: Text('Нет результатов', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140)))),
      );
    }

    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 40),
      itemCount: totalItems,
      separatorBuilder: (context, index) => Divider(
        height: 1,
        thickness: 0.5,
        indent: 16,
        endIndent: 16,
        color: Theme.of(context).colorScheme.onSurface.withAlpha(30),
      ),
      itemBuilder: (context, index) {
        return _buildBoilerHouseItem(context, data, data.boilerHouses[index]);
      },
    );
  }

  Widget _buildBoilerHouseItem(BuildContext context, MapDataState data, BoilerHouseResponse bh) {
    // Calculate local active incident count
    final activeIncidents = data.incidents.where((inc) => 
      inc.boilerHouseId == bh.id && 
      inc.status != IncidentStatus.resolved && 
      inc.status != IncidentStatus.closed &&
      !inc.isScheduledLocal
    ).toList();
    
    final incidentCount = activeIncidents.length;
    final hasIncident = incidentCount > 0;
    
    // Find house count for this boiler house
    final houseCount = data.locations.where((loc) => loc.boilerHouseId == bh.id).length;
    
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
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(color: Colors.redAccent, borderRadius: BorderRadius.circular(24)),
                  child: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.onSurface, size: 24),
                ),
                const SizedBox(height: 8),
                Text('Удалить', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 12)),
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
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(color: Colors.orange, borderRadius: BorderRadius.circular(24)),
                  child: Icon(Icons.edit, color: Theme.of(context).colorScheme.onSurface, size: 24),
                ),
                const SizedBox(height: 8),
                Text('Редакт.', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 12)),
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
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(color: Colors.blue, borderRadius: BorderRadius.circular(24)),
                  child: Icon(Icons.warning_amber_rounded, color: Theme.of(context).colorScheme.onSurface, size: 24),
                ),
                const SizedBox(height: 8),
                Text('Инциденты', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
      child: BaseCard(
        onTap: () {
          setState(() {
            _selectedBoilerHouse = bh;
            _tappedItem = null;
            _tappedPosition = null;
          });
          _mapController.move(LatLng(bh.latitude, bh.longitude), 14);
        },
        child: Row(
          children: [
            const SizedBox(width: 4), // Small padding to compensate for removed icon
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${bh.address} Котельная', 
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  if (hasIncident) ...[
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '⚠️ Инциденты: $incidentCount | Нач: ${bh.siteManager ?? "?"} | Участок: ${bh.siteNumber ?? "?"} | 🏠 домов: $houseCount',
                            style: const TextStyle(
                              color: Color(0xFFFFA726), // OrangeAccent-like color from screenshot
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else ...[
                    Text(
                      'Нач: ${bh.siteManager ?? "?"} | Участок: ${bh.siteNumber ?? "?"} | 🏠 домов: $houseCount',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ],
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onSurface.withAlpha(60)),
          ],
        ),
      ),
    );
  }

  Widget _buildLocationItem(BuildContext context, SavedLocationResponse loc) {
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
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(color: Colors.redAccent, borderRadius: BorderRadius.circular(24)),
                  child: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.onSurface, size: 24),
                ),
                const SizedBox(height: 8),
                Text('Удалить', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 12)),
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
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(color: Colors.orange, borderRadius: BorderRadius.circular(24)),
                  child: Icon(Icons.edit, color: Theme.of(context).colorScheme.onSurface, size: 24),
                ),
                const SizedBox(height: 8),
                Text('Редакт.', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 12)),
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
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(color: Colors.blue, borderRadius: BorderRadius.circular(24)),
                  child: Icon(Icons.warning_amber_rounded, color: Theme.of(context).colorScheme.onSurface, size: 24),
                ),
                const SizedBox(height: 8),
                Text('Инциденты', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
      child: BaseCard(
        onTap: () {
          if (loc.latitude != 0 && loc.longitude != 0) {
            _mapController.move(LatLng(loc.latitude, loc.longitude), 16);
          }
          _showHouseDetailSheet(loc);
        },
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.successGreen.withAlpha(30),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.home, color: AppTheme.successGreen, size: 24),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    loc.name, 
                    style: Theme.of(context).textTheme.headlineMedium,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _buildLocationSubtitle(loc), 
                    style: Theme.of(context).textTheme.labelSmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (loc.accounts != null && loc.accounts!.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(25),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${loc.accounts!.length}',
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 12),
                ),
              ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onSurface.withAlpha(60)),
          ],
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Search Bar
  // --------------------------------------------------------------------------


  Widget _buildFilterChip({
    required String label,
    required bool isSelected,
    required VoidCallback onSelected,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8.0),
      child: ChoiceChip(
        label: Text(label, style: TextStyle(
          color: isSelected ? Colors.white : Theme.of(context).colorScheme.onSurface.withAlpha(180),
          fontSize: 12,
        )),
        selected: isSelected,
        onSelected: (_) => onSelected(),
        selectedColor: AppTheme.primaryBlue.withAlpha(100),
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: StadiumBorder(side: BorderSide(
          color: isSelected ? AppTheme.primaryBlue : Theme.of(context).colorScheme.onSurface.withAlpha(60),
        )),
        showCheckmark: false,
      ),
    );
  }



  // --------------------------------------------------------------------------
  // Draggable Bottom Sheet
  // --------------------------------------------------------------------------


  Widget _buildFilterHeader() {
    final bh = _selectedBoilerHouse!;
    final data = ref.read(filteredMapDataProvider);
    
    // Calculate local active incident count
    final activeIncidents = data.incidents.where((inc) => 
      inc.boilerHouseId == bh.id && 
      inc.status != IncidentStatus.resolved && 
      inc.status != IncidentStatus.closed &&
      !inc.isScheduledLocal
    ).toList();
    final incidentCount = activeIncidents.length;
    final houseCount = data.locations.where((loc) => loc.boilerHouseId == bh.id).length;
    final hasIncident = incidentCount > 0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back_ios, color: AppTheme.primaryBlue, size: 20),
            onPressed: _clearBoilerHouseFilter,
            tooltip: 'Показать все',
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  bh.address,
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w600, fontSize: 14),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (hasIncident)
                  Text(
                    '⚠️ Инциденты: $incidentCount | Нач: ${bh.siteManager ?? "?"} | Участок: ${bh.siteNumber ?? "?"} | 🏠 домов: $houseCount',
                    style: const TextStyle(color: Color(0xFFFFA726), fontSize: 11, fontWeight: FontWeight.w500),
                  )
                else
                  Text(
                    'Нач: ${bh.siteManager ?? "?"} | Участок: ${bh.siteNumber ?? "?"} | 🏠 домов: $houseCount',
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(128), fontSize: 11),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }



  String _buildLocationSubtitle(SavedLocationResponse loc) {
    final parts = <String>[];
    if (loc.floors != null && loc.floors! > 0) parts.add('${loc.floors} эт.');
    if (loc.residentsCount != null && loc.residentsCount! > 0) parts.add('${loc.residentsCount} жил.');
    if (loc.managementCompanyName != null) parts.add(loc.managementCompanyName!);
    return parts.isEmpty ? '' : parts.join(' • ');
  }

  // --------------------------------------------------------------------------
  // House Detail Bottom Sheet
  // --------------------------------------------------------------------------
  void _showHouseDetailSheet(SavedLocationResponse initialLoc) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return Consumer(
          builder: (context, ref, _) {
            // Watch for updates to this specific location (e.g. photos)
            final data = ref.watch(filteredMapDataProvider);
            final loc = data.locations.firstWhere(
              (l) => l.id == initialLoc.id,
              orElse: () => initialLoc,
            );
            
            final linkedBH = loc.boilerHouseId != null 
                ? data.boilerHouses.firstWhere((bh) => bh.id == loc.boilerHouseId, orElse: () => BoilerHouseResponse(id: 0, address: 'Неизвестная котельная', latitude: 0, longitude: 0, createdAt: ''))
                : null;

            return DraggableScrollableSheet(
              initialChildSize: 0.9,
              minChildSize: 0.5,
              maxChildSize: 1.0,
              builder: (ctx, controller) {
                return Container(
                  decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(25)),
                  ),
                  child: Column(
                    children: [
                      // Header with back button and title
                      _buildBottomSheetHeader(loc),
                      
                      Expanded(
                        child: ListView(
                          controller: controller,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          children: [
                            // 1. House Info Section
                            _buildHouseInfoSection(loc),
                            
                            const SizedBox(height: 16),
                            
                            // 2. Boiler House Info Section
                            if (linkedBH != null && linkedBH.id != 0)
                              _buildBoilerHouseSection(linkedBH, data),
                            
                            const SizedBox(height: 16),
                            
                            // 3. Accounts Section — tappable, opens accounts list
                            _buildAccountsSection(loc.id, loc.accountsCount ?? loc.accounts?.length ?? 0),
                            
                            const SizedBox(height: 24),
                            
                            // 4. Photos Section
                            _buildHousePhotosSection(loc),
                            
                            const SizedBox(height: 16),
                            
                            // 5. Documents Section
                            _buildHouseDocumentsSection(loc.id),
                            
                            const SizedBox(height: 40),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildBottomSheetHeader(SavedLocationResponse loc) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                icon: Icon(Icons.arrow_back_ios_new, color: Theme.of(context).colorScheme.onSurface, size: 20),
                onPressed: () => Navigator.pop(context),
              ),
              Row(
                children: [
                  PopupMenuButton<String>(
                    icon: Icon(Icons.more_horiz, color: Theme.of(context).colorScheme.onSurface, size: 24),
                    onSelected: (value) async {
                      switch (value) {
                        case 'edit':
                          Navigator.pop(context);
                          _editLocation(loc);
                          break;
                        case 'delete':
                          Navigator.pop(context);
                          _deleteLocation(loc);
                          break;
                      }
                    },
                    itemBuilder: (context) => [
                      const PopupMenuItem(
                        value: 'edit',
                        child: Row(
                          children: [
                            Icon(Icons.edit_outlined, size: 20),
                            SizedBox(width: 8),
                            Text('Редактировать'),
                          ],
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(Icons.delete_outline, size: 20, color: Colors.redAccent),
                            SizedBox(width: 8),
                            Text('Удалить', style: TextStyle(color: Colors.redAccent)),
                          ],
                        ),
                      ),
                    ],
                  ),
                  IconButton(
                    icon: Icon(Icons.warning_amber_rounded, color: Theme.of(context).colorScheme.onSurface, size: 24),
                    onPressed: () async {
                      final result = await showDialog<bool>(
                        context: context,
                        // ctx вместо context: внутренний builder затенял внешний
                        // context, и проверка context.mounted ниже относилась к
                        // уже закрытому диалогу, а не к экрану.
                        builder: (ctx) => HouseIncidentFormDialog(house: loc),
                      );
                      if (result == true && mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Инцидент создан')),
                        );
                      }
                    },
                  ),
                ],
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 100),
            child: Text(
              loc.name,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.bold, fontSize: 16),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHouseInfoSection(SavedLocationResponse loc) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.apartment, color: AppTheme.primaryBlue, size: 24),
              const SizedBox(width: 8),
              Text(
                'Информация о доме',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 20),
          
          _buildInfoLabel('Название'),
          Text(loc.name, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 18, fontWeight: FontWeight.w600)),
          
          const SizedBox(height: 16),
          Divider(color: Theme.of(context).colorScheme.onSurface.withAlpha(25)),
          const SizedBox(height: 16),
          
          // Grid of characteristics
          LayoutBuilder(
            builder: (context, constraints) {
              final itemWidth = (constraints.maxWidth - 16) / 2; // 2 columns with 16px gap
              return Wrap(
                spacing: 16,
                runSpacing: 20,
                children: [
                  _buildGridItem(
                    itemWidth: itemWidth,
                    icon: Icons.grid_view_rounded,
                    label: 'Услуги',
                    content: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (loc.providesHotWater == true) ...[
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.water_drop, color: Colors.blue, size: 16),
                              const SizedBox(width: 4),
                              const Text('ГВС', style: TextStyle(color: Colors.blue, fontSize: 15, fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ],
                        if (loc.providesHeating == true) ...[
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.local_fire_department, color: Colors.orange, size: 16),
                              const SizedBox(width: 4),
                              const Text('Отопление', style: TextStyle(color: Colors.orange, fontSize: 15, fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  _buildGridItem(
                    itemWidth: itemWidth,
                    icon: Icons.people_outline,
                    label: 'Жильцов',
                    value: loc.residentsCount?.toString() ?? '—',
                  ),
                  _buildGridItem(
                    itemWidth: itemWidth,
                    icon: Icons.square_foot,
                    label: 'Площадь',
                    value: loc.totalArea != null ? '${loc.totalArea} м²' : '—',
                  ),
                  _buildGridItem(
                    itemWidth: itemWidth,
                    icon: Icons.stairs,
                    label: 'Этажей',
                    value: loc.floors?.toString() ?? '—',
                  ),
                  _buildGridItem(
                    itemWidth: itemWidth,
                    icon: Icons.door_front_door_outlined,
                    label: 'Помещений',
                    value: loc.rooms?.toString() ?? '—',
                  ),
                  _buildGridItem(
                    itemWidth: itemWidth,
                    icon: Icons.calendar_month,
                    label: 'Год постройки',
                    value: loc.yearBuilt?.toString() ?? '—',
                  ),
                  if (loc.cadastralNumber != null && loc.cadastralNumber!.isNotEmpty)
                    _buildGridItem(
                      itemWidth: itemWidth,
                      icon: Icons.pin,
                      label: 'Кадастр',
                      value: loc.cadastralNumber!,
                    ),
                  if (loc.commissioningDate != null && loc.commissioningDate!.isNotEmpty)
                    _buildGridItem(
                      itemWidth: itemWidth,
                      icon: Icons.event_available,
                      label: 'Ввод в экспл.',
                      value: loc.commissioningDate!,
                    ),
                ],
              );
            },
          ),
          
          const SizedBox(height: 16),
          Divider(color: Theme.of(context).colorScheme.onSurface.withAlpha(25)),
          const SizedBox(height: 16),
          
          _buildInfoLabel('УК/УО'),
          Row(
            children: [
              const Icon(Icons.work, color: AppTheme.successGreen, size: 20),
              const SizedBox(width: 8),
              Text(
                loc.managementCompanyName ?? 'Не указана',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          
          const SizedBox(height: 16),
          Divider(color: Theme.of(context).colorScheme.onSurface.withAlpha(25)),
          const SizedBox(height: 16),
          
          // Technical info block (FIAS, Coords)
          _buildTechnicalInfo(loc),
          
          const SizedBox(height: 20),
          
          // Edit Button
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: () {},
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.surface,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                padding: const EdgeInsets.symmetric(vertical: 16),
              ),
              child: const Text('Редактировать дом', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTechnicalInfo(SavedLocationResponse loc) {
    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.navigation_rounded, color: Colors.red, size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Ш: ${loc.latitude.toStringAsFixed(7)} Д: ${loc.longitude.toStringAsFixed(7)}',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 14, fontFamily: 'monospace'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.file_copy, color: Colors.purple, size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'ФИАС Дом: ${loc.fiasHouseGuid ?? "—"}',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 12),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.file_copy, color: Colors.blue, size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'ФИАС АО: ${loc.fiasAOGuid ?? "—"}',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 12),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBoilerHouseSection(BoilerHouseResponse bh, MapDataState data) {
    // Check for active incidents
    final activeIncidents = data.incidents.where((inc) => 
      inc.boilerHouseId == bh.id && 
      inc.status != IncidentStatus.resolved && 
      inc.status != IncidentStatus.closed &&
      !inc.isScheduledLocal
    ).toList();
    
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.local_fire_department, color: Colors.orange, size: 24),
              SizedBox(width: 8),
              Text(
                'Информация о котельной',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 16),
          
          _buildInfoLabel('Котельная'),
          Text(bh.address, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16, fontWeight: FontWeight.bold)),
          
          const SizedBox(height: 16),
          
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildIconLabel(Icons.tag, 'Номер участка'),
                    Text(bh.siteNumber ?? '—', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16, fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildIconLabel(Icons.account_circle_outlined, 'Начальник участка'),
                    Text(bh.siteManager ?? '—', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16, fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
            ],
          ),
          
          const SizedBox(height: 16),
          Divider(color: Theme.of(context).colorScheme.onSurface.withAlpha(25)),
          const SizedBox(height: 16),
          
          _buildInfoLabel('Ресурсы сейчас'),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: _buildResourceChip('ГВС', Icons.water_drop, Colors.blue)),
              const SizedBox(width: 8),
              Expanded(child: _buildResourceChip('Отопление', Icons.thermostat, Colors.blue)),
            ],
          ),
          
          const SizedBox(height: 16),
          Divider(color: Theme.of(context).colorScheme.onSurface.withAlpha(25)),
          const SizedBox(height: 16),
          
          Row(
            children: [
              Icon(
                activeIncidents.isEmpty ? Icons.check_circle : Icons.warning_amber_rounded, 
                color: activeIncidents.isEmpty ? AppTheme.successGreen : AppTheme.errorRed, 
                size: 20
              ),
              const SizedBox(width: 8),
              Text(
                activeIncidents.isEmpty ? 'Нет активных инцидентов' : 'Активных инцидентов: ${activeIncidents.length}',
                style: TextStyle(
                  color: activeIncidents.isEmpty ? Theme.of(context).colorScheme.onSurface.withAlpha(180) : AppTheme.errorRed,
                  fontSize: 14,
                  fontWeight: activeIncidents.isEmpty ? FontWeight.normal : FontWeight.bold,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAccountsSection(int locationId, int count) {
    return GestureDetector(
      onTap: () {
        Navigator.pop(context); // close bottom sheet
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => AccountsListScreen(locationId: locationId),
          ),
        );
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
        decoration: BoxDecoration(
          color: const Color(0xFF14223A),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.blue.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.people_outline, color: AppTheme.primaryBlue, size: 22),
            const SizedBox(width: 10),
            Text(
              'Лицевые счета: $count',
              style: const TextStyle(color: AppTheme.primaryBlue, fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right, color: AppTheme.primaryBlue, size: 22),
          ],
        ),
      ),
    );
  }

  Widget _buildHouseDocumentsSection(int locationId) {
    return GestureDetector(
      onTap: () => _showDocumentsSheet(locationId),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.folder_outlined, color: Colors.indigo, size: 22),
            const SizedBox(width: 10),
            Text(
              'Документы',
              style: TextStyle(color: Colors.indigo, fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right, color: Colors.indigo, size: 22),
          ],
        ),
      ),
    );
  }

  void _showDocumentsSheet(int locationId) {
    Future<List<Map<String, dynamic>>>? docsFuture;
    docsFuture = _loadHouseDocuments(locationId);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (stfCtx, setSheetState) {
            Future<void> uploadDoc() async {
              final result = await FilePicker.pickFiles(
                type: FileType.custom,
                allowedExtensions: ['pdf', 'doc', 'docx', 'jpg', 'jpeg', 'png', 'xls', 'xlsx'],
              );
              if (result == null || result.files.isEmpty) return;
              final file = result.files.first;
              if (file.path == null || !stfCtx.mounted) return;

              final dio = ref.read(dioProvider);
              final meta = await showHouseDocumentUploadDialog(
                stfCtx,
                dio,
                initialTitle: file.name,
              );
              if (meta == null) return;

              try {
                final formMap = <String, dynamic>{
                  'location_id': locationId,
                  'document_type': meta['document_type'] ?? 'other',
                  'title': meta['title'] ?? file.name,
                  'file': await MultipartFile.fromFile(file.path!, filename: file.name),
                };
                if ((meta['description'] ?? '').isNotEmpty) {
                  formMap['description'] = meta['description'];
                }
                final formData = FormData.fromMap(formMap);
                await dio.post('/house-documents/upload', data: formData);
                setSheetState(() {
                  docsFuture = _loadHouseDocuments(locationId);
                });
                if (stfCtx.mounted) {
                  ScaffoldMessenger.of(stfCtx).showSnackBar(
                    const SnackBar(content: Text('✅ Документ загружен'), backgroundColor: Colors.green),
                  );
                }
              } catch (e) {
                if (stfCtx.mounted) {
                  ScaffoldMessenger.of(stfCtx).showSnackBar(
                    SnackBar(content: Text('❌ Ошибка загрузки: $e'), backgroundColor: Colors.red),
                  );
                }
              }
            }

            return DraggableScrollableSheet(
              initialChildSize: 0.7,
              minChildSize: 0.4,
              maxChildSize: 1.0,
              builder: (ctx, controller) {
                return Container(
                  decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(25)),
                  ),
                  child: Column(
                    children: [
                      // Header
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          children: [
                            IconButton(
                              icon: Icon(Icons.arrow_back_ios_new, color: Theme.of(context).colorScheme.onSurface, size: 20),
                              onPressed: () => Navigator.pop(sheetContext),
                            ),
                            const SizedBox(width: 8),
                            const Icon(Icons.folder_outlined, color: Colors.indigo, size: 24),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Документы',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.onSurface,
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: uploadDoc,
                              icon: const Icon(Icons.upload_file, size: 20),
                              label: const Text('Загрузить'),
                              style: TextButton.styleFrom(foregroundColor: Colors.indigo),
                            ),
                          ],
                        ),
                      ),
                      Divider(color: Theme.of(context).colorScheme.onSurface.withAlpha(25)),
                      // Content
                      Expanded(
                        child: FutureBuilder<List<Map<String, dynamic>>>(
                          future: docsFuture,
                          builder: (context, snapshot) {
                            if (snapshot.connectionState == ConnectionState.waiting) {
                              return const Center(child: CircularProgressIndicator());
                            }
                            final docs = snapshot.data ?? [];
                            if (docs.isEmpty) {
                              return Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.folder_open, size: 64, color: Colors.grey.shade400),
                                    const SizedBox(height: 12),
                                    Text(
                                      'Нет загруженных документов',
                                      style: TextStyle(color: Colors.grey.shade500, fontSize: 16),
                                    ),
                                    const SizedBox(height: 16),
                                    ElevatedButton.icon(
                                      onPressed: uploadDoc,
                                      icon: const Icon(Icons.upload_file),
                                      label: const Text('Загрузить документ'),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.indigo,
                                        foregroundColor: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }
                            return ListView.separated(
                              controller: controller,
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                              itemCount: docs.length,
                              separatorBuilder: (_, __) => Divider(
                                color: Theme.of(context).colorScheme.onSurface.withAlpha(20),
                                height: 1,
                              ),
                              itemBuilder: (context, index) => _buildDocumentRow(docs[index]),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Future<List<Map<String, dynamic>>> _loadHouseDocuments(int locationId) async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/house-documents/by-location/$locationId');
      return List<Map<String, dynamic>>.from(resp.data);
    } catch (_) {
      return [];
    }
  }

  Widget _buildDocumentRow(Map<String, dynamic> doc) {
    final contentType = doc['content_type'] as String? ?? '';
    final title = doc['title'] as String? ?? doc['filename'] as String? ?? 'Документ';
    final typeLabel = doc['document_type_label'] as String? ?? '';
    final fileSize = doc['file_size'] as int? ?? 0;
    final downloadUrl = doc['download_url'] as String? ?? '';

    IconData icon;
    Color iconColor;
    if (contentType.contains('pdf')) {
      icon = Icons.picture_as_pdf;
      iconColor = Colors.red;
    } else if (contentType.contains('image')) {
      icon = Icons.image;
      iconColor = Colors.green;
    } else if (contentType.contains('word') || contentType.contains('doc')) {
      icon = Icons.description;
      iconColor = Colors.blue;
    } else if (contentType.contains('excel') || contentType.contains('sheet') || contentType.contains('xls')) {
      icon = Icons.table_chart;
      iconColor = Colors.green.shade700;
    } else {
      icon = Icons.insert_drive_file;
      iconColor = Colors.grey;
    }

    String sizeStr;
    if (fileSize < 1024) {
      sizeStr = '$fileSize Б';
    } else if (fileSize < 1024 * 1024) {
      sizeStr = '${(fileSize / 1024).toStringAsFixed(1)} КБ';
    } else {
      sizeStr = '${(fileSize / (1024 * 1024)).toStringAsFixed(1)} МБ';
    }

    return InkWell(
      onTap: () => _downloadDocument(downloadUrl, title),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: iconColor.withAlpha(25),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: iconColor, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$typeLabel • $sizeStr',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface.withAlpha(100),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.download_rounded,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(100),
              size: 20,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _downloadDocument(String downloadUrl, String title) async {
    if (downloadUrl.isEmpty) return;
    try {
      final dio = ref.read(dioProvider);
      String endpoint = downloadUrl;
      if (endpoint.startsWith('/api/v1/')) {
        endpoint = endpoint.substring('/api/v1'.length);
      }

      // Скачиваем через Dio (с авторизацией)
      final response = await dio.get(
        endpoint,
        options: Options(responseType: ResponseType.bytes),
      );

      final bytes = response.data as List<int>;
      
      // Диалог «Сохранить как»
      final savePath = await FilePicker.saveFile(
        dialogTitle: 'Сохранить документ',
        fileName: title,
        type: FileType.any,
        bytes: Uint8List.fromList(bytes),
      );

      if (savePath == null) return; // Отменено

      // На desktop bytes не записываются автоматически
      if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
        final file = File(savePath);
        await file.writeAsBytes(bytes);
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✅ Сохранено: ${savePath.split(Platform.pathSeparator).last}'),
            backgroundColor: Colors.green,
            action: SnackBarAction(
              label: 'Открыть',
              textColor: Colors.white,
              onPressed: () => launchUrl(Uri.file(savePath)),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Ошибка скачивания: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Widget _buildHousePhotosSection(SavedLocationResponse loc) {
    final photos = loc.photos ?? [];
    
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                const Icon(Icons.image_outlined, color: AppTheme.primaryBlue, size: 24),
                const SizedBox(width: 8),
                Text(
                  'Фотографии дома',
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            TextButton(
              onPressed: () => _uploadPhotoForLocation(loc.id),
              style: TextButton.styleFrom(
                backgroundColor: const Color(0xFF14223A),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
              child: const Text('Добавить', style: TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
        const SizedBox(height: 16),
        
        if (photos.isEmpty)
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 30),
              child: Column(
                children: [
                  Text('Нет фотографий', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 14)),
                  const SizedBox(height: 12),
                  GestureDetector(
                    onTap: () => _uploadPhotoForLocation(loc.id),
                    child: const Text(
                      'Добавить первую фотографию',
                      style: TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          SizedBox(
            height: 150,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: photos.length,
              itemBuilder: (context, index) {
                return _buildPhotoThumbnail(loc.id, photos, index);
              },
            ),
          ),
      ],
    );
  }

  Widget _buildPhotoThumbnail(int locationId, List<PhotoInfo> allPhotos, int index) {
    final photo = allPhotos[index];
    return Container(
      margin: const EdgeInsets.only(right: 12),
      width: 120,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        image: DecorationImage(
          image: NetworkImage(photo.thumbnailUrl ?? photo.url),
          fit: BoxFit.cover,
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            top: 4, right: 4,
            child: GestureDetector(
              onTap: () => _deletePhotoForLocation(locationId, photo.id),
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                child: Icon(Icons.close, color: Theme.of(context).colorScheme.onSurface, size: 16),
              ),
            ),
          ),
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => _openFullscreenPhoto(allPhotos, index),
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ],
      ),
    );
  }

  // Helper Widgets
  Widget _buildInfoLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        label,
        style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(128), fontSize: 12),
      ),
    );
  }

  Widget _buildIconLabel(IconData icon, String label) {
    return Row(
      children: [
        Icon(icon, color: Theme.of(context).colorScheme.onSurface.withAlpha(77), size: 16),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(128), fontSize: 12),
        ),
      ],
    );
  }

  Widget _buildGridItem({required IconData icon, required String label, String? value, Widget? content, double? itemWidth}) {
    final body = content ?? Text(
      value ?? '—', 
      style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15, fontWeight: FontWeight.bold),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    
    return SizedBox(
      width: itemWidth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildIconLabel(icon, label),
          const SizedBox(height: 4),
          body,
        ],
      ),
    );
  }

  Widget _buildResourceChip(String label, IconData icon, Color color) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF14223A) : color.withAlpha(20),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 16),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 13, fontWeight: FontWeight.w500))),
          const Icon(Icons.check_circle, color: Color(0xFF30D158), size: 16),
        ],
      ),
    );
  }

  // Action methods for photo management
  Future<void> _uploadPhotoForLocation(int locationId) async {
    final ImagePicker picker = ImagePicker();
    final XFile? image = await picker.pickImage(source: ImageSource.camera);
    
    if (image != null) {
      try {
        await ref.read(locationServiceProvider).uploadLocationPhoto(locationId, image.path);
        // UI should auto-refresh because we use Consumer/ref.watch
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка загрузки: $e')));
        }
      }
    }
  }

  Future<void> _deletePhotoForLocation(int locationId, int photoId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить фото?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
        ],
      ),
    );
    
    if (confirm == true) {
      try {
        await ref.read(locationServiceProvider).deleteLocationPhoto(locationId, photoId);
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка удаления: $e')));
        }
      }
    }
  }

  void _openFullscreenPhoto(List<PhotoInfo> photos, int index) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => FullscreenImageViewer(
          photos: photos,
          initialIndex: index,
        ),
      ),
    );
  }

  Future<void> _deleteBoilerHouse(BoilerHouseResponse bh) async {
    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(offlineNotPermittedMessage), backgroundColor: Colors.red));
      return;
    }
    // OFFLINE: удаление котельной каскадно удаляет на сервере её дома и
    // инциденты. Решать это по локальной копии, которая могла устареть,
    // нельзя — только при связи с сервером.
    if (ref.read(isOfflineProvider)) {
      _showOnlineOnly('Удаление котельной');
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить котельную?'),
        content: Text('Вы уверены, что хотите удалить котельную ${bh.address}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    
    if (confirm == true) {
      try {
        await ref.read(boilerHouseServiceProvider).deleteBoilerHouse(bh.id);
        ref.invalidate(mapDataProvider);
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
      backgroundColor: Colors.orange,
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
      ref.invalidate(mapDataProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Котельная успешно обновлена')),
      );
    }
  }

  void _showBoilerHouseIncidents(BoilerHouseResponse bh) {
    ref.read(incidentFilterProvider.notifier).updateSearchQuery(bh.address);
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const IncidentListScreen()),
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
                            ? Colors.green
                            : Colors.orange,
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
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'detach_delete'),
              child: const Text(
                'Отсоединить и удалить',
                style: TextStyle(color: Colors.redAccent),
              ),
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
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Удалить дом?'),
          content: Text('Вы уверены, что хотите удалить дом ${loc.name}?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить', style: TextStyle(color: Colors.redAccent)),
            ),
          ],
        ),
      );
      if (confirm != true) return;
    }

    // 2. Выполняем удаление
    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(offlineNotPermittedMessage), backgroundColor: Colors.red));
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
      ref.invalidate(mapDataProvider);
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

        final forceConfirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('⚠️ Дом с данными'),
            content: Text(
              'У дома ${loc.name} привязаны:\n'
              '• Лицевых счетов: $accounts\n'
              '• Тарифов: $tariffs\n\n'
              'Удаление уничтожит все связанные данные безвозвратно.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Удалить всё', style: TextStyle(color: Colors.red)),
              ),
            ],
          ),
        );
        if (forceConfirm == true) {
          try {
            await ref.read(locationServiceProvider).deleteSavedLocation(loc.id, force: true);
            ref.invalidate(mapDataProvider);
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
      ref.invalidate(mapDataProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Дом успешно обновлен')),
      );
    }
  }

  void _showLocationIncidents(SavedLocationResponse loc) {
    ref.read(incidentFilterProvider.notifier).updateSearchQuery(loc.name);
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const IncidentListScreen()),
    );
  }

  // --------------------------------------------------------------------------
  // Предзагрузка тайлов соседних уровней зума
  // --------------------------------------------------------------------------

  /// Вызывается когда карта «успокоилась» (500мс без движения).
  /// Фоново загружает тайлы для zoom+1 и zoom-1 в Hive-кэш,
  /// чтобы при следующем зуме они были уже готовы.
  void _preloadAdjacentZoomTiles() {
    if (!mounted) return;

    final camera = _mapController.camera;
    final currentZoom = camera.zoom.round();
    final bounds = camera.visibleBounds;
    final tileConfig = ref.read(resolvedMapTileSourceProvider);

    // Предзагружаем тайлы для zoom+1 (приближение) и zoom-1 (отдаление)
    for (final targetZoom in [currentZoom + 1, currentZoom - 1]) {
      if (targetZoom < 1 || targetZoom > 20) continue;

      final minX = _lngToTileX(bounds.west, targetZoom);
      final maxX = _lngToTileX(bounds.east, targetZoom);
      final minY = _latToTileY(bounds.north, targetZoom);
      final maxY = _latToTileY(bounds.south, targetZoom);

      // Ограничиваем количество тайлов (не более 64 за раз)
      final tileCount = (maxX - minX + 1) * (maxY - minY + 1);
      if (tileCount > 64) continue;

      for (var x = minX; x <= maxX; x++) {
        for (var y = minY; y <= maxY; y++) {
          final url = _buildTileUrl(
            tileConfig.urlTemplate, targetZoom, x, y, tileConfig.subdomains,
          );
          CachedTileProviderManager.instance.prefetchTile(url);
        }
      }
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
  const _UnreadShakeWrapper({required this.child});

  @override
  State<_UnreadShakeWrapper> createState() => _UnreadShakeWrapperState();
}

class _UnreadShakeWrapperState extends State<_UnreadShakeWrapper>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _animation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0, end: -3), weight: 1),
      TweenSequenceItem(tween: Tween(begin: -3, end: 3), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 3, end: -2), weight: 1),
      TweenSequenceItem(tween: Tween(begin: -2, end: 2), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 2, end: 0), weight: 1),
    ]).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));

    _controller.forward(from: 0);
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (mounted) _controller.forward(from: 0);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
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
