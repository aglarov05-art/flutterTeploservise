import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../utils/app_logger.dart';
import '../utils/constants.dart';
import 'realtime_service.dart';

/// Доступность СЕРВЕРА (а не сети).
///
/// OFFLINE: `connectivity_plus` отвечает только на вопрос «есть ли сетевой
/// интерфейс». Wi-Fi без интернета, captive-портал, мобильная сеть на одной
/// палке, упавший бэкенд, 502 от nginx — всё это для него «онлайн». В
/// результате приложение считало себя подключённым, запросы висели по
/// 60 секунд и падали с ошибкой, а offline-очередь не включалась.
///
/// Здесь состояние определяется по фактам:
/// - WebSocket подключился → сервер доступен;
/// - любой HTTP-ответ < 500 → доступен ([reportSuccess] из Dio);
/// - сетевая ошибка / 502-504 → запускается проверка /health, и только
///   если и она не прошла — «недоступен» (одна сорвавшаяся загрузка не
///   переключает приложение в offline);
/// - пока недоступен — /health опрашивается каждые [_probeInterval].
enum ServerReachability { unknown, reachable, unreachable }

final serverReachabilityProvider =
    NotifierProvider<ServerReachabilityNotifier, ServerReachability>(
  ServerReachabilityNotifier.new,
);

class ServerReachabilityNotifier extends Notifier<ServerReachability> {
  static const _probeInterval = Duration(seconds: 15);
  static const _probeTimeout = Duration(seconds: 6);

  Timer? _probeTimer;
  Future<bool>? _inFlightProbe;
  StreamSubscription<bool>? _wsSub;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  bool _disposed = false;

  @override
  ServerReachability build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _probeTimer?.cancel();
      _wsSub?.cancel();
      _connSub?.cancel();
    });

    // WebSocket поднялся — самое надёжное доказательство доступности.
    final realtime = ref.read(realtimeServiceProvider);
    _wsSub = realtime.connectionState.listen((connected) {
      if (connected) reportSuccess();
    });

    // Сеть появилась — не ждём таймера, проверяем сразу.
    _connSub = Connectivity().onConnectivityChanged.listen((results) {
      final hasNetwork = results.any((r) => r != ConnectivityResult.none);
      if (hasNetwork) {
        probeNow();
      } else {
        _set(ServerReachability.unreachable);
        _ensureProbeTimer();
      }
    });

    return ServerReachability.unknown;
  }

  bool get isReachable => state != ServerReachability.unreachable;

  /// Сервер ответил (любым статусом < 500).
  void reportSuccess() {
    _probeTimer?.cancel();
    _probeTimer = null;
    _set(ServerReachability.reachable);
  }

  /// Запрос не дошёл до сервера. Одной ошибке не верим — проверяем /health.
  void reportFailure() {
    probeNow();
  }

  /// Немедленная проверка. Параллельные вызовы ждут одну и ту же проверку.
  Future<bool> probeNow() {
    return _inFlightProbe ??= _probe().whenComplete(() => _inFlightProbe = null);
  }

  Future<bool> _probe() async {
    final ok = await _ping();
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

  /// GET {root}/health. Любой ответ < 500 (даже 404 от nginx) значит, что
  /// до сервера достучались; 502/503/504 — бэкенд за прокси лежит.
  Future<bool> _ping() async {
    try {
      final root = AppConstants.baseUrl.split('/api/v1').first;
      final dio = Dio(BaseOptions(
        connectTimeout: _probeTimeout,
        receiveTimeout: _probeTimeout,
        sendTimeout: _probeTimeout,
        validateStatus: (_) => true,
      ));
      final response = await dio.get('$root/health');
      final status = response.statusCode ?? 599;
      return status < 500;
    } catch (_) {
      return false;
    }
  }
}

