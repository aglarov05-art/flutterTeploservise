import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/database.dart';
import '../models/location_models.dart' show HouseBuildingKind, HouseDirectorySort, noBoilerBalanceReason, houseBalance;
import '../utils/address_search_helper.dart';
import '../utils/app_logger.dart';
import 'offline_blob_store.dart';
import 'tenant_service.dart';

typedef AddressSearchSql = ({
  String whereClause,
  List<Variable> whereArgs,
  String orderBy,
  List<Variable> orderArgs,
});

final offlineCacheStoreProvider = Provider<OfflineCacheStore>((ref) {
  return OfflineCacheStore(
    ref.watch(databaseProvider),
    organizationId: ref.watch(currentOrganizationProvider),
    isRsoOnly: ref.watch(currentOrganizationFunctionProvider.select((fn) => fn.isRsoOnly)),
  );
});

/// Коллекции предзагруженных записей ([CachedRecords.collection]).
class OfflineCollections {
  static const account = 'account';
  static const incidentAttachment = 'incident_attachment';
  static const incidentComment = 'incident_comment';
  static const chatReadPending = 'chat_read_pending';
  static const paymentDocument = 'payment_document';
  static const managementCompany = 'management_company';
  static const user = 'user';
  static const orgRequisites = 'org_requisites';
  static const tariff = 'tariff';
  static const extraService = 'extra_service';
  static const cashierShift = 'cashier_shift';
  static const benefit = 'benefit';
  static const subsidy = 'subsidy';
  static const debtNotice = 'debt_notice';
  static const paymentPromise = 'payment_promise';
  static const meterReading = 'meter_reading';
  static const meter = 'meter';
  static const meterValue = 'meter_value';
  static const resident = 'resident';
  static const residentAnnouncement = 'resident_announcement';
  static const gisExecutor = 'gis_executor';
  static const houseDocument = 'house_document';
  static const legalCase = 'legal_case';
  static const receiptReconcile = 'receipt_reconcile';
  static const receiptReconcileBatch = 'receipt_reconcile_batch';
  static const xlsPaymentDetail = 'xls_payment_detail';
  static const cashierOperation = 'cashier_operation';
  static const accountExtraService = 'account_extra_service';
  static const accountPhone = 'account_phone';
  static const residentProfile = 'resident_profile';
  static const residentDocument = 'resident_document';
  static const gisParam = 'gis_param';
  static const gisEntrance = 'gis_entrance';
  static const gisLift = 'gis_lift';
  static const gisRoom = 'gis_room';
  static const gisBasis = 'gis_basis';
  static const houseWork = 'house_work';
  static const workPlan = 'work_plan';
  static const workReport = 'work_report';
  static const networkNode = 'network_node';
  static const pipeSegment = 'pipe_segment';
  static const pipeInspection = 'pipe_inspection';
  static const boilerEquipment = 'boiler_equipment';
  static const equipmentComponent = 'equipment_component';
  static const equipmentDocument = 'equipment_document';
  static const equipmentChangeLog = 'equipment_change_log';
  static const equipmentTables = {boilerEquipment, equipmentComponent, equipmentDocument, equipmentChangeLog};
  static const telemetryLatest = 'telemetry_latest';
  static const telemetryEvent = 'telemetry_event';
  static const maintenanceTask = 'maintenance_task';
  static const actionLog = 'action_log';
  static const whatsappDirectory = 'whatsapp_directory';
  static const whatsappDelivery = 'whatsapp_delivery';
  static const whatsappMessage = 'whatsapp_message';
  static const whatsappEvent = 'whatsapp_event';
  static const whatsappCampaign = 'whatsapp_campaign';
  static const whatsappConversation = 'whatsapp_conversation';

  /// Сервер перечисляет только доступные пользователю разделы в /sync/status.
  /// Для каждого известного раздела фиксируем локальную коллекцию, корень
  /// запросов (для защиты от гонок с WS) и подпись индикатора прогресса.
  static const bootstrap = <String, (String, String, String)>{
    'incident_comments': (incidentComment, '/incidents', 'История чатов'),
    'incident_attachments': (incidentAttachment, '/incidents', 'Документы инцидентов'),
    'accounts': (account, '/accounts', 'Лицевые счета'),
    'payment_documents': (paymentDocument, '/payment-documents', 'Платёжные документы'),
    'xls_payment_details': (xlsPaymentDetail, '/payment-documents', 'Платежи из XLS'),
    'cashier_operations': (cashierOperation, '/payment-documents', 'Операции кассы'),
    'account_extra_services': (accountExtraService, '/extra-services', 'Услуги абонентов'),
    'account_phones': (accountPhone, '/accounts', 'Телефоны'),
    'meters': (meter, '/meters', 'Приборы учёта'),
    'meter_values': (meterValue, '/meters', 'Показания приборов'),
    'meter_readings': (meterReading, '/meter-readings', 'История показаний'),
    'benefits': (benefit, '/benefits', 'Льготы'),
    'subsidies': (subsidy, '/subsidies', 'Субсидии'),
    'debt_notices': (debtNotice, '/debt-notices', 'Претензии'),
    'legal_cases': (legalCase, '/legal-cases', 'Судебные дела'),
    'payment_promises': (paymentPromise, '/activity-monitor', 'Обещания оплаты'),
    'receipt_reconcile': (receiptReconcile, '/receipt-reconcile', 'Сверка чеков'),
    'receipt_reconcile_batches': (receiptReconcileBatch, '/receipt-reconcile', 'Пакеты чеков'),
    'residents': (resident, '/residents', 'Жильцы'),
    'resident_profiles': (residentProfile, '/resident-dossiers', 'Досье жильцов'),
    'resident_documents': (residentDocument, '/resident-dossiers', 'Документы жильцов'),
    'announcements': (residentAnnouncement, '/announcements', 'Объявления'),
    'gis_params': (gisParam, '/gis', 'Параметры ГИС'),
    'gis_entrances': (gisEntrance, '/gis', 'Подъезды'),
    'gis_lifts': (gisLift, '/gis', 'Лифты'),
    'gis_rooms': (gisRoom, '/gis', 'Помещения'),
    'gis_bases': (gisBasis, '/gis', 'Основания'),
    'gis_executors': (gisExecutor, '/gis', 'Исполнители'),
    'gis_pd_penalties': ('gis_pd_penalty', '/gis', 'Пени'),
    'gis_pd_debts': ('gis_pd_debt', '/gis', 'Долги'),
    'gis_pd_energy': ('gis_pd_energy', '/gis', 'Энергоресурсы'),
    'gis_pd_requisites': ('gis_pd_requisite', '/gis', 'Реквизиты ПД'),
    'gis_pd_service_statuses': ('gis_pd_service_status', '/gis', 'Статусы услуг'),
    'gis_pd_payment_notices': ('gis_pd_payment_notice', '/gis', 'Извещения'),
    'house_documents': (houseDocument, '/house-documents', 'Документы домов'),
    'house_works': (houseWork, '/house-works', 'Работы по домам'),
    'work_plans': (workPlan, '/work-plans', 'Планы работ'),
    'work_reports': (workReport, '/work-reports', 'Отчёты о работах'),
    'network_nodes': (networkNode, '/heating-network', 'Узлы теплосетей'),
    'pipe_segments': (pipeSegment, '/heating-network', 'Участки теплосетей'),
    'pipe_inspections': (pipeInspection, '/heating-network', 'Осмотры теплосетей'),
    'boiler_equipment': (boilerEquipment, '/equipment', 'Оборудование'),
    'equipment_components': (equipmentComponent, '/equipment', 'Узлы оборудования'),
    'equipment_documents': (equipmentDocument, '/equipment', 'Схемы и паспорта'),
    'equipment_change_logs': (equipmentChangeLog, '/equipment', 'История обслуживания'),
    'telemetry_latest': (telemetryLatest, '/telemetry', 'Снимки котельных'),
    'telemetry_events': (telemetryEvent, '/boiler-houses', 'События котельных'),
    'maintenance_tasks': (maintenanceTask, '/boiler-houses', 'Техническое обслуживание'),
    'action_logs_recent': (actionLog, '/action-logs', 'Журнал действий'),
    'whatsapp_directory': (whatsappDirectory, '/whatsapp', 'Получатели WhatsApp'),
    'whatsapp_deliveries': (whatsappDelivery, '/whatsapp', 'Доставка сообщений'),
    'whatsapp_events': (whatsappEvent, '/whatsapp', 'Журнал рассылок'),
    'whatsapp_messages': (whatsappMessage, '/whatsapp', 'История переписки'),
    'whatsapp_campaigns': (whatsappCampaign, '/whatsapp', 'Рассылки'),
    'whatsapp_conversations': (whatsappConversation, '/whatsapp', 'Диалоги'),
  };

  static final sectionNames = {for (final item in bootstrap.entries) item.value.$1: item.key};
}

/// Запись для [OfflineCacheStore.putRecords].
class OfflineRecord {
  final String id;
  final int? parentId;
  final Map<String, dynamic> json;

  const OfflineRecord(this.id, this.json, {this.parentId});
}

/// Хранилище данных для работы без сети.
///
/// Два слоя:
/// - **HTTP-кэш** — ответ каждого успешного GET по ключу запроса.
///   Покрывает любой экран, который хоть раз открывался онлайн.
/// - **Записи** — предзагруженные целиком коллекции (лицевые счета,
///   платёжные документы, УК, пользователи). Из них собираются ответы на
///   запросы, которых в HTTP-кэше нет: например, список счетов дома,
///   который пользователь ни разу не открывал. См. [OfflineResolver].
class OfflineCacheStore {
  final AppDatabase _db;
  AppDatabase get database => _db;

  final int? organizationId;
  final bool isRsoOnly;
  OfflineCacheStore(this._db, {this.organizationId, this.isRsoOnly = false});

  // Состояние дома обновляется независимо от снимков ЛС и ПД. Заглушки
  // при неполной синхронизации не содержат достоверной привязки.
  // Та же логика, что и в houseBalance. NULL при отсутствии дома позволяет
  // использовать статус из снимка ЛС или ПД.
  String get houseOffBalanceSql => '''
    CASE
      WHEN h.backend_id IS NULL OR h.off_balance_manual = 1 THEN h.is_off_balance
      WHEN ${isRsoOnly ? 1 : 0} = 1 AND coalesce(h.boiler_house_id, 0) = 0 THEN 1
      WHEN h.off_balance_reason = '$noBoilerBalanceReason' THEN 0
      ELSE h.is_off_balance
    END
  ''';

  static const documentLocationSql = r"coalesce(a.parent_id,json_extract(d.body,'$.location_id'))";
  static const documentSourceSql = '''
    FROM cached_records d
    LEFT JOIN cached_records a ON a.collection='account' AND a.record_id=cast(d.parent_id AS TEXT)
    LEFT JOIN saved_locations h ON h.backend_id=$documentLocationSql AND h.is_stub=0
  ''';

  String get documentOffBalanceSql =>
      "coalesce($houseOffBalanceSql,json_extract(d.body,'\$.is_off_balance'),json_extract(a.body,'\$.is_off_balance'),0)";

  // A GET started before a WS mutation must not restore a stale response.
  // Tokens are local to the database handle, so an org switch fences old reads.
  final _versions = <String, int>{};
  int _epoch = 0;

  String _root(String path) => path.split('/').where((s) => s.isNotEmpty).firstOrNull ?? '';
  Object version(String path) => (this, _epoch, _versions[_root(path)] ?? 0);

  Future<bool> saveIfCurrent(String path, Object token, Future<void> Function() save) =>
      _db.transaction(() async {
        if (token != version(path)) return false;
        await save();
        return true;
      });

  static String? warmSection(String collection) => switch (collection) {
    OfflineCollections.account => 'accounts',
    OfflineCollections.paymentDocument => 'payment_documents',
    OfflineCollections.user => 'users',
    OfflineCollections.managementCompany => 'management_companies',
    OfflineCollections.tariff || OfflineCollections.extraService => 'tariffs',
    OfflineCollections.orgRequisites => 'org_requisites',
    OfflineCollections.cashierShift => 'cashier_shift',
    _ => OfflineCollections.sectionNames[collection],
  };

  static int? parentFor(String collection, Map<String, dynamic> data, {int? fallback}) {
    final field = switch (collection) {
      OfflineCollections.whatsappDelivery || OfflineCollections.whatsappEvent => 'campaign_id',
      OfflineCollections.whatsappMessage => 'conversation_id',
      OfflineCollections.account ||
      OfflineCollections.houseDocument ||
      OfflineCollections.meter ||
      OfflineCollections.houseWork ||
      OfflineCollections.workPlan ||
      OfflineCollections.workReport ||
      OfflineCollections.gisLift ||
      OfflineCollections.gisEntrance => 'location_id',
      OfflineCollections.incidentComment || OfflineCollections.incidentAttachment => 'incident_id',
      'gis_pd_penalty' ||
      'gis_pd_debt' ||
      'gis_pd_energy' ||
      'gis_pd_requisite' ||
      OfflineCollections.cashierOperation => 'payment_document_id',
      OfflineCollections.pipeInspection => 'pipe_segment_id',
      OfflineCollections.telemetryEvent ||
      OfflineCollections.telemetryLatest ||
      OfflineCollections.boilerEquipment ||
      OfflineCollections.equipmentComponent ||
      OfflineCollections.equipmentDocument ||
      OfflineCollections.equipmentChangeLog ||
      OfflineCollections.maintenanceTask => 'boiler_house_id',
      OfflineCollections.meterValue => 'meter_id',
      OfflineCollections.paymentDocument ||
      OfflineCollections.benefit ||
      OfflineCollections.subsidy ||
      OfflineCollections.debtNotice ||
      OfflineCollections.paymentPromise ||
      OfflineCollections.meterReading ||
      OfflineCollections.resident ||
      OfflineCollections.residentDocument ||
      OfflineCollections.residentProfile ||
      OfflineCollections.xlsPaymentDetail ||
      OfflineCollections.accountPhone ||
      OfflineCollections.accountExtraService ||
      OfflineCollections.gisRoom ||
      OfflineCollections.gisBasis ||
      OfflineCollections.legalCase ||
      OfflineCollections.receiptReconcile => 'account_id',
      _ => null,
    };
    if (field == null || !data.containsKey(field)) return fallback;
    return int.tryParse(data[field].toString());
  }

  Future<Set<int>> pendingAccountIds() async {
    final rows =
        await (_db.select(_db.pendingChanges)..where(
              (r) =>
                  r.entityType.equals(OfflineCollections.account) &
                  r.syncStatus.isNotIn(const ['synced', 'resolved']),
            ))
            .get();
    return {
      for (final row in rows)
        if (row.entityId != null) row.entityId!,
    };
  }

  Future<void> invalidateAllHttp() async {
    _epoch++;
    await _db.delete(_db.httpCacheEntries).go();
  }

  /// При отзыве доступа нельзя сохранять даже оптимистичные копии. Сами
  /// команды, вложения к ним и ключи идемпотентности остаются в очереди.
  /// Точный HTTP-кэш может содержать данные сразу из нескольких разделов.
  Future<void> purgeRevoked(Set<String> collections) async {
    if (collections.isEmpty) return;
    final sections = collections.map(warmSection).whereType<String>().toSet();
    await _db.transaction(() async {
      await invalidateAllHttp();
      await OfflineBlobStore(_db).clearCache();
      if (collections.contains(OfflineCollections.telemetryLatest)) {
        await _db.delete(_db.boilerTelemetryLatestLocal).go();
      }
      if (collections.contains(OfflineCollections.boilerEquipment)) {
        await (_db.delete(_db.boilerEquipmentUnitsLocal)..where((r) => r.syncStatus.equals('synced'))).go();
      }
      if (collections.contains(OfflineCollections.equipmentComponent)) {
        await (_db.delete(_db.equipmentComponentsLocal)..where((r) => r.syncStatus.equals('synced'))).go();
      }
      if (collections.contains(OfflineCollections.equipmentDocument)) {
        await (_db.delete(_db.equipmentDocumentsLocal)..where((r) => r.backendId.isBiggerThanValue(0))).go();
      }
      if (collections.contains(OfflineCollections.equipmentChangeLog)) {
        await (_db.delete(_db.equipmentChangeLogsLocal)..where((r) => r.backendId.isBiggerThanValue(0))).go();
      }
      if (collections.contains(OfflineCollections.incidentComment)) {
        await (_db.delete(_db.cachedRecords)..where((r) => r.collection.equals(OfflineCollections.chatReadPending))).go();
        await (_db.delete(_db.incidentComments)..where((r) => r.backendId.isBiggerThanValue(0))).go();
        await (_db.delete(_db.syncMetadata)..where((r) => r.syncKey.like('chat_synced_at_%'))).go();
      }
      await (_db.delete(_db.cachedRecords)..where(
            (r) =>
                r.collection.isIn(collections) |
                (r.collection.equals(_revisions) & r.recordId.isIn(sections)),
          ))
          .go();
      await (_db.delete(_db.syncMetadata)..where(
            (r) => r.syncKey.isIn([
              'offline:all',
              for (final section in sections) 'offline:$section',
              if (collections.contains(OfflineCollections.paymentDocument)) 'offline:payment_documents_full',
              if (collections.contains(OfflineCollections.tariff)) 'offline:billing_periods',
              if (collections.contains('custom_report_preset')) 'offline:presets',
            ]),
          ))
          .go();
    });
  }

  /// Запоминаем состав разрешённых разделов, включая ещё не загруженные.
  /// Тогда отзыв прав удаляет и ответы, открытые до первого полного прогрева.
  Future<void> checkAccess(Map<String, bool> readable) async {
    const key = 'readable_collections';
    final saved = await getRecord(_revisions, key);
    final removed = <String>{};
    for (final entry in readable.entries) {
      if (!entry.value &&
          (saved?[entry.key] == true || saved?[entry.key] == null && await hasCollection(entry.key))) {
        removed.add(entry.key);
      }
    }
    final changed =
        saved == null ||
        saved.length != readable.length ||
        readable.entries.any((entry) => saved[entry.key] != entry.value);
    if (removed.isEmpty && !changed) return;
    await _db.transaction(() async {
      await purgeRevoked(removed);
      await putRecords(_revisions, [OfflineRecord(key, Map<String, dynamic>.of(readable))]);
    });
  }

  Future<void> invalidateRecords(String collection, {Set<int> preserve = const {}}) async {
    await replaceRecords(collection, const [], preserve: preserve);
    final section = warmSection(collection);
    if (section != null) {
      await deleteRecord(_revisions, section);
      await (_db.delete(_db.syncMetadata)..where(
            (t) => t.syncKey.isIn([
              'offline:$section',
              'offline:all',
              if (collection == OfflineCollections.paymentDocument) 'offline:payment_documents_full',
            ]),
          ))
          .go();
    }
  }

  /// Предел числа ответов в HTTP-кэше: при превышении удаляются самые
  /// старые. Ключи с параметрами поиска размножаются быстро.
  static const maxHttpEntries = 3000;

  /// Ответы старше этого удаляются при очистке — на них уже не стоит
  /// полагаться даже без сети.
  static const httpEntryTtl = Duration(days: 30);

  // ---------------------------------------------------------------------
  // HTTP-кэш
  // ---------------------------------------------------------------------

  /// [body] — уже сериализованный JSON ответа.
  Future<void> putHttp(String key, String path, String body, int statusCode) async {
    try {
      await _db
          .into(_db.httpCacheEntries)
          .insertOnConflictUpdate(
            HttpCacheEntriesCompanion.insert(
              cacheKey: key,
              path: path,
              body: body,
              statusCode: Value(statusCode),
              savedAt: DateTime.now(),
            ),
          );
    } catch (e) {
      logDebug('⚠️ [OfflineCache] HTTP save failed for $path: $e');
    }
  }

  Future<HttpCacheEntryDb?> getHttp(String key) async {
    try {
      return await (_db.select(_db.httpCacheEntries)..where((t) => t.cacheKey.equals(key))).getSingleOrNull();
    } catch (e) {
      logDebug('⚠️ [OfflineCache] HTTP read failed: $e');
      return null;
    }
  }

  /// Удаляет HTTP-кэш по префиксу пути (например `/tariffs`, `/payment-documents`).
  /// Вызывается при получении WS-события, чтобы кэш GET-ответов не отдавал устаревшие данные.
  Future<void> invalidateHttpByPathPrefix(String pathPrefix) => invalidateHttpPrefixes([pathPrefix]);

  /// Fence every affected request before yielding, then scan the HTTP cache once.
  Future<void> invalidateHttpPrefixes(Iterable<String> prefixes) async {
    final unique = prefixes.toSet();
    if (unique.isEmpty) return;
    for (final root in unique.map(_root).toSet()) {
      _versions[root] = (_versions[root] ?? 0) + 1;
    }
    final paths = unique.where((p) => !unique.any((other) => p != other && p.startsWith('$other/')));
    await (_db.delete(
      _db.httpCacheEntries,
    )..where((t) => paths.map((path) => t.path.like('$path%')).reduce((a, b) => a | b))).go();
  }

  /// Реактивный поток записей коллекции из Drift (`CachedRecords`).
  Stream<List<Map<String, dynamic>>> watchRecords(String collection, {int? parentId}) {
    final q = _db.select(_db.cachedRecords)..where((t) => t.collection.equals(collection));
    if (parentId != null) {
      q.where((t) => t.parentId.equals(parentId));
    }
    return q.watch().map((rows) => [for (final r in rows) ?_decode(r.body)]);
  }

  /// Удаляет устаревшие ответы и держит кэш в пределах [maxHttpEntries].
  Future<void> pruneHttp() async {
    try {
      // A process terminated in the middle of a warm-up cannot run finally.
      final abandoned = DateTime.now().subtract(const Duration(days: 1));
      await (_db.delete(
        _db.cachedRecords,
      )..where((r) => r.collection.like('stage:%') & r.savedAt.isSmallerThanValue(abandoned))).go();
      final cutoff = DateTime.now().subtract(httpEntryTtl);
      await (_db.delete(_db.httpCacheEntries)..where((t) => t.savedAt.isSmallerThanValue(cutoff))).go();
      await _db.customStatement(
        'DELETE FROM ${_db.httpCacheEntries.actualTableName} '
        'WHERE cache_key NOT IN ('
        'SELECT cache_key FROM ${_db.httpCacheEntries.actualTableName} '
        'ORDER BY saved_at DESC LIMIT $maxHttpEntries)',
      );
    } catch (e) {
      logDebug('⚠️ [OfflineCache] prune failed: $e');
    }
  }

  // ---------------------------------------------------------------------
  // Предзагруженные записи
  // ---------------------------------------------------------------------

  Future<void> putRecords(String collection, List<OfflineRecord> records) async {
    if (records.isEmpty) return;
    final now = DateTime.now();
    await _db.batch((batch) {
      for (final r in records) {
        batch.insert(
          _db.cachedRecords,
          CachedRecordsCompanion.insert(
            collection: collection,
            recordId: r.id,
            parentId: Value(r.parentId),
            body: jsonEncode(r.json),
            savedAt: now,
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }

  /// Pages are staged under a private collection. Readers keep the previous
  /// complete snapshot until the final transaction swaps the entire window.
  Future<void> publishStaged(String stage, String collection, Set<int> dirty) async {
    await _db.transaction(() async {
      final keys = {...dirty, ...await pendingMutationIds(collection)}.map((id) => id.toString()).toList();
      final del = _db.delete(_db.cachedRecords)
        ..where((r) => r.collection.equals(collection) & r.recordId.like('-%').not());
      final update = _db.update(_db.cachedRecords)..where((r) => r.collection.equals(stage));
      if (keys.isNotEmpty) {
        del.where((r) => r.recordId.isNotIn(keys));
        update.where((r) => r.recordId.isNotIn(keys));
      }
      await del.go();
      await update.write(CachedRecordsCompanion(collection: Value(collection)));
      await markWarmed(warmSection(collection)!);
    });
  }

  Future<void> discardStaged(String stage) async {
    await (_db.delete(_db.cachedRecords)..where((r) => r.collection.equals(stage))).go();
  }

  /// Полная замена коллекции (или её части с данным [parentId]) свежими
  /// данными с сервера — так уходят записи, удалённые на сервере.
  Future<void> replaceRecords(
    String collection,
    List<OfflineRecord> records, {
    int? parentId,
    DateTime? olderThan,
    Set<int> preserve = const {},
  }) async {
    await _db.transaction(() async {
      final del = _db.delete(_db.cachedRecords)
        ..where((t) => t.collection.equals(collection))
        // Записи, созданные без сети (временный отрицательный id), на
        // сервере ещё нет — серверная выборка их не содержит, но удалять
        // их нельзя.
        ..where((t) => t.recordId.like('-%').not());
      if (parentId != null) del.where((t) => t.parentId.equals(parentId));
      if (olderThan != null) del.where((t) => t.savedAt.isSmallerThanValue(olderThan));
      final keys = {...preserve, ...await pendingMutationIds(collection)}.map((id) => id.toString()).toSet();
      if (keys.isNotEmpty) del.where((t) => t.recordId.isNotIn(keys));
      await del.go();
      await putRecords(
        collection,
        keys.isEmpty ? records : records.where((r) => !keys.contains(r.id)).toList(),
      );
    });
  }

  /// Даже удалённые локально записи нужно защищать до подтверждения сервера.
  /// Пустой список в CachedRecords сам по себе не отличает удаление от промаха.
  Future<Set<int>> pendingMutationIds(String collection) async {
    final q = _db.select(_db.offlineOutbox)
      ..where((r) => r.status.equals('synced').not() & r.operationType.equals('mutation:$collection'));
    final owner = await _ownerId();
    if (owner != null) q.where((r) => r.userId.equals(owner));
    if (organizationId != null) q.where((r) => r.organizationId.equals(organizationId!));
    return {for (final row in await q.get()) ?row.docId};
  }

  Future<int?> _ownerId() async => (await (_db.select(
    _db.syncMetadata,
  )..where((r) => r.syncKey.equals(_ownerKey))).getSingleOrNull())?.lastActionId;

  /// Исключаем оплаты, подтверждённые снимком сервера до получения
  /// ответа на POST. Полный журнал кассы для печати дома не загружаем.
  Future<List<OfflineOutboxDb>> pendingCashierOperations({int? docId}) async {
    final userId = await _ownerId();
    if (userId == null || userId <= 0 || organizationId == null) return [];
    final q = _db.select(_db.offlineOutbox)
      ..where(
        (r) =>
            r.organizationId.equals(organizationId!) &
            r.userId.equals(userId) &
            r.operationType.like('cashier!_%', escapeChar: '!') &
            r.status.isIn(const ['pending', 'syncing']),
      );
    if (docId != null) q.where((r) => r.docId.equals(docId));
    q.orderBy([(r) => OrderingTerm.asc(r.id)]);
    final pending = await q.get();
    final docs = {for (final item in pending) ?item.docId};
    if (docs.isEmpty) return [];
    final confirmed = <String>{};
    final ids = docs.toList();
    for (var i = 0; i < ids.length; i += 500) {
      final batch = ids.skip(i).take(500);
      for (final row in await getRecords(OfflineCollections.cashierOperation, parentIds: batch)) {
        if (row['client_tx_id'] case final String key) confirmed.add(key);
      }
    }
    return [for (final item in pending)
      if (item.docId != null && !confirmed.contains(item.idempotencyKey)) item];
  }

  /// Операции, принятые кассиром на этом устройстве, дополняют снимок
  /// сервера только в границах его сессии. Повторы с тем же client_tx_id
  /// не учитываются второй раз при обрыве сети после фиксации платежа.
  Future<List<Map<String, dynamic>>> cashierOperations({int? docId}) async {
    final rows = await getRecords(OfflineCollections.cashierOperation, parentId: docId);
    final pending = await pendingCashierOperations(docId: docId);
    for (final item in pending) {
      final data = _decode(item.payloadJson);
      final doc = await getRecord(OfflineCollections.paymentDocument, '${item.docId}');
      final created = item.clientCreatedAt.toIso8601String();
      rows.add({
        ...?data,
        'id': -item.id,
        'payment_document_id': item.docId,
        'account_id': doc?['account_id'],
        'account_number': item.accountNumber ?? doc?['account_number'],
        'location_id': doc?['location_id'],
        'boiler_house_id': doc?['boiler_house_id'],
        'operation_type': item.operationType == 'cashier_pay_auto'
            ? 'payment'
            : item.operationType.substring('cashier_'.length),
        'operation_label': '${item.title} · ожидает отправки',
        'client_tx_id': item.idempotencyKey,
        'tx_group_id': item.idempotencyKey,
        'payment_date': data?['payment_date'] ?? created.substring(0, 10),
        'created_at': created,
        'created_by': item.userId,
        'amount': item.amount ?? data?['amount'],
        'is_undone': false,
        '_local_pending': true,
      });
    }
    return rows;
  }

  static const _revisions = 'bootstrap_revisions';

  /// A completed empty section still needs the next create event. Only
  /// revisions published together with their data count as complete.
  Future<Set<String>> installedProjections(Set<String> scopes, {required bool full}) async {
    final candidates = <String>{
      for (final name in OfflineCollections.sectionNames.keys)
        if (full || scopes.contains(name)) name,
      if (scopes.contains('account')) OfflineCollections.accountPhone,
      if (scopes.contains('meter_value')) OfflineCollections.meterReading,
      if (scopes.contains('payment_document')) OfflineCollections.xlsPaymentDetail,
      if (scopes.contains('extra_service_subscriber')) OfflineCollections.accountExtraService,
      if (scopes.contains('receipt_reconcile')) OfflineCollections.receiptReconcileBatch,
      if (scopes.contains('gis_parameter')) OfflineCollections.gisParam,
      if (scopes.contains('gis_account_basis')) OfflineCollections.gisBasis,
      if (scopes.contains('boiler_equipment_unit') ||
          scopes.contains('equipment_component') ||
          scopes.contains('equipment_document'))
        OfflineCollections.boilerEquipment,
      if (scopes.contains('boiler_telemetry_alert')) OfflineCollections.telemetryEvent,
      if (scopes.contains('whatsapp_dialog')) ...[
        OfflineCollections.whatsappConversation,
        OfflineCollections.whatsappMessage,
      ],
      if (scopes.contains('whatsapp_campaign')) ...[
        OfflineCollections.whatsappDelivery,
        OfflineCollections.whatsappEvent,
      ],
      if (scopes.any(const {
        'account', 'account_phone', 'saved_location', 'resident', 'resident_profile',
        'payment_document', 'cashier_operation', 'whatsapp_dialog', 'whatsapp_campaign',
        'whatsapp_settings',
      }.contains)) OfflineCollections.whatsappDirectory,
    };
    final sections = candidates.map((name) => OfflineCollections.sectionNames[name]!).toSet();
    if (sections.isEmpty) return {};
    final installed = await (_db.select(
      _db.cachedRecords,
    )..where((t) => t.collection.equals(_revisions) & t.recordId.isIn(sections))).get();
    return {for (final r in installed) OfflineCollections.bootstrap[r.recordId]!.$1};
  }

  Future<bool> matchesRevision(String section, Map info) async {
    if (info['count'] is! int || (info['watermark'] ?? '').toString().isEmpty) return false;
    final saved = await getRecord(_revisions, section);
    if (saved == null || saved['count'] != info['count'] || saved['watermark'] != info['watermark']) {
      return false;
    }
    return await countServerRecords(OfflineCollections.bootstrap[section]!.$1) == info['count'];
  }

  Future<void> saveRevision(String section, Map info) async {
    await putRecords(_revisions, [
      OfflineRecord(section, {'watermark': info['watermark'], 'count': info['count']}),
    ]);
  }

  /// Правка записи без сети: поля из [changes] поверх сохранённого JSON.
  /// Возвращает обновлённую запись (null — записи в кэше нет).
  Future<Map<String, dynamic>?> mergeRecord(
    String collection,
    String id,
    Map<String, dynamic> changes,
  ) async {
    return _db.transaction(() async {
      final row = await (_db.select(
        _db.cachedRecords,
      )..where((t) => t.collection.equals(collection) & t.recordId.equals(id))).getSingleOrNull();
      if (row == null) return null;
      final json = _decode(row.body) ?? <String, dynamic>{};
      json.addAll(changes);
      final parent = parentFor(collection, json, fallback: row.parentId);
      await putRecords(collection, [OfflineRecord(id, json, parentId: parent)]);
      return json;
    });
  }

  Future<void> deleteRecord(String collection, String id) async {
    await (_db.delete(
      _db.cachedRecords,
    )..where((t) => t.collection.equals(collection) & t.recordId.equals(id))).go();
  }

  Future<Map<String, dynamic>?> getRecord(String collection, String id) async {
    final row = await (_db.select(
      _db.cachedRecords,
    )..where((t) => t.collection.equals(collection) & t.recordId.equals(id))).getSingleOrNull();
    return row == null ? null : _decode(row.body);
  }

  Future<List<Map<String, dynamic>>> getRecords(
    String collection, {
    int? parentId,
    Iterable<int>? parentIds,
  }) async {
    final q = _db.select(_db.cachedRecords)..where((t) => t.collection.equals(collection));
    if (parentId != null) q.where((t) => t.parentId.equals(parentId));
    if (parentIds != null) q.where((t) => t.parentId.isIn(parentIds));
    final rows = await q.get();
    return [for (final r in rows) ?_decode(r.body)];
  }

  /// Месяц доставки в часовом поясе рассылки уже вычислен сервером.
  /// Не переносим в память всю историю сообщений для отчёта за месяц.
  Future<List<Map<String, dynamic>>> whatsappDeliveriesForMonth(String month) async {
    final rows = await _db.customSelect(
      r"SELECT body FROM cached_records WHERE collection = ? AND json_extract(body, '$.month') = ?",
      variables: [Variable.withString(OfflineCollections.whatsappDelivery), Variable.withString(month)],
      readsFrom: {_db.cachedRecords},
    ).get();
    return [for (final r in rows) ?_decode(r.read<String>('body'))];
  }

  /// Число записей с сервера (без созданных без сети) — для сверки с
  /// /sync/status.
  Future<int> countServerRecords(String collection) async {
    final equipmentTable = switch (collection) {
      OfflineCollections.boilerEquipment => _db.boilerEquipmentUnitsLocal.actualTableName,
      OfflineCollections.equipmentComponent => _db.equipmentComponentsLocal.actualTableName,
      OfflineCollections.equipmentDocument => _db.equipmentDocumentsLocal.actualTableName,
      OfflineCollections.equipmentChangeLog => _db.equipmentChangeLogsLocal.actualTableName,
      _ => null,
    };
    if (equipmentTable != null) {
      final count = await _db.customSelect('SELECT count(*) AS n FROM $equipmentTable WHERE backend_id > 0').getSingle();
      return count.read<int>('n');
    }
    if (collection == OfflineCollections.incidentComment) {
      final comments = _db.incidentComments;
      final n = comments.backendId.count();
      return (await (_db.selectOnly(comments)
            ..addColumns([n])
            ..where(comments.backendId.isBiggerThanValue(0)))
          .getSingle()).read(n) ?? 0;
    }
    final count = _db.cachedRecords.recordId.count();
    final row =
        await (_db.selectOnly(_db.cachedRecords)
              ..addColumns([count])
              ..where(
                _db.cachedRecords.collection.equals(collection) & _db.cachedRecords.recordId.like('-%').not(),
              ))
            .getSingle();
    return row.read(count) ?? 0;
  }

  /// Empty warmed collections also need to receive subsequent creates.
  Future<Set<String>> knownCollections(Set<String> candidates) async {
    if (candidates.isEmpty) return {};
    // Index seeks instead of a DISTINCT scan over large billing archives.
    final queries = [
      for (final _ in candidates)
        'SELECT ? AS name WHERE EXISTS (SELECT 1 FROM cached_records WHERE collection = ?) '
            'OR EXISTS (SELECT 1 FROM sync_metadata WHERE sync_key = ? AND last_queried_at IS NOT NULL)',
    ];
    final result = await _db
        .customSelect(
          queries.join(' UNION ALL '),
          variables: [
            for (final name in candidates) ...[
              Variable.withString(name),
              Variable.withString(name),
              Variable.withString('offline:${warmSection(name) ?? ''}'),
            ],
          ],
        )
        .get();
    return {for (final row in result) row.read<String>('name')};
  }

  /// Account fields are repeated on every period of a payment document.
  /// Probe one period per account using cached_records_parent. No archive
  /// scan, and no global download when only contact information changed.
  Future<Set<int>> staleDocumentAccounts() async {
    final rows = await _db.customSelect(r'''
      SELECT d.parent_id AS id
      FROM cached_records a
      JOIN cached_records d ON d.rowid = (
        SELECT p.rowid FROM cached_records p
        WHERE p.collection = 'payment_document' AND p.parent_id = CAST(a.record_id AS INTEGER)
          AND p.record_id NOT LIKE '-%'
        LIMIT 1
      )
      WHERE a.collection = 'account' AND CAST(a.record_id AS INTEGER) > 0
        AND (json_extract(d.body, '$.location_id') IS NOT a.parent_id
          OR json_extract(d.body, '$.fio') IS NOT json_extract(a.body, '$.fio')
          OR (json_extract(d.body, '$.account_number') IS NOT json_extract(a.body, '$.account_number')
              AND NOT (coalesce(trim(json_extract(d.body, '$.account_number')), '') = ''
                       AND json_extract(a.body, '$.account_number') IS ('ACC-' || a.record_id)))
          OR json_extract(d.body, '$.jku_identifier') IS NOT json_extract(a.body, '$.jku_identifier')
          OR (json_type(a.body, '$.ownership_share') IS NOT NULL AND
              json_extract(d.body, '$.ownership_share') IS NOT json_extract(a.body, '$.ownership_share')))
    ''').get();
    return {for (final row in rows) row.read<int>('id')};
  }

  /// Replace only authoritative keys. A missing key is a tombstone, while a
  /// queued local delete must not be resurrected by a delayed GET.
  Future<void> replaceKeys(
    String collection,
    Set<String> keys,
    List<OfflineRecord> records, {
    required Set<int> preserve,
  }) async {
    await _db.transaction(() async {
      final dirty = {...preserve, ...await pendingMutationIds(collection)};
      final writable = keys.where((k) => !dirty.contains(int.tryParse(k))).toSet();
      if (writable.isEmpty) return;
      await (_db.delete(
        _db.cachedRecords,
      )..where((r) => r.collection.equals(collection) & r.recordId.isIn(writable))).go();
      await putRecords(collection, records.where((r) => writable.contains(r.id)).toList());
      if (collection == OfflineCollections.actionLog) {
        // Numeric ordering matters when the sequence crosses a power of ten.
        await _db.customUpdate(
          'DELETE FROM cached_records WHERE collection = ? AND record_id IN '
          '(SELECT record_id FROM cached_records WHERE collection = ? AND CAST(record_id AS INTEGER) > 0 '
          'ORDER BY CAST(record_id AS INTEGER) DESC LIMIT -1 OFFSET 5000)',
          variables: [Variable.withString(collection), Variable.withString(collection)],
          updates: {_db.cachedRecords},
        );
      }
    });
  }

  /// The FK itself changes via saved_location. A company rename changes only
  /// the denormalized label and must not overwrite other pending house edits.
  Future<void> updateCompanyLabels(Map<String, String?> names) async {
    await _db.batch((batch) {
      for (final entry in names.entries) {
        batch.update(
          _db.savedLocations,
          SavedLocationsCompanion(
            managementCompanyName: Value(entry.value),
            managementCompany: entry.value == null ? const Value(null) : const Value.absent(),
          ),
          where: (t) => t.managementCompany.lower().equals(entry.key.toLowerCase()),
        );
      }
    });
  }

  Future<bool> hasCollection(String collection) async {
    final row =
        await (_db.select(_db.cachedRecords)
              ..where((t) => t.collection.equals(collection))
              ..limit(1))
            .getSingleOrNull();
    if (row != null) return true;
    final section = warmSection(collection);
    return section != null && await warmedAt(section) != null;
  }

  /// Возвращает время сохранения записи в коллекции (для бейджа актуальности).
  Future<DateTime?> collectionSavedAt(String collection, {String? recordId}) async {
    final q = _db.select(_db.cachedRecords)..where((t) => t.collection.equals(collection));
    if (recordId != null) {
      q.where((t) => t.recordId.equals(recordId));
    }
    q
      ..orderBy([(t) => OrderingTerm.desc(t.savedAt)])
      ..limit(1);
    final row = await q.getSingleOrNull();
    return row?.savedAt;
  }

  /// Возвращает кэшированные реквизиты организации по умолчанию (для офлайн-чеков и QR).
  Future<Map<String, dynamic>?> getDefaultOrgRequisites() async {
    final direct = await getRecord(OfflineCollections.orgRequisites, 'default');
    if (direct != null && (direct['org_name']?.toString().isNotEmpty ?? false)) {
      return direct;
    }
    final all = await getRecords(OfflineCollections.orgRequisites);
    if (all.isEmpty) return null;
    for (final r in all) {
      if (r['is_default'] == 1 || r['is_default'] == true) return r;
    }
    return all.first;
  }

  /// SQL fragments for a bound search. Only column expressions from the
  /// caller enter SQL. User text and the compiled patterns are parameters.
  /// Drift registers the same Dart RegExp implementation in both the
  /// background native connection and the web worker.
  static AddressSearchSql addressSearchSql(
    String query, {
    required String address,
    Iterable<String> extra = const [],
    Iterable<String> identifiers = const [],
    int identifierMinLength = 5,
  }) {
    final search = AddressSearchQuery(query, identifierMinLength: identifierMinLength);
    if (search.isEmpty) {
      return (whereClause: '1', whereArgs: [], orderBy: 'NULL', orderArgs: []);
    }
    final whereArgs = <Variable>[], orderArgs = <Variable>[];
    final fields = [address, ...extra];
    String glob(String field, List<String> patterns, {bool precise = false}) {
      final tests = <String>[];
      const boundary = '[^а-яА-ЯёЁa-zA-Z]';
      for (final pattern in patterns) {
        if (precise) {
          tests.add("(' ' || $field || ' ') GLOB ?");
          orderArgs.add(Variable.withString('*$boundary$pattern$boundary*'));
        } else {
          tests.add('$field GLOB ?');
          whereArgs.add(Variable.withString('*$pattern*'));
        }
      }
      return '(${tests.join(' OR ')})';
    }

    // Fail fast before calling the regex function. A plain number check
    // cannot replace the subsequent role/boundary test (2 vs 12, 20, кв.2).
    final filters = <String>[];
    final penalties = <String>[];
    for (final term in search.terms) {
      final tests = <String>[];
      for (final field in term.addressOnly ? [address] : fields) {
        if (term.accepts.pattern.isEmpty) break; // rank-only preference
        final parts = <String>['$field IS NOT NULL'];
        if (term.requiredDigits != null) {
          parts.add('instr($field, ?) > 0');
          whereArgs.add(Variable.withString(term.requiredDigits!));
          if (term.requiredDigits!.length <= 2) {
            parts.add("(' ' || $field || ' ') GLOB ?");
            whereArgs.add(Variable.withString('*[^1-9]${term.requiredDigits}[^0-9]*'));
          }
        }
        if (term.wordGlobs.isEmpty) {
          parts.add('regexp_moor_ffi(?, $field, 2)');
          whereArgs.add(Variable.withString(term.accepts.pattern));
        } else {
          final direct = glob(field, term.wordGlobs);
          if (term.typoGlobs.isEmpty) {
            parts.add(direct);
          } else {
            final possibleTypo = glob(field, term.typoGlobs);
            parts.add('($direct OR ($possibleTypo AND regexp_moor_ffi(?, $field, 2)))');
            whereArgs.add(Variable.withString(term.accepts.pattern));
          }
        }
        tests.add('(${parts.join(' AND ')})');
      }
      if (tests.isNotEmpty) filters.add('(${tests.join(' OR ')})');
      final precise = term.precise;
      if (precise != null) {
        final direct = term.wordGlobs.isNotEmpty
            ? glob(address, term.wordGlobs, precise: true)
            : 'regexp_moor_ffi(?, $address, 2)';
        penalties.add('CASE WHEN $direct THEN 0 ELSE ${term.penalty} END');
        if (term.wordGlobs.isEmpty) orderArgs.add(Variable.withString(precise.pattern));
      }
    }
    final alternatives = ['(${filters.join(' AND ')})'];
    for (final column in identifiers) {
      if (_nonAscii.hasMatch(search.text)) {
        final literal = RegExp.escape(search.text);
        alternatives.add('regexp_moor_ffi(?, CAST($column AS TEXT), 2)');
        whereArgs.add(Variable.withString(search.partialIdentifier ? literal : '^$literal\$'));
      } else if (search.partialIdentifier) {
        final escaped = search.text.replaceAll('!', '!!').replaceAll('%', '!%').replaceAll('_', '!_');
        alternatives.add("$column LIKE ? ESCAPE '!'");
        whereArgs.add(Variable.withString('%$escaped%'));
      } else {
        alternatives.add('$column = ? COLLATE NOCASE');
        whereArgs.add(Variable.withString(search.text));
      }
    }
    return (
      whereClause: '(${alternatives.join(' OR ')})',
      whereArgs: whereArgs,
      orderBy: penalties.isEmpty ? 'NULL' : '(${penalties.join(' + ')}) ASC',
      orderArgs: orderArgs,
    );
  }

  static final _nonAscii = RegExp(r'[^\x00-\x7f]');
  static final _identifierChars = RegExp(r'^[a-zа-яё0-9:./-]+$');
  static final _digits = RegExp(r'^\d+$');

  static AddressSearchSql _houseSearch(String query) {
    final text = query.trim().toLowerCase();
    final numeric = _digits.hasMatch(text);
    final identifier = _identifierChars.hasMatch(text) &&
        (RegExp(r'[0-9:/-]').hasMatch(text) || RegExp(r'^[a-f]{5,}$').hasMatch(text));
    final search = addressSearchSql(
      text,
      address: 'h.name',
      extra: numeric ? const [] : const ['h.management_company_name'],
      identifiers: identifier ? const ['h.cadastral_number', 'h.fias_house_guid', 'h.gis_unique_number'] : const [],
    );
    if (!identifier) return search;

    // This subquery is independent of h. SQLite reads cached accounts once
    // for the query, not once per house. Short account numbers must be exact.
    final partial = text.length >= 3;
    const account = r"CAST(json_extract(body, '$.account_number') AS TEXT)";
    final nonAscii = _nonAscii.hasMatch(text);
    final match = nonAscii
        ? 'regexp_moor_ffi(?, $account, 2)'
        : partial ? '$account LIKE ?' : '$account = ? COLLATE NOCASE';
    final pattern = nonAscii
        ? (partial ? RegExp.escape(text) : '^${RegExp.escape(text)}\$')
        : partial ? '%$text%' : text;
    final accounts = "SELECT parent_id FROM cached_records WHERE collection='account' "
        'AND parent_id IS NOT NULL AND $match';
    return (
      whereClause: '(${search.whereClause} OR h.backend_id IN ($accounts))',
      whereArgs: [...search.whereArgs, Variable.withString(pattern)],
      orderBy: '(h.cadastral_number = ? COLLATE NOCASE OR h.fias_house_guid = ? COLLATE NOCASE '
          'OR h.gis_unique_number = ? COLLATE NOCASE) '
          'IS TRUE DESC, ${search.orderBy}',
      orderArgs: [for (var i = 0; i < 3; i++) Variable.withString(text), ...search.orderArgs],
    );
  }

  Future<bool> hasSavedLocations() async =>
      (await _db.customSelect(
        'SELECT 1 FROM saved_locations WHERE backend_id <> 0 AND is_stub=0 LIMIT 1',
      ).get()).isNotEmpty;

  /// Narrow projections for work templates and summaries. SQLite does the
  /// matching and ordering before any rows cross the isolate boundary.
  Future<List<Map<String, dynamic>>> activeHouseOptions({
    String query = '',
    int? limit,
    Iterable<int>? ids,
  }) async {
    if (ids != null && ids.isEmpty) return [];
    final search = _houseSearch(query);
    final filters = [
      'h.is_stub=0', 'h.backend_id <> 0', '($houseOffBalanceSql)=0',
      if (ids != null) 'h.backend_id IN (SELECT value FROM json_each(?))',
      search.whereClause,
    ];
    final rows = await _db.customSelect(
      'SELECT h.backend_id AS id, h.name, h.fias_house_guid FROM saved_locations h '
      'WHERE ${filters.join(' AND ')} ORDER BY ${search.orderBy}, h.name COLLATE NOCASE, h.backend_id LIMIT ?',
      variables: [
        if (ids != null) Variable.withString(jsonEncode(ids.toList())),
        ...search.whereArgs, ...search.orderArgs,
        Variable.withInt(limit ?? -1),
      ],
    ).get();
    return [for (final row in rows) row.data];
  }

  static const _kindSql = "upper(trim(coalesce(h.gis_house_kind, '')))";
  static final _knownKinds = HouseBuildingKind.values.map((kind) => kind.gisCode).whereType<String>().toList();
  static final _kindPlaceholders = _knownKinds.map((_) => '?').join(', ');

  static String get _classifiedKindSql =>
      'CASE WHEN $_kindSql IN ($_kindPlaceholders) THEN $_kindSql ELSE ? END';
  static List<Variable> get _classificationArgs => [
    ..._knownKinds.map(Variable.withString),
    Variable.withString(HouseBuildingKind.unknown.filterCode),
  ];

  /// The calling directory supplies its own FROM/WHERE scope, including the
  /// document, account and balance restrictions. Only type codes leave SQLite.
  Future<Map<String, List<String>>> distinctHouseKinds(String source, List<Variable> args) async {
    final rows = await _db.customSelect(
      'SELECT DISTINCT $_classifiedKindSql AS kind $source',
      variables: [..._classificationArgs, ...args],
    ).get();
    return {'house_kinds': [for (final row in rows) row.read<String>('kind')]};
  }

  static ({String sql, List<Variable> args}) houseKindCondition(String? code) {
    if (code == null) return (sql: '1', args: const <Variable>[]);
    if (code == HouseBuildingKind.unknown.filterCode) {
      return (sql: '$_kindSql NOT IN ($_kindPlaceholders)', args: _knownKinds.map(Variable.withString).toList());
    }
    return (sql: '$_kindSql = ?', args: [Variable.withString(code)]);
  }

  // SQLite's lower()/NOCASE handle ASCII only. Split the fixed Russian
  // alphabet between two SELECTs to stay within the native parser stack.
  static String _foldLetters(String field, String letters) {
    for (final letter in letters.split('')) {
      final folded = letter.toLowerCase().replaceAll('ё', 'е');
      field = "replace($field, '$letter', '$folded')";
    }
    return field;
  }

  static final _nameStart = _foldLetters('lower(trim(h.name))', 'АБВГДЕЁЖЗИЙКЛМНОП');
  static final _nameEnd = _foldLetters('h.name_start', 'РСТУФХЦЧШЩЪЫЬЭЮЯё');

  static String _sortedHouses(String source, String code) {
    final sort = HouseDirectorySort.values.where((item) => item.code == code).firstOrNull;
    if (sort == null) throw const FormatException('Unknown address book order');
    final direction = switch (sort) {
      HouseDirectorySort.nameAsc || HouseDirectorySort.areaAsc || HouseDirectorySort.floorsAsc => 'ASC',
      _ => 'DESC',
    };
    final column = switch (sort) {
      HouseDirectorySort.nameAsc || HouseDirectorySort.nameDesc => null,
      HouseDirectorySort.areaAsc || HouseDirectorySort.areaDesc => 'total_area',
      HouseDirectorySort.floorsAsc || HouseDirectorySort.floorsDesc => 'floors',
    };
    // Sort only IDs and keys, even deep into a large result set. Reading
    // full cards (including GIS JSON) is bounded by the requested page.
    final scope = column == null
        ? 'FROM (SELECT h.backend_id, $_nameStart AS name_start $source) h'
        : source;
    final key = column == null
        ? '$_nameEnd COLLATE BINARY'
        : 'CASE WHEN $column > 0 THEN $column END';
    final order = 'sort_key $direction NULLS LAST, house_id';
    return '''
      FROM saved_locations h JOIN (
        SELECT h.backend_id AS house_id, $key AS sort_key $scope
        ORDER BY $order LIMIT ? OFFSET ?
      ) page ON h.backend_id = page.house_id
      ORDER BY $order
    ''';
  }

  /// Apply the type, balance and boiler filters BEFORE the page boundary, in
  /// the SQLite worker. This also keeps local search and detail reads bounded.
  Future<dynamic> locationResponse(Map<String, String> query, {bool count = false, int? id}) async {
    final where = ['backend_id <> 0', 'is_stub = 0'];
    final args = <Variable>[];
    void equal(String column, int value) {
      where.add('$column = ?');
      args.add(Variable.withInt(value));
    }
    if (id != null) equal('backend_id', id);
    final boiler = int.tryParse(query['boiler_house_id'] ?? '');
    if (boiler != null) equal('boiler_house_id', boiler);
    if (query['gis_house_kind'] case final code?) {
      final kind = houseKindCondition(code);
      where.add(kind.sql);
      args.addAll(kind.args);
    }
    if (query['unassigned_only'] == 'true') {
      where.add('COALESCE(boiler_house_id,0) = 0');
    } else if (query['assigned_only'] == 'true') {
      where.add('COALESCE(boiler_house_id,0) <> 0');
    }
    final balance = query['off_balance'] ?? 'exclude';
    if (id == null && balance != 'all') {
      where.add('($houseOffBalanceSql) = ${balance == 'only' ? 1 : 0}');
    }
    final search = _houseSearch(query['q'] ?? '');
    where.add(search.whereClause);
    args.addAll(search.whereArgs);
    final clauses = 'FROM saved_locations h WHERE ${where.join(' AND ')}';
    final grouped = query['with_boiler_counts'] == 'true';
    final kinds = query['with_house_kind_counts'] == 'true';
    if (count && !grouped && !kinds) {
      final total = await _db.customSelect('SELECT COUNT(*) AS n $clauses', variables: args).getSingle();
      return total.read<int>('n');
    }
    if (count) {
      final columns = [
        if (grouped) 'boiler_house_id, $houseOffBalanceSql AS off',
        if (kinds) '$_classifiedKindSql AS kind',
      ];
      final groups = [if (grouped) 'boiler_house_id, off', if (kinds) 'kind'];
      final totals = await _db.customSelect(
        "SELECT ${columns.join(', ')}, COUNT(*) AS n $clauses GROUP BY ${groups.join(', ')}",
        variables: [
          if (kinds) ..._classificationArgs,
          ...args,
        ],
      ).get();
      final byBoiler = <String, int>{};
      final byKind = <String, int>{};
      int active = 0, total = 0;
      for (final row in totals) {
        final n = row.read<int>('n');
        total += n;
        if (kinds) {
          final code = row.read<String>('kind');
          byKind[code] = (byKind[code] ?? 0) + n;
        }
        if (!grouped || row.read<int>('off') == 1) continue;
        active += n;
        final bid = row.readNullable<int>('boiler_house_id');
        if (bid != null && bid > 0) byBoiler['$bid'] = (byBoiler['$bid'] ?? 0) + n;
      }
      return {
        'count': total,
        if (grouped) ...{'active_count': active, 'boiler_counts': byBoiler},
        if (kinds) 'house_kind_counts': byKind,
        'supports_map_only': true,
      };
    }
    final limit = int.tryParse(query['limit'] ?? '') ?? -1;
    final skip = int.tryParse(query['skip'] ?? '') ?? 0;
    final directory = query['directory'] == 'true';
    final cursor = query['after_id'] != null;
    final rank = search.orderBy == 'NULL' ? '' : '${search.orderBy}, ';
    final order = directory || cursor ? 'backend_id' : 'name COLLATE NOCASE, backend_id';
    final sort = query['house_sort'];
    if (cursor && sort != null) throw const FormatException('Address sort cannot use an ID cursor');
    final page = sort == null
        ? '$clauses ORDER BY $rank$order LIMIT ? OFFSET ?'
        : _sortedHouses(clauses, sort);
    final fields = directory
        ? 'backend_id AS id, name, boiler_house_id, fias_house_guid, gis_house_kind, gis_unique_number, accounts AS accounts_count'
        : 'h.*';
    final results = await _db.customSelect(
      'SELECT $fields $page',
      variables: [
        ...args,
        if (sort == null) ...search.orderArgs,
        Variable.withInt(limit),
        Variable.withInt(skip),
      ],
    ).get();
    if (directory) return <Map<String, dynamic>>[for (final row in results) row.data];
    final rows = results.map((r) => _db.savedLocations.map(r.data));
    final api = _locationsToApi(rows);
    return id == null ? api : api.firstOrNull;
  }

  /// Дома из Drift в JSON-формате API (для экранов, которые вызывают `GET /locations/`
  /// напрямую, и для построения списка домов в «Платёжных документах» офлайн).
  Future<List<Map<String, dynamic>>> getSavedLocationsAsApiJson({
    Set<int>? ids,
    String? query,
    bool assignedOnly = false,
    bool unassignedOnly = false,
  }) async {
    if (ids != null && ids.isEmpty) return [];
    final search = _houseSearch(query ?? '');
    final filters = [
      'h.backend_id <> 0', 'h.is_stub = 0',
      if (ids != null) 'h.backend_id IN (SELECT value FROM json_each(?))',
      if (assignedOnly) 'COALESCE(h.boiler_house_id,0) <> 0',
      if (unassignedOnly) 'COALESCE(h.boiler_house_id,0) = 0',
      search.whereClause,
    ];
    final rows = await _db.customSelect(
      'SELECT h.* FROM saved_locations h WHERE ${filters.join(' AND ')} '
      'ORDER BY ${search.orderBy}, h.name COLLATE NOCASE, h.backend_id',
      variables: [
        if (ids != null) Variable.withString(jsonEncode(ids.toList())),
        ...search.whereArgs, ...search.orderArgs,
      ],
    ).get();
    return _locationsToApi(rows.map((r) => _db.savedLocations.map(r.data)));
  }

  List<Map<String, dynamic>> _locationsToApi(Iterable<SavedLocationDb> rows) {
    final result = <Map<String, dynamic>>[];
    for (final loc in rows) {
      final id = loc.backendId;
      if (id == null || id == 0 || loc.isStub) continue;
      final balance = houseBalance(
        isRsoOnly: isRsoOnly,
        boilerHouseId: loc.boilerHouseId,
        isOffBalance: loc.isOffBalance,
        manual: loc.offBalanceManual,
        reason: loc.offBalanceReason,
        since: loc.offBalanceSince,
      );
      final name = loc.name ?? '';
      final fallbackTs = (loc.updatedAt ?? DateTime.now().toUtc()).toIso8601String();
      result.add(<String, dynamic>{
        'id': id,
        'location_u_u_i_d': loc.locationUUID,
        'location_uuid': loc.locationUUID,
        'name': name,
        'latitude': loc.latitude ?? 0.0,
        'longitude': loc.longitude ?? 0.0,
        'floors': loc.floors,
        'entrances_count': loc.entrancesCount,
        'cadastral_number': loc.cadastralNumber,
        'is_off_balance': balance.off,
        'off_balance_since': balance.since,
        'off_balance_reason': balance.reason,
        'off_balance_manual': loc.offBalanceManual,
        'rooms': loc.rooms,
        'total_area': loc.totalArea,
        'residents_count': loc.residentsCount,
        'year_built': loc.yearBuilt,
        'boiler_house_id': loc.boilerHouseId,
        'management_company_id': loc.managementCompany,
        'management_company_name': loc.managementCompanyName,
        'accounts_count': loc.accounts,
        'provides_heating': loc.providesHeating,
        'provides_hot_water': loc.providesHotWater,
        'tariff': loc.tariff,
        'gis_house_kind': loc.gisHouseKind,
        'gis_unique_number': loc.gisUniqueNumber,
        if (loc.additionalDataJson != null) 'additional_data': _decode(loc.additionalDataJson!),
        'fias_house_guid': loc.fiasHouseGuid,
        'fias_a_o_guid': loc.fiasAOGuid,
        'fias_ao_guid': loc.fiasAOGuid,
        'created_at': fallbackTs,
        'updated_at': loc.updatedAt?.toUtc().toIso8601String().replaceFirst('.000Z', 'Z'),
      });
    }
    return result;
  }

  /// Котельные из Drift в JSON-формате API (для прямых `GET /boiler-houses/` офлайн).
  Future<List<Map<String, dynamic>>> getBoilerHousesAsApiJson() async {
    final rows = await _db.select(_db.boilerHouses).get();
    final result = <Map<String, dynamic>>[];
    for (final bh in rows) {
      if (bh.backendId == 0) continue;
      final fallbackTs = (bh.updatedAt ?? DateTime.now().toUtc()).toIso8601String();
      result.add(<String, dynamic>{
        'id': bh.backendId,
        'boiler_house_u_u_i_d': bh.boilerHouseUUID,
        'boiler_house_uuid': bh.boilerHouseUUID,
        'address': bh.name ?? '',
        'latitude': bh.latitude ?? 0.0,
        'longitude': bh.longitude ?? 0.0,
        'site_number': bh.siteNumber,
        'site_manager': bh.siteManager,
        'site_manager_id': bh.siteManagerId,
        'total_boilers_count': bh.totalBoilersCount,
        'created_at': fallbackTs,
        'updated_at': bh.updatedAt?.toUtc().toIso8601String().replaceFirst('.000Z', 'Z'),
      });
    }
    result.sort(
      (a, b) => '${a['address'] ?? ''}'.toLowerCase().compareTo('${b['address'] ?? ''}'.toLowerCase()),
    );
    return result;
  }

  // ---------------------------------------------------------------------
  // Свежесть предзагрузки (SyncMetadata, ключ `offline:<имя>`)
  // ---------------------------------------------------------------------

  Future<void> markWarmed(String name) async {
    await _db
        .into(_db.syncMetadata)
        .insertOnConflictUpdate(
          SyncMetadataCompanion.insert(syncKey: 'offline:$name', lastQueriedAt: Value(DateTime.now())),
        );
  }

  Future<DateTime?> warmedAt(String name) async {
    final row = await (_db.select(
      _db.syncMetadata,
    )..where((t) => t.syncKey.equals('offline:$name'))).getSingleOrNull();
    return row?.lastQueriedAt;
  }

  Stream<DateTime?> watchWarmedAt(String name) {
    return (_db.select(
      _db.syncMetadata,
    )..where((t) => t.syncKey.equals('offline:$name'))).watchSingleOrNull().map((row) => row?.lastQueriedAt);
  }

  /// Кэш собран с правами конкретного пользователя. Если на устройстве
  /// вошёл другой (в той же организации — тот же файл БД), чужие данные
  /// удаляются до того, как он сможет увидеть их без сети.
  Future<void> ensureOwner(int userId) async {
    try {
      final row = await (_db.select(
        _db.syncMetadata,
      )..where((t) => t.syncKey.equals(_ownerKey))).getSingleOrNull();
      if (row?.lastActionId == userId) return;
      if (row != null) {
        logDebug('🔐 [OfflineCache] Owner changed ${row.lastActionId} → $userId, clearing');
        await clearAll();
      }
      await _db
          .into(_db.syncMetadata)
          .insertOnConflictUpdate(
            SyncMetadataCompanion.insert(
              syncKey: _ownerKey,
              lastActionId: Value(userId),
              lastQueriedAt: Value(DateTime.now()),
            ),
          );
    } catch (e) {
      logDebug('⚠️ [OfflineCache] owner check failed: $e');
    }
  }

  static const _ownerKey = 'offline_owner';

  /// Удаляет всё офлайн-содержимое — при выходе и перед входом другого
  /// пользователя: кэш собран с ЕГО правами, следующему он не положен.
  Future<void> clearAll() async {
    await _db.transaction(() async {
      await invalidateAllHttp();
      await OfflineBlobStore(_db).clearCache();
      await _db.delete(_db.cachedRecords).go();
      await (_db.delete(_db.syncMetadata)..where((t) => t.syncKey.like('offline:%'))).go();
    });
  }

  static Map<String, dynamic>? _decode(String body) {
    try {
      final v = jsonDecode(body);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }
}
