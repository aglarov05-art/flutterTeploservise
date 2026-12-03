import 'dart:async';
import 'dart:developer' as dev;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/api_models.dart';
import '../services/avatar_cache_service.dart';
import '../services/background_process_gate.dart';
import '../services/offline_auth_vault_service.dart';
import '../services/realtime_service.dart';
import '../services/tenant_service.dart';
import '../services/user_cache_service.dart';
import '../services/user_service.dart';
import '../utils/constants.dart';
import 'connectivity_provider.dart';

/// ─────────────────────────────────────────────────
/// Presence data for a single user
/// ─────────────────────────────────────────────────
class UserPresence {
  final bool isOnline;
  final DateTime? lastSeen;
  final double? lastLatitude;
  final double? lastLongitude;

  const UserPresence({this.isOnline = false, this.lastSeen, this.lastLatitude, this.lastLongitude});

  UserPresence copyWith({bool? isOnline, DateTime? lastSeen, double? lastLatitude, double? lastLongitude}) {
    return UserPresence(
      isOnline: isOnline ?? this.isOnline,
      lastSeen: lastSeen ?? this.lastSeen,
      lastLatitude: lastLatitude ?? this.lastLatitude,
      lastLongitude: lastLongitude ?? this.lastLongitude,
    );
  }

  bool get hasLocation => (lastLatitude ?? 0) != 0 || (lastLongitude ?? 0) != 0;
}

/// ─────────────────────────────────────────────────
/// State: holds all users + their real-time presence
/// ─────────────────────────────────────────────────
class UsersState {
  final List<APIUserResponse> users;
  final Map<int, UserPresence> presence; // userId → presence
  final bool isLoading;
  final String? error;

  const UsersState({
    this.users = const [],
    this.presence = const {},
    this.isLoading = true,
    this.error,
  });

  UsersState copyWith({
    List<APIUserResponse>? users,
    Map<int, UserPresence>? presence,
    bool? isLoading,
    String? error,
  }) {
    return UsersState(
      users: users ?? this.users,
      presence: presence ?? this.presence,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }

  /// Get presence for a user (falls back to API data if not tracked)
  bool isUserOnline(int userId) {
    if (presence.containsKey(userId)) {
      return presence[userId]!.isOnline;
    }
    // Fallback to API response data
    final user = users.cast<APIUserResponse?>().firstWhere(
      (u) => u?.id == userId,
      orElse: () => null,
    );
    return user?.isOnline == true;
  }

  /// Get last seen for a user
  DateTime? lastSeenFor(int userId) {
    if (presence.containsKey(userId)) {
      return presence[userId]!.lastSeen;
    }
    // Fallback to API response data
    final user = users.cast<APIUserResponse?>().firstWhere(
      (u) => u?.id == userId,
      orElse: () => null,
    );
    if (user?.lastLoginAt != null) {
      try {
        return DateTime.parse(user!.lastLoginAt!);
      } catch (_) {}
    }
    return null;
  }

  /// Get last latitude for a user
  double? lastLatFor(int userId) {
    if (presence.containsKey(userId) && presence[userId]!.lastLatitude != null) {
      return presence[userId]!.lastLatitude;
    }
    final user = users.cast<APIUserResponse?>().firstWhere(
      (u) => u?.id == userId,
      orElse: () => null,
    );
    return user?.lastLatitude;
  }

  /// Get last longitude for a user
  double? lastLngFor(int userId) {
    if (presence.containsKey(userId) && presence[userId]!.lastLongitude != null) {
      return presence[userId]!.lastLongitude;
    }
    final user = users.cast<APIUserResponse?>().firstWhere(
      (u) => u?.id == userId,
      orElse: () => null,
    );
    return user?.lastLongitude;
  }

  /// Check if user has a known location
  bool hasLocationFor(int userId) {
    final lat = lastLatFor(userId) ?? 0;
    final lng = lastLngFor(userId) ?? 0;
    return lat != 0 || lng != 0;
  }
}

/// ─────────────────────────────────────────────────
/// Provider
/// ─────────────────────────────────────────────────
final usersWithPresenceProvider = NotifierProvider<UsersNotifier, UsersState>(
  UsersNotifier.new,
);

/// ─────────────────────────────────────────────────
/// Notifier: manages user list + WebSocket presence
/// ─────────────────────────────────────────────────
class UsersNotifier extends Notifier<UsersState> {
  StreamSubscription<Map<String, dynamic>>? _wsSubscription;
  StreamSubscription<void>? _reconnectSubscription;

  @override
  UsersState build() {
    // КРИТИЧНО: следим за сменой организации и userService (смена сервера).
    // Без этого при перелогине в другую организацию таблица пользователей
    // продолжала показывать старых сотрудников до ручного pull-to-refresh.
    final orgId = ref.watch(currentOrganizationProvider);
    ref.watch(userServiceProvider);

    // Clean up subscriptions when provider is disposed or rebuilt on org switch
    ref.onDispose(() {
      _wsSubscription?.cancel();
      _reconnectSubscription?.cancel();
      _wsSubscription = null;
      _reconnectSubscription = null;
    });

    // На разлогиненной сессии (orgId == null и нет организации) всё равно
    // не держим старых пользователей: при входе orgId обновится и build() перезапустится.
    if (orgId == null && TenantService.currentOrganizationId == null) {
      return const UsersState(isLoading: false);
    }

    // IMPORTANT: Defer async work to after build() completes.
    // Setting state during synchronous build() execution causes silent failures.
    Future.microtask(() {
      if (!ref.mounted) return;
      _init();
    });

    return const UsersState(); // isLoading: true by default
  }

  Future<void> _init() async {
    try {
      await loadUsers();
      if (!ref.mounted) return;
      _subscribeToWebSocket();
    } catch (e, st) {
      if (!ref.mounted) return;
      dev.log('UsersNotifier: _init() FAILED: $e\n$st', name: 'PRESENCE');
      state = state.copyWith(
        isLoading: false,
        error: 'Ошибка инициализации: $e',
      );
    }
  }

  /// Load all users from API
  Future<void> loadUsers() async {
    if (!ref.mounted) return;
    final requestedOrg = TenantService.currentOrganizationId;
    state = state.copyWith(isLoading: true, error: null);
    try {
      final userService = ref.read(userServiceProvider);
      final users = await userService.getAllUsers();
      if (!ref.mounted || TenantService.currentOrganizationId != requestedOrg) {
        return;
      }

      // Initialize presence from API data
      final presenceMap = <int, UserPresence>{};
      for (final user in users) {
        DateTime? lastSeen;
        if (user.lastLoginAt != null) {
          try {
            lastSeen = DateTime.parse(user.lastLoginAt!);
          } catch (_) {}
        }
        presenceMap[user.id] = UserPresence(
          isOnline: user.isOnline == true,
          lastSeen: lastSeen,
          lastLatitude: user.lastLatitude,
          lastLongitude: user.lastLongitude,
        );
      }

      // Подгружаем свежие координаты активных сотрудников за 12 ч (GET /users/active)
      // только при живой связи и открытом BackgroundProcessGate.
      try {
        final isOffline = ref.read(isOfflineProvider);
        final allowed = ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed;
        if (!isOffline && allowed) {
          final activeLocs = await userService.getActiveUserLocations();
          if (!ref.mounted || TenantService.currentOrganizationId != requestedOrg) {
            return;
          }
          for (final loc in activeLocs) {
            final uid = int.tryParse(loc['user_id']?.toString() ?? '');
            final lat = (loc['latitude'] as num?)?.toDouble();
            final lng = (loc['longitude'] as num?)?.toDouble();
            if (uid == null || lat == null || lng == null) continue;
            DateTime? ts;
            final tsRaw = loc['timestamp']?.toString();
            if (tsRaw != null) {
              try {
                ts = DateTime.parse(tsRaw);
              } catch (_) {}
            }
            final prev = presenceMap[uid];
            presenceMap[uid] = UserPresence(
              isOnline: prev?.isOnline ?? false,
              lastSeen: ts ?? prev?.lastSeen,
              lastLatitude: lat,
              lastLongitude: lng,
            );
          }
        }
      } catch (_) {}

      if (!ref.mounted || TenantService.currentOrganizationId != requestedOrg) {
        return;
      }

      state = state.copyWith(
        users: users,
        presence: presenceMap,
        isLoading: false,
      );
      dev.log('UsersNotifier: Loaded ${users.length} users', name: 'PRESENCE');
    } catch (e) {
      if (!ref.mounted || TenantService.currentOrganizationId != requestedOrg) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        error: 'Ошибка загрузки пользователей: $e',
      );
      dev.log('UsersNotifier: Error loading users: $e', name: 'PRESENCE');
    }
  }

  /// Subscribe to WebSocket events
  void _subscribeToWebSocket() {
    final realtimeService = ref.read(realtimeServiceProvider);
    _wsSubscription = realtimeService.messages.listen(_handleWsMessage);
    _reconnectSubscription = realtimeService.onReconnect.listen((_) {
      if (!ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed) return;
      dev.log('UsersNotifier: WebSocket reconnected, reloading users', name: 'PRESENCE');
      loadUsers();
    });
  }

  void _handleWsMessage(Map<String, dynamic> message) {
    final data = message['data'] as Map<String, dynamic>?;
    final eventOrgId = message['organization_id'] ?? data?['organization_id'];
    if (!TenantService.belongsToCurrentOrg(eventOrgId)) return;

    final type = message['type'] as String?;

    // Handle presence events
    if (type == 'presence') {
      _handlePresenceEvent(message);
      return;
    }

    // КРИТИЧНО: Обработка presence_snapshot — бэкенд отправляет при подключении/переподключении
    // полный снимок онлайн-статусов всех пользователей. Без этого Flutter использует
    // устаревшие данные до прихода индивидуальных presence events.
    if (type == 'presence_snapshot') {
      _handlePresenceSnapshot(message);
      return;
    }

    if (type == 'user_location') {
      final data = message['data'] as Map<String, dynamic>?;
      if (data != null) {
        final uid = int.tryParse(data['user_id']?.toString() ?? '');
        final lat = (data['latitude'] as num?)?.toDouble();
        final lng = (data['longitude'] as num?)?.toDouble();
        if (uid != null && lat != null && lng != null) {
          DateTime? ts;
          final tsRaw = data['timestamp']?.toString();
          if (tsRaw != null) {
            try {
              ts = DateTime.parse(tsRaw);
            } catch (_) {}
          }
          updateUserLocation(uid, lat, lng, timestamp: ts);
        }
      }
      return;
    }

    // Handle user entity updates (action_sync with entity_type=user)
    if (type == 'action_sync') {
      final data = message['data'] as Map<String, dynamic>?;
      if (data != null && data['entity_type'] == 'user') {
        _handleUserUpdate(data);
      }
    }
  }

  /// Handle real-time presence event
  void _handlePresenceEvent(Map<String, dynamic> message) {
    final data = message['data'] as Map<String, dynamic>?;
    if (data == null) return;

    final userId = data['user_id'] as int?;
    final isOnline = data['is_online'] as bool?;
    final lastSeenStr = data['last_seen'] as String?;
    final lastLat = (data['last_latitude'] as num?)?.toDouble();
    final lastLng = (data['last_longitude'] as num?)?.toDouble();

    if (userId == null || isOnline == null) return;

    DateTime? lastSeen;
    if (lastSeenStr != null) {
      try {
        lastSeen = DateTime.parse(lastSeenStr);
      } catch (_) {}
    }

    dev.log(
      'UsersNotifier: PRESENCE update: user=$userId, online=$isOnline, lastSeen=$lastSeenStr, lat=$lastLat, lng=$lastLng',
      name: 'PRESENCE',
    );

    // Update presence map
    final existing = state.presence[userId];
    final newPresence = Map<int, UserPresence>.from(state.presence);
    newPresence[userId] = UserPresence(
      isOnline: isOnline,
      lastSeen: lastSeen ?? existing?.lastSeen,
      lastLatitude: lastLat ?? existing?.lastLatitude,
      lastLongitude: lastLng ?? existing?.lastLongitude,
    );

    state = state.copyWith(presence: newPresence);
  }

  /// Handle full presence snapshot (sent by backend on connect/reconnect)
  /// Format: {"type": "presence_snapshot", "data": {"users": [{"user_id": 1, "is_online": true, ...}, ...]}}
  void _handlePresenceSnapshot(Map<String, dynamic> message) {
    final data = message['data'] as Map<String, dynamic>?;
    if (data == null) return;

    final users = data['users'] as List<dynamic>?;
    if (users == null || users.isEmpty) return;

    final newPresence = Map<int, UserPresence>.from(state.presence);
    int onlineCount = 0;

    for (final userEntry in users) {
      if (userEntry is! Map<String, dynamic>) continue;

      final userId = userEntry['user_id'] as int?;
      final isOnline = userEntry['is_online'] as bool?;
      if (userId == null || isOnline == null) continue;

      final lastSeenStr = userEntry['last_seen'] as String?;
      final lastLat = (userEntry['last_latitude'] as num?)?.toDouble();
      final lastLng = (userEntry['last_longitude'] as num?)?.toDouble();

      DateTime? lastSeen;
      if (lastSeenStr != null) {
        try {
          lastSeen = DateTime.parse(lastSeenStr);
        } catch (_) {}
      }

      final existing = newPresence[userId];
      newPresence[userId] = UserPresence(
        isOnline: isOnline,
        lastSeen: lastSeen ?? existing?.lastSeen,
        lastLatitude: lastLat ?? existing?.lastLatitude,
        lastLongitude: lastLng ?? existing?.lastLongitude,
      );

      if (isOnline) onlineCount++;
    }

    state = state.copyWith(presence: newPresence);
    dev.log(
      'UsersNotifier: PRESENCE SNAPSHOT applied: ${users.length} users, $onlineCount online',
      name: 'PRESENCE',
    );
  }

  /// Handle user entity update (is_active, is_blocked, delete changes)
  void _handleUserUpdate(Map<String, dynamic> data) {
    final actionType = data['action_type']?.toString().toLowerCase();
    final entityData = data['entity_data'] as Map<String, dynamic>?;

    // Удаление обрабатываем даже если сервер не прислал полный entity_data
    if (actionType == 'delete' || actionType == 'self_delete') {
      final rawId = entityData?['id'] ?? data['entity_id'];
      final userId = rawId is int ? rawId : int.tryParse(rawId?.toString() ?? '');
      if (userId == null) return;
      final newUsers = state.users.where((u) => u.id != userId).toList();
      final newPresence = Map<int, UserPresence>.from(state.presence)..remove(userId);
      state = state.copyWith(users: newUsers, presence: newPresence);
      return;
    }

    if (entityData == null) return;

    try {
      final updatedUser = APIUserResponse.fromJson(entityData);
      final userId = updatedUser.id;

      dev.log(
        'UsersNotifier: USER $actionType: id=$userId, active=${updatedUser.isActive}, blocked=${updatedUser.isBlocked}',
        name: 'PRESENCE',
      );

      // Update or insert user in list
      APIUserResponse? previousUser;
      for (final u in state.users) {
        if (u.id == userId) {
          previousUser = u;
          break;
        }
      }
      final List<APIUserResponse> newUsers;
      if (previousUser != null) {
        newUsers = state.users.map((u) => u.id == userId ? updatedUser : u).toList();
      } else {
        newUsers = [...state.users, updatedUser];
      }

      // Сбрасываем кэш аватарки при смене avatar_url (для любого сотрудника)
      if (previousUser?.avatarUrl != updatedUser.avatarUrl) {
        final avatarCache = ref.read(avatarCacheServiceProvider);
        if (previousUser?.avatarUrl != null && previousUser!.avatarUrl!.isNotEmpty) {
          avatarCache.invalidateAvatar(previousUser.avatarUrl!).ignore();
        }
        if (updatedUser.avatarUrl != null && updatedUser.avatarUrl!.isNotEmpty) {
          avatarCache.invalidateAvatar(updatedUser.avatarUrl!).ignore();
        }
      }

      // Если обновился текущий пользователь — синхронизируем UserCacheService,
      // OfflineAuthVault и currentUserProvider (а значит и canEditOfflineProvider).
      final myId = ref.read(currentUserIdProvider);
      if (myId != null && myId == userId) {
        UserCacheService.saveUser(updatedUser).ignore();
        ref
            .read(offlineAuthVaultProvider)
            .updateUserProfile(
              serverBaseUrl: AppConstants.baseUrl,
              user: updatedUser,
            )
            .ignore();
        ref.invalidate(currentUserProvider);
      }

      // Also update presence from entity_data (сохраняем накопленные GPS-координаты)
      final changes = data['changes'] as Map<String, dynamic>?;
      final newPresence = Map<int, UserPresence>.from(state.presence);

      if (changes != null) {
        final isOnline = changes['is_online'] as bool?;
        final lastLoginAt = changes['last_login_at'] as String?;

        if (isOnline != null || lastLoginAt != null) {
          DateTime? lastSeen;
          if (lastLoginAt != null) {
            try {
              lastSeen = DateTime.parse(lastLoginAt);
            } catch (_) {}
          }

          final prevPresence = newPresence[userId];
          newPresence[userId] = UserPresence(
            isOnline: isOnline ?? prevPresence?.isOnline ?? false,
            lastSeen: lastSeen ?? prevPresence?.lastSeen,
            lastLatitude: prevPresence?.lastLatitude,
            lastLongitude: prevPresence?.lastLongitude,
          );
        }
      }

      state = state.copyWith(users: newUsers, presence: newPresence);
    } catch (e) {
      dev.log('UsersNotifier: Error parsing user update: $e', name: 'PRESENCE');
    }
  }

  /// Точечно обновить координаты пользователя (например, после GET /users/{id}/latest-location).
  void updateUserLocation(int userId, double lat, double lng, {DateTime? timestamp}) {
    final existing = state.presence[userId];
    final newPresence = Map<int, UserPresence>.from(state.presence);
    newPresence[userId] = UserPresence(
      isOnline: existing?.isOnline ?? false,
      lastSeen: timestamp ?? existing?.lastSeen,
      lastLatitude: lat,
      lastLongitude: lng,
    );
    state = state.copyWith(presence: newPresence);
  }

  /// Force refresh from API
  Future<void> refresh() => loadUsers();

  /// Toggle user active/deactive status via API
  Future<bool> toggleUserActive(int userId, bool activate) async {
    try {
      final userService = ref.read(userServiceProvider);
      if (activate) {
        await userService.activateUser(userId);
      } else {
        await userService.deactivateUser(userId);
      }

      // Optimistic update: update local state immediately
      // (The WebSocket event will also arrive and reinforce this)
      final newUsers = state.users.map((u) {
        if (u.id == userId) {
          // Create a modified copy via JSON round-trip since APIUserResponse is immutable
          final json = u.toJson();
          json['is_active'] = activate;
          return APIUserResponse.fromJson(json);
        }
        return u;
      }).toList();

      final newPresence = Map<int, UserPresence>.from(state.presence);
      if (!activate) {
        // User deactivated → they'll be force-disconnected → mark offline (preserving GPS)
        final prevPresence = newPresence[userId];
        newPresence[userId] = UserPresence(
          isOnline: false,
          lastSeen: DateTime.now(),
          lastLatitude: prevPresence?.lastLatitude,
          lastLongitude: prevPresence?.lastLongitude,
        );
      }

      state = state.copyWith(users: newUsers, presence: newPresence);

      dev.log('UsersNotifier: toggled user $userId active=$activate', name: 'PRESENCE');
      return true;
    } catch (e) {
      dev.log('UsersNotifier: Failed to toggle user $userId: $e', name: 'PRESENCE');
      return false;
    }
  }
}
