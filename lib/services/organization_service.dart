import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/organization_models.dart';
import '../utils/offline_write.dart';
import 'base_api_service.dart';

final organizationServiceProvider = Provider<OrganizationService>((ref) {
  final dio = ref.watch(dioProvider);
  return OrganizationService(dio);
});

/// Управление организациями:
/// - список/создание/полная правка — только суперадмин;
/// - [getCurrent] — любой авторизованный сотрудник (своя организация);
/// - [updateCurrentFunction] — админ организации или суперадмин.
class OrganizationService {
  final Dio _dio;

  OrganizationService(this._dio);

  Future<List<OrganizationResponse>> getAll({bool includeInactive = true}) async {
    final response = await _dio.get(
      '/organizations/',
      queryParameters: {'include_inactive': includeInactive},
    );
    return (response.data as List)
        .map((e) => OrganizationResponse.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<OrganizationResponse> getCurrent() async {
    final response = await _dio.get('/organizations/current');
    return OrganizationResponse.fromJson(response.data as Map<String, dynamic>);
  }

  Future<OrganizationResponse> updateCurrentFunction(
    OrganizationFunction fn, {
    String? ifUnmodifiedSince,
  }) async {
    final response = await _dio.patch(
      '/organizations/current/function',
      options: offlineWriteOptions(ifUnmodifiedSince: ifUnmodifiedSince),
      data: {'organization_function': fn.apiValue},
    );
    return OrganizationResponse.fromJson(response.data as Map<String, dynamic>);
  }

  Future<OrganizationResponse> getOne(int id) async {
    final response = await _dio.get('/organizations/$id');
    return OrganizationResponse.fromJson(response.data as Map<String, dynamic>);
  }

  Future<OrganizationResponse> create(OrganizationCreate data) async {
    final response = await _dio.post('/organizations/', data: data.toJson());
    return OrganizationResponse.fromJson(response.data as Map<String, dynamic>);
  }

  Future<OrganizationResponse> update(
    int id,
    OrganizationUpdate data, {
    String? ifUnmodifiedSince,
  }) async {
    final response = await _dio.patch(
      '/organizations/$id',
      data: data.toJson(),
      options: (ifUnmodifiedSince != null && ifUnmodifiedSince.isNotEmpty)
          ? Options(headers: {'If-Unmodified-Since': ifUnmodifiedSince})
          : null,
    );
    return OrganizationResponse.fromJson(response.data as Map<String, dynamic>);
  }
}
