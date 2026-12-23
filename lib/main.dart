import 'dart:async';
import 'package:universal_io/universal_io.dart' show File;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'utils/app_theme.dart';
import 'utils/image_cache_budget.dart';
import 'utils/platform_info.dart';
import 'providers/theme_provider.dart';
import 'providers/app_update_provider.dart';
import 'utils/constants.dart';
import 'screens/map_screen.dart';
import 'widgets/operator_shortcuts.dart';
import 'screens/login_screen.dart';
import 'providers/auth_providers.dart';
import 'services/server_manager.dart';
import 'providers/cached_tile_provider.dart';

import 'services/sync_worker.dart';
import 'services/reconnect_sync.dart';
import 'services/outbox_sync_service.dart';
import 'services/background_process_gate.dart';
import 'services/realtime_service.dart';
import 'services/data_sync_service.dart';
import 'services/sync_service.dart';
import 'services/wns_push_service.dart';
import 'services/mobile_push_service.dart';
import 'services/chat_read_service.dart';
import 'services/boiler_house_service.dart';
import 'services/incident_service.dart';
import 'services/location_service.dart';
import 'services/secure_storage_service.dart';
import 'services/permission_service.dart';
import 'services/server_reachability_service.dart';
import 'services/user_service.dart';
import 'services/user_cache_service.dart';
import 'database/offline_identity.dart';
import 'services/offline_cache_service.dart';
import 'services/offline_tile_warmer.dart';
import 'providers/offline_edit_permission.dart';
import 'providers/connectivity_provider.dart';
import 'repositories/offline_outbox_repository.dart';
import 'repositories/sync_repository.dart';
import 'utils/chat_resilience.dart';
import 'utils/offline_files.dart';
import 'providers/incident_providers.dart';
import 'providers/map_providers.dart';
import 'services/tenant_service.dart';
import 'utils/app_logger.dart';
import 'utils/global_snack.dart' show scaffoldMessengerKey;
import 'widgets/connectivity_banner.dart';
import 'widgets/auto_dismiss_scaffold_messenger.dart';

export 'utils/global_snack.dart' show scaffoldMessengerKey;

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

  configureImageCache(PaintingBinding.instance.imageCache);

  await CachedTileProviderManager.instance.init();

  await AppPlatform.initMacOsWindow();

  // ============================================================
  // Инициализация ServerManager
  // ============================================================
  // Менеджер загружается до ProviderScope. Переключить сервер можно после
  // получения менеджера из провайдера, когда доступен контроллер сессии.
  late Future<void> Function() resetServerSession;
  final serverManager = ServerManagerNotifier(
    read: (key) => SecureStorageService.readRaw('sm_$key'),
    write: (key, value) => SecureStorageService.writeRaw('sm_$key', value),
    onServerSwitch: () async {
      // Очищаем токены, контекст организации и кэш пользователя при смене сервера
      await resetServerSession();
      debugPrint('🖥️ [Main] Токены и контекст тенанта очищены при смене сервера');
    },
  );
  await serverManager.init();

  // Устанавливаем текущие URL в AppConstants
  _syncConstants(serverManager.state);
  await UserCacheService.preload();

  // Слушаем изменения сервера для обновления AppConstants
  serverManager.addListener(() {
    _syncConstants(serverManager.state);
  });

  runApp(
    ProviderScope(
      overrides: [
        serverManagerProvider.overrideWith((ref) {
          resetServerSession = () => ref.read(authProvider.notifier).resetForServerSwitch();
          return serverManager;
        }),
      ],
      child: const MyApp(),
    ),
  );
}

/// Синхронизация AppConstants с текущим активным сервером
void _syncConstants(ServerManagerState state) {
  AppConstants.baseUrl = state.currentBaseUrl;
  AppConstants.wsBaseUrl = state.currentWsBaseUrl;
  if (kEnvApiBaseUrl.trim().isNotEmpty) {
    debugPrint('🖥️ [Main] baseUrl = ${AppConstants.baseUrl} (override via --dart-define=API_BASE_URL)');
  } else {
    debugPrint('🖥️ [Main] baseUrl = ${AppConstants.baseUrl}');
  }
}

class MyApp extends ConsumerStatefulWidget {
  const MyApp({super.key});

  @override
  ConsumerState<MyApp> createState() => _MyAppState();
}

class _MyAppState extends ConsumerState<MyApp> with WidgetsBindingObserver {
  final _mapKey = GlobalKey<MapScreenState>();
  OfflineIdentity? _syncIdentity;
  int _sessionEpoch = 0;
  bool get _syncInitialized => _syncIdentity != null;
  StreamSubscription<Map<String, dynamic>>? _permissionSub;
  StreamSubscription<String>? _forceLogoutSub;
  StreamSubscription<void>? _wsReconnectSub;
  StreamSubscription<void>? _httpProbeSub;
  StreamSubscription<String>? _interfaceTransitionSub;
  ProviderSubscription<ServerReachability>? _reachabilitySub;
  ProviderSubscription<bool>? _gateOfflineSub;
  ProviderSubscription<bool>? _offlineAccessSub;
  ProviderSubscription<SyncWorker>? _syncWorkerSub;
  ProviderSubscription<OutboxSyncService>? _outboxSyncSub;
  Timer? _periodicWarmTimer;
  bool _wasOffline = false;
  bool _catchingUp = false;
  bool _catchUpAgain = false;

  Future<void> _resumeQueues(
    BackgroundProcessGate gate,
    int generation, {
    bool initial = false,
  }) async {
    final identity = ref.read(offlineIdentityProvider);
    bool current() => mounted && _syncInitialized &&
        gate.isGenerationCurrent(generation) && !ref.read(isOfflineProvider) &&
        ref.read(offlineIdentityProvider) == identity;
    if (!current() || identity.user == null) return;
    final permissions = ref.read(permissionStateProvider.notifier);
    try {
      await Future.wait([
        initial ? permissions.ensureLoaded() : permissions.loadFromServer(),
        initial ? ref.read(currentUserProvider.future) : ref.refresh(currentUserProvider.future),
      ]);
    } catch (e) {
      logDebug('⚠️ [Main] Queue profile refresh deferred: $e');
      return;
    }
    if (!current() || !ref.read(permissionStateProvider).isLoaded ||
        ref.read(currentUserProvider).value?.id != identity.user) {
      return;
    }
    await syncAfterReconnect(
      worker: ref.read(syncWorkerProvider),
      sender: ref.read(outboxSyncServiceProvider),
      isCurrent: current,
    );
  }

  DateTime? _pausedAt;

  /// Связь с сервером восстановилась после offline-периода.
  ///
  /// Порядок важен:
  /// 1. Сначала отправляем СВОИ накопленные изменения и платежи кассы (`offline_outbox` + `pending_changes`).
  /// 2. Затем восстанавливаем актуальные данные из базы (изменения других пользователей:
  ///    котельные, дома, инциденты, счета, платёжные документы, УК, сотрудники).
  void _checkRecovery() {
    // Обновления интерфейса и HTTP-пробы приходят в любом порядке.
    scheduleMicrotask(() {
      if (!mounted || !_syncInitialized || !_wasOffline ||
          ref.read(isOfflineProvider) ||
          ref.read(serverReachabilityProvider) != ServerReachability.reachable) {
        return;
      }
      _wasOffline = false;
      unawaited(_onServerBack());
    });
  }

  Future<void> _onServerBack() async {
    if (!_syncInitialized || ref.read(isOfflineProvider)) return;
    if (_catchingUp) {
      _catchUpAgain = true;
      return;
    }
    final gate = ref.read(backgroundProcessGateProvider);
    if (gate.mode == BackgroundProcessMode.transitioning ||
        gate.mode == BackgroundProcessMode.login) {
      return;
    }
    final epoch = _sessionEpoch;
    _catchingUp = true;
    final gen = gate.transitionTo(
      BackgroundProcessMode.active,
      reason: 'server_back',
    );
    logDebug('🌐 [Main] Server reachable again — catching up (gen=$gen)');
    try {
      await _resumeQueues(gate, gen);
      if (!mounted || !gate.isGenerationCurrent(gen)) return;
      final realtime = ref.read(realtimeServiceProvider);
      if (!realtime.isConnected) {
        realtime.reconnectNow().ignore();
      }
      await ref.read(syncServiceProvider).incrementalSync();
      if (!mounted || !gate.isGenerationCurrent(gen)) return;
      if (AppPlatform.isMobile) ref.read(mobilePushServiceProvider).start();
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
            await ref.read(locationServiceProvider).refreshMapLocations();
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
      if (!mounted || !gate.isGenerationCurrent(gen)) return;
      ref.read(unreadCountsProvider.notifier).fetchAll().ignore();
      // force: true — гарантированно забираем изменения других пользователей в счетах и ПД.
      _warmOfflineCache(force: true);
    } catch (e) {
      logDebug('⚠️ [Main] Post-offline catch-up failed: $e');
    } finally {
      if (epoch == _sessionEpoch) {
        _catchingUp = false;
        if (_catchUpAgain) {
          _catchUpAgain = false;
          if (mounted && _syncInitialized && !ref.read(isOfflineProvider)) {
            unawaited(_onServerBack());
          }
        }
      }
    }
  }

  /// OFFLINE (Resilient Online-First + полная автономная копия БД):
  /// - ждёт загрузку И профиля, И матрицы прав (без гонки!);
  /// - реквизиты, тарифы и смена греются для всех;
  /// - полная поэтапная выгрузка базы (дома, котельные, инциденты, счета, ПД,
  ///   УК, сотрудники, тайлы карты) — для каждого активного сотрудника в пределах его прав.
  /// - защищён generation counter'ом [BackgroundProcessGate] (BUG-11).
  void _warmOfflineCache({bool force = false}) {
    final gate = ref.read(backgroundProcessGateProvider);
    if (!gate.isBackgroundWorkAllowed || ref.read(isOfflineProvider)) return;
    final gen = gate.generation;
    Future.microtask(() async {
      try {
        if (!mounted || !gate.isGenerationCurrent(gen) || ref.read(isOfflineProvider)) return;
        await Future.wait([
          ref.read(currentUserProvider.future),
          ref.read(permissionStateProvider.notifier).ensureLoaded(),
        ]);
        if (!mounted || !gate.isGenerationCurrent(gen) || ref.read(isOfflineProvider)) return;
        await ref.read(offlineCacheServiceProvider).warmResilientEssentials();
        if (!mounted || !gate.isGenerationCurrent(gen) || !ref.read(canReadOfflineProvider)) return;
        await ref.read(offlineCacheServiceProvider).warmCache(force: force);
        if (!mounted || !gate.isGenerationCurrent(gen) || ref.read(isOfflineProvider)) return;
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
      final identity = ref.read(offlineIdentityProvider);
      if (identity.user == null) return;
      final dir = await pendingPhotosDirectory();
      if (await dir.exists()) {
        final keep = await ref.read(syncRepositoryProvider).pendingPhotoPaths();
        await for (final entity in dir.list()) {
          if (!mounted || ref.read(offlineIdentityProvider) != identity) return;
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
          if (!mounted || ref.read(offlineIdentityProvider) != identity) return;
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
    // Проверяем публичную версию сразу, не ждём открытия настроек. Подписка
    // переживает смену экранов без повторных запросов и перестройки MaterialApp.
    ref.listenManual(appUpdateVersionProvider, (_, _) {});
    // До подтверждения авторизации фоновые сетевые процессы закрыты.
    ref.read(backgroundProcessGateProvider).transitionTo(
      BackgroundProcessMode.login,
      reason: 'app_init',
    );
    // Start the background sync worker (outgoing pending changes).
    // OFFLINE: listenManual, а не однократный read: провайдер пересоздаётся
    // при смене организации (другой файл БД), и новый экземпляр раньше
    // так и не запускался — очередь новой организации не отправлялась.
    _syncWorkerSub = ref.listenManual<SyncWorker>(
      syncWorkerProvider,
      (prev, next) {
        prev?.stop();
        next.start(syncImmediately: _syncInitialized);
      },
      fireImmediately: true,
    );
    _outboxSyncSub = ref.listenManual<OutboxSyncService>(
      outboxSyncServiceProvider,
      (prev, next) {
        prev?.stop();
        next.start(syncImmediately: _syncInitialized);
      },
      fireImmediately: true,
    );
  }

  void _cancelSessionSubscriptions() {
    _sessionEpoch++;
    _syncIdentity = null;
    _catchingUp = false;
    _wasOffline = false;
    _permissionSub?.cancel();
    _permissionSub = null;
    _forceLogoutSub?.cancel();
    _forceLogoutSub = null;
    _wsReconnectSub?.cancel();
    _wsReconnectSub = null;
    _httpProbeSub?.cancel();
    _httpProbeSub = null;
    _interfaceTransitionSub?.cancel();
    _interfaceTransitionSub = null;
    _reachabilitySub?.close();
    _reachabilitySub = null;
    _catchUpAgain = false;
    _gateOfflineSub?.close();
    _gateOfflineSub = null;
    _offlineAccessSub?.close();
    _offlineAccessSub = null;
    _periodicWarmTimer?.cancel();
    _periodicWarmTimer = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelSessionSubscriptions();
    _syncWorkerSub?.close();
    _outboxSyncSub?.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _pausedAt ??= DateTime.now();
    }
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
      final pausedAt = _pausedAt;
      _pausedAt = null;
      final away = pausedAt == null
          ? Duration.zero
          : DateTime.now().difference(pausedAt);
      final realtime = ref.read(realtimeServiceProvider);
      final offlineNow = ref.read(isOfflineProvider);

      // На macOS/Web простое переключение фокуса окна (без сна, < 5s) при живом
      // WS и онлайне не должно рвать сокет, дёргать /auth/refresh и мигать баннером,
      // но обязано тихо догнать возможный gap через checkAndFillGap / incrementalSync.
      if (!offlineNow && realtime.isConnected && away < const Duration(seconds: 5)) {
        final epoch = _sessionEpoch;
        Future.microtask(() async {
          if (!mounted || !_syncInitialized || epoch != _sessionEpoch) return;
          try {
            // iOS может прервать TCP даже при краткой блокировке. Сначала
            // проверяем сокет, иначе запрос сверки уйдёт в зависший канал.
            if (AppPlatform.isMobile && pausedAt != null) {
              await realtime.nudgedReconnect(reason: 'short_mobile_resume');
              if (!mounted || !_syncInitialized || epoch != _sessionEpoch) return;
              if (ref.read(isOfflineProvider)) return;
            }
            final dataSync = ref.read(dataSyncServiceProvider);
            final syncService = ref.read(syncServiceProvider);
            final filledGap = await syncService.checkAndFillGap(dataSync.lastWSActionLogId);
            if (!filledGap && mounted && _syncInitialized) {
              await syncService.incrementalSync();
            }
          } catch (e) {
            debugPrint('⚠️ [Main] Lightweight resume gap-fill failed: $e');
          }
        });
        return;
      }

      // Приложение вернулось из фона / экран разблокирован:
      // проверяем реальную доступность через /api/v1/health/ping и запускаем outbox.
      debugPrint('📱 [Main] App resumed (away=${away.inSeconds}s) — probing health/ping & reconnecting');
      Future.microtask(() async {
        try {
          final reachable = await ref
              .read(serverReachabilityProvider.notifier)
              .probeOnAppResume();
          if (!mounted || !_syncInitialized) return;
          if (!reachable) {
            if (ref.read(isOfflineProvider)) {
              ref.read(backgroundProcessGateProvider).transitionTo(
                BackgroundProcessMode.offline,
                reason: 'app_resumed_unreachable',
              );
            }
            return;
          }

          final gate = ref.read(backgroundProcessGateProvider);
          final gen = gate.transitionTo(
            BackgroundProcessMode.active,
            reason: 'app_resumed_reachable',
          );

          if (!_catchingUp) await _resumeQueues(gate, gen);
          if (!mounted || !gate.isGenerationCurrent(gen)) return;
          final realtimeService = ref.read(realtimeServiceProvider);
          await realtimeService.nudgedReconnect(reason: 'app_resumed');
          await realtimeService.transport?.resume();
          if (!mounted || !gate.isGenerationCurrent(gen)) return;


          // Догоняем пропущенные данные через HTTP (checkAndFillGap + incrementalSync)
          final dataSync = ref.read(dataSyncServiceProvider);
          final syncService = ref.read(syncServiceProvider);
          final filledGap = await syncService.checkAndFillGap(dataSync.lastWSActionLogId);
          if (!filledGap) {
            await syncService.incrementalSync();
          }
          if (!mounted || !gate.isGenerationCurrent(gen)) return;

          // Полный reconcile инцидентов
          try {
            final incidentService = ref.read(incidentServiceProvider);
            await incidentService.getAllIncidents();
            debugPrint('✅ [Main] Post-resume sync completed');
          } catch (e) {
            debugPrint('⚠️ [Main] Post-resume incident refresh failed: $e');
          }

          if (!mounted || !gate.isGenerationCurrent(gen)) return;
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
  void _initializeSyncPipeline(OfflineIdentity identity) {
    if (_syncInitialized) return;
    _syncIdentity = identity;
    final epoch = ++_sessionEpoch;
    bool currentSession() => mounted && epoch == _sessionEpoch &&
        ref.read(offlineIdentityProvider) == identity &&
        ref.read(authProvider).status == AuthStatus.authenticated;

    // Синхронно открываем или паркуем BackgroundProcessGate ещё до microtask.
    final gate = ref.read(backgroundProcessGateProvider);
    final initialOffline = ref.read(isOfflineProvider);
    gate.transitionTo(
      initialOffline
          ? BackgroundProcessMode.offline
          : BackgroundProcessMode.active,
      reason: 'sync_pipeline_init',
    );
    final initGen = gate.generation;

    Future.microtask(() async {
      if (!currentSession()) return;

      // 0. Force fresh re-read from local DB
      ref.invalidate(allIncidentsProvider);

      final realtimeService = ref.read(realtimeServiceProvider);
      final dataSyncService = ref.read(dataSyncServiceProvider);
      ref.read(syncServiceProvider);

      // 1. Синхронизируем BackgroundProcessGate с офлайн-состоянием:
      // при обрыве сети мгновенно гасит WS, прогрев кэша, тайлы и presence.
      _gateOfflineSub?.close();
      _gateOfflineSub = ref.listenManual<bool>(
        isOfflineProvider,
        (prev, isOffline) {
          if (!currentSession()) return;
          ref.read(backgroundProcessGateProvider).transitionTo(
            isOffline
                ? BackgroundProcessMode.offline
                : BackgroundProcessMode.active,
            reason: isOffline ? 'connectivity_offline' : 'connectivity_online',
          );
          if (isOffline) {
            _wasOffline = true;
          } else if (prev == true) {
            _checkRecovery();
          }
        },
        fireImmediately: true,
      );

      // 1.1 Связка HTTP-зонда и смены сетевого интерфейса с WebSocket
      // (паритет с iOS Pulse: onHttpProbeSucceeded → nudgedReconnect,
      // onInterfaceTransition → сброс протухшего TCP-сокета).
      final reachabilityNotifier = ref.read(serverReachabilityProvider.notifier);
      _httpProbeSub?.cancel();
      _httpProbeSub = reachabilityNotifier.onHttpProbeSucceeded.listen((_) {
        if (!currentSession()) return;
        if (!ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed) return;
        realtimeService.nudgedReconnect(reason: 'http_probe_ok').ignore();
      });
      _interfaceTransitionSub?.cancel();
      _interfaceTransitionSub =
          reachabilityNotifier.onInterfaceTransition.listen((transition) {
        if (!currentSession()) return;
        if (!ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed) return;
        realtimeService.handleNetworkInterfaceTransition(transition).ignore();
      });

      // 1.5 КРИТИЧНО: Слушаем force_logout (деактивация/блокировка админом)
      _forceLogoutSub?.cancel();
      _forceLogoutSub = realtimeService.onForceLogout.listen((reason) async {
        if (!currentSession()) return;
        logDebug('⛔ [Main] Force logout received: $reason');
        
        // Очищаем сохраненные токены
        final storage = ref.read(secureStorageServiceProvider);
        await storage.clearAuthData();
        if (!currentSession()) return;
        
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
      await dataSyncService.start();
      if (!currentSession()) return;
      realtimeService.transport?.bind((scopes, {required recovery, required entityIds, required actionHead}) async {
        if (!currentSession() || !ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed) {
          throw StateError('Session paused');
        }
        if (scopes.contains('user_permission') || scopes.contains('system')) {
          await ref.read(permissionStateProvider.notifier).loadFromServer();
          if (!currentSession() || lastPermissionLoadError != null ||
              !ref.read(permissionStateProvider).isLoaded) {
            throw StateError('Current permissions could not be confirmed');
          }
        }
        if (!currentSession() || !ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed) {
          throw StateError('Session paused');
        }
        if (scopes.any(const {'user', 'user_permission', 'system', 'organization'}.contains)) {
          ref.invalidate(currentUserProvider);
        }
        await ref.read(dataSyncServiceProvider).applyCommittedScopes(
          scopes, recovery: recovery, entityIds: entityIds, actionHead: actionHead,
        );
        if (currentSession() && scopes.any(const {'chat_read', 'incident_comment', 'system'}.contains)) {
          await ref.read(unreadCountsProvider.notifier).fetchAll();
        }
      });

      // 2.5 Права от администратора в реальном времени.
      _permissionSub?.cancel();
      _permissionSub = realtimeService.onPermissionUpdate.listen((payload) {
        if (!currentSession()) return;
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
      _reachabilitySub?.close();
      _wasOffline = initialOffline || ref.read(isOfflineProvider);
      _reachabilitySub = ref.listenManual<ServerReachability>(
        serverReachabilityProvider,
        (prev, next) {
          if (next == ServerReachability.unreachable) {
            _wasOffline = true;
          } else if (next == ServerReachability.reachable && _wasOffline) {
            _checkRecovery();
          }
        },
        fireImmediately: true,
      );

      // 2.7 OFFLINE: как только у пользователя включается право работы без интернета
      // (при загрузке профиля или в реальном времени от админа), сразу запускаем
      // фоновую докачку базы на устройство.
      _offlineAccessSub?.close();
      _offlineAccessSub = ref.listenManual<bool>(
        canReadOfflineProvider,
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
        if (!currentSession()) return;
        if (!ref.read(isOfflineProvider) &&
            ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed &&
            ref.read(canReadOfflineProvider)) {
          _warmOfflineCache();
        }
      });

      // 2.8 Listen for WS reconnects → gap detection (debounced)
      DateTime? lastReconnectHandled;
      _wsReconnectSub?.cancel();
      _wsReconnectSub = realtimeService.onReconnect.listen((_) async {
        if (!currentSession()) return;
        if (!ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed) return;
        final now = DateTime.now();
        if (lastReconnectHandled != null &&
            now.difference(lastReconnectHandled!).inSeconds < 10) {
          logDebug('🔄 [Main] WS reconnected — skipping gap check (cooldown)');
          return;
        }
        lastReconnectHandled = now;
        logDebug('🔄 [Main] WS reconnected — checking for gap');
        await ref.read(syncServiceProvider).checkAndFillGap(
          ref.read(dataSyncServiceProvider).lastWSActionLogId,
        );
        if (!currentSession() || !gate.isBackgroundWorkAllowed) return;
        
        try {
          final incidentService = ref.read(incidentServiceProvider);
          await incidentService.getAllIncidents();
          logDebug('✅ [Main] Incident reconcile on reconnect completed');
        } catch (e) {
          logDebug('⚠️ [Main] Incident reconcile on reconnect failed: $e');
        }
        
        if (currentSession()) ref.read(unreadCountsProvider.notifier).fetchAll().ignore();
      });

      // Если стартуем уже в офлайне — все подписки готовы, но сетевой шторм
      // (WS, incrementalSync, прогрев) откладываем до _onServerBack().
      if (!gate.isGenerationCurrent(initGen)) {
        logDebug('📴 [Main] Sync pipeline listeners ready (paused — gate=${gate.mode})');
        return;
      }

      // После перезапуска с сетью не будет события offline → online.
      // Начинаем отправку, когда известен сотрудник, до перезагрузки списков.
      if (!initialOffline && !_catchingUp) {
        try {
          await _resumeQueues(gate, initGen, initial: true);
        } catch (e) {
          logDebug('⚠️ [Main] Startup queues deferred: $e');
        }
        if (!currentSession() || !gate.isGenerationCurrent(initGen)) return;
      }

      // 3. Connect WebSocket
      await realtimeService.connect();
      if (!currentSession() || !gate.isGenerationCurrent(initGen)) return;

      // 3.1 Run initial incremental sync (catch-up via HTTP)
      await ref.read(syncServiceProvider).incrementalSync();
      if (!currentSession() || !gate.isGenerationCurrent(initGen)) return;

      // После воспроизведения истории проверяем все разделы карты, включая
      // дома и котельные. Уже записанные полные снимки повторно не скачиваем.
      await ref.read(mapDataProvider.notifier).reconcileAfterSync();
      if (!currentSession() || !gate.isGenerationCurrent(initGen)) return;

      // 3.6 Загружаем непрочитанные сообщения чатов инцидентов сразу при старте
      ref.read(unreadCountsProvider.notifier).fetchAll().ignore();

      logDebug('✅ [Main] Sync pipeline initialized');

      // 4.5 OFFLINE: предзагрузка для работы без сети и уборка файлов.
      _warmOfflineCache();
      _cleanupOrphanedOfflinePhotos();

      if (AppPlatform.isMobile) ref.read(mobilePushServiceProvider).start();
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

    // Быстрая смена аккаунта может пройти между двумя кадрами. Сверяем
    // саму сессию, даже если оба кадра показывают авторизованного пользователя.
    final identity = authState.status == AuthStatus.authenticated
        ? ref.watch(offlineIdentityProvider)
        : null;
    if (_syncInitialized && identity != _syncIdentity) {
      _cancelSessionSubscriptions();
      if (AppPlatform.isMobile) ref.read(mobilePushServiceProvider).cancel();
      ref.read(backgroundProcessGateProvider).transitionTo(
        BackgroundProcessMode.login,
        reason: 'session_changed',
      );
    }

    if (identity != null && identity.user != null && !_syncInitialized) {
      _initializeSyncPipeline(identity);
    }

    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp(
      title: 'Teplo Service',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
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
        final content = authState.status == AuthStatus.authenticated
            ? OperatorShortcuts(
                openPalette: () => _mapKey.currentState?.openCommandPalette(),
                child: _SafeAreaBannerOverlay(child: child),
              )
            : child;
        return AutoDismissScaffoldMessenger(
          key: scaffoldMessengerKey,
          child: content,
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
      return MapScreen(key: _mapKey);
    }

    return const LoginScreen();
  }
}

/// Накладывает полупрозрачный [ConnectivityBanner] поверх полноэкранного контента
/// (карты) и одновременно сдвигает верхний `SafeArea` дочерних виджетов вниз,
/// чтобы карта просвечивала сквозь баннер, а кнопки HUD/AppBar не перекрывались
/// (эквивалент SwiftUI `.safeAreaInset(edge: .top)` в iOS Pulse).
class _SafeAreaBannerOverlay extends StatefulWidget {
  final Widget child;

  const _SafeAreaBannerOverlay({required this.child});

  @override
  State<_SafeAreaBannerOverlay> createState() => _SafeAreaBannerOverlayState();
}

class _SafeAreaBannerOverlayState extends State<_SafeAreaBannerOverlay> {
  double _bannerHeight = 0;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final extraTop = (_bannerHeight - mq.padding.top).clamp(0.0, double.infinity);

    return Stack(
      children: [
        MediaQuery(
          data: extraTop > 0
              ? mq.copyWith(
                  padding: mq.padding.copyWith(top: mq.padding.top + extraTop),
                  viewPadding: mq.viewPadding.copyWith(
                    top: mq.viewPadding.top + extraTop,
                  ),
                )
              : mq,
          child: widget.child,
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: ConnectivityBanner(
            includeTopPadding: true,
            onHeightChanged: (h) {
              if (!mounted || (_bannerHeight - h).abs() < 0.5) return;
              setState(() => _bannerHeight = h);
            },
          ),
        ),
      ],
    );
  }
}
