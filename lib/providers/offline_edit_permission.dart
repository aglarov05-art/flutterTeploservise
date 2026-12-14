import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/api_models.dart';
import '../services/user_cache_service.dart';
import '../services/user_service.dart';
import 'connectivity_provider.dart';
import 'user_presence_provider.dart';

final canReadOfflineProvider = Provider<bool>((ref) {
  final me = ref.watch(currentUserProvider);
  return UserCacheService.canUseOfflineRead(me.value ?? (me.isLoading ? UserCacheService.current : null));
});

/// Может ли текущий пользователь редактировать данные без интернета.
/// Админы всегда могут. Остальные — только если `canEditOffline == true`.
///
/// Источник — currentUserProvider (GET /users/me + UserCacheService),
/// дополненный мгновенным WS-снимком из usersWithPresenceProvider для текущего user.id.
final canEditOfflineProvider = Provider<bool>((ref) {
  final profile = ref.watch(currentUserProvider);
  final me = profile.value ?? (profile.isLoading ? UserCacheService.current : null);
  if (me == null) return false;
  final users = ref.watch(usersWithPresenceProvider.select((s) => s.users));
  APIUserResponse? liveMe;
  for (final u in users) {
    if (u.id == me.id) {
      liveMe = u;
      break;
    }
  }
  return UserCacheService.hasOfflineAccess(liveMe ?? me);
});

/// Итоговый флаг: может ли пользователь вносить изменения прямо сейчас.
/// - Online → всегда true (сервер доступен)
/// - Offline + canEditOffline → true (offline-режим разрешён)
/// - Offline + !canEditOffline → false (заблокировано)
///
/// Права на конкретное действие (матрица permissions) проверяются отдельно —
/// этот флаг отвечает только на вопрос «можно ли писать при текущей связи».
final writeAccessProvider = Provider<bool>((ref) {
  final isOffline = ref.watch(isOfflineProvider);
  if (!isOffline) return true;
  return ref.watch(canEditOfflineProvider);
});
