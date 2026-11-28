import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../utils/app_logger.dart';

/// Режим работы фоновых процессов приложения (паритет с iOS Pulse BackgroundProcessGate).
enum BackgroundProcessMode {
  /// Экран входа / пользователь не авторизован — все фоновые процессы остановлены.
  login,

  /// Идёт переключение организации/сервера или logout — фоновая работа заморожена.
  transitioning,

  /// Подтверждённый офлайн — сетевые фоновые процессы (WS, прогрев БД, тайлы, presence)
  /// немедленно остановлены, чтобы не вешать UI и не сжигать батарею/таймауты.
  offline,

  /// Авторизован и сервер доступен — фоновые процессы разрешены.
  active,
}

final backgroundProcessGateProvider = Provider<BackgroundProcessGate>((ref) {
  ref.keepAlive();
  // По умолчанию `active`, чтобы изолированные unit/widget-тесты, поднимающие
  // ProviderContainer без MyApp, не блокировали OfflineCacheService/RealtimeService.
  // В реальном приложении MyApp.initState() синхронно переводит шлюз в `login`
  // до завершения проверки авторизации.
  final gate = BackgroundProcessGate(
    initialMode: BackgroundProcessMode.active,
  );
  ref.onDispose(gate.dispose);
  return gate;
});

typedef BackgroundPauseCallback = void Function(BackgroundProcessMode mode);

/// Синхронный шлюз фоновых процессов с монотонным generation counter (защита от
/// гонок при переходе login ↔ active ↔ offline, BUG-11).
///
/// - Все проверки (`mode`, `generation`, `isBackgroundWorkAllowed`) строго синхронные.
/// - При переходе в любой не-`active` режим мгновенно вызывает зарегистрированные
///   хуки остановки (RealtimeService, OfflineCacheService, OfflineTileWarmer и т.д.).
class BackgroundProcessGate {
  BackgroundProcessMode _mode;
  int _generation = 0;
  bool _disposed = false;

  final Map<String, BackgroundPauseCallback> _pauseHooks = {};
  final _modeController = StreamController<BackgroundProcessMode>.broadcast();

  BackgroundProcessGate({
    BackgroundProcessMode initialMode = BackgroundProcessMode.login,
  }) : _mode = initialMode;

  BackgroundProcessMode get mode => _mode;

  int get generation => _generation;

  /// Разрешена ли сетевая фоновая работа прямо сейчас.
  bool get isBackgroundWorkAllowed => _mode == BackgroundProcessMode.active;

  /// Поток смен режимов для наблюдателей.
  Stream<BackgroundProcessMode> get modeChanges => _modeController.stream;

  /// Проверяет, актуален ли сохранённый до `await` номер поколения и открыт ли шлюз.
  bool isGenerationCurrent(int capturedGeneration) =>
      !_disposed &&
      _generation == capturedGeneration &&
      _mode == BackgroundProcessMode.active;

  /// Регистрирует синхронный колбэк, который вызывается немедленно при уходе из `active`.
  void registerPauseHook(String id, BackgroundPauseCallback callback) {
    if (_disposed) return;
    _pauseHooks[id] = callback;
  }

  void unregisterPauseHook(String id) {
    _pauseHooks.remove(id);
  }

  /// Переключает режим синхронно. Возвращает текущее поколение (`generation`).
  int transitionTo(BackgroundProcessMode next, {String? reason}) {
    if (_disposed) return _generation;
    if (_mode == next) return _generation;

    final prev = _mode;
    _mode = next;
    _generation++;

    logDebug(
      '🚦 [BgGate] $prev → $next (gen=$_generation'
      '${reason != null ? ', reason=$reason' : ''})',
    );

    if (next != BackgroundProcessMode.active) {
      // Копируем список, чтобы хук мог безопасно отписаться внутри себя.
      for (final entry in _pauseHooks.entries.toList()) {
        try {
          entry.value(next);
        } catch (e) {
          logDebug('⚠️ [BgGate] pause hook "${entry.key}" failed: $e');
        }
      }
    }

    if (!_modeController.isClosed) {
      _modeController.add(next);
    }
    return _generation;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _pauseHooks.clear();
    _modeController.close();
  }
}
