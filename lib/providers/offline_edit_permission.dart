import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/user_cache_service.dart';
import '../services/user_service.dart';
import 'connectivity_provider.dart';

/// Может ли текущий пользователь редактировать данные без интернета.
/// Админы всегда могут. Остальные — только если `canEditOffline == true`.
///
/// Источник — currentUserProvider (GET /users/me). Раньше читался
/// authProvider из providers/auth_provider.dart: это был второй провайдер с
/// тем же именем, и он инициализировался лишь как побочный эффект импорта из
/// incident_providers. Пока его состояние пустое, `user == null` → offline
/// запись запрещалась даже админу.
///
/// OFFLINE: currentUserProvider при недоступном сервере отдаёт кэшированный
/// профиль (см. UserCacheService), поэтому флаг доступен и без сети.
/// Логика решения — в [UserCacheService.hasOfflineAccess], чтобы старт
/// приложения без сети (auth_providers) и UI решали одинаково.
final canEditOfflineProvider = Provider<bool>((ref) {
  final user = ref.watch(currentUserProvider).value;
  return UserCacheService.hasOfflineAccess(user);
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
