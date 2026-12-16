import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/incident_models.dart';
import '../providers/incident_providers.dart';
import '../repositories/sync_repository.dart';

// Срабатывание в текущую миллисекунду до точной границы не должно
// оставлять прежний статус. В браузере длительность setTimeout ограничена.
Duration _gisWait(DateTime deadline, DateTime now) {
  final delay = deadline.difference(now) + const Duration(milliseconds: 1);
  const maxWait = Duration(days: 10);
  return delay > maxWait ? maxWait : delay;
}

/// Открытая карточка может быть запущена напрямую, без журнала. По достижении
/// срока меняется только индикация, без чтения БД и без запроса к серверу.
final gisDeadlinePassedProvider =
    Provider.autoDispose.family<bool, DateTime>((ref, deadline) {
  final now = DateTime.now();
  if (!now.isBefore(deadline)) return true;
  final timer = Timer(_gisWait(deadline, now), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  return false;
});

/// Менеджер расписания инцидентов — автоматически обновляет UI
/// в момент наступления startedAt (запланированный → активный)
/// и finishedAt (активный → завершённый/просроченный).
class IncidentScheduleManager {
  Timer? _startTimer;
  Timer? _finishTimer;
  Timer? _gisTimer;
  DateTime? _nextGisDeadline;
  DateTime? _nextStartDate;
  DateTime? _nextFinishDate;
  final Ref _ref;
  List<IncidentResponse> _lastIncidents = [];
  
  /// ID инцидентов, для которых перерисовка по истечении finishedAt уже
  /// запрошена — иначе invalidate уходил бы на каждый updateSchedule.
  final Set<int> _autoResolvedIds = {};

  IncidentScheduleManager(this._ref);

  /// Обновляет таймеры на основе текущего списка инцидентов
  void updateSchedule(List<IncidentResponse> incidents) {
    _lastIncidents = incidents;
    _updateStartSchedule(incidents);
    _updateFinishSchedule(incidents);
    _updateGisSchedule();
    // КРИТИЧНО: Всегда проверяем просроченные инциденты при каждом обновлении,
    // а не только когда таймер срабатывает. Это гарантирует авто-закрытие
    // даже если приложение было свёрнуто или менеджер пересоздан.
    _refreshOverdueIfNeeded(incidents);
  }

  /// Единый таймер журнала. Просрочка ГИС не закрывает инцидент и не
  /// требует обновлять строки в Drift для всех открытых инцидентов.
  void _updateGisSchedule() {
    final now = DateTime.now();
    DateTime? next;
    for (final incident in _lastIncidents) {
      if (!incident.needsGisReply) continue;
      final deadline = incident.gisReplyDeadline;
      if (deadline != null &&
          deadline.isAfter(now) &&
          (next == null || deadline.isBefore(next))) {
        next = deadline;
      }
    }

    if (next == _nextGisDeadline) return;
    _gisTimer?.cancel();
    _nextGisDeadline = next;
    if (next == null) return;
    _gisTimer = Timer(_gisWait(next, now), () {
      _nextGisDeadline = null;
      _ref.invalidate(filteredIncidentsProvider);
      _updateGisSchedule();
    });
  }

  /// Находит ближайший startedAt в будущем и ставит таймер
  void _updateStartSchedule(List<IncidentResponse> incidents) {
    final now = DateTime.now();
    DateTime? nextStart;

    for (final inc in incidents) {
      if (inc.isGisAppeal || inc.startedAt == null) continue;
      if (inc.status == IncidentStatus.resolved || inc.status == IncidentStatus.closed) continue;
      final parsed = DateTime.tryParse(inc.startedAt!);
      if (parsed == null) continue;
      final localDt = parsed.toLocal();
      if (localDt.isAfter(now)) {
        if (nextStart == null || localDt.isBefore(nextStart)) {
          nextStart = localDt;
        }
      }
    }

    if (nextStart == null) {
      _cancelStartTimer();
      return;
    }

    // Если уже есть таймер на эту дату — не пересоздаём
    if (_nextStartDate == nextStart) return;

    _cancelStartTimer();
    _nextStartDate = nextStart;

    final delay = nextStart.difference(now) + const Duration(milliseconds: 200);
    if (delay.isNegative) return;

    debugPrint('⏱ [ScheduleManager] Запланирован старт через ${delay.inSeconds} сек (${nextStart.toIso8601String()})');

    _startTimer = Timer(delay, () {
      debugPrint('🚨 [ScheduleManager] Таймер старта сработал! Инцидент стал АКТИВНЫМ.');
      _nextStartDate = null;
      // Трогаем БД чтобы Drift stream re-emit (аналог iOS tableView.reloadData())
      _touchIncidentsInDb();
      // Инвалидируем провайдер для перерисовки UI
      _ref.invalidate(allIncidentsProvider);
    });
  }

  /// Находит ближайший finishedAt в будущем и ставит таймер
  void _updateFinishSchedule(List<IncidentResponse> incidents) {
    final now = DateTime.now();
    DateTime? nextFinish;

    for (final inc in incidents) {
      if (inc.isGisAppeal || inc.finishedAt == null) continue;
      if (inc.status == IncidentStatus.resolved || inc.status == IncidentStatus.closed) continue;
      if (inc.isScheduledLocal) continue; // Ещё не стартовал
      final parsed = DateTime.tryParse(inc.finishedAt!);
      if (parsed == null) continue;
      final localDt = parsed.toLocal();
      if (localDt.isAfter(now)) {
        if (nextFinish == null || localDt.isBefore(nextFinish)) {
          nextFinish = localDt;
        }
      }
    }

    if (nextFinish == null) {
      _cancelFinishTimer();
      return;
    }

    if (_nextFinishDate == nextFinish) return;

    _cancelFinishTimer();
    _nextFinishDate = nextFinish;

    final delay = nextFinish.difference(now) + const Duration(milliseconds: 200);
    if (delay.isNegative) return;

    debugPrint('⏱ [ScheduleManager] Запланировано завершение через ${delay.inSeconds} сек (${nextFinish.toIso8601String()})');

    _finishTimer = Timer(delay, () {
      debugPrint('🏁 [ScheduleManager] Таймер завершения сработал!');
      _nextFinishDate = null;
      // Авто-завершение для инцидентов с autoResolveOnFinish=true
      _refreshOverdueIfNeeded(_lastIncidents);
      // Трогаем БД чтобы Drift stream re-emit
      _touchIncidentsInDb();
      _ref.invalidate(allIncidentsProvider);
    });
  }

  /// Обновляет UI для инцидентов, у которых истекло finishedAt.
  ///
  /// САМО завершение делает сервер (auto_resolve_finished_incidents в
  /// main.py, цикл раз в 30с). Раньше PATCH отправлял клиент, и это было
  /// неверно по трём причинам:
  ///   * инцидент не закрывался, пока никто не откроет приложение;
  ///   * каждый запущенный клиент слал свой PATCH на один инцидент — гонка
  ///     и дубли в журнале действий;
  ///   * при закрытом приложении push о завершении не уходил вовсе.
  ///
  /// Клиенту остаётся перерисовать карточку: статус придёт с сервера через
  /// WebSocket/синхронизацию.
  void _refreshOverdueIfNeeded(List<IncidentResponse> incidents) {
    final needsRefresh = incidents.any((inc) =>
        !inc.isGisAppeal && inc.isOverdue && inc.autoResolveOnFinish && !_autoResolvedIds.contains(inc.id));
    if (!needsRefresh) return;

    for (final inc in incidents) {
      if (!inc.isGisAppeal && inc.isOverdue && inc.autoResolveOnFinish) {
        _autoResolvedIds.add(inc.id);
        debugPrint('⏳ [ScheduleManager] Инцидент ${inc.id} просрочен — '
            'ждём авто-завершения на сервере');
      }
    }
    _ref.invalidate(allIncidentsProvider);
  }

  void _cancelStartTimer() {
    _startTimer?.cancel();
    _startTimer = null;
    _nextStartDate = null;
  }

  void _cancelFinishTimer() {
    _finishTimer?.cancel();
    _finishTimer = null;
    _nextFinishDate = null;
  }

  void dispose() {
    _cancelStartTimer();
    _cancelFinishTimer();
    _gisTimer?.cancel();
  }

  /// Трогает записи в БД чтобы Drift стрим re-emit и карта перерисовала пины.
  /// Аналог iOS: tableView.reloadData() / NotificationCenter.post
  void _touchIncidentsInDb() {
    try {
      final syncRepo = _ref.read(syncRepositoryProvider);
      for (final inc in _lastIncidents) {
        if (inc.isGisAppeal) continue;
        if (inc.status == IncidentStatus.resolved || inc.status == IncidentStatus.closed) continue;
        syncRepo.touchIncidentForRefresh(inc.id);
      }
    } catch (e) {
      debugPrint('⚠️ [ScheduleManager] Failed to touch DB: $e');
    }
  }
}

/// Riverpod-провайдер для IncidentScheduleManager (keepAlive)
final incidentScheduleManagerProvider = Provider<IncidentScheduleManager>((ref) {
  ref.keepAlive();  // КРИТИЧНО: Не убивать при навигации между экранами
  final manager = IncidentScheduleManager(ref);

  // Подписываемся на поток инцидентов и обновляем таймеры
  ref.listen(allIncidentsProvider, (previous, next) {
    next.whenData((incidents) {
      manager.updateSchedule(incidents);
    });
  }, fireImmediately: true);

  ref.onDispose(() => manager.dispose());
  return manager;
});
