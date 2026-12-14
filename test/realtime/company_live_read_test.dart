import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/management_company_models.dart';
import 'package:teploservice_flutter/providers/management_company_providers.dart';
import 'package:teploservice_flutter/services/management_company_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

class _Companies extends Fake implements ManagementCompanyService {
  final reads = <Completer<List<ManagementCompanyResponse>>>[];
  final details = <String>[];

  @override
  Future<List<ManagementCompanyResponse>> getAllManagementCompanies() {
    final result = Completer<List<ManagementCompanyResponse>>();
    reads.add(result);
    return result.future;
  }

  @override
  Future<ManagementCompanyResponse> getManagementCompany(String id) async {
    details.add(id);
    return _row(id);
  }
}

ManagementCompanyResponse _row(String name) => ManagementCompanyResponse(
  id: 'A',
  name: name,
  locationUUIDs: const [],
  createdAt: '2026-12-14',
);

RealtimeDomainEvent _changed(String id) => RealtimeDomainEvent(
  entityType: 'management_company',
  action: RealtimeAction.reload,
  rawAction: 'reload',
  affectedIds: [id],
  changes: const {'point_reload': true},
  receivedAt: DateTime.now(),
);

void main() {
  testWidgets(
    'Late reads cannot replace a newer company list or cross a tenant switch',
    (tester) async {
      final api = _Companies();
      final container = ProviderContainer(
        overrides: [managementCompanyServiceProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      final bus = container.read(realtimeEventBusProvider);
      final sub = container.listen(
        managementCompaniesProvider,
        (_, _) {},
        fireImmediately: true,
      );
      await tester.pump(Duration.zero);
      expect(api.reads, hasLength(1));
      bus.publishForRemoteReaders(_changed('A'));
      await tester.pump(Duration.zero);
      expect(api.reads, hasLength(2));
      api.reads[1].complete([_row('Updated')]);
      await tester.pump(Duration.zero);
      api.reads[0].complete([_row('Old')]);
      await tester.pump(Duration.zero);
      expect(sub.read().requireValue.single.name, 'Updated');
      bus.publishForRemoteReaders(_changed('A'));
      await tester.pump(Duration.zero);
      container.read(currentOrganizationProvider.notifier).set(99993);
      await tester.pump(Duration.zero);
      expect(api.reads, hasLength(4));
      api.reads.last.complete([_row('Other')]);
      await tester.pump(Duration.zero);
      api.reads[2].complete([_row('First organization')]);
      await tester.pump(Duration.zero);
      expect(sub.read().requireValue.single.name, 'Other');
      sub.close();
      await tester.pump(Duration.zero);
      bus.publishForRemoteReaders(_changed('A'));
      await tester.pump(Duration.zero);
      expect(api.reads, hasLength(4));
    },
  );

  testWidgets('Only the affected company card re-reads a point update', (
    tester,
  ) async {
    final api = _Companies();
    final container = ProviderContainer(
      overrides: [managementCompanyServiceProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);
    for (final id in ['A', 'B']) {
      container.listen(
        managementCompanyDetailProvider(id),
        (_, _) {},
        fireImmediately: true,
      );
    }
    await tester.pump(Duration.zero);
    container
        .read(realtimeEventBusProvider)
        .publishForRemoteReaders(_changed('B'));
    await tester.pump(Duration.zero);
    expect(api.details, ['A', 'B', 'B']);
  });
}
