import 'dart:convert';
import 'package:drift/drift.dart' show Variable;

import '../models/permission_key.dart';
import '../repositories/offline_outbox_repository.dart';
import '../utils/tariff_rates.dart';
import 'offline_cache_store.dart';

typedef _Row = Map<String, dynamic>;

/// Preview only. Financial entries are posted by the server after it checks
/// the revision and re-evaluates the employee's permissions.
class OfflineBilling {
  static const operation = 'billing_command';
  static const revisionKey = 'billing_snapshot';
  static const charge = '/tariffs/mass-charge';
  static const close = '/payment-documents/period/close';
  final OfflineCacheStore store;
  const OfflineBilling(this.store);

  Future<String?> revision() async {
    final saved = await store.getRecord(revisionKey, 'complete');
    return saved?['revision'] as String?;
  }

  Future<({int accounts, int documents, int estimatedCents})> preview(
    DateTime month,
    int? location,
    Set<String> services, {
    required bool copyPrevious,
  }) async {
    final source = DateTime(month.year, month.month - (copyPrevious ? 1 : 0));
    final date = source.toIso8601String().substring(0, 10);
    final docs = <Object?, _Row>{};
    final result = await store.database
        .customSelect(
          r"""SELECT body FROM cached_records WHERE collection='payment_document'
      AND substr(json_extract(body,'$.period_date'),1,10)=?""",
          variables: [Variable.withString(date)],
        )
        .get();
    for (final row in result) {
      final doc = jsonDecode(row.read<String>('body')) as _Row;
      docs[doc['account_id']] = doc;
    }
    final tariffs = <(Object?, String), _Row>{};
    for (final t in await store.getRecords(OfflineCollections.tariff)) {
      final service = t['service']?.toString();
      if (service == null ||
          !services.contains(service) ||
          t['is_active'] == false) {
        continue;
      }
      final from = DateTime.tryParse('${t['effective_from']}');
      final until = DateTime.tryParse('${t['effective_to']}');
      if (from != null &&
          !from.isBefore(DateTime(month.year, month.month + 1))) {
        continue;
      }
      if (until != null && until.isBefore(DateTime(month.year, month.month))) {
        continue;
      }
      final key = (t['location_id'], service);
      final old = tariffs[key];
      if (old != null) {
        final cmp = '${old['effective_from']}'.compareTo(
          '${t['effective_from']}',
        );
        if (cmp > 0 || cmp == 0 && (old['id'] as int) > (t['id'] as int)) {
          continue;
        }
      }
      tariffs[key] = t;
    }
    var total = 0, count = 0, documents = 0;
    double amount(Object? v) => double.tryParse('$v') ?? 0;
    // Resolve only the houses referenced by the billed accounts. For a
    // missing or stub card the account snapshot must attest both fields.
    final accounts = await store.database.customSelect('''
      SELECT a.body FROM cached_records a
      LEFT JOIN saved_locations h ON h.backend_id=json_extract(a.body,'\$.location_id')
           AND h.backend_id <> 0 AND h.is_stub=0
      WHERE a.collection='account' AND json_extract(a.body,'\$.location_id') IS NOT NULL
        ${location == null ? '' : "AND json_extract(a.body,'\$.location_id')=?"}
        AND CASE WHEN h.backend_id IS NULL THEN
          json_type(a.body,'\$.is_off_balance')='false' AND coalesce(json_extract(a.body,'\$.boiler_house_id'),0)<>0
        ELSE (${store.houseOffBalanceSql})=0 AND coalesce(h.boiler_house_id,0)<>0 END
    ''', variables: [if (location != null) Variable.withInt(location)]).get();
    for (final row in accounts) {
      final a = jsonDecode(row.read<String>('body')) as _Row;
      count++;
      final doc = docs[a['id']];
      if (doc != null) documents++;
      for (final s in services) {
        final t = tariffs[(a['location_id'], s)] ?? tariffs[(null, s)];
        final units = switch (t?['unit']) {
          'per_sqm' => amount(a['area']),
          'per_person' => amount(
            doc?['residents_count'] ?? a['residents_count'],
          ),
          _ => 1.0,
        };
        final value = copyPrevious
            ? amount(doc?['charged_$s'])
            : resolveTariffRate(t, month.month) * units;
        if (value > 0) total += (value * 100).round();
      }
    }
    return (accounts: count, documents: documents, estimatedCents: total);
  }

  static bool blocksBilling(String type) =>
      type == operation ||
      OutboxOperationType.isCashierOperation(type) ||
      OutboxOperationType.isMutation(type);

  Future<void> enqueue(
    OfflineOutboxRepository repository,
    OutboxActorScope actor, {
    required bool closing,
    required String title,
    required String snapshot,
    required Map<String, dynamic> body,
  }) async {
    await repository.transaction(() async {
      if (actor.userId <= 0 ||
          actor.organizationId <= 0 ||
          snapshot.isEmpty ||
          await revision() != snapshot) {
        throw StateError('Сначала обновите данные организации.');
      }
      final pending = await repository.getUnsyncedForOrganization(
        actor.organizationId,
        userId: actor.userId,
      );
      final unsent = await store.database.customSelect(
        """SELECT 1 FROM pending_changes WHERE entity_type IN ('account','saved_location')
          AND sync_status NOT IN ('resolved','synced') LIMIT 1""",
      ).get();
      if (unsent.isNotEmpty ||
          pending.any((r) => blocksBilling(r.operationType))) {
        throw StateError(
          'Сначала отправьте предыдущие изменения из очереди синхронизации.',
        );
      }
      await repository.enqueue(
        organizationId: actor.organizationId,
        userId: actor.userId,
        operationType: operation,
        endpoint: closing ? close : charge,
        title: title,
        payload: {
          'body': body,
          'permission': PermissionKey.accountCreate,
          'billing_revision': snapshot,
        },
      );
    });
  }
}
