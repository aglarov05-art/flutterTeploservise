/// Реактивные Riverpod-провайдеры Цифрового двойника котельной и Онлайн-телеметрии:
/// - `telemetryOverviewProvider`: живая карта статусов/T/Гкал/КПД по всем котельным (для карты и мини-карточки);
/// - `boilerDigitalTwinProvider(bhId)`: состояние экрана двойника с Offline-First кэшем,
///   подпиской на `RealtimeService.onBoilerTelemetry` / `onBoilerTelemetryAlert` и live-тренажёром.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/telemetry_models.dart';
import '../services/equipment_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/realtime_service.dart';
import '../services/telemetry_service.dart';
import '../services/tenant_service.dart';
import '../services/background_process_gate.dart';
import '../utils/error_message_mapper.dart';
import 'connectivity_provider.dart';

const twinEvents = {
  ...equipmentEvents, 'boiler_house', 'telemetry_config', 'telemetry_device',
  'telemetry_benchmark', 'telemetry_commissioning', 'telemetry_verification',
  'boiler_telemetry_alert',
};

void _watchChanges(Ref ref, Set<String> entities, Future<void> Function() refresh, {int? boilerHouseId}) {
  final sub = ref.read(realtimeEventBusProvider).onEntitiesCoalesced(
    entities,
    where: (e) => boilerHouseId == null || affectsBoilerHouse(e, boilerHouseId),
    readsFromServer: boilerHouseId == null,
  ).listen((_) {
    if (ref.mounted) unawaited(refresh());
  });
  ref.onDispose(sub.cancel);
}

/// Актуализация журнала и обращений при смене состояния события.
final telemetryAlertsProvider = StreamProvider.autoDispose<Map<String, dynamic>>(
  (ref) => ref.watch(realtimeServiceProvider).onBoilerTelemetryAlert,
);

/// Обзорная карта live-телеметрии по всем котельным организации (ключ — `boilerHouseId`).
final telemetryOverviewProvider =
    NotifierProvider<TelemetryOverviewNotifier, Map<int, TelemetryOverviewModel>>(
  TelemetryOverviewNotifier.new,
);

/// Активный слой карты удерживает ту же подписку, что мини-карточка и шторка.
final mapTelemetryRefreshProvider = Provider.autoDispose<void>((ref) {
  ref.watch(telemetryOverviewProvider.notifier);
});

class TelemetryOverviewNotifier extends Notifier<Map<int, TelemetryOverviewModel>> {
  StreamSubscription<Map<String, dynamic>>? _telemetrySub;
  StreamSubscription<Map<String, dynamic>>? _alertSub;

  int _request = 0;
  bool _refreshing = false;
  bool _retryOverview = false;
  final Map<int, DateTime> _lastFrames = {};

  @override
  Map<int, TelemetryOverviewModel> build() {
    ref.listen(isOfflineProvider, (before, offline) {
      if (offline) {
        ++_request;
        _refreshing = false;
        state = {for (final e in state.entries) e.key: e.value.asOffline()};
      } else if (before == true) {
        unawaited(refresh());
      }
    });
    ++_request;
    _refreshing = false;
    _lastFrames.clear();
    _retryOverview = false;
    // Карточку можно открыть и при выключенном слое. Один таймер на всех
    // читателей, без фонового опроса после ухода с экрана.
    Timer? timer;
    void start() {
      timer ??= Timer.periodic(const Duration(seconds: 5), (_) => poll());
    }

    void stop() {
      timer?.cancel();
      timer = null;
    }

    ref.onAddListener(start);
    ref.onResume(start);
    ref.onCancel(stop);
    ref.onDispose(stop);
    final session = ref;
    Future.microtask(() {
      if (session.mounted && !session.isPaused) start();
    });
    _watchChanges(ref, const {'boiler_house', 'telemetry_config', 'telemetry_device',
      'boiler_telemetry_alert', 'telemetry_commissioning'}, refresh);
    ref.watch(offlineIdentityProvider);
    ref.watch(currentOrganizationProvider);
    final realtime = ref.watch(realtimeServiceProvider);
    _telemetrySub?.cancel();
    _alertSub?.cancel();

    _telemetrySub = realtime.onBoilerTelemetry.listen(_onLiveTelemetryFrame);
    _alertSub = realtime.onBoilerTelemetryAlert.listen((_) => refresh());
    ref.onDispose(() {
      _telemetrySub?.cancel();
      _alertSub?.cancel();
    });

    Future.microtask(() { if (session.mounted) _initLoad(); });
    return const {};
  }

  Future<void> _initLoad() async {
    final session = ref;
    try {
      if (!ref.mounted) return;
      final service = ref.read(telemetryServiceProvider);
      final request = _request;
      final cached = await service.getCachedOverview();
      if (ref.mounted && request == _request && cached.isNotEmpty && state.isEmpty) {
        state = {for (final item in cached) item.boilerHouseId: item};
      }
    } catch (_) {}
    if (!session.mounted) return;
    await refresh();
  }

  void poll({bool force = false}) {
    if (_refreshing || !ref.mounted || !ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed || ref.read(isOfflineProvider)) return;
    final now = DateTime.now();
    // Проверяем серверный таймаут только у приборов, которые передавали
    // живые показания. Ручные замеры и архивные записи не ждут кадров.
    if (!force && !_retryOverview && !state.values.any((reading) {
      if (!reading.isLive) return false;
      final frame = _lastFrames[reading.boilerHouseId];
      return frame == null || now.difference(frame) >= const Duration(seconds: 5);
    })) {
      return;
    }
    unawaited(refresh());
  }

  Future<void> refresh() async {
    if (!ref.mounted) return;
    final request = ++_request;
    _refreshing = true;
    final before = state;
    try {
      final list = await ref.read(telemetryServiceProvider).fetchOverview();
      if (!ref.mounted || request != _request) return;
      final next = {for (final item in list) item.boilerHouseId: item};
      for (final entry in state.entries) {
        final newer = entry.value;
        final snapshot = next[entry.key];
        if (newer != before[entry.key] && (snapshot == null ||
            (newer.source == snapshot.source && newer.measuredAt.isAfter(snapshot.measuredAt)))) {
          next[entry.key] = newer;
        }
      }
      _retryOverview = false;
      _lastFrames.removeWhere((id, _) => next[id]?.isLive != true);
      state = next;
    } catch (_) {
      if (!ref.mounted || request != _request) return;
      _retryOverview = true;
      state = {
        for (final entry in state.entries)
          entry.key: before[entry.key] == entry.value ? entry.value.asOffline() : entry.value,
      };
    } finally {
      if (request == _request) _refreshing = false;
    }
  }

  void _onLiveTelemetryFrame(Map<String, dynamic> data) {
    try {
      final latest = BoilerTelemetryLatestModel.fromJson(data);
      if (latest.boilerHouseId <= 0) return;
      final prev = state[latest.boilerHouseId];
      if ((prev?.source == 'simulator') != (latest.source == 'simulator')) {
        poll(force: true);
        return;
      }
      if (prev != null && latest.measuredAt.isBefore(prev.measuredAt)) return;
      final updated = TelemetryOverviewModel(
        boilerHouseId: latest.boilerHouseId,
        isOnline: latest.isOnline,
        source: latest.source,
        overallStatus: latest.overallStatus,
        statusHeadline: latest.statusHeadline,
        thermalPowerGcalH: latest.thermalPowerGcalH,
        efficiencyPct: latest.efficiencyPct,
        supplyTempC: latest.supplyTempC,
        returnTempC: latest.returnTempC,
        activeAlertsCount: prev?.activeAlertsCount ?? 0,
        measuredAt: latest.measuredAt,
      );
      _lastFrames[latest.boilerHouseId] = DateTime.now();
      state = {...state, latest.boilerHouseId: updated};
    } catch (_) {}
  }
}

/// Пакетная карта верификаций инцидентов по телеметрии (ключ — `incidentId`).
///
/// Синхронно возвращает `const {}` и безопасно подгружает данные в фоне,
/// не блокируя офлайн-режим и существующие виджет-тесты журнала инцидентов.
final incidentVerificationsSummaryProvider = NotifierProvider<
    IncidentVerificationsSummaryNotifier,
    Map<int, IncidentTelemetryVerificationSummaryModel>>(
  IncidentVerificationsSummaryNotifier.new,
);

class IncidentVerificationsSummaryNotifier
    extends Notifier<Map<int, IncidentTelemetryVerificationSummaryModel>> {
  StreamSubscription<Map<String, dynamic>>? _alertSub;

  int _request = 0;

  @override
  Map<int, IncidentTelemetryVerificationSummaryModel> build() {
    ++_request;
    _watchChanges(ref, const {'telemetry_verification', 'boiler_telemetry_alert', 'incident'}, refresh);
    ref.watch(offlineIdentityProvider);
    ref.watch(currentOrganizationProvider);
    final realtime = ref.watch(realtimeServiceProvider);
    _alertSub?.cancel();
    _alertSub = realtime.onBoilerTelemetryAlert.listen((_) => refresh());
    ref.onDispose(() {
      _alertSub?.cancel();
    });

    final session = ref;
    Future.microtask(() { if (session.mounted) refresh(); });
    return const {};
  }

  Future<void> refresh() async {
    try {
      if (!ref.mounted) return;
      final request = ++_request;
      final list = await ref
          .read(telemetryServiceProvider)
          .fetchIncidentVerificationsSummary();
      if (ref.mounted && request == _request) {
        state = {for (final item in list) item.incidentId: item};
      }
    } catch (_) {}
  }

  void upsertFromVerification(IncidentTelemetryVerificationModel verif) {
    if (!ref.mounted) return;
    ++_request;
    if (verif.isTraining) {
      state = {...state}..remove(verif.incidentId);
      return;
    }
    final summary = IncidentTelemetryVerificationSummaryModel.fromFull(verif);
    state = {...state, summary.incidentId: summary};
  }
}

class BoilerDigitalTwinState {
  final BoilerDigitalTwinModel? twin;
  final bool isLoading;
  final bool isSubmitting;
  final bool simulatorAutoTick;
  final int simulatorTickIndex;
  final String? errorMessage;
  final List<TelemetryScenarioInfo> scenarios;

  const BoilerDigitalTwinState({
    this.twin,
    this.isLoading = true,
    this.isSubmitting = false,
    this.simulatorAutoTick = false,
    this.simulatorTickIndex = 0,
    this.errorMessage,
    this.scenarios = TelemetryScenarioInfo.defaults,
  });

  BoilerDigitalTwinState copyWith({
    BoilerDigitalTwinModel? twin,
    bool? isLoading,
    bool? isSubmitting,
    bool? simulatorAutoTick,
    int? simulatorTickIndex,
    String? errorMessage,
    bool clearError = false,
    List<TelemetryScenarioInfo>? scenarios,
  }) {
    return BoilerDigitalTwinState(
      twin: twin ?? this.twin,
      isLoading: isLoading ?? this.isLoading,
      isSubmitting: isSubmitting ?? this.isSubmitting,
      simulatorAutoTick: simulatorAutoTick ?? this.simulatorAutoTick,
      simulatorTickIndex: simulatorTickIndex ?? this.simulatorTickIndex,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      scenarios: scenarios ?? this.scenarios,
    );
  }
}

final boilerDigitalTwinProvider = NotifierProvider.autoDispose
    .family<BoilerDigitalTwinNotifier, BoilerDigitalTwinState, int>(
  BoilerDigitalTwinNotifier.new,
);

class BoilerDigitalTwinNotifier extends Notifier<BoilerDigitalTwinState> {
  final int boilerHouseId;
  BoilerDigitalTwinNotifier(this.boilerHouseId);

  StreamSubscription<Map<String, dynamic>>? _telemetrySub;
  StreamSubscription<Map<String, dynamic>>? _alertSub;
  Timer? _simTimer;
  DateTime? _lastFrame;
  bool _polling = false;
  bool _tickPending = false;
  int _generation = 0;
  int _refreshRequest = 0;
  bool _disposed = false;

  @override
  BoilerDigitalTwinState build() {
    ref.watch(offlineIdentityProvider);
    ref.watch(currentOrganizationProvider);
    final realtime = ref.watch(realtimeServiceProvider);
    _telemetrySub?.cancel();
    _alertSub?.cancel();
    _simTimer?.cancel();
    _disposed = false;
    _polling = false;
    _tickPending = false;
    _lastFrame = null;
    _generation++;
    ref.listen(isOfflineProvider, (before, offline) {
      final twin = state.twin;
      final latest = twin?.latest;
      if (offline && twin != null && latest != null && latest.isOnline) {
        final cached = BoilerTelemetryLatestModel.fromJson({...latest.toJson(), 'is_online': false});
        state = state.copyWith(twin: twin.copyWith(latest: cached));
      } else if (!offline && before == true) {
        unawaited(refresh());
      }
    });
    final poll = Timer.periodic(const Duration(seconds: 5), (_) => _pollIfIdle());

    _watchChanges(ref, twinEvents, () => refresh(scenarios: false), boilerHouseId: boilerHouseId);
    _telemetrySub = realtime.onBoilerTelemetry.listen(_handleWsTelemetry);
    _alertSub = realtime.onBoilerTelemetryAlert.listen(_handleWsAlert);
    ref.onDispose(() {
      _disposed = true;
      poll.cancel();
      _telemetrySub?.cancel();
      _alertSub?.cancel();
      _simTimer?.cancel();
    });

    final session = ref;
    Future.microtask(() { if (session.mounted) _loadInitial(); });
    return const BoilerDigitalTwinState(isLoading: true);
  }

  // При потере WS контроль свежести показаний остаётся на сервере.
  Future<void> _pollIfIdle() async {
    if (_disposed || !ref.mounted || !ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed || ref.read(isOfflineProvider) || _polling || state.isLoading || state.isSubmitting ||
        state.simulatorAutoTick) {
      return;
    }
    final last = _lastFrame;
    if (last != null && DateTime.now().difference(last) < const Duration(seconds: 5)) return;
    final generation = _generation;
    final request = _refreshRequest;
    final session = ref;
    _polling = true;
    try {
      final twin = await ref.read(telemetryServiceProvider).fetchDigitalTwin(boilerHouseId);
      if (_disposed || generation != _generation || request != _refreshRequest || state.isSubmitting || _lastFrame != last) return;
      state = state.copyWith(twin: twin, clearError: true);
    } catch (_) {
      if (_disposed || generation != _generation || request != _refreshRequest || _lastFrame != last) return;
      final twin = state.twin;
      final latest = twin?.latest;
      if (twin != null && latest != null && latest.isOnline) {
        final offline = BoilerTelemetryLatestModel.fromJson({
          ...latest.toJson(),
          'is_online': false,
          'overall_status': 'offline',
          'status_headline': 'Нет связи с сервером · последний замер',
        });
        state = state.copyWith(twin: twin.copyWith(latest: offline));
      }
    } finally {
      if (session.mounted) _polling = false;
    }
  }

  Future<void> _loadInitial() async {
    if (_disposed) return;
    final generation = _generation;
    final service = ref.read(telemetryServiceProvider);
    // 1. Мгновенный офлайн-кэш из Drift
    try {
      final cached = await service.getCachedLatest(boilerHouseId);
      if (!_disposed && generation == _generation && cached != null && state.twin == null) {
        state = state.copyWith(
          twin: BoilerDigitalTwinModel(
            boilerHouseId: boilerHouseId,
            boilerHouseAddress: 'Котельная #$boilerHouseId',
            config: BoilerTelemetryConfigModel(boilerHouseId: boilerHouseId),
            latest: cached,
          ),
        );
      }
    } catch (_) {}

    // 2. Свежие данные с сервера
    if (!_disposed && generation == _generation) await refresh();
  }

  Future<void> refresh({bool scenarios = true}) async {
    if (_disposed) return;
    final generation = _generation;
    final request = ++_refreshRequest;
    final lastFrame = _lastFrame;
    final service = ref.read(telemetryServiceProvider);
    try {
      final results = await Future.wait([
        service.fetchDigitalTwin(boilerHouseId),
        if (scenarios || state.scenarios.isEmpty) service.fetchScenarios(),
      ]);
      if (_disposed || generation != _generation || request != _refreshRequest) return;
      var twin = results[0] as BoilerDigitalTwinModel;
      final previous = state.twin?.latest;
      if (_lastFrame != lastFrame && previous != null &&
          twin.latest?.source == previous.source &&
          twin.latest?.scenarioCode == previous.scenarioCode &&
          twin.latest!.measuredAt.isBefore(previous.measuredAt)) {
        twin = twin.copyWith(latest: previous);
      }
      final scenarioList = results.length > 1
          ? results[1] as List<TelemetryScenarioInfo>
          : state.scenarios;
      state = state.copyWith(
        twin: twin,
        scenarios: scenarioList,
        isLoading: false,
        clearError: true,
      );
      if (twin.config.activeScenarioCode == null) {
        _simTimer?.cancel();
        state = state.copyWith(simulatorAutoTick: false);
      } else if (state.simulatorAutoTick && _simTimer?.isActive != true) {
        _ensureSimTimer();
      }
    } catch (e) {
      if (_disposed || generation != _generation || request != _refreshRequest) return;
      state = state.copyWith(
        isLoading: false,
        errorMessage: ref.read(isOfflineProvider)
            ? (state.twin == null
                ? 'Снимок котельной ещё не загружен. Подключитесь для первой синхронизации.'
                : 'Нет связи с сервером. Показан последний сохранённый замер.')
            : ErrorMessageMapper.map(e, fallback: 'Не удалось обновить телеметрию'),
      );
    }
  }

  void _handleWsTelemetry(Map<String, dynamic> data) {
    if (_disposed) return;
    final bhId = (data['boiler_house_id'] as num?)?.toInt();
    if (bhId != boilerHouseId) return;
    try {
      final latest = BoilerTelemetryLatestModel.fromJson(data);
      final cur = state.twin;
      if (cur != null) {
        // Режим устанавливает конфигурация сервера, а не порядок доставки WS.
        final scenario = cur.config.activeScenarioCode;
        if ((scenario != null) != (latest.source == 'simulator') ||
            (scenario != null && latest.scenarioCode != scenario)) {
          return;
        }
        final previous = cur.latest;
        if (previous != null && previous.source == latest.source &&
            latest.measuredAt.isBefore(previous.measuredAt)) {
          return;
        }
        _lastFrame = DateTime.now();
        state = state.copyWith(twin: cur.copyWith(latest: latest), clearError: true);
      }
    } catch (_) {}
  }

  void _handleWsAlert(Map<String, dynamic> data) {
    if (_disposed) return;
    final bhId = (data['boiler_house_id'] as num?)?.toInt();
    if (bhId != boilerHouseId) return;
    // Подтягиваем актуальный список активных событий и рекомендаций
    refresh(scenarios: false);
  }

  Future<void> startScenario(
    String scenarioCode, {
    bool seedHistory = true,
    int seedDays = 1,
    bool autoTick = true,
  }) async {
    if (_disposed || state.isSubmitting) return;
    final generation = ++_generation;
    _lastFrame = null;
    _simTimer?.cancel();
    state = state.copyWith(
      isSubmitting: true,
      simulatorAutoTick: autoTick,
      simulatorTickIndex: 0,
      clearError: true,
    );
    try {
      await ref.read(telemetryServiceProvider).runScenario(
            boilerHouseId,
            scenarioCode: scenarioCode,
            tickIndex: 0,
            seedHistory: seedHistory,
            seedDays: seedDays,
          );
      if (_disposed || generation != _generation) return;
      await refresh();
      if (!_disposed && generation == _generation) {
        ref.read(telemetryOverviewProvider.notifier).refresh();
        if (autoTick && state.twin?.config.activeScenarioCode == scenarioCode) {
          _ensureSimTimer();
        } else if (state.simulatorAutoTick) {
          state = state.copyWith(simulatorAutoTick: false);
        }
      }
    } catch (e) {
      if (!_disposed && generation == _generation) {
        state = state.copyWith(simulatorAutoTick: false, errorMessage: 'Ошибка запуска сценария: $e');
      }
    } finally {
      if (!_disposed && generation == _generation) {
        state = state.copyWith(isSubmitting: false);
      }
    }
  }

  Future<void> stopScenario() async {
    if (_disposed || state.isSubmitting) return;
    final generation = ++_generation;
    _lastFrame = null;
    _simTimer?.cancel();
    state = state.copyWith(simulatorAutoTick: false, isSubmitting: true);
    try {
      final service = ref.read(telemetryServiceProvider);
      await service.runScenario(
        boilerHouseId,
        scenarioCode: 'stop',
      );
      if (!_disposed && generation == _generation) {
        await refresh();
        if (_disposed || generation != _generation) return;
        // Обновляем сводку на карте, чтобы убрать старые симуляторные показатели с мини-карточки
        ref.read(telemetryOverviewProvider.notifier).refresh();
      }
    } catch (e) {
      if (!_disposed && generation == _generation) {
        state = state.copyWith(errorMessage: 'Не удалось остановить тренажёр: $e');
      }
    } finally {
      if (!_disposed && generation == _generation) state = state.copyWith(isSubmitting: false);
    }
  }

  void toggleAutoTick() {
    final next = !state.simulatorAutoTick;
    state = state.copyWith(simulatorAutoTick: next);
    if (next) {
      _ensureSimTimer();
    } else {
      _simTimer?.cancel();
    }
  }

  void _ensureSimTimer() {
    final generation = _generation;
    _simTimer?.cancel();
    _simTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (_disposed || !state.simulatorAutoTick) {
        _simTimer?.cancel();
        return;
      }
      final sc = state.twin?.config.activeScenarioCode;
      if (sc == null || sc.isEmpty) {
        _simTimer?.cancel();
        return;
      }
      if (_tickPending || state.isSubmitting || ref.read(isOfflineProvider)) return;
      final session = ref;
      _tickPending = true;
      final nextTick = (state.simulatorTickIndex % 10000) + 1;
      state = state.copyWith(simulatorTickIndex: nextTick);
      try {
        final res = await ref.read(telemetryServiceProvider).runScenario(
              boilerHouseId,
              scenarioCode: sc,
              tickIndex: nextTick,
              seedHistory: false,
            );
        if (_disposed || generation != _generation ||
            !state.simulatorAutoTick || state.isSubmitting) {
          return;
        }
        if (res.activeScenarioCode != sc || res.latest?.source != 'simulator' ||
            res.latest?.scenarioCode != sc) {
          _simTimer?.cancel();
          state = state.copyWith(simulatorAutoTick: false);
          await refresh();
          return;
        }
        final current = state.twin?.latest;
        if (state.twin?.config.activeScenarioCode == sc &&
            (current == null || !res.latest!.measuredAt.isBefore(current.measuredAt))) {
          state = state.copyWith(
            twin: state.twin!.copyWith(latest: res.latest),
            clearError: true,
          );
        }
      } catch (_) {
        if (!_disposed && generation == _generation && state.simulatorAutoTick) {
          await refresh();
          if (!_disposed && generation == _generation && state.simulatorAutoTick) {
            state = state.copyWith(errorMessage: 'Не удалось обновить тренажёр');
          }
        }
      } finally {
        if (session.mounted) _tickPending = false;
      }
    });
  }

  Future<bool> submitManualMeasurement(Map<String, dynamic> payload) async {
    final session = ref;
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      await ref.read(telemetryServiceProvider).submitManualMeasurement(
            boilerHouseId,
            payload,
          );
      if (session.mounted && !_disposed) {
        await refresh();
        if (session.mounted) ref.read(telemetryOverviewProvider.notifier).refresh();
      }
      return session.mounted;
    } catch (e) {
      if (session.mounted && !_disposed) {
        state = state.copyWith(errorMessage: 'Не удалось сохранить замер: $e');
      }
      return false;
    } finally {
      if (session.mounted && !_disposed) state = state.copyWith(isSubmitting: false);
    }
  }

  void clearError() {
    if (!_disposed && state.errorMessage != null) {
      state = state.copyWith(clearError: true);
    }
  }

  Future<bool> updateConfig(Map<String, dynamic> updates, {String? ifUnmodifiedSince}) async {
    final session = ref;
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      await ref.read(telemetryServiceProvider).updateConfig(
        boilerHouseId, updates, ifUnmodifiedSince: ifUnmodifiedSince,
      );
      if (session.mounted && !_disposed) await refresh();
      return session.mounted;
    } catch (e) {
      if (session.mounted && !_disposed) {
        state = state.copyWith(errorMessage: 'Ошибка сохранения настроек: $e');
      }
      return false;
    } finally {
      if (session.mounted && !_disposed) state = state.copyWith(isSubmitting: false);
    }
  }

  Future<void> acknowledgeEvent(int eventId, {String? comment}) async {
    final session = ref;
    try {
      await ref
          .read(telemetryServiceProvider)
          .acknowledgeEvent(boilerHouseId, eventId, comment: comment);
      if (session.mounted && !_disposed) await refresh();
    } catch (e) {
      if (session.mounted && !_disposed) {
        state = state.copyWith(errorMessage: 'Не удалось квитировать событие: $e');
      }
    }
  }

  Future<void> escalateEvent(int eventId) async {
    final session = ref;
    try {
      await ref.read(telemetryServiceProvider).escalateEvent(boilerHouseId, eventId);
      if (session.mounted && !_disposed) await refresh();
    } catch (e) {
      if (session.mounted && !_disposed) {
        state = state.copyWith(errorMessage: 'Не удалось эскалировать событие: $e');
      }
    }
  }

  Future<int?> createIncidentFromEvent(int eventId, {int? eventBoilerHouseId}) async {
    final session = ref;
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      final res = await ref
          .read(telemetryServiceProvider)
          .createIncidentFromEvent(eventBoilerHouseId ?? boilerHouseId, eventId);
      if (session.mounted && !_disposed) await refresh();
      return session.mounted ? res.incidentId : null;
    } catch (e) {
      if (session.mounted && !_disposed) {
        state = state.copyWith(errorMessage: 'Не удалось создать инцидент: $e');
      }
      return null;
    } finally {
      if (session.mounted && !_disposed) state = state.copyWith(isSubmitting: false);
    }
  }
}
