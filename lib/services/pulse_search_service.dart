import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/pulse_search.dart';
import '../models/location_models.dart';
import 'offline_cache_interceptor.dart';
import 'retry_interceptor.dart';

/// Lives as long as a single online workspace. Closing the workspace or
/// changing the user, organization or permissions cancels all in-flight calls.
class PulseSearchService {
  PulseSearchService(this._dio, this._onDenied);
  final Dio _dio;
  final void Function() _onDenied;
  final _scope = CancelToken();

  void dispose() => _scope.cancel();

  Options _options(String method) => Options(
    method: method,
    headers: const {'Cache-Control': 'no-store'},
    extra: const {
      offlineBypassExtraKey: true,
      offlineNoStoreExtraKey: true,
      offlineSkipFallbackExtraKey: true,
      retrySkipExtraKey: true,
    },
    receiveTimeout: const Duration(seconds: 165),
  );

  Future<T?> _request<T>(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? data,
    bool bytes = false,
    CancelToken? cancel,
  }) async {
    if (_scope.isCancelled) throw _scope.cancelError!;
    final options = _options(method);
    if (bytes) {
      options.responseType = ResponseType.bytes;
      options.receiveTimeout = const Duration(minutes: 5);
    }
    try {
      final result = await _dio.request<T>(
        path.startsWith('/') ? path : '/ai-reports/$path',
        data: data,
        options: options,
        cancelToken: cancel ?? _scope,
      );
      if (_scope.isCancelled) throw _scope.cancelError!;
      return result.data;
    } on DioException catch (e) {
      if (!_scope.isCancelled &&
          (e.response?.statusCode == 401 ||
              (e.response?.statusCode == 403 && path != 'search/export'))) {
        _onDenied();
      }
      rethrow;
    }
  }

  Future<PulseSearchCatalog> catalog(Map<String, bool> permissions) async =>
      PulseSearchCatalog.fromJson(
        (await _request<Map>('search/catalog'))!,
        permissions,
      );

  Future<PulseSearchResult> run(
    Map<String, dynamic> request, {
    String action = 'preview',
    CancelToken? cancel,
  }) async {
    if (!const {'preview', 'related', 'drilldown'}.contains(action)) {
      throw const FormatException();
    }
    final result = await _request<Map>(
      'search/$action',
      method: 'POST',
      data: request,
      cancel: cancel,
    );
    return PulseSearchResult.fromJson(result!);
  }

  Future<PulseSearchItem> record(SearchRef ref) async {
    final json = await _request<Map>('search/records/${ref.kind}/${ref.id}');
    final item = PulseSearchItem.fromJson(json!);
    if (item.ref != ref) throw const FormatException();
    return item;
  }

  /// Explicitly opened from a server-resolved record. Do not warm the
  /// offline map cache with an address reached from a private search.
  Future<SavedLocationResponse> house(int id) async {
    final data = await _request<Map<String, dynamic>>('/locations/$id');
    final location = SavedLocationResponse.fromJson(data!);
    if (location.id != id) throw const FormatException();
    return location;
  }

  Future<Uint8List> export(
    String continuation,
    String format, {
    int? limit,
    CancelToken? cancel,
  }) async {
    if (!const {'csv', 'xlsx'}.contains(format) ||
        (limit != null && (limit < 1 || limit > 100))) {
      throw const FormatException();
    }
    final data = await _request<List<int>>(
      'search/export',
      method: 'POST',
      data: {'continuation': continuation, 'format': format, 'limit': ?limit},
      cancel: cancel,
      bytes: true,
    );
    if (data == null || data.isEmpty) throw const FormatException();
    return data is Uint8List ? data : Uint8List.fromList(data);
  }

  Future<Map> panel(SearchPanel panel) async =>
      (await _request<Map>(panel.path))!;

  Future<void> put(SearchPanel panel, Map<String, dynamic> data) =>
      _request<void>(panel.path, method: 'PUT', data: data);
  Future<void> add(SearchPanel panel, Map<String, dynamic> data) =>
      _request<void>(panel.path, method: 'POST', data: data);
  Future<void> remove(SearchPanel panel, int id) =>
      _request<void>('${panel.path}/$id', method: 'DELETE');
  Future<void> clearHistory() =>
      _request<void>(SearchPanel.history.path, method: 'DELETE');
  Future<void> update(
    SearchPanel panel,
    int id,
    Map<String, dynamic> changes,
  ) => _request<void>('${panel.path}/$id', method: 'PATCH', data: changes);
  Future<void> markRead(int id) =>
      _request<void>('analytics/notifications/$id/read', method: 'POST');
}

String pulseSearchError(Object? error) => switch (error) {
  DioException(:final response) when response?.statusCode == 404 =>
    'Запись недоступна или была удалена.',
  DioException(:final response) when response?.statusCode == 409 =>
    'Параметры изменились или срок результата истёк. Обновите поиск.',
  DioException(:final response) when response?.statusCode == 413 =>
    'Слишком много строк. Уточните запрос для полной выгрузки.',
  DioException(:final response) when response?.statusCode == 422 =>
    switch (response?.data) {
      {'detail': String detail}
          when const {
            'Для уведомления выберите один показатель или число записей.',
            'Общий доступ возможен для расчёта без персональных фильтров.',
            'Проверьте запрос перед созданием расписания.',
            'Проверьте условие и порог уведомления.',
            'Запрос слишком тяжёлый. Уточните раздел или период.',
            'Нет строк для выгрузки.',
          }.contains(detail) =>
        detail,
      _ => 'Проверьте параметры запроса.',
    },
  DioException(:final response) when response?.statusCode == 429 =>
    'Слишком много запросов. Повторите чуть позже.',
  DioException(:final response) when response?.statusCode == 403 =>
    'Доступ изменился. Откройте каталог заново.',
  _ => 'Не удалось получить данные. Повторите запрос.',
};
