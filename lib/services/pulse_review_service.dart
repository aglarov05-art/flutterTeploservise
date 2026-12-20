import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/pulse_review.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import 'retry_interceptor.dart';
import 'tenant_service.dart';

final pulseReviewServiceProvider = Provider<PulseReviewService>((ref) {
  final service = PulseReviewService(ref.watch(dioProvider));
  ref.listen(currentOrganizationProvider, (_, _) => service.clearCache());
  return service;
});

class PulseReviewSessionChangedException implements Exception {
  const PulseReviewSessionChangedException();

  @override
  String toString() => 'Сессия организации изменилась.';
}

class PulseReviewCompleteResult {
  const PulseReviewCompleteResult({
    required this.task,
    required this.botResumed,
  });

  final PulseReviewTask task;
  final bool botResumed;
}

class PulseReviewReleaseStaleResult {
  PulseReviewReleaseStaleResult({
    required this.releasedCount,
    required List<int> releasedIds,
  }) : releasedIds = List<int>.unmodifiable(releasedIds);

  final int releasedCount;
  final List<int> releasedIds;

  factory PulseReviewReleaseStaleResult.fromJson(Map<String, dynamic> json) {
    final rawCount = json['released_count'];
    if (rawCount is! int || rawCount < 0) {
      throw FormatException('Invalid released_count: $rawCount');
    }
    final rawReleased = json['released'];
    if (rawReleased is! List) {
      throw const FormatException('released must be a list');
    }
    final ids = <int>[];
    for (final item in rawReleased) {
      if (item is int && item > 0) {
        ids.add(item);
      } else if (item is Map && item['id'] is int && (item['id'] as int) > 0) {
        ids.add(item['id'] as int);
      } else {
        throw FormatException('Invalid released item: $item');
      }
    }
    return PulseReviewReleaseStaleResult(
      releasedCount: rawCount,
      releasedIds: ids,
    );
  }
}

/// API очереди ручного разбора Pulse AI v2 (`/api/v1/whatsapp/pulse/reviews`).
/// Кэш в памяти привязан к `TenantService.sessionGeneration` и сбрасывается
/// при любой смене организации или повторном входе.
class PulseReviewService {
  PulseReviewService(this._dio);

  final Dio _dio;
  int _cacheGeneration = TenantService.sessionGeneration;
  PulseReviewSummary? _cachedSummary;
  final Map<String, PulseReviewQueuePage> _cachedQueues = {};

  void _syncGeneration() {
    final current = TenantService.sessionGeneration;
    if (_cacheGeneration != current) {
      _cachedSummary = null;
      _cachedQueues.clear();
      _cacheGeneration = current;
    }
  }

  void clearCache() {
    _cachedSummary = null;
    _cachedQueues.clear();
    _cacheGeneration = TenantService.sessionGeneration;
  }

  PulseReviewSummary? get cachedSummary {
    _syncGeneration();
    return _cachedSummary;
  }

  PulseReviewQueuePage? cachedQueue(String state) {
    _syncGeneration();
    return _cachedQueues[state];
  }

  Options _options() => Options(
    headers: const {'Cache-Control': 'no-store'},
    extra: const {
      offlineNoStoreExtraKey: true,
      offlineSkipFallbackExtraKey: true,
      retrySkipExtraKey: true,
    },
    receiveTimeout: const Duration(seconds: 20),
  );

  void _assertSameGeneration(int generation) {
    if (generation != TenantService.sessionGeneration) {
      clearCache();
      throw const PulseReviewSessionChangedException();
    }
  }

  Future<PulseReviewQueuePage> fetchQueue({
    String state = 'open',
    int offset = 0,
    int limit = 50,
    CancelToken? cancelToken,
  }) async {
    _syncGeneration();
    final generation = TenantService.sessionGeneration;
    final response = await _dio.get<Map<String, dynamic>>(
      '/whatsapp/pulse/reviews',
      queryParameters: {
        'state': state,
        'offset': offset,
        'limit': limit,
        'include_hazards': true,
      },
      options: _options(),
      cancelToken: cancelToken,
    );
    _assertSameGeneration(generation);
    final page = PulseReviewQueuePage.fromJson(
      (response.data ?? const <String, dynamic>{}).cast<String, dynamic>(),
    );
    if (offset == 0) {
      _cachedQueues[state] = page;
      if (page.summary != null) _cachedSummary = page.summary;
    }
    return page;
  }

  Future<PulseReviewSummary> fetchSummary({CancelToken? cancelToken}) async {
    _syncGeneration();
    final generation = TenantService.sessionGeneration;
    final response = await _dio.get<Map<String, dynamic>>(
      '/whatsapp/pulse/reviews/summary',
      options: _options(),
      cancelToken: cancelToken,
    );
    _assertSameGeneration(generation);
    final summary = PulseReviewSummary.fromJson(
      (response.data ?? const <String, dynamic>{}).cast<String, dynamic>(),
    );
    _cachedSummary = summary;
    return summary;
  }

  Future<PulseReviewTask> accept(
    int taskId, {
    CancelToken? cancelToken,
  }) async {
    _syncGeneration();
    final generation = TenantService.sessionGeneration;
    final response = await _dio.post<Map<String, dynamic>>(
      '/whatsapp/pulse/reviews/$taskId/accept',
      options: _options(),
      cancelToken: cancelToken,
    );
    _assertSameGeneration(generation);
    final task = PulseReviewTask.fromJson(
      (response.data ?? const <String, dynamic>{}).cast<String, dynamic>(),
    );
    _cachedQueues.clear();
    _cachedSummary = null;
    return task;
  }

  Future<PulseOperatorDraft> draft(
    int taskId, {
    required CancelToken cancelToken,
  }) async {
    _syncGeneration();
    final generation = TenantService.sessionGeneration;
    final response = await _dio.post<Map<String, dynamic>>(
      '/whatsapp/pulse/reviews/$taskId/draft',
      options: _options().copyWith(receiveTimeout: const Duration(seconds: 165)),
      cancelToken: cancelToken,
    );
    _assertSameGeneration(generation);
    return PulseOperatorDraft.fromJson(response.data!);
  }

  Future<PulseReviewTask> release(
    int taskId, {
    bool force = false,
    CancelToken? cancelToken,
  }) async {
    _syncGeneration();
    final generation = TenantService.sessionGeneration;
    final response = await _dio.post<Map<String, dynamic>>(
      '/whatsapp/pulse/reviews/$taskId/release',
      queryParameters: {'force': force},
      options: _options(),
      cancelToken: cancelToken,
    );
    _assertSameGeneration(generation);
    final task = PulseReviewTask.fromJson(
      (response.data ?? const <String, dynamic>{}).cast<String, dynamic>(),
    );
    _cachedQueues.clear();
    _cachedSummary = null;
    return task;
  }

  Future<PulseHazard> reopenHazard(int taskId, PulseHazard hazard) async {
    _syncGeneration();
    final generation = TenantService.sessionGeneration;
    if (hazard.isOpen || !hazard.canReopen) {
      throw StateError('Повторная проверка недоступна');
    }
    final response = await _dio.post<Map<String, dynamic>>(
      '/whatsapp/pulse/reviews/$taskId/hazards/${hazard.id}/reopen',
      data: {'revision': hazard.revision},
      options: _options(),
    );
    _assertSameGeneration(generation);
    final created = PulseHazard.fromJson(response.data!);
    if (!created.isOpen ||
        created.id == hazard.id ||
        created.previousId != hazard.id ||
        created.sourceId != hazard.sourceId ||
        created.mechanism != hazard.mechanism ||
        created.revision != hazard.revision + 1) {
      throw const FormatException('Версия повторной проверки не совпадает');
    }
    clearCache();
    return created;
  }

  Future<PulseHazard> confirmHazard(
    int taskId,
    PulseHazard hazard,
    HazardResult result,
  ) async {
    _syncGeneration();
    final generation = TenantService.sessionGeneration;
    if (!hazard.isOpen || !hazard.choices.contains(result)) {
      throw StateError('Недоступный результат проверки');
    }
    final response = await _dio.post<Map<String, dynamic>>(
      '/whatsapp/pulse/reviews/$taskId/hazards/${hazard.id}/confirm',
      data: {
        'revision': hazard.revision,
        'action': result.name,
        'outcome': result.outcome,
      },
      options: _options(),
    );
    _assertSameGeneration(generation);
    final saved = PulseHazard.fromJson(response.data!);
    if (saved.id != hazard.id || saved.revision != hazard.revision ||
        saved.sourceId != hazard.sourceId || saved.state != result.outcome) {
      throw const FormatException('Ответ не соответствует проверяемой угрозе');
    }
    clearCache();
    return saved;
  }

  Future<PulseReviewCompleteResult> complete(
    int taskId, {
    bool resumeBot = false,
    CancelToken? cancelToken,
  }) async {
    _syncGeneration();
    final generation = TenantService.sessionGeneration;
    final response = await _dio.post<Map<String, dynamic>>(
      '/whatsapp/pulse/reviews/$taskId/complete',
      queryParameters: resumeBot ? const {'resume_bot': true} : null,
      options: _options(),
      cancelToken: cancelToken,
    );
    _assertSameGeneration(generation);
    final data = (response.data ?? const <String, dynamic>{})
        .cast<String, dynamic>();
    final task = PulseReviewTask.fromJson(data);
    _cachedQueues.clear();
    _cachedSummary = null;
    return PulseReviewCompleteResult(
      task: task,
      botResumed: data['bot_resumed'] == true,
    );
  }

  Future<PulseReviewReleaseStaleResult> releaseStale({
    CancelToken? cancelToken,
  }) async {
    _syncGeneration();
    final generation = TenantService.sessionGeneration;
    final response = await _dio.post<Map<String, dynamic>>(
      '/whatsapp/pulse/reviews/release-stale',
      options: _options(),
      cancelToken: cancelToken,
    );
    _assertSameGeneration(generation);
    final data = (response.data ?? const <String, dynamic>{})
        .cast<String, dynamic>();
    final result = PulseReviewReleaseStaleResult.fromJson(data);
    _cachedQueues.clear();
    _cachedSummary = null;
    return result;
  }

  static bool isUnavailable(Object error) =>
      error is DioException && error.response?.statusCode == 404;

  static bool isConflict(Object error) =>
      error is DioException && error.response?.statusCode == 409;

  static bool isForbidden(Object error) =>
      error is DioException &&
      (error.response?.statusCode == 401 || error.response?.statusCode == 403);

  static String errorMessage(Object error) {
    if (error is PulseReviewSessionChangedException) {
      return 'Организация изменилась. Обновите очередь.';
    }
    if (error is DioException) {
      final data = error.response?.data;
      final detail = data is Map ? data['detail'] : null;
      if (detail is String && detail.trim().isNotEmpty) {
        return detail.trim();
      }
      final status = error.response?.statusCode;
      if (status == 409) {
        return 'Задание уже изменено другим сотрудником. Очередь обновлена.';
      }
      if (status == 404) {
        return 'Очередь Pulse AI недоступна для этой организации.';
      }
      if (status == 401 || status == 403) {
        return 'Недостаточно прав для просмотра очереди Pulse AI.';
      }
      if (error.response == null) {
        return 'Нет связи с сервером. Проверьте подключение.';
      }
      return 'Не удалось обновить очередь Pulse AI.';
    }
    return 'Некорректный ответ сервера.';
  }
}
