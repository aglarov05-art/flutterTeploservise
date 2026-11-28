import 'dart:async';

/// Дедупликация параллельных массовых загрузок (Single-Flight) + короткий TTL-кэш
/// (паритет с iOS Pulse `SingleFlightCache.swift` / `GetAllLocationsSingleFlight`).
///
/// Пример проблемы без SingleFlight:
///   при входе или возврате из офлайна одновременно `MapData`, `OfflineCacheService`
///   и `_onServerBack` вызывают `getAllSavedLocations()` / `getAllBoilerHouses()`,
///   создавая 2–3 идентичных шторма по 500–2500 домов в одну секунду.
///
/// Гарантии:
/// - Параллельные вызовы разделяют один и тот же `Future<T>` (in-flight).
/// - Повторный вызов в пределах [ttl] (по умолчанию 3 сек) возвращает кэшированный
///   результат без нового HTTP-запроса.
/// - Любая локальная мутация вызывает [invalidate], чтобы следующий запрос точно
///   пошёл на сервер.
/// - Ошибки НЕ кэшируются и сразу очищают in-flight слот.
class SingleFlightCache<T> {
  final Duration ttl;
  final DateTime Function() _clock;

  Future<T>? _inFlight;
  T? _cachedValue;
  DateTime? _cachedAt;
  bool _hasCachedValue = false;
  int _epoch = 0;

  SingleFlightCache({
    this.ttl = const Duration(seconds: 3),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  bool get hasFreshValue {
    if (!_hasCachedValue || _cachedAt == null) return false;
    return _clock().difference(_cachedAt!) < ttl;
  }

  bool get isInFlight => _inFlight != null;

  Future<T> run(
    Future<T> Function() loader, {
    bool forceRefresh = false,
  }) {
    if (!forceRefresh) {
      if (hasFreshValue) {
        return Future<T>.value(_cachedValue as T);
      }
      final existing = _inFlight;
      if (existing != null) {
        return existing;
      }
    }

    final capturedEpoch = ++_epoch;
    final future = _execute(loader, capturedEpoch);
    _inFlight = future;
    return future;
  }

  Future<T> _execute(Future<T> Function() loader, int capturedEpoch) async {
    try {
      final result = await loader();
      // Не сохраняем устаревший результат, если во время запроса была мутация (invalidate).
      if (_epoch == capturedEpoch) {
        _cachedValue = result;
        _cachedAt = _clock();
        _hasCachedValue = true;
      }
      return result;
    } finally {
      if (_epoch == capturedEpoch) {
        _inFlight = null;
      }
    }
  }

  /// Инвалидирует TTL-кэш и отвязывает текущий in-flight от кэширования.
  void invalidate() {
    _epoch++;
    _cachedValue = null;
    _cachedAt = null;
    _hasCachedValue = false;
    _inFlight = null;
  }
}
