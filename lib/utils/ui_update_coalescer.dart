import 'dart:async';

/// Коалесер частых обновлений UI (паритет с iOS Pulse `UIUpdateCoalescer.swift`).
///
/// Схлопывает серии событий из Drift / WebSocket / синка за окно [window]
/// (по умолчанию 200ms) в один перерендер, предотвращая микрофризы карты и списков.
class UIUpdateCoalescer {
  final Duration window;
  Timer? _timer;
  void Function()? _pendingAction;
  bool _disposed = false;

  UIUpdateCoalescer({this.window = const Duration(milliseconds: 200)});

  bool get hasPending => _pendingAction != null;

  /// Планирует выполнение [action]. Если за [window] приходит несколько вызовов,
  /// выполняется только последний (аккумулирующий) по истечении окна.
  void schedule(void Function() action) {
    if (_disposed) return;
    _pendingAction = action;
    _timer ??= Timer(window, flushNow);
  }

  /// Немедленно выполняет накопленное действие (например, для первого кадра или
  /// мгновенного отклика при локальных офлайн-правках).
  void flushNow() {
    _timer?.cancel();
    _timer = null;
    if (_disposed) {
      _pendingAction = null;
      return;
    }
    final action = _pendingAction;
    _pendingAction = null;
    action?.call();
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _pendingAction = null;
  }

  void dispose() {
    _disposed = true;
    cancel();
  }
}
