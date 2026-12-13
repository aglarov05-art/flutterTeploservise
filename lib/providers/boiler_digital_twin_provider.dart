/// Реактивные Riverpod-провайдеры Цифрового двойника котельной и Онлайн-телеметрии:
/// - `telemetryOverviewProvider`: живая карта статусов/T/Гкал/КПД по всем котельным (для карты и мини-карточки);
/// - `boilerDigitalTwinProvider(bhId)`: состояние экрана двойника с Offline-First кэшем,
///   подпиской на `RealtimeService.onBoilerTelemetry` / `onBoilerTelemetryAlert` и live-тренажёром.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/telemetry_models.dart';
import '../services/realtime_service.dart';
import '../services/telemetry_service.dart';
import '../services/tenant_service.dart';

/// Обзорная карта live-телеметрии по всем котельным организации (ключ — `boilerHouseId`).
final telemetryOverviewProvider =
    NotifierProvider<TelemetryOverviewNotifier, Map<int, TelemetryOverviewModel>>(
  TelemetryOverviewNotifier.new,
);

class TelemetryOverviewNotifier extends Notifier<Map<int, TelemetryOverviewModel>> {
  StreamSubscription<Map<String, dynamic>>? _telemetrySub;
  StreamSubscription<Map<String, dynamic>>? _alertSub;

  @override
  Map<int, TelemetryOverviewModel> build() {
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

    Future.microtask(_initLoad);
    return const {};
  }

  Future<void> _initLoad() async {
    try {
      if (!ref.mounted) return;
      final service = ref.read(telemetryServiceProvider);
      final cached = await service.getCachedOverview();
      if (ref.mounted && cached.isNotEmpty && state.isEmpty) {
        state = {for (final item in cached) item.boilerHouseId: item};
      }
    } catch (_) {}
    if (!ref.mounted) return;
    await refresh();
  }

  Future<void> refresh() async {
    try {
      if (!ref.mounted) return;
      final list = await ref.read(telemetryServiceProvider).fetchOverview();
      if (ref.mounted) {
        state = {for (final item in list) item.boilerHouseId: item};
      }
    } catch (_) {}
  }

  void _onLiveTelemetryFrame(Map<String, dynamic> data) {
    try {
      final latest = BoilerTelemetryLatestModel.fromJson(data);
      if (latest.boilerHouseId <= 0) return;
      final prev = state[latest.boilerHouseId];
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
        activeAlertsCount: prev?.activeAlertsCount ?? (latest.overallStatus == 'critical' ? 1 : 0),
        measuredAt: latest.measuredAt,
      );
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

  @override
  Map<int, IncidentTelemetryVerificationSummaryModel> build() {
    ref.watch(currentOrganizationProvider);
    final realtime = ref.watch(realtimeServiceProvider);
    _alertSub?.cancel();
    _alertSub = realtime.onBoilerTelemetryAlert.listen((_) => refresh());
    ref.onDispose(() {
      _alertSub?.cancel();
    });

    Future.microtask(refresh);
    return const {};
  }

  Future<void> refresh() async {
    try {
      if (!ref.mounted) return;
      final list = await ref
          .read(telemetryServiceProvider)
          .fetchIncidentVerificationsSummary();
      if (ref.mounted) {
        state = {for (final item in list) item.incidentId: item};
      }
    } catch (_) {}
  }

  void upsertFromVerification(IncidentTelemetryVerificationModel verif) {
    if (!ref.mounted) return;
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
  bool _disposed = false;

  @override
  BoilerDigitalTwinState build() {
    ref.watch(currentOrganizationProvider);
    final realtime = ref.watch(realtimeServiceProvider);
    _telemetrySub?.cancel();
    _alertSub?.cancel();
    _simTimer?.cancel();
    _disposed = false;

    _telemetrySub = realtime.onBoilerTelemetry.listen(_handleWsTelemetry);
    _alertSub = realtime.onBoilerTelemetryAlert.listen(_handleWsAlert);
    ref.onDispose(() {
      _disposed = true;
      _telemetrySub?.cancel();
      _alertSub?.cancel();
      _simTimer?.cancel();
    });

    Future.microtask(_loadInitial);
    return const BoilerDigitalTwinState(isLoading: true);
  }

  Future<void> _loadInitial() async {
    final service = ref.read(telemetryServiceProvider);
    // 1. Мгновенный офлайн-кэш из Drift
    try {
      final cached = await service.getCachedLatest(boilerHouseId);
      if (!_disposed && cached != null && state.twin == null) {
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
    await refresh();
  }

  Future<void> refresh() async {
    final service = ref.read(telemetryServiceProvider);
    try {
      final results = await Future.wait([
        service.fetchDigitalTwin(boilerHouseId),
        service.fetchScenarios(),
      ]);
      if (_disposed) return;
      final twin = results[0] as BoilerDigitalTwinModel;
      final scenarios = results[1] as List<TelemetryScenarioInfo>;
      state = state.copyWith(
        twin: twin,
        scenarios: scenarios,
        isLoading: false,
        clearError: true,
      );
      if (twin.config.activeScenarioCode != null && state.simulatorAutoTick) {
        _ensureSimTimer();
      }
    } catch (e) {
      if (_disposed) return;
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'Не удалось обновить телеметрию: $e',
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
        state = state.copyWith(twin: cur.copyWith(latest: latest), clearError: true);
      }
    } catch (_) {}
  }

  void _handleWsAlert(Map<String, dynamic> data) {
    if (_disposed) return;
    final bhId = (data['boiler_house_id'] as num?)?.toInt();
    if (bhId != boilerHouseId) return;
    // Подтягиваем актуальный список активных событий и рекомендаций
    refresh();
  }

  Future<void> startScenario(
    String scenarioCode, {
    bool seedHistory = true,
    int seedDays = 1,
    bool autoTick = true,
  }) async {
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
      if (_disposed) return;
      await refresh();
      if (!_disposed) {
        ref.read(telemetryOverviewProvider.notifier).refresh();
        if (autoTick) {
          _ensureSimTimer();
        }
      }
    } catch (e) {
      if (!_disposed) {
        state = state.copyWith(errorMessage: 'Ошибка запуска сценария: $e');
      }
    } finally {
      if (!_disposed) {
        state = state.copyWith(isSubmitting: false);
      }
    }
  }

  Future<void> stopScenario() async {
    _simTimer?.cancel();
    state = state.copyWith(simulatorAutoTick: false, isSubmitting: true);
    try {
      final service = ref.read(telemetryServiceProvider);
      await service.runScenario(
        boilerHouseId,
        scenarioCode: 'stop',
      );
      try {
        await service.clearCachedLatest(boilerHouseId);
      } catch (_) {}
      if (!_disposed) {
        await refresh();
        // Обновляем сводку на карте, чтобы убрать старые симуляторные показатели с мини-карточки
        ref.read(telemetryOverviewProvider.notifier).refresh();
      }
    } finally {
      if (!_disposed) state = state.copyWith(isSubmitting: false);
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
      final nextTick = state.simulatorTickIndex + 1;
      state = state.copyWith(simulatorTickIndex: nextTick);
      try {
        final res = await ref.read(telemetryServiceProvider).runScenario(
              boilerHouseId,
              scenarioCode: sc,
              tickIndex: nextTick,
              seedHistory: false,
            );
        if (!_disposed && res.latest != null && state.twin != null) {
          state = state.copyWith(
            twin: state.twin!.copyWith(latest: res.latest),
          );
        }
      } catch (_) {}
    });
  }

  Future<bool> submitManualMeasurement(Map<String, dynamic> payload) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      await ref.read(telemetryServiceProvider).submitManualMeasurement(
            boilerHouseId,
            payload,
          );
      if (!_disposed) {
        await refresh();
        ref.read(telemetryOverviewProvider.notifier).refresh();
      }
      return true;
    } catch (e) {
      if (!_disposed) {
        state = state.copyWith(errorMessage: 'Не удалось сохранить замер: $e');
      }
      return false;
    } finally {
      if (!_disposed) state = state.copyWith(isSubmitting: false);
    }
  }

  void clearError() {
    if (!_disposed && state.errorMessage != null) {
      state = state.copyWith(clearError: true);
    }
  }

  Future<bool> updateConfig(Map<String, dynamic> updates) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      await ref.read(telemetryServiceProvider).updateConfig(boilerHouseId, updates);
      if (!_disposed) await refresh();
      return true;
    } catch (e) {
      if (!_disposed) {
        state = state.copyWith(errorMessage: 'Ошибка сохранения настроек: $e');
      }
      return false;
    } finally {
      if (!_disposed) state = state.copyWith(isSubmitting: false);
    }
  }

  Future<void> acknowledgeEvent(int eventId, {String? comment}) async {
    try {
      await ref
          .read(telemetryServiceProvider)
          .acknowledgeEvent(boilerHouseId, eventId, comment: comment);
      if (!_disposed) await refresh();
    } catch (e) {
      if (!_disposed) {
        state = state.copyWith(errorMessage: 'Не удалось квитировать событие: $e');
      }
    }
  }

  Future<void> escalateEvent(int eventId) async {
    try {
      await ref.read(telemetryServiceProvider).escalateEvent(boilerHouseId, eventId);
      if (!_disposed) await refresh();
    } catch (e) {
      if (!_disposed) {
        state = state.copyWith(errorMessage: 'Не удалось эскалировать событие: $e');
      }
    }
  }

  Future<int?> createIncidentFromEvent(int eventId) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      final res = await ref
          .read(telemetryServiceProvider)
          .createIncidentFromEvent(boilerHouseId, eventId);
      if (!_disposed) await refresh();
      return res.incidentId;
    } catch (e) {
      if (!_disposed) {
        state = state.copyWith(errorMessage: 'Не удалось создать инцидент: $e');
      }
      return null;
    } finally {
      if (!_disposed) state = state.copyWith(isSubmitting: false);
    }
  }
}
