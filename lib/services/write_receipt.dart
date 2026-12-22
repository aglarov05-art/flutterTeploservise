import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../database/database.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../repositories/offline_outbox_repository.dart';
import '../utils/delivery_retry.dart';
import '../utils/offline_write.dart';
import 'offline_cache_interceptor.dart';
import 'offline_mutation_router.dart';
import 'retry_interceptor.dart';

/// Foreground operations requiring a server answer (including operators
/// without offline rights). Never persist authorization, cookies, file bytes,
/// or a form that the operator isn't allowed to save offline.
class WriteReceiptInterceptor extends Interceptor {
  final OfflineOutboxRepository Function() repository;
  final OutboxActorScope Function() actor;
  final bool Function() online;
  final bool Function() allowReplay;

  WriteReceiptInterceptor({
    required this.repository,
    required this.actor,
    required this.online,
    required this.allowReplay,
  });

  factory WriteReceiptInterceptor.fromRef(Ref ref) => WriteReceiptInterceptor(
    repository: () => ref.read(offlineOutboxRepositoryProvider),
    actor: () => ref.read(outboxActorScopeProvider),
    online: () => ref.mounted && !ref.read(isOfflineProvider),
    allowReplay: () => ref.read(canEditOfflineProvider),
  );

  static const _ticket = 'foreground_receipt';
  static final _ordinary = RegExp(
    r'^/(locations|accounts|management-companies|boiler-houses|incidents)(/[1-9][0-9]*)?/?$',
  );
  static final _serverOnly = RegExp(
    r'^/(payment-documents|heating-network|equipment|meters|gis|house-documents|incidents|locations|accounts|boiler-houses|residents|resident-dossiers|legal-cases|tariffs|maintenance|announcements|benefits|subsidies|debt-notices|extra-services|work-plans|work-reports|house-works|management-companies)(/[a-zA-Z0-9_-]+)*/?$',
  );

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    if (!const {'POST', 'PATCH', 'PUT', 'DELETE'}.contains(options.method) ||
        !_serverOnly.hasMatch(options.path) ||
        options.extra[_ticket] != null ||
        options.extra[offlineReplayExtraKey] == true ||
        options.extra[offlineBypassExtraKey] == true ||
        isOfflineReplay ||
        options.headers.containsKey('X-Offline-Write') ||
        !online() ||
        options.responseType != ResponseType.json ||
        RegExp(
          r'/(preview|search|draft|ai|export|import|download|mark-read|check|validate|calculate|print)(?:[-/]|$)',
        ).hasMatch(options.path)) {
      return handler.next(options);
    }
    try {
      final scope = actor();
      if (scope.userId <= 0 || scope.organizationId <= 0) {
        return handler.next(options);
      }
      final repo = repository();
      final key =
          options.headers.putIfAbsent(
                'Idempotency-Key',
                () => const Uuid().v4(),
              )
              as String;
      final data = options.data;
      // Only plain single-entity writes have a safe automatic replay contract.
      // Cashier, bulk, external sends and multipart operations are check-only.
      final replay =
          _ordinary.hasMatch(options.path) &&
          allowReplay() &&
          (data == null ||
              data is Map &&
                  !data.keys.any(
                    (k) => RegExp(
                      'password|secret|token|api_key',
                      caseSensitive: false,
                    ).hasMatch(k.toString()),
                  )) &&
          options.queryParameters.keys.every((k) => k == 'device_id');
      final row = await repo.reserveForeground(
        scope: scope,
        key: key,
        path: options.path,
        method: options.method,
        payload: {
          'endpoint': '${options.method} ${options.uri.path}',
          if (replay) 'replay': true,
          if (replay) 'body': data,
          if (replay) 'version': ?options.headers['If-Unmodified-Since'],
        },
      );
      if (repo != repository() ||
          scope.userId != actor().userId ||
          scope.organizationId != actor().organizationId ||
          !online()) {
        await repo.finishForeground(row);
        return handler.reject(
          DioException.requestCancelled(
            requestOptions: options,
            reason: 'Сессия или соединение изменились',
            stackTrace: StackTrace.current,
          ),
        );
      }
      options.extra[_ticket] = (repo, row);
      options.extra[retrySkipExtraKey] = true;
      handler.next(options);
    } catch (e) {
      handler.reject(
        DioException(
          requestOptions: options,
          error: e,
          message: 'Не удалось сохранить операцию на устройстве',
        ),
      );
    }
  }

  /// Complete only the original command, even when the active tenant changed.
  static Future<void> confirm(RequestOptions options) => _finish(options);

  static Future<void> _finish(
    RequestOptions options, {
    bool uncertain = false,
  }) async {
    final ticket = options.extra[_ticket];
    if (ticket is! (OfflineOutboxRepository, OfflineOutboxDb)) return;
    try {
      if (uncertain) {
        await ticket.$1.markPendingRetry(
          ticket.$2.id,
          retryCount: 0,
          lastErrorRu: 'Проверяем результат на сервере',
        );
      } else {
        await ticket.$1.finishForeground(ticket.$2);
      }
    } catch (_) {
      // If the previous database already closed, startup recovers syncing.
    }
  }

  @override
  Future<void> onResponse(
    Response response,
    ResponseInterceptorHandler handler,
  ) async {
    await confirm(response.requestOptions);
    handler.next(response);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final status = err.response?.statusCode;
    final uncertain =
        status == null ||
        status >= 500 ||
        status == 408 ||
        status == 429 ||
        retryAfter(err) != null;
    await _finish(err.requestOptions, uncertain: uncertain);
    handler.next(err);
  }
}
