import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/ai_analytics.dart';
import '../services/incident_ai_reply_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import 'connectivity_provider.dart';

final aiCatalogProvider = FutureProvider.autoDispose<AiAnalyticsCatalog>((ref) {
  ref.watch(tenantSessionProvider);
  ref.watch(currentOrganizationProvider);
  ref.watch(currentOrganizationFunctionProvider);
  ref.watch(offlineIdentityProvider);
  ref.watch(permissionStateProvider);
  final token = CancelToken();
  ref.onDispose(() => token.cancel());
  return ref.watch(incidentAiReplyServiceProvider).analyticsCatalog(token);
});

/// Включение действует только пока открыт этот каталог. Обновление прав,
/// смена сеанса и повторная загрузка каталога возвращают обычный режим.
final aiAllOrganizationsProvider =
    NotifierProvider.autoDispose<AiAllOrganizations, bool>(
      AiAllOrganizations.new,
    );

class AiAllOrganizations extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(aiCatalogProvider);
    ref.watch(isOfflineProvider);
    return false;
  }

  void select(bool all) {
    state =
        all &&
        TenantService.isSuperadmin &&
        !ref.read(isOfflineProvider) &&
        ref.read(permissionStateProvider).isLoaded &&
        ref.read(aiCatalogProvider).asData?.value.canQueryAllOrganizations ==
            true;
  }
}

final aiGlobalCatalogProvider = FutureProvider.autoDispose<AiAnalyticsCatalog>((
  ref,
) {
  if (!ref.watch(aiAllOrganizationsProvider) || !TenantService.isSuperadmin) {
    throw StateError('Общая сводка недоступна.');
  }
  final token = CancelToken();
  ref.onDispose(() => token.cancel());
  return ref
      .watch(incidentAiReplyServiceProvider)
      .analyticsCatalog(token, allOrganizations: true);
}, retry: (_, _) => null);
