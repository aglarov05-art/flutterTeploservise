import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/management_company_models.dart';
import '../services/management_company_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';

/// Provider for the full list of management companies (реактивный к WS: УК и привязки домов).
final managementCompaniesProvider = FutureProvider<List<ManagementCompanyResponse>>((ref) async {
  ref.watch(currentOrganizationProvider); // сброс кэша при смене организации
  final bus = ref.watch(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(const {'management_company', 'saved_location'})
      .listen((_) {
    ref.invalidateSelf();
  });
  ref.onDispose(sub.cancel);
  final service = ref.watch(managementCompanyServiceProvider);
  return service.getAllManagementCompanies();
});

/// Provider for a single management company by ID (реактивный к WS: УК и дома).
final managementCompanyDetailProvider = FutureProvider.family<ManagementCompanyResponse, String>((ref, id) async {
  ref.watch(currentOrganizationProvider); // сброс кэша при смене организации
  final bus = ref.watch(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        const {'management_company', 'saved_location'},
        where: (e) =>
            e.isBulkReload ||
            e.entityType == 'saved_location' ||
            e.affectsId(id),
      )
      .listen((_) {
    ref.invalidateSelf();
  });
  ref.onDispose(sub.cancel);
  final service = ref.watch(managementCompanyServiceProvider);
  return service.getManagementCompany(id);
});
