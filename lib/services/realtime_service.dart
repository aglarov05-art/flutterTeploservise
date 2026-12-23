import 'dart:async';
import 'dart:convert';
import 'dart:math' as math; // ADDED: for jitter
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../utils/constants.dart';
import '../utils/platform_info.dart';
import '../utils/ws_connector.dart';
import 'background_process_gate.dart';
import 'base_api_service.dart';
import 'secure_storage_service.dart';
import 'server_reachability_service.dart';
import 'tenant_service.dart';
import 'realtime_transport.dart';
import 'package:uuid/uuid.dart';
import 'device_id_service.dart';
import 'dart:developer' as dev;
import 'package:geolocator/geolocator.dart';
import '../utils/app_logger.dart';

final realtimeServiceProvider = Provider<RealtimeService>((ref) {
  ref.keepAlive();
  final storage = ref.watch(secureStorageServiceProvider);
  final deviceService = ref.watch(deviceIdServiceProvider);
  final refreshCoordinator = ref.watch(tokenRefreshCoordinatorProvider);
  final gate = ref.read(backgroundProcessGateProvider);
  final service = RealtimeService(
    storage,
    deviceService,
    transport: ref.watch(realtimeTransportProvider),
    refreshCoordinator: refreshCoordinator,
    isServerUnreachable: () =>
        ref.read(serverReachabilityProvider) == ServerReachability.unreachable,
    isBackgroundAllowed: () => gate.isBackgroundWorkAllowed,
  );
  gate.registerPauseHook('realtime_service', (mode) {
    // При переходе в offline/login/transitioning мгновенно останавливаем WS и
    // отменяем таймеры реконнекта, чтобы не плодить зомби-сокеты.
    service.pauseForGate(mode);
  });
  ref.onDispose(() {
    gate.unregisterPauseHook('realtime_service');
    service.dispose();
  });
  return service;
});

class RealtimeService {
  final SecureStorageService _storage;
  final DeviceIdService _deviceService;
  final TokenRefreshCoordinator _refreshCoordinator;
  final bool Function()? _isServerUnreachable;
  final bool Function()? _isBackgroundAllowed;
  final Duration _nudgePingTimeout;
  final Future<void> Function()? _onNudgeReconnectOverride;
  Completer<bool>? _nudgePingCompleter;
  
  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  
  final RealtimeTransport? transport;
  final String _tab = const Uuid().v4().substring(0, 12);
  final _early = <Map<String, dynamic>>[];
  late final StreamController<Map<String, dynamic>> _messageController = StreamController<Map<String, dynamic>>.broadcast(
    onListen: () {
      for (final item in _early) {
        _messageController.add(item);
      }
      _early.clear();
    },
  );

  void _clearSession() {
    transport?.detach();
    _early.clear();
    _pendingAckIds.clear();
    _ackFlushTimer?.cancel();
    _ackFlushTimer = null;
  }
  Stream<Map<String, dynamic>> get messages => _messageController.stream;

  /// Stream that emits true on reconnect. DataSyncService/SyncService
  /// listens to this to trigger gap detection.
  final _reconnectController = StreamController<void>.broadcast();
  Stream<void> get onReconnect => _reconnectController.stream;

  /// Stream that emits when server sends force_logout (deactivation/block).
  /// Payload is the reason string (e.g. 'deactivated', 'blocked').
  final _forceLogoutController = StreamController<String>.broadcast();
  Stream<String> get onForceLogout => _forceLogoutController.stream;
  bool _forceLoggedOut = false;

  /// Stream that emits when server sends permission_update.
  final _permissionUpdateController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get onPermissionUpdate => _permissionUpdateController.stream;

  /// Stream that emits when server sends chat_read (cross-device unread badge sync).
  final _chatReadController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get onChatRead => _chatReadController.stream;

  /// Stream that emits live staff GPS updates (`type == 'user_location'`).
  final _userLocationController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get onUserLocation => _userLocationController.stream;

  /// Stream that emits live ephemeral boiler house telemetry (`type == 'boiler_telemetry'`).
  final _boilerTelemetryController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get onBoilerTelemetry => _boilerTelemetryController.stream;

  /// Stream that emits guaranteed boiler telemetry alerts (`type == 'boiler_telemetry_alert'`).
  final _boilerTelemetryAlertController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get onBoilerTelemetryAlert => _boilerTelemetryAlertController.stream;

  /// 100ms batch ACK buffer — reduces per-message ACK traffic during bulk ops.
  final Set<String> _pendingAckIds = {};
  Timer? _ackFlushTimer;

  /// Live diagnostic counters for [WebSocketDiagnosticsSheet].
  int _incomingEventsCount = 0;
  int _ackedMessagesCount = 0;
  int _ackBatchesCount = 0;
  int _replayReceived = 0;
  int _replayAcknowledged = 0;
  DateTime? _lastEventAt;
  final _diagnosticsController = StreamController<void>.broadcast();
  int get incomingEventsCount => _incomingEventsCount;
  int get ackedMessagesCount => _ackedMessagesCount;
  int get ackBatchesCount => _ackBatchesCount;
  DateTime? get lastEventAt => _lastEventAt;
  Stream<void> get onDiagnosticsChanged => _diagnosticsController.stream;

  // The totals span reconnects. v3 resets its own page counts on detach.
  void _onReplayDiagnostics() {
    final replay = transport!.diagnostics;
    if (replay.received > _replayReceived) {
      _incomingEventsCount += replay.received - _replayReceived;
      _lastEventAt = DateTime.now();
    }
    if (replay.acknowledged > _replayAcknowledged) {
      _ackedMessagesCount += replay.acknowledged - _replayAcknowledged;
      _ackBatchesCount += replay.acknowledged - _replayAcknowledged;
    }
    _replayReceived = replay.received;
    _replayAcknowledged = replay.acknowledged;
    _emit(_diagnosticsController, null);
  }

  /// Connection state (true = connected)
  final _connectionStateController = StreamController<bool>.broadcast();
  Stream<bool> get connectionState => _connectionStateController.stream;
  bool _isConnected = false;
  bool get isConnected => _isConnected;
  
  bool _isConnecting = false;
  int _connectionGeneration = 0;
  bool _hadSuccessfulConnection = false;
  int _retryCount = 0;
  Timer? _reconnectTimer;

  // ADDED: Deferred backoff reset — only resets _retryCount after 5s of stable connection.
  // Prevents Thundering Herd when server flaps (accept → drop → accept → drop).
  Timer? _stableConnectionTimer;

  // ADDED: Server-ping watchdog replaces the old client heartbeat.
  // The server sends {"type": "ping"} every 30s. We passively monitor
  // _lastPongReceived and tear down the connection if no ping arrives for 90s.
  Timer? _watchdogTimer;
  Timer? _heartbeatTimer; // ADDED: Client-side active heartbeat
  DateTime? _lastPongReceived;

  // GPS: Защита от параллельных запросов разрешений
  Future<Position?>? _pendingGpsRequest;

  /// Сервис уничтожен — контроллеры закрыты, добавлять в них нельзя.
  /// Без этого флага отложенный reconnect-таймер, сработавший после
  /// dispose(), бросал StateError («Cannot add new events after calling
  /// close») из _connectionStateController.add().
  bool _disposed = false;

  RealtimeService(
    this._storage,
    this._deviceService, {
    this.transport,
    TokenRefreshCoordinator? refreshCoordinator,
    bool Function()? isServerUnreachable,
    bool Function()? isBackgroundAllowed,
    Duration nudgePingTimeout = const Duration(seconds: 4),
    Future<void> Function()? onNudgeReconnectOverride,
  })  : _refreshCoordinator =
            refreshCoordinator ?? TokenRefreshCoordinator(_storage),
        _isServerUnreachable = isServerUnreachable,
        _isBackgroundAllowed = isBackgroundAllowed,
        _nudgePingTimeout = nudgePingTimeout,
        _onNudgeReconnectOverride = onNudgeReconnectOverride {
    transport?.diagnostics.addListener(_onReplayDiagnostics);
  }

  /// Пауза при уходе [BackgroundProcessGate] из режима `active` (offline / login / transitioning).
  void pauseForGate(BackgroundProcessMode mode) {
    if (_disposed) return;
    dev.log('RealtimeService: ⏸️ Paused by BackgroundProcessGate ($mode)', name: 'WS');
    if (_nudgePingCompleter?.isCompleted == false) {
      _nudgePingCompleter!.complete(false);
    }
    _nudgePingCompleter = null;
    if (mode == BackgroundProcessMode.login || mode == BackgroundProcessMode.transitioning) {
      // Подключение следующего пользователя не является восстановлением
      // соединения предыдущего. У новой базы свой запуск синхронизации.
      _hadSuccessfulConnection = false;
      _retryCount = 0;
    }
    disconnect();
  }

  /// Мягкий пинок WebSocket при подтверждённой живой HTTP-связи
  /// (паритет с iOS Pulse `nudgedReconnect(reason:)`).
  ///
  /// - Если сокет не подключён — сразу сбрасывает backoff и подключается.
  /// - Если сокет «якобы подключён» — шлёт ping и ждёт ответа до 4s;
  ///   при тишине принудительно рвёт зомби-сокет и переподключается.
  Future<void> nudgedReconnect({required String reason}) async {
    if (_disposed || _forceLoggedOut) return;
    if (_isBackgroundAllowed != null && !_isBackgroundAllowed()) {
      dev.log('RealtimeService: nudgedReconnect($reason) skipped — gate paused', name: 'WS');
      return;
    }
    if (_isServerUnreachable?.call() == true) return;

    if (!_isConnected || _channel == null) {
      dev.log('RealtimeService: 🔔 nudgedReconnect($reason) — socket disconnected, reconnecting now', name: 'WS');
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _retryCount = 0;
      if (_onNudgeReconnectOverride != null) {
        await _onNudgeReconnectOverride();
      } else {
        await connect();
      }
      return;
    }

    // Сокет формально открыт — проверяем реальную живость коротким ping (4s).
    if (_nudgePingCompleter != null && !_nudgePingCompleter!.isCompleted) {
      return;
    }
    final generation = _connectionGeneration;
    final completer = Completer<bool>();
    _nudgePingCompleter = completer;
    try {
      _channel?.sink.add(jsonEncode({'type': 'ping'}));
    } catch (_) {
      if (!completer.isCompleted) completer.complete(false);
    }

    final alive = await completer.future.timeout(
      _nudgePingTimeout,
      onTimeout: () => false,
    );
    if (identical(_nudgePingCompleter, completer)) {
      _nudgePingCompleter = null;
    }

    if (generation != _connectionGeneration || _isBackgroundAllowed?.call() == false) return;
    if (!alive && !_disposed && !_forceLoggedOut) {
      dev.log(
        'RealtimeService: 💀 nudgedReconnect($reason) — no pong in ${_nudgePingTimeout.inSeconds}s, recycling zombie socket',
        name: 'WS',
      );
      if (_onNudgeReconnectOverride != null) {
        await _onNudgeReconnectOverride();
      } else {
        await reconnectNow();
      }
    }
  }

  /// Сброс протухшего TCP-сокета при переключении сетевого интерфейса (WiFi ↔ Cellular).
  Future<void> handleNetworkInterfaceTransition(String transition) async {
    if (_disposed || _forceLoggedOut) return;
    if (_isBackgroundAllowed != null && !_isBackgroundAllowed()) return;
    dev.log(
      'RealtimeService: 📡 Interface transition ($transition) — resetting WS socket',
      name: 'WS',
    );
    if (_onNudgeReconnectOverride != null) {
      _retryCount = 0;
      await _onNudgeReconnectOverride();
    } else {
      await reconnectNow();
    }
  }

  /// Все исходящие события идут через это — чтобы проверка «не закрыт ли
  /// контроллер» была в одном месте, а не в девяти местах вызова.
  void _emit<T>(StreamController<T> controller, T value) {
    if (_disposed || controller.isClosed) return;
    controller.add(value);
  }

  void _emitConnectionState(bool connected) =>
      _emit(_connectionStateController, connected);

  /// Force-disconnect and reconnect immediately.
  /// Called from app lifecycle handler on resume from background/sleep.
  /// Resets retry count to avoid exponential backoff after device sleep.
  Future<void> reconnectNow() async {
    if (_disposed) return;
    final generation = ++_connectionGeneration;
    dev.log('RealtimeService: 🔄 reconnectNow() — forcing immediate reconnect', name: 'WS');
    
    _clearSession();
    // Clean disconnect (cancels timers, nulls out channel)
    _reconnectTimer?.cancel();
    _stableConnectionTimer?.cancel();
    _watchdogTimer?.cancel();
    _heartbeatTimer?.cancel();
    _subscription?.cancel();
    try { _channel?.sink.close(); } catch (_) {}
    _channel = null;
    _subscription = null;
    _isConnected = false;
    _isConnecting = false; // Reset to allow connect()
    _retryCount = 0; // Reset backoff — this is an intentional reconnect
    _emitConnectionState(false);

    // Refresh token before reconnecting — after sleep, JWT is likely expired
    await _refreshTokenIfNeeded();
    if (generation != _connectionGeneration) return;

    // Connect immediately
    await connect();
  }

  /// Одноразовый билет для WS-подключения (POST /auth/ws-ticket).
  ///
  /// SECURITY: билет вместо JWT в URL. Query-строка — худшее место для
  /// токена: она попадает в access-логи nginx и обратных прокси, в
  /// диагностику TLS-терминаторов и в метрики. Билет живёт 60 секунд,
  /// одноразовый (сервер удаляет его при проверке) и не даёт доступа к
  /// HTTP API, поэтому утечка такой строки почти ничего не стоит.
  ///
  /// Возвращает null, если билет получить не удалось (Redis недоступен,
  /// сети нет, сервер старой версии) — тогда [connect] падает обратно на
  /// `?token=`, который сервер всё ещё принимает. Без этого отката
  /// недоступность Redis means полная потеря realtime.
  Future<String?> _fetchWsTicket(int generation) async {
    try {
      final token = await _storage.getAccessToken();
      if (generation != _connectionGeneration || token == null || token.isEmpty) return null;

      final dio = Dio(BaseOptions(
        baseUrl: AppConstants.baseUrl,
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 10),
        // 401 обрабатываем сами — он означает «обнови токен», а не ошибку сети.
        validateStatus: (code) => code != null && code < 500,
      ));

      Future<Response<dynamic>> post(String bearer) => dio.post(
            AppConstants.wsTicket,
            options: Options(headers: {'Authorization': 'Bearer $bearer'}),
          );

      var response = await post(token);
      if (generation != _connectionGeneration) return null;

      if (response.statusCode == 401) {
        // Токен истёк — обновляем через единый координатор и пробуем ещё раз.
        await _refreshTokenIfNeeded(force: true, failedAccessToken: token);
        final fresh = await _storage.getAccessToken();
        if (generation != _connectionGeneration || fresh == null || fresh.isEmpty) return null;
        response = await post(fresh);
      }

      if (response.statusCode == 200 && response.data is Map) {
        final ticket = (response.data as Map)['ticket'] as String?;
        if (ticket != null && ticket.isNotEmpty) return ticket;
      }
      dev.log('RealtimeService: WS ticket unavailable (HTTP ${response.statusCode}), falling back to token', name: 'WS');
      return null;
    } catch (e) {
      dev.log('RealtimeService: WS ticket request failed, falling back to token: $e', name: 'WS');
      return null;
    }
  }

  /// Обновляет access-токен через единый [TokenRefreshCoordinator],
  /// исключая гонку ротации `refresh_token_jti` с параллельными HTTP 401.
  Future<void> _refreshTokenIfNeeded({
    bool force = false,
    String? failedAccessToken,
  }) async {
    try {
      final currentAccess = await _storage.getAccessToken();
      if (!force &&
          !TokenRefreshCoordinator.isAccessTokenExpiringSoon(currentAccess)) {
        return;
      }
      final res = await _refreshCoordinator.refreshToken(
        baseUrl: AppConstants.baseUrl,
        failedAccessToken: failedAccessToken ?? currentAccess,
      );
      if (res == TokenRefreshResult.success) {
        dev.log('RealtimeService: ✅ Token refreshed before WS connect', name: 'WS');
      }
    } catch (e) {
      dev.log('RealtimeService: ⚠️ Token refresh failed (will try connect with existing token): $e', name: 'WS');
    }
  }

  Future<void> connect() async {
    // Отложенный reconnect мог сработать уже после dispose — открывать
    // сокет и заводить таймеры в уничтоженном сервисе нельзя.
    if (_disposed) return;
    if (_isBackgroundAllowed != null && !_isBackgroundAllowed()) {
      dev.log('RealtimeService: connect() skipped — BackgroundProcessGate paused', name: 'WS');
      return;
    }
    if (_isConnecting || _channel != null) return;
    final generation = ++_connectionGeneration;
    _isConnecting = true;
    _forceLoggedOut = false; // Reset flag on new connection attempt

    try {
      final token = await _storage.getAccessToken();
      if (generation != _connectionGeneration) return;
      final deviceId = await _deviceService.getDeviceId();
      if (generation != _connectionGeneration) return;

      dev.log('RealtimeService: Found token: ${token != null && token.isNotEmpty ? "YES (length: ${token.length})" : "NO"}', name: 'WS');

      if (token == null || token.isEmpty) {
        dev.log('RealtimeService: Token is empty, aborting WS connect to avoid spamming server.', name: 'WS');
        _isConnecting = false;
        return;
      }

      // SECURITY: предпочитаем одноразовый билет. JWT в query-строке остаётся
      // только как откат (Redis недоступен / сервер старой версии).
      // Перечитываем токен после _fetchWsTicket(), т.к. внутри него мог пройти refresh!
      final ticket = await _fetchWsTicket(generation);
      if (generation != _connectionGeneration) return;
      final freshToken = await _storage.getAccessToken();
      if (generation != _connectionGeneration) return;
      if (freshToken == null || freshToken.isEmpty) {
        _isConnecting = false;
        return;
      }
      final credential = ticket != null
          ? 'ticket=${Uri.encodeQueryComponent(ticket)}'
          : 'token=${Uri.encodeQueryComponent(freshToken)}';
      final base = AppConstants.baseUrl;
      final socketId = AppPlatform.isWeb ? '$deviceId-$_tab' : deviceId;
      final String url = '${AppConstants.wsBaseUrl}/$socketId?$credential';
      dev.log(
        'RealtimeService: WS auth via ${ticket != null ? "one-time ticket" : "token fallback"}',
        name: 'WS',
      );

      // NOTE: wss:// is used for all environments.
      // SECURITY: сертификат проверяется в release-сборках. Обход
      // (для self-signed/корпоративных прокси) доступен только в debug —
      // см. utils/secure_http.dart. Раньше любой сертификат принимался
      // всегда, что позволяло MITM читать WS-трафик и сам JWT из URL.

      // SECURITY: не логируем URL — он содержит access token в query-параметре
      dev.log('RealtimeService: Connecting to WS for device $deviceId', name: 'WS');

      _channel = connectWebSocket(
        Uri.parse(url),
        connectionTimeout: const Duration(seconds: 15),
      );

      // OFFLINE: connect() ленивый — канал создаётся сразу, а рукопожатие
      // идёт в фоне. Раньше «подключено» объявлялось до него, и без сети
      // каждая попытка переподключения на мгновение сообщала, что сервер
      // доступен: ServerReachability переключался в online, а приложение
      // запускало догоняющую синхронизацию в пустоту. Ошибка рукопожатия
      // уходит в catch ниже → _handleDisconnect → backoff.
      await _channel!.ready;
      if (generation != _connectionGeneration) return;

      _subscription = _channel?.stream.listen(
        (data) {
          if (generation == _connectionGeneration) _handleMessage(data);
        },
        onError: (error) {
          if (generation != _connectionGeneration) return;
          dev.log('RealtimeService: WebSocket error: $error', name: 'WS');
          _handleDisconnect();
        },
        onDone: () {
          if (generation != _connectionGeneration) return;
          dev.log('RealtimeService: WebSocket closed', name: 'WS');
          _handleDisconnect();
        },
      );

      _isConnecting = false;

      // MODIFIED: Start server-ping watchdog and client-side heartbeat.
      _startWatchdog();
      _startHeartbeat();

      // Emit reconnect event if this is a RE-connection (not first connect),
      // включая принудительный reconnectNow() после возврата из офлайна/сна.
      final wasConnectedBefore = _retryCount > 0 || _hadSuccessfulConnection;
      _hadSuccessfulConnection = true;

      // MODIFIED: Do NOT reset _retryCount = 0 instantly.
      // Schedule a deferred reset after 5 seconds of stable connection.
      _isConnected = true;
      final channel = _channel!;
      transport?.open(base, (frame) => channel.sink.add(jsonEncode(frame)));
      _emitConnectionState(true);

      // КРИТИЧНО: Отправляем device info СРАЗУ при подключении.
      // Не ждём первого ping от сервера — иначе при resume сессии
      // (без вызова login()) device info никогда не попадёт на сервер.
      _sendPongWithLocation();

      // ADDED: ANTI-DDOS — deferred backoff reset.
      // Only reset retry counter after 5s of proven stability.
      // If the server flaps, _retryCount stays elevated → 2s → 4s → 8s instead of 1s → 1s → DDoS.
      _stableConnectionTimer?.cancel();
      _stableConnectionTimer = Timer(const Duration(seconds: 5), () {
        if (_isConnected) {
          dev.log('RealtimeService: ✅ ANTI-DDOS: Connection stable for 5s, resetting retry count (was $_retryCount)', name: 'WS');
          _retryCount = 0;
        }
      });

      if (wasConnectedBefore) {
        dev.log('RealtimeService: Reconnected — firing onReconnect', name: 'WS');
        _emit(_reconnectController, null);
      }
      // device info + GPS уже отправлены выше. Второй вызов здесь был
      // дублем: на каждое подключение уходило два pong и два запроса GPS.
    } catch (e) {
      if (generation != _connectionGeneration) return;
      dev.log('RealtimeService: Failed to connect: $e', name: 'WS');
      _isConnecting = false;
      _handleDisconnect();
    }
  }

  /// Подтверждает доставку сообщения (вызывается из DataSyncService после
  /// постановки в очередь обработки). Отправляется батчем `{"type": "ack", "msg_ids": [...]}` каждые 100 мс.
  void ackMessage(String? msgId) => _enqueueAck(msgId);

  void _enqueueAck(String? msgId) {
    if (msgId == null || msgId.isEmpty || _disposed) return;
    _pendingAckIds.add(msgId);
    _ackFlushTimer ??= Timer(const Duration(milliseconds: 100), _flushAcks);
  }

  void _flushAcks() {
    _ackFlushTimer?.cancel();
    _ackFlushTimer = null;
    if (_pendingAckIds.isEmpty || _channel == null || !_isConnected) {
      _pendingAckIds.clear();
      return;
    }
    final batch = _pendingAckIds.toList(growable: false);
    _pendingAckIds.clear();
    try {
      _channel?.sink.add(jsonEncode({'type': 'ack', 'msg_ids': batch}));
      _ackedMessagesCount += batch.length;
      _ackBatchesCount++;
      _emit(_diagnosticsController, null);
    } catch (e) {
      dev.log('RealtimeService: ACK send failed: $e', name: 'WS');
    }
  }

  /// Сообщает серверу о переключении активной организации суперадмином
  /// без разрыва WebSocket-соединения.
  void sendSwitchOrganization(int? organizationId) {
    if (_channel == null || !_isConnected || _disposed) return;
    try {
      _channel?.sink.add(jsonEncode({
        'type': 'switch_organization',
        'organization_id': organizationId,
      }));
    } catch (e) {
      dev.log('RealtimeService: switch_organization send failed: $e', name: 'WS');
    }
  }

  void _handleMessage(dynamic data) {
    try {
      final decoded = jsonDecode(data as String);
      
      if (decoded is Map<String, dynamic>) {
        if (transport?.handle(decoded) == true) return;
        if (decoded['type'] == 'organization_switched') {
          transport?.switchOrganization();
          return;
        }

        final msgType = decoded['type'];
        if (msgType != 'ping' && msgType != 'pong') {
          _incomingEventsCount++;
          _lastEventAt = DateTime.now();
          _emit(_diagnosticsController, null);
        }

        final msgId = decoded['msg_id'] as String?;

        // КРИТИЧНО: Обработка принудительного выхода (деактивация/блокировка)
        if (decoded['type'] == 'force_logout') {
          _enqueueAck(msgId);
          final reason = (decoded['data'] as Map<String, dynamic>?)?['reason'] ?? 'unknown';
          dev.log('RealtimeService: ⛔ FORCE_LOGOUT received: reason=$reason', name: 'WS');
          _forceLoggedOut = true;
          _emit(_forceLogoutController, reason);
          disconnect(); // Чистое закрытие без reconnect
          return;
        }

        // Respond to server pings immediately with JSON pong + GPS coordinates
        if (decoded['type'] == 'ping') {
          dev.log('RealtimeService: Server ping received, sending pong with GPS', name: 'WS');
          _sendPongWithLocation();
          // ADDED: Update watchdog timestamp — server is alive
          _lastPongReceived = DateTime.now();
          if (_nudgePingCompleter != null && !_nudgePingCompleter!.isCompleted) {
            _nudgePingCompleter!.complete(true);
          }
          return;
        }
        // ADDED: Handle server JSON pong (response to native pings, if any)
        if (decoded['type'] == 'pong') {
          _lastPongReceived = DateTime.now();
          if (_nudgePingCompleter != null && !_nudgePingCompleter!.isCompleted) {
            _nudgePingCompleter!.complete(true);
          }
          return;
        }
        // ADDED: Handle permission_update from admin
        if (decoded['type'] == 'permission_update') {
          _enqueueAck(msgId);
          dev.log('RealtimeService: 🔐 permission_update received', name: 'WS');
          final payload = decoded['payload'] as Map<String, dynamic>? ?? decoded['data'] as Map<String, dynamic>? ?? {};
          _emit(_permissionUpdateController, payload);
          return;
        }
        // Синхронизация статуса прочтения чата между устройствами одного пользователя
        if (decoded['type'] == 'chat_read' ||
            decoded['type'] == 'incident_chat_read') {
          _enqueueAck(msgId);
          final payload = decoded['data'] as Map<String, dynamic>? ?? decoded;
          _emit(_chatReadController, payload);
          return;
        }
        // Live GPS-координаты сотрудников организации
        if (decoded['type'] == 'user_location') {
          final payload = decoded['data'] as Map<String, dynamic>? ?? decoded;
          final eventOrg = decoded['organization_id'] ?? payload['organization_id'];
          if (!TenantService.belongsToCurrentOrg(eventOrg)) {
            _enqueueAck(msgId);
            return;
          }
          _emit(_userLocationController, payload);
          if (!_messageController.hasListener) {
            _enqueueAck(msgId);
          }
          _emit(_messageController, decoded);
          return;
        }
        // Ephemeral live-телеметрия котельной (без ACK и без засорения serial sync queue)
        if (decoded['type'] == 'boiler_telemetry') {
          final payload = decoded['data'] as Map<String, dynamic>? ?? decoded;
          final eventOrg = decoded['organization_id'] ?? payload['organization_id'];
          if (!TenantService.belongsToCurrentOrg(eventOrg)) {
            return;
          }
          _emit(_boilerTelemetryController, payload);
          return;
        }
        // Гарантированные события тревог / восстановления телеметрии
        if (decoded['type'] == 'boiler_telemetry_alert') {
          _enqueueAck(msgId);
          final payload = decoded['data'] as Map<String, dynamic>? ?? decoded;
          final eventOrg = decoded['organization_id'] ?? payload['organization_id'];
          if (!TenantService.belongsToCurrentOrg(eventOrg)) {
            return;
          }
          _emit(_boilerTelemetryAlertController, payload);
          return;
        }
        // MULTI-TENANCY: отбрасываем события чужой организации.
        //
        // Сервер рассылает только своим, но клиент обязан проверять сам:
        // WebSocket мог остаться от прежней сессии (вышли и вошли под
        // другой компанией на том же устройстве), а сообщение прийти уже
        // после переключения. Данные попали бы в кэш нового тенанта.
        final payload = decoded['data'] as Map<String, dynamic>?;
        final entityType = (payload?['entity_type'] as String?)?.toLowerCase();
        // Суперадминские сущности (organization, backup) не привязаны к текущему тенанту.
        final isSuperadminGlobal = entityType == 'organization' || entityType == 'backup';
        if (!isSuperadminGlobal) {
          final eventOrg = decoded['organization_id'] ??
              payload?['organization_id'] ??
              (payload?['entity_data'] as Map<String, dynamic>?)?['organization_id'];
          if (!TenantService.belongsToCurrentOrg(eventOrg)) {
            _enqueueAck(msgId);
            return;
          }
        }

        // Durable events must reach DataSyncService before they can be acknowledged.
        if (!_messageController.hasListener && msgId != null) {
          if (_early.length < 256) _early.add(decoded);
          return;
        }
        _emit(_messageController, decoded);
      }
    } catch (e) {
      dev.log('RealtimeService: Failed to decode message: $e', name: 'WS');
    }
  }

  void _handleDisconnect() {
    if (_disposed) return;
    _connectionGeneration++;
    _clearSession();
    try { _channel?.sink.close(); } catch (_) {}

    // ADDED: Cancel the deferred backoff reset — connection failed before proving stability
    _stableConnectionTimer?.cancel();
    _stableConnectionTimer = null;

    // MODIFIED: Cancel watchdog and heartbeat
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;

    _subscription?.cancel();
    _subscription = null;
    _channel = null;
    _isConnected = false;
    _emitConnectionState(false);

    // КРИТИЧНО: Если сервер прислал force_logout — НЕ переподключаемся
    if (_forceLoggedOut) {
      dev.log('RealtimeService: ⛔ Force-logged out, NOT reconnecting', name: 'WS');
      return;
    }

    // RESILIENT ONLINE-FIRST: если ConnectivityService уже подтвердил офлайн
    // или BackgroundProcessGate заморожен, не спамим сокет-попытками —
    // нас разбудит reconnectNow()/nudgedReconnect() при переходе в active.
    if (_isServerUnreachable?.call() == true ||
        (_isBackgroundAllowed != null && !_isBackgroundAllowed())) {
      dev.log(
        'RealtimeService: ⏸️ Server unreachable or gate paused — pausing WS reconnect loop',
        name: 'WS',
      );
      return;
    }

    // MODIFIED: Removed `if (_retryCount < 10)` — client now retries indefinitely.
    // MODIFIED: Max delay raised from 30s to 60s.
    // ADDED: Positive jitter (0.0–1.0s) to prevent synchronized thundering herds.
    final int baseDelay = (1 << math.min(_retryCount, 6)).clamp(1, 60);
    final double jitter = math.Random().nextDouble(); // 0.0 to 1.0 seconds
    final delay = Duration(milliseconds: (baseDelay * 1000) + (jitter * 1000).toInt());
    
    dev.log(
      'RealtimeService: Reconnecting in ${delay.inMilliseconds}ms '
      '(base: ${baseDelay}s + jitter: ${jitter.toStringAsFixed(2)}s, retry $_retryCount)',
      name: 'WS',
    );

    _reconnectTimer?.cancel();
    final generation = _connectionGeneration;
    _reconnectTimer = Timer(delay, () async {
      _retryCount++;
      // Частая причина разрыва — истёкший JWT: сервер закрывает соединение
      // с 1008, и подключение тем же токеном обрывается снова, бесконечно.
      // Обновляем токен перед повторной попыткой. Для первой попытки это не
      // нужно — там токен только что использовался успешно.
      if (_retryCount > 1) {
        await _refreshTokenIfNeeded();
      }
      if (generation != _connectionGeneration) return;
      await connect();
    });
  }

  void disconnect() {
    _connectionGeneration++;
    _clearSession();
    _isConnecting = false;
    // ADDED: Cancel deferred backoff reset on explicit disconnect
    _stableConnectionTimer?.cancel();
    _stableConnectionTimer = null;

    // MODIFIED: Cancel watchdog and heartbeat
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;

    _reconnectTimer?.cancel();
    _subscription?.cancel();
    _channel?.sink.close();
    _channel = null;
    _subscription = null;
    _isConnected = false;
    _emitConnectionState(false);
    dev.log('RealtimeService: Manually disconnected', name: 'WS');
  }

  // MODIFIED: Faster watchdog. Checks every 15s whether the server
  // has sent a {"type": "ping"} within the last 45 seconds.
  void _startWatchdog() {
    _watchdogTimer?.cancel();
    _lastPongReceived = DateTime.now(); // Initialize baseline

    _watchdogTimer = Timer.periodic(const Duration(seconds: 15), (timer) {
      if (!_isConnected || _channel == null) {
        timer.cancel();
        return;
      }

      final lastPong = _lastPongReceived;
      if (lastPong != null) {
        final elapsed = DateTime.now().difference(lastPong).inSeconds;
        // 120 seconds timeout (increased to handle macOS debug pauses)
        if (elapsed > 120) {
          dev.log(
            'RealtimeService: ⚠️ Server-ping watchdog: no server activity for ${elapsed}s (timeout: 120s), reconnecting',
            name: 'WS',
          );
          _handleDisconnect();
        }
      }
    });
    dev.log('RealtimeService: Server-ping watchdog started (check: 15s, timeout: 120s)', name: 'WS');
  }

  // ADDED: Send pong with GPS coordinates and device info
  void _sendPongWithLocation() {
    _sendPongAsync();
  }

  /// Async implementation — async/await вместо .then()/.catchError()
  /// чтобы ошибки не проглатывались молча.
  Future<void> _sendPongAsync() async {
    final Map<String, dynamic> pongData = {'type': 'pong'};

    // 1. Device info — ВСЕГДА пытаемся получить
    try {
      final deviceInfo = await _deviceService.getDeviceInfo();
      pongData['device_type'] = deviceInfo.deviceType;
      pongData['device_os'] = deviceInfo.deviceOs;
      pongData['device_model'] = deviceInfo.deviceModel;
      pongData['device_model_id'] = deviceInfo.deviceModelId;
    } catch (e) {
      logDebug('⚠️ [Pong] getDeviceInfo FAILED: $e');
      // Отправляем pong без device info — но хотя бы не теряем pong
    }

    // 2. GPS — отдельно, не ломает device info при ошибке
    try {
      final position = await _safeGetLastPosition();
      if (position != null) {
        pongData['latitude'] = position.latitude;
        pongData['longitude'] = position.longitude;
      }
    } catch (e) {
      logDebug('⚠️ [Pong] GPS FAILED (non-critical): $e');
    }

    // 3. Отправляем
    try {
      _channel?.sink.add(jsonEncode(pongData));
    } catch (e) {
      logDebug('⚠️ [Pong] WebSocket send FAILED: $e');
    }
  }

  /// Безопасно получает позицию GPS.
  /// Защита от параллельных вызовов — второй вызов ждёт первого.
  Future<Position?> _safeGetLastPosition() async {
    // Если уже идёт запрос GPS — ждём его результат
    if (_pendingGpsRequest != null) {
      return _pendingGpsRequest!;
    }
    _pendingGpsRequest = _doGetPosition();
    try {
      return await _pendingGpsRequest!;
    } finally {
      _pendingGpsRequest = null;
    }
  }

  /// Внутренняя реализация получения GPS-координат.
  Future<Position?> _doGetPosition() async {
    try {
      // На Web / Windows / Linux / macOS Desktop фоновый GPS в pong не запрашиваем
      if (AppPlatform.isWeb ||
          AppPlatform.isWindows ||
          AppPlatform.isLinux ||
          AppPlatform.isMacOS) {
        return null;
      }

      // Проверяем разрешения (без requestPermission — не блокируем pong)
      final permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        // Не запрашиваем разрешение в pong — это должно происходить
        // на экране карты, где пользователь видит контекст.
        return null;
      }

      // Сначала кэш — мгновенно
      final cached = await Geolocator.getLastKnownPosition();
      if (cached != null) return cached;

      // Кэша нет — запрашиваем актуальную позицию с таймаутом
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 5),
        ),
      );
    } catch (e) {
      logDebug('⚠️ [GPS] _doGetPosition error: $e');
      return null;
    }
  }

  /// Last Gasp: публичный метод для отправки финального pong с GPS и device info.
  /// Вызывается при logout и при закрытии приложения (AppLifecycleState.detached).
  /// Fire-and-forget — не ждёт ответа.
  void sendLastPong() {
    if (_channel == null || !_isConnected) {
      dev.log('⚠️ [LastGasp] WebSocket не подключён — финальный pong не отправлен', name: 'WS');
      return;
    }
    dev.log('🚨 [LastGasp] Отправляем финальный pong с GPS...', name: 'WS');
    _sendPongWithLocation();
  }

  // ADDED: Active Client Heartbeat. Proactively sends a ping every 20s.
  // This helps keep the TCP connection alive and ensures we get a 'pong' back 
  // to update the watchdog even if the server is quiet.
  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 15), (timer) {
      if (!_isConnected || _channel == null) {
        timer.cancel();
        return;
      }

      try {
        dev.log('RealtimeService: Sending active client ping', name: 'WS');
        _channel?.sink.add(jsonEncode({'type': 'ping'}));
      } catch (e) {
        dev.log('RealtimeService: Heartbeat failed to send: $e', name: 'WS');
        _handleDisconnect();
      }
    });
  }

  void dispose() {
    // Флаг ДО disconnect(): сам disconnect эмитит connectionState, а
    // контроллеры мы сейчас закроем.
    _disposed = true;
    transport?.diagnostics.removeListener(_onReplayDiagnostics);
    _ackFlushTimer?.cancel();
    _pendingAckIds.clear();
    disconnect();
    _messageController.close();
    _reconnectController.close();
    _forceLogoutController.close();
    _permissionUpdateController.close();
    _chatReadController.close();
    _userLocationController.close();
    _boilerTelemetryController.close();
    _boilerTelemetryAlertController.close();
    _connectionStateController.close();
    _diagnosticsController.close();
  }
}
