import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'base_api_service.dart';
import 'secure_storage_service.dart';
import 'device_id_service.dart';
import '../models/api_models.dart';
import '../models/organization_models.dart';
import 'tenant_service.dart';
import '../utils/constants.dart';
import '../utils/app_logger.dart';

final authServiceProvider = Provider<AuthService>((ref) {
  final dio = ref.watch(dioProvider);
  final storage = ref.watch(secureStorageServiceProvider);
  final deviceIdService = ref.watch(deviceIdServiceProvider);
  return AuthService(dio, storage, deviceIdService);
});

class AuthService {
  final Dio _dio;
  final SecureStorageService _storage;
  final DeviceIdService _deviceIdService;

  AuthService(this._dio, this._storage, this._deviceIdService);

  Future<APILoginResponse> login(String username, String password) async {
    // КРИТИЧНО (OFFLINE): НЕ удаляем существующие токены ДО ответа сервера!
    // Если сети нет, AuthNotifier перейдёт на офлайн-вход по OfflineAuthVault,
    // не потеряв предыдущую сессию.
    try {
      logDebug('🚀 [AuthService] Attempting login to: ${AppConstants.baseUrl}${AppConstants.login}');
      final response = await _dio.post(
        AppConstants.login,
        data: {
          'username': username,
          'password': password,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
        ),
      );

      logDebug('✅ [AuthService] Login successful for: $username');
      final loginResponse = APILoginResponse.fromJson(response.data);
      
      await _storage.saveAccessToken(loginResponse.accessToken);
      if (loginResponse.refreshToken?.isNotEmpty == true) {
        await _storage.saveRefreshToken(loginResponse.refreshToken!);
      } else {
        await _storage.deleteRefreshToken();
      }

      // MULTI-TENANCY: запоминаем организацию и её функцию ДО первых запросов и до
      // открытия локальной БД — её имя файла зависит от тенанта.
      await TenantService.setOrganization(
        loginResponse.organizationId,
        isSuperadmin: loginResponse.isSuperadmin,
        organizationFunction:
            OrganizationFunction.fromApi(loginResponse.organizationFunction),
      );
      
      // Отправка session event "login" с геолокацией (best-effort, не блокирует вход)
      _sendSessionEventAsync('login', loginResponse.accessToken);
      
      return loginResponse;
    } on DioException catch (e) {
      logDebug('❌ [AuthService] Login failed: ${e.message}');
      if (e.response != null) {
        logDebug('    Status: ${e.response?.statusCode}');
        logDebug('    Data: ${e.response?.data}');
      }
      rethrow;
    } catch (e) {
      logDebug('❌ [AuthService] Unexpected login error: $e');
      rethrow;
    }
  }

  Future<APIUserResponse> getCurrentUser() async {
    final response = await _dio.get(AppConstants.currentUser);
    return APIUserResponse.fromJson(response.data);
  }

  Future<void> logout() async {
    // Отправка session event "logout" ДО удаления токена (синхронно — ждём)
    await _sendSessionEventSync('logout');
    
    try {
      await _dio.post(AppConstants.logout);
    } catch (_) {
      // Ignore logout errors, we clear local state anyway
    } finally {
      // КРИТИЧНО: clearAuthData() вместо clearAll() — НЕ удаляет device_id
      await _storage.clearAuthData();
      // Сбрасываем организацию: следующий вход на этом устройстве может
      // быть под другой компанией, и её кэш не должен смешаться с этим.
      await TenantService.clear();
    }
  }

  // MARK: - Session Events (Login/Logout)

  /// Fire-and-forget session event (для login — не блокирует UI)
  void _sendSessionEventAsync(String event, String session) {
    Future(() async {
      await _doSendSessionEvent(event, session: session);
    });
  }

  /// Синхронный session event (для logout — ждём завершения перед очисткой токена)
  Future<void> _sendSessionEventSync(String event) async {
    await _doSendSessionEvent(event);
  }

  /// Общая логика отправки session event
  Future<void> _doSendSessionEvent(String event, {String? session}) async {
    try {
      final deviceInfo = await _deviceIdService.getDeviceInfo();
      final deviceId = await _deviceIdService.getDeviceId();
      final position = await _deviceIdService.quickLocationFix();
      if (session != null && await _storage.getAccessToken() != session) return;
      
      await _dio.post('/auth/session-event', data: {
        'event': event,
        'latitude': position?.latitude,
        'longitude': position?.longitude,
        'device_id': deviceId,
        ...deviceInfo.toJson(),
      });
      
      logDebug('📋 [AuthService] Session event "$event" sent '
          '(lat: ${position?.latitude ?? "null"}, '
          'lon: ${position?.longitude ?? "null"})');
    } catch (e) {
      logDebug('⚠️ [AuthService] Session event "$event" failed: $e');
      // Best-effort: не прокидываем ошибку — login/logout не должен блокироваться
    }
  }
}
