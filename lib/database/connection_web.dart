import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:flutter/foundation.dart';
import '../services/tenant_service.dart';

QueryExecutor openAppDatabaseConnection() {
  return LazyDatabase(() async {
    final orgId = TenantService.currentOrganizationId;
    final dbName = orgId == null ? 'teploservice_db' : 'teploservice_org_$orgId';
    final result = await WasmDatabase.open(
      databaseName: dbName,
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
    );
    if (result.missingFeatures.isNotEmpty) {
      debugPrint(
        '🌐 [DriftWeb] Opened "$dbName" via ${result.chosenImplementation} '
        '(missing: ${result.missingFeatures})',
      );
    }
    return result.resolvedExecutor;
  });
}
