import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../database/offline_identity.dart';
import '../models/incident_models.dart';
import '../models/telemetry_models.dart';
import '../providers/boiler_digital_twin_provider.dart';
import '../providers/map_providers.dart' show isBoilerOnlyIncident;
import '../repositories/sync_repository.dart';
import '../services/incident_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';

import '../services/user_service.dart';
import '../models/user_role.dart';
import '../utils/gis_appeal_time.dart';
import '../utils/incident_service_impact.dart';
import '../utils/directory_search.dart';

part 'incident_providers.g.dart';

enum IncidentQuickFilter { active, assignedToMe, completed, all }
enum IncidentPeriod { allTime, today, thisWeek }
enum IncidentTelemetryFilter { all, confirmed, notConfirmed, relapse }

class IncidentFilterState {
  final IncidentQuickFilter quickFilter;
  final IncidentPeriod period;
  final bool overdueOnly;
  final String searchQuery;
  final bool? stoppedHotWater;
  final bool? stoppedHeating;
  final IncidentTelemetryFilter telemetryFilter;

  IncidentFilterState({
    this.quickFilter = IncidentQuickFilter.active,
    this.period = IncidentPeriod.allTime,
    this.overdueOnly = false,
    this.searchQuery = '',
    this.stoppedHotWater,
    this.stoppedHeating,
    this.telemetryFilter = IncidentTelemetryFilter.all,
  });

  IncidentFilterState copyWith({
    IncidentQuickFilter? quickFilter,
    IncidentPeriod? period,
    bool? overdueOnly,
    String? searchQuery,
    bool? stoppedHotWater,
    bool? stoppedHeating,
    IncidentTelemetryFilter? telemetryFilter,
  }) {
    return IncidentFilterState(
      quickFilter: quickFilter ?? this.quickFilter,
      period: period ?? this.period,
      overdueOnly: overdueOnly ?? this.overdueOnly,
      searchQuery: searchQuery ?? this.searchQuery,
      stoppedHotWater: stoppedHotWater ?? this.stoppedHotWater,
      stoppedHeating: stoppedHeating ?? this.stoppedHeating,
      telemetryFilter: telemetryFilter ?? this.telemetryFilter,
    );
  }
}

@Riverpod(keepAlive: true)
class IncidentFilter extends _$IncidentFilter {
  @override
  IncidentFilterState build() {
    ref.watch(offlineIdentityProvider);
    return IncidentFilterState();
  }

  void setQuickFilter(IncidentQuickFilter filter) =>
      state = state.copyWith(quickFilter: filter, overdueOnly: false);
  void setOverdueOnly(bool value) => state = state.copyWith(overdueOnly: value);
  void setPeriod(IncidentPeriod period) => state = state.copyWith(period: period);
  void updateSearchQuery(String query) => state = state.copyWith(searchQuery: query);
  void setTelemetryFilter(IncidentTelemetryFilter filter) =>
      state = state.copyWith(telemetryFilter: filter);
  void setStoppedHotWater(bool? value) => state = IncidentFilterState(
        overdueOnly: state.overdueOnly,
        quickFilter: state.quickFilter,
        period: state.period,
        searchQuery: state.searchQuery,
        stoppedHotWater: value,
        stoppedHeating: state.stoppedHeating,
        telemetryFilter: state.telemetryFilter,
      );
  void setStoppedHeating(bool? value) => state = IncidentFilterState(
        overdueOnly: state.overdueOnly,
        quickFilter: state.quickFilter,
        period: state.period,
        searchQuery: state.searchQuery,
        stoppedHotWater: state.stoppedHotWater,
        stoppedHeating: value,
        telemetryFilter: state.telemetryFilter,
      );
}

final allIncidentsProvider = StreamProvider<List<IncidentResponse>>((ref) {
  ref.keepAlive();
  final syncRepo = ref.watch(syncRepositoryProvider);
  // 80ms trailing throttle: мгновенный отклик <100мс при защите от burst-пачек
  return syncRepo.watchAllIncidents().transform(
    _ThrottleWithTrailingStreamTransformer(const Duration(milliseconds: 80)),
  );
});

class _ThrottleWithTrailingStreamTransformer<T> extends StreamTransformerBase<T, T> {
  final Duration duration;
  _ThrottleWithTrailingStreamTransformer(this.duration);

  @override
  Stream<T> bind(Stream<T> stream) {
    Timer? timer;
    StreamController<T>? controller;
    StreamSubscription<T>? subscription;
    T? pendingEvent;
    bool hasPending = false;

    void emitPending() {
      if (hasPending && controller != null && !controller.isClosed) {
        controller.add(pendingEvent as T);
        hasPending = false;
        pendingEvent = null;
        timer = Timer(duration, emitPending);
      } else {
        timer = null;
      }
    }

    controller = StreamController<T>(
      onListen: () {
        subscription = stream.listen((event) {
          if (timer == null || !timer!.isActive) {
            controller?.add(event);
            timer = Timer(duration, emitPending);
          } else {
            hasPending = true;
            pendingEvent = event;
          }
        },
        onError: controller?.addError,
        onDone: () {
          if (hasPending && controller != null && !controller.isClosed) {
            controller.add(pendingEvent as T);
          }
          controller?.close();
        });
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        subscription?.cancel();
        timer?.cancel();
      },
    );

    return controller.stream;
  }
}

// Глобальный нетипизированный globalRefreshEventControllerProvider удалён:
// все экраны и провайдеры работают через Drift-стримы и типизированный RealtimeEventBus.

class IncidentViewModel {
  final IncidentResponse raw;
  final String? boilerHouseDetail;
  final int totalResidents;
  final String? assigneeName;
  final String formattedTimestamp;
  final String? stoppedServicesText;
  /// Инженерная подпись по жильцам без услуг (null, если услуги подаются)
  final String? affectedResidentsLabel;
  /// Инженерная подпись по работающим услугам (напр. «Отопление и ГВС подаются»)
  final String? workingServicesLabel;
  final String? broadcastText;
  final String? boilersInfoText; // Информация о неработающих котлах (текст)
  /// Номера неработающих котлов для чипов в карточке
  final List<int> inactiveBoilerNumbers;
  /// Общее кол-во котлов в котельной для отрисовки чипов
  final int totalBoilersCount;
  final bool supplyFullyStopped;
  /// Локально вычисленный цвет инцидента ("normal" | "partial" | "full")
  final String resolvedColorStatus;
  /// Полные названия домов, включённых в инцидент
  final String? affectedHousesText;
  /// Описание инцидента (если заполнено)
  final String? descriptionText;
  /// Последнее сообщение из чата инцидента (если есть)
  final String? lastChatMessageText;
  final String? lastChatMessageAuthor;
  final String? lastChatMessageTime;
  /// Сводка телеметрической верификации и пост-контроля (Фаза 5)
  final IncidentTelemetryVerificationSummaryModel? telemetryVerification;

  IncidentViewModel({
    required this.raw,
    this.boilerHouseDetail,
    required this.totalResidents,
    this.assigneeName,
    required this.formattedTimestamp,
    this.stoppedServicesText,
    this.affectedResidentsLabel,
    this.workingServicesLabel,
    this.broadcastText,
    this.boilersInfoText,
    this.inactiveBoilerNumbers = const [],
    this.totalBoilersCount = 0,
    this.supplyFullyStopped = false,
    required this.resolvedColorStatus,
    this.affectedHousesText,
    this.descriptionText,
    this.lastChatMessageText,
    this.lastChatMessageAuthor,
    this.lastChatMessageTime,
    this.telemetryVerification,
  });
}

final incidentViewModelsProvider = Provider<AsyncValue<List<IncidentViewModel>>>((ref) {
  final filteredAsync = ref.watch(filteredIncidentsProvider);
  final usersMap = ref.watch(usersMapProvider).value ?? {};
  final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
  final verificationsMap = hasRso
      ? ref.watch(incidentVerificationsSummaryProvider)
      : const <int, IncidentTelemetryVerificationSummaryModel>{};

  return filteredAsync.whenData((incidents) {
    if (incidents.isEmpty) return [];
    return incidents.map((inc) {
      String? boilerHouseDetail;
      if (hasRso && inc.boilerHouse != null) {
        final address = inc.boilerHouse!.address;
        final manager = inc.boilerHouse!.siteManager ?? '?';
        final site = inc.boilerHouse!.siteNumber ?? '?';
        boilerHouseDetail = '📍 Котельная: $address\nНач: $manager | Участок: $site';
      }
      return _createViewModel(
        inc,
        boilerHouseDetail,
        usersMap,
        telemetryVerification: hasRso ? verificationsMap[inc.id] : null,
        hasRso: hasRso,
      );
    }).toList();
  });
});

String? _journalAddress(IncidentResponse inc) {
  final names = (inc.affectedHouseDetails ?? const <AffectedHouseDetail>[])
      .map((house) => house.savedLocation?.name.trim())
      .nonNulls
      .where((name) => name.isNotEmpty)
      .toSet();
  if (!inc.isGisAppeal) return names.isEmpty ? null : names.join(', ');
  if (names.length <= 1) return inc.gisAddressWithPremises(house: names.firstOrNull);

  // При нескольких домах нельзя приписывать помещение последнему дому.
  final address = inc.gisAddressWithPremises();
  if (address == null) return names.join(', ');
  names.remove(inc.gisAddress?.trim());
  return [address, names.join(', ')].join('\n');
}

IncidentViewModel _createViewModel(
  IncidentResponse inc,
  String? boilerHouseDetail,
  Map<int, dynamic> usersMap, {
  IncidentTelemetryVerificationSummaryModel? telemetryVerification,
  bool hasRso = true,
}) {
  // 1. Total Residents in affected houses + инженерная оценка реального отключения
  int totalResidentsInHouses = 0;
  if (inc.affectedHouseDetails != null) {
    final seenHouseIds = <int>{};
    for (final hd in inc.affectedHouseDetails!) {
      if (seenHouseIds.add(hd.savedLocationId)) {
        totalResidentsInHouses +=
            hd.residentsCount ?? hd.savedLocation?.residentsCount ?? 0;
      }
    }
  }
  final outage = IncidentOutageSummary.fromIncident(
    inc,
    totalResidentsInAffectedHouses: totalResidentsInHouses,
  );
  final totalResidents = hasRso ? outage.residentsWithoutServices : 0;

  // 2. Assignee Name
  String? assigneeName;
  if (inc.assignedTo != null) {
    final user = usersMap[inc.assignedTo];
    if (user != null) {
      assigneeName = user.formattedDisplayName;
    } else {
      assigneeName = 'Неизвестный (${inc.assignedTo})';
    }
  }

  // 3. В старом кэше startedAt у обращений равен дате импорта.
  final startRaw = inc.startedAt ?? inc.createdAt;
  final startDt = inc.isGisAppeal
      ? inc.gisRegisteredAt
      : DateTime.tryParse(startRaw ?? '')?.toLocal();
  late final startStr = startDt != null ? '${startDt.day.toString().padLeft(2, '0')}.${startDt.month.toString().padLeft(2, '0')}.${startDt.year} ${startDt.hour.toString().padLeft(2, '0')}:${startDt.minute.toString().padLeft(2, '0')}' : startRaw ?? '';
  
  String formattedTimestamp;
  if (inc.isGisAppeal) {
    formattedTimestamp = startDt == null
        ? 'Дата регистрации в ГИС не указана'
        : 'Регистрация в ГИС · ${gisAppealTime(startDt)}';
  } else if (inc.isScheduledLocal) {
    // Запланированный инцидент — показываем время старта
    if (inc.finishedAt != null) {
      final endDt = DateTime.tryParse(inc.finishedAt!)?.toLocal();
      final endStr = endDt != null ? '${endDt.day.toString().padLeft(2, '0')}.${endDt.month.toString().padLeft(2, '0')}.${endDt.year} ${endDt.hour.toString().padLeft(2, '0')}:${endDt.minute.toString().padLeft(2, '0')}' : '';
      formattedTimestamp = 'Старт: $startStr → $endStr';
    } else {
      formattedTimestamp = 'Старт: $startStr';
    }
  } else if (inc.status == IncidentStatus.resolved || inc.status == IncidentStatus.closed) {
    final endDtStr = inc.resolvedAt ?? inc.finishedAt ?? inc.updatedAt;
    final endDt = endDtStr != null && endDtStr.isNotEmpty ? DateTime.tryParse(endDtStr)?.toLocal() : null;
    final endStr = endDt != null ? '${endDt.day.toString().padLeft(2, '0')}.${endDt.month.toString().padLeft(2, '0')}.${endDt.year} ${endDt.hour.toString().padLeft(2, '0')}:${endDt.minute.toString().padLeft(2, '0')}' : endDtStr ?? '';
    formattedTimestamp = 'с $startStr до $endStr';
  } else if (inc.isOverdue) {
    // Просроченный — показываем что время завершения прошло
    final endDt = DateTime.tryParse(inc.finishedAt!)?.toLocal();
    final endStr = endDt != null ? '${endDt.day.toString().padLeft(2, '0')}.${endDt.month.toString().padLeft(2, '0')}.${endDt.year} ${endDt.hour.toString().padLeft(2, '0')}:${endDt.minute.toString().padLeft(2, '0')}' : '';
    formattedTimestamp = 'с $startStr (до $endStr)';
  } else if (inc.finishedAt != null) {
    // Активный с запланированным окончанием
    final endDt = DateTime.tryParse(inc.finishedAt!)?.toLocal();
    final endStr = endDt != null ? '${endDt.day.toString().padLeft(2, '0')}.${endDt.month.toString().padLeft(2, '0')}.${endDt.year} ${endDt.hour.toString().padLeft(2, '0')}:${endDt.minute.toString().padLeft(2, '0')}' : '';
    formattedTimestamp = 'с $startStr до $endStr';
  } else {
    formattedTimestamp = 'с $startStr по наст. время';
  }

  // 4. Stopped Services (с учётом supplyFullyStopped)
  final stoppedServicesText = hasRso ? outage.stoppedServicesText : null;

  // 5. Broadcast Text — показываем конкретику, а не enum-имя
  String? broadcastText;
  final config = inc.notificationConfig;
  if (config != null) {
    if (config.type == AudienceType.broadcast) {
      broadcastText = 'Всем пользователям';
    } else if (config.type == AudienceType.roleBased) {
      final roleIds = config.roleIds ?? [];
      if (roleIds.isEmpty) {
        broadcastText = '👥 По ролям';
      } else if (roleIds.length == 1) {
        final role = UserRole.fromAnyString(roleIds.first);
        broadcastText = '👥 Роль: ${role.title}';
      } else {
        final titles = roleIds.map((r) => UserRole.fromAnyString(r).title).join(', ');
        broadcastText = '👥 Роли: $titles';
      }
    } else if (config.type == AudienceType.userBased) {
      final ids = config.userIds ?? [];
      if (ids.isEmpty) {
        broadcastText = '👤 По пользователям';
      } else {
        final names = ids.map((id) {
          final user = usersMap[id];
          return user?.formattedDisplayName ?? 'ID $id';
        }).toList();
        if (names.length == 1) {
          broadcastText = '👤 ${names.first}';
        } else {
          broadcastText = '👤 ${names.join(', ')}';
        }
      }
    }
  }

  // 6. Информация о неработающих котлах (скрыта в режиме Только УК)
  String? boilersInfoText;
  if (hasRso) {
    if (inc.supplyFullyStopped == true) {
      boilersInfoText = '🔴 Подача полностью прекращена';
    } else if (inc.inactiveBoilerNumbers != null && inc.inactiveBoilerNumbers!.isNotEmpty) {
      final inactive = List<int>.from(inc.inactiveBoilerNumbers!)..sort();
      final numsText = inactive.map((n) => '№$n').join(', ');
      final total = inc.boilerHouse?.totalBoilersCount;
      if (total != null && total > 0) {
        boilersInfoText = '⚠️ Котлы $numsText из $total — не работают';
      } else {
        boilersInfoText = '⚠️ Котлы $numsText — не работают';
      }
    }
  }

  // 7. Локально вычисленный colorStatus — идентично map_providers._computeIncidentColorStatus
  final resolvedColorStatus = hasRso
      ? _computeColorStatus(inc)
      : ((inc.severity?.trim() == '1') ? 'full' : 'partial');

  // 8. Номера неработающих котлов (отсортированные)
  final inactiveBoilerNums = (hasRso && inc.inactiveBoilerNumbers != null)
      ? (List<int>.from(inc.inactiveBoilerNumbers!)..sort())
      : const <int>[];

  // 9. Адрес дома и помещение обращения ГИС
  final affectedHousesText = _journalAddress(inc);

  // 10. Описание инцидента
  final rawDescription = inc.description?.trim();
  final descriptionText =
      (rawDescription != null && rawDescription.isNotEmpty) ? rawDescription : null;

  // 11. Последнее сообщение чата (если есть)
  String? lastChatMessageText;
  String? lastChatMessageAuthor;
  String? lastChatMessageTime;
  final lc = inc.lastComment;
  if (lc != null && lc.text.trim().isNotEmpty) {
    lastChatMessageText = lc.text.trim();
    final hasExplicitAuthorName =
        (lc.author?.firstName?.trim().isNotEmpty ?? false) ||
        (lc.author?.lastName?.trim().isNotEmpty ?? false) ||
        (lc.author?.fullName?.trim().isNotEmpty ?? false) ||
        (lc.residentAuthor?.firstName?.trim().isNotEmpty ?? false) ||
        (lc.residentAuthor?.lastName?.trim().isNotEmpty ?? false) ||
        (lc.residentAuthor?.fullName?.trim().isNotEmpty ?? false) ||
        (lc.senderName?.trim().isNotEmpty ?? false);
    if (hasExplicitAuthorName) {
      lastChatMessageAuthor = lc.displayName;
    } else if (lc.userId != null && usersMap[lc.userId] != null) {
      lastChatMessageAuthor = usersMap[lc.userId].formattedDisplayName;
    } else {
      lastChatMessageAuthor = lc.displayName;
    }
    final dt = DateTime.tryParse(lc.createdAt)?.toLocal();
    if (dt != null) {
      final now = DateTime.now();
      final hh = dt.hour.toString().padLeft(2, '0');
      final mm = dt.minute.toString().padLeft(2, '0');
      if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
        lastChatMessageTime = '$hh:$mm';
      } else {
        final dd = dt.day.toString().padLeft(2, '0');
        final mo = dt.month.toString().padLeft(2, '0');
        lastChatMessageTime = '$dd.$mo $hh:$mm';
      }
    }
  }

  return IncidentViewModel(
    raw: inc,
    boilerHouseDetail: boilerHouseDetail,
    totalResidents: totalResidents,
    assigneeName: assigneeName,
    formattedTimestamp: formattedTimestamp,
    stoppedServicesText: stoppedServicesText,
    affectedResidentsLabel: hasRso ? outage.affectedResidentsLabel : null,
    workingServicesLabel: hasRso ? outage.workingServicesLabel : null,
    broadcastText: broadcastText,
    boilersInfoText: boilersInfoText,
    inactiveBoilerNumbers: inactiveBoilerNums,
    totalBoilersCount: hasRso ? (inc.boilerHouse?.totalBoilersCount ?? 0) : 0,
    supplyFullyStopped: hasRso ? (inc.supplyFullyStopped ?? false) : false,
    resolvedColorStatus: resolvedColorStatus,
    affectedHousesText: affectedHousesText,
    descriptionText: descriptionText,
    lastChatMessageText: lastChatMessageText,
    lastChatMessageAuthor: lastChatMessageAuthor,
    lastChatMessageTime: lastChatMessageTime,
    telemetryVerification: hasRso ? telemetryVerification : null,
  );
}

/// Та же логика что в map_providers._computeIncidentColorStatus
/// Гарантирует правильный цвет в карточке даже если сервер не прислал colorStatus
String _computeColorStatus(IncidentResponse inc) {
  // 1. supplyFullyStopped — наивысший приоритет
  if (inc.supplyFullyStopped == true) return 'full';

  final hotWaterStopped = inc.resourceHotWaterStopped == 1;
  final heatingStopped = inc.resourceHeatingStopped == 1;

  // 2. ОБА ресурса остановлены → full
  if (hotWaterStopped && heatingStopped) return 'full';

  // 3. Сервер посчитал full — значит все котлы нерабочие
  if (inc.colorStatus == 'full') return 'full';

  // 4. Сервер посчитал partial — часть котлов нерабочая
  if (inc.colorStatus == 'partial') return 'partial';

  // 5. Есть неработающие котлы → partial
  if (inc.inactiveBoilerNumbers != null && inc.inactiveBoilerNumbers!.isNotEmpty) return 'partial';

  // 6. ОДИН ресурс остановлен → partial
  if (hotWaterStopped || heatingStopped) return 'partial';

  // 7. Нет остановленных услуг и котлов — partial (инцидент без полного отключения,
  //    согласованно с map_providers._computeIncidentColorStatus)
  return 'partial';
}

final filteredIncidentsProvider = Provider<AsyncValue<List<IncidentResponse>>>((ref) {
  final allAsync = ref.watch(allIncidentsProvider);
  final filter = ref.watch(incidentFilterProvider);
  final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
  // Свой id — из currentUserIdProvider (GET /users/me), единственного
  // источника. Прежде читался второй провайдер с именем authProvider,
  // который инициализировался лишь побочным эффектом импорта: пока его
  // состояние пустое, фильтр «мои инциденты» ничего не находил.
  final currentUserId = ref.watch(currentUserIdProvider);
  final verificationsMap =
      (!hasRso || filter.telemetryFilter == IncidentTelemetryFilter.all)
          ? const <int, IncidentTelemetryVerificationSummaryModel>{}
          : ref.watch(incidentVerificationsSummaryProvider);
  
  final query = filter.searchQuery.trim().toLowerCase();
  final search = AddressSearchQuery(query);
  return allAsync.whenData((incidents) {
    return incidents.where((inc) {
      // В режиме «Только УК» скрываем чисто котельные/сетевые инциденты.
      if (!hasRso && isBoilerOnlyIncident(inc)) return false;

      // 1. Search Query (по типу/заголовку, описанию, котельной, домам и номеру)
      if (query.isNotEmpty) {
        final journalAddress = _journalAddress(inc);
        final matches = (inc.title?.toLowerCase().contains(query) ?? false) ||
            (inc.description?.toLowerCase().contains(query) ?? false) ||
            (inc.gisAppealNumber?.toLowerCase().contains(query) ?? false) ||
            (inc.isGisAppeal && (inc.gisApplicantName?.toLowerCase().contains(query) ?? false)) ||
            inc.id.toString().contains(query) ||
            (journalAddress?.toLowerCase().contains(query) ?? false) ||
            search.matches(inc.gisAddress ?? '', extra: [
              if (hasRso) inc.boilerHouse?.address,
              journalAddress,
            ]);
        if (!matches) return false;
      }

      if (filter.overdueOnly && !inc.isOverdue) return false;

      // 2. Quick Filter
      if (filter.quickFilter == IncidentQuickFilter.active) {
        if (inc.isDoneInJournal) return false;
      } else if (filter.quickFilter == IncidentQuickFilter.completed) {
        if (!inc.isDoneInJournal) return false;
      } else if (filter.quickFilter == IncidentQuickFilter.assignedToMe) {
        if (currentUserId != null && inc.assignedTo != currentUserId) return false;
      }

      // 3. Period (Simplified)
      if (filter.period != IncidentPeriod.allTime) {
        final now = DateTime.now();
        final incidentDate = inc.isGisAppeal
            ? inc.gisRegisteredAt
            : DateTime.tryParse(inc.createdAt ?? '')?.toLocal();
        if (inc.isGisAppeal && incidentDate == null) return false;
        if (incidentDate != null) {
          if (filter.period == IncidentPeriod.today) {
            final startOfDay = DateTime(now.year, now.month, now.day);
            if (incidentDate.isBefore(startOfDay)) return false;
          } else if (filter.period == IncidentPeriod.thisWeek) {
            final startOfWeek = now.subtract(Duration(days: now.weekday - 1));
            final startOfWeekDate = DateTime(startOfWeek.year, startOfWeek.month, startOfWeek.day);
            if (incidentDate.isBefore(startOfWeekDate)) return false;
          }
        }
      }

      // 4. Resources (только при наличии РСО)
      if (hasRso) {
        if (filter.stoppedHotWater != null) {
          final isStopped = inc.resourceHotWaterStopped == 1;
          if (isStopped != filter.stoppedHotWater) return false;
        }
        if (filter.stoppedHeating != null) {
          final isStopped = inc.resourceHeatingStopped == 1;
          if (isStopped != filter.stoppedHeating) return false;
        }

        // 5. Telemetry Verification (Фаза 5)
        if (filter.telemetryFilter != IncidentTelemetryFilter.all) {
          final v = verificationsMap[inc.id];
          switch (filter.telemetryFilter) {
            case IncidentTelemetryFilter.confirmed:
              if (v == null || !v.isConfirmed) return false;
            case IncidentTelemetryFilter.notConfirmed:
              if (v == null || !v.isNotConfirmed) return false;
            case IncidentTelemetryFilter.relapse:
              if (inc.isGisWithdrawn || v == null || !v.isRelapse) return false;
            case IncidentTelemetryFilter.all:
              break;
          }
        }
      }

      return true;
    }).toList();
  });
});



@riverpod
Stream<IncidentResponse?> singleIncident(Ref ref, int id) {
  final syncRepo = ref.watch(syncRepositoryProvider);
  if (id < 0) return syncRepo.watchIncidentById(id);
  final incidentService = ref.watch(incidentServiceProvider);

  // КРИТИЧНО: Фоновый fetch с сервера для актуализации данных.
  // autoDispose (не keepAlive) — провайдер пересоздаётся при каждом
  // открытии экрана деталей, гарантируя свежий fetch с сервера.
  // Это решает проблему когда фото загружено с другого устройства
  // пока это устройство было офлайн.
  Future.microtask(() async {
    try {
      await incidentService.getIncident(id);
    } catch (_) {
      // Не критично — локальные данные останутся
    }
  });

  // Точечная подписка через RealtimeEventBus только на события ЭТОГО инцидента
  // (не дёргаем HTTP на каждое несвязанное WS-событие в системе).
  final bus = ref.watch(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        const {'incident', 'incident_photo', 'incident_attachment'},
        where: (e) => e.affectsId(id) || e.parentId == id,
      )
      .listen((events) {
        final deleted = events.any(
          (e) => e.entityType == 'incident' && e.action == RealtimeAction.delete && e.affectsId(id),
        );
        if (deleted) {
          syncRepo.deleteIncident(id).ignore();
          return;
        }
        Future.microtask(() async {
          try {
            await incidentService.getIncident(id);
          } catch (_) {}
        });
      });
  ref.onDispose(sub.cancel);

  return syncRepo.watchIncidentById(id);
}
