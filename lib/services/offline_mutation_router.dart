import 'package:dio/dio.dart';
import 'package:flutter/material.dart' show SnackBar, Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../utils/global_snack.dart' show scaffoldMessengerKey;
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../repositories/offline_outbox_repository.dart';
import '../repositories/building_photo_projection.dart';
import '../repositories/sync_repository.dart';
import '../utils/network_errors.dart';
import '../utils/offline_write.dart';
import 'offline_cache_interceptor.dart';
import 'offline_cache_store.dart';
import 'offline_document_files.dart';
import 'permission_service.dart';
import 'retry_interceptor.dart';

const offlineQueuedExtraKey = 'offline_queued';
const offlineReplayExtraKey = 'offline_replay';
const _originKey = 'offline_mutation_origin';

typedef _Json = Map<String, dynamic>;

/// Only routes with a known RBAC policy, replay contract and response are
/// eligible. Authentication, previews, mass billing and external sends stay
/// server-side. Cashier, map and incident forms have their own durable queues.
class _Route {
  final String collection;
  final String title;
  final String permission;
  final int? id;
  final _Json fields;
  final String? alternative;

  const _Route(
    this.collection,
    this.title,
    this.permission, {
    this.id,
    this.fields = const {},
    this.alternative,
  });

  bool get isList => const {
    OfflineCollections.houseWork,
    OfflineCollections.workPlan,
    OfflineCollections.workReport,
  }.contains(collection);

  static const _crud = {
    '/payment-documents/reports/presets': (
      'custom_report_preset',
      'Шаблон отчёта',
      PermissionKey.reportRead,
    ),
    '/tariffs': (
      OfflineCollections.tariff,
      'Тариф',
      PermissionKey.accountCreate,
    ),
    '/extra-services': (
      OfflineCollections.extraService,
      'Услуга',
      PermissionKey.accountCreate,
    ),
    '/benefits': (
      OfflineCollections.benefit,
      'Льгота',
      PermissionKey.accountCreate,
    ),
    '/subsidies': (
      OfflineCollections.subsidy,
      'Субсидия',
      PermissionKey.accountCreate,
    ),
    '/debt-notices': (
      OfflineCollections.debtNotice,
      'Претензия',
      PermissionKey.accountCreate,
    ),
    '/org-requisites': (
      OfflineCollections.orgRequisites,
      'Реквизиты',
      PermissionKey.userManagePermissions,
    ),
    '/activity-monitor/promises': (
      OfflineCollections.paymentPromise,
      'Обещание оплаты',
      PermissionKey.accountRead,
    ),
    '/meters': (
      OfflineCollections.meter,
      'Прибор учёта',
      PermissionKey.meterWrite,
    ),
    '/announcements': (
      OfflineCollections.residentAnnouncement,
      'Объявление',
      PermissionKey.announcementCreate,
    ),
    '/gis/executors': (
      OfflineCollections.gisExecutor,
      'Исполнитель ГИС',
      PermissionKey.incidentUpdate,
    ),
    '/gis/details/entrances': (
      OfflineCollections.gisEntrance,
      'Подъезд',
      PermissionKey.savedLocationUpdate,
    ),
    '/gis/details/lifts': (
      OfflineCollections.gisLift,
      'Лифт',
      PermissionKey.savedLocationUpdate,
    ),
    '/gis/details/rooms': (
      OfflineCollections.gisRoom,
      'Помещение',
      PermissionKey.accountUpdate,
    ),
    '/gis/details/bases': (
      OfflineCollections.gisBasis,
      'Основание',
      PermissionKey.accountUpdate,
    ),
  };

  static _Route? match(String path, String method, dynamic data) {
    final parts = path.split('/');
    final id = int.tryParse(parts.last);
    final parent = id == null ? path : path.substring(0, path.lastIndexOf('/'));
    final crud = _crud[parent];
    final create = method == 'POST';
    final delete = method == 'DELETE';
    if (create && id == null || method == 'PUT' && id != null) {
      final pd = switch (parent) {
        '/gis/details/pd/penalties' => ('gis_pd_penalty', 'Неустойка'),
        '/gis/details/pd/debts' => ('gis_pd_debt', 'Строка задолженности'),
        '/gis/details/pd/energy' => ('gis_pd_energy', 'Составляющая стоимости'),
        '/gis/details/pd/requisites' => (
          'gis_pd_requisite',
          'Платёжный реквизит',
        ),
        _ => null,
      };
      if (pd != null) {
        return _Route(pd.$1, pd.$2, PermissionKey.accountUpdate, id: id);
      }
    }
    if (crud != null && (create ? id == null : id != null)) {
      final permission = switch ((parent, method)) {
        ('/subsidies' || '/extra-services', 'DELETE') =>
          PermissionKey.accountDelete,
        ('/subsidies', 'PUT' || 'PATCH') => PermissionKey.accountUpdate,
        ('/announcements', 'DELETE') => PermissionKey.announcementDelete,
        ('/announcements', 'PUT' || 'PATCH') =>
          PermissionKey.announcementUpdate,
        _ => crud.$3,
      };
      return _Route(crud.$1, crud.$2, permission, id: id);
    }
    if (method == 'PUT' &&
        path == '/gis/details/params' &&
        data is Map &&
        data['owner_id'] is int &&
        data['owner_type'] is String &&
        data['group_key'] is String &&
        data['params'] is List) {
      return const _Route(
        OfflineCollections.gisParam,
        'Параметры ГИС',
        PermissionKey.savedLocationUpdate,
      );
    }
    if (parent == '/whatsapp/dialogs' && id != null && method == 'PATCH') {
      return _Route(
        OfflineCollections.whatsappConversation,
        'Статус диалога',
        PermissionKey.announcementCreate,
        id: id,
      );
    }
    if (create && path == '/meters/values/bulk') {
      return const _Route(
        OfflineCollections.meterValue,
        'Ведомость показаний',
        PermissionKey.meterReadings,
      );
    }
    if (create && path == '/house-documents/upload' && data is FormData) {
      return const _Route(
        OfflineCollections.houseDocument,
        'Документ дома',
        PermissionKey.savedLocationUpdate,
      );
    }
    if (delete && parent == '/house-documents' && id != null) {
      return _Route(
        OfflineCollections.houseDocument,
        'Документ дома',
        PermissionKey.savedLocationDelete,
        id: id,
      );
    }
    if (method == 'PUT' && id != null) {
      final work = switch (parent) {
        '/house-works' => (OfflineCollections.houseWork, 'Работы по дому'),
        '/work-plans' => (OfflineCollections.workPlan, 'План работ'),
        '/work-reports' => (OfflineCollections.workReport, 'Отчёт о работах'),
        _ => null,
      };
      if (work != null) {
        return _Route(
          work.$1,
          work.$2,
          PermissionKey.savedLocationUpdate,
          fields: {'location_id': id},
        );
      }
      if (parent == '/legal-cases/account') {
        return _Route(
          OfflineCollections.legalCase,
          'Судебное дело',
          PermissionKey.legalCaseUpdate,
          id: id,
          fields: {'account_id': id},
        );
      }
      if (parent == '/residents') {
        return _Route(
          OfflineCollections.resident,
          'Жилец',
          PermissionKey.residentUpdate,
          id: id,
        );
      }
    }
    if (parent == '/resident-dossiers' &&
        id != null &&
        (method == 'PUT' || delete)) {
      return _Route(
        OfflineCollections.residentProfile,
        'Досье жильца',
        delete
            ? PermissionKey.residentDossierDelete
            : PermissionKey.residentDossierUpdate,
        id: id,
        fields: {'account_id': id},
      );
    }
    if (parts.length < 4) return null;
    final owner = int.tryParse(parts[2]);
    if (owner != null) {
      if ((parts[1] == 'locations' || parts[1] == 'boiler-houses') &&
          parts[3] == 'photos' &&
          ((parts.length == 4 && create && data is FormData) ||
              (parts.length == 5 && delete && id != null))) {
        final house = parts[1] == 'locations';
        return _Route(
          house
              ? BuildingPhotoProjection.house
              : BuildingPhotoProjection.boiler,
          house ? 'Фото дома' : 'Фото котельной',
          delete ? PermissionKey.photoDelete : PermissionKey.photoCreate,
          id: id,
          fields: {(house ? 'location_id' : 'boiler_house_id'): owner},
        );
      }
      if (parts[1] == 'incidents' &&
          parts[3] == 'attachments' &&
          ((parts.length == 4 && create && data is FormData) ||
              (parts.length == 5 && delete && id != null))) {
        return _Route(
          OfflineCollections.incidentAttachment,
          'Документ инцидента',
          delete ? PermissionKey.photoDelete : PermissionKey.photoCreate,
          id: id,
          fields: {'incident_id': owner},
        );
      }
      if (parts[1] == 'accounts') {
        if (parts.length == 4 && parts[3] == 'phone' && method == 'PATCH') {
          return _Route(
            OfflineCollections.account,
            'Телефон лицевого счёта',
            PermissionKey.accountUpdate,
            id: owner,
          );
        }
        if (parts[3] == 'phones' &&
            ((parts.length == 4 && create) ||
                (parts.length == 5 &&
                    id != null &&
                    (method == 'PATCH' || delete)))) {
          return _Route(
            OfflineCollections.accountPhone,
            'Дополнительный телефон',
            PermissionKey.accountUpdate,
            id: id,
            fields: {'account_id': owner},
          );
        }
      }
      if (parts[1] == 'boiler-houses' &&
          parts.length == 7 &&
          parts[3] == 'maintenance' &&
          parts[4] == 'tasks' &&
          parts[6] == 'complete' &&
          create &&
          int.tryParse(parts[5]) != null) {
        return _Route(
          OfflineCollections.maintenanceTask,
          'Выполнение ТО',
          PermissionKey.equipmentWrite,
          alternative: PermissionKey.boilerHouseUpdate,
          id: int.parse(parts[5]),
          fields: {
            'boiler_house_id': owner,
            'status': 'completed',
            'completed_at': DateTime.now().toUtc().toIso8601String(),
          },
        );
      }
      if (parts.length == 4 && create) {
        if (parts[1] == 'meters' && parts.last == 'values') {
          return _Route(
            OfflineCollections.meterValue,
            'Показание прибора',
            PermissionKey.meterReadings,
            fields: {'meter_id': owner},
          );
        }
        if (parts[1] == 'resident-dossiers' &&
            parts.last == 'documents' &&
            data is FormData) {
          return _Route(
            OfflineCollections.residentDocument,
            'Документ жильца',
            PermissionKey.residentDossierUpdate,
            fields: {'account_id': owner},
          );
        }
      }
      if (parts[1] == 'resident-dossiers' &&
          parts.length == 5 &&
          parts[3] == 'documents' &&
          id != null &&
          delete) {
        return _Route(
          OfflineCollections.residentDocument,
          'Документ жильца',
          PermissionKey.residentDossierDelete,
          id: id,
          fields: {'account_id': owner},
        );
      }
      if (parts[1] == 'boiler-houses' &&
          parts.length == 5 &&
          create &&
          parts[3] == 'maintenance' &&
          parts[4] == 'tasks') {
        return _Route(
          OfflineCollections.maintenanceTask,
          'Задача ТО',
          PermissionKey.equipmentWrite,
          alternative: PermissionKey.boilerHouseUpdate,
          fields: {'boiler_house_id': owner},
        );
      }
    }
    if (path.startsWith('/legal-cases/account/') &&
        parts.length == 5 &&
        parts.last == 'decision-file' &&
        create &&
        data is FormData) {
      final account = int.tryParse(parts[3]);
      if (account != null) {
        return _Route(
          OfflineCollections.legalCase,
          'Решение суда',
          PermissionKey.legalCaseUploadDecision,
          id: account,
          fields: {
            'account_id': account,
            'has_decision_file': true,
            'decision_file_original_name':
                data.files.firstOrNull?.value.filename,
          },
        );
      }
    }
    return null;
  }
}

class OfflineMutationInterceptor extends Interceptor {
  final OfflineOutboxRepository Function() repository;
  final OfflineCacheStore Function() cache;
  final OutboxActorScope Function() actor;
  final bool Function() offline;
  final bool Function() canEdit;
  final bool Function(String) hasPermission;
  final void Function()? onQueued;
  final bool Function()? isAdmin;
  final bool preferQueue;

  OfflineMutationInterceptor({
    required this.repository,
    required this.cache,
    required this.actor,
    required this.offline,
    required this.canEdit,
    required this.hasPermission,
    this.onQueued,
    this.isAdmin,
    this.preferQueue = false,
  });

  factory OfflineMutationInterceptor.fromRef(Ref ref) =>
      OfflineMutationInterceptor(
        preferQueue: true,
        repository: () => ref.read(offlineOutboxRepositoryProvider),
        cache: () => ref.read(offlineCacheStoreProvider),
        actor: () => ref.read(outboxActorScopeProvider),
        offline: () => ref.read(isOfflineProvider),
        canEdit: () => ref.mounted && ref.read(canEditOfflineProvider),
        isAdmin: () => ref.read(permissionStateProvider).isAdmin,
        hasPermission: (key) =>
            ref.read(permissionStateProvider).hasPermission(key),
        onQueued: () => scaffoldMessengerKey.currentState?.showSnackBar(
          const SnackBar(content: Text(offlineSavedMessage)),
        ),
      );

  _Route? _match(RequestOptions options) {
    if (!const {'POST', 'PUT', 'PATCH', 'DELETE'}.contains(options.method) ||
        options.extra[offlineReplayExtraKey] == true ||
        options.extra[offlineBypassExtraKey] == true ||
        options.extra[offlineSkipFallbackExtraKey] == true ||
        !options.path.startsWith('/') ||
        options.path.startsWith('//')) {
      return null;
    }
    final data = options.data;
    if (data != null && data is! Map && data is! FormData) return null;
    if (data is Map &&
        data.keys.any(
          (k) => const {
            'password',
            'new_password',
            'token',
            'access_token',
            'refresh_token',
            'groq_api_key',
            'gigachat_auth_key',
          }.contains(k),
        )) {
      return null;
    }
    final path = OfflineCacheInterceptor.normalizePath(options);
    if (data is FormData &&
        options.method == 'POST' &&
        data.files.isNotEmpty &&
        data.files.every((file) => file.key == 'files') &&
        data.fields.isEmpty &&
        const {
          '/house-works/upload-templates',
          '/work-plans/upload-templates',
          '/work-reports/upload-templates',
        }.contains(path)) {
      return const _Route(
        OutboxOperationType.templateUpload,
        'Загрузка шаблонов ГИС',
        PermissionKey.dataImport,
      );
    }
    if (data is FormData &&
        options.method == 'POST' &&
        data.fields.any((f) => f.key == 'dry_run' && f.value == 'true') &&
        options.queryParameters['dry_run'] != false) {
      final permission = switch (path) {
        '/import/xls' => PermissionKey.accountImport,
        '/accounts/import-apartments/file' => PermissionKey.accountCreate,
        '/data-import/upload' ||
        '/gis/import/portal-bundle' ||
        '/gis/import/houses' ||
        '/gis/import/accounts' ||
        '/gis/import/payment-documents' ||
        '/gis/import/payment-notices' ||
        '/gis/import/acknowledgments' => PermissionKey.dataImport,
        _ => null,
      };
      if (permission != null) {
        return _Route(
          OutboxOperationType.fileImport,
          'Проверка файла',
          permission,
        );
      }
    }
    return _Route.match(path, options.method, data);
  }

  bool _allowed(_Route route) =>
      canEdit() &&
      (route.collection == 'custom_report_preset' &&
              (hasPermission(PermissionKey.accountRead) ||
                  hasPermission(PermissionKey.analyticsRead)) ||
          hasPermission(route.permission) ||
          route.alternative != null && hasPermission(route.alternative!));

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    if (options.method == 'GET' &&
        options.responseType == ResponseType.bytes &&
        options.path.startsWith('/') &&
        options.extra[offlineBypassExtraKey] != true &&
        (options.path.startsWith('/legal-cases/') ||
            options.path.startsWith('/resident-dossiers/') ||
            options.path.startsWith('/incidents/') &&
                options.path.endsWith('/file') ||
            options.path.startsWith('/house-documents/'))) {
      try {
        final repo = repository();
        final scope = actor();
        final pending = await OfflineDocumentFiles.pending(
          options,
          repo,
          scope,
          hasPermission,
        );
        if (pending != null &&
            repo == repository() &&
            scope.organizationId == actor().organizationId &&
            scope.userId == actor().userId) {
          return handler.resolve(pending);
        }
      } catch (error) {
        return handler.reject(
          DioException(requestOptions: options, error: error),
        );
      }
    }
    final route = _match(options);
    if (route == null) return handler.next(options);
    try {
      final scope = actor();
      if (scope.userId <= 0 || scope.organizationId <= 0 || !_allowed(route)) {
        if (offline()) return handler.reject(_denied(options));
        return handler.next(options);
      }
      options.headers.putIfAbsent('Idempotency-Key', () => const Uuid().v4());
      options.extra[_originKey] = (
        repository(),
        scope.organizationId,
        scope.userId,
      );
      // A failed connection enters the durable queue immediately with the
      // original key. Do not retry a potentially committed request in memory.
      options.extra[retrySkipExtraKey] = true;
      final dependent = unresolvedOutboxIds(options.path, {
        'body': options.data is Map
            ? options.data
            : options.data is FormData
            ? _Json.fromEntries((options.data as FormData).fields)
            : null,
        'query': options.queryParameters,
        'projection': null,
      }).isNotEmpty;
      // Project only routes for which an offline response and RBAC policy
      // exist. File validation and template import require the actual result.
      if (!offline() && !dependent &&
          (!preferQueue || route.collection == OutboxOperationType.fileImport ||
           route.collection == OutboxOperationType.templateUpload)) {
        return handler.next(options);
      }
      final response = await _save(options, route, allowSplit: true);
      handler.resolve(response);
    } catch (error) {
      handler.reject(error is DioException ? error : _failure(options, error));
    }
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final options = err.requestOptions;
    if (options.extra[_originKey] == null || options.extra['foreground_receipt'] != null ||
        !isNetworkError(err)) {
      return handler.next(err);
    }
    try {
      final route = _match(options);
      if (route == null || !_allowed(route)) return handler.next(err);
      final scope = actor();
      if (options.extra[_originKey] !=
          (repository(), scope.organizationId, scope.userId)) {
        return handler.next(err);
      }
      if (options.path == '/meters/values/bulk' && !wasNotDelivered(err)) {
        // Splitting an already submitted bulk request would lose its key.
        return handler.next(err);
      }
      handler.resolve(
        await _save(options, route, allowSplit: wasNotDelivered(err)),
      );
    } catch (error) {
      handler.reject(error is DioException ? error : _failure(options, error));
    }
  }

  DioException _denied(RequestOptions request) => DioException(
    requestOptions: request,
    type: DioExceptionType.badResponse,
    response: Response(
      requestOptions: request,
      statusCode: 403,
      data: {'detail': offlineNotPermittedMessage},
    ),
    message: offlineNotPermittedMessage,
  );

  DioException _failure(RequestOptions options, Object error) => DioException(
    requestOptions: options,
    error: error,
    message: 'Не удалось сохранить изменение на устройстве',
  );

  Future<Response<dynamic>> _save(
    RequestOptions options,
    _Route route, {
    required bool allowSplit,
  }) async {
    final repo = repository();
    final store = cache();
    final scope = actor();
    final key = options.headers['Idempotency-Key'] as String;
    final body = options.data;
    final path = OfflineCacheInterceptor.normalizePath(options);
    final data = await repo.transaction(() async {
      final preview = route.collection == OutboxOperationType.fileImport;
      final templates = route.collection == OutboxOperationType.templateUpload;
      if ((preview || templates) && body is FormData) {
        final fields = Map.fromEntries(body.fields);
        final query = _Json.from(options.queryParameters)..remove('device_id');
        if (preview &&
            (fields['dry_run'] != 'true' ||
                query.containsKey('dry_run') &&
                    query['dry_run'].toString() != 'true' ||
                body.files.isEmpty)) {
          throw const FormatException(
            'Для импорта требуется предварительная проверка',
          );
        }
        await repo.enqueue(
          organizationId: scope.organizationId,
          userId: scope.userId,
          idempotencyKey: key,
          operationType: route.collection,
          endpoint: options.path,
          title:
              '${route.title} · ${body.files.map((f) => f.value.filename).join(', ')}',
          payload: {
            'permission': route.permission,
            'query': query,
            'multipart': await repo.staging.stage(body, key),
          },
        );
        return {
          if (preview) 'dry_run': true,
          offlineQueuedExtraKey: true,
          if (preview) 'replaced': query['replace_existing'] == true,
        };
      }
      if (path == '/meters/values/bulk' && allowSplit) {
        final results = <_Json>[];
        final common = _Json.from(body as Map);
        final items = common.remove('items') as List;
        for (final raw in items) {
          final item = _Json.from(raw as Map);
          final meter = item.remove('meter_id') as int;
          final singlePath = '/meters/$meter/values';
          final value = await _project(
            repo,
            store,
            scope,
            options,
            singlePath,
            _Route.match(singlePath, 'POST', item)!,
            {...common, ...item},
            '$key:${results.length}',
          );
          results.add({
            'meter_id': meter,
            'meter_resource_id': item['meter_resource_id'],
            'index': results.length,
            'status': 'saved',
            'value_id': value['id'],
            'value': value,
          });
        }
        return {
          'period': common['period'],
          'saved_count': results.length,
          'error_count': 0,
          'results': results,
        };
      }
      return _project(
        repo,
        store,
        scope,
        options,
        options.path,
        route,
        body,
        key,
      );
    });
    try {
      onQueued?.call();
    } catch (_) {
      // The write is already committed. A disappearing screen cannot undo it.
    }
    return Response<dynamic>(
      requestOptions: options,
      data: data,
      statusCode: options.method == 'POST' ? 201 : 200,
      extra: {offlineQueuedExtraKey: true},
    );
  }

  Future<_Json> _project(
    OfflineOutboxRepository repo,
    OfflineCacheStore store,
    OutboxActorScope scope,
    RequestOptions options,
    String endpoint,
    _Route route,
    dynamic body,
    String key,
  ) async {
    final collection = route.collection;
    final fields = body is FormData
        ? _Json.fromEntries(body.fields)
        : body == null
        ? <String, dynamic>{}
        : _Json.from(body as Map);
    final gisGroup = collection == OfflineCollections.gisParam;
    final create = route.id == null && !route.isList && !gisGroup;
    final delete = options.method == 'DELETE';
    int id = route.id ?? SyncRepository.newTempId();
    if (gisGroup) {
      final prior = (await store.getRecords(collection))
          .where(
            (r) =>
                r['_local_pending'] == true &&
                r['owner_type'] == fields['owner_type'] &&
                r['owner_id'] == fields['owner_id'] &&
                r['group_key'] == fields['group_key'],
          )
          .firstOrNull;
      if (prior?['id'] is int) id = prior!['id'] as int;
    }
    if (route.isList) {
      final parent = route.fields['location_id'] as int;
      final prior = (await store.getRecords(collection, parentId: parent))
          .where(
            (r) =>
                r['_local_pending'] == true &&
                r['year'] == fields['year'] &&
                r['month'] == fields['month'],
          )
          .firstOrNull;
      if (prior?['id'] is int) id = prior!['id'] as int;
    }
    final photos = BuildingPhotoProjection.handles(collection)
        ? BuildingPhotoProjection(store.database, collection)
        : null;
    final previous = photos != null
        ? await photos.get(id)
        : await store.getRecord(collection, '$id');
    final version =
        options.headers['If-Unmodified-Since'] ??
        (previous != null && id > 0 && previous.containsKey('updated_at')
            ? serverVersionOf(previous)
            : null);
    final projection = <String, dynamic>{
      ...?previous,
      ...fields,
      ...route.fields,
      'id': id,
      'organization_id': scope.organizationId,
      '_local_pending': true,
      if (create) 'created_at': DateTime.now().toUtc().toIso8601String(),
      if (photos != null && create) 'url': 'outbox:$key:0',
      if (body is FormData) 'file_name': body.files.firstOrNull?.value.filename,
    };
    if (body is FormData && body.files.isNotEmpty) {
      OfflineDocumentFiles.describe(
        projection,
        collection,
        body.files.first.value,
      );
    }
    if (collection == 'custom_report_preset') {
      if (!create && previous?['can_edit'] != true ||
          (fields['is_shared'] == true || previous?['is_shared'] == true) &&
              isAdmin?.call() != true ||
          !create &&
              fields['is_shared'] == false &&
              previous?['user_id'] != scope.userId) {
        throw _denied(options);
      }
      projection.putIfAbsent('user_id', () => scope.userId);
      projection['can_edit'] = true;
    }
    if (collection == OfflineCollections.residentProfile &&
        fields['mark_verified'] == true &&
        !hasPermission(PermissionKey.residentDossierVerify)) {
      throw _denied(options);
    }
    if (collection == OfflineCollections.maintenanceTask) {
      projection.putIfAbsent('status', () => 'scheduled');
    }
    if (collection == OfflineCollections.accountPhone &&
        fields['phone'] != null) {
      projection['phone_display'] = fields['phone'];
    }
    if (collection == OfflineCollections.residentAnnouncement) {
      final now = DateTime.now().toUtc();
      final starts = DateTime.tryParse('${projection['starts_at']}');
      final expires = DateTime.tryParse('${projection['expires_at']}');
      projection['status'] =
          projection['is_active'] == false || expires?.isAfter(now) == false
          ? 'expired'
          : starts?.isAfter(now) == true
          ? 'scheduled'
          : 'active';
    }
    if (collection == OfflineCollections.paymentPromise) {
      projection.putIfAbsent('status', () => 'active');
    }
    if (collection == OfflineCollections.meter) {
      projection.putIfAbsent('status', () => 'active');
    }
    if (collection == OfflineCollections.meterValue) {
      projection.putIfAbsent('is_active', () => true);
    }
    final query = _Json.from(options.queryParameters)..remove('device_id');
    final saved = await repo.enqueue(
      userId: scope.userId,
      organizationId: scope.organizationId,
      idempotencyKey: key,
      operationType: 'mutation:$collection',
      title:
          '${route.title} · ${delete
              ? 'удаление'
              : create
              ? 'создание'
              : 'изменение'}',
      docId: id,
      endpoint: endpoint,
      method: options.method,
      payload: {
        'permission': route.permission,
        if (collection == 'custom_report_preset') 'report': true,
        'alternative': ?route.alternative,
        'version': ?version,
        'body': body is FormData ? null : body,
        if (body is FormData) 'multipart': await repo.staging.stage(body, key),
        'query': query,
        'projection': projection,
        'previous': previous,
        'create': create,
        'delete': delete,
        'work_list': route.isList,
        if (gisGroup) 'gis_group': true,
      },
    );
    if (saved.docId != id) {
      throw const FormatException('Ключ операции уже использован');
    }
    if (photos != null) {
      await photos.write(id, delete ? null : projection);
      final parent = endpoint.split('/').take(4).join('/');
      await store.invalidateHttpByPathPrefix(parent);
      return projection;
    }
    if (delete) {
      await store.deleteRecord(collection, '$id');
    } else {
      await store.putRecords(collection, [
        OfflineRecord(
          '$id',
          projection,
          parentId: OfflineCacheStore.parentFor(collection, projection),
        ),
      ]);
    }
    // Directory lookups, templates and other houses must stay available
    // after a local edit. Only invalidate this list and its derived view.
    final path = OfflineCacheInterceptor.normalizePath(options);
    if (route.isList) {
      await store.invalidateHttpByPathPrefix(path);
      return projection;
    }
    if (path.startsWith('/gis/')) {
      await store.invalidateHttpPrefixes([
        path.replaceFirst(RegExp(r'/-?\d+$'), ''),
        if (path.startsWith('/gis/details/') &&
            !path.startsWith('/gis/details/pd/'))
          '/gis/details/house-summary',
      ]);
      return projection;
    }
    await store.invalidateHttpByPathPrefix(
      collection == 'custom_report_preset'
          ? '/payment-documents/reports/presets'
          : collection == OfflineCollections.incidentAttachment
          ? '/incidents/${route.fields['incident_id']}/attachments'
          : '/${endpoint.split('/')[1]}',
    );
    return projection;
  }
}
