import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart'
    show InsertMode, Value, BooleanExpressionOperators;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/tenant_service.dart';
import '../utils/constants.dart';
import 'database.dart';

/// The identity is captured before opening Drift. A lazy open must never pick
/// up the next login's tenant. A guest never opens an employee's database.
typedef OfflineIdentity = ({int? org, int? user, String suffix, String folder});

final offlineIdentityProvider =
    NotifierProvider<OfflineIdentityNotifier, OfflineIdentity>(
      OfflineIdentityNotifier.new,
    );

class OfflineIdentityNotifier extends Notifier<OfflineIdentity> {
  static const guest = (
    org: null,
    user: null,
    suffix: '_guest',
    folder: 'guest',
  );

  @override
  OfflineIdentity build() => guest;

  static String attachmentScope = 'guest';
  int _generation = 0;
  void clear() {
    _generation++;
    attachmentScope = 'guest';
    state = guest;
  }

  static int? subject(String token) {
    try {
      final payload = base64Url.normalize(token.split('.')[1]);
      final json = jsonDecode(utf8.decode(base64Url.decode(payload)));
      return int.tryParse('${json['sub']}');
    } catch (_) {
      return null;
    }
  }

  static String serverKey(String baseUrl) => sha256
      .convert(utf8.encode(baseUrl.replaceAll(RegExp(r'/+$'), '')))
      .toString()
      .substring(0, 24);

  Future<void> activate(int? userId) async {
    if (userId == null) return clear();
    final generation = ++_generation;
    final org = TenantService.currentOrganizationId;
    final host = serverKey(AppConstants.baseUrl);
    final folder = '${host}_${org ?? "global"}_$userId';
    final prefs = await SharedPreferences.getInstance();
    // A pre-upgrade file has no server suffix. Only its recorded owner at
    // the original server may retain that filename, including pending changes.
    final legacyKey = 'offline_legacy_owner_${org ?? "global"}';
    var owner = prefs.getInt(legacyKey);
    final originalHost = prefs.getString('offline_legacy_server') == host;
    final migratedKey = 'offline_outbox_copied_$folder';
    final suffix = '_${host}_u$userId';
    if (originalHost && owner != userId && prefs.getBool(migratedKey) != true) {
      owner = await copyLegacyOutbox(
        openSource: () => AppDatabase.scoped(org, ''),
        openDestination: () => AppDatabase.scoped(org, suffix),
        organizationId: org ?? 0,
        userId: userId,
        knownOwner: owner,
      );
      await prefs.setInt(legacyKey, owner);
      if (owner != userId) await prefs.setBool(migratedKey, true);
    }
    if (!ref.mounted || generation != _generation) return;
    final legacy = originalHost && owner == userId;
    attachmentScope = folder;
    state = (
      org: org,
      user: userId,
      suffix: legacy ? '' : suffix,
      folder: folder,
    );
  }

  /// Earlier versions stored multiple employees' cashier queues in one DB.
  /// Leave the source untouched. Repeating after a crash is safe because the
  /// idempotency key is unique and an already replayed row must never regress.
  /// Own both connections. Read a detached snapshot and release the old
  /// database before opening the employee's new file on native and web.
  static Future<int> copyLegacyOutbox({
    required AppDatabase Function() openSource,
    required AppDatabase Function() openDestination,
    required int organizationId,
    required int userId,
    int? knownOwner,
  }) async {
    final source = openSource();
    final int owner;
    final List<OfflineOutboxDb> rows;
    try {
      owner = knownOwner ??
          (await (source.select(source.syncMetadata)
                    ..where((t) => t.syncKey.equals('offline_owner')))
                  .getSingleOrNull())
              ?.lastActionId ??
          -1;
      if (owner == userId) return owner;
      rows = await (source.select(source.offlineOutbox)..where(
            (r) =>
                r.userId.equals(userId) &
                r.organizationId.equals(organizationId) &
                r.status.isNotIn(['synced', 'cancelled']),
          ))
          .get();
    } finally {
      await source.close();
    }
    if (rows.isEmpty) return owner;
    final destination = openDestination();
    try {
      await destination.transaction(() async {
        for (final row in rows) {
          final item = row
              .toCompanion(false)
              .copyWith(
                id: const Value.absent(),
                status: Value(row.status == 'syncing' ? 'pending' : row.status),
              );
          await destination
              .into(destination.offlineOutbox)
              .insert(item, mode: InsertMode.insertOrIgnore);
        }
      });
    } finally {
      await destination.close();
    }
    return owner;
  }
}
