import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class SavedCredential {
  final String serverId;
  final String serverName;
  final String username;
  final String password;

  String get displayLabel => '$username @ $serverName';

  const SavedCredential({
    required this.serverId,
    required this.serverName,
    required this.username,
    required this.password,
  });

  Map<String, dynamic> toJson() => {
        'serverId': serverId,
        'serverName': serverName,
        'username': username,
        'password': password,
      };

  factory SavedCredential.fromJson(Map<String, dynamic> json) =>
      SavedCredential(
        serverId: json['serverId'] as String,
        serverName: json['serverName'] as String,
        username: json['username'] as String,
        password: json['password'] as String,
      );
}

class SavedCredentialsService {
  static const _storageKey = 'saved_credentials';

  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
    mOptions: MacOsOptions(accessibility: KeychainAccessibility.first_unlock),
  );

  Future<List<SavedCredential>> getAll() async {
    final raw = await _storage.read(key: _storageKey);
    if (raw == null || raw.isEmpty) return [];
    final list = jsonDecode(raw) as List;
    return list
        .map((e) => SavedCredential.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> save(SavedCredential cred) async {
    final all = await getAll();
    final idx = all.indexWhere(
        (c) => c.serverId == cred.serverId && c.username == cred.username);
    if (idx >= 0) {
      all[idx] = cred;
    } else {
      all.add(cred);
    }
    await _write(all);
  }

  Future<void> delete(String serverId, String username) async {
    final all = await getAll();
    all.removeWhere(
        (c) => c.serverId == serverId && c.username == username);
    await _write(all);
  }

  Future<void> deleteAll() async {
    await _storage.delete(key: _storageKey);
  }

  Future<SavedCredential?> find(String serverId, String username) async {
    final all = await getAll();
    for (final c in all) {
      if (c.serverId == serverId && c.username == username) return c;
    }
    return null;
  }

  Future<void> _write(List<SavedCredential> list) async {
    final json = jsonEncode(list.map((e) => e.toJson()).toList());
    await _storage.write(key: _storageKey, value: json);
  }
}

final savedCredentialsServiceProvider =
    Provider<SavedCredentialsService>((ref) => SavedCredentialsService());
