import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/import_policy_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../services/data_sync_service.dart';
import '../services/gis_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_service.dart';
import '../services/tenant_service.dart';

/// Захватываем сессию до выбора периода или подтверждения загрузки файла.
class GisAppealSync {
  GisAppealSync(this._ref)
    : _identity = _ref.read(offlineIdentityProvider),
      _organization = _ref.read(currentOrganizationProvider);

  final WidgetRef _ref;
  final OfflineIdentity _identity;
  final int? _organization;
  final int _session = TenantService.sessionGeneration;

  bool allowed(String permission) =>
      _ref.context.mounted &&
      TenantService.sessionGeneration == _session &&
      _ref.read(currentOrganizationProvider) == _organization &&
      _ref.read(offlineIdentityProvider) == _identity &&
      _ref.read(permissionStateProvider).hasPermission(permission);

  void afterImport(ImportExecutionResult result) {
    if (result.dryRun ||
        result.reconcileOnly ||
        (result.created == 0 && result.updated == 0)) {
      return;
    }
    _refresh(accounts: result.appealsAccountsEnriched > 0).ignore();
  }

  void afterExport(GisExportResult result, {required bool marked}) {
    // Сервер ставит отметку ещё до системного диалога сохранения файла.
    if (marked && (!result.exportCountKnown || result.exported > 0)) {
      _refresh().ignore();
    }
  }

  Future<void> _refresh({bool accounts = false}) async {
    final scopes = {
      if (allowed(PermissionKey.incidentRead)) 'incident',
      if (accounts && allowed(PermissionKey.accountRead)) 'account',
    };
    if (scopes.isEmpty || _ref.read(isOfflineProvider)) return;
    // Открытый сокет ещё не означает, что клиент догоняет журнал этой организации.
    final service = _ref.read(realtimeServiceProvider);
    if (service.isConnected && service.transport?.replayActive == true) return;
    await _ref
        .read(dataSyncServiceProvider)
        .applyCommittedScopes(scopes, recovery: true, gisAppealImport: accounts);
  }
}
