import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/services/incident_schedule_manager.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';

IncidentResponse _appeal({
  int id = 1,
  String? registered = '2024-02-20T23:59:48+03:00',
  String? imported = '2026-12-16T12:00:00Z',
  String? portalStatus = 'В работе',
  IncidentStatus status = IncidentStatus.open,
  String? exported,
  bool notRequired = false,
}) => IncidentResponse(
  id: id,
  createdAt: imported,
  startedAt: imported,
  status: status,
  gisAppealGuid: 'test-$id',
  gisAppealNumber: 'ГИС-100$id',
  gisAddress: 'Учебная, д. $id',
  gisAppealDate: registered,
  gisDueDate: '05.06.2030',
  gisAppealStatus: portalStatus,
  gisAnswerText: 'Черновик ответа',
  gisAnswerAt: exported,
  gisAnswerNotRequired: notRequired,
);

ProviderContainer _journal(List<IncidentResponse> records) {
  final container = ProviderContainer(
    overrides: [
      allIncidentsProvider.overrideWith((_) => Stream.value(records)),
      currentOrganizationFunctionProvider.overrideWithBuild(
        (_, _) => OrganizationFunction.uk,
      ),
      currentUserIdProvider.overrideWithValue(1),
      usersMapProvider.overrideWithValue(const AsyncData({})),
    ],
  );
  addTearDown(container.dispose);
  container.listen(allIncidentsProvider, (_, _) {});
  return container;
}

void main() {
  test('Граница 240 часов после регистрации, включая 29 февраля', () {
    final item = _appeal();
    final cutoff = DateTime.utc(2024, 3, 1, 20, 59, 48);
    expect(item.gisReplyDeadline?.toUtc(), cutoff);
    expect(item.gisRegisteredAt?.isUtc, isFalse);
    expect(
      item.gisReplyOverdueAt(cutoff.subtract(const Duration(milliseconds: 1))),
      isFalse,
    );
    expect(item.gisReplyOverdueAt(cutoff), isTrue);
    expect(item.gisReplyOverdueAt(cutoff.toLocal()), isTrue);
    expect(item.isScheduledLocal, isFalse);
  });

  test(
    'Старое время без смещения читается как МСК, явное смещение сохраняется',
    () {
      for (final stamp in [
        '2026-12-31T23:48:12',
        '2026-12-31T23:48:12+03:00',
        '2027-01-01T01:48:12+05:00',
        '2026-12-31T20:48:12Z',
      ]) {
        final item = _appeal(registered: stamp);
        expect(
          item.gisReplyDeadline?.toUtc(),
          DateTime.utc(2027, 1, 10, 20, 48, 12),
        );
      }
      expect(
        _appeal(registered: '2026-12-31').gisRegisteredAt?.toUtc(),
        DateTime.utc(2026, 12, 30, 21),
      );
    },
  );

  test(
    'Без регистрации не подставляются ни дата загрузки, ни срок из файла',
    () {
      for (final stamp in [null, '', '???']) {
        final item = _appeal(registered: stamp);
        expect(item.gisReplyDeadline, isNull);
        expect(item.gisReplyOverdueAt(DateTime.utc(2050)), isFalse);
      }
    },
  );

  test('Вкладка зависит от закрытия, контроль срока — от статуса ГИС', () {
    for (final status in IncidentStatus.values) {
      final item = _appeal(status: status, exported: '2024-02-28T15:00:00Z');
      expect(item.needsGisReply, isTrue);
      expect(
        item.isDoneInJournal,
        status == IncidentStatus.resolved || status == IncidentStatus.closed,
        reason: status.name,
      );
      expect(item.gisReplyOverdueAt(DateTime.utc(2025)), isTrue);
    }
    for (final status in [' Исполнено ', 'ЗАКРЫТО']) {
      final item = _appeal(portalStatus: status);
      expect(item.isDoneInJournal, isTrue);
      expect(item.needsGisReply, isFalse);
      expect(item.gisReplyOverdueAt(DateTime.utc(2025)), isFalse);
    }
  });

  test(
    'Журнал разделяет локальное закрытие, выгрузку, отзыв и подтверждение ГИС',
    () async {
      const sent = '2024-02-28T15:00:00Z';
      final c = _journal([
        _appeal(id: 1, status: IncidentStatus.resolved, exported: sent),
        _appeal(id: 2, status: IncidentStatus.closed, portalStatus: null),
        _appeal(id: 3, status: IncidentStatus.inProgress, exported: sent),
        _appeal(id: 4, portalStatus: ' Исполнено '),
        _appeal(id: 5, portalStatus: 'ЗАКРЫТО'),
        _appeal(id: 6, portalStatus: '  ОТОЗВАНО '),
        _appeal(id: 7, portalStatus: 'Получено'),
      ]);
      await c.read(allIncidentsProvider.future);
      final filter = c.read(incidentFilterProvider.notifier);
      List<int> ids() => c
          .read(filteredIncidentsProvider)
          .requireValue
          .map((i) => i.id)
          .toList();
      expect(ids(), [3, 7]);
      filter.setQuickFilter(IncidentQuickFilter.completed);
      expect(ids(), [1, 2, 4, 5, 6]);
      filter.setOverdueOnly(true);
      expect(ids(), [1, 2]);
      filter.setQuickFilter(IncidentQuickFilter.all);
      filter.setOverdueOnly(true);
      expect(ids(), [1, 2, 3, 7]);
    },
  );

  test(
    'Не требующее ответа обращение следует локальному статусу без срока',
    () {
      final active = _appeal(notRequired: true);
      expect(active.needsGisReply, isFalse);
      expect(active.gisReplyDeadline, isNull);
      expect(active.isDoneInJournal, isFalse);
      expect(active.isOverdue, isFalse);
      expect(
        _appeal(
          notRequired: true,
          status: IncidentStatus.closed,
        ).isDoneInJournal,
        isTrue,
      );
    },
  );

  test('Обычный инцидент сохраняет собственные даты и статус', () {
    final ordinary = IncidentResponse(id: 1, finishedAt: '2000-01-01');
    final closed = IncidentResponse(
      id: 2,
      status: IncidentStatus.closed,
      finishedAt: '2000-01-01',
    );
    expect(ordinary.isOverdue, isTrue);
    expect(ordinary.gisReplyDeadline, isNull);
    expect(ordinary.needsGisReply, isFalse);
    expect(closed.isOverdue, isFalse);
    expect(closed.isDoneInJournal, isTrue);
  });

  test(
    'Подборка по периоду использует регистрацию, активные включают черновики',
    () async {
      final today = DateTime.now().toUtc().toIso8601String();
      final old = DateTime.now()
          .subtract(const Duration(days: 15))
          .toUtc()
          .toIso8601String();
      final c = _journal([
        _appeal(
          id: 1,
          registered: old,
          imported: today,
          status: IncidentStatus.inProgress,
        ),
        _appeal(id: 2, registered: today, imported: old),
        _appeal(id: 3, registered: today, portalStatus: 'Исполнено'),
        _appeal(id: 4, registered: null, imported: today),
      ]);
      await c.read(allIncidentsProvider.future);
      List<int> ids() => c
          .read(filteredIncidentsProvider)
          .requireValue
          .map((i) => i.id)
          .toList();
      expect(ids(), [1, 2, 4]);
      final rows = c.read(incidentViewModelsProvider).requireValue;
      expect(rows.first.formattedTimestamp, startsWith('Регистрация в ГИС'));
      expect(rows.last.formattedTimestamp, contains('не указана'));
      final filter = c.read(incidentFilterProvider.notifier);
      filter.setOverdueOnly(true);
      expect(ids(), [1]);
      filter.updateSearchQuery('гис-1001');
      expect(ids(), [1]);
      filter.updateSearchQuery('Учебная, д. 2');
      expect(ids(), isEmpty);
      filter.setOverdueOnly(false);
      expect(ids(), [2]);
      filter.updateSearchQuery('');
      filter.setOverdueOnly(true);
      filter.setQuickFilter(IncidentQuickFilter.all);
      expect(ids(), [1, 2, 3, 4]);
      filter.setQuickFilter(IncidentQuickFilter.active);
      filter.setPeriod(IncidentPeriod.today);
      expect(ids(), [2]);
      filter.setPeriod(IncidentPeriod.thisWeek);
      expect(ids(), [2]);
      filter.setQuickFilter(IncidentQuickFilter.completed);
      expect(ids(), [3]);
    },
  );

  test('Карточка и журнал обновляют просрочку во время просмотра', () async {
    final deadline = DateTime.now().add(const Duration(milliseconds: 400));
    final item = _appeal(
      registered: deadline
          .subtract(const Duration(days: 10))
          .toUtc()
          .toIso8601String(),
      status: IncidentStatus.resolved,
    );
    final c = _journal([item]);
    await c.read(allIncidentsProvider.future);
    c
        .read(incidentFilterProvider.notifier)
        .setQuickFilter(IncidentQuickFilter.completed);
    final listChanged = Completer<void>();
    final cardChanged = Completer<void>();
    c.read(incidentScheduleManagerProvider);
    final card = gisDeadlinePassedProvider(deadline);
    c.listen(card, (_, passed) {
      if (passed && !cardChanged.isCompleted) cardChanged.complete();
    });
    c.listen(filteredIncidentsProvider, (_, result) {
      if (result.value?.first.isOverdue == true && !listChanged.isCompleted) {
        listChanged.complete();
      }
    });
    expect(c.read(card), isFalse);
    expect(item.isOverdue, isFalse);
    await Future.wait([
      cardChanged.future,
      listChanged.future,
    ]).timeout(const Duration(seconds: 5));
    expect(c.read(card), isTrue);
    expect(item.isOverdue, isTrue);
  });
}
