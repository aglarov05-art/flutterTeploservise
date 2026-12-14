import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/permission_key.dart';
import 'offline_cache_store.dart';
import 'permission_service.dart';

/// Личные черновики не являются исходящими командами. При синхронизации
/// они не попадут ни в outbox, ни в API отправки.
final whatsappDraftsProvider = Provider<WhatsappDrafts?>((ref) {
  final identity = ref.watch(offlineIdentityProvider);
  final rights = ref.watch(permissionStateProvider);
  if (identity.user == null ||
      identity.org == null ||
      !rights.hasPermission(PermissionKey.announcementRead) ||
      !rights.hasPermission(PermissionKey.announcementCreate)) {
    return null;
  }
  final store = ref.watch(offlineCacheStoreProvider);
  if (store.organizationId != identity.org) return null;
  return WhatsappDrafts._(store, identity.folder);
});

typedef WhatsappDraft = ({String title, String message});

class WhatsappDrafts {
  WhatsappDrafts._(this._store, this._owner);
  final OfflineCacheStore _store;
  final String _owner;
  static const _collection = 'wa_local_draft';

  String _id(int? dialogId) =>
      dialogId == null ? '$_owner:campaign' : '$_owner:reply:$dialogId';

  Future<WhatsappDraft?> read({int? dialogId}) async {
    final data = await _store.getRecord(_collection, _id(dialogId));
    return data == null
        ? null
        : (
            title: data['title'] as String? ?? '',
            message: data['message'] as String? ?? '',
          );
  }

  Future<void> save(String message, {String title = '', int? dialogId}) async {
    if (message.trim().isEmpty) {
      throw const FormatException('Введите текст сообщения');
    }
    await _store.putRecords(_collection, [
      OfflineRecord(_id(dialogId), {
        'title': title.trim(),
        'message': message.trim(),
      }),
    ]);
  }

  Future<void> remove({int? dialogId}) =>
      _store.deleteRecord(_collection, _id(dialogId));

  Future<void> removeSent(String message, {int? dialogId}) async {
    await _store.database.transaction(() async {
      if ((await read(dialogId: dialogId))?.message == message.trim()) {
        await remove(dialogId: dialogId);
      }
    });
  }
}
