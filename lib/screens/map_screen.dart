import 'dart:async';
import 'dart:ui' show ImageFilter;
import 'package:dio/dio.dart';
import '../services/incident_schedule_manager.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../providers/cached_tile_provider.dart';
import 'incident_list_screen.dart';
import 'action_log_list_screen.dart';
import 'profile_screen.dart';
import 'settings_screen.dart';
import 'incident_reports_screen.dart';
import 'reports_screen.dart';
import 'custom_report_screen.dart';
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
import '../services/user_service.dart';
import '../utils/address_search_helper.dart';
import '../utils/app_theme.dart';
import '../providers/map_tile_provider.dart';
import '../services/chat_read_service.dart';
import '../widgets/base_card.dart';
import '../widgets/ios_ui.dart';
import '../widgets/boiler_house_form_dialog.dart';
import '../widgets/house_form_dialog.dart';
import '../widgets/house_detail/house_detail_sheet.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import '../services/boiler_house_service.dart';
import '../providers/user_presence_provider.dart';
import '../repositories/sync_repository.dart';
import '../providers/connectivity_provider.dart';
import '../utils/offline_write.dart';
import '../widgets/sync_status_badge.dart';
import '../widgets/offline_guard.dart';
import '../widgets/map_floating_menu.dart';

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
    if (_isMenuOpen) {
      _closeMenu();
      return;
    }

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
            SnackBar(content: const Text('Нет прав на создание адресов'), backgroundColor: AppTheme.red(context)),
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
    if (!_sheetController.isAttached) return;
    if (_sheetController.size > 0.1) {
      _collapseSheet();
    } else {
      _expandSheet();
    }
  }

  void _collapseSheet() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_sheetController.isAttached && _sheetController.size > 0.06) {
      _sheetController.animateTo(
        0.05,
        duration: const Duration(milliseconds: 280),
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
                      color: AppTheme.green(context),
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
                        color: activeCount > 0 ? AppTheme.red(context) : AppTheme.green(context),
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

          // 4. Draggable Bottom Sheet with Search Bar Inside
          _buildDraggableSheet(mapData, sections),

          // 5. Menu Backdrop — закрывает меню тапом вне панели, не дёргая карту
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

          // 6. Top-Right Floating Menu Button (поверх таблицы и backdrop)
          Positioned(
            top: MediaQuery.of(context).padding.top + 12,
            right: 12,
            child: _buildFloatingMenu(),
          ),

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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(isCircle ? 22 : 20);
    final baseSurface = isDark
        ? const Color(0xFF1C1C1E).withValues(alpha: 0.86)
        : Colors.white.withValues(alpha: 0.90);
    final blendedBg = Color.alphaBlend(
      color.withValues(alpha: isDark ? 0.22 : 0.14),
      baseSurface,
    );

    return GestureDetector(
      onTap: onTap,
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            padding: label.isNotEmpty
                ? const EdgeInsets.symmetric(horizontal: 12, vertical: 7)
                : const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: blendedBg,
              borderRadius: radius,
              border: Border.all(
                color: color.withValues(alpha: isDark ? 0.42 : 0.32),
                width: 0.9,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.10),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: color, size: 17),
                if (label.isNotEmpty) ...[
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      color: color,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.15,
                    ),
                  ),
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
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingMenu() {
    final perms = ref.watch(permissionStateProvider);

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
                      child: const IncidentReportsScreen(),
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
        final isDark = Theme.of(context).brightness == Brightness.dark;
        return Container(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
            border: Border(
              top: BorderSide(
                color: AppTheme.glassBorder(context),
                width: 0.8,
              ),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.16),
                blurRadius: 24,
                offset: const Offset(0, -4),
              ),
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
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(55),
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: isDark ? AppTheme.secondaryDarkBackground : Colors.white,
            borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
            border: Border.all(
              color: AppTheme.glassBorder(context),
              width: 0.8,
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
                  onChanged: (value) => ref.read(mapSearchQueryProvider.notifier).update(value),
                  style: TextStyle(color: onSurface, fontSize: 14),
                  decoration: InputDecoration(
                    filled: false,
                    hintText: 'Название, адрес дома, начальник, участок…',
                    hintStyle: TextStyle(color: onSurface.withAlpha(100), fontSize: 13.5),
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
                  icon: Icon(Icons.cancel_rounded, color: onSurface.withAlpha(110), size: 18),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () {
                    _searchController.clear();
                    ref.read(mapSearchQueryProvider.notifier).update('');
                  },
                ),
              VerticalDivider(width: 16, indent: 10, endIndent: 10, color: onSurface.withAlpha(30)),
              IconButton(
                icon: Icon(
                  filter.showOnlyIncidents ? Icons.warning_rounded : Icons.warning_amber_rounded,
                  color: filter.showOnlyIncidents ? AppTheme.red(context) : onSurface.withAlpha(145),
                  size: 20,
                ),
                tooltip: 'Только с инцидентами',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                onPressed: () => ref.read(mapFilterProvider.notifier).toggleOnlyIncidents(),
              ),
              const SizedBox(width: 2),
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
            color: AppTheme.green(context).withValues(alpha: 0.6),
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
  // --------------------------------------------------------------------------
  // Pin Color Helpers — три уровня индикации
  // --------------------------------------------------------------------------

  /// Возвращает цвет пина по colorStatus: normal=синий, partial=оранжевый, full=красный
  Color _pinColorFromStatus(String status) {
    return switch (status) {
      'full'    => const Color(0xFFE53935), // насыщенный красный
      'partial' => const Color(0xFFFB8C00), // насыщенный оранжевый
      _         => AppTheme.accent(context), // стандартный синий (нет инцидента)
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
                    ? AppTheme.green(context)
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
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.96),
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
                        color: Colors.black.withValues(alpha: 0.32),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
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
                        _buildStatusRow('✅', 'Норма', AppTheme.green(context))
                      else ...[
                        _buildStatusRow('⚠️', 'Есть инциденты', AppTheme.orange(context)),
                        if (residentsWithoutHeating > 0) ...[
                          const SizedBox(height: 2),
                          _buildStatusRow('⚠️', 'Без отопл.: $residentsWithoutHeating чел.', AppTheme.red(context)),
                        ],
                        if (residentsWithoutHotWater > 0) ...[
                          const SizedBox(height: 2),
                          _buildStatusRow('⚠️', 'Без ГВС: $residentsWithoutHotWater чел.', AppTheme.red(context)),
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
                      padding: const EdgeInsets.only(left: 12, right: 38, top: 10, bottom: 12),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.96),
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
                            color: Colors.black.withValues(alpha: 0.32),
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
                            _buildCalloutRow('📋', 'Лицевых счетов: $accountsCount'),
                            const SizedBox(height: 3),
                          ],
                          _buildCalloutRow('👥', 'Жильцов: ${loc.residentsCount ?? 0}'),
                          const SizedBox(height: 5),
                          if (servicesProvided)
                            _buildStatusRow('✅', 'Услуги подаются', AppTheme.green(context))
                          else ...[
                            if (hotWaterStopped) ...[
                              _buildStatusRow('🚫', 'ГВС отключено', AppTheme.red(context)),
                              const SizedBox(height: 2),
                            ],
                            if (heatingStopped) ...[
                              _buildStatusRow('🚫', 'Отопление отключено', AppTheme.red(context)),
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
                                AppTheme.orange(context),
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
                      top: 8,
                      right: 8,
                      child: Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: AppTheme.accent(context),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.info_outline_rounded, color: Colors.white, size: 15),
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
            const Text('🗺', style: TextStyle(fontSize: 12)),
            const SizedBox(width: 4),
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
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(color: AppTheme.red(context), borderRadius: BorderRadius.circular(18)),
                  child: const Icon(Icons.delete_outline_rounded, color: Colors.white, size: 22),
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
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(color: AppTheme.orange(context), borderRadius: BorderRadius.circular(18)),
                  child: const Icon(Icons.edit_rounded, color: Colors.white, size: 22),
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
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(color: AppTheme.accent(context), borderRadius: BorderRadius.circular(18)),
                  child: const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 22),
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
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(color: AppTheme.red(context), borderRadius: BorderRadius.circular(18)),
                  child: const Icon(Icons.delete_outline_rounded, color: Colors.white, size: 22),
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
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(color: AppTheme.orange(context), borderRadius: BorderRadius.circular(18)),
                  child: const Icon(Icons.edit_rounded, color: Colors.white, size: 22),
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
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(color: AppTheme.accent(context), borderRadius: BorderRadius.circular(18)),
                  child: const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 22),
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
            IosSquircleIcon(
              icon: Icons.home_rounded,
              color: AppTheme.green(context),
              size: 40,
            ),
            const SizedBox(width: 14),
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
    final accent = AppTheme.accent(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(right: 8.0),
      child: ChoiceChip(
        label: Text(
          label,
          style: TextStyle(
            color: isSelected
                ? Colors.white
                : Theme.of(context).colorScheme.onSurface.withAlpha(190),
            fontSize: 12.5,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
        selected: isSelected,
        onSelected: (_) => onSelected(),
        selectedColor: accent,
        backgroundColor: isDark ? AppTheme.secondaryDarkBackground : Colors.white,
        shape: StadiumBorder(
          side: BorderSide(
            color: isSelected ? accent : AppTheme.glassBorder(context),
            width: 0.9,
          ),
        ),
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
            icon: Icon(Icons.arrow_back_ios, color: AppTheme.accent(context), size: 20),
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
    showHouseDetailSheet(
      context,
      initialLocation: initialLoc,
      onEditLocation: _editLocation,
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
    // OFFLINE: удаление котельной каскадно удаляет на сервере её дома и
    // инциденты. Решать это по локальной копии, которая могла устареть,
    // нельзя — только при связи с сервером.
    if (ref.read(isOfflineProvider)) {
      _showOnlineOnly('Удаление котельной');
      return;
    }
    final confirm = await showIosConfirmDialog(
      context,
      title: 'Удалить котельную?',
      message: 'Вы уверены, что хотите удалить котельную ${bh.address}?',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    
    if (confirm) {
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
