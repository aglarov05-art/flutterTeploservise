import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/announcement_models.dart';
import 'base_api_service.dart';

class AnnouncementService {
  final Dio _dio;
  AnnouncementService(this._dio);

  Future<StaffAnnouncementsPage> listAnnouncements({
    String tab = 'active',
    String? targetType,
    String? priority,
    String? search,
  }) async {
    final resp = await _dio.get(
      '/announcements',
      queryParameters: {
        'tab': tab,
        if (targetType != null && targetType.isNotEmpty)
          'target_type': targetType,
        if (priority != null && priority.isNotEmpty) 'priority': priority,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
    );
    return StaffAnnouncementsPage.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<StaffAnnouncementItem> createAnnouncement(
    Map<String, dynamic> payload,
  ) async {
    final resp = await _dio.post('/announcements', data: payload);
    return StaffAnnouncementItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<StaffAnnouncementItem> updateAnnouncement(
    int id,
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.put(
      '/announcements/$id',
      data: payload,
      options: (ifUnmodifiedSince != null && ifUnmodifiedSince.isNotEmpty)
          ? Options(headers: {'If-Unmodified-Since': ifUnmodifiedSince})
          : null,
    );
    return StaffAnnouncementItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<void> stopAnnouncement(int id) async {
    await _dio.post('/announcements/$id/stop');
  }

  Future<void> extendAnnouncement(
    int id, {
    int? addHours,
    DateTime? expiresAt,
  }) async {
    await _dio.post(
      '/announcements/$id/extend',
      data: {
        'add_hours': ?addHours,
        if (expiresAt != null) 'expires_at': expiresAt.toUtc().toIso8601String(),
      },
    );
  }

  Future<void> deleteAnnouncement(int id) async {
    await _dio.delete('/announcements/$id');
  }

  Future<AnnouncementViewsPage> getViews(int id) async {
    final resp = await _dio.get('/announcements/$id/views');
    return AnnouncementViewsPage.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  /// Поиск домов своей организации для таргетинга.
  Future<List<Map<String, dynamic>>> fetchLocations() async {
    final resp = await _dio.get('/locations/');
    final raw = resp.data;
    final list = raw is List ? raw : (raw is Map ? (raw['items'] ?? raw['locations'] ?? const []) : const []);
    return (list as List)
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
  }

  /// Поиск лицевых счетов по ЛС / ФИО / адресу для персонального объявления.
  Future<List<Map<String, dynamic>>> searchAccounts(String query) async {
    final resp = await _dio.get(
      '/accounts/',
      queryParameters: {
        if (query.trim().isNotEmpty) 'search': query.trim(),
        'limit': 40,
      },
    );
    final raw = resp.data;
    final list = raw is List ? raw : (raw is Map ? (raw['items'] ?? raw['accounts'] ?? const []) : const []);
    return (list as List)
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
  }
}

final announcementServiceProvider = Provider<AnnouncementService>((ref) {
  return AnnouncementService(ref.watch(dioProvider));
});
