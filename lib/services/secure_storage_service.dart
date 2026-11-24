import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../utils/constants.dart';
import '../utils/app_logger.dart';

const String _deviceIdKey = 'device_unique_id';
const String _matcherDadataApiKey = 'address_matcher_dadata_api_key';
const String _matcherDadataSecretKey = 'address_matcher_dadata_secret_key';
const String _matcherDadataModeKey = 'address_matcher_dadata_mode';
const String _matcherLlmApiKey = 'address_matcher_llm_api_key';
const String _matcherLlmBaseUrlKey = 'address_matcher_llm_base_url';
const String _matcherLlmModelKey = 'address_matcher_llm_model';
const String _matcherMaxCallsKey = 'address_matcher_max_api_calls';

/// Локально сохранённые в Keychain/Keystore ключи и параметры API для модуля «Сравнение адресов».
class AddressMatcherApiCredentials {
  final String dadataApiKey;
  final String dadataSecretKey;
  final String dadataMode; // 'clean' | 'suggest'
  final String llmApiKey;
  final String llmBaseUrl;
  final String llmModel;
  final String maxApiCalls;

  const AddressMatcherApiCredentials({
    this.dadataApiKey = '',
    this.dadataSecretKey = '',
    this.dadataMode = 'clean',
    this.llmApiKey = '',
    this.llmBaseUrl = '',
    this.llmModel = '',
    this.maxApiCalls = '200',
  });

  bool get hasDaDataKey => dadataApiKey.trim().isNotEmpty;
  bool get hasLlmKey => llmApiKey.trim().isNotEmpty;
  bool get hasLlmBaseUrl => llmBaseUrl.trim().isNotEmpty;
  bool get hasLlmModel => llmModel.trim().isNotEmpty;
}

final secureStorageServiceProvider = Provider<SecureStorageService>((ref) {
  return SecureStorageService();
});

class SecureStorageService {
  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
    mOptions: MacOsOptions(accessibility: KeychainAccessibility.first_unlock),
  );

  Future<void> _safeWrite(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } on PlatformException catch (e) {
      logDebug('⚠️ [SecureStorageService] Write failed ($key): ${e.message}.');
    } on MissingPluginException catch (e) {
      logDebug('⚠️ [SecureStorageService] Plugin missing on write ($key): $e');
    }
  }

  Future<String?> _safeRead(String key) async {
    try {
      return await _storage.read(key: key);
    } on PlatformException catch (e) {
      logDebug('⚠️ [SecureStorageService] Read failed ($key): ${e.message}.');
      return null;
    } on MissingPluginException catch (e) {
      logDebug('⚠️ [SecureStorageService] Plugin missing on read ($key): $e');
      return null;
    }
  }

  Future<void> _safeDelete(String key) async {
    try {
      await _storage.delete(key: key);
    } on PlatformException catch (e) {
      logDebug('⚠️ [SecureStorageService] Delete failed ($key): ${e.message}.');
    } on MissingPluginException catch (e) {
      logDebug('⚠️ [SecureStorageService] Plugin missing on delete ($key): $e');
    }
  }

  Future<void> saveAccessToken(String token) async {
    await _safeWrite(AppConstants.accessTokenKey, token);
  }

  Future<String?> getAccessToken() async {
    return await _safeRead(AppConstants.accessTokenKey);
  }

  Future<void> saveRefreshToken(String token) async {
    await _safeWrite(AppConstants.refreshTokenKey, token);
  }

  Future<String?> getRefreshToken() async {
    return await _safeRead(AppConstants.refreshTokenKey);
  }

  /// Очищает только аутентификационные данные (токены).
  /// КРИТИЧНО: НЕ удаляет device_unique_id — он должен переживать logout.
  /// Раньше использовался clearAll() → deleteAll(), который стирал device_id
  /// при каждом logout, генерируя новый UUID при следующем login.
  Future<void> clearAuthData() async {
    await deleteAccessToken();
    await deleteRefreshToken();
  }

  /// Полная очистка хранилища (включая device_id).
  /// Использовать ТОЛЬКО при полном сбросе данных приложения.
  Future<void> clearEverything() async {
    try {
      await _storage.deleteAll();
    } on PlatformException catch (_) {
      // Ignored
    }
  }

  Future<void> deleteAccessToken() async {
    await _safeDelete(AppConstants.accessTokenKey);
  }

  Future<void> deleteRefreshToken() async {
    await _safeDelete(AppConstants.refreshTokenKey);
  }

  Future<void> saveDeviceId(String id) async {
    await _safeWrite(_deviceIdKey, id);
  }

  Future<String?> getDeviceId() async {
    return await _safeRead(_deviceIdKey);
  }

  /// Сохраняет ключи DaData / LLM в защищённое хранилище устройства (Keychain/Keystore).
  /// Переживают закрытие экрана и logout (clearAuthData их не затрагивает).
  Future<void> saveAddressMatcherCredentials(
    AddressMatcherApiCredentials creds,
  ) async {
    Future<void> writeOrDelete(String key, String value) async {
      final v = value.trim();
      if (v.isEmpty) {
        await _safeDelete(key);
      } else {
        await _safeWrite(key, v);
      }
    }

    await Future.wait([
      writeOrDelete(_matcherDadataApiKey, creds.dadataApiKey),
      writeOrDelete(_matcherDadataSecretKey, creds.dadataSecretKey),
      writeOrDelete(_matcherDadataModeKey, creds.dadataMode),
      writeOrDelete(_matcherLlmApiKey, creds.llmApiKey),
      writeOrDelete(_matcherLlmBaseUrlKey, creds.llmBaseUrl),
      writeOrDelete(_matcherLlmModelKey, creds.llmModel),
      writeOrDelete(_matcherMaxCallsKey, creds.maxApiCalls),
    ]);
  }

  Future<AddressMatcherApiCredentials> getAddressMatcherCredentials() async {
    final values = await Future.wait([
      _safeRead(_matcherDadataApiKey),
      _safeRead(_matcherDadataSecretKey),
      _safeRead(_matcherDadataModeKey),
      _safeRead(_matcherLlmApiKey),
      _safeRead(_matcherLlmBaseUrlKey),
      _safeRead(_matcherLlmModelKey),
      _safeRead(_matcherMaxCallsKey),
    ]);
    final mode = values[2];
    return AddressMatcherApiCredentials(
      dadataApiKey: values[0] ?? '',
      dadataSecretKey: values[1] ?? '',
      dadataMode: (mode == 'clean' || mode == 'suggest') ? mode! : 'clean',
      llmApiKey: values[3] ?? '',
      llmBaseUrl: values[4] ?? '',
      llmModel: values[5] ?? '',
      maxApiCalls: (values[6]?.isNotEmpty ?? false) ? values[6]! : '200',
    );
  }

  /// Сохраняет только DaData-настройки (API Token, Secret Key, режим, лимит) в Keychain/Keystore.
  Future<void> saveAddressMatcherDaDataCredentials({
    required String dadataApiKey,
    required String dadataSecretKey,
    required String dadataMode,
    required String maxApiCalls,
  }) async {
    Future<void> writeOrDelete(String key, String value) async {
      final v = value.trim();
      if (v.isEmpty) {
        await _safeDelete(key);
      } else {
        await _safeWrite(key, v);
      }
    }

    await Future.wait([
      writeOrDelete(_matcherDadataApiKey, dadataApiKey),
      writeOrDelete(_matcherDadataSecretKey, dadataSecretKey),
      writeOrDelete(_matcherDadataModeKey, dadataMode),
      writeOrDelete(_matcherMaxCallsKey, maxApiCalls),
    ]);
  }

  /// Удаляет только сохранённые ключи DaData с устройства (не трогая LLM).
  Future<void> clearAddressMatcherDaDataKeys() async {
    await Future.wait([
      _safeDelete(_matcherDadataApiKey),
      _safeDelete(_matcherDadataSecretKey),
    ]);
  }

  /// Сохраняет только LLM-настройки (API-ключ, URL и модель) в Keychain/Keystore.
  Future<void> saveAddressMatcherLlmCredentials({
    required String llmApiKey,
    required String llmBaseUrl,
    required String llmModel,
  }) async {
    Future<void> writeOrDelete(String key, String value) async {
      final v = value.trim();
      if (v.isEmpty) {
        await _safeDelete(key);
      } else {
        await _safeWrite(key, v);
      }
    }

    await Future.wait([
      writeOrDelete(_matcherLlmApiKey, llmApiKey),
      writeOrDelete(_matcherLlmBaseUrlKey, llmBaseUrl),
      writeOrDelete(_matcherLlmModelKey, llmModel),
    ]);
  }

  /// Удаляет только сохранённый LLM API-ключ с устройства (не трогая DaData).
  Future<void> clearAddressMatcherLlmKey() async {
    await _safeDelete(_matcherLlmApiKey);
  }

  Future<void> clearAddressMatcherCredentials() async {
    await Future.wait([
      _safeDelete(_matcherDadataApiKey),
      _safeDelete(_matcherDadataSecretKey),
      _safeDelete(_matcherDadataModeKey),
      _safeDelete(_matcherLlmApiKey),
      _safeDelete(_matcherLlmBaseUrlKey),
      _safeDelete(_matcherLlmModelKey),
      _safeDelete(_matcherMaxCallsKey),
    ]);
  }
}
