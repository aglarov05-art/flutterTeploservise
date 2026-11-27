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
    case ServerReachability.reconnecting:
      return ConnectionStatus.reconnecting;
    case ServerReachability.reachable:
    case ServerReachability.unknown:
      return ConnectionStatus.online;
  }
});

/// Алиас для единого названия сервиса мониторинга связи из ТЗ.
typedef ConnectivityService = ServerReachabilityNotifier;

class ServerReachabilityNotifier extends Notifier<ServerReachability> {
  static const _probeInterval = Duration(seconds: 15);
  static const _probeTimeout = Duration(seconds: 3);
  static const _failureDebounce = Duration(seconds: 2);

  final Future<bool> Function()? _pingOverride;

  ServerReachabilityNotifier([this._pingOverride]);

  Timer? _probeTimer;
  Timer? _debounceTimer;
  Future<bool>? _inFlightProbe;
  StreamSubscription<bool>? _wsSub;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  DateTime? _lastProbeAt;
  bool _disposed = false;

  @override
  ServerReachability build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _probeTimer?.cancel();
      _debounceTimer?.cancel();
      _wsSub?.cancel();
      _connSub?.cancel();
    });

    // WebSocket поднялся — надёжное подтверждение связи.
    if (_pingOverride == null) {
      final realtime = ref.read(realtimeServiceProvider);
      _wsSub = realtime.connectionState.listen((connected) {
        if (connected) reportSuccess();
      });

      // Смена сетевого интерфейса (Wi-Fi/LTE/none) + мгновенная проверка при старте.
      final connectivity = Connectivity();
      Future<void>(() async {
        try {
          final initial = await connectivity.checkConnectivity();
          if (_disposed) return;
          final hasNetwork = initial.any((r) => r != ConnectivityResult.none);
          if (!hasNetwork) {
            _debounceTimer?.cancel();
            _set(ServerReachability.unreachable);
            _ensureProbeTimer();
          }
        } catch (_) {
          // Игнорируем в средах без platform channel (widget-тесты).
        }
      });

      _connSub = connectivity.onConnectivityChanged.listen((results) {
        final hasNetwork = results.any((r) => r != ConnectivityResult.none);
        if (hasNetwork) {
          if (state == ServerReachability.unreachable) {
            _set(ServerReachability.reconnecting);
          }
          _scheduleDebouncedProbe();
        } else {
          _debounceTimer?.cancel();
          _set(ServerReachability.unreachable);
          _ensureProbeTimer();
        }
      });
    }

    return ServerReachability.unknown;
  }

  bool get isReachable => state != ServerReachability.unreachable;

  ConnectionStatus get connectionStatus {
    switch (state) {
      case ServerReachability.unreachable:
        return ConnectionStatus.offline;
      case ServerReachability.reconnecting:
        return ConnectionStatus.reconnecting;
      case ServerReachability.reachable:
      case ServerReachability.unknown:
        return ConnectionStatus.online;
    }
  }

  /// Сервер ответил (любым статусом < 500).
  void reportSuccess() {
    _probeTimer?.cancel();
    _probeTimer = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _set(ServerReachability.reachable);
  }

  /// Идёт повторный запрос при нестабильной связи (не переводим сразу в offline).
  void reportReconnecting() {
    if (state != ServerReachability.unreachable) {
      _set(ServerReachability.reconnecting);
    }
  }

  /// Запрос не дошёл до сервера после ретраев — запускаем проверку `/health/ping`
  /// с дебаунсом (без спама запросами).
  void reportFailure() {
    if (state != ServerReachability.unreachable) {
      _set(ServerReachability.reconnecting);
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
    final now = DateTime.now();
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

  Future<bool> _probe() async {
    _lastProbeAt = DateTime.now();
    final ok = await (_pingOverride != null ? _pingOverride() : _ping());
    if (_disposed) return ok;
    if (ok) {
      reportSuccess();
    } else {
      _set(ServerReachability.unreachable);
      _ensureProbeTimer();
    }
    return ok;
  }

  void _ensureProbeTimer() {
    _probeTimer ??= Timer.periodic(_probeInterval, (_) => probeNow());
  }

  void _set(ServerReachability value) {
    if (_disposed || state == value) return;
    logDebug('🌐 [Reachability] $state → $value');
    state = value;
  }

  /// Лёгкий `GET /api/v1/health/ping` (таймаут 3 сек).
  /// Если сервер старой версии ответил 404 — fallback на `GET {root}/health`.
  Future<bool> _ping() async {
    try {
      final baseUrl = AppConstants.baseUrl.replaceAll(RegExp(r'/+$'), '');
      final dio = Dio(BaseOptions(
        connectTimeout: _probeTimeout,
        receiveTimeout: _probeTimeout,
        sendTimeout: _probeTimeout,
        validateStatus: (_) => true,
      ));
      final pingResp = await dio.get('$baseUrl/health/ping');
      final pingStatus = pingResp.statusCode ?? 599;
      if (pingStatus == 200) return true;
      if (pingStatus != 404) return pingStatus < 500;

      // Fallback для старого бэкенда без /api/v1/health/ping
      final root = baseUrl.split('/api/v1').first;
      final healthResp = await dio.get('$root/health');
      final status = healthResp.statusCode ?? 599;
      return status < 500;
    } catch (_) {
      return false;
    }
  }
}
