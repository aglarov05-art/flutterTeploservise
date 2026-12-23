import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Глобальные системные события приложения (авторизация, инвалидация прав).
enum AppEvent {
  logout,
  /// Сервер вернул 403 `permission_denied` — клиентский снэпшот прав устарел
  /// и его нужно перечитать с сервера.
  permissionsStale,
}

/// Нормализованное действие realtime-события.
enum RealtimeAction {
  create,
  update,
  delete,
  reload,
  batchUpsert,
  restore,
  verify,
  reject,
  other;

  static RealtimeAction parse(String? raw) {
    switch ((raw ?? '').toLowerCase().trim()) {
      case 'create':
        return RealtimeAction.create;
      case 'update':
      case 'payment':
      case 'pay':
      case 'pay_auto':
      case 'recalc':
      case 'charge':
      case 'undo':
      case 'redo':
      case 'correct':
      case 'correction':
      case 'stop':
      case 'extend':
      case 'ack':
      case 'transfer_accounts':
      case 'bulk_update':
        return RealtimeAction.update;
      case 'delete':
      case 'self_delete':
        return RealtimeAction.delete;
      case 'reload':
      case 'delete_all':
      case 'clear_data':
      case 'close_period':
      case 'period_close':
      case 'undo_close_period':
      case 'period_close_undo':
      case 'delete_selected_periods':
      case 'period_delete':
      case 'debt_backfill':
      case 'debt_backfill_undo':
      case 'fix_declared_periods':
        return RealtimeAction.reload;
      case 'batch_upsert':
      case 'batch_update':
        return RealtimeAction.batchUpsert;
      case 'restore':
        return RealtimeAction.restore;
      case 'verify':
        return RealtimeAction.verify;
      case 'reject':
        return RealtimeAction.reject;
      default:
        return RealtimeAction.other;
    }
  }
}

/// Типизированное доменное событие от WebSocket / incremental sync.
///
/// Единый контракт (envelope v2, обратно совместимый с v1):
/// позволяет экранам, карточкам, кассе и формам подписываться точечно
/// на нужную сущность / родителя / дом без глобальных HTTP-штормов.
class RealtimeDomainEvent {
  final String entityType;
  final RealtimeAction action;
  final String rawAction;
  final String? entityId;
  final int? entityIdInt;
  final Map<String, dynamic>? entityData;
  final Map<String, dynamic>? changes;
  final String? parentType;
  final int? parentId;
  final int? locationId;
  final List<dynamic>? affectedIds;
  final List<String> affectedScopes;
  final int? organizationId;
  final int? userId;
  final String? actorName;
  // Время записи журнала отличается от версии объекта и от времени приёма.
  final String? loggedAt;
  final String? message;
  final String? messageDetails;
  final String? updatedAt;
  final String? deviceId;
  final int? actionLogId;
  final String? requestId;
  final DateTime receivedAt;

  const RealtimeDomainEvent({
    required this.entityType,
    required this.action,
    required this.rawAction,
    this.entityId,
    this.entityIdInt,
    this.entityData,
    this.changes,
    this.parentType,
    this.parentId,
    this.locationId,
    this.affectedIds,
    this.affectedScopes = const [],
    this.organizationId,
    this.userId,
    this.actorName,
    this.loggedAt,
    this.message,
    this.messageDetails,
    this.updatedAt,
    this.deviceId,
    this.actionLogId,
    this.requestId,
    required this.receivedAt,
  });

  bool get isSystemReload =>
      entityType == 'system' && action == RealtimeAction.reload;

  bool get isBulkReload =>
      action == RealtimeAction.reload || isSystemReload;

  /// Относится ли событие к [targetEntityType] (прямо, через affected_scopes или system.reload).
  bool matchesEntity(String targetEntityType) {
    if (isSystemReload) return true;
    final t = targetEntityType.toLowerCase();
    if (entityType == t) return true;
    if (affectedScopes.contains('all') || affectedScopes.contains(t)) {
      return true;
    }
    return false;
  }

  /// Затрагивает ли событие запись с данным [id].
  bool affectsId(Object id) {
    // Legacy reloads may include an incomplete list. Only a committed
    // notification with explicitly complete keys may narrow a reload.
    if (isBulkReload) {
      if (isSystemReload ||
          changes?['point_reload'] != true ||
          affectedIds == null ||
          affectedIds!.isEmpty) {
        return true;
      }
      return affectedIds!.any((value) => value.toString() == id.toString());
    }
    final idStr = id.toString();
    if (entityId != null && entityId == idStr) return true;
    if (id is int && entityIdInt != null && entityIdInt == id) return true;
    if (affectedIds != null) {
      for (final a in affectedIds!) {
        if (a.toString() == idStr) return true;
      }
    }
    return false;
  }

  /// Разбор сырого словаря `action_sync.data` или записи из `/sync/incremental`.
  factory RealtimeDomainEvent.fromActionMap(Map<String, dynamic> raw) {
    final entityType =
        (raw['entity_type'] as String? ?? '').toLowerCase().trim();
    final rawAction =
        (raw['action_type'] as String? ?? '').toLowerCase().trim();
    final action = RealtimeAction.parse(rawAction);

    final rawId = raw['entity_id'];
    final entityId = rawId?.toString();
    final entityIdInt = _toInt(rawId);

    final entityData = raw['entity_data'] is Map
        ? Map<String, dynamic>.from(raw['entity_data'] as Map)
        : null;
    final changes = raw['changes'] is Map
        ? Map<String, dynamic>.from(raw['changes'] as Map)
        : null;

    final parentType = (raw['parent_type'] ?? changes?['parent_type'])?.toString();
    final parentId = _toInt(raw['parent_id']) ??
        _toInt(changes?['parent_id']) ??
        _toInt(entityData?['account_id']) ??
        _toInt(entityData?['incident_id']) ??
        _toInt(entityData?['payment_document_id']) ??
        _toInt(entityData?['document_id']);

    final locationId = _toInt(raw['location_id']) ??
        _toInt(changes?['location_id']) ??
        _toInt(entityData?['location_id']);

    final rawAffectedIds = raw['affected_ids'] ?? changes?['affected_ids'];
    final affectedIds =
        rawAffectedIds is List ? List<dynamic>.from(rawAffectedIds) : null;

    final rawScopes = raw['affected_scopes'] ?? changes?['affected_scopes'];
    final affectedScopes = <String>{
      if (rawScopes is List) ...rawScopes.map((e) => e.toString().toLowerCase()),
      // Ранее журнал переноса телефонов указывал только родительский ЛС.
      if (entityType == 'account' && action == RealtimeAction.reload &&
          changes?['source'] == 'gis_contacts') 'account_phone',
    }.toList();

    final orgId = _toInt(raw['organization_id']) ??
        _toInt(entityData?['organization_id']);

    final updatedAt = (raw['updated_at'] ??
            entityData?['updated_at'] ??
            raw['timestamp'])
        ?.toString();

    return RealtimeDomainEvent(
      entityType: entityType,
      action: action,
      rawAction: rawAction,
      entityId: entityId,
      entityIdInt: entityIdInt,
      entityData: entityData,
      changes: changes,
      parentType: parentType,
      parentId: parentId,
      locationId: locationId,
      affectedIds: affectedIds,
      affectedScopes: affectedScopes,
      organizationId: orgId,
      userId: _toInt(raw['user_id']),
      // У записи журнала user_name хранит ФИО на момент действия,
      // actor_name в уведомлении может быть сокращённым.
      actorName: raw['user_name']?.toString().trim().isNotEmpty == true
          ? raw['user_name'].toString()
          : raw['actor_name']?.toString(),
      loggedAt: raw['timestamp']?.toString(),
      message: raw['message'] is String ? raw['message'] : null,
      messageDetails: raw['message_details'] is String ? raw['message_details'] : null,
      updatedAt: updatedAt,
      deviceId: raw['device_id']?.toString(),
      actionLogId: _toInt(raw['action_log_id']) ?? _toInt(raw['id']),
      requestId: raw['request_id']?.toString(),
      receivedAt: DateTime.now(),
    );
  }

  static int? _toInt(dynamic v) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }
}

/// Типизированная шина доменных WebSocket-событий и системных событий приложения.
class RealtimeEventBus {
  final _controller = StreamController<RealtimeDomainEvent>.broadcast();
  // Collect a committed burst synchronously. Subscribers to the coalesced
  // stream still run asynchronously, before the next timer or raster frame.
  final _remoteReaders = StreamController<RealtimeDomainEvent>.broadcast(sync: true);
  final _remoteEvents = StreamController<RealtimeDomainEvent>.broadcast();
  final _appEventController = StreamController<AppEvent>.broadcast();
  bool _disposed = false;

  Stream<RealtimeDomainEvent> get all => _controller.stream;

  /// Все события для журнала, который читает данные напрямую с сервера.
  Stream<RealtimeDomainEvent> get remoteEvents => _remoteEvents.stream;

  /// Поток системных событий (`AppEvent.logout`, `AppEvent.permissionsStale`).
  Stream<AppEvent> get appEvents => _appEventController.stream;

  void fireAppEvent(AppEvent event) {
    if (_disposed || _appEventController.isClosed) return;
    _appEventController.add(event);
  }

  /// A server-only view can start its GET once stale HTTP responses have
  /// been invalidated. Drift readers still wait for the local transaction.
  void publishForRemoteReaders(RealtimeDomainEvent event) {
    if (_disposed) return;
    _remoteEvents.add(event);
    _remoteReaders.add(event);
  }

  void publish(RealtimeDomainEvent event, {bool includeRemoteReaders = true}) {
    if (_disposed || _controller.isClosed) return;
    _controller.add(event);
    if (includeRemoteReaders) publishForRemoteReaders(event);
  }

  /// Подписка на события конкретной сущности с опциональными фильтрами.
  Stream<RealtimeDomainEvent> onEntity(
    String entityType, {
    Object? entityId,
    int? parentId,
    int? locationId,
  }) {
    final normalized = entityType.toLowerCase();
    return _controller.stream.where((event) {
      if (!event.matchesEntity(normalized)) return false;
      if (event.isSystemReload) return true;
      if (entityId != null && !event.affectsId(entityId)) return false;
      if (parentId != null &&
          !event.isBulkReload &&
          event.parentId != null &&
          event.parentId != parentId) {
        return false;
      }
      if (locationId != null &&
          !event.isBulkReload &&
          event.locationId != null &&
          event.locationId != locationId) {
        return false;
      }
      return true;
    });
  }

  /// Подписка на несколько типов сущностей со схлопыванием пачки событий
  /// в одно срабатывание за [window]. При Duration.zero объединяем
  /// все сообщения текущего такта, не откладывая серию до затишья.
  ///
  /// Защищает UI от каскада лишних HTTP-перезапросов при массовых операциях
  /// (например, кассовая операция эмитит одновременно `payment_document` и
  /// `cashier_operation`).
  Stream<List<RealtimeDomainEvent>> onEntitiesCoalesced(
    Set<String> entityTypes, {
    bool readsFromServer = false,
    Duration window = Duration.zero,
    bool Function(RealtimeDomainEvent event)? where,
  }) {
    final normalized = entityTypes.map((e) => e.toLowerCase()).toSet();
    late StreamController<List<RealtimeDomainEvent>> out;
    StreamSubscription<RealtimeDomainEvent>? sub;
    Timer? timer;
    final buffer = <RealtimeDomainEvent>[];

    void flush() {
      timer?.cancel();
      timer = null;
      if (_disposed || buffer.isEmpty || out.isClosed) return;
      final batch = List<RealtimeDomainEvent>.from(buffer);
      buffer.clear();
      out.add(batch);
    }

    out = StreamController<List<RealtimeDomainEvent>>.broadcast(
      onListen: () {
        final events = readsFromServer ? _remoteReaders.stream : _controller.stream;
        sub ??= events.listen((event) {
          final matched = event.isSystemReload ||
              normalized.any((t) => event.matchesEntity(t));
          if (!matched) return;
          if (where != null && !event.isSystemReload && !where(event)) return;
          buffer.add(event);
          if (readsFromServer && window == Duration.zero) {
            if (buffer.length == 1) scheduleMicrotask(flush);
          } else {
            timer ??= Timer(window, flush);
          }
        });
      },
      onCancel: () {
        if (!out.hasListener) {
          timer?.cancel();
          timer = null;
          buffer.clear();
          sub?.cancel();
          sub = null;
        }
      },
    );

    return out.stream;
  }

  void dispose() {
    _disposed = true;
    _controller.close();
    _remoteReaders.close();
    _remoteEvents.close();
    _appEventController.close();
  }
}

final realtimeEventBusProvider = Provider<RealtimeEventBus>((ref) {
  ref.keepAlive();
  final bus = RealtimeEventBus();
  ref.onDispose(bus.dispose);
  return bus;
});
