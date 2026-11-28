import 'dart:convert';
import 'dart:io';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../database/database.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';

/// Статусы записи в транзакционной офлайн-очереди кассы (`offline_outbox`).
class OutboxStatus {
  OutboxStatus._();

  static const pending = 'pending';
  static const syncing = 'syncing';
  static const synced = 'synced';
  static const failedNeedsReview = 'failed_needs_review';
}

/// Типы операций в `offline_outbox` (касса + чаты инцидентов).
class OutboxOperationType {
  OutboxOperationType._();

  static const cashierPayment = 'cashier_payment';
  static const cashierPayAuto = 'cashier_pay_auto';
  static const cashierRefund = 'cashier_refund';
  static const cashierRecalc = 'cashier_recalc';
  static const cashierCharge = 'cashier_charge';
  static const cashierCorrection = 'cashier_correction';
  static const cashierRedo = 'cashier_redo';
  static const cashierCreateDocument = 'cashier_create_document';
  static const incidentChatMessage = 'incident_chat_message';

  static bool isCashierOperation(String type) => type.startsWith('cashier_');
  static bool isChatOperation(String type) => type == incidentChatMessage;
}

/// Сводка по текущему состоянию `offline_outbox` для пользователя/организации.
class OutboxSummary {
  final int pending;
  final int syncing;
  final int failedNeedsReview;
  final double pendingAmount;

  const OutboxSummary({
    this.pending = 0,
    this.syncing = 0,
    this.failedNeedsReview = 0,
    this.pendingAmount = 0.0,
  });

  int get unsynced => pending + syncing + failedNeedsReview;
  bool get hasProblems => failedNeedsReview > 0;
  bool get isEmpty => unsynced == 0;
}

/// Текущий контекст изоляции очереди `(organizationId, userId)`.
class OutboxActorScope {
  final int organizationId;
  final int userId;

  const OutboxActorScope({
    required this.organizationId,
    required this.userId,
  });
}

final outboxActorScopeProvider = Provider<OutboxActorScope>((ref) {
  final orgId = ref.watch(currentOrganizationProvider) ?? 0;
  final userId = ref.watch(currentUserProvider).value?.id ?? 0;
  return OutboxActorScope(organizationId: orgId, userId: userId);
});

final offlineOutboxRepositoryProvider = Provider<OfflineOutboxRepository>((ref) {
  return OfflineOutboxRepository(ref.watch(databaseProvider));
});

/// Все несинхронизированные записи текущего кассира (FIFO).
final outboxActiveItemsProvider = StreamProvider<List<OfflineOutboxDb>>((ref) {
  final repo = ref.watch(offlineOutboxRepositoryProvider);
  final scope = ref.watch(outboxActorScopeProvider);
  return repo.watchActiveItems(
    organizationId: scope.organizationId,
    userId: scope.userId,
  );
});

/// Сводные счётчики и сумма по `offline_outbox` (для баннера, чипов и итога смены).
final outboxSummaryProvider = StreamProvider<OutboxSummary>((ref) {
  final repo = ref.watch(offlineOutboxRepositoryProvider);
  final scope = ref.watch(outboxActorScopeProvider);
  return repo.watchSummary(
    organizationId: scope.organizationId,
    userId: scope.userId,
  );
});

/// Ожидающие кассовые операции по конкретному платёжному документу (Optimistic UI).
final outboxDocItemsProvider =
    StreamProvider.family<List<OfflineOutboxDb>, int>((ref, docId) {
  final repo = ref.watch(offlineOutboxRepositoryProvider);
  final scope = ref.watch(outboxActorScopeProvider);
  return repo.watchActiveItemsForDoc(
    organizationId: scope.organizationId,
    userId: scope.userId,
    docId: docId,
  );
});

/// Ожидающие/ошибочные сообщения чата по конкретному инциденту (Optimistic UI).
final outboxChatItemsProvider =
    StreamProvider.family<List<OfflineOutboxDb>, int>((ref, incidentId) {
  final repo = ref.watch(offlineOutboxRepositoryProvider);
  final scope = ref.watch(outboxActorScopeProvider);
  return repo.watchActiveChatItemsForIncident(
    organizationId: scope.organizationId,
    userId: scope.userId,
    incidentId: incidentId,
  );
});

/// Репозиторий персистентной офлайн-очереди кассы (`offline_outbox`).
///
/// Все операции строго изолированы по `(organization_id, user_id)`.
/// Записи НИКОГДА не удаляются молча — только явное подтверждение кассира
/// в «Центре синхронизации» или успешное подтверждение сервером (`synced`).
class OfflineOutboxRepository {
  final AppDatabase _db;
  static const _uuid = Uuid();

  OfflineOutboxRepository(this._db);

  /// Атомарно добавляет операцию в `offline_outbox` со статусом `pending`.
  Future<OfflineOutboxDb> enqueue({
    required int organizationId,
    required int userId,
    String? idempotencyKey,
    required String operationType,
    required String title,
    required String endpoint,
    String method = 'POST',
    required Map<String, dynamic> payload,
    DateTime? clientCreatedAt,
    int? docId,
    double? amount,
    String? accountNumber,
  }) async {
    final key = (idempotencyKey != null && idempotencyKey.trim().isNotEmpty)
        ? idempotencyKey.trim()
        : _uuid.v4();
    final createdUtc = (clientCreatedAt ?? DateTime.now()).toUtc();
    final nowUtc = DateTime.now().toUtc();

    // Гарантируем, что client_tx_id и client_created_at лежат в теле запроса.
    final normalizedPayload = Map<String, dynamic>.from(payload)
      ..putIfAbsent('client_tx_id', () => key)
      ..putIfAbsent('client_created_at', () => createdUtc.toIso8601String());

    final id = await _db.into(_db.offlineOutbox).insert(
          OfflineOutboxCompanion.insert(
            organizationId: Value(organizationId),
            userId: Value(userId),
            idempotencyKey: key,
            operationType: operationType,
            title: title,
            endpoint: endpoint,
            method: Value(method.toUpperCase()),
            payloadJson: jsonEncode(normalizedPayload),
            status: const Value(OutboxStatus.pending),
            retryCount: const Value(0),
            clientCreatedAt: createdUtc,
            updatedAt: nowUtc,
            docId: Value(docId),
            amount: Value(amount),
            accountNumber: Value(accountNumber),
          ),
          mode: InsertMode.insertOrIgnore,
        );

    final row = await (_db.select(_db.offlineOutbox)
          ..where((t) =>
              id > 0 ? t.id.equals(id) : t.idempotencyKey.equals(key)))
        .getSingle();
    return row;
  }

  /// Активные (ещё не синхронизированные) записи кассира строго FIFO.
  Stream<List<OfflineOutboxDb>> watchActiveItems({
    required int organizationId,
    required int userId,
  }) {
    final q = _db.select(_db.offlineOutbox)
      ..where((t) =>
          t.organizationId.equals(organizationId) &
          (userId > 0 ? t.userId.equals(userId) : const Constant(true)) &
          t.status.isNotValue(OutboxStatus.synced))
      ..orderBy([(t) => OrderingTerm.asc(t.clientCreatedAt)]);
    return q.watch();
  }

  /// Активные кассовые записи по конкретному платёжному документу (Optimistic UI).
  Stream<List<OfflineOutboxDb>> watchActiveItemsForDoc({
    required int organizationId,
    required int userId,
    required int docId,
  }) {
    final q = _db.select(_db.offlineOutbox)
      ..where((t) =>
          t.organizationId.equals(organizationId) &
          (userId > 0 ? t.userId.equals(userId) : const Constant(true)) &
          t.docId.equals(docId) &
          t.operationType.like('cashier_%') &
          t.status.isNotValue(OutboxStatus.synced))
      ..orderBy([(t) => OrderingTerm.asc(t.clientCreatedAt)]);
    return q.watch();
  }

  /// Активные сообщения чата по конкретному инциденту (Optimistic UI).
  Stream<List<OfflineOutboxDb>> watchActiveChatItemsForIncident({
    required int organizationId,
    required int userId,
    required int incidentId,
  }) {
    final q = _db.select(_db.offlineOutbox)
      ..where((t) =>
          t.organizationId.equals(organizationId) &
          (userId > 0 ? t.userId.equals(userId) : const Constant(true)) &
          t.docId.equals(incidentId) &
          t.operationType.equals(OutboxOperationType.incidentChatMessage) &
          t.status.isNotValue(OutboxStatus.synced))
      ..orderBy([(t) => OrderingTerm.asc(t.clientCreatedAt)]);
    return q.watch();
  }

  /// Реактивная сводка по очереди (количества и сумма принятых офлайн-платежей).
  Stream<OutboxSummary> watchSummary({
    required int organizationId,
    required int userId,
  }) {
    return watchActiveItems(organizationId: organizationId, userId: userId).map(
      (items) {
        var pending = 0;
        var syncing = 0;
        var failed = 0;
        var totalAmount = 0.0;
        for (final item in items) {
          switch (item.status) {
            case OutboxStatus.syncing:
              syncing++;
              break;
            case OutboxStatus.failedNeedsReview:
              failed++;
              break;
            default:
              pending++;
              break;
          }
          if (item.operationType == OutboxOperationType.cashierPayment ||
              item.operationType == OutboxOperationType.cashierPayAuto) {
            totalAmount += (item.amount ?? 0.0);
          }
        }
        return OutboxSummary(
          pending: pending,
          syncing: syncing,
          failedNeedsReview: failed,
          pendingAmount: totalAmount,
        );
      },
    );
  }

  /// Записи, готовые к отправке прямо сейчас (строго FIFO по `client_created_at`).
  Future<List<OfflineOutboxDb>> getDuePending({
    required int organizationId,
    required int userId,
    DateTime? now,
    bool ignoreSchedule = false,
  }) async {
    final current = (now ?? DateTime.now()).toUtc();
    final q = _db.select(_db.offlineOutbox)
      ..where((t) =>
          t.organizationId.equals(organizationId) &
          (userId > 0 ? t.userId.equals(userId) : const Constant(true)) &
          t.status.equals(OutboxStatus.pending))
      ..orderBy([
        (t) => OrderingTerm.asc(t.clientCreatedAt),
        (t) => OrderingTerm.asc(t.id),
      ]);
    final rows = await q.get();
    if (ignoreSchedule) return rows;
    return rows
        .where((r) => r.nextRetryAt == null || !current.isBefore(r.nextRetryAt!.toUtc()))
        .toList();
  }

  /// Все несинхронизированные записи организации (для финансового предохранителя
  /// закрытия смены/периода и проверки при выходе/смене организации).
  Future<List<OfflineOutboxDb>> getUnsyncedForOrganization(
    int organizationId, {
    int? userId,
    bool cashierOnly = false,
  }) {
    final q = _db.select(_db.offlineOutbox)
      ..where((t) =>
          t.organizationId.equals(organizationId) &
          (userId != null && userId > 0
              ? t.userId.equals(userId)
              : const Constant(true)) &
          (cashierOnly
              ? t.operationType.like('cashier_%')
              : const Constant(true)) &
          t.status.isNotValue(OutboxStatus.synced))
      ..orderBy([(t) => OrderingTerm.asc(t.clientCreatedAt)]);
    return q.get();
  }

  Future<bool> hasUnsyncedForOrganization(
    int organizationId, {
    int? userId,
    bool cashierOnly = false,
  }) async {
    final rows = await getUnsyncedForOrganization(
      organizationId,
      userId: userId,
      cashierOnly: cashierOnly,
    );
    return rows.isNotEmpty;
  }

  Future<OfflineOutboxDb?> getById(int id) {
    return (_db.select(_db.offlineOutbox)..where((t) => t.id.equals(id)))
        .getSingleOrNull();
  }

  /// Сбрасывает «застрявшие» в `syncing` записи после аварийного закрытия приложения.
  Future<int> resetStuckSyncing() {
    return (_db.update(_db.offlineOutbox)
          ..where((t) => t.status.equals(OutboxStatus.syncing)))
        .write(OfflineOutboxCompanion(
      status: const Value(OutboxStatus.pending),
      updatedAt: Value(DateTime.now().toUtc()),
    ));
  }

  Future<void> markSyncing(int id) {
    return (_db.update(_db.offlineOutbox)..where((t) => t.id.equals(id))).write(
      OfflineOutboxCompanion(
        status: const Value(OutboxStatus.syncing),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  Future<void> markSynced(int id) {
    return (_db.update(_db.offlineOutbox)..where((t) => t.id.equals(id))).write(
      OfflineOutboxCompanion(
        status: const Value(OutboxStatus.synced),
        lastErrorRu: const Value(null),
        nextRetryAt: const Value(null),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  Future<void> markPendingRetry(
    int id, {
    required int retryCount,
    String? lastErrorRu,
    DateTime? nextRetryAt,
  }) {
    return (_db.update(_db.offlineOutbox)..where((t) => t.id.equals(id))).write(
      OfflineOutboxCompanion(
        status: const Value(OutboxStatus.pending),
        retryCount: Value(retryCount),
        lastErrorRu: Value(lastErrorRu),
        nextRetryAt: Value(nextRetryAt?.toUtc()),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  Future<void> markFailedNeedsReview(
    int id, {
    required int retryCount,
    required String lastErrorRu,
  }) {
    return (_db.update(_db.offlineOutbox)..where((t) => t.id.equals(id))).write(
      OfflineOutboxCompanion(
        status: const Value(OutboxStatus.failedNeedsReview),
        retryCount: Value(retryCount),
        lastErrorRu: Value(lastErrorRu),
        nextRetryAt: const Value(null),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  /// Возвращает ошибочную запись обратно в `pending` для ручного повтора.
  Future<void> retryItem(int id) {
    return (_db.update(_db.offlineOutbox)..where((t) => t.id.equals(id))).write(
      OfflineOutboxCompanion(
        status: const Value(OutboxStatus.pending),
        nextRetryAt: const Value(null),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  Future<void> retryAllFailed({
    required int organizationId,
    required int userId,
  }) {
    return (_db.update(_db.offlineOutbox)
          ..where((t) =>
              t.organizationId.equals(organizationId) &
              (userId > 0 ? t.userId.equals(userId) : const Constant(true)) &
              t.status.equals(OutboxStatus.failedNeedsReview)))
        .write(
      OfflineOutboxCompanion(
        status: const Value(OutboxStatus.pending),
        nextRetryAt: const Value(null),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  /// Явное удаление записи (для кассы — только после двойного подтверждения;
  /// для сообщений чата также удаляет локальную постоянную копию вложения).
  Future<int> deleteItem(int id) async {
    final existing = await getById(id);
    if (existing != null &&
        existing.operationType == OutboxOperationType.incidentChatMessage) {
      final path = decodePayload(existing)['local_file_path'] as String?;
      if (path != null && path.isNotEmpty) {
        try {
          final file = File(path);
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    }
    return (_db.delete(_db.offlineOutbox)..where((t) => t.id.equals(id))).go();
  }

  /// Пути локальных вложений чата, которые всё ещё ждут отправки (для уборки осиротевших).
  Future<Set<String>> pendingChatAttachmentPaths() async {
    final rows = await (_db.select(_db.offlineOutbox)
          ..where((t) =>
              t.operationType.equals(OutboxOperationType.incidentChatMessage) &
              t.status.isNotValue(OutboxStatus.synced)))
        .get();
    return {
      for (final r in rows)
        if (decodePayload(r)['local_file_path'] case final String p
            when p.isNotEmpty)
          p,
    };
  }

  /// Декодирует сохранённый JSON тела операции.
  static Map<String, dynamic> decodePayload(OfflineOutboxDb item) {
    try {
      final decoded = jsonDecode(item.payloadJson);
      return decoded is Map<String, dynamic>
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }
}
