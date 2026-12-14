import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../utils/offline_write.dart';
import 'base_api_service.dart';
import 'realtime_event_bus.dart';
import 'tenant_service.dart';

/// Исполнитель ГИС ЖКХ — от кого уходит ответ на обращение.
///
/// В шаблон уезжает только [gisGuid] (колонка E листа «Ответы на
/// обращения»); остальное нужно, чтобы выбрать человека в списке, а не
/// сверять 36 символов вручную.
class GisExecutor {
  final int id;
  final String gisGuid;
  final String fullName;
  final String? position;
  final String? roles;
  final String? email;
  final String? status;
  final bool isDefault;
  final bool isActive;
  final String? version;

  const GisExecutor({
    required this.id,
    required this.gisGuid,
    required this.fullName,
    this.position,
    this.roles,
    this.email,
    this.status,
    this.isDefault = false,
    this.isActive = true,
    this.version,
  });

  factory GisExecutor.fromJson(Map<String, dynamic> json) => GisExecutor(
        id: (json['id'] as num).toInt(),
        gisGuid: json['gis_guid']?.toString() ?? '',
        fullName: json['full_name']?.toString() ?? '',
        position: json['position']?.toString(),
        roles: json['roles']?.toString(),
        email: json['email']?.toString(),
        status: json['status']?.toString(),
        isDefault: json['is_default'] == true,
        isActive: json['is_active'] != false,
        version: serverVersionOf(json),
      );

  Map<String, dynamic> toJson() => {
        'gis_guid': gisGuid,
        'full_name': fullName,
        if (position != null) 'position': position,
        if (roles != null) 'roles': roles,
        if (email != null) 'email': email,
        if (status != null) 'status': status,
        'is_default': isDefault,
        'is_active': isActive,
      };

  /// Подпись для списка: должность и роли помогают выбрать нужного.
  String get subtitle => [
        if ((position ?? '').isNotEmpty) position,
        if ((email ?? '').isNotEmpty) email,
      ].join(' • ');
}

final gisExecutorServiceProvider = Provider<GisExecutorService>((ref) {
  return GisExecutorService(ref.watch(dioProvider));
});

/// Справочник исполнителей организации (свой у каждого тенанта).
///
/// Зависит от [currentOrganizationProvider]: провайдер не autoDispose, и
/// без этой зависимости после выхода и входа в другую организацию в
/// карточке обращения оставался список ПРЕЖНЕЙ компании (плюс текущий
/// исполнитель отдельным пунктом «нет в справочнике»).
final gisExecutorsProvider =
    FutureProvider<List<GisExecutor>>((ref) async {
  ref.watch(currentOrganizationProvider);
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced({'gis_executor'}, readsFromServer: true)
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref.watch(gisExecutorServiceProvider).list();
});

class GisExecutorService {
  final Dio _dio;

  GisExecutorService(this._dio);

  /// Активные исполнители; первым идёт «по умолчанию».
  Future<List<GisExecutor>> list({bool activeOnly = true}) async {
    final resp = await _dio.get('/gis/executors',
        queryParameters: {'active_only': activeOnly});
    return (resp.data as List)
        .map((e) => GisExecutor.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<GisExecutor> create(GisExecutor executor) async {
    final resp = await _dio.post('/gis/executors', data: executor.toJson());
    return GisExecutor.fromJson(resp.data as Map<String, dynamic>);
  }

  Future<GisExecutor> update(
    int id,
    Map<String, dynamic> changes, {
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.put(
      '/gis/executors/$id',
      data: changes,
      options: offlineWriteOptions(ifUnmodifiedSince: ifUnmodifiedSince),
    );
    return GisExecutor.fromJson(resp.data as Map<String, dynamic>);
  }

  Future<void> delete(int id) async {
    await _dio.delete('/gis/executors/$id');
  }
}
