import 'dart:async';
import 'dart:io' show File;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'utils/app_theme.dart';
import 'utils/platform_info.dart';
import 'providers/theme_provider.dart';
import 'utils/constants.dart';
import 'screens/map_screen.dart';
import 'screens/login_screen.dart';
import 'providers/auth_providers.dart';
import 'services/server_manager.dart';
import 'providers/cached_tile_provider.dart';

import 'services/sync_worker.dart';
import 'services/outbox_sync_service.dart';
import 'services/realtime_service.dart';
import 'services/data_sync_service.dart';
import 'services/sync_service.dart';
import 'services/wns_push_service.dart';
import 'services/chat_read_service.dart';
import 'services/boiler_house_service.dart';
import 'services/incident_service.dart';
import 'services/location_service.dart';
import 'services/secure_storage_service.dart';
import 'services/permission_service.dart';
import 'services/server_reachability_service.dart';
import 'services/user_service.dart';
import 'services/offline_cache_service.dart';
import 'services/offline_tile_warmer.dart';
import 'providers/offline_edit_permission.dart';
import 'providers/connectivity_provider.dart';
import 'repositories/offline_outbox_repository.dart';
import 'repositories/sync_repository.dart';
import 'utils/chat_resilience.dart';
import 'utils/offline_files.dart';
import 'providers/incident_providers.dart';
import 'services/tenant_service.dart';
import 'utils/app_logger.dart';
import 'widgets/connectivity_banner.dart';

final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // SECURITY: в release проверка TLS-сертификата обязательна.
  // Обход доступен только в debug-сборках — см. utils/secure_http.dart (на Web — no-op)
  AppPlatform.initGlobalHttpOverrides();

  // MULTI-TENANCY: организацию поднимаем в память ПЕРВЫМ делом — от неё
  // зависит имя файла локальной БД, которое читается синхронно при её
  // открытии. Без этого первый запуск после рестарта открыл бы кэш
  // «без организации».
  await TenantService.restore();

  // Увеличиваем ImageCache — декодированные тайлы карты остаются
  // в оперативной памяти и при зуме показываются мгновенно
  // (по умолчанию: 100 изображений / 100MB — слишком мало для карты)
  PaintingBinding.instance.imageCache.maximumSize = 1000;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 300 << 20; // 300MB

  await CachedTileProviderManager.instance.init();

  await AppPlatform.initMacOsWindow();

  // ============================================================
  // Инициализация ServerManager
  // ============================================================
  const storage = FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
    mOptions: MacOsOptions(accessibility: KeychainAccessibility.first_unlock),
  );

  final serverManager = ServerManagerNotifier(
    read: (key) => storage.read(key: 'sm_$key'),
    write: (key, value) => storage.write(key: 'sm_$key', value: value),
    onServerSwitch: () async {
      // Очищаем токены при смене сервера
      await storage.delete(key: AppConstants.accessTokenKey);
      await storage.delete(key: AppConstants.refreshTokenKey);
      debugPrint('🖥️ [Main] Токены очищены при смене сервера');
    },
  );
  await serverManager.init();

  // Устанавливаем текущие URL в AppConstants
  _syncConstants(serverManager.state);

  // Слушаем изменения сервера для обновления AppConstants
  serverManager.addListener(() {
    _syncConstants(serverManager.state);
  });

  runApp(
    ProviderScope(
      overrides: [
        serverManagerProvider.overrideWith((_) => serverManager),
      ],
      child: const MyApp(),
    ),
  );
}

/// Синхронизация AppConstants с текущим активным сервером
void _syncConstants(ServerManagerState state) {
  AppConstants.baseUrl = state.currentBaseUrl;
  AppConstants.wsBaseUrl = state.currentWsBaseUrl;
  debugPrint('🖥️ [Main] baseUrl = ${AppConstants.baseUrl}');
}

class MyApp extends ConsumerStatefulWidget {
  const MyApp({super.key});

  @override
  ConsumerState<MyApp> createState() => _MyAppState();
}

class _MyAppState extends ConsumerState<MyApp> with WidgetsBindingObserver {
  bool _syncInitialized = false;
  StreamSubscription<Map<String, dynamic>>? _permissionSub;
  ProviderSubscription<ServerReachability>? _reachabilitySub;
  ProviderSubscription<bool>? _offlineAccessSub;
  ProviderSubscription<SyncWorker>? _syncWorkerSub;
  ProviderSubscription<OutboxSyncService>? _outboxSyncSub;
  Timer? _periodicWarmTimer;
  bool _wasOffline = false;
  bool _catchingUp = false;

  /// Связь с сервером восстановилась после offline-периода.
  ///
  /// Порядок важен:
  /// 1. Сначала отправляем СВОИ накопленные изменения и платежи кассы (`offline_outbox` + `pending_changes`).
  /// 2. Затем восстанавливаем актуальные данные из базы (изменения других пользователей:
  ///    котельные, дома, инциденты, счета, платёжные документы, УК, сотрудники).
  Future<void> _onServerBack() async {
    if (_catchingUp) return;
    _catchingUp = true;
    logDebug('🌐 [Main] Server reachable again — catching up');
    try {
      ref.invalidate(currentUserProvider);
      await ref.read(permissionStateProvider.notifier).loadFromServer();
      await ref.read(outboxSyncServiceProvider).syncNow();
      await ref.read(syncWorkerProvider).syncNow();
      final realtime = ref.read(realtimeServiceProvider);
      if (!realtime.isConnected) {
        realtime.reconnectNow().ignore();
      }
      await ref.read(syncServiceProvider).incrementalSync();
      // Полный reconcile основных коллекций в Drift, чтобы подтянуть правки других пользователей.
      await Future.wait([
        () async {
          try {
            await ref.read(boilerHouseServiceProvider).getAllBoilerHouses();
          } catch (e) {
            logDebug('⚠️ [Main] Post-offline boiler houses refresh failed: $e');
          }
        }(),
        () async {
          try {
            await ref.read(locationServiceProvider).getAllSavedLocations();
          } catch (e) {
            logDebug('⚠️ [Main] Post-offline locations refresh failed: $e');
          }
        }(),
        () async {
          try {
            await ref.read(incidentServiceProvider).getAllIncidents();
          } catch (e) {
            logDebug('⚠️ [Main] Post-offline incident refresh failed: $e');
          }
        }(),
      ]);
      ref.invalidate(allIncidentsProvider);
      ref.read(unreadCountsProvider.notifier).fetchAll().ignore();
      // force: true — гарантированно забираем изменения других пользователей в счетах и ПД.
      _warmOfflineCache(force: true);
    } catch (e) {
      logDebug('⚠️ [Main] Post-offline catch-up failed: $e');
    } finally {
      _catchingUp = false;
    }
  }

  /// OFFLINE (Resilient Online-First + полная автономная копия БД):
  /// - ждёт загрузку И профиля, И матрицы прав (без гонки!);
  /// - реквизиты, тарифы и смена греются для всех;
  /// - полная поэтапная выгрузка базы (дома, котельные, инциденты, счета, ПД,
  ///   УК, сотрудники, тайлы карты) — если включено право работы без интернета.
  void _warmOfflineCache({bool force = false}) {
    Future.microtask(() async {
      try {
        if (ref.read(isOfflineProvider)) return;
        await Future.wait([
          ref.read(currentUserProvider.future),
          ref.read(permissionStateProvider.notifier).ensureLoaded(),
        ]);
        if (ref.read(isOfflineProvider)) return;
        await ref.read(offlineCacheServiceProvider).warmResilientEssentials();
        if (!ref.read(canEditOfflineProvider)) return;
        await ref.read(offlineCacheServiceProvider).warmCache(force: force);
        await ref.read(offlineTileWarmerProvider).warmAroundObjects();
      } catch (e) {
        logDebug('⚠️ [Main] Offline cache warming failed: $e');
      }
    });
  }

  /// OFFLINE (фаза 9 + Resilient Chat): фото и вложения чатов, ждавшие загрузки,
  /// чьих записей в очередях больше нет — удаляем локальные копии.
  Future<void> _cleanupOrphanedOfflinePhotos() async {
    if (kIsWeb) return;
    try {
      final dir = await pendingPhotosDirectory();
      if (await dir.exists()) {
        final keep = await ref.read(syncRepositoryProvider).pendingPhotoPaths();
        await for (final entity in dir.list()) {
          if (entity is File && !keep.contains(entity.path)) {
            await entity.delete();
          }
        }
      }
      final chatDir = await pendingChatAttachmentsDirectory();
      if (await chatDir.exists()) {
        final keepChat = await ref
            .read(offlineOutboxRepositoryProvider)
            .pendingChatAttachmentPaths();
        await for (final entity in chatDir.list()) {
          if (entity is File && !keepChat.contains(entity.path)) {
            await entity.delete();
          }
        }
      }
    } catch (e) {
      logDebug('⚠️ [Main] Orphaned offline attachment cleanup failed: $e');
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Start the background sync worker (outgoing pending changes).
    // OFFLINE: listenManual, а не однократный read: провайдер пересоздаётся
    // при смене организации (другой файл БД), и новый экземпляр раньше
    // так и не запускался — очередь новой организации не отправлялась.
    _syncWorkerSub = ref.listenManual<SyncWorker>(
      syncWorkerProvider,
      (prev, next) {
        prev?.stop();
        next.start();
      },
      fireImmediately: true,
    );
    _outboxSyncSub = ref.listenManual<OutboxSyncService>(
      outboxSyncServiceProvider,
      (prev, next) {
        prev?.stop();
        next.start();
      },
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _permissionSub?.cancel();
    _reachabilitySub?.close();
    _offlineAccessSub?.close();
    _syncWorkerSub?.close();
    _outboxSyncSub?.close();
    _periodicWarmTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      // Приложение уходит в фон / экран заблокирован.
      // Отправляем финальный pong пока WebSocket ещё жив.
      try {
        final realtimeService = ref.read(realtimeServiceProvider);
        realtimeService.sendLastPong();
        debugPrint('📱 [Main] App paused — sent last pong');
      } catch (_) {}
    }

    if (state == AppLifecycleState.resumed && _syncInitialized) {
      // Приложение вернулось из фона / экран разблокирован:
      // проверяем реальную доступность через /api/v1/health/ping и запускаем outbox.
      debugPrint('📱 [Main] App resumed — probing health/ping & reconnecting');
      Future.microtask(() async {
        try {
          final reachable = await ref
              .read(serverReachabilityProvider.notifier)
              .probeOnAppResume();
          if (reachable) {
            await ref.read(outboxSyncServiceProvider).syncPending();
            await ref.read(syncWorkerProvider).syncPending();
            final realtimeService = ref.read(realtimeServiceProvider);
            await realtimeService.reconnectNow();
          }

          // Обновляем права доступа при возврате из фона
          // (администратор мог изменить права, пока приложение было свёрнуто)
          ref.read(permissionStateProvider.notifier).loadFromServer();

          // Догоняем пропущенные данные через HTTP
          final syncService = ref.read(syncServiceProvider);
          await syncService.incrementalSync();

          // Полный reconcile инцидентов
          try {
            final incidentService = ref.read(incidentServiceProvider);
            await incidentService.getAllIncidents();
            debugPrint('✅ [Main] Post-resume sync completed');
          } catch (e) {
            debugPrint('⚠️ [Main] Post-resume incident refresh failed: $e');
          }

          ref.invalidate(allIncidentsProvider);
          ref.read(unreadCountsProvider.notifier).fetchAll().ignore();
        } catch (e) {
          debugPrint('⚠️ [Main] Post-resume reconnect failed: $e');
        }
      });
    }

    if (state == AppLifecycleState.detached) {
      // LAST GASP: Приложение закрывается (свайп kill).
      // WebSocket может ещё быть жив — пробуем отправить финальный pong.
      try {
        final realtimeService = ref.read(realtimeServiceProvider);
        realtimeService.sendLastPong();
      } catch (_) {
        // Провайдер может быть уже disposed — не критично
      }
    }
  }

  /// Called once when the user is authenticated.
  /// Connects WebSocket, starts DataSyncService, runs initial incremental sync.
  void _initializeSyncPipeline() {
    if (_syncInitialized) return;
    _syncInitialized = true;

    Future.microtask(() async {
      // 0. Force fresh re-read from local DB
      ref.invalidate(allIncidentsProvider);

      // 1. Connect WebSocket
      final realtimeService = ref.read(realtimeServiceProvider);
      await realtimeService.connect();

      // 1.5 КРИТИЧНО: Слушаем force_logout (деактивация/блокировка админом)
      realtimeService.onForceLogout.listen((reason) async {
        logDebug('⛔ [Main] Force logout received: $reason');
        
        // Очищаем сохраненные токены
        final storage = ref.read(secureStorageServiceProvider);
        await storage.clearAuthData();
        
        // Отключаем WebSocket (уже сделано в RealtimeService, но для надёжности)
        realtimeService.disconnect();
        
        // Обновляем состояние авторизации → выкидываем на экран логина
        // и очищаем OfflineAuthVault, чтобы заблокированный аккаунт не мог войти офлайн.
        ref.read(authProvider.notifier).logout(clearOfflineVault: true);
        
        // Показываем уведомление пользователю
        final message = reason == 'deactivated'
            ? 'Ваш аккаунт был деактивирован администратором'
            : reason == 'blocked'
                ? 'Ваш аккаунт был заблокирован администратором'
                : 'Вы были отключены: $reason';
        
        scaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 5),
            backgroundColor: Colors.red,
          ),
        );
      });

      // 2. Start DataSyncService (listens to WS messages)
      final dataSyncService = ref.read(dataSyncServiceProvider);
      await dataSyncService.start();

      // 2.5 Права от администратора в реальном времени.
      // BUGFIX: RealtimeService публиковал permission_update в
      // onPermissionUpdate, но подписчика не было — изменения прав доходили
      // только после перезахода или 403. Кэш прав — основа offline-режима,
      // поэтому он должен обновляться сразу.
      _permissionSub?.cancel();
      _permissionSub = realtimeService.onPermissionUpdate.listen((payload) {
        Map<String, bool> toBoolMap(dynamic raw) => raw is Map
            ? raw.map((k, v) => MapEntry(k.toString(), v == true))
            : <String, bool>{};
        final full = payload['full_permissions'];
        ref.read(permissionStateProvider.notifier).applyDelta(
              toBoolMap(payload['changes']),
              full is Map ? toBoolMap(full) : null,
              (payload['version'] as num?)?.toInt() ?? 0,
            );
        // Флаг offline-доступа живёт в профиле — перечитываем и его.
        ref.invalidate(currentUserProvider);
      });

      // 2.6 OFFLINE: сервер снова доступен → догоняем всё, что пропустили.
      // КРИТИЧНО: при возврате Wi-Fi состояние идёт unreachable → reconnecting → reachable!
      // Поэтому запоминаем `_wasOffline = true` при unreachable и реагируем на
      // приход `reachable`, даже если между ними было `reconnecting`.
      _reachabilitySub?.close();
      _wasOffline = ref.read(isOfflineProvider);
      _reachabilitySub = ref.listenManual<ServerReachability>(
        serverReachabilityProvider,
        (prev, next) {
          if (next == ServerReachability.unreachable) {
            _wasOffline = true;
          } else if (next == ServerReachability.reachable && _wasOffline) {
            _wasOffline = false;
            _onServerBack();
          }
        },
      );

      // 2.7 OFFLINE: как только у пользователя включается право работы без интернета
      // (при загрузке профиля или в реальном времени от админа), сразу запускаем
      // фоновую докачку базы на устройство.
      _offlineAccessSub?.close();
      _offlineAccessSub = ref.listenManual<bool>(
        canEditOfflineProvider,
        (prev, next) {
          if (next && prev != true) {
            _warmOfflineCache(force: true);
          }
        },
      );

      // Периодически (раз в 30 минут, пока онлайн и есть офлайн-право) тихо держим
      // локальную копию базы актуальной.
      _periodicWarmTimer?.cancel();
      _periodicWarmTimer = Timer.periodic(OfflineCacheService.minInterval, (_) {
        if (!mounted || !_syncInitialized) return;
        if (!ref.read(isOfflineProvider) && ref.read(canEditOfflineProvider)) {
          _warmOfflineCache();
        }
      });

      // 3. Run initial incremental sync (catch-up via HTTP)
      // OFFLINE (1.4): старт без сети допустим — incrementalSync и
      // getAllIncidents ловят свои ошибки сами, а при появлении связи
      // догонит _onServerBack. Пока сервер известен как недоступный,
      // запросы отклоняются сразу (OfflineCacheInterceptor), без таймаутов.
      final syncService = ref.read(syncServiceProvider);
      await syncService.incrementalSync();

      // 3.5 Full incident refresh: reconcile local DB against server
      try {
        final incidentService = ref.read(incidentServiceProvider);
        await incidentService.getAllIncidents();
        logDebug('✅ [Main] Full incident refresh completed');
      } catch (e) {
        logDebug('⚠️ [Main] Full incident refresh failed: $e');
      }
      // 3.6 Загружаем непрочитанные сообщения чатов инцидентов сразу при старте,
      // чтобы и кнопка «Инциденты» на карте, и журнал сразу показывали счётчики.
      ref.read(unreadCountsProvider.notifier).fetchAll().ignore();

      // 4. Listen for WS reconnects → gap detection (debounced)
      DateTime? lastReconnectHandled;
      realtimeService.onReconnect.listen((_) async {
        final now = DateTime.now();
        if (lastReconnectHandled != null &&
            now.difference(lastReconnectHandled!).inSeconds < 10) {
          logDebug('🔄 [Main] WS reconnected — skipping gap check (cooldown)');
          return;
        }
        lastReconnectHandled = now;
        logDebug('🔄 [Main] WS reconnected — checking for gap');
        await syncService.checkAndFillGap(dataSyncService.lastWSActionLogId);
        
        // КРИТИЧНО: Полный reconcile инцидентов при reconnect.
        // Если инциденты были удалены напрямую из БД (не через API),
        // action_log не создаётся и WebSocket не уведомляет.
        // reconcileIncidents() сверяет локальную БД с сервером и удаляет стейл записи.
        try {
          final incidentService = ref.read(incidentServiceProvider);
          await incidentService.getAllIncidents();
          logDebug('✅ [Main] Incident reconcile on reconnect completed');
        } catch (e) {
          logDebug('⚠️ [Main] Incident reconcile on reconnect failed: $e');
        }
        
        // Drift watch streams are reactive — data from incrementalSync + getAllIncidents
        // flows through automatically. No need to invalidate mapDataProvider (which would
        // trigger a full _fetchInitialData() storm with 3 parallel API calls).
        ref.invalidate(allIncidentsProvider);
        ref.read(unreadCountsProvider.notifier).fetchAll().ignore();
      });

      logDebug('✅ [Main] Sync pipeline initialized');

      // 4.5 OFFLINE: предзагрузка для работы без сети и уборка файлов.
      _warmOfflineCache();
      _cleanupOrphanedOfflinePhotos();

      // 5. Register WNS channel for Windows push notifications
      if (AppPlatform.isWindows) {
        final wnsPushService = ref.read(wnsPushServiceProvider);
        await wnsPushService.registerIfWindows();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authProvider);

    // Reset sync flag when user logs out so the pipeline re-initializes on next login
    if (authState.status != AuthStatus.authenticated) {
      if (_syncInitialized) {
        _permissionSub?.cancel();
        _permissionSub = null;
        _reachabilitySub?.close();
        _reachabilitySub = null;
        _offlineAccessSub?.close();
        _offlineAccessSub = null;
        _periodicWarmTimer?.cancel();
        _periodicWarmTimer = null;
        Future.microtask(() {
          ref.read(unreadCountsProvider.notifier).reset();
        });
      }
      _syncInitialized = false;
    }

    // When authenticated, initialize the sync pipeline
    if (authState.status == AuthStatus.authenticated && !_syncInitialized) {
      _initializeSyncPipeline();
    }

    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp(
      title: 'Teplo Service',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      scaffoldMessengerKey: scaffoldMessengerKey,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('ru'),
        Locale('en'),
      ],
      locale: const Locale('ru'),
      builder: (context, child) {
        if (child == null) return const SizedBox.shrink();
        if (authState.status != AuthStatus.authenticated) return child;
        return Column(
          children: [
            const ConnectivityBanner(includeTopPadding: true),
            Expanded(child: child),
          ],
        );
      },
      home: _getHome(authState),
    );
  }

  Widget _getHome(AuthState authState) {
    if (authState.isLoading && authState.status == AuthStatus.initial) {
      return Scaffold(
        backgroundColor: AppTheme.effectiveDarkBackground,
        body: const Center(
          child: CircularProgressIndicator(color: AppTheme.primaryBlue),
        ),
      );
    }

    if (authState.status == AuthStatus.authenticated) {
      return MapScreen();
    }

    return const LoginScreen();
  }
}
