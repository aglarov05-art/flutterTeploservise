import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/api_models.dart';
import '../database/offline_identity.dart';
import '../utils/app_logger.dart';
import 'permission_service.dart';
import 'secure_storage_service.dart';
import 'user_cache_service.dart';

final offlineAuthVaultProvider = Provider<OfflineAuthVaultService>((ref) {
  final storage = ref.watch(secureStorageServiceProvider);
  return OfflineAuthVaultService(
    read: storage.readSecret,
    write: storage.writeSecret,
    delete: storage.deleteSecret,
  );
});

enum OfflineLoginStatus {
  success,
  noCachedProfile,
  invalidCredentials,
  offlineNotPermitted,
}

class OfflineLoginResult {
  final OfflineLoginStatus status;
  final OfflineAuthVaultEntry? entry;
  final APIUserResponse? user;
  final PermissionSnapshot? permissions;

  const OfflineLoginResult._(
    this.status, {
    this.entry,
    this.user,
    this.permissions,
  });

  factory OfflineLoginResult.success({
    required OfflineAuthVaultEntry entry,
    required APIUserResponse user,
    PermissionSnapshot? permissions,
  }) =>
      OfflineLoginResult._(
        OfflineLoginStatus.success,
        entry: entry,
        user: user,
        permissions: permissions,
      );

  const OfflineLoginResult.noCachedProfile()
      : this._(OfflineLoginStatus.noCachedProfile);

  const OfflineLoginResult.invalidCredentials()
      : this._(OfflineLoginStatus.invalidCredentials);

  const OfflineLoginResult.offlineNotPermitted()
      : this._(OfflineLoginStatus.offlineNotPermitted);
}

class OfflineAuthVaultEntry {
  final String serverBaseUrl;
  final String username;
  final String salt;
  final String passwordHash;
  final String accessToken;
  final String? refreshToken;
  final int? organizationId;
  final String? organizationName;
  final String? organizationFunction;
  final bool isSuperadmin;
  final Map<String, dynamic>? userJson;
  final Map<String, dynamic>? permissionsJson;
  final String updatedAt;

  const OfflineAuthVaultEntry({
    required this.serverBaseUrl,
    required this.username,
    required this.salt,
    required this.passwordHash,
    required this.accessToken,
    this.refreshToken,
    this.organizationId,
    this.organizationName,
    this.organizationFunction,
    this.isSuperadmin = false,
    this.userJson,
    this.permissionsJson,
    required this.updatedAt,
  });

  OfflineAuthVaultEntry copyWith({
    String? salt,
    String? passwordHash,
    String? accessToken,
    String? refreshToken,
    int? organizationId,
    String? organizationName,
    String? organizationFunction,
    bool? isSuperadmin,
    Map<String, dynamic>? userJson,
    Map<String, dynamic>? permissionsJson,
    String? updatedAt,
  }) {
    return OfflineAuthVaultEntry(
      serverBaseUrl: serverBaseUrl,
      username: username,
      salt: salt ?? this.salt,
      passwordHash: passwordHash ?? this.passwordHash,
      accessToken: accessToken ?? this.accessToken,
      refreshToken: refreshToken ?? this.refreshToken,
      organizationId: organizationId ?? this.organizationId,
      organizationName: organizationName ?? this.organizationName,
      organizationFunction: organizationFunction ?? this.organizationFunction,
      isSuperadmin: isSuperadmin ?? this.isSuperadmin,
      userJson: userJson ?? this.userJson,
      permissionsJson: permissionsJson ?? this.permissionsJson,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'serverBaseUrl': serverBaseUrl,
        'username': username,
        'salt': salt,
        'passwordHash': passwordHash,
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'organizationId': organizationId,
        'organizationName': organizationName,
        'organizationFunction': organizationFunction,
        'isSuperadmin': isSuperadmin,
        'userJson': userJson,
        'permissionsJson': permissionsJson,
        'updatedAt': updatedAt,
      };

  factory OfflineAuthVaultEntry.fromJson(Map<String, dynamic> json) {
    return OfflineAuthVaultEntry(
      serverBaseUrl: json['serverBaseUrl'] as String? ?? '',
      username: json['username'] as String? ?? '',
      salt: json['salt'] as String? ?? '',
      passwordHash: json['passwordHash'] as String? ?? '',
      accessToken: json['accessToken'] as String? ?? '',
      refreshToken: json['refreshToken'] as String?,
      organizationId: (json['organizationId'] as num?)?.toInt(),
      organizationName: json['organizationName'] as String?,
      organizationFunction: json['organizationFunction'] as String?,
      isSuperadmin: json['isSuperadmin'] as bool? ?? false,
      userJson: json['userJson'] is Map
          ? Map<String, dynamic>.from(json['userJson'] as Map)
          : null,
      permissionsJson: json['permissionsJson'] is Map
          ? Map<String, dynamic>.from(json['permissionsJson'] as Map)
          : null,
      updatedAt: json['updatedAt'] as String? ?? '',
    );
  }
}

/// Защищённое локальное хранилище верификаторов для офлайн-входа по логину
/// и паролю (Keychain на iOS/macOS, DPAPI на Windows, Keystore на Android).
///
/// Пароль в открытом виде НИКОГДА не сохраняется — хранится только
/// итеративный солёный SHA-256 хэш + профиль и права, подтверждённые сервером.
/// Активному сотруднику доступно чтение по сохранённым правам.
/// Право на автономную запись проверяется отдельно.
class OfflineAuthVaultService {
  static const _vaultKey = 'offline_auth_vault_v1';
  static const _activeKeyStorageKey = 'offline_auth_vault_active_key_v1';
  static const _hashIterations = 2000;

  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;
  final Future<void> Function(String key) _delete;

  OfflineAuthVaultService({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    required Future<void> Function(String key) delete,
  })  : _read = read,
        _write = write,
        _delete = delete;

  static String normalizeServerUrl(String url) =>
      url.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');

  static String entryKey(String serverBaseUrl, String username) =>
      '${normalizeServerUrl(serverBaseUrl)}|${username.trim().toLowerCase()}';

  static String _generateSalt() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes);
  }

  static String hashPassword(String password, String salt) {
    final saltBytes = utf8.encode(salt);
    final pwdBytes = utf8.encode(password);
    List<int> digest = sha256.convert([...saltBytes, 0x3A, ...pwdBytes]).bytes;
    for (var i = 1; i < _hashIterations; i++) {
      digest = sha256.convert([...digest, ...saltBytes, ...pwdBytes]).bytes;
    }
    return base64UrlEncode(digest);
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<Map<String, OfflineAuthVaultEntry>> _loadAll() async {
    try {
      final raw = await _read(_vaultKey);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final result = <String, OfflineAuthVaultEntry>{};
      for (final e in decoded.entries) {
        if (e.value is Map) {
          result[e.key.toString()] = OfflineAuthVaultEntry.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
      return result;
    } catch (e) {
      logDebug('⚠️ [OfflineAuthVault] read failed: $e');
      return {};
    }
  }

  Future<void> _saveAll(Map<String, OfflineAuthVaultEntry> entries) async {
    try {
      final map = entries.map((k, v) => MapEntry(k, v.toJson()));
      await _write(_vaultKey, jsonEncode(map));
    } catch (e) {
      logDebug('⚠️ [OfflineAuthVault] write failed: $e');
    }
  }

  Future<void> _changes = Future.value();

  Future<void> _serialize(Future<void> Function() action) {
    final next = _changes.then((_) => action());
    _changes = next.catchError((Object _) {});
    return next;
  }

  /// Сохраняет (или обновляет) запись после успешного онлайн-входа.
  Future<void> saveOnlineLogin({
    required String serverBaseUrl,
    required String username,
    required String password,
    required String accessToken,
    String? refreshToken,
    int? organizationId,
    String? organizationName,
    String? organizationFunction,
    bool isSuperadmin = false,
  }) => _serialize(() async {
    final key = entryKey(serverBaseUrl, username);
    final entries = await _loadAll();
    final previous = entries[key];
    final subject = OfflineIdentityNotifier.subject(accessToken);
    final existing = previous != null && previous.organizationId == organizationId &&
        (previous.accessToken == accessToken || (subject != null &&
            OfflineIdentityNotifier.subject(previous.accessToken) == subject)) ? previous : null;
    final salt = _generateSalt();
    final pwdHash = hashPassword(password, salt);

    entries[key] = OfflineAuthVaultEntry(
      serverBaseUrl: normalizeServerUrl(serverBaseUrl),
      username: username.trim(),
      salt: salt,
      passwordHash: pwdHash,
      accessToken: accessToken,
      refreshToken: refreshToken ?? existing?.refreshToken,
      organizationId: organizationId,
      organizationName: organizationName ?? existing?.organizationName,
      organizationFunction:
          organizationFunction ?? existing?.organizationFunction,
      isSuperadmin: isSuperadmin,
      userJson: existing?.userJson,
      permissionsJson: existing?.permissionsJson,
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    await _saveAll(entries);
    await _write(_activeKeyStorageKey, key);
  });

  /// Обновляет профиль пользователя (включая `can_edit_offline`, `is_active`,
  /// `is_blocked`, роль) в активной записи vault после свежего `GET /users/me`.
  Future<void> updateUserProfile({
    required String serverBaseUrl,
    required APIUserResponse user,
  }) => _serialize(() async {
    final key = entryKey(serverBaseUrl, user.username);
    final entries = await _loadAll();
    final existing = entries[key];
    if (existing == null) return;
    // Логин мог перейти новому сотруднику до ответа старого /users/me.
    final subject = OfflineIdentityNotifier.subject(existing.accessToken);
    if (subject != null && user.id != subject) return;
    entries[key] = existing.copyWith(
      organizationName: user.organizationName ?? existing.organizationName,
      organizationFunction:
          user.organizationFunction ?? existing.organizationFunction,
      userJson: user.toJson(),
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    await _saveAll(entries);
    await _write(_activeKeyStorageKey, key);
  });

  /// Обновляет снимок прав активного пользователя в vault.
  Future<void> updatePermissions(PermissionSnapshot snapshot) => _serialize(() async {
    if (!snapshot.isLoaded) return;
    final activeKey = await _read(_activeKeyStorageKey);
    if (activeKey == null || activeKey.isEmpty) return;
    final entries = await _loadAll();
    final existing = entries[activeKey];
    if (existing == null) return;
    entries[activeKey] = existing.copyWith(
      permissionsJson: {
        'permissions': snapshot.permissions,
        'version': snapshot.version,
        'isAdmin': snapshot.isAdmin,
      },
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    await _saveAll(entries);
  });

  /// Обновляет токены в активной записи vault (после silent refresh).
  Future<void> updateTokens({
    required String accessToken,
    String? refreshToken,
  }) => _serialize(() async {
    final activeKey = await _read(_activeKeyStorageKey);
    if (activeKey == null || activeKey.isEmpty) return;
    final entries = await _loadAll();
    final existing = entries[activeKey];
    if (existing == null) return;
    final subject = OfflineIdentityNotifier.subject(existing.accessToken);
    if (subject != null && OfflineIdentityNotifier.subject(accessToken) != subject) {
      return;
    }
    entries[activeKey] = existing.copyWith(
      accessToken: accessToken,
      refreshToken: refreshToken ?? existing.refreshToken,
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    await _saveAll(entries);
  });

  /// Удаляет запись активного пользователя (например, при force_logout / блокировке).
  Future<void> removeActiveEntry() => _serialize(() async {
    final activeKey = await _read(_activeKeyStorageKey);
    if (activeKey == null || activeKey.isEmpty) return;
    final entries = await _loadAll();
    if (entries.remove(activeKey) != null) {
      await _saveAll(entries);
    }
    await _delete(_activeKeyStorageKey);
  });

  /// Проверяет логин и пароль без интернета по сохранённому vault.
  Future<OfflineLoginResult> verifyOfflineLogin({
    required String serverBaseUrl,
    required String username,
    required String password,
  }) async {
    final key = entryKey(serverBaseUrl, username);
    final entries = await _loadAll();
    final entry = entries[key];
    if (entry == null || entry.salt.isEmpty || entry.passwordHash.isEmpty) {
      return const OfflineLoginResult.noCachedProfile();
    }

    final candidateHash = hashPassword(password, entry.salt);
    if (!_constantTimeEquals(candidateHash, entry.passwordHash)) {
      return const OfflineLoginResult.invalidCredentials();
    }

    APIUserResponse? user;
    if (entry.userJson != null) {
      try {
        user = APIUserResponse.fromJson(entry.userJson!);
      } catch (e) {
        logDebug('⚠️ [OfflineAuthVault] invalid userJson: $e');
      }
    }

    final subject = OfflineIdentityNotifier.subject(entry.accessToken);
    if (user != null &&
        (user.username.trim().toLowerCase() != username.trim().toLowerCase() ||
            (subject != null && user.id != subject))) {
      user = null;
    }

    if (user == null) {
      return const OfflineLoginResult.noCachedProfile();
    }

    if (!UserCacheService.canUseOfflineRead(user) || (user.organizationId != null && user.organizationId != entry.organizationId)) {
      return const OfflineLoginResult.offlineNotPermitted();
    }

    PermissionSnapshot? perms;
    final rawPermsMap = entry.permissionsJson;
    if (rawPermsMap != null) {
      final permsData = rawPermsMap['permissions'];
      if (permsData is Map) {
        perms = PermissionSnapshot(
          permissions: permsData.map((k, v) => MapEntry(k.toString(), v == true)),
          version: (rawPermsMap['version'] as num?)?.toInt() ?? 0,
          isLoaded: true,
          isAdmin: rawPermsMap['isAdmin'] as bool? ?? false,
        );
      }
    }

    await _write(_activeKeyStorageKey, key);
    return OfflineLoginResult.success(
      entry: entry,
      user: user,
      permissions: perms,
    );
  }
}
