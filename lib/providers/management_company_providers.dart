import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/offline_identity.dart';
import '../models/management_company_models.dart';
import '../services/management_company_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';

/// Start a fresh authorised read immediately, without building a loading
/// frame for each edit. Only the newest request can update this subscription.
Stream<T> _companyUpdates<T>(Ref ref, Future<T> Function() read, {String? id}) {
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider);
  final bus = ref.watch(realtimeEventBusProvider);
  final results = StreamController<T>();
  var serial = 0;
  Future<void> fetch() async {
    if (results.isClosed) return;
    final ticket = ++serial;
    try {
      final value = await read();
      if (ticket == serial && !results.isClosed) results.add(value);
    } catch (error, stack) {
      if (ticket == serial && !results.isClosed) results.addError(error, stack);
    }
  }

  final sub = bus
      .onEntitiesCoalesced(
        const {'management_company', 'saved_location'},
        readsFromServer: true,
        where: (event) =>
            id == null ||
            event.entityType != 'management_company' ||
            event.matchesEntity('saved_location') ||
            event.affectsId(id),
      )
      .listen((_) => unawaited(fetch()));
  ref.onDispose(() {
    ++serial;
    unawaited(sub.cancel());
    unawaited(results.close());
  });
  unawaited(fetch());
  return results.stream;
}

final managementCompaniesProvider =
    StreamProvider.autoDispose<List<ManagementCompanyResponse>>((ref) {
      final api = ref.watch(managementCompanyServiceProvider);
      return _companyUpdates(ref, api.getAllManagementCompanies);
    });

final managementCompanyDetailProvider = StreamProvider.autoDispose
    .family<ManagementCompanyResponse, String>((ref, id) {
      final api = ref.watch(managementCompanyServiceProvider);
      return _companyUpdates(ref, () => api.getManagementCompany(id), id: id);
    });
