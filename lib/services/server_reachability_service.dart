import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../utils/app_logger.dart';
import '../utils/constants.dart';
import 'realtime_service.dart';

/// Реальное состояние связи приложения с сервером (Resilient Online-First).
enum ConnectionStatus {
  /// Стабильная связь с сервером подтверждена.
  online,

  /// Нестабильная связь / идут повторные попытки или проверка `/health/ping`.
  reconnecting,

  /// Связи с сервером нет (нет сети или `/health/ping` не отвечает).
  offline,
}

/// Доступность СЕРВЕРА (а не только сетевого интерфейса).
///
/// Сохраняем enum для обратной совместимости с существующими провайдерами,
/// добавив промежуточное состояние [reconnecting].
enum ServerReachability { unknown, reachable, reconnecting, unreachable }

final serverReachabilityProvider =
    NotifierProvider<ServerReachabilityNotifier, ServerReachability>(
  ServerReachabilityNotifier.new,
);

/// Провайдер трёхуровневого состояния связи: `online | reconnecting | offline`.
final connectionStatusProvider = Provider<ConnectionStatus>((ref) {
  final reachability = ref.watch(serverReachabilityProvider);
  switch (reachability) {
    case ServerReachability.unreachable:
      return ConnectionStatus.offline;
    case ServerReachability.unknown:
    case ServerReachability.reconnecting:
      return ConnectionStatus.reconnecting;
    case ServerReachability.reachable:
      return ConnectionStatus.online;
  }
});

/// Алиас для единого названия сервиса мониторинга связи из ТЗ.
typedef ConnectivityService = ServerReachabilityNotifier;

class ServerReachabilityNotifier extends Notifier<ServerReachability> {
  static const _probeIntervalFast = Duration(seconds: 6);
  static const _probeTimeout = Duration(seconds: 6);
  static const defaultFailureDebounce = Duration(seconds: 2);

  /// Анти-флап (паритет с iOS Pulse `ServerReachabilityService` и `TeploserviceMap/ServerHealthMonitor`):
  /// - повторные успешные HTTP-ответы в пределах 5s не спамят UI/таймеры, но всегда обновляют `_lastSuccessAt`;
  /// - если живой HTTP-ответ был < 15s назад (`recentSuccessWindow`), одиночный ретрай или 1-й сбой
  ///   `/health/ping` НЕ мигают жёлтым баннером «Плохая связь», а тихо перепроверяются через 2s;
  /// - при живом сетевом интерфейсе `reportFailure()` сначала тихо проверяет `/health/ping` (6s, со сбросом
  ///   протухшего keep-alive сокета), и только 2 подтверждённых провала подряд переводят в `unreachable`;
  /// - при пропаже сетевого интерфейса (`hasNetwork == false`) drop мгновенный.
  static const successDebounceWindow = Duration(seconds: 5);
  static const recentTrafficGraceWindow = Duration(seconds: 15);
  static const recentSuccessWindow = Duration(seconds: 15);
  static const failureThreshold = 2;

  final Future<bool> Function()? _pingOverride;
  final DateTime Function() _clock;
  final Duration _failureDebounce;
  final int _failureThreshold;

  ServerReachabilityNotifier([
    this._pingOverride,
    DateTime Function()? clock,
    Duration failureDebounce = defaultFailureDebounce,
    int failureThreshold = ServerReachabilityNotifier.failureThreshold,
  ])  : _clock = clock ?? DateTime.now,
        _failureDebounce = failureDebounce,
        _failureThreshold = failureThreshold < 1 ? 1 : failureThreshold;

  Timer? _probeTimer;
  Timer? _debounceTimer;
  Future<bool>? _inFlightProbe;
  Dio? _probeDio;
  StreamSubscription<bool>? _wsSub;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  DateTime? _lastProbeAt;
  DateTime? _lastSuccessAt;
  int _consecutiveFailures = 0;
  bool _hasNetworkInterface = true;
  ConnectivityResult? _lastPrimaryInterface;
  bool _disposed = false;

  StreamController<void> _httpProbeSucceededController =
      StreamController<void>.broadcast();
  StreamController<String> _interfaceTransitionController =
      StreamController<String>.broadcast();

  /// Событие успешного HTTP-зонда `/health/ping` — будит WebSocket (`nudgedReconnect`).
  Stream<void> get onHttpProbeSucceeded => _httpProbeSucceededController.stream;

  /// Событие смены активного сетевого интерфейса (напр. `wifi->mobile`) —
  /// сигнал для сброса «зомби» TCP-сокета WebSocket.
  Stream<String> get onInterfaceTransition => _interfaceTransitionController.stream;

  bool get hasNetworkInterface => _hasNetworkInterface;

  @override
  ServerReachability build() {
    _disposed = false;
    if (_httpProbeSucceededController.isClosed) {
      _httpProbeSucceededController = StreamController<void>.broadcast();
    }
    if (_interfaceTransitionController.isClosed) {
      _interfaceTransitionController = StreamController<String>.broadcast();
    }
    final httpCtrl = _httpProbeSucceededController;
    final ifaceCtrl = _interfaceTransitionController;
    ref.onDispose(() {
      _disposed = true;
      _probeTimer?.cancel();
      _debounceTimer?.cancel();
      _wsSub?.cancel();
      _connSub?.cancel();
      _probeDio?.close(force: true);
      _probeDio = null;
      if (!httpCtrl.isClosed) httpCtrl.close();
      if (!ifaceCtrl.isClosed) ifaceCtrl.close();
    });

    // WebSocket поднялся — надёжное подтверждение связи.
    if (_pingOverride == null) {
      try {
        final realtime = ref.read(realtimeServiceProvider);
        _wsSub = realtime.connectionState.listen((connected) {
          if (connected) recordSuccessFast();
        });
      } catch (_) {
        // Игнорируем в тестах с частичным Fake-моком RealtimeService.
      }

      // Смена сетевого интерфейса (Wi-Fi/LTE/none) + мгновенная проверка при старте.
      final connectivity = Connectivity();
      Future<void>(() async {
        try {
          final initial = await connectivity.checkConnectivity();
          if (_disposed) return;
          _lastPrimaryInterface = _primaryInterface(initial);
          final hasNetwork = initial.any((r) => r != ConnectivityResult.none);
          _hasNetworkInterface = hasNetwork;
          if (!hasNetwork) {
            _debounceTimer?.cancel();
            _consecutiveFailures = _failureThreshold;
            _set(ServerReachability.unreachable);
            _ensureProbeTimer();
          }
        } catch (_) {
          // Игнорируем в средах без platform channel (widget-тесты).
        }
      });

      _connSub = connectivity.onConnectivityChanged.listen(handleConnectivityChanged);
    }

    return ServerReachability.unknown;
  }

  static ConnectivityResult _primaryInterface(List<ConnectivityResult> results) {
    if (results.contains(ConnectivityResult.ethernet)) return ConnectivityResult.ethernet;
    if (results.contains(ConnectivityResult.wifi)) return ConnectivityResult.wifi;
    if (results.contains(ConnectivityResult.mobile)) return ConnectivityResult.mobile;
    if (results.contains(ConnectivityResult.vpn)) return ConnectivityResult.vpn;
    for (final r in results) {
      if (r != ConnectivityResult.none) return r;
    }
    return ConnectivityResult.none;
  }

  /// Обрабатывает смену сетевого интерфейса (Wi-Fi ↔ Cellular ↔ none).
  /// Вынесено в публичный метод для детерминированного тестирования.
  void handleConnectivityChanged(List<ConnectivityResult> results) {
    if (_disposed) return;
    final hasNetwork = results.any((r) => r != ConnectivityResult.none);
    final nextInterface = _primaryInterface(results);
    final prevInterface = _lastPrimaryInterface;
    final hadNetwork = _hasNetworkInterface;

    _hasNetworkInterface = hasNetwork;
    _lastPrimaryInterface = nextInterface;

    if (!hasNetwork) {
      // Мгновенный drop в unreachable без задержек и порогов.
      _debounceTimer?.cancel();
      _debounceTimer = null;
      _consecutiveFailures = _failureThreshold;
      _set(ServerReachability.unreachable);
      _ensureProbeTimer();
      return;
    }

    // Детект смены WiFi ↔ Cellular (или Ethernet) при живой сети.
    final switchedInterface = hadNetwork &&
        prevInterface != null &&
        prevInterface != ConnectivityResult.none &&
        nextInterface != ConnectivityResult.none &&
        prevInterface != nextInterface;
    if (switchedInterface) {
      final transition = '${prevInterface.name}->${nextInterface.name}';
      logDebug('📡 [Reachability] Network interface transition: $transition');
      if (!_interfaceTransitionController.isClosed) {
        _interfaceTransitionController.add(transition);
      }
      _scheduleDebouncedProbe();
      return;
    }

    if (state == ServerReachability.unreachable) {
      _set(ServerReachability.reconnecting);
      _scheduleDebouncedProbe();
    }
  }

  bool get isReachable => state != ServerReachability.unreachable;

  ConnectionStatus get connectionStatus {
    switch (state) {
      case ServerReachability.unreachable:
        return ConnectionStatus.offline;
      case ServerReachability.unknown:
      case ServerReachability.reconnecting:
        return ConnectionStatus.reconnecting;
      case ServerReachability.reachable:
        return ConnectionStatus.online;
    }
  }

  /// Быстрая фиксация успешного HTTP-ответа с 5s debounce (не грузит UI на каждом запросе),
  /// но ВСЕГДА обновляет `_lastSuccessAt`, чтобы `recentSuccessWindow` был точным.
  void recordSuccessFast() {
    if (_disposed) return;
    if (!_hasNetworkInterface) return;
    final now = _clock();
    final prevSuccess = _lastSuccessAt;
    _lastSuccessAt = now;
    _consecutiveFailures = 0;
    if (state == ServerReachability.reachable &&
        prevSuccess != null &&
        now.difference(prevSuccess) < successDebounceWindow) {
      return;
    }
    _probeTimer?.cancel();
    _probeTimer = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _set(ServerReachability.reachable);
  }

  /// Сервер ответил (любым статусом < 500).
  void reportSuccess() => recordSuccessFast();

  /// Идёт повторный запрос при нестабильной связи (не переводим сразу в offline).
  /// Если другой параллельный запрос только что (< 4s) успешно прошёл — игнорируем,
  /// чтобы единичный медленный/сброшенный запрос не мигал жёлтым баннером.
  void reportReconnecting() {
    if (_disposed || !_hasNetworkInterface) return;
    if (_lastSuccessAt != null &&
        _clock().difference(_lastSuccessAt!) < recentTrafficGraceWindow) {
      return;
    }
    if (state != ServerReachability.unreachable) {
      _set(ServerReachability.reconnecting);
    }
  }

  /// Запрос не дошёл до сервера после ретраев — тихо запускаем `/health/ping`.
  /// КРИТИЧНО: при живом сетевом интерфейсе НЕ мигаем баннером `reconnecting`
  /// ДО ответа `/health/ping` (один упавший тяжёлый эндпоинт ≠ пропажа связи).
  void reportFailure() {
    if (_disposed) return;
    if (!_hasNetworkInterface) {
      _debounceTimer?.cancel();
      _debounceTimer = null;
      _consecutiveFailures = _failureThreshold;
      _set(ServerReachability.unreachable);
      _ensureProbeTimer();
      return;
    }
    _scheduleDebouncedProbe();
  }

  /// Проверка при возврате приложения из фона (`AppLifecycleState.resumed`).
  Future<bool> probeOnAppResume() {
    if (state == ServerReachability.unreachable) {
      _set(ServerReachability.reconnecting);
    }
    return probeNow(force: true);
  }

  void _scheduleDebouncedProbe() {
    final now = _clock();
    if (_lastProbeAt != null &&
        now.difference(_lastProbeAt!) < _failureDebounce) {
      _debounceTimer ??= Timer(_failureDebounce, () {
        _debounceTimer = null;
        if (!_disposed) probeNow();
      });
      return;
    }
    probeNow();
  }

  /// Немедленная проверка `/api/v1/health/ping`. Параллельные вызовы разделяют один Future.
  Future<bool> probeNow({bool force = false}) {
    if (!force && _inFlightProbe != null) return _inFlightProbe!;
    return _inFlightProbe ??= _probe().whenComplete(() => _inFlightProbe = null);
  }

  /// At startup there is no confirmed connection to protect from flapping.
  /// Bound even a hung browser fetch, then keep checking in the background.
  Future<bool> probeStartupFast({Duration timeout = const Duration(seconds: 2)}) {
    if (state == ServerReachability.reachable) return Future.value(true);
    if (!_hasNetworkInterface) return Future.value(false);
    final running = _inFlightProbe;
    if (running != null) {
      return running.timeout(timeout, onTimeout: () {
        if (_disposed || state == ServerReachability.reachable) return !_disposed;
        _resetProbeDio();
        _set(ServerReachability.unreachable);
        _ensureProbeTimer();
        return false;
      });
    }
    return _inFlightProbe ??= _probe(startupTimeout: timeout)
        .whenComplete(() => _inFlightProbe = null);
  }

  Future<bool> _probe({Duration? startupTimeout}) async {
    _lastProbeAt = _clock();
    final previousSuccess = _lastSuccessAt;
    final ping = _pingOverride != null ? _pingOverride() : _ping();
    final ok = startupTimeout == null ? await ping : await ping.timeout(startupTimeout, onTimeout: () {
      _resetProbeDio();
      return false;
    });
    if (_disposed || !_hasNetworkInterface) return false;
    if (!ok && previousSuccess != _lastSuccessAt) return true;
    if (!ok && startupTimeout != null) {
      _consecutiveFailures = _failureThreshold;
      _set(ServerReachability.unreachable);
      _ensureProbeTimer();
      return false;
    }
    if (ok) {
      _consecutiveFailures = 0;
      _lastSuccessAt = _clock();
      _probeTimer?.cancel();
      _probeTimer = null;
      _debounceTimer?.cancel();
      _debounceTimer = null;
      _set(ServerReachability.reachable);
      if (!_httpProbeSucceededController.isClosed) {
        _httpProbeSucceededController.add(null);
      }
    } else {
      _consecutiveFailures++;
      final hasRecentSuccess = _lastSuccessAt != null &&
          _clock().difference(_lastSuccessAt!) < recentSuccessWindow;
      if (_hasNetworkInterface && _consecutiveFailures < _failureThreshold) {
        // Двухшаговое подтверждение при живом сетевом интерфейсе (паритет с iOS Pulse):
        // - если живой трафик был < 15s назад — остаёмся в `reachable` (не мигаем
        //   жёлтым баннером из-за единичного обрыва/VPN-переключения) и тихо
        //   перепроверяем через `_failureDebounce` (2s);
        // - если трафика давно не было — показываем `reconnecting` и подтверждаем через 2s.
        if (!hasRecentSuccess && state != ServerReachability.unreachable) {
          _set(ServerReachability.reconnecting);
        }
        _debounceTimer?.cancel();
        _debounceTimer = Timer(_failureDebounce, () {
          _debounceTimer = null;
          if (!_disposed) probeNow(force: true);
        });
      } else {
        _set(ServerReachability.unreachable);
        _ensureProbeTimer();
      }
    }
    return ok;
  }

  void _ensureProbeTimer() {
    _probeTimer ??= Timer.periodic(_probeIntervalFast, (_) => probeNow());
  }

  void _set(ServerReachability value) {
    if (_disposed || state == value) return;
    logDebug('🌐 [Reachability] $state → $value');
    state = value;
  }

  Dio _ensureProbeDio() {
    return _probeDio ??= Dio(BaseOptions(
      connectTimeout: _probeTimeout,
      receiveTimeout: _probeTimeout,
      sendTimeout: _probeTimeout,
      validateStatus: (_) => true,
    ));
  }

  void _resetProbeDio() {
    _probeDio?.close(force: true);
    _probeDio = null;
  }

  Future<bool> _pingOnce(Dio dio, String baseUrl) async {
    final pingResp = await dio.get('$baseUrl/health/ping');
    final pingStatus = pingResp.statusCode ?? 599;
    // Public Wi-Fi may return a sign-in page with HTTP 200.
    if (pingStatus == 200) return pingResp.data is Map && pingResp.data['ok'] == true;
    if (pingStatus != 404) return false;

    // Fallback для старого бэкенда без /api/v1/health/ping
    final root = baseUrl.split('/api/v1').first;
    final healthResp = await dio.get('$root/health');
    final status = healthResp.statusCode ?? 599;
    return status == 200 && healthResp.data is Map && healthResp.data['status'] == 'ok';
  }

  /// Лёгкий `GET /api/v1/health/ping` (таймаут 6 сек).
  /// При обрыве старого keep-alive сокета (смена IP VPN, выход из сна) сбрасывает
  /// `_probeDio` и один раз повторяет на свежем TCP-соединении, чтобы не выдавать
  /// ложный «Плохая связь».
  Future<bool> _ping() async {
    final baseUrl = AppConstants.baseUrl.replaceAll(RegExp(r'/+$'), '');
    try {
      return await _pingOnce(_ensureProbeDio(), baseUrl);
    } on DioException catch (e) {
      // Если оборвался переиспользованный keep-alive сокет (не таймаут), пробуем
      // один раз на чистом соединении.
      final isStaleSocket = e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.unknown;
      if (isStaleSocket) {
        _resetProbeDio();
        try {
          return await _pingOnce(_ensureProbeDio(), baseUrl);
        } catch (_) {
          _resetProbeDio();
          return false;
        }
      }
      return false;
    } catch (_) {
      _resetProbeDio();
      return false;
    }
  }
}
