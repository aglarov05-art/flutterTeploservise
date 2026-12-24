import 'dart:async';
import 'dart:convert';
import 'package:universal_io/universal_io.dart';
import 'dart:developer' as dev;
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../database/database.dart';
import '../models/incident_models.dart';
import '../models/boiler_house_models.dart';
import '../models/location_models.dart';
import '../models/location_directory.dart';
import '../models/heating_network_models.dart';
import '../models/equipment_models.dart';
import '../utils/heating_network_geometry.dart';
import 'package:latlong2/latlong.dart';
import '../utils/constants.dart';
import '../utils/app_logger.dart';
import '../utils/single_flight_cache.dart';
import 'offline_outbox_repository.dart';
import '../services/offline_blob_store.dart';
import '../services/offline_cache_store.dart';
import '../services/tenant_service.dart';

final syncRepositoryProvider = Provider<SyncRepository>((ref) {
  final db = ref.watch(databaseProvider);
  final repository = SyncRepository(
    db,
    isRsoOnly: ref.watch(currentOrganizationFunctionProvider.select((fn) => fn.isRsoOnly)),
  );
  ref.onDispose(() => repository._retired = true);
  return repository;
});

/// За время выгрузки изменился справочник. Отброшенный ответ нельзя
/// принимать за успешно установленный снимок и отмечать раздел загруженным.
class SnapshotSuperseded implements Exception {
  final String scope;
  const SnapshotSuperseded(this.scope);

  @override
  String toString() => 'Данные раздела $scope изменились во время загрузки';
}

/// Все читатели одного сервиса делят загрузку текущей версии, включая повтор.
/// Версия меняется по WS, поколение запроса ещё и при ручном обновлении.
class SnapshotLoader<T extends Object> {
  final SyncRepository _repository;
  final String _scope;
  final SingleFlightCache<T> _flight;
  int? _version;
  int _generation = 0;
  int _readers = 0;
  T? _completed;

  SnapshotLoader(
    this._repository,
    this._scope, {
    Duration ttl = Duration.zero,
    DateTime Function()? clock,
  }) : _flight = SingleFlightCache<T>(ttl: ttl, clock: clock);

  void invalidate() {
    _generation++;
    _completed = null;
    _flight.invalidate();
  }

  Future<T> run({
    required Future<T> Function(void Function() checkCurrent) fetch,
    required Future<void> Function(T snapshot) install,
    bool forceRefresh = false,
    bool complete = true,
  }) async {
    _readers++;
    int? superseded;
    try {
      for (var attempt = 0; attempt < 3; attempt++) {
        _repository._ensureActive();
        final version = _repository.snapshotVersion(_scope);
        if (_version != version || (forceRefresh && attempt == 0)) {
          invalidate();
          _version = version;
        }
        final generation = _generation;
        // Пока завершался старый GET, другой читатель мог уже установить
        // новую версию. Не запускаем третий GET даже для данных без TTL.
        final completed = _completed;
        if (completed != null && superseded != null && superseded != generation) {
          return completed;
        }
        void checkCurrent() {
          _repository._ensureActive();
          if (generation != _generation || version != _repository.snapshotVersion(_scope)) {
            throw SnapshotSuperseded(_scope);
          }
        }

        try {
          final result = await _flight.run(() async {
            final snapshot = await fetch(checkCurrent);
            checkCurrent();
            final applied = await _repository.applySnapshotIfCurrent(_scope, version, () async {
              checkCurrent();
              await install(snapshot);
              checkCurrent();
            });
            if (!applied) throw SnapshotSuperseded(_scope);
            checkCurrent();
            if (complete) _repository._installedSnapshots.add(_scope);
            // Для инцидентов делим только текущий запрос, не держим всю историю.
            if (_flight.ttl == Duration.zero) _flight.invalidate();
            return snapshot;
          });
          checkCurrent();
          if (_readers > 1) _completed = result;
          return result;
        } on SnapshotSuperseded {
          superseded = generation;
          // Следующая попытка присоединяется к уже начатой новой выгрузке.
          // Ошибки сети, прав и смену сессии здесь не повторяем.
        }
      }
      throw SnapshotSuperseded(_scope);
    } finally {
      if (--_readers == 0) _completed = null;
    }
  }
}

class SyncRepository {
  final AppDatabase _db;
  final bool _isRsoOnly;

  SyncRepository(this._db, {bool? isRsoOnly})
      : _isRsoOnly = isRsoOnly ?? TenantService.currentOrganizationFunction.isRsoOnly;

  bool _retired = false;
  final _installedSnapshots = <String>{};

  // Only the first map load competes with replay of the previous history
  // on a newly opened database. Never share this barrier across employees.
  Completer<void>? _openingMap;
  Future<void>? get openingMap => _openingMap?.future;

  void Function() beginMapLoad() {
    final pending = Completer<void>();
    _openingMap = pending;
    return () {
      if (identical(_openingMap, pending)) _openingMap = null;
      if (!pending.isCompleted) pending.complete();
    };
  }

  /// Полная коллекция уже установлена в этой сессии, включая пустой список.
  bool hasInstalledSnapshot(String scope) => !_retired && _installedSnapshots.contains(scope);

  void _forgetSnapshot(String scope) {
    _installedSnapshots.remove(scope);
    invalidateSnapshot(scope);
  }

  void _ensureActive() {
    if (_retired) throw StateError('Сессия загрузки данных завершена');
  }

  // Snapshot tokens are registered before a GET. A later realtime mutation
  // invalidates an older response even when the last row has been deleted.
  final Map<String, int> _snapshotVersions = {};
  int snapshotVersion(String scope) => _snapshotVersions[scope] ?? 0;
  void invalidateSnapshot(String scope) {
    _snapshotVersions[scope] = snapshotVersion(scope) + 1;
  }

  Future<bool> applySnapshotIfCurrent(
    String scope,
    int version,
    Future<void> Function() apply,
  ) => _db.transaction(() async {
    if (snapshotVersion(scope) != version) return false;
    await apply();
    return true;
  });

  Future<T> transaction<T>(Future<T> Function() body) => _db.transaction(body);

  Future<Set<int>> pendingIds(String entityType) async {
    final rows = await (_db.select(_db.pendingChanges)
          ..where((r) => r.entityType.equals(entityType) &
              r.syncStatus.isNotIn(const ['synced', 'resolved'])))
        .get();
    return {for (final row in rows) if (row.entityId != null) row.entityId!};
  }

  Future<void> removeCachedEquipment(int boilerId) => _db.transaction(() async {
    await (_db.delete(_db.equipmentDocumentsLocal)
      ..where((t) => t.boilerHouseId.equals(boilerId))).go();
    await (_db.delete(_db.equipmentChangeLogsLocal)
      ..where((t) => t.boilerHouseId.equals(boilerId))).go();
    await (_db.delete(_db.equipmentComponentsLocal)
      ..where((t) => t.boilerHouseId.equals(boilerId) & t.syncStatus.equals('synced'))).go();
    await (_db.delete(_db.boilerEquipmentUnitsLocal)
      ..where((t) => t.boilerHouseId.equals(boilerId) & t.syncStatus.equals('synced'))).go();
  });

  Future<Set<int>> cachedEquipmentBoilers() async {
    final ids = <int>{};
    for (final table in [
      _db.boilerEquipmentUnitsLocal.actualTableName,
      _db.equipmentComponentsLocal.actualTableName,
      _db.equipmentDocumentsLocal.actualTableName,
      _db.equipmentChangeLogsLocal.actualTableName,
    ]) {
      final rows = await _db.customSelect(
        'SELECT DISTINCT boiler_house_id FROM $table WHERE boiler_house_id > 0',
      ).get();
      ids.addAll(rows.map((row) => row.read<int>('boiler_house_id')));
    }
    return ids;
  }


  // ----------------------------------------------------------------------
  // Incidents
  // ----------------------------------------------------------------------

  Future<void> upsertIncidents(
    List<IncidentResponse> incidents, {
    bool reconcileLastComments = false,
  }) async {
    if (incidents.isEmpty) return;

    await _db.transaction(() async {
      // Check inside the same transaction. An earlier GET/WS result must
      // not undo an optimistic edit while its own response is in flight.
      _ensureActive();
      final pending = _db.pendingChanges;
      final local = await (_db.selectOnly(pending)
            ..addColumns([pending.entityId])
            ..where(pending.entityType.equals('incident') &
                pending.syncStatus.isIn(const ['pending', 'syncing'])))
          .map((row) => row.read(pending.entityId)).get();
      if (local.isNotEmpty) {
        final dirty = local.toSet();
        final temporary = dirty.whereType<int>().where((id) => id < 0).toList();
        // A realtime notification may arrive before the POST response.
        // Only the latter may remap the temporary row and its next edit.
        final uuids = temporary.isEmpty ? const <String>{}
            : (await (_db.selectOnly(_db.incidents)
                  ..addColumns([_db.incidents.incidentUUID])
                  ..where(_db.incidents.backendId.isIn(temporary)))
                .map((row) => row.read(_db.incidents.incidentUUID))
                .get()).whereType<String>().where((s) => s.isNotEmpty).toSet();
        incidents = incidents.where((i) =>
            !dirty.contains(i.id) && !uuids.contains(i.localUUID)).toList();
        if (incidents.isEmpty) return;
      }
      // Пустой список снимает привязки. Частичное обновление без сведений
      // о домах сохраняет ранее полученные связи.
      final incidentIdsWithHouses = incidents
          .where((i) => i.affectedHouseIds != null || i.affectedHouseDetails != null)
          .map((i) => i.id)
          .toList();
      if (incidentIdsWithHouses.isNotEmpty) {
        await (_db.delete(_db.affectedHouses)
              ..where((t) => t.incidentId.isIn(incidentIdsWithHouses)))
            .go();
      }

      // КРИТИЧНО: Удаляем фото ТОЛЬКО для тех инцидентов, у которых photos != null.
      // Если photos == null (например, WS incident update без photos), оставляем
      // существующие фото нетронутыми — их обновляют отдельные incident_photo WS-события.
      final incidentIdsWithPhotos = incidents
          .where((i) => i.photos != null)
          .map((i) => i.id)
          .toList();
      final deletingPhotos = incidentIdsWithPhotos.isEmpty
          ? const <int>{} : await _deletingIncidentPhotos();
      if (incidentIdsWithPhotos.isNotEmpty) {
        // OFFLINE: фото, снятые без сети (временный отрицательный id), на
        // сервере ещё нет — их удалила бы любая пришедшая версия инцидента.
        await (_db.delete(_db.incidentPhotos)
              ..where((t) => t.incidentId.isIn(incidentIdsWithPhotos) &
                  t.backendId.isBiggerThanValue(0)))
            .go();
      }

      if (reconcileLastComments) {
        final noCommentIds = incidents
            .where((i) => i.lastComment == null)
            .map((i) => i.id)
            .toList();
        if (noCommentIds.isNotEmpty) {
          await (_db.delete(_db.incidentComments)
                ..where((t) =>
                    t.incidentId.isIn(noCommentIds) &
                    t.backendId.isBiggerThanValue(0)))
              .go();
        }
        for (final incident in incidents) {
          final lc = incident.lastComment;
          if (lc != null) {
            await (_db.delete(_db.incidentComments)
                  ..where((t) =>
                      t.incidentId.equals(incident.id) &
                      t.backendId.isBiggerThanValue(lc.id)))
                .go();
          }
        }
      }

      // 1.5. Clean up temporary offline duplicate rows that have the same incidentUUID
      for (final incident in incidents) {
        if (incident.localUUID != null && incident.localUUID!.isNotEmpty) {
          // Find any existing offline record with this UUID that isn't the real backend ID
          final existingLocals = await (_db.select(_db.incidents)
                ..where((t) => t.incidentUUID.equals(incident.localUUID!) & t.backendId.equals(incident.id).not()))
              .get();
              
          for (final local in existingLocals) {
            // A websocket ack may precede the POST response. Reattach any
            // unsent comments, photos and documents before replacing the row.
            if (local.backendId < 0 && incident.id > 0) {
              await resolveTemporaryId('incident', local.backendId, incident.id);
              continue;
            }
            await (_db.delete(_db.affectedHouses)..where((t) => t.incidentId.equals(local.backendId))).go();
            await (_db.delete(_db.incidentPhotos)..where((t) => t.incidentId.equals(local.backendId))).go();
            await (_db.delete(_db.incidents)..where((t) => t.backendId.equals(local.backendId))).go();
            dev.log('🗑️ [SyncRepo] Deleted ghost offline incident ${local.backendId} matching UUID ${incident.localUUID}', name: 'SYNC');
          }
        }
      }

      // 2. Batch insert/replace the incidents and their relations
      await _db.batch((batch) {
        for (final incident in incidents) {
          // ИСПРАВЛЕНО: Используем значение autoResolveOnFinish от сервера напрямую.
          // Сервер теперь корректно возвращает auto_resolve_on_finish в ответе,
          // поэтому старая логика "сохранить локальное значение" больше не нужна.
          final companion = _db.incidents.insertCompanionFromResponse(incident).copyWith(
            localPendingAck: const Value(false),
            lastLocalEditAt: const Value(null),
            autoResolveOnFinish: Value(incident.autoResolveOnFinish),
          );
          batch.insert(
            _db.incidents,
            companion,
            mode: InsertMode.insertOrReplace,
          );

          final houseIds = incident.affectedHouseIds ??
              incident.affectedHouseDetails?.map((house) => house.savedLocationId);
          if (houseIds != null) {
            for (final houseId in houseIds) {
              batch.insert(
                _db.affectedHouses,
                AffectedHousesCompanion.insert(
                  incidentId: incident.id,
                  savedLocationId: houseId,
                ),
                mode: InsertMode.insertOrIgnore,
              );
            }
          }

          if (incident.photos != null) {
            for (final photo in incident.photos!) {
              if (deletingPhotos.contains(photo.id)) continue;
              batch.insert(
                _db.incidentPhotos,
                IncidentPhotosCompanion.insert(
                  id: const Uuid().v4(),
                  backendId: Value(photo.id),
                  incidentId: Value(incident.id),
                  url: Value(photo.url),
                  fileName: 'photo_${photo.id}.jpg',
                  thumbnailUrl: Value(photo.thumbnailUrl),
                  createdAt: Value(photo.createdAt != null ? DateTime.parse(photo.createdAt!) : null),
                ),
                mode: InsertMode.insertOrReplace,
              );
            }
          }

          if (incident.lastComment != null) {
            final lc = incident.lastComment!;
            batch.insert(
              _db.incidentComments,
              IncidentCommentsCompanion.insert(
                backendId: Value(lc.id),
                incidentId: Value(incident.id),
                commentText: lc.text,
                createdAt: DateTime.tryParse(lc.createdAt) ?? DateTime.now(),
                isSystemMessage: Value(lc.isSystemMessage),
                userId: Value(lc.userId),
                authorName: Value(_extractCommentAuthorName(lc)),
                authorPosition: const Value(null),
                authorAvatarUrl: Value(lc.author?.avatarUrl),
                clientMessageId: Value(lc.clientMessageId),
                attachmentUrl: Value(lc.attachmentUrl),
                attachmentName: Value(lc.attachmentName),
                attachmentSize: Value(lc.attachmentSize),
                attachmentContentType: Value(lc.attachmentContentType),
                id: lc.id.toString(),
              ),
              // A list preview may omit attachment and delivery metadata.
              mode: InsertMode.insertOrIgnore,
            );
          }
        }
      });
    });
    
    dev.log('✅ [SyncRepo] Upserted ${incidents.length} incidents', name: 'SYNC');
  }

  String? _extractCommentAuthorName(IncidentComment comment) {
    String? fromAuthor(IncidentCommentAuthor? a) {
      if (a == null) return null;
      final parts = [
        a.lastName?.trim(),
        a.firstName?.trim(),
        a.middleName?.trim(),
      ].where((s) => s != null && s.isNotEmpty).cast<String>().toList();
      if (parts.isNotEmpty) return parts.join(' ');
      if (a.fullName != null && a.fullName!.trim().isNotEmpty) {
        return a.fullName!.trim();
      }
      return null;
    }

    return fromAuthor(comment.author) ??
        fromAuthor(comment.residentAuthor) ??
        (comment.senderName != null && comment.senderName!.trim().isNotEmpty
            ? comment.senderName!.trim()
            : null);
  }

  IncidentComment _mapCommentDbToModel(IncidentCommentDb row) {
    final uid = row.userId;
    final isStaff = uid != null && uid != 0;
    return IncidentComment(
      id: row.backendId,
      incidentId: row.incidentId ?? 0,
      text: row.commentText,
      createdAt: row.createdAt.toIso8601String(),
      updatedAt: row.updatedAt?.toIso8601String(),
      // Сохраняем «пусто» как пусто: userId == 0 для жильца означало бы
      // сотрудника с нулевым id, и `isMine` в чате сравнивал бы 0 == 0.
      userId: isStaff ? uid : null,
      // author только для сотрудника. Раньше он создавался всегда, и у
      // сообщения жильца получался автор с id=0 и пустым именем —
      // displayName выводил «ID 0» вместо имени.
      author: isStaff
          ? IncidentCommentAuthor(
              id: uid,
              fullName: row.authorName,
              avatarUrl: row.authorAvatarUrl,
            )
          : null,
      // Для жильца имя лежит в authorName — отдаём как senderName,
      // displayName подхватит его.
      senderName: isStaff ? null : row.authorName,
      isSystemMessage: row.isSystemMessage,
      clientMessageId: row.clientMessageId,
      attachmentUrl: row.attachmentUrl,
      attachmentName: row.attachmentName,
      attachmentSize: row.attachmentSize,
      attachmentContentType: row.attachmentContentType,
    );
  }

  Future<void> upsertComments(int incidentId, List<IncidentComment> comments) async {
    if (comments.isEmpty) return;

    await _db.batch((batch) {
      for (final comment in comments) {
        batch.insert(
          _db.incidentComments,
          IncidentCommentsCompanion.insert(
            backendId: Value(comment.id),
            incidentId: Value(comment.incidentId),
            commentText: comment.text,
            createdAt: DateTime.tryParse(comment.createdAt) ?? DateTime.now(),
            updatedAt: Value(
              comment.updatedAt != null ? DateTime.tryParse(comment.updatedAt!) : null,
            ),
            isSystemMessage: Value(comment.isSystemMessage),
            userId: Value(comment.userId),
            // Имя берём по цепочке сотрудник → жилец → имя в самом
            // сообщении. Раньше сохранялся только author?.fullName, поэтому
            // автор-жилец терялся при записи в локальную БД, и чат, который
            // читает из Drift (а не из API), подписывал его «ID 0».
            authorName: Value(_extractCommentAuthorName(comment)),
            authorPosition: Value(null),
            authorAvatarUrl: Value(comment.author?.avatarUrl),
            clientMessageId: Value(comment.clientMessageId),
            attachmentUrl: Value(comment.attachmentUrl),
            attachmentName: Value(comment.attachmentName),
            attachmentSize: Value(comment.attachmentSize),
            attachmentContentType: Value(comment.attachmentContentType),
            id: comment.id.toString(),
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });

    // Обновляем метку родительского инцидента, чтобы все подписчики списка и карточки
    // гарантированно получили актуальный lastComment.
    if (incidentId > 0) {
      await (_db.update(_db.incidents)..where((t) => t.backendId.equals(incidentId)))
          .write(IncidentsCompanion(lastLocalEditAt: Value(DateTime.now())));
    }
  }

  /// Публикуем уже загруженную историю в типизированной таблице, которую
  /// читают чат, карточка и журнал. Отрицательные ID остаются до отправки.
  Future<void> installChatSnapshot(String stage, int version) async {
    if (snapshotVersion('incident_comment') != version) {
      throw StateError('История чатов изменилась во время синхронизации');
    }
    await (_db.delete(_db.incidentComments)..where((t) => t.backendId.isBiggerThanValue(0))).go();
    await _readSnapshot(stage, (batch) async {
      final messages = batch.map(IncidentComment.fromJson).toList();
      if (messages.any((c) => c.id <= 0 || c.incidentId <= 0)) {
        throw const FormatException('Неверный идентификатор сообщения');
      }
      await upsertComments(0, messages);
    });
    if (snapshotVersion('incident_comment') != version) {
      throw StateError('Во время загрузки пришли сообщения');
    }
  }

  Future<void> _readSnapshot(String stage, Future<void> Function(List<Map<String, dynamic>>) process) async {
    final records = _db.cachedRecords;
    var cursor = '';
    while (true) {
      final batch = await (_db.select(records)
            ..where((t) => t.collection.equals(stage) & t.recordId.isBiggerThanValue(cursor))
            ..orderBy([(t) => OrderingTerm.asc(t.recordId)])
            ..limit(500))
          .get();
      if (batch.isEmpty) break;
      await process(batch.map((r) => jsonDecode(r.body) as Map<String, dynamic>).toList());
      cursor = batch.last.recordId;
    }
  }

  /// Полный паспорт из четырёх постраничных разделов, без GET по каждому
  /// агрегату. Локальные изменения и ещё не отправленные удаления сохраняем.
  Future<void> installEquipmentSnapshot(String stage, String section, int version) async {
    void checkVersion() {
      if (snapshotVersion('equipment') != version) {
        throw StateError('Оборудование изменилось во время синхронизации');
      }
    }

    checkVersion();
    switch (section) {
      case 'boiler_equipment':
        await (_db.delete(_db.boilerEquipmentUnitsLocal)..where((t) => t.syncStatus.equals('synced'))).go();
      case 'equipment_components':
        await (_db.delete(_db.equipmentComponentsLocal)..where((t) => t.syncStatus.equals('synced'))).go();
      case 'equipment_documents':
        await (_db.delete(_db.equipmentDocumentsLocal)..where((t) => t.backendId.isBiggerThanValue(0))).go();
      case 'equipment_change_logs':
        await (_db.delete(_db.equipmentChangeLogsLocal)..where((t) => t.backendId.isBiggerThanValue(0))).go();
      default:
        throw ArgumentError.value(section);
    }
    await _readSnapshot(stage, (rows) => _db.batch((batch) {
      checkVersion();
      for (final row in rows) {
        if ((row['local_uuid'] as String?)?.isNotEmpty != true) {
          throw const FormatException('Не задан идентификатор оборудования');
        }
        switch (section) {
          case 'boiler_equipment':
            batch.insert(_db.boilerEquipmentUnitsLocal,
                _equipmentUnitCompanion(BoilerEquipmentUnitModel.fromJson(row)), mode: InsertMode.insertOrIgnore);
          case 'equipment_components':
            batch.insert(_db.equipmentComponentsLocal,
                _equipmentComponentCompanion(EquipmentComponentModel.fromJson(row)), mode: InsertMode.insertOrIgnore);
          case 'equipment_documents':
            batch.insert(_db.equipmentDocumentsLocal, _equipmentDocumentCompanion(EquipmentDocumentModel.fromJson(row)));
          case 'equipment_change_logs':
            batch.insert(_db.equipmentChangeLogsLocal, _equipmentChangeLogCompanion(EquipmentChangeLogModel.fromJson(row)));
        }
      }
    }));
    checkVersion();
  }

  final _activeChats = <int, int>{};

  void Function() trackActiveChat(int incidentId) {
    _activeChats.update(incidentId, (count) => count + 1, ifAbsent: () => 1);
    return () {
      final count = _activeChats[incidentId] ?? 0;
      if (count <= 1) {
        _activeChats.remove(incidentId);
      } else {
        _activeChats[incidentId] = count - 1;
      }
    };
  }

  /// The latest comment displayed in the incident list does not mean the
  /// whole history was fetched. Reload only active chats and cached histories.
  Future<Set<int>> cachedChats() async {
    const prefix = 'chat_synced_at_';
    final rows = await (_db.select(_db.syncMetadata)
          ..where((r) => r.syncKey.like('$prefix%')))
        .get();
    return {
      ..._activeChats.keys.where((id) => id > 0),
      for (final row in rows)
        if (int.tryParse(row.syncKey.substring(prefix.length)) case final int id)
          if (id > 0) id,
    };
  }

  Future<void> replaceChatHistory(int incidentId, List<IncidentComment> comments,
      {bool unavailable = false}) => _db.transaction(() async {
    if (comments.any((c) => c.id <= 0 || c.incidentId != incidentId)) {
      throw const FormatException('Invalid comment or parent id');
    }
    await (_db.delete(_db.incidentComments)
          ..where((r) => r.incidentId.equals(incidentId) & r.backendId.isBiggerThanValue(0)))
        .go();
    await upsertComments(incidentId, comments);
    if (unavailable) {
      await (_db.delete(_db.syncMetadata)
            ..where((r) => r.syncKey.equals('chat_synced_at_$incidentId')))
          .go();
    } else {
      await saveChatSyncedAt(incidentId, DateTime.now());
    }
  });

  /// Максимальный серверный ID комментария в чате инцидента (для catch-up `?after_id=`).
  Future<int?> getMaxCommentId(int incidentId) async {
    final row = await (_db.select(_db.incidentComments)
          ..where((t) => t.incidentId.equals(incidentId) & t.backendId.isBiggerThanValue(0))
          ..orderBy([(t) => OrderingTerm.desc(t.backendId)])
          ..limit(1))
        .getSingleOrNull();
    return row?.backendId;
  }

  /// Сохраняет метку времени последней синхронизации чата инцидента (SWR).
  Future<void> saveChatSyncedAt(int incidentId, DateTime at) async {
    await _db.into(_db.syncMetadata).insertOnConflictUpdate(
      SyncMetadataCompanion.insert(
        syncKey: 'chat_synced_at_$incidentId',
        lastQueriedAt: Value(at.toUtc()),
      ),
    );
  }

  /// Время последней загрузки/догрузки чата инцидента (для бейджа «данные от HH:mm»).
  Future<DateTime?> getChatSyncedAt(int incidentId) async {
    final row = await (_db.select(_db.syncMetadata)
          ..where((t) => t.syncKey.isIn(['chat_synced_at_$incidentId', 'offline:incident_comments']))
          ..orderBy([(t) => OrderingTerm.desc(t.lastQueriedAt)])
          ..limit(1))
        .getSingleOrNull();
    return row?.lastQueriedAt;
  }

  /// Удаляет комментарий из локальной БД — чтобы он исчез из чата сразу,
  /// не дожидаясь полной пересинхронизации, и обновляет lastComment родительского инцидента.
  Future<int?> deleteComment(int commentId) async {
    final existing = await (_db.select(_db.incidentComments)
          ..where((t) => t.backendId.equals(commentId)))
        .getSingleOrNull();
    final incidentId = existing?.incidentId;

    await (_db.delete(_db.incidentComments)
          ..where((t) => t.backendId.equals(commentId)))
        .go();

    if (incidentId != null && incidentId > 0) {
      await (_db.update(_db.incidents)..where((t) => t.backendId.equals(incidentId)))
          .write(IncidentsCompanion(lastLocalEditAt: Value(DateTime.now())));
    }
    return incidentId;
  }

  Stream<List<IncidentComment>> watchComments(int incidentId) {
    return (_db.select(_db.incidentComments)
          ..where((t) => t.incidentId.equals(incidentId))
          ..orderBy([(t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.asc)]))
        .watch()
        .map((rows) => rows.map(_mapCommentDbToModel).toList());
  }

  Future<Set<int>> _deletingIncidentPhotos() async {
    final deletes = await (_db.select(_db.pendingChanges)
          ..where((c) => c.entityType.equals('incident_photo') &
              c.actionType.equals('delete') &
              c.syncStatus.isIn(const ['pending', 'syncing'])))
        .get();
    return {
      for (final change in deletes)
        if (decodePayload(change)['photo_id'] case final int id) id,
    };
  }

  Future<void> upsertIncidentPhotos(int incidentId, List<PhotoInfo> photos) =>
      transaction(() async {
    _ensureActive();
    final deletingPhotos = await _deletingIncidentPhotos();
    await _db.batch((batch) {
      for (final photo in photos) {
        if (deletingPhotos.contains(photo.id)) continue;
        batch.insert(
          _db.incidentPhotos,
          IncidentPhotosCompanion.insert(
            id: const Uuid().v4(),
            backendId: Value(photo.id),
            incidentId: Value(incidentId),
            url: Value(photo.url),
            fileName: 'photo_${photo.id}.jpg',
            thumbnailUrl: Value(photo.thumbnailUrl),
            createdAt: Value(photo.createdAt != null ? DateTime.parse(photo.createdAt!) : null),
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });

    // Обновляем метку родительского инцидента, чтобы галерея и список
    // мгновенно получили обновлённые фото.
    if (incidentId > 0) {
      await (_db.update(_db.incidents)..where((t) => t.backendId.equals(incidentId)))
          .write(IncidentsCompanion(lastLocalEditAt: Value(DateTime.now())));
    }
  });

  Stream<List<IncidentResponse>> watchAllIncidents() {
    final query = _db.select(_db.incidents).join([
      leftOuterJoin(_db.boilerHouses, _db.boilerHouses.backendId.equalsExp(_db.incidents.boilerHouseId)),
    ])..orderBy([OrderingTerm(expression: _db.incidents.startedAt, mode: OrderingMode.desc)]);

    return _db.customSelect(
      'SELECT 1',
      readsFrom: {
        _db.incidents,
        _db.boilerHouses,
        _db.incidentPhotos,
        _db.affectedHouses,
        _db.savedLocations,
        _db.incidentComments,
      },
    ).watch()
      .asyncMap((_) async {
        final rows = await query.get();
        final stopwatch = Stopwatch()..start();
        dev.log('⚡️ [watchAllIncidents] SQLite emit. Rows: ${rows.length}', name: 'SYNC_PERF');
        
        if (rows.isEmpty) return <IncidentResponse>[];

        final incidentIds = rows.map((r) => r.readTable(_db.incidents).backendId).toList();

        // 1. Batch fetch all relations for these incidents in parallel
        final results = await Future.wait([
          // Photos
          (_db.select(_db.incidentPhotos)..where((t) => t.incidentId.isIn(incidentIds))).get(),
          // На большой карте часть домов может отсутствовать в локальном
          // справочнике. Сама привязка получена вместе с инцидентом.
          (_db.select(_db.affectedHouses).join([
            leftOuterJoin(_db.savedLocations, _db.savedLocations.backendId.equalsExp(_db.affectedHouses.savedLocationId)),
          ])..where(_db.affectedHouses.incidentId.isIn(incidentIds))).get(),
          // Latest chat message per incident
          (_db.select(_db.incidentComments)
            ..where((t) => t.incidentId.isIn(incidentIds))
            ..orderBy([
              (t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.desc),
              (t) => OrderingTerm(expression: t.backendId, mode: OrderingMode.desc),
            ])).get(),
        ]);

        final fetchMs = stopwatch.elapsedMilliseconds;
        
        final allPhotos = results[0] as List<IncidentPhotoDb>;
        final allAffectedHouses = results[1] as List<TypedResult>;
        final allComments = results[2] as List<IncidentCommentDb>;

        // Organize relations by incident ID for O(1) access
        final photosByIncident = <int, List<IncidentPhotoDb>>{};
        for (final p in allPhotos) {
          final id = p.incidentId ?? 0;
          photosByIncident.putIfAbsent(id, () => []).add(p);
        }

        final housesByIncident = <int, List<TypedResult>>{};
        for (final row in allAffectedHouses) {
          final id = row.readTable(_db.affectedHouses).incidentId;
          housesByIncident.putIfAbsent(id, () => []).add(row);
        }

        final lastCommentByIncident = <int, IncidentComment>{};
        for (final c in allComments) {
          final id = c.incidentId;
          if (id != null) {
            lastCommentByIncident.putIfAbsent(id, () => _mapCommentDbToModel(c));
          }
        }

        final responses = <IncidentResponse>[];
        var reorder = false;
        for (final row in rows) {
          final inc = row.readTable(_db.incidents);
          final bh = row.readTableOrNull(_db.boilerHouses);
          final incidentId = inc.backendId;

          final res = _mapIncidentToResponse(
            inc,
            boilerHouse: bh,
            affectedHousesRows: housesByIncident[incidentId] ?? [],
            photos: photosByIncident[incidentId] ?? [],
            lastComment: lastCommentByIncident[incidentId],
          );

          responses.add(res);
          if (res.isGisAppeal &&
              res.gisRegisteredAt?.millisecondsSinceEpoch !=
                  inc.startedAt?.millisecondsSinceEpoch) {
            reorder = true;
          }
        }

        // До первого обновления старой базы startedAt мог хранить момент
        // загрузки. Сравниваем с обычными инцидентами по реальному началу.
        // Для равных дат сохраняем порядок SQL, без даты помещаем в конец.
        if (reorder) {
          final order = <int, ({DateTime? time, int index})>{};
          for (final (index, res) in responses.indexed) {
            final start = res.isGisAppeal
                ? res.gisRegisteredAt
                : rows[index].readTable(_db.incidents).startedAt;
            order[res.id] = (time: start, index: index);
          }
          responses.sort((a, b) {
            final first = order[a.id]!;
            final second = order[b.id]!;
            if ((first.time == null) != (second.time == null)) {
              return first.time == null ? 1 : -1;
            }
            final cmp = second.time?.compareTo(first.time!) ?? 0;
            return cmp == 0 ? first.index.compareTo(second.index) : cmp;
          });
        }
        
        stopwatch.stop();
        dev.log('🏁 [watchAllIncidents] Done. RelFetch=$fetchMs ms, TotalMap=${stopwatch.elapsedMilliseconds} ms', name: 'SYNC_PERF');
        return responses;
      });
  }

  Stream<IncidentResponse?> watchIncidentById(int backendId) {
    final incidentQuery = _db.select(_db.incidents).join([
      leftOuterJoin(_db.boilerHouses, _db.boilerHouses.backendId.equalsExp(_db.incidents.boilerHouseId)),
    ])..where(_db.incidents.backendId.equals(backendId));

    // CRITICAL: Watch ALL related tables so that photo/house changes
    // trigger a re-emit of the stream, not just incident row updates.
    return _db.customSelect(
      'SELECT 1',
      readsFrom: {
        _db.incidents,
        _db.boilerHouses,
        _db.incidentPhotos,
        _db.affectedHouses,
        _db.savedLocations,
        _db.incidentComments,
      },
    ).watch()
      .asyncMap((_) async {
        final rows = await incidentQuery.get();
        if (rows.isEmpty) return null;
        final row = rows.first;
        final inc = row.readTable(_db.incidents);
        final bh = row.readTableOrNull(_db.boilerHouses);

        final photos = await (_db.select(_db.incidentPhotos)
              ..where((t) => t.incidentId.equals(inc.backendId)))
            .get();
        final affectedHousesRows = await (_db.select(_db.affectedHouses).join([
          leftOuterJoin(_db.savedLocations,
              _db.savedLocations.backendId.equalsExp(_db.affectedHouses.savedLocationId)),
        ])
              ..where(_db.affectedHouses.incidentId.equals(inc.backendId)))
            .get();
        final latestCommentRow = await (_db.select(_db.incidentComments)
              ..where((t) => t.incidentId.equals(inc.backendId))
              ..orderBy([
                (t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.desc),
                (t) => OrderingTerm(expression: t.backendId, mode: OrderingMode.desc),
              ])
              ..limit(1))
            .getSingleOrNull();

        return _mapIncidentToResponse(
          inc,
          boilerHouse: bh,
          affectedHousesRows: affectedHousesRows,
          photos: photos,
          lastComment:
              latestCommentRow != null ? _mapCommentDbToModel(latestCommentRow) : null,
        );
      });
  }

  /// Возвращает id инцидента: временный (отрицательный) для созданного.
  Future<int> saveIncidentOffline({IncidentCreate? create, IncidentUpdate? update}) =>
      transaction(() async {
    _ensureActive();
    // Правка существующего инцидента — частичное обновление строки.
    // Раньше обе ветки делали insertOrReplace целой строки, и правка статуса
    // без сети стирала у инцидента всё, чего не было в форме: данные
    // обращения ГИС, цветовой статус, время создания, котлы.
    if (create == null) {
      await updateIncidentOffline(update!);
      return update.id!;
    }

    final payload = create.toJson();
    final localUUID = const Uuid().v4();
    payload['local_uuid'] = localUUID;

    final tempId = newTempId();

    await _db.batch((batch) {
      batch.insert(
        _db.incidents,
        IncidentsCompanion.insert(
          backendId: Value(tempId),
          incidentUUID: Value(localUUID),
          boilerHouseId: Value(create.boilerHouseId),
          type: Value(create.title),
          details: Value(create.description),
          status: Value(create.status?.name),
          severity: Value(incidentSeverityCode(create.severity)),
          resourceHotWaterStopped: Value(create.resourceHotWaterStopped == 1),
          resourceHeatingStopped: Value(create.resourceHeatingStopped == 1),
          createdAt: Value(DateTime.tryParse(create.createdAt ?? '') ?? DateTime.now()),
          startedAt: Value(create.startedAt != null ? DateTime.parse(create.startedAt!) : DateTime.now()),
          finishedAt: Value(create.finishedAt != null ? DateTime.tryParse(create.finishedAt!) : null),
          lastLocalEditAt: Value(DateTime.now()),
          assignedTo: Value(create.assignedTo),
          autoResolveOnFinish: Value(create.autoResolveOnFinish ?? false),
          inactiveBoilerNumbers: Value(jsonEncode(create.inactiveBoilerNumbers ?? [])),
          supplyFullyStopped: Value(create.supplyFullyStopped ?? false),
          pipeSegmentId: Value(create.pipeSegmentId),
          networkNodeId: Value(create.networkNodeId),
          defectLatitude: Value(create.defectLatitude),
          defectLongitude: Value(create.defectLongitude),
          isTemporaryRepair: Value(create.isTemporaryRepair ?? false),
          temporaryRepairType: Value(
            create.temporaryRepairType ??
                ((create.isTemporaryRepair ?? false) ? 'clamp' : null),
          ),
          temporaryRepairResolvedAt: Value(create.temporaryRepairResolvedAt),
          equipmentUnitId: Value(create.equipmentUnitId),
          boilerStopped: Value(create.boilerStopped ?? false),
          powerLossPercent: Value(create.powerLossPercent),
          powerLossMw: Value(create.powerLossMw),
          powerLossGcalH: Value(create.powerLossGcalH),
          boilerOperatingMode: Value(create.boilerOperatingMode),
          rootCauseSummary: Value(create.rootCauseSummary),
          equipmentUnitImpactsJson: Value(
            create.equipmentUnitImpacts != null && create.equipmentUnitImpacts!.isNotEmpty
                ? jsonEncode(create.equipmentUnitImpacts!.map((u) => u.toJson()).toList())
                : null,
          ),
          equipmentDefectsJson: Value(
            create.equipmentDefects != null
                ? jsonEncode(create.equipmentDefects!.map((d) => d.toJson()).toList())
                : null,
          ),
          localPendingAck: const Value(true),
        ),
        mode: InsertMode.insertOrReplace,
      );

      for (final houseId in create.affectedHouseIds ?? const <int>[]) {
        batch.insert(
          _db.affectedHouses,
          AffectedHousesCompanion.insert(
            incidentId: tempId,
            savedLocationId: houseId,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
    });

    await enqueueChange(
      entityType: 'incident',
      entityId: tempId,
      actionType: 'create',
      payload: payload,
    );
    return tempId;
  });

  /// The server has accepted exactly this operation. An edit made while
  /// the request was in flight must retain its local values and use the
  /// new server version. A process kill cannot lose the id mapping.
  Future<void> acknowledgeIncident(
    PendingChangeDb change,
    IncidentResponse result,
  ) => transaction(() async {
    _ensureActive();
    final id = change.entityId;
    if (id == null || result.id <= 0 || (id > 0 && result.id != id)) {
      throw const FormatException('Сервер не подтвердил номер инцидента');
    }
    invalidateSnapshot('incident');
    if (id < 0) await resolveTemporaryId('incident', id, result.id);
    await updatePendingStatus(change.id, 'synced', clearError: true);
    await rebasePending('incident', result.id, result.updatedAt ?? result.createdAt);
    await upsertIncidents([result]);
  });

  Future<void> resolveIncidentRepairOffline(int id) => transaction(() async {
    _ensureActive();
    final now = DateTime.now();
    await (_db.update(_db.incidents)..where((t) => t.backendId.equals(id)))
        .write(IncidentsCompanion(
      temporaryRepairResolvedAt: Value(now.toUtc().toIso8601String()),
      localPendingAck: const Value(true),
      lastLocalEditAt: Value(now),
    ));
    await enqueueChange(
      entityType: 'incident',
      entityId: id,
      actionType: 'resolve_temporary_repair',
      payload: {idempotencyField: const Uuid().v4()},
    );
  });

  /// Временный id для записи, созданной без сети. Отрицательный — так он
  /// не пересечётся с id сервера; миллисекунды — чтобы два действия подряд
  /// не получили один id (раньше были секунды).
  static int newTempId() {
    final now = -DateTime.now().microsecondsSinceEpoch ~/ 1000;
    if (now >= _lastTempId) {
      _lastTempId -= 1;
    } else {
      _lastTempId = now;
    }
    return _lastTempId;
  }

  static int _lastTempId = 0;

  /// OFFLINE: правка инцидента без сети.
  ///
  /// Локально меняются только поля, которые есть в [update], остальное в
  /// строке сохраняется. Если инцидент сам создан без сети и ещё не
  /// отправлен, правка вливается в его отложенное создание: отдельное
  /// обновление ушло бы на сервер с несуществующим id.
  ///
  /// [resume] — возобновление закрытого инцидента: обычное обновление не
  /// может стереть время завершения (null не сериализуется), поэтому
  /// SyncWorker отправит его через resumeIncident.
  Future<void> updateIncidentOffline(
    IncidentUpdate update, {
    bool resume = false,
    String? baseVersion,
  }) async {
    final id = update.id!;
    final now = DateTime.now();

    DateTime? parse(String? v) => v == null ? null : DateTime.tryParse(v);

    await _db.transaction(() async {
      _ensureActive();
      final editsReply = update.gisAnswerText != null || update.gisAnswerMarkDone != null;
      final opening = resume || update.status == IncidentStatus.open ||
          update.status == IncidentStatus.inProgress;
      final previous = editsReply || opening
          ? await (_db.select(_db.incidents)..where((t) => t.backendId.equals(id))).getSingleOrNull()
          : null;
      final gis = previous?.gisAppealGuid?.isNotEmpty ?? false;
      final withdrawn = gis && isWithdrawnGisStatus(previous?.gisAppealStatus);
      if (withdrawn && opening) {
        throw StateError('Обращение отозвано в ГИС ЖКХ');
      }
      final wasResolved = previous?.status == IncidentStatus.resolved.name;
      final gisDone = !withdrawn && update.gisAnswerDraftOnly != true &&
          update.gisAnswerMarkDone == true &&
          (update.gisAnswerText?.trim().isNotEmpty ?? false) &&
          !wasResolved && previous?.status != IncidentStatus.closed.name;
      final gisReopen = !withdrawn && update.gisAnswerDraftOnly != true &&
          update.gisAnswerMarkDone == false && previous?.gisAnswerMarkDone == true && wasResolved;
      final localStatus = gisDone ? IncidentStatus.resolved :
          gisReopen ? IncidentStatus.inProgress : update.status;
      final changed = await (_db.update(_db.incidents)..where((t) => t.backendId.equals(id)))
          .write(IncidentsCompanion(
        boilerHouseId: update.clearBoilerHouse
            ? const Value(null)
            : Value.absentIfNull(update.boilerHouseId),
        type: Value.absentIfNull(update.title),
        details: Value.absentIfNull(update.description),
        status: Value.absentIfNull(localStatus?.name),
        gisAnswerText: Value.absentIfNull(update.gisAnswerText),
        gisAnswerAt: editsReply ? const Value(null) : const Value.absent(),
        gisAnswerFullText: Value.absentIfNull(update.gisAnswerText),
        gisAnswerExecutorName: Value.absentIfNull(update.gisAnswerExecutorName),
        gisAnswerExecutorGuid: Value.absentIfNull(update.gisAnswerExecutorGuid),
        gisAnswerMarkDone: Value.absentIfNull(update.gisAnswerMarkDone),
        gisAnswerAutoSend: Value.absentIfNull(update.gisAnswerAutoSend),
        severity: update.severity != null
            ? Value(incidentSeverityCode(update.severity))
            : const Value.absent(),
        resourceHotWaterStopped: update.resourceHotWaterStopped != null
            ? Value(update.resourceHotWaterStopped == 1)
            : const Value.absent(),
        resourceHeatingStopped: update.resourceHeatingStopped != null
            ? Value(update.resourceHeatingStopped == 1)
            : const Value.absent(),
        assignedTo: Value.absentIfNull(update.assignedTo),
        resolvedAt: gisReopen ? const Value(null) :
            Value.absentIfNull(gisDone ? now : parse(update.resolvedAt)),
        startedAt: Value.absentIfNull(parse(update.startedAt)),
        finishedAt: Value.absentIfNull(parse(update.finishedAt)),
        autoResolveOnFinish: Value.absentIfNull(update.autoResolveOnFinish),
        inactiveBoilerNumbers: update.inactiveBoilerNumbers != null
            ? Value(jsonEncode(update.inactiveBoilerNumbers))
            : const Value.absent(),
        supplyFullyStopped: update.clearBoilerHouse
            ? const Value(false)
            : Value.absentIfNull(update.supplyFullyStopped),
        colorStatus: (update.clearBoilerHouse ||
                update.supplyFullyStopped != null ||
                update.resourceHotWaterStopped != null ||
                update.resourceHeatingStopped != null ||
                update.inactiveBoilerNumbers != null ||
                update.boilerStopped != null)
            ? const Value(null)
            : const Value.absent(),
        pipeSegmentId: (update.clearBoilerHouse || update.clearPipeSegment)
            ? const Value(null)
            : Value.absentIfNull(update.pipeSegmentId),
        networkNodeId: (update.clearBoilerHouse || update.clearNetworkNode)
            ? const Value(null)
            : Value.absentIfNull(update.networkNodeId),
        defectLatitude: (update.clearBoilerHouse || update.clearPipeSegment)
            ? const Value(null)
            : Value.absentIfNull(update.defectLatitude),
        defectLongitude: (update.clearBoilerHouse || update.clearPipeSegment)
            ? const Value(null)
            : Value.absentIfNull(update.defectLongitude),
        isTemporaryRepair: (update.clearBoilerHouse || update.clearTemporaryRepair)
            ? const Value(false)
            : Value.absentIfNull(update.isTemporaryRepair),
        temporaryRepairType: (update.clearBoilerHouse || update.clearTemporaryRepair)
            ? const Value(null)
            : Value.absentIfNull(update.temporaryRepairType),
        temporaryRepairResolvedAt: (update.clearBoilerHouse || update.clearTemporaryRepair)
            ? const Value(null)
            : Value.absentIfNull(update.temporaryRepairResolvedAt),
        equipmentUnitId: (update.clearBoilerHouse || update.clearEquipmentUnit)
            ? const Value(null)
            : Value.absentIfNull(update.equipmentUnitId),
        boilerStopped: update.clearBoilerHouse
            ? const Value(false)
            : Value.absentIfNull(update.boilerStopped),
        powerLossPercent: (update.clearBoilerHouse || update.clearPowerLoss)
            ? const Value(null)
            : Value.absentIfNull(update.powerLossPercent),
        powerLossMw: (update.clearBoilerHouse || update.clearPowerLoss)
            ? const Value(null)
            : Value.absentIfNull(update.powerLossMw),
        powerLossGcalH: (update.clearBoilerHouse || update.clearPowerLoss)
            ? const Value(null)
            : Value.absentIfNull(update.powerLossGcalH),
        boilerOperatingMode: (update.clearBoilerHouse || update.clearBoilerOperatingMode)
            ? const Value(null)
            : Value.absentIfNull(update.boilerOperatingMode),
        rootCauseSummary: update.clearRootCauseSummary
            ? const Value(null)
            : Value.absentIfNull(update.rootCauseSummary),
        equipmentUnitImpactsJson: update.clearBoilerHouse
            ? const Value(null)
            : (update.equipmentUnitImpacts != null
                ? Value(jsonEncode(
                    update.equipmentUnitImpacts!.map((u) => u.toJson()).toList(),
                  ))
                : const Value.absent()),
        equipmentDefectsJson: update.equipmentDefects != null
            ? Value(jsonEncode(update.equipmentDefects!.map((d) => d.toJson()).toList()))
            : const Value.absent(),
        lastLocalEditAt: Value(now),
        localPendingAck: const Value(true),
      ));
      if (id < 0 && changed == 0) {
        throw StateError('Временный номер изменился. Откройте инцидент из журнала.');
      }
      if (resume) {
        // ГИС отсчитывает срок с регистрации, в том числе при возобновлении.
        await (_db.update(_db.incidents)..where((t) => t.backendId.equals(id)))
            .write(IncidentsCompanion(
          finishedAt: gis ? const Value.absent() : const Value(null),
          resolvedAt: const Value(null),
          autoResolveOnFinish: const Value(false),
        ));
      }

      if (update.affectedHouseIds != null) {
        await (_db.delete(_db.affectedHouses)..where((t) => t.incidentId.equals(id))).go();
        for (final houseId in update.affectedHouseIds!) {
          await _db.into(_db.affectedHouses).insert(
                AffectedHousesCompanion.insert(incidentId: id, savedLocationId: houseId),
                mode: InsertMode.insertOrIgnore,
              );
        }
      }

      final changes = update.toJson()..remove('id');
      if (resume) {
        changes['finished_at'] = null;
        changes['auto_resolve_on_finish'] = false;
      }
      if (await mergeIntoPendingCreate('incident', id, changes)) return;

      await enqueueChange(
        entityType: 'incident',
        entityId: id,
        actionType: 'update',
        payload: {
          ...update.toJson(),
          if (resume) '_resume': true,
          idempotencyField: const Uuid().v4(),
        },
        // Use the version the editor was based on, not a concurrent WS write.
        baseVersion: baseVersion ?? await incidentBaseVersion(id),
      );
    });
  }

  /// OFFLINE: удаление инцидента без сети.
  ///
  /// Неотправленные правки, комментарии и фото к нему теряют смысл и
  /// убираются из очереди. Если инцидент и создан без сети — на сервер
  /// не уходит ничего.
  Future<void> deleteIncidentOffline(int id) => transaction(() async {
    _ensureActive();
    if (id < 0) {
      final create = await (_db.select(_db.pendingChanges)
            ..where((t) => t.entityType.equals('incident') & t.entityId.equals(id) &
                t.actionType.equals('create'))
            ..limit(1)).getSingleOrNull();
      if (create == null) {
        throw StateError('Временный номер изменился. Откройте инцидент из журнала.');
      }
      if (create.syncStatus == 'syncing' ||
          (create.syncStatus == 'pending' && create.lastAttemptAt != null)) {
        throw StateError('Дождитесь подтверждения создания перед удалением');
      }
    }
    final attachments = await (_db.select(_db.offlineOutbox)
          ..where((t) => t.status.isNotValue(OutboxStatus.synced) &
              t.operationType.isIn(const [
                OutboxOperationType.incidentChatMessage, 'mutation:incident_attachment'
              ]) & t.endpoint.like('/incidents/$id/%'))
          ..orderBy([(t) => OrderingTerm.desc(t.id)])).get();
    final outbox = OfflineOutboxRepository(_db);
    for (final item in attachments) {
      await outbox.deleteItem(item.id);
    }
    final related = await (_db.select(_db.pendingChanges)
          ..where((t) =>
              t.entityType.isIn(const ['incident', 'incident_comment', 'incident_photo']) &
              t.entityId.equals(id) &
              t.syncStatus.isNotIn(const ['syncing'])))
        .get();
    for (final c in related) {
      if (decodePayload(c)['temp_photo_id'] case final int tempPhoto) {
        await _discardOfflinePhoto(tempPhoto, force: true);
      }
      await deletePendingChange(c.id);
    }
    await (_db.delete(_db.incidentComments)..where((t) => t.incidentId.equals(id))).go();
    await deleteIncident(id);
    if (id > 0) {
      await enqueueChange(
        entityType: 'incident',
        entityId: id,
        actionType: 'delete',
        payload: {idempotencyField: const Uuid().v4()},
      );
    }
  });

  /// OFFLINE: комментарий без сети.
  ///
  /// Сразу появляется в чате (временный отрицательный id) и уходит в
  /// очередь. После отправки временная запись заменяется серверной.
  Future<void> addCommentOffline({
    required int incidentId,
    required String text,
    int? userId,
    String? authorName,
    String? authorAvatarUrl,
  }) => transaction(() async {
    _ensureActive();
    final tempId = newTempId();
    await _db.into(_db.incidentComments).insert(
          IncidentCommentsCompanion.insert(
            backendId: Value(tempId),
            id: 'local_$tempId',
            incidentId: Value(incidentId),
            commentText: text,
            createdAt: DateTime.now().toUtc(),
            userId: Value(userId ?? 0),
            authorName: Value(authorName),
            authorAvatarUrl: Value(authorAvatarUrl),
          ),
          mode: InsertMode.insertOrReplace,
        );
    await enqueueChange(
      entityType: 'incident_comment',
      entityId: incidentId,
      actionType: 'create',
      payload: {'text': text, 'temp_comment_id': tempId},
    );
  });

  /// Отмена комментария, ещё не отправленного на сервер.
  Future<void> discardOfflineComment(int tempCommentId) async {
    final changes = await (_db.select(_db.pendingChanges)
          ..where((t) =>
              t.entityType.equals('incident_comment') &
              t.syncStatus.isNotIn(const ['syncing'])))
        .get();
    for (final c in changes) {
      if (decodePayload(c)['temp_comment_id'] == tempCommentId) {
        await deletePendingChange(c.id);
      }
    }
    await deleteComment(tempCommentId);
  }

  /// Комментарий отправлен: временная запись заменяется серверной.
  Future<void> replaceOfflineComment(int tempCommentId, IncidentComment real) async {
    await deleteComment(tempCommentId);
    await upsertComments(real.incidentId, [real]);
  }

  /// OFFLINE: фото без сети.
  ///
  /// Use the original filename for both attempts. Multipart idempotency
  /// compares the filename and content, even if the camera file is gone.
  Future<void> savePhotoOffline({
    required int incidentId,
    required String sourcePath,
    @Deprecated('Photo bytes now use the scoped database') Directory? pendingDir,
    String? idempotencyKey,
  }) async {
    final file = File(sourcePath);
    await savePhotoBytesOffline(
      incidentId: incidentId,
      bytes: await file.readAsBytes(),
      name: file.uri.pathSegments.last,
      idempotencyKey: idempotencyKey,
    );
  }

  /// Web pickers expose bytes, not durable filesystem paths. The record and
  /// the upload are committed together, including for a temporary incident.
  Future<void> savePhotoBytesOffline({
    required int incidentId,
    required Uint8List bytes,
    required String name,
    String? idempotencyKey,
  }) => transaction(() async {
    _ensureActive();
    final tempId = newTempId();
    final key = 'incident-photo:${const Uuid().v4()}';
    await OfflineBlobStore(_db).put(key, bytes, name: name, pinned: true);
    await _db.into(_db.incidentPhotos).insert(IncidentPhotosCompanion.insert(
      id: 'local_$tempId',
      backendId: Value(tempId),
      incidentId: Value(incidentId),
      url: Value(key),
      fileName: name,
      fileSize: Value(bytes.length),
      createdAt: Value(DateTime.now()),
    ));
    await enqueueChange(
      entityType: 'incident_photo',
      entityId: incidentId,
      actionType: 'create',
      payload: {'blob_key': key, 'temp_photo_id': tempId,
        idempotencyField: ?idempotencyKey},
    );
  });

  OfflineBlobStore get photoBlobs => OfflineBlobStore(_db);

  Future<void> deleteIncidentPhotoOffline(int incidentId, int photoId) =>
      transaction(() async {
        _ensureActive();
        if (incidentId <= 0 || photoId <= 0) throw ArgumentError('Некорректный номер фото');
        await deleteIncidentPhoto(photoId);
        await enqueueChange(
          entityType: 'incident_photo',
          entityId: incidentId,
          actionType: 'delete',
          payload: {'photo_id': photoId, idempotencyField: const Uuid().v4()},
        );
      });

  Future<OfflineBlob?> getPhotoBytes(String key) => photoBlobs.get(key);

  Future<void> acknowledgePhotoBytes(int changeId, int tempId, String key) =>
      transaction(() async {
        _ensureActive();
        await deleteIncidentPhoto(tempId);
        await OfflineBlobStore(_db).delete(key);
        await updatePendingStatus(changeId, 'synced', clearError: true);
      });

  /// Отмена фото, ещё не загруженного на сервер: строка, очередь и файл.
  Future<void> discardOfflinePhoto(int tempPhotoId, {bool rejectedByServer = false}) =>
      transaction(() => _discardOfflinePhoto(tempPhotoId, force: rejectedByServer));

  Future<void> _discardOfflinePhoto(int tempPhotoId, {bool force = false}) async {
    _ensureActive();
    final changes = await (_db.select(_db.pendingChanges)
          ..where((t) => t.entityType.equals('incident_photo')))
        .get();
    for (final c in changes) {
      final payload = decodePayload(c);
      if (payload['temp_photo_id'] == tempPhotoId) {
        if (!force && (c.syncStatus == 'syncing' ||
            (c.syncStatus == 'pending' && c.lastAttemptAt != null))) {
          throw StateError('Фотография уже отправляется. Дождитесь подтверждения.');
        }
        if (payload['blob_key'] case final String key) {
          await OfflineBlobStore(_db).delete(key);
        }
        final path = payload['local_path'] as String?;
        if (path != null) {
          try {
            final f = File(path);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
        await (_db.delete(_db.pendingChanges)..where((t) => t.id.equals(c.id))).go();
      }
    }
    await (_db.delete(_db.incidentPhotos)..where((t) => t.backendId.equals(tempPhotoId))).go();
  }

  /// Пути файлов, которые ещё ждут загрузки — для очистки «осиротевших».
  Future<Set<String>> pendingPhotoPaths() async {
    final changes = await (_db.select(_db.pendingChanges)
          ..where((t) => t.entityType.equals('incident_photo')))
        .get();
    return {
      for (final c in changes)
        if (decodePayload(c)['local_path'] case final String p) p,
    };
  }

  /// Временный id заменён настоящим после отправки на сервер.
  ///
  /// К этому моменту сервис уже записал серверную версию под настоящим id
  /// (createIncident → upsertIncidents). Раньше здесь менялся первичный
  /// ключ временной строки на тот же настоящий id — нарушение уникальности,
  /// транзакция падала, изменение считалось неотправленным и уходило на
  /// сервер повторно: инцидент дублировался.
  Future<void> resolveTemporaryId(String entityType, int tempId, int realId) async {
    if (tempId > 0) return;

    await _db.transaction(() async {
      if (entityType == 'incident') {
        final realExists = await (_db.select(_db.incidents)
              ..where((t) => t.backendId.equals(realId)))
            .getSingleOrNull() != null;

        // A server snapshot may have arrived without the client UUID.
        // Keep the locally edited draft if a follow-up is still pending.
        final newerDraft = realExists && await (_db.select(_db.pendingChanges)
              ..where((t) => t.entityType.equals('incident') &
                  t.entityId.equals(tempId) &
                  t.actionType.equals('update') &
                  t.syncStatus.equals('pending'))
              ..limit(1)).getSingleOrNull() != null;
        if (realExists && !newerDraft) {
          await (_db.delete(_db.affectedHouses)..where((t) => t.incidentId.equals(tempId))).go();
          await (_db.delete(_db.incidents)..where((t) => t.backendId.equals(tempId))).go();
        } else {
          if (newerDraft) {
            await (_db.delete(_db.affectedHouses)..where((t) => t.incidentId.equals(realId))).go();
            await (_db.delete(_db.incidents)..where((t) => t.backendId.equals(realId))).go();
          }
          await (_db.update(_db.affectedHouses)..where((t) => t.incidentId.equals(tempId)))
              .write(AffectedHousesCompanion(incidentId: Value(realId)));
          await (_db.update(_db.incidents)..where((t) => t.backendId.equals(tempId)))
              .write(IncidentsCompanion(
                backendId: Value(realId),
              ));
        }

        await OfflineOutboxRepository(_db).resolveOutboxId(tempId, realId);
        // Фото и комментарии, добавленные к ещё не отправленному инциденту.
        await (_db.update(_db.incidentPhotos)..where((t) => t.incidentId.equals(tempId)))
            .write(IncidentPhotosCompanion(incidentId: Value(realId)));
        await (_db.update(_db.incidentComments)..where((t) => t.incidentId.equals(tempId)))
            .write(IncidentCommentsCompanion(incidentId: Value(realId)));

        // Отложенные действия над ним — теперь с настоящим id.
        await (_db.update(_db.pendingChanges)
              ..where((t) =>
                  t.entityType.isIn(const ['incident', 'incident_comment', 'incident_photo']) &
                  t.entityId.equals(tempId)))
            .write(PendingChangesCompanion(entityId: Value(realId)));
      }
    });
  }

  /// Не запускаем серверный автоподбор поверх ещё не отправленного паспорта.
  Future<Set<(bool, int)>> pendingBuildingEdits() async {
    final jobs = await (_db.select(_db.pendingChanges)
          ..where((t) =>
              t.entityType.isIn(const ['boiler_house', 'saved_location']) &
              t.syncStatus.isIn(const ['pending', 'syncing'])))
        .get();
    return {
      for (final job in jobs)
        if (job.entityId != null) (job.entityType == 'saved_location', job.entityId!),
    };
  }

  /// Защита оптимистичного переноса при фоновом обновлении графа до PUT.
  /// Источник этих изменений — задача здания, отдельный batch не нужен.
  Future<({Set<String> nodes, Set<String> segments})> _pendingBuildingLinks() async {
    final jobs = await (_db.select(_db.pendingChanges)..where((t) =>
        t.entityType.isIn(const ['boiler_house', 'saved_location']) &
        t.syncStatus.isIn(const ['pending', 'syncing']) & t.actionType.equals('update'))).get();
    final nodes = <String>{}, segments = <String>{};
    for (final job in jobs) {
      final data = decodePayload(job);
      nodes.addAll((data['_building_nodes'] as List? ?? const []).whereType<String>());
      segments.addAll((data['_building_segments'] as List? ?? const []).whereType<String>());
    }
    return (nodes: nodes, segments: segments);
  }

  /// Версия, которую сервер действительно заменил нашим PUT. Если перед
  /// переносом кто-то уже менял участок, обычный контроль конфликтов остаётся.
  Future<void> acceptBuildingNetworkVersions(Object? raw) async {
    if (raw is! Map) return;
    final changed = <String, Map<String, ({DateTime before, String after})>>{};
    for (final field in ['nodes', 'segments']) {
      for (final row in (raw[field] as List? ?? const []).whereType<Map>()) {
        final uuid = row['local_uuid'];
        final before = DateTime.tryParse(row['before']?.toString() ?? '');
        final after = row['after'];
        if (uuid is! String || before == null || after is! String ||
            DateTime.tryParse(after) == null) {
          continue;
        }
        (changed[field] ??= {})[uuid] = (before: before, after: after);
      }
    }
    if (changed.isEmpty) return;
    invalidateSnapshot('heating_network');
    await transaction(() async {
      for (final task in await _networkTasks()) {
        if (task.syncStatus != 'pending') continue;
        final payload = decodePayload(task);
        var dirty = false;
        for (final field in changed.keys) {
          final key = field == 'nodes' ? 'node_versions' : 'segment_versions';
          final versions = networkVersions(payload, key);
          for (final entry in changed[field]!.entries) {
            final expected = DateTime.tryParse(versions[entry.key] ?? '');
            if (expected?.isAtSameMomentAs(entry.value.before) != true) continue;
            versions[entry.key] = entry.value.after;
            dirty = true;
          }
          payload[key] = versions;
        }
        if (dirty) {
          await (_db.update(_db.pendingChanges)..where((t) => t.id.equals(task.id)))
              .write(PendingChangesCompanion(payload: Value(encodePayload(payload))));
        }
      }
      for (final field in changed.keys) {
        for (final entry in changed[field]!.entries) {
          final uuid = entry.key;
          final after = entry.value.after;
          // WebSocket мог уже доставить эту или более свежую версию.
          if (field == 'nodes') {
            final row = await (_db.select(_db.networkNodes)
              ..where((t) => t.localUuid.equals(uuid))).getSingleOrNull();
            if (row == null || row.syncStatus != 'synced' ||
                DateTime.tryParse(row.updatedAt ?? '')?.isAtSameMomentAs(entry.value.before) != true) {
              continue;
            }
            await (_db.update(_db.networkNodes)..where((t) => t.localUuid.equals(uuid)))
                .write(NetworkNodesCompanion(updatedAt: Value(after)));
          } else {
            final row = await (_db.select(_db.pipeSegments)
              ..where((t) => t.localUuid.equals(uuid))).getSingleOrNull();
            if (row == null || row.syncStatus != 'synced' ||
                DateTime.tryParse(row.updatedAt ?? '')?.isAtSameMomentAs(entry.value.before) != true) {
              continue;
            }
            await (_db.update(_db.pipeSegments)..where((t) => t.localUuid.equals(uuid)))
                .write(PipeSegmentsCompanion(updatedAt: Value(after)));
          }
        }
      }
    });
  }

  /// Геометрия здания и вводы меняются в одной транзакции. На сервер
  /// уходит только правка здания: его PUT сам обновляет весь связанный граф.
  /// Оставляем нетронутыми статусы ранее отложенных правок труб.
  Future<void> applyBuildingFootprint({
    required bool isHouse,
    required int id,
    required Map<String, dynamic> additionalData,
    required LatLng center,
    String? updatedAt,
    Map<String, dynamic>? offlineUpdate,
    Object? networkVersions,
    String? baseVersion,
    int? floors,
    String? houseKind,
  }) => _db.transaction(() async {
    final entity = isHouse ? 'saved_location' : 'boiler_house';
    if (offlineUpdate == null && (await _idsWithPendingEdits(entity)).contains(id)) return;
    final version = updatedAt == null ? null : DateTime.tryParse(updatedAt);
    final data = Value(jsonEncode(additionalData));
    late final LatLng oldCenter;
    late final String? oldJson;
    if (isHouse) {
      final row = await (_db.select(_db.savedLocations)
        ..where((t) => t.backendId.equals(id))).getSingleOrNull();
      if (row == null || (version != null && row.updatedAt?.isAfter(version) == true)) return;
      oldCenter = LatLng(row.latitude ?? 0, row.longitude ?? 0);
      oldJson = row.additionalDataJson;
      await (_db.update(_db.savedLocations)..where((t) => t.id.equals(row.id)))
          .write(SavedLocationsCompanion(
        latitude: Value(center.latitude),
        longitude: Value(center.longitude),
        additionalDataJson: data,
        floors: Value(floors ?? row.floors),
        gisHouseKind: Value(offlineUpdate?.containsKey('gis_house_kind') == true
            ? offlineUpdate!['gis_house_kind'] as String?
            : houseKind ?? row.gisHouseKind),
        updatedAt: Value(version ?? row.updatedAt),
      ));
    } else {
      final row = await (_db.select(_db.boilerHouses)
        ..where((t) => t.backendId.equals(id))).getSingleOrNull();
      if (row == null || (version != null && row.updatedAt?.isAfter(version) == true)) return;
      oldCenter = LatLng(row.latitude ?? 0, row.longitude ?? 0);
      oldJson = row.additionalDataJson;
      await (_db.update(_db.boilerHouses)..where((t) => t.backendId.equals(id)))
          .write(BoilerHousesCompanion(
        latitude: Value(center.latitude),
        longitude: Value(center.longitude),
        additionalDataJson: data,
        updatedAt: Value(version ?? row.updatedAt),
      ));
    }
    final moved = <String>[], attached = <String>{};
    final targets = <String, LatLng>{};
    final targetVersions = <String, DateTime>{};
    final segmentVersions = <String, DateTime>{};
    if (networkVersions is Map) {
      for (final row in (networkVersions['segments'] as List? ?? const []).whereType<Map>()) {
        final after = DateTime.tryParse(row['after']?.toString() ?? '');
        if (row['local_uuid'] is String && after != null) {
          segmentVersions[row['local_uuid'] as String] = after;
        }
      }
      for (final row in (networkVersions['nodes'] as List? ?? const []).whereType<Map>()) {
        if (row['local_uuid'] is String && row['latitude'] is num && row['longitude'] is num) {
          final after = DateTime.tryParse(row['after']?.toString() ?? '');
          if (after != null) targetVersions[row['local_uuid'] as String] = after;
          targets[row['local_uuid'] as String] = LatLng((row['latitude'] as num).toDouble(),
              (row['longitude'] as num).toDouble());
        }
      }
    }
    Future<void> queueEdit() async {
      if (offlineUpdate != null) {
        await enqueueChange(entityType: entity, entityId: id, actionType: 'update',
            payload: {...offlineUpdate, '_building_nodes': moved, '_building_segments': attached.toList()},
            baseVersion: baseVersion);
      }
    }
    final ring = parseBoilerBuildingPolygon(additionalData);
    if (ring == null) return queueEdit();
    List<LatLng>? old;
    if (oldJson != null) {
      try {
        final decoded = jsonDecode(oldJson);
        if (decoded is Map<String, dynamic>) old = parseBoilerBuildingPolygon(decoded);
      } on FormatException {
        // В старом кэше геометрия могла отсутствовать.
      }
    }
    final sameRing = old != null && old.length == ring.length &&
        old.indexed.every((pair) => pair.$2 == ring[pair.$1]);
    if (sameRing && targets.isEmpty) {
      return queueEdit();
    }
    final nodes = await (_db.select(_db.networkNodes)..where((t) =>
        t.isDeleted.equals(false) & (isHouse
          ? t.locationId.equals(id) & t.nodeType.equals(NetworkNodeType.buildingEntry.wire)
          : t.boilerHouseId.equals(id) & t.nodeType.equals(NetworkNodeType.boilerHouse.wire)))).get();
    for (final n in nodes) {
      final entry = LatLng(n.latitude, n.longitude);
      final nodeVersion = DateTime.tryParse(n.updatedAt ?? '');
      final cutoff = targetVersions[n.localUuid] ?? version;
      if (cutoff != null && n.syncStatus == 'synced' && nodeVersion != null &&
          nodeVersion.isAfter(cutoff)) {
        continue;
      }
      final target = n.syncStatus == 'synced' ? targets[n.localUuid] : null;
      if (sameRing && target == null) continue;
      final point = target ?? relocatedBuildingEntry(
          entry: entry, oldCenter: oldCenter, oldRing: old, newRing: ring);
      // По WS мог прийти только узел. До прихода сегмента замыкаем и его.
      if (point == null || (point == entry && target == null)) continue;
      await (_db.update(_db.networkNodes)..where((t) => t.localUuid.equals(n.localUuid)))
          .write(NetworkNodesCompanion(latitude: Value(point.latitude), longitude: Value(point.longitude)));
      moved.add(n.localUuid);
      await _movePipeEnds(n.localUuid, point,
          attached: attached, serverVersions: segmentVersions);
    }
    if (moved.isNotEmpty) invalidateSnapshot('heating_network');
    await queueEdit();
  });

  Future<void> _movePipeEnds(String uuid, LatLng point, {
    String? pendingAt,
    Set<String>? attached,
    Map<String, DateTime> serverVersions = const {},
    Set<String> deleted = const {},
    Map<String, String>? versions,
  }) async {
    final rows = await (_db.select(_db.pipeSegments)..where((t) =>
        t.isDeleted.equals(false) &
        (t.startNodeLocalUuid.equals(uuid) | t.endNodeLocalUuid.equals(uuid)))).get();
    for (final row in rows) {
      if (deleted.contains(row.localUuid)) continue;
      final cutoff = serverVersions[row.localUuid];
      if (cutoff != null && row.syncStatus == 'synced' &&
          DateTime.tryParse(row.updatedAt ?? '')?.isAfter(cutoff) == true) {
        continue;
      }
      attached?.add(row.localUuid);
      if (row.syncStatus == 'synced' && row.backendId != null && row.updatedAt != null) {
        versions?[row.localUuid] = row.updatedAt!;
      }
      final pts = List.of(_mapPipeSegmentDb(row).coordinates);
      if (pts.length < 2) continue;
      if (row.startNodeLocalUuid == uuid) pts.first = point;
      if (row.endNodeLocalUuid == uuid) pts.last = point;
      await (_db.update(_db.pipeSegments)..where((t) => t.localUuid.equals(row.localUuid)))
          .write(PipeSegmentsCompanion(
        coordinatesJson: Value(jsonEncode([for (final p in pts) [p.latitude, p.longitude]])),
        calculatedLengthM: Value(calculatePolylineLengthM(pts)),
        syncStatus: pendingAt == null ? const Value.absent() : const Value('pending'),
        updatedAt: pendingAt == null ? const Value.absent() : Value(pendingAt),
      ));
    }
  }

  Future<void> upsertBoilerHouses(List<BoilerHouseResponse> boilerHouses) async {
    if (boilerHouses.isEmpty) return;
    final dirty = await _idsWithPendingEdits('boiler_house');
    await _db.batch((batch) {
      for (final bh in boilerHouses) {
        if (dirty.contains(bh.id)) continue;
        batch.insert(
          _db.boilerHouses,
          BoilerHousesCompanion.insert(
            backendId: Value(bh.id),
            boilerHouseUUID: Value(bh.boilerHouseUUID),
            name: Value(bh.address),
            latitude: Value(bh.latitude),
            longitude: Value(bh.longitude),
            siteNumber: Value(bh.siteNumber),
            siteManager: Value(bh.siteManager),
            siteManagerId: Value(bh.siteManagerId),
            updatedAt: Value(bh.updatedAt != null ? DateTime.parse(bh.updatedAt!) : null),
            totalBoilersCount: Value(bh.totalBoilersCount),
            additionalDataJson: Value(
              bh.additionalData != null && bh.additionalData!.isNotEmpty
                  ? jsonEncode(bh.additionalData)
                  : null,
            ),
          ),
          mode: InsertMode.insertOrReplace,
        );
        if (bh.photos != null) {
          batch.deleteWhere(_db.boilerPhotos, (t) =>
              t.boilerHouseId.equals(bh.id) & t.backendId.isBiggerThanValue(0));
          for (final photo in bh.photos!) {
            batch.insert(
              _db.boilerPhotos,
              _boilerPhoto(bh.id, photo),
              mode: InsertMode.insertOrReplace,
            );
          }
        }
      }
    });
  }


  Stream<List<BoilerHouseResponse>> watchAllBoilerHouses() {
    return _db.select(_db.boilerHouses).watch()
      .map((rows) {
      return rows.map((dbBh) => _mapBoilerHouseToResponse(dbBh)).toList();
    });
  }

  /// Очистка кэша ТОЛЬКО домов — после массового удаления на сервере.
  ///
  /// Вычислять, каких именно домов не стало, незачем: удаляются все
  /// непривязанные к котельным, их бывают тысячи, и список приходит с
  /// сервера заново при первом же запросе.
  Future<void> clearSavedLocations() async {
    _forgetSnapshot('saved_location');
    await _db.transaction(() async {
      await (_db.delete(_db.affectedHouses)).go();
      await (_db.delete(_db.housePhotos)).go();
      await saveMapDirectory(null);
      await _db.delete(_db.savedLocations).go();
    });
    logDebug('🗑️ [SyncRepo] Cleared cached saved locations');
  }

  /// Полная очистка кэша домов и котельных для принудительной пересинхронизации
  Future<void> clearAllCachedData() async {
    _forgetSnapshot('saved_location');
    _forgetSnapshot('boiler_house');
    await _db.transaction(() async {
      await saveMapDirectory(null);
      await _db.delete(_db.savedLocations).go();
      await _db.delete(_db.boilerHouses).go();
    });
    logDebug('🗑️ [SyncRepo] Cleared all cached locations and boiler houses');
  }

  /// Очистка серверных кэш-таблиц Drift при `system.reload` (restore бэкапа,
  /// clear-data, delete-all ПД, импорт) с ГАРАНТИРОВАННЫМ сохранением очередей
  /// `pending_changes` и `offline_outbox` (а также локальных отрицательных ID).
  Future<void> clearAllDomainCacheTables({List<String> scopes = const []}) async {
    final normalized = scopes.map((s) => s.toLowerCase()).toSet();
    final isFull = normalized.isEmpty || normalized.contains('all');
    for (final scope in const ['saved_location', 'boiler_house', 'incident']) {
      if (isFull || normalized.contains(scope)) _forgetSnapshot(scope);
    }

    await _db.transaction(() async {
      if (isFull || normalized.contains('incident')) {
        await (_db.delete(_db.affectedHouses)
              ..where((t) => t.incidentId.isBiggerOrEqualValue(0)))
            .go();
        await (_db.delete(_db.incidentPhotos)
              ..where((t) => t.backendId.isBiggerOrEqualValue(0)))
            .go();
        await (_db.delete(_db.incidentComments)
              ..where((t) => t.backendId.isBiggerOrEqualValue(0)))
            .go();
        await (_db.delete(_db.incidents)
              ..where((t) => t.backendId.isBiggerOrEqualValue(0)))
            .go();
        await (_db.delete(_db.syncMetadata)
              ..where((t) => t.syncKey.like('chat_synced_at_%')))
            .go();
      }
      if (isFull || normalized.contains('saved_location')) {
        await saveMapDirectory(null);
        await (_db.delete(_db.affectedHouses)
              ..where((t) => t.savedLocationId.isBiggerOrEqualValue(0)))
            .go();
        await (_db.delete(_db.housePhotos)
              ..where((t) => t.backendId.isBiggerOrEqualValue(0))).go();
        await (_db.delete(_db.savedLocations)..where((t) => t.backendId.isBiggerThanValue(0))).go();
      }
      if (isFull || normalized.contains('boiler_house')) {
        await (_db.delete(_db.boilerPhotos)
              ..where((t) => t.backendId.isBiggerOrEqualValue(0))).go();
        await (_db.delete(_db.boilerHouses)..where((t) => t.backendId.isBiggerThanValue(0))).go();
      }
      if (isFull || normalized.contains('management_company')) {
        await _db.delete(_db.managementCompanies).go();
      }
      if (isFull ||
          normalized.contains('payment_document') ||
          normalized.contains('cashier_operation')) {
        await _db.delete(_db.paymentDocumentsLocal).go();
      }
      if (isFull) {
        await _db.delete(_db.appUsers).go();
        await _db.delete(_db.actionLogs).go();
      }
    });
    logDebug('🗑️ [SyncRepo] Cleared Drift domain cache tables (scopes=${isFull ? 'ALL' : normalized.join(',')})');
  }

  /// Записываем правку и задание на отправку в одной транзакции.
  Future<void> saveLocationEditOffline({
    required SavedLocationResponse local,
    required Map<String, dynamic> payload,
    required String? baseVersion,
  }) => transaction(() async {
    _ensureActive();
    await enqueueChange(
      entityType: 'saved_location',
      entityId: local.id,
      actionType: 'update',
      payload: payload,
      baseVersion: baseVersion,
    );
    // Фильтр входящих данных в upsertSavedLocations пропустил бы наш же дом.
    // Снимок из открытой формы может не содержать последних фотографий.
    await _upsertLocationPage([local], replacePhotos: false);
    _ensureActive();
    invalidateSnapshot('saved_location');
  });

  Future<void> upsertSavedLocations(List<SavedLocationResponse> locations) async {
    if (locations.isEmpty) return;
    await _db.transaction(() async {
      await _writeLocationRows(locations, await _idsWithPendingEdits('saved_location'));
    });
  }

  /// Keep all pages in the same Drift transaction. A nested transaction
  /// per page wakes map subscriptions on every released savepoint.
  Future<bool> applyLocationPagesIfCurrent(
    int version,
    int pageCount,
    Future<({List<SavedLocationResponse> items, List<int> deleted})> Function(int) loadPage,
    Future<void> Function() finish, {
    required bool delta,
  }) => applySnapshotIfCurrent('saved_location', version, () async {
    _ensureActive();
    final dirty = delta ? await pendingIds('saved_location') : await _idsWithPendingEdits('saved_location');
    for (var i = 0; i < pageCount; i++) {
      final page = await loadPage(i);
      // Skipping a conflicted row and advancing the delta cursor would
      // permanently lose the server change. Retry from the old checkpoint.
      if (delta &&
          dirty.isNotEmpty &&
          (page.items.any((row) => dirty.contains(row.id)) || page.deleted.any(dirty.contains))) {
        throw const SnapshotSuperseded('saved_location');
      }
      if (page.deleted.isNotEmpty) {
        await _deleteLocationChanges(page.deleted);
      }
      await _writeLocationRows(page.items, dirty);
    }
    await finish();
    _ensureActive();
  });

  /// Only explicit tombstones can remove rows from a partial snapshot.
  /// A repeated delete is valid if a websocket event arrived first.
  Future<void> _deleteLocationChanges(List<int> ids) async {
    final photos = _db.housePhotos;
    final affected = _db.affectedHouses;
    final unsentPhoto = _db.selectOnly(photos)
      ..addColumns([photos.backendId])
      ..where(photos.houseId.isIn(ids) & photos.backendId.isSmallerOrEqualValue(0))
      ..limit(1);
    final localIncident = _db.selectOnly(affected)
      ..addColumns([affected.incidentId])
      ..where(affected.savedLocationId.isIn(ids) & affected.incidentId.isSmallerThanValue(0))
      ..limit(1);
    if (await unsentPhoto.getSingleOrNull() != null || await localIncident.getSingleOrNull() != null) {
      throw const SnapshotSuperseded('saved_location');
    }
    await _db.batch((batch) {
      // OfflineResolver falls back to an older HTTP detail if its Drift
      // row is missing. Remove that copy even after a websocket deletion.
      batch.deleteWhere(_db.httpCacheEntries, (t) => t.path.isIn(ids.map((id) => '/locations/$id')));
      batch.deleteWhere(affected, (t) => t.savedLocationId.isIn(ids));
      batch.deleteWhere(photos, (t) => t.houseId.isIn(ids));
      batch.deleteWhere(_db.savedLocations, (t) => t.backendId.isIn(ids));
    });
  }

  /// До v39 в кеше не было номеров ГИС. Берём их из уже открытой
  /// страницы, не сбрасывая курсор изменений и не трогая другие поля.
  Future<void> fillMissingRegistryNumbers(List<SavedLocationResponse> rows) async {
    _ensureActive();
    final numbers = <int, String>{
      for (final house in rows)
        if (house.id > 0 && house.gisUniqueNumber?.trim().isNotEmpty == true)
          house.id: house.gisUniqueNumber!,
    };
    if (numbers.isEmpty) return;
    final table = _db.savedLocations;
    final missing = await (_db.selectOnly(table)
      ..addColumns([table.backendId])
      ..where(table.backendId.isIn(numbers.keys) &
          table.gisUniqueNumber.isNull() & table.isStub.equals(false))).get();
    if (missing.isEmpty) return;
    _ensureActive();
    await _db.batch((batch) {
      for (final row in missing) {
        final id = row.read(table.backendId)!;
        batch.update(table, SavedLocationsCompanion(gisUniqueNumber: Value(numbers[id])),
            where: (t) => t.backendId.equals(id) & t.gisUniqueNumber.isNull());
      }
    });
  }

  Future<void> _writeLocationRows(List<SavedLocationResponse> locations, Set<int> dirty) async {
    if (dirty.isNotEmpty) {
      locations = locations.where((loc) => !dirty.contains(loc.id)).toList();
    }
    for (var start = 0; start < locations.length; start += 200) {
      final page = locations.sublist(start, (start + 200).clamp(0, locations.length));
      await _upsertLocationPage(page);
      if (start + page.length < locations.length) {
        await Future<void>.delayed(Duration.zero);
      }
    }
  }

  Future<void> _upsertLocationPage(
    List<SavedLocationResponse> locations, {
    bool replacePhotos = true,
  }) async {
    final t = _db.savedLocations;
    final rows = await (_db.selectOnly(t)
          ..addColumns([t.id, t.backendId])
          ..where(t.backendId.isIn(locations.map((l) => l.id))))
        .get();
    final existingIdByBackend = {
      for (final row in rows) row.read(t.backendId)!: row.read(t.id)!,
    };
    final resetPhotos = [for (final loc in locations) if (replacePhotos && loc.photos != null) loc.id];
    await _db.batch((batch) {
      if (resetPhotos.isNotEmpty) {
        batch.deleteWhere(_db.housePhotos, (t) =>
            t.houseId.isIn(resetPhotos) & t.backendId.isBiggerThanValue(0));
      }
      for (final loc in locations) {
        final companion = SavedLocationsCompanion(
          isStub: const Value(false),
          backendId: Value(loc.id),
          locationUUID: Value(loc.locationUUID),
          name: Value(loc.name),
          latitude: Value(loc.latitude),
          longitude: Value(loc.longitude),
          managementCompany: Value(loc.managementCompanyId),
          managementCompanyName: Value(loc.managementCompanyName),
          boilerHouseId: Value(loc.boilerHouseId),
          floors: Value(loc.floors),
          residentsCount: Value(loc.residentsCount),
          rooms: Value(loc.rooms),
          totalArea: Value(loc.totalArea),
          yearBuilt: Value(loc.yearBuilt),
          fiasHouseGuid: Value(loc.fiasHouseGuid),
          fiasAOGuid: Value(loc.fiasAOGuid),
          accounts: Value(loc.accountsCount),
          providesHeating: Value(loc.providesHeating ?? false),
          providesHotWater: Value(loc.providesHotWater ?? false),
          heatLoadHeatingGcalH: Value(loc.heatLoadHeatingGcalH),
          heatLoadDhwGcalH: Value(loc.heatLoadDhwGcalH),
          updatedAt: Value(
              loc.updatedAt != null ? DateTime.tryParse(loc.updatedAt!) : null),
          // Характеристики и ГИС: без них кэш терял введённое вручную.
          cadastralNumber: Value(loc.cadastralNumber),
          commissioningDate: Value(loc.commissioningDate != null
              ? DateTime.tryParse(loc.commissioningDate!)
              : null),
          stoveType: Value(loc.stoveType),
          housingType: Value(loc.housingType),
          entrancesCount: Value(loc.entrancesCount),
          nonlivingCount: Value(loc.nonlivingCount),
          nonlivingArea: Value(loc.nonlivingArea),
          gisOktmo: Value(loc.gisOktmo),
          gisState: Value(loc.gisState),
          gisLifecycleStage: Value(loc.gisLifecycleStage),
          undergroundFloors: Value(loc.undergroundFloors),
          gisTimezone: Value(loc.gisTimezone),
          gisCulturalHeritage: Value(loc.gisCulturalHeritage),
          gisFederalProperty: Value(loc.gisFederalProperty),
          gisMunicipalProperty: Value(loc.gisMunicipalProperty),
          gisHostelType: Value(loc.gisHostelType),
          gisStatus: Value(loc.gisStatus),
          isOffBalance: Value(loc.isOffBalance ?? false),
          offBalanceReason: Value(loc.offBalanceReason),
          offBalanceManual: Value(loc.offBalanceManual ?? false),
          offBalanceSince: Value(loc.offBalanceSince),
          gisHouseKind: Value(loc.gisHouseKind),
          gisUniqueNumber: Value(loc.gisUniqueNumber),
          additionalDataJson: Value(
            loc.additionalData != null && loc.additionalData!.isNotEmpty
                ? jsonEncode(loc.additionalData)
                : null,
          ),
        );

        final existingLocalId = existingIdByBackend[loc.id];
        if (existingLocalId != null) {
          batch.update(
            _db.savedLocations,
            companion,
            where: (t) => t.id.equals(existingLocalId),
          );
        } else {
          batch.insert(
            _db.savedLocations,
            companion,
            mode: InsertMode.insertOrReplace,
          );
        }

        if (replacePhotos && loc.photos != null) {
          for (final photo in loc.photos!) {
            batch.insert(
              _db.housePhotos,
              HousePhotosCompanion.insert(
                backendId: Value(photo.id),
                url: Value(photo.url),
                thumbnailUrl: Value(photo.thumbnailUrl),
                createdAt: DateTime.tryParse(photo.createdAt ?? '') ?? DateTime.now(),
                fileName: photo.url.split('/').last.isEmpty
                    ? 'photo.jpg'
                    : photo.url.split('/').last,
                id: photo.id.toString(),
                sha256: '',
                houseId: Value(loc.id),
              ),
              mode: InsertMode.insertOrReplace,
            );
          }
        }
      }
    });
  }

  Future<void> deduplicateSavedLocations() async {
    // v23+ has a unique index. For older databases let SQLite find
    // duplicates without materialising all house fields in the UI isolate.
    final index = await _db.customSelect(
      """SELECT 1 FROM pragma_index_list('saved_locations')
         WHERE name = 'saved_locations_backend_id' AND "unique" = 1""",
    ).getSingleOrNull();
    if (index != null) return;
    await _db.customUpdate(
      'DELETE FROM saved_locations WHERE backend_id <> 0 AND id NOT IN '
      '(SELECT MIN(id) FROM saved_locations WHERE backend_id <> 0 GROUP BY backend_id)',
      updates: {_db.savedLocations},
    );
  }

  static const _directoryKey = 'map:locations';
  static const _directoryPrefix = 'map:locations:';
  // Upgrades can start offline with a fully populated legacy cache, before
  // the first /locations/count. This uncorrelated probe runs once per query.
  static const _largeCache = 'EXISTS (SELECT 1 FROM saved_locations '
      'LIMIT 1 OFFSET ${LocationDirectory.pageThreshold})';

  Future<void> saveMapDirectory(LocationDirectory? directory) => _db.transaction(() async {
    final current = await _directoryRows().get();
    if (_sameDirectory(_readDirectory(current), directory) &&
        (directory != null || current.isEmpty)) {
      return;
    }
    await (_db.delete(_db.syncMetadata)
          ..where((t) => t.syncKey.equals(_directoryKey) | t.syncKey.like('$_directoryPrefix%')))
        .go();
    if (directory != null) {
      await _db.batch((batch) {
        void add(String key, int count) => batch.insert(
          _db.syncMetadata,
          SyncMetadataCompanion.insert(syncKey: key, lastActionId: Value(count)),
        );
        add(_directoryKey, directory.activeCount);
        directory.boilerCounts.forEach((id, count) => add('$_directoryPrefix$id', count));
      });
    }
    // A region can have zero actual map points. Even then the SQL
    // projection changes, including when switching back to a small list.
    _db.markTablesUpdated({_db.savedLocations});
  });

  SimpleSelectStatement<$SyncMetadataTable, SyncMetadataDb> _directoryRows() =>
      (_db.select(_db.syncMetadata)
            ..where((t) => t.syncKey.equals(_directoryKey) | t.syncKey.like('$_directoryPrefix%')));

  LocationDirectory? _readDirectory(List<SyncMetadataDb> rows) {
    final total = rows.where((r) => r.syncKey == _directoryKey).firstOrNull;
    if (total == null) return null;
    return LocationDirectory(total.lastActionId, {
      for (final row in rows)
        if (row.syncKey.startsWith(_directoryPrefix))
          int.parse(row.syncKey.substring(_directoryPrefix.length)): row.lastActionId,
    });
  }

  static bool _sameDirectory(LocationDirectory? a, LocationDirectory? b) =>
      a?.activeCount == b?.activeCount && mapEquals(a?.boilerCounts, b?.boilerCounts);

  Future<void> refreshLocalMapDirectory(int count, {bool onlyIfMissing = false}) async {
    if (count <= LocationDirectory.pageThreshold) {
      await saveMapDirectory(null);
    } else if (!onlyIfMissing || _readDirectory(await _directoryRows().get()) == null) {
      await saveMapDirectory(await _localMapDirectory());
    }
  }

  Future<LocationDirectory> _localMapDirectory() async {
    final totals = await OfflineCacheStore(
      _db,
      isRsoOnly: _isRsoOnly,
    ).locationResponse({'with_boiler_counts': 'true', 'off_balance': 'all'}, count: true);
    return LocationDirectory.fromApi(totals as Map);
  }

  Stream<LocationDirectory?> watchMapDirectory() =>
      _directoryRows().watch().map(_readDirectory).distinct(_sameDirectory).asyncMap((directory) async {
        if (directory != null) return directory;
        if (await _db.customSelect('SELECT 1 WHERE $_largeCache').getSingleOrNull() == null) {
          return null;
        }
        return _localMapDirectory();
      });

  static const _hasCoordinates = '(latitude <> 0 OR longitude <> 0) AND '
      '(abs(latitude - $gisPlaceholderLatitude) > 0.000001 OR '
      'abs(longitude - $gisPlaceholderLongitude) > 0.000001)';

  Stream<List<SavedLocationResponse>> watchAllLocations({bool forMap = false}) {
    final query = _db.select(_db.savedLocations).join([
      leftOuterJoin(_db.housePhotos, _db.housePhotos.houseId.equalsExp(_db.savedLocations.backendId)),
    ]);
    if (forMap) {
      query.where(const CustomExpression<bool>(
        "(NOT $_largeCache AND NOT EXISTS (SELECT 1 FROM sync_metadata WHERE sync_key = '$_directoryKey')) "
        "OR ($_hasCoordinates) OR saved_locations.backend_id IN "
        "(SELECT saved_location_id FROM affected_houses)",
      ));
    }

    return query.watch()
      .map((rows) {
      final Map<int, SavedLocationDb> locsMap = {};
      final Map<int, List<HousePhotoDb>> photosMap = {};

      for (final row in rows) {
        final loc = row.readTable(_db.savedLocations);
        final photo = row.readTableOrNull(_db.housePhotos);

        final bid = loc.backendId ?? 0;
        locsMap[bid] = loc;
        if (photo != null) {
          photosMap.putIfAbsent(bid, () => []).add(photo);
        }
      }

      return locsMap.values.map((loc) {
        return _mapLocationToResponse(loc, photos: photosMap[loc.backendId]);
      }).toList();
    });
  }

  /// Порядок отправки (меньше — раньше). Сущность, на которую ссылаются,
  /// уходит раньше ссылающейся: инцидент — после котельной, комментарий и
  /// фото — после инцидента (у которого мог быть временный id).
  static int priorityFor(String entityType) {
    switch (entityType) {
      case 'management_company':
        return 0;
      case 'boiler_house':
        return 1;
      case 'saved_location':
        return 2;
      case 'account':
        return 3;
      case 'incident':
        return 4;
      case 'incident_comment':
      case 'incident_photo':
        return 5;
      default:
        return 6;
    }
  }

  static Uint8List encodePayload(Map<String, dynamic> payload) =>
      Uint8List.fromList(utf8.encode(jsonEncode(payload)));

  static Map<String, dynamic> decodePayload(PendingChangeDb change) {
    if (change.payload == null) return <String, dynamic>{};
    try {
      final v = jsonDecode(utf8.decode(change.payload!));
      return v is Map<String, dynamic> ? v : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// Служебные поля payload (не уходят на сервер в теле запроса):
  /// - [idempotencyField] — постоянный ключ создания (Idempotency-Key);
  /// - [baseVersionField] — updated_at версии, поверх которой сделана правка
  ///   (If-Unmodified-Since → 409 при чужом изменении).
  static const idempotencyField = '_idem';
  static const firstAttemptField = '_first_attempt_at';
  static const baseVersionField = '_base';

  Future<void> enqueueChange({
    required String entityType,
    int? entityId,
    required String actionType,
    required Map<String, dynamic> payload,
    int? priority,
    String? baseVersion,
  }) async {
    // OFFLINE (фаза 8): у каждого отложенного создания свой ключ на всю
    // жизнь в очереди — повтор после потерянного ответа не даст дубль.
    if (actionType == 'create' && payload[idempotencyField] == null) {
      payload = {...payload, idempotencyField: const Uuid().v4()};
    }
    if (baseVersion != null || actionType == 'update' && (entityId ?? 0) < 0) {
      payload = {...payload, baseVersionField: baseVersion};
    }
    await _db.into(_db.pendingChanges).insert(
          PendingChangesCompanion.insert(
            entityType: entityType,
            entityId: Value(entityId ?? 0),
            actionType: actionType,
            payload: Value(encodePayload(payload)),
            priority: Value(priority ?? priorityFor(entityType)),
            syncStatus: const Value('pending'),
            createdAt: DateTime.now(),
          ),
        );
  }

  Stream<void> get inserts => _db.tableUpdates(
    TableUpdateQuery.onTable(_db.pendingChanges, limitUpdateKind: UpdateKind.insert),
  ).map((_) {});

  /// Изменения, готовые к отправке, в порядке отправки.
  ///
  /// Внутри одного приоритета — по времени создания, так create уходит
  /// раньше update/delete той же сущности.
  Future<List<PendingChangeDb>> getPendingChanges() {
    return (_db.select(_db.pendingChanges)
          ..where((t) => t.syncStatus.equals('pending'))
          ..orderBy([
            (t) => OrderingTerm(expression: t.priority, mode: OrderingMode.asc),
            (t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.asc),
            (t) => OrderingTerm(expression: t.id, mode: OrderingMode.asc),
          ]))
        .get();
  }

  // Atomically acquire the latest edit. A cancelled row must never be sent.
  Future<PendingChangeDb?> claimPending(int id, DateTime attemptedAt) {
    return _db.transaction(() async {
      final row = await getPendingChangeById(id);
      if (row == null || row.syncStatus != 'pending') return null;
      Value<Uint8List?> data = const Value.absent();
      if (row.actionType == 'create') {
        final body = decodePayload(row);
        if (!body.containsKey(firstAttemptField)) {
          // Older releases stored only the time of the last attempt.
          final first = row.lastAttemptAt == null ? attemptedAt : row.createdAt;
          body[firstAttemptField] = first.toUtc().toIso8601String();
          data = Value(encodePayload(body));
        }
      }
      final update = PendingChangesCompanion(
        syncStatus: const Value('syncing'),
        lastAttemptAt: Value(attemptedAt),
        payload: data,
      );
      final changed = await (_db.update(_db.pendingChanges)
            ..where((t) => t.id.equals(id) & t.syncStatus.equals('pending')))
          .write(update);
      return changed == 1 ? row.copyWithCompanion(update) : null;
    });
  }

  Future<void> updatePendingStatus(
    int id,
    String status, {
    int? retryCount,
    String? lastError,
    bool clearError = false,
    DateTime? attemptedAt,
  }) async {
    await (_db.update(_db.pendingChanges)..where((t) => t.id.equals(id))).write(
      PendingChangesCompanion(
        syncStatus: Value(status),
        retryCount: retryCount != null ? Value(retryCount) : const Value.absent(),
        lastError: clearError
            ? const Value(null)
            : (lastError != null ? Value(lastError) : const Value.absent()),
        lastAttemptAt: attemptedAt != null ? Value(attemptedAt) : const Value.absent(),
      ),
    );
  }

  Future<PendingChangeDb?> getPendingChangeById(int id) {
    return (_db.select(_db.pendingChanges)..where((t) => t.id.equals(id)))
        .getSingleOrNull();
  }

  Future<void> deletePendingChange(int id) async {
    await (_db.delete(_db.pendingChanges)..where((t) => t.id.equals(id))).go();
  }

  /// Competes with [claimPending] in the same database. Only the exact row
  /// displayed before confirmation may be discarded, including its payload.
  Future<bool> cancelPendingChange(PendingChangeDb expected) => transaction(() async {
    _ensureActive();
    final current = await getPendingChangeById(expected.id);
    if (current == null || current != expected ||
        !const {'pending', 'failed', 'conflict'}.contains(current.syncStatus)) {
      return false;
    }
    final id = current.entityId ?? 0;
    final payload = decodePayload(current);
    switch (current.entityType) {
      case 'incident' when current.actionType == 'create' && id < 0:
        final sending = await (_db.select(_db.pendingChanges)
              ..where((t) => t.entityId.equals(id) &
                  t.entityType.isIn(const ['incident', 'incident_comment', 'incident_photo']) &
                  t.syncStatus.equals('syncing'))
              ..limit(1)).getSingleOrNull();
        if (sending != null) return false;
        await deleteIncidentOffline(id);
      case 'incident_comment':
        if (payload['temp_comment_id'] case final int temp) {
          await discardOfflineComment(temp);
        }
      case 'incident_photo':
        if (payload['temp_photo_id'] case final int temp) {
          await discardOfflinePhoto(temp);
        }
      case 'account' when current.actionType == 'create' && id < 0:
        await OfflineCacheStore(_db).deleteRecord(OfflineCollections.account, '$id');
    }
    await deletePendingChange(current.id);
    return true;
  });

  /// Только для явного сброса локальных изменений. Выход сохраняет очередь.
  Future<void> clearPendingQueue() async {
    final queued = await (_db.select(_db.pendingChanges)
          ..where((t) => t.entityType.equals('incident_photo'))).get();
    for (final item in queued) {
      if (decodePayload(item)['blob_key'] case final String key) {
        await photoBlobs.delete(key);
      }
    }
    for (final path in await pendingPhotoPaths()) {
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await _db.delete(_db.pendingChanges).go();
    await (_db.delete(_db.incidentPhotos)..where((t) => t.backendId.isSmallerThanValue(0))).go();
    await (_db.delete(_db.incidentComments)..where((t) => t.backendId.isSmallerThanValue(0))).go();
    // Инциденты, созданные без сети: без очереди они уже никогда не уйдут.
    await (_db.delete(_db.affectedHouses)..where((t) => t.incidentId.isSmallerThanValue(0))).go();
    await (_db.delete(_db.incidents)..where((t) => t.backendId.isSmallerThanValue(0))).go();
  }

  /// Отправленные изменения больше не нужны — очередь не должна расти.
  Future<void> purgeSyncedChanges() async {
    await (_db.delete(_db.pendingChanges)
          ..where((t) => t.syncStatus.isIn(const ['synced', 'resolved'])))
        .go();
  }

  /// A conflict may only be retried against the version actually reviewed.
  /// A concurrent edit after the review must still produce a 409.
  Future<bool> retryPendingChange(int id, {String? reviewedVersion}) async {
    final row = await getPendingChangeById(id);
    if (row == null || !const {'failed', 'conflict'}.contains(row.syncStatus)) {
      return false;
    }
    return _requeue(row, reviewedVersion: reviewedVersion);
  }

  /// Массовый повтор не заменяет решение пользователя по каждому конфликту.
  Future<({int retried, int skippedConflicts})> retryAllFailed() async {
    final rows = await (_db.select(_db.pendingChanges)
          ..where((t) => t.syncStatus.equals('failed')))
        .get();
    final conflicts = await (_db.select(_db.pendingChanges)
          ..where((t) => t.syncStatus.equals('conflict')))
        .get();
    var retried = 0;
    for (final row in rows) {
      if (await _requeue(row)) retried++;
    }
    return (retried: retried, skippedConflicts: conflicts.length);
  }

  Future<bool> _requeue(PendingChangeDb row, {String? reviewedVersion}) async {
    Value<Uint8List?> payload = const Value.absent();
    if (row.syncStatus == 'conflict') {
      if (row.actionType != 'update' || reviewedVersion == null ||
          DateTime.tryParse(reviewedVersion) == null) {
        return false;
      }
      payload = Value(encodePayload({
        ...decodePayload(row),
        baseVersionField: reviewedVersion,
        idempotencyField: const Uuid().v4(),
      }));
    }
    final count = await (_db.update(_db.pendingChanges)
      ..where((t) => t.id.equals(row.id) & t.syncStatus.equals(row.syncStatus))).write(
      PendingChangesCompanion(
        syncStatus: const Value('pending'),
        retryCount: const Value(0),
        lastAttemptAt: const Value(null),
        payload: payload,
      ),
    );
    return count == 1;
  }

  /// После сбоя приложения во время отправки статус мог остаться
  /// 'syncing' навсегда — такие изменения больше никогда не уходили.
  Future<void> resetStuckSyncing() async {
    await (_db.update(_db.pendingChanges)..where((t) => t.syncStatus.equals('syncing')))
        .write(const PendingChangesCompanion(syncStatus: Value('pending')));
  }

  /// Всё, что ещё не дошло до сервера, — для экрана очереди.
  Stream<List<PendingChangeDb>> watchUnsyncedChanges() {
    return (_db.select(_db.pendingChanges)
          ..where((t) => t.syncStatus.isNotIn(const ['synced', 'resolved']))
          ..orderBy([
            (t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.asc),
          ]))
        .watch();
  }

  /// Число изменений по статусам: pending/syncing/failed/conflict.
  Stream<Map<String, int>> watchPendingCounts() {
    final count = _db.pendingChanges.id.count();
    final query = _db.selectOnly(_db.pendingChanges)
      ..addColumns([_db.pendingChanges.syncStatus, count])
      ..where(_db.pendingChanges.syncStatus.isNotIn(const ['synced', 'resolved']))
      ..groupBy([_db.pendingChanges.syncStatus]);
    return query.watch().map((rows) => {
          for (final r in rows)
            r.read(_db.pendingChanges.syncStatus)!: r.read(count) ?? 0,
        });
  }

  /// После успешной отправки правки объект на сервере получил новый
  /// updated_at. Следующие правки того же объекта в очереди сделаны тем же
  /// пользователем — их «базовую» версию переносим на новую, иначе каждая
  /// получила бы 409 из-за собственной предыдущей правки.
  Future<void> rebasePending(String entityType, int entityId, String? newBase) async {
    if (newBase == null || entityId == 0) return;
    final rows = await (_db.select(_db.pendingChanges)
          ..where((t) =>
              t.entityType.equals(entityType) &
              t.entityId.equals(entityId) &
              t.syncStatus.equals('pending')))
        .get();
    for (final r in rows) {
      final payload = decodePayload(r);
      if (!payload.containsKey(baseVersionField)) continue;
      payload[baseVersionField] = newBase;
      await (_db.update(_db.pendingChanges)..where((t) => t.id.equals(r.id)))
          .write(PendingChangesCompanion(payload: Value(encodePayload(payload))));
    }
  }

  Future<void> markPendingConflict(String entityType, int entityId, String reason) async {
    await (_db.update(_db.pendingChanges)
          ..where((t) =>
              t.entityType.equals(entityType) &
              t.entityId.equals(entityId) &
              t.syncStatus.equals('pending')))
        .write(PendingChangesCompanion(
      syncStatus: const Value('conflict'),
      lastError: Value(reason),
    ));
  }

  /// Версия инцидента с сервера, поверх которой сейчас правят локально.
  Future<String?> incidentBaseVersion(int id) async {
    final row = await (_db.select(_db.incidents)..where((t) => t.backendId.equals(id)))
        .getSingleOrNull();
    return row?.gisServerUpdatedAt ??
        row?.lastServerUpdateAt?.toUtc().toIso8601String().replaceFirst('.000Z', 'Z');
  }

  /// Влить правку в ещё не отправленное создание той же записи.
  /// true — влито, отдельное изменение ставить не нужно.
  Future<bool> mergeIntoPendingCreate(
    String entityType,
    int tempId,
    Map<String, dynamic> changes,
  ) async {
    if (tempId >= 0) return false;
    final pendingCreate = await (_db.select(_db.pendingChanges)
          ..where((t) =>
              t.entityType.equals(entityType) &
              t.actionType.equals('create') &
              t.entityId.equals(tempId) &
              t.syncStatus.isIn(const ['pending', 'failed']))
          ..limit(1))
        .getSingleOrNull();
    // The server may already have accepted a create whose response was lost.
    // Never change its body under the same key. Queue a dependent PUT instead.
    if (pendingCreate == null || pendingCreate.lastAttemptAt != null ||
        pendingCreate.syncStatus != 'pending') {
      return false;
    }
    final payload = decodePayload(pendingCreate)..addAll(changes);
    final count = await (_db.update(_db.pendingChanges)..where((t) =>
        t.id.equals(pendingCreate.id) & t.syncStatus.equals('pending') &
        t.lastAttemptAt.isNull()))
        .write(PendingChangesCompanion(payload: Value(encodePayload(payload))));
    return count == 1;
  }

  /// Убрать из очереди все неотправленные действия над записью — например,
  /// запись, созданную без сети, удалили, так и не отправив.
  Future<int> dropPendingFor(String entityType, int entityId) async {
    return (_db.delete(_db.pendingChanges)
          ..where((t) =>
              t.entityType.equals(entityType) &
              t.entityId.equals(entityId) &
              t.syncStatus.isNotIn(const ['syncing'])))
        .go();
  }

  /// Временный id заменён настоящим в отложенных действиях
  /// (для сущностей без своей таблицы в Drift, например лицевых счетов).
  Future<void> remapPendingEntityId(String entityType, int tempId, int realId) async {
    await _db.transaction(() async {
      await (_db.update(_db.pendingChanges)
            ..where((t) => t.entityType.equals(entityType) & t.entityId.equals(tempId)))
          .write(PendingChangesCompanion(entityId: Value(realId)));
      await OfflineOutboxRepository(_db).resolveOutboxId(tempId, realId);
    });
  }

  Future<Set<int>> _idsWithPendingEdits(String type) async {
    final rows = await (_db.select(_db.pendingChanges)
          ..where((t) =>
              t.entityType.equals(type) &
              t.syncStatus.equals('pending')))
        .get();
    // 'failed' сюда не входит: сервер правку отклонил, и его версия
    // должна снова показываться (server wins), а не застыть навсегда.
    return {
      for (final r in rows)
        if (r.entityId != null && r.entityId != 0) r.entityId!,
    };
  }

  int _replayGeneration = 0;
  int get replayGeneration => _replayGeneration;

  /// A restored database can start again below the previous ActionLog head.
  /// Drop only v2 ordering state. The v3 epoch/cursor belongs to the transport.
  Future<void> resetReplay(int watermark, String cursorKey, String scannedKey) async {
    await (_db.delete(_db.syncMetadata)
          ..where((t) => t.syncKey.like('realtime:%') |
                         t.syncKey.isIn([cursorKey, scannedKey])))
        .go();
    await updateSyncCursor(cursorKey, watermark);
    await updateSyncCursor(scannedKey, watermark);
    await updateSyncCursor('realtime:reset', watermark);
    _replayGeneration++;
  }

  Future<int?> getSyncCursor(String key) async {
    final row = await (_db.select(_db.syncMetadata)
          ..where((t) => t.syncKey.equals(key)))
        .getSingleOrNull();
    return row?.lastActionId;
  }

  Future<void> updateSyncCursor(String key, int actionId) async {
    final next = SyncMetadataCompanion.insert(
      syncKey: key,
      lastActionId: Value(actionId),
      lastQueriedAt: Value(DateTime.now()),
    );
    // A slower HTTP page can finish after a newer WS action. Compare in
    // SQLite so a concurrent write cannot slip between a read and an update.
    await _db.into(_db.syncMetadata).insert(
      next,
      onConflict: DoUpdate(
        (_) => next,
        where: (old) => old.lastActionId.isSmallerThanValue(actionId),
      ),
    );
  }

  Future<void> deleteIncident(int backendId) async {
    await (_db.delete(_db.affectedHouses)..where((t) => t.incidentId.equals(backendId))).go();
    await (_db.delete(_db.incidentPhotos)..where((t) => t.incidentId.equals(backendId) & t.backendId.isBiggerThanValue(0))).go();
    await (_db.delete(_db.incidentComments)..where((t) => t.incidentId.equals(backendId) & t.backendId.isBiggerThanValue(0))).go();
    await (_db.delete(_db.incidents)..where((t) => t.backendId.equals(backendId))).go();
  }

  /// Remove local incidents that no longer exist on the server.
  /// Called after a full GET /incidents/ refresh to reconcile stale data.
  Future<void> reconcileIncidents(List<int> serverIncidentIds) async {
    final dirty = await pendingIds('incident');

    final localIncidents = await _db.select(_db.incidents).get();
    final serverIdSet = serverIncidentIds.toSet()..addAll(dirty);

    final toDelete = localIncidents
        .where((inc) => inc.backendId > 0 && !serverIdSet.contains(inc.backendId))
        .map((inc) => inc.backendId)
        .toList();

    if (toDelete.isEmpty) return;

    await _db.transaction(() async {
      for (final id in toDelete) {
        await deleteIncident(id);
      }
    });

    dev.log('🗑️ [SyncRepo] Reconciled: removed ${toDelete.length} stale incidents', name: 'SYNC');
  }

  /// Remove local boiler houses that no longer exist on the server.
  /// Called after a full GET /boiler-houses/ refresh to reconcile stale data.
  Future<void> reconcileBoilerHouses(List<int> serverIds, {bool cascade = true}) async {
    final dirty = await pendingIds('boiler_house');

    final local = await _db.select(_db.boilerHouses).get();
    final serverIdSet = serverIds.toSet()..addAll(dirty);

    final toDelete = local
        .where((bh) => bh.backendId > 0 && !serverIdSet.contains(bh.backendId))
        .map((bh) => bh.backendId)
        .toList();

    if (toDelete.isEmpty) return;

    await _db.transaction(() async {
      for (final id in toDelete) {
        if (cascade) {
          await deleteBoilerHouseCascade(id);
        } else {
          await deleteBoilerHouse(id);
        }
      }
    });

    dev.log('🗑️ [SyncRepo] Reconciled: removed ${toDelete.length} stale boiler houses', name: 'SYNC');
  }

  /// Remove local saved locations that no longer exist on the server.
  /// Called after a full GET /locations/ refresh to reconcile stale data.
  Future<void> reconcileSavedLocations(List<int> serverIds, {bool mapOnly = false}) async {
    // Send one compact ID array to SQLite. Returning the full table of
    // IDs as Drift rows caused a long pause at the very end of a refresh.
    final pending = await pendingIds('saved_location');
    final args = [Variable.withString(jsonEncode(
      pending.isEmpty ? serverIds : [...serverIds, ...pending],
    ))];
    final stale = 'SELECT backend_id FROM saved_locations WHERE backend_id > 0 '
        '${mapOnly ? "AND ($_hasCoordinates) " : ""}'
        'AND backend_id NOT IN (SELECT value FROM json_each(?))';
    if (await _db.customSelect('$stale LIMIT 1', variables: args).getSingleOrNull() == null) {
      return;
    }
    await _db.transaction(() async {
      // Исчезновение с карты не подтверждает удаление дома из реестра.
      if (!mapOnly) {
        await _db.customUpdate(
          'DELETE FROM affected_houses WHERE saved_location_id IN ($stale)',
          variables: args, updates: {_db.affectedHouses},
        );
      }
      await _db.customUpdate(
        'DELETE FROM house_photos WHERE house_id IN ($stale)',
        variables: args, updates: {_db.housePhotos},
      );
      await _db.customUpdate(
        'DELETE FROM saved_locations WHERE backend_id IN ($stale)',
        variables: args, updates: {_db.savedLocations},
      );
    });
  }

  Future<void> deleteBoilerHouse(int backendId) async {
    await (_db.delete(_db.boilerPhotos)..where((t) => t.boilerHouseId.equals(backendId))).go();
    await (_db.delete(_db.boilerHouses)..where((t) => t.backendId.equals(backendId))).go();
  }

  /// Подтверждённое удаление на сервере. Потеря права на просмотр
  /// котельной обрабатывается отдельно через [deleteBoilerHouse].
  Future<void> deleteBoilerHouseCascade(int boilerHouseBackendId) async {
    await _db.transaction(() async {
      // Запрос, начатый до удаления, не должен восстановить старую привязку.
      invalidateSnapshot('saved_location');
      // Меняем только связь и автоматический статус. Дата и версия придут
      // с сервера. Ручные причины, фото, ЛС и локальные правки сохраняются.
      if (_isRsoOnly) {
        await (_db.update(_db.savedLocations)
              ..where((t) =>
                  t.boilerHouseId.equals(boilerHouseBackendId) &
                  t.offBalanceManual.equals(false) &
                  t.isOffBalance.equals(false)))
            .write(const SavedLocationsCompanion(
              boilerHouseId: Value(null),
              isOffBalance: Value(true),
              offBalanceReason: Value(noBoilerBalanceReason),
              offBalanceManual: Value(false),
              offBalanceSince: Value(null),
            ));
      }
      await (_db.update(_db.savedLocations)
            ..where((t) => t.boilerHouseId.equals(boilerHouseBackendId)))
          .write(const SavedLocationsCompanion(boilerHouseId: Value(null)));

      // Инциденты удаляются вместе с котельной, кроме неотправленных правок.
      final incidents = await (_db.select(_db.incidents)
        ..where((t) => t.boilerHouseId.equals(boilerHouseBackendId))).get();
      final pending = await pendingIds('incident');
      for (final inc in incidents) {
        if (inc.backendId <= 0 || pending.contains(inc.backendId)) continue;
        await deleteIncident(inc.backendId);
      }

      await deleteBoilerHouse(boilerHouseBackendId);
    });
    dev.log('🗑️ [SyncRepo] Cascade-deleted boiler house $boilerHouseBackendId with related data', name: 'SYNC');
  }

  Future<void> deleteSavedLocation(int backendId) async {
    // Сначала удаляем связи из affected_houses, чтобы не было FK constraint error
    await (_db.delete(_db.affectedHouses)..where((t) => t.savedLocationId.equals(backendId))).go();
    // Затем удаляем фото дома
    await (_db.delete(_db.housePhotos)..where((t) => t.houseId.equals(backendId))).go();
    // Теперь безопасно удаляем сам дом
    await (_db.delete(_db.savedLocations)..where((t) => t.backendId.equals(backendId))).go();
  }

  /// Возвращает список инцидентов, к которым привязан данный дом (location).
  /// Используется для предупреждения пользователя перед удалением дома.
  Future<List<IncidentResponse>> getIncidentsForLocation(int locationBackendId) async {
    // 1. Найти все incident_id из affected_houses для данного savedLocationId
    final affectedRows = await (_db.select(_db.affectedHouses)
          ..where((t) => t.savedLocationId.equals(locationBackendId)))
        .get();

    if (affectedRows.isEmpty) return [];

    final incidentIds = affectedRows.map((r) => r.incidentId).toSet().toList();

    // 2. Загрузить инциденты с boiler house info
    final rows = await (_db.select(_db.incidents).join([
      leftOuterJoin(_db.boilerHouses, _db.boilerHouses.backendId.equalsExp(_db.incidents.boilerHouseId)),
    ])..where(_db.incidents.backendId.isIn(incidentIds))).get();

    // 3. Маппинг в IncidentResponse (упрощённый, без affected houses и фото)
    return rows.map((row) {
      final inc = row.readTable(_db.incidents);
      final bh = row.readTableOrNull(_db.boilerHouses);
      return _mapIncidentToResponse(inc, boilerHouse: bh, affectedHousesRows: [], photos: []);
    }).toList();
  }

  /// Удаляет привязку дома от всех инцидентов (из таблицы affected_houses)
  Future<void> detachLocationFromIncidents(int locationBackendId) async {
    await (_db.delete(_db.affectedHouses)..where((t) => t.savedLocationId.equals(locationBackendId))).go();
  }

  Future<void> deleteIncidentPhoto(int backendId) async {
    final photo = await (_db.select(_db.incidentPhotos)
          ..where((t) => t.backendId.equals(backendId)))
        .getSingleOrNull();
    final incidentId = photo?.incidentId;

    dev.log('📸 [SyncRepo] deleteIncidentPhoto: backendId=$backendId, found=${photo != null}, incidentId=$incidentId', name: 'SYNC');

    final deletedCount = await (_db.delete(_db.incidentPhotos)
          ..where((t) => t.backendId.equals(backendId)))
        .go();

    dev.log('📸 [SyncRepo] deleteIncidentPhoto: deletedCount=$deletedCount', name: 'SYNC');

    if (incidentId != null) {
      await (_db.update(_db.incidents)..where((t) => t.backendId.equals(incidentId)))
          .write(IncidentsCompanion(lastLocalEditAt: Value(DateTime.now())));
      dev.log('📸 [SyncRepo] Bumped lastLocalEditAt for incident $incidentId', name: 'SYNC');
    }
  }

  Future<void> upsertLocationPhotos(int houseId, List<PhotoInfo> photos) async {
    if (photos.isEmpty || houseId <= 0) return;
    await _db.batch((batch) {
      for (final photo in photos) {
        batch.insert(
          _db.housePhotos,
          HousePhotosCompanion.insert(
            backendId: Value(photo.id),
            url: Value(photo.url),
            thumbnailUrl: Value(photo.thumbnailUrl),
            createdAt: DateTime.tryParse(photo.createdAt ?? '') ?? DateTime.now(),
            fileName: photo.url.split('/').last.isEmpty
                ? 'photo.jpg'
                : photo.url.split('/').last,
            id: photo.id.toString(),
            sha256: '',
            houseId: Value(houseId),
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }

  BoilerPhotosCompanion _boilerPhoto(int boilerHouseId, PhotoInfo photo) =>
          BoilerPhotosCompanion.insert(
            backendId: Value(photo.id),
            url: Value(photo.url),
            thumbnailUrl: Value(photo.thumbnailUrl),
            createdAt: Value(DateTime.tryParse(photo.createdAt ?? '') ?? DateTime.now()),
            fileName: photo.url.split('/').last.isEmpty
                ? 'photo.jpg'
                : photo.url.split('/').last,
            id: photo.id.toString(),
            boilerHouseId: Value(boilerHouseId),
          );

  Future<void> upsertBoilerPhotos(int boilerHouseId, List<PhotoInfo> photos) async {
    if (photos.isEmpty || boilerHouseId <= 0) return;
    await _db.batch((batch) {
      for (final photo in photos) {
        batch.insert(
          _db.boilerPhotos,
          _boilerPhoto(boilerHouseId, photo),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }

  /// Полностью сверяет локальный кэш фото котельной с ответом сервера.
  Future<void> replaceBoilerPhotos(int boilerHouseId, List<PhotoInfo> photos) async {
    if (boilerHouseId <= 0) return;
    await _db.transaction(() async {
      await (_db.delete(_db.boilerPhotos)
            ..where((t) => t.boilerHouseId.equals(boilerHouseId) & t.backendId.isBiggerThanValue(0)))
          .go();
      if (photos.isNotEmpty) {
        await upsertBoilerPhotos(boilerHouseId, photos);
      }
    });
  }

  Stream<List<PhotoInfo>> watchHousePhotos(int houseId) {
    return (_db.select(_db.housePhotos)
          ..where((t) => t.houseId.equals(houseId))
          ..orderBy([(t) => OrderingTerm.desc(t.backendId)]))
        .watch()
        .map((rows) => rows
            .map((p) => PhotoInfo(
                  id: p.backendId,
                  url: p.url ?? '',
                  thumbnailUrl: p.thumbnailUrl,
                  createdAt: p.createdAt.toIso8601String(),
                ))
            .toList());
  }

  Stream<List<PhotoInfo>> watchBoilerPhotos(int boilerHouseId) {
    return (_db.select(_db.boilerPhotos)
          ..where((t) => t.boilerHouseId.equals(boilerHouseId))
          ..orderBy([(t) => OrderingTerm.desc(t.backendId)]))
        .watch()
        .map((rows) => rows
            .map((p) => PhotoInfo(
                  id: p.backendId,
                  url: p.url ?? '',
                  thumbnailUrl: p.thumbnailUrl,
                  createdAt: p.createdAt?.toIso8601String(),
                ))
            .toList());
  }

  Future<void> deleteLocationPhoto(int backendId) async {
    await (_db.delete(_db.housePhotos)..where((t) => t.backendId.equals(backendId))).go();
  }

  Future<void> deleteBoilerPhoto(int backendId) async {
    await (_db.delete(_db.boilerPhotos)..where((t) => t.backendId.equals(backendId))).go();
  }

  // ----------------------------------------------------------------------
  // Mapping Helpers
  // ----------------------------------------------------------------------

  /// Парсит JSON-строку "[1,3]" → [1, 3]. Возвращает null если строка null/пустая.
  static List<int>? _parseInactiveBoilerNumbers(String? json) {
    if (json == null || json.isEmpty) return null;
    try {
      final decoded = jsonDecode(json);
      if (decoded is List) {
        return decoded.map((e) => (e as num).toInt()).toList();
      }
    } catch (_) {}
    return null;
  }

  IncidentResponse _mapIncidentToResponse(
    IncidentDb incident, {
    BoilerHouseDb? boilerHouse,
    required List<TypedResult> affectedHousesRows,
    required List<IncidentPhotoDb> photos,
    IncidentComment? lastComment,
  }) {
    final baseUrlPrefix = AppConstants.baseUrl.split('/api/v1')[0];

    return IncidentResponse(
      id: incident.backendId,
      boilerHouseId: incident.boilerHouseId,
      title: incident.type,
      description: incident.details,
      status: IncidentStatus.fromAny(incident.status),
      severity: incident.severity?.toString(),
      resourceHotWaterStopped: (incident.resourceHotWaterStopped == true) ? 1 : 0,
      resourceHeatingStopped: (incident.resourceHeatingStopped == true) ? 1 : 0,
      createdAt: incident.createdAt?.toIso8601String(),
      updatedAt: incident.gisServerUpdatedAt ??
          incident.lastServerUpdateAt?.toUtc().toIso8601String().replaceFirst('.000Z', 'Z'),
      resolvedAt: incident.resolvedAt?.toIso8601String(),
      startedAt: incident.startedAt?.toIso8601String(),
      finishedAt: incident.finishedAt?.toIso8601String(),
      autoResolveOnFinish: incident.autoResolveOnFinish ?? false,
      localUUID: incident.incidentUUID,
      localPendingAck: incident.localPendingAck,
      assignedTo: incident.assignedTo,
      affectedHouseIds: affectedHousesRows.map((r) => r.readTable(_db.affectedHouses).savedLocationId).toList(),
      affectedHouseDetails: affectedHousesRows.map((r) {
        final house = r.readTableOrNull(_db.savedLocations);
        return AffectedHouseDetail(
          savedLocationId: r.readTable(_db.affectedHouses).savedLocationId,
          residentsCount: house?.residentsCount,
          savedLocation: house == null ? null : _mapSavedLocationToInfo(house),
        );
      }).toList(),
      boilerHouse: boilerHouse != null ? _mapBoilerHouseToSummary(boilerHouse) : null,
      photos: photos.map((p) {
        final url = (p.url != null && p.url!.isNotEmpty) ? p.url! : '';
        final thumb = (p.thumbnailUrl != null && p.thumbnailUrl!.isNotEmpty) ? p.thumbnailUrl : null;
        // file:// — фото, снятое без сети и ещё не загруженное.
        final fullUrl = url.isEmpty
            ? ''
            : ((url.startsWith('http') || url.startsWith('file:')) ? url : '$baseUrlPrefix$url');
        final fullThumb = (thumb != null && !thumb.startsWith('http')) ? '$baseUrlPrefix$thumb' : thumb;
        
        return PhotoInfo(
          id: p.backendId,
          url: fullUrl,
          thumbnailUrl: fullThumb,
          createdAt: p.createdAt?.toIso8601String(),
        );
      }).toList(),
      notificationConfig: (incident.notificationConfigType != null) 
        ? NotificationConfig(
            type: AudienceType.fromAny(incident.notificationConfigType),
            roleIds: incident.notificationConfigRoleIds?.split(',').where((s) => s.isNotEmpty).toList(),
            userIds: incident.notificationConfigUserIds?.split(',').where((s) => s.isNotEmpty).map(int.parse).toList(),
          )
        : null,
      inactiveBoilerNumbers: _parseInactiveBoilerNumbers(incident.inactiveBoilerNumbers),
      supplyFullyStopped: incident.supplyFullyStopped,
      colorStatus: incident.colorStatus,
      lastComment: lastComment,
      // ─── ГИС ЖКХ ───
      gisAppealGuid: incident.gisAppealGuid,
      gisAppealNumber: incident.gisAppealNumber,
      gisAppealDate: incident.gisAppealDate,
      gisThemeCode: incident.gisThemeCode,
      gisThemeName: incident.gisThemeName,
      gisAddress: incident.gisAddress,
      gisPremisesNumber: incident.gisPremisesNumber,
      gisApplicantLastName: incident.gisApplicantLastName,
      gisApplicantFirstName: incident.gisApplicantFirstName,
      gisApplicantMiddleName: incident.gisApplicantMiddleName,
      gisApplicantOrg: incident.gisApplicantOrg,
      gisApplicantEmail: incident.gisApplicantEmail,
      gisApplicantPhone: incident.gisApplicantPhone,
      gisAppealStatus: incident.gisAppealStatus,
      gisText: incident.gisText,
      gisTopic: incident.gisTopic,
      gisSummary: incident.gisSummary,
      gisBriefSource: incident.gisBriefSource,
      gisDueDate: incident.gisDueDate,
      gisAnswerNotRequired: incident.gisAnswerNotRequired,
      gisCollective: incident.gisCollective,
      gisAnswerText: incident.gisAnswerText,
      gisAnswerExecutorGuid: incident.gisAnswerExecutorGuid,
      gisAnswerExecutorName: incident.gisAnswerExecutorName,
      gisAnswerMarkDone: incident.gisAnswerMarkDone,
      gisAnswerAutoSend: incident.gisAnswerAutoSend,
      gisAnswerAt: incident.gisAnswerAt,
      accountId: incident.accountId,
      gisAnswerPretrialEnabled: incident.gisAnswerPretrialEnabled,
      gisAnswerPretrialAttachmentId: incident.gisAnswerPretrialAttachmentId,
      gisAnswerPretrialDebtNoticeId: incident.gisAnswerPretrialDebtNoticeId,
      gisAnswerPretrialDeadline: incident.gisAnswerPretrialDeadline,
      gisAnswerPretrialAmount: incident.gisAnswerPretrialAmount,
      gisAnswerPretrialText: incident.gisAnswerPretrialText,
      gisAnswerPretrialGeneratedAt: incident.gisAnswerPretrialGeneratedAt,
      gisAnswerFullText: incident.gisAnswerFullText,
      gisAnswerPretrialIncludeBreakdown: incident.gisAnswerPretrialIncludeBreakdown,
      gisAnswerPretrialPeriodDate: incident.gisAnswerPretrialPeriodDate,
      gisAnswerPretrialPdfSha256: incident.gisAnswerPretrialPdfSha256,
      gisAnswerPretrialStatus: incident.gisAnswerPretrialStatus,
      pipeSegmentId: incident.pipeSegmentId,
      networkNodeId: incident.networkNodeId,
      defectLatitude: incident.defectLatitude,
      defectLongitude: incident.defectLongitude,
      isTemporaryRepair: incident.isTemporaryRepair,
      temporaryRepairType: incident.temporaryRepairType,
      temporaryRepairResolvedAt: incident.temporaryRepairResolvedAt,
      equipmentUnitId: incident.equipmentUnitId,
      boilerStopped: incident.boilerStopped,
      powerLossPercent: incident.powerLossPercent,
      powerLossMw: incident.powerLossMw,
      powerLossGcalH: incident.powerLossGcalH,
      boilerOperatingMode: incident.boilerOperatingMode,
      rootCauseSummary: incident.rootCauseSummary,
      equipmentUnit: _decodeEquipmentUnitBrief(incident.equipmentUnitJson),
      equipmentUnitImpacts:
          _decodeIncidentEquipmentUnitImpacts(incident.equipmentUnitImpactsJson),
      equipmentDefects: _decodeIncidentEquipmentDefects(incident.equipmentDefectsJson),
    );
  }

  List<IncidentEquipmentUnitImpact> _decodeIncidentEquipmentUnitImpacts(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((m) => IncidentEquipmentUnitImpact.fromJson(
                  Map<String, dynamic>.from(m),
                ))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  EquipmentUnitBrief? _decodeEquipmentUnitBrief(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return EquipmentUnitBrief.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  List<IncidentEquipmentDefectModel> _decodeIncidentEquipmentDefects(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((m) => IncidentEquipmentDefectModel.fromJson(
                  Map<String, dynamic>.from(m),
                ))
            .toList();
      }
    } catch (_) {}
    return const [];
  }


  SavedLocationInfo _mapSavedLocationToInfo(SavedLocationDb h) {
    return SavedLocationInfo(
      id: h.backendId ?? 0,
      name: h.name ?? '',
      latitude: h.latitude ?? 0.0,
      longitude: h.longitude ?? 0.0,
      floors: h.floors,
      rooms: h.rooms,
      totalArea: h.totalArea,
      residentsCount: h.residentsCount,
      yearBuilt: h.yearBuilt,
    );
  }

  BoilerHouseSummary _mapBoilerHouseToSummary(BoilerHouseDb bh) {
    return BoilerHouseSummary(
      id: bh.backendId,
      address: bh.name ?? '',
      latitude: bh.latitude ?? 0.0,
      longitude: bh.longitude ?? 0.0,
      activeIncidentsCount: 0,
      hasActiveIncidents: 0,
      siteNumber: bh.siteNumber,
      siteManager: bh.siteManager,
      totalBoilersCount: bh.totalBoilersCount,
    );
  }


  BoilerHouseResponse _mapBoilerHouseToResponse(BoilerHouseDb bh) {
    Map<String, dynamic>? parsedAdditional;
    final rawJson = bh.additionalDataJson;
    if (rawJson != null && rawJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is Map) {
          parsedAdditional = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    return BoilerHouseResponse(
      id: bh.backendId,
      address: bh.name ?? '',
      latitude: bh.latitude ?? 0.0,
      longitude: bh.longitude ?? 0.0,
      siteNumber: bh.siteNumber,
      siteManager: bh.siteManager,
      siteManagerId: bh.siteManagerId,
      boilerHouseUUID: bh.boilerHouseUUID,
      additionalData: parsedAdditional,
      createdAt: bh.updatedAt?.toIso8601String() ?? DateTime.now().toIso8601String(),
      updatedAt: bh.updatedAt?.toUtc().toIso8601String().replaceFirst('.000Z', 'Z'),
      totalBoilersCount: bh.totalBoilersCount,
    );
  }


  SavedLocationResponse _mapLocationToResponse(SavedLocationDb loc, {List<HousePhotoDb>? photos}) {
    final baseUrlPrefix = AppConstants.baseUrl.split('/api/v1')[0];
    final balance = houseBalance(
      isRsoOnly: _isRsoOnly,
      boilerHouseId: loc.boilerHouseId,
      isOffBalance: loc.isOffBalance,
      manual: loc.offBalanceManual,
      reason: loc.offBalanceReason,
      since: loc.offBalanceSince,
    );
    return SavedLocationResponse(
      id: loc.backendId ?? 0,
      name: loc.name ?? '',
      latitude: loc.latitude ?? 0.0,
      longitude: loc.longitude ?? 0.0,
      managementCompanyId: loc.managementCompany,
      managementCompanyName: loc.managementCompanyName,
      boilerHouseId: loc.boilerHouseId,
      floors: loc.floors,
      residentsCount: loc.residentsCount,
      rooms: loc.rooms,
      totalArea: loc.totalArea,
      yearBuilt: loc.yearBuilt,
      fiasHouseGuid: loc.fiasHouseGuid,
      fiasAOGuid: loc.fiasAOGuid,
      locationUUID: loc.locationUUID,
      accountsCount: loc.accounts,
      providesHeating: loc.providesHeating,
      providesHotWater: loc.providesHotWater,
      heatLoadHeatingGcalH: loc.heatLoadHeatingGcalH,
      heatLoadDhwGcalH: loc.heatLoadDhwGcalH,
      createdAt: loc.updatedAt?.toIso8601String() ?? DateTime.now().toIso8601String(),
      updatedAt: loc.updatedAt?.toUtc().toIso8601String().replaceFirst('.000Z', 'Z'),
      // Характеристики и поля ГИС — без них карточка дома открывалась
      // пустой, хотя на сервере значения были сохранены.
      cadastralNumber: loc.cadastralNumber,
      commissioningDate: loc.commissioningDate?.toIso8601String(),
      stoveType: loc.stoveType,
      housingType: loc.housingType,
      entrancesCount: loc.entrancesCount,
      nonlivingCount: loc.nonlivingCount,
      nonlivingArea: loc.nonlivingArea,
      gisOktmo: loc.gisOktmo,
      gisState: loc.gisState,
      gisLifecycleStage: loc.gisLifecycleStage,
      undergroundFloors: loc.undergroundFloors,
      gisTimezone: loc.gisTimezone,
      gisCulturalHeritage: loc.gisCulturalHeritage,
      gisFederalProperty: loc.gisFederalProperty,
      gisMunicipalProperty: loc.gisMunicipalProperty,
      gisHostelType: loc.gisHostelType,
      gisStatus: loc.gisStatus,
      isOffBalance: balance.off,
      offBalanceReason: balance.reason,
      offBalanceManual: loc.offBalanceManual,
      offBalanceSince: balance.since,
      gisHouseKind: loc.gisHouseKind,
      gisUniqueNumber: loc.gisUniqueNumber,
      additionalData: () {
        final rawJson = loc.additionalDataJson;
        if (rawJson == null || rawJson.isEmpty) return null;
        try {
          final decoded = jsonDecode(rawJson);
          if (decoded is Map) return Map<String, dynamic>.from(decoded);
        } catch (_) {}
        return null;
      }(),
      photos: photos?.map((p) {
        final url = p.url ?? '';
        final fullUrl = url.startsWith('http') ? url : '$baseUrlPrefix$url';
        return PhotoInfo(
          id: p.backendId,
          url: fullUrl,
          thumbnailUrl: p.thumbnailUrl != null ? (p.thumbnailUrl!.startsWith('http') ? p.thumbnailUrl : '$baseUrlPrefix${p.thumbnailUrl}') : null,
          createdAt: p.createdAt.toIso8601String(),
        );
      }).toList(),
    );
  }

  /// Обновляет клиентское поле autoResolveOnFinish в локальной БД.
  /// Аналогично iOS: incident.setValue(autoResolve, forKey: "autoResolveOnFinish")
  Future<void> updateAutoResolveOnFinish(int incidentId, bool autoResolve) async {
    await (_db.update(_db.incidents)
          ..where((t) => t.backendId.equals(incidentId)))
        .write(IncidentsCompanion(
          autoResolveOnFinish: Value(autoResolve),
        ));
  }

  /// "Трогает" запись в БД чтобы Drift стрим re-emit.
  /// Используется ScheduleManager при переходе scheduled→active.
  Future<void> touchIncidentForRefresh(int incidentId) async {
    await (_db.update(_db.incidents)
          ..where((t) => t.backendId.equals(incidentId)))
        .write(IncidentsCompanion(
          lastLocalEditAt: Value(DateTime.now()),
        ));
  }

  // ----------------------------------------------------------------------
  // ГИС-граф тепловых сетей (Offline-First: NetworkNodes, PipeSegments)
  // ----------------------------------------------------------------------

  Stream<List<NetworkNodeModel>> watchActiveNetworkNodes() {
    return (_db.select(_db.networkNodes)
          ..where((t) => t.isDeleted.equals(false))
          ..orderBy([(t) => OrderingTerm.asc(t.localUuid)]))
        .watch()
        .map((rows) => rows.map(_mapNetworkNodeDb).toList());
  }

  Stream<List<PipeSegmentModel>> watchActivePipeSegments() {
    return (_db.select(_db.pipeSegments)
          ..where((t) => t.isDeleted.equals(false))
          ..orderBy([(t) => OrderingTerm.asc(t.localUuid)]))
        .watch()
        .map((rows) => rows.map(_mapPipeSegmentDb).toList());
  }

  Future<List<NetworkNodeModel>> getActiveNetworkNodes() async {
    final rows = await (_db.select(_db.networkNodes)
          ..where((t) => t.isDeleted.equals(false)))
        .get();
    return rows.map(_mapNetworkNodeDb).toList();
  }

  Future<List<PipeSegmentModel>> getActivePipeSegments() async {
    final rows = await (_db.select(_db.pipeSegments)
          ..where((t) => t.isDeleted.equals(false)))
        .get();
    return rows.map(_mapPipeSegmentDb).toList();
  }

  Future<
      ({
        List<NetworkNodeModel> pendingNodes,
        List<PipeSegmentModel> pendingSegments,
        List<String> deletedNodeUuids,
        List<String> deletedSegmentUuids,
      })> getPendingHeatingNetworkChanges() async {
    final nodeRows = await (_db.select(_db.networkNodes)
          ..where((t) => t.syncStatus.equals('pending')))
        .get();
    final segRows = await (_db.select(_db.pipeSegments)
          ..where((t) => t.syncStatus.equals('pending')))
        .get();

    final pendingNodes = <NetworkNodeModel>[];
    final deletedNodeUuids = <String>[];
    for (final r in nodeRows) {
      if (r.isDeleted) {
        deletedNodeUuids.add(r.localUuid);
      } else {
        pendingNodes.add(_mapNetworkNodeDb(r));
      }
    }

    final pendingSegments = <PipeSegmentModel>[];
    final deletedSegmentUuids = <String>[];
    for (final r in segRows) {
      if (r.isDeleted) {
        deletedSegmentUuids.add(r.localUuid);
      } else {
        pendingSegments.add(_mapPipeSegmentDb(r));
      }
    }

    return (
      pendingNodes: pendingNodes,
      pendingSegments: pendingSegments,
      deletedNodeUuids: deletedNodeUuids,
      deletedSegmentUuids: deletedSegmentUuids,
    );
  }

  /// Полное или дельта-слияние графа с сервера без затирания локальных `pending`-правок.
  Future<void> upsertServerNetworkGraph(
    List<NetworkNodeModel> nodes,
    List<PipeSegmentModel> segments, {
    bool reconcileMissing = false,
  }) async {
    await _db.transaction(() async {
      final links = await _pendingBuildingLinks();
      final pendingNodeRows = await (_db.select(_db.networkNodes)
            ..where((t) => t.syncStatus.equals('pending')))
          .get();
      final pendingNodeUuids = pendingNodeRows.map((e) => e.localUuid).toSet();

      final pendingSegRows = await (_db.select(_db.pipeSegments)
            ..where((t) => t.syncStatus.equals('pending')))
          .get();
      final pendingSegUuids = pendingSegRows.map((e) => e.localUuid).toSet();

      pendingNodeUuids.addAll(links.nodes);
      pendingSegUuids.addAll(links.segments);
      final nodeUuidById = <int, String>{};
      for (final n in nodes) {
        if (n.backendId != null) nodeUuidById[n.backendId!] = n.localUuid;
      }

      await _db.batch((batch) {
        for (final node in nodes) {
          if (pendingNodeUuids.contains(node.localUuid)) continue;
          batch.insert(
            _db.networkNodes,
            _networkNodeCompanion(node.copyWith(syncStatus: 'synced')),
            mode: InsertMode.insertOrReplace,
          );
        }
        for (final seg in segments) {
          if (pendingSegUuids.contains(seg.localUuid)) continue;
          final resolvedStartUuid = seg.startNodeLocalUuid.isNotEmpty
              ? seg.startNodeLocalUuid
              : (seg.startNodeId != null ? (nodeUuidById[seg.startNodeId!] ?? '') : '');
          final resolvedEndUuid = seg.endNodeLocalUuid.isNotEmpty
              ? seg.endNodeLocalUuid
              : (seg.endNodeId != null ? (nodeUuidById[seg.endNodeId!] ?? '') : '');
          batch.insert(
            _db.pipeSegments,
            _pipeSegmentCompanion(
              seg.copyWith(
                startNodeLocalUuid: resolvedStartUuid,
                endNodeLocalUuid: resolvedEndUuid,
                syncStatus: 'synced',
              ),
            ),
            mode: InsertMode.insertOrReplace,
          );
        }
      });

      if (reconcileMissing) {
        final serverNodeUuids = nodes.map((e) => e.localUuid).toSet();
        final serverSegUuids = segments.map((e) => e.localUuid).toSet();

        final existingSyncedSegs = await (_db.select(_db.pipeSegments)
              ..where((t) => t.syncStatus.equals('synced')))
            .get();
        for (final row in existingSyncedSegs) {
          if (!serverSegUuids.contains(row.localUuid) && !links.segments.contains(row.localUuid)) {
            await (_db.delete(_db.pipeSegments)
                  ..where((t) => t.localUuid.equals(row.localUuid)))
                .go();
          }
        }

        final existingSyncedNodes = await (_db.select(_db.networkNodes)
              ..where((t) => t.syncStatus.equals('synced')))
            .get();
        for (final row in existingSyncedNodes) {
          if (!serverNodeUuids.contains(row.localUuid) && !links.nodes.contains(row.localUuid)) {
            await (_db.delete(_db.networkNodes)
                  ..where((t) => t.localUuid.equals(row.localUuid)))
                .go();
          }
        }
      }
    });
  }

  Future<void> upsertSingleServerNetworkNode(NetworkNodeModel node) async {
    final existing = await (_db.select(_db.networkNodes)
          ..where((t) => t.localUuid.equals(node.localUuid)))
        .getSingleOrNull();
    if ((await _pendingBuildingLinks()).nodes.contains(node.localUuid)) return;
    if (existing != null && existing.syncStatus == 'pending') return;
    await _db.into(_db.networkNodes).insert(
          _networkNodeCompanion(node.copyWith(syncStatus: 'synced')),
          mode: InsertMode.insertOrReplace,
        );
  }

  Future<void> deleteServerNetworkNodeById(int backendId) async {
    await (_db.delete(_db.networkNodes)
          ..where((t) => t.backendId.equals(backendId) & t.syncStatus.equals('synced')))
        .go();
  }

  Future<void> upsertSingleServerPipeSegment(PipeSegmentModel seg) async {
    final existing = await (_db.select(_db.pipeSegments)
          ..where((t) => t.localUuid.equals(seg.localUuid)))
        .getSingleOrNull();
    if ((await _pendingBuildingLinks()).segments.contains(seg.localUuid)) return;
    if (existing != null && existing.syncStatus == 'pending') return;

    var startUuid = seg.startNodeLocalUuid;
    var endUuid = seg.endNodeLocalUuid;
    if (startUuid.isEmpty && seg.startNodeId != null) {
      final n = await (_db.select(_db.networkNodes)
            ..where((t) => t.backendId.equals(seg.startNodeId!)))
          .getSingleOrNull();
      startUuid = n?.localUuid ?? '';
    }
    if (endUuid.isEmpty && seg.endNodeId != null) {
      final n = await (_db.select(_db.networkNodes)
            ..where((t) => t.backendId.equals(seg.endNodeId!)))
          .getSingleOrNull();
      endUuid = n?.localUuid ?? '';
    }
    await _db.into(_db.pipeSegments).insert(
          _pipeSegmentCompanion(
            seg.copyWith(
              startNodeLocalUuid: startUuid,
              endNodeLocalUuid: endUuid,
              syncStatus: 'synced',
            ),
          ),
          mode: InsertMode.insertOrReplace,
        );
  }

  Future<void> deleteServerPipeSegmentById(int backendId) async {
    await (_db.delete(_db.pipeSegments)
          ..where((t) => t.backendId.equals(backendId) & t.syncStatus.equals('synced')))
        .go();
  }

  Future<PipeSegmentModel?> activeSegment(String uuid) async {
    final row = await (_db.select(_db.pipeSegments)
          ..where((t) => t.localUuid.equals(uuid) & t.isDeleted.equals(false)))
        .getSingleOrNull();
    return row == null ? null : _mapPipeSegmentDb(row);
  }

  Future<List<PendingChangeDb>> _networkTasks() =>
      (_db.select(_db.pendingChanges)
        ..where((t) => t.entityType.equals('heating_network_batch') &
            t.syncStatus.isNotIn(const ['synced', 'resolved']))
        ..orderBy([(t) => OrderingTerm.asc(t.id)])).get();

  static Map<String, String> networkVersions(Map<String, dynamic> payload, String field) =>
      Map<String, String>.from(payload[field] as Map? ?? const {});

  Future<({Map<String, String> nodes, Map<String, String> segments})>
      networkBatchVersions(String? key) async {
    final tasks = await _networkTasks();
    final nodes = <String, String>{};
    final segments = <String, String>{};
    for (final task in tasks) {
      final payload = decodePayload(task);
      if (key != null && payload[idempotencyField] != key) continue;
      nodes.addAll(networkVersions(payload, 'node_versions'));
      segments.addAll(networkVersions(payload, 'segment_versions'));
    }
    return (nodes: nodes, segments: segments);
  }

  /// Optimistic UI: мгновенно применяет локальные изменения в Drift (`syncStatus = 'pending'`)
  /// и ставит в `PendingChanges` пакетную задачу `heating_network_batch`.
  /// При сдвиге существующего узла (изменение lat/lon) автоматически подтягивает
  /// крайние координаты и длину всех примыкающих активных сегментов в той же транзакции.
  Future<String> saveLocalNetworkMutation({
    List<NetworkNodeModel> upsertNodes = const [],
    List<PipeSegmentModel> upsertSegments = const [],
    List<String> deleteNodeUuids = const [],
    List<String> deleteSegmentUuids = const [],
    PipeSegmentModel? expectedSegment,
    NetworkNodeModel? expectedNode,
  }) async {
    return _db.transaction(() async {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      bool sameVersion(String? current, String? expected) {
        if (current == expected) return true;
        final a = DateTime.tryParse(current ?? '');
        final b = DateTime.tryParse(expected ?? '');
        return a != null && b != null && a.isAtSameMomentAs(b);
      }
      if (expectedSegment != null) {
        final live = await activeSegment(expectedSegment.localUuid);
        final version = expectedSegment.updatedAt ?? expectedSegment.createdAt;
        if (live == null || live.backendId != expectedSegment.backendId ||
            !sameVersion(live.updatedAt ?? live.createdAt, version)) {
          throw StateError('Участок изменён или удалён. Откройте его заново.');
        }
      }
      if (expectedNode != null) {
        final live = await (_db.select(_db.networkNodes)..where((t) =>
            t.localUuid.equals(expectedNode.localUuid) & t.isDeleted.equals(false))).getSingleOrNull();
        if (live == null || live.backendId != expectedNode.backendId ||
            !sameVersion(live.updatedAt ?? live.createdAt, expectedNode.updatedAt ?? expectedNode.createdAt)) {
          throw StateError('Узел изменён или удалён. Откройте его заново.');
        }
      }
      final tasks = await _networkTasks();
      final sending = tasks.any((t) => t.syncStatus == 'syncing');
      final nodeVersions = <String, String>{};
      final segmentVersions = <String, String>{};
      for (final task in tasks) {
        final saved = decodePayload(task);
        nodeVersions.addAll(networkVersions(saved, 'node_versions'));
        segmentVersions.addAll(networkVersions(saved, 'segment_versions'));
      }
      final nodeIds = {...deleteNodeUuids, for (final n in upsertNodes) n.localUuid};
      final segmentIds = {...deleteSegmentUuids, for (final s in upsertSegments) s.localUuid};
      if (nodeIds.isNotEmpty) {
        final nodes = await (_db.select(_db.networkNodes)..where((t) =>
            t.localUuid.isIn(nodeIds) & t.syncStatus.equals('synced'))).get();
        for (final n in nodes) {
          final version = n.updatedAt ?? n.createdAt;
          if (n.backendId != null && version != null) nodeVersions[n.localUuid] = version;
        }
      }
      if (segmentIds.isNotEmpty) {
        final segments = await (_db.select(_db.pipeSegments)..where((t) =>
            t.localUuid.isIn(segmentIds) & t.syncStatus.equals('synced'))).get();
        for (final s in segments) {
          final version = s.updatedAt ?? s.createdAt;
          if (s.backendId != null && version != null) segmentVersions[s.localUuid] = version;
        }
      }
      // Фиксируем узлы, у которых изменились координаты, чтобы синхронизировать концы труб
      final movedNodes = <NetworkNodeModel>[];
      for (final node in upsertNodes) {
        final existing = await (_db.select(_db.networkNodes)
              ..where((t) => t.localUuid.equals(node.localUuid)))
            .getSingleOrNull();
        if (existing != null &&
            ((existing.latitude - node.latitude).abs() > 1e-8 ||
                (existing.longitude - node.longitude).abs() > 1e-8)) {
          movedNodes.add(node);
        }
      }

      await _db.batch((batch) {
        for (final node in upsertNodes) {
          batch.insert(
            _db.networkNodes,
            _networkNodeCompanion(
              node.copyWith(
                syncStatus: 'pending',
                updatedAt: nowIso,
                isDeleted: false,
              ),
            ),
            mode: InsertMode.insertOrReplace,
          );
        }
        for (final seg in upsertSegments) {
          batch.insert(
            _db.pipeSegments,
            _pipeSegmentCompanion(
              seg.copyWith(
                syncStatus: 'pending',
                updatedAt: nowIso,
                isDeleted: false,
              ),
            ),
            mode: InsertMode.insertOrReplace,
          );
        }
      });

      // Подтягиваем крайние точки и длину всех смежных сегментов сдвинутых узлов
      if (movedNodes.isNotEmpty) {
        final delSet = deleteSegmentUuids.toSet();
        for (final moved in movedNodes) {
          await _movePipeEnds(moved.localUuid, moved.latLng,
              deleted: delSet, pendingAt: nowIso, versions: segmentVersions);
        }
      }

      for (final segUuid in deleteSegmentUuids) {
        final existing = await (_db.select(_db.pipeSegments)
              ..where((t) => t.localUuid.equals(segUuid)))
            .getSingleOrNull();
        if (existing == null) continue;
        if (existing.backendId == null && !sending) {
          // Ещё не отправлен на сервер — удаляем локально без следа
          await (_db.delete(_db.pipeSegments)..where((t) => t.localUuid.equals(segUuid))).go();
        } else {
          await (_db.update(_db.pipeSegments)..where((t) => t.localUuid.equals(segUuid))).write(
            PipeSegmentsCompanion(
              isDeleted: const Value(true),
              syncStatus: const Value('pending'),
              updatedAt: Value(nowIso),
            ),
          );
        }
      }

      for (final nodeUuid in deleteNodeUuids) {
        final existing = await (_db.select(_db.networkNodes)
              ..where((t) => t.localUuid.equals(nodeUuid)))
            .getSingleOrNull();
        if (existing == null) continue;
        if (existing.backendId == null && !sending) {
          await (_db.delete(_db.networkNodes)..where((t) => t.localUuid.equals(nodeUuid))).go();
        } else {
          await (_db.update(_db.networkNodes)..where((t) => t.localUuid.equals(nodeUuid))).write(
            NetworkNodesCompanion(
              isDeleted: const Value(true),
              syncStatus: const Value('pending'),
              updatedAt: Value(nowIso),
            ),
          );
        }
      }

      // Коалесинг очереди: достаточно одной актуальной pending-задачи heating_network_batch
      final existingTask = tasks.where((t) => t.syncStatus == 'pending').firstOrNull;
      final payload = {
        'batch_marker': nowIso,
        'node_versions': nodeVersions,
        'segment_versions': segmentVersions,
        idempotencyField: const Uuid().v4(),
      };
      if (existingTask == null) {
        await enqueueChange(
          entityType: 'heating_network_batch',
          entityId: 0,
          actionType: 'create',
          payload: payload,
          priority: 2,
        );
      } else {
        await (_db.update(_db.pendingChanges)..where((t) => t.id.equals(existingTask.id)))
            .write(PendingChangesCompanion(payload: Value(encodePayload(payload))));
      }
      return nowIso;
    });
  }

  /// Локальный офлайн-разрез участка («Ножницы»): создаёт 1–2 узла-стыка и 2–3 новых сегмента,
  /// копируя свойства исходного участка, и ставит всё одним пакетом в `PendingChanges`.
  Future<({List<NetworkNodeModel> createdNodes, List<PipeSegmentModel> createdSegments})>
      splitSegmentOffline({
    required PipeSegmentModel segment,
    required List<LatLng> cutPoints,
    List<NetworkNodeType>? cutNodeTypes,
    List<String?>? cutNodeNames,
  }) async {
    final splitRes = splitPolylineAtPoints(segment.coordinates, cutPoints);
    final uuidGen = const Uuid();
    final nowIso = DateTime.now().toUtc().toIso8601String();

    final createdNodes = <NetworkNodeModel>[];
    for (int i = 0; i < splitRes.sortedCuts.length; i++) {
      final cut = splitRes.sortedCuts[i];
      final nodeType =
          (cutNodeTypes != null && i < cutNodeTypes.length) ? cutNodeTypes[i] : NetworkNodeType.junction;
      final customName = (cutNodeNames != null && i < cutNodeNames.length) ? cutNodeNames[i] : null;
      createdNodes.add(
        NetworkNodeModel(
          localUuid: uuidGen.v4(),
          nodeType: nodeType,
          name: (customName != null && customName.trim().isNotEmpty)
              ? customName.trim()
              : '${nodeType.shortTitle}-${i + 1}',
          boilerHouseId: segment.boilerHouseId,
          latitude: cut.point.latitude,
          longitude: cut.point.longitude,
          syncStatus: 'pending',
          createdAt: nowIso,
          updatedAt: nowIso,
        ),
      );
    }

    final nodeUuids = <String>[
      segment.startNodeLocalUuid,
      ...createdNodes.map((n) => n.localUuid),
      segment.endNodeLocalUuid,
    ];
    final nodeIds = <int?>[
      segment.startNodeId,
      ...List<int?>.filled(createdNodes.length, null),
      segment.endNodeId,
    ];

    final pieceLengths = splitRes.pieces.map(calculatePolylineLengthM).toList();
    final totalLen = pieceLengths.fold<double>(0.0, (a, b) => a + b);

    final createdSegments = <PipeSegmentModel>[];
    for (int i = 0; i < splitRes.pieces.length; i++) {
      final pieceLen = pieceLengths[i];
      final manualPart = (segment.manualLengthM != null && totalLen > 0)
          ? double.parse((segment.manualLengthM! * (pieceLen / totalLen)).toStringAsFixed(2))
          : null;
      createdSegments.add(
        segment.copyWith(
          backendId: null,
          clearBackendId: true,
          localUuid: uuidGen.v4(),
          startNodeId: nodeIds[i],
          clearStartNodeId: nodeIds[i] == null,
          endNodeId: nodeIds[i + 1],
          clearEndNodeId: nodeIds[i + 1] == null,
          parentSegmentId: segment.backendId,
          parentSegmentLocalUuid: segment.localUuid,
          startNodeLocalUuid: nodeUuids[i],
          endNodeLocalUuid: nodeUuids[i + 1],
          name: segment.name != null ? '${segment.name} (${i + 1}/${splitRes.pieces.length})' : null,
          coordinates: splitRes.pieces[i],
          calculatedLengthM: pieceLen,
          manualLengthM: manualPart,
          clearManualLength: manualPart == null,
          syncStatus: 'pending',
          createdAt: nowIso,
          updatedAt: nowIso,
          isDeleted: false,
        ),
      );
    }

    // Перепривязываем задвижки в startNode и endNode на первый / последний дочерний сегмент
    final reboundEndpointNodes = <NetworkNodeModel>[];
    if (createdSegments.isNotEmpty) {
      Future<void> rebindEndpoint(String nodeUuid, PipeSegmentModel newChild) async {
        if (nodeUuid.isEmpty) return;
        final row = await (_db.select(_db.networkNodes)
              ..where((t) => t.localUuid.equals(nodeUuid)))
            .getSingleOrNull();
        if (row == null) return;
        final node = _mapNetworkNodeDb(row);
        var changed = false;
        final updatedValves = <ValveItem>[];
        for (final v in node.valves) {
          final matches = (v.pipeSegmentLocalUuid != null &&
                  v.pipeSegmentLocalUuid == segment.localUuid) ||
              (segment.backendId != null && v.pipeSegmentId == segment.backendId);
          if (matches) {
            changed = true;
            updatedValves.add(
              v.copyWith(
                pipeSegmentId: newChild.backendId,
                pipeSegmentLocalUuid: newChild.localUuid,
              ),
            );
          } else {
            updatedValves.add(v);
          }
        }
        if (changed) {
          reboundEndpointNodes.add(
            node.copyWith(
              valves: updatedValves,
              syncStatus: 'pending',
              updatedAt: nowIso,
            ),
          );
        }
      }

      await rebindEndpoint(segment.startNodeLocalUuid, createdSegments.first);
      if (segment.endNodeLocalUuid != segment.startNodeLocalUuid) {
        await rebindEndpoint(segment.endNodeLocalUuid, createdSegments.last);
      }
    }

    await saveLocalNetworkMutation(
      upsertNodes: [...createdNodes, ...reboundEndpointNodes],
      upsertSegments: createdSegments,
      deleteSegmentUuids: [segment.localUuid],
      expectedSegment: segment.backendId == null ? null : segment,
    );

    // Сохраняем локальные фото шурфов, опрессовки и отложенные инциденты,
    // перепривязав их к дочерним сегментам (по координатам дефекта или к самому длинному куску).
    if (createdSegments.isNotEmpty) {
      final longest = createdSegments.reduce(
        (a, b) => a.calculatedLengthM >= b.calculatedLengthM ? a : b,
      );
      await (_db.update(_db.heatingNetworkPhotosLocal)
            ..where((t) =>
                t.targetType.equals('pipe_segment') &
                t.targetLocalUuid.equals(segment.localUuid)))
          .write(
        HeatingNetworkPhotosLocalCompanion(
          targetLocalUuid: Value(longest.localUuid),
          targetBackendId: Value(longest.backendId),
        ),
      );
      await (_db.update(_db.pipeInspectionsLocal)
            ..where((t) =>
                t.pipeSegmentLocalUuid.equals(segment.localUuid) |
                (segment.backendId != null
                    ? t.pipeSegmentId.equals(segment.backendId!)
                    : const Constant(false))))
          .write(
        PipeInspectionsLocalCompanion(
          pipeSegmentLocalUuid: Value(longest.localUuid),
          pipeSegmentId: Value(longest.backendId),
        ),
      );
      // Перепривязываем отложенные офлайн-инциденты в PendingChanges, ссылавшиеся на разрезанный сегмент
      final pendingIncs = await (_db.select(_db.pendingChanges)
            ..where((t) =>
                t.entityType.equals('incident') & t.syncStatus.equals('pending')))
          .get();
      for (final pc in pendingIncs) {
        final p = decodePayload(pc);
        final matchesUuid = p['pipe_segment_local_uuid']?.toString() == segment.localUuid;
        final matchesId = segment.backendId != null && p['pipe_segment_id'] == segment.backendId;
        if (!matchesUuid && !matchesId) continue;
        var target = longest;
        final dLat = (p['defect_latitude'] as num?)?.toDouble();
        final dLon = (p['defect_longitude'] as num?)?.toDouble();
        if (dLat != null && dLon != null) {
          final pt = LatLng(dLat, dLon);
          var bestDist = double.infinity;
          for (final child in createdSegments) {
            if (child.coordinates.length >= 2) {
              final proj = projectPointOntoPolyline(pt, child.coordinates);
              if (proj.offsetM < bestDist) {
                bestDist = proj.offsetM;
                target = child;
              }
            }
          }
        }
        p['pipe_segment_local_uuid'] = target.localUuid;
        p['pipe_segment_id'] = target.backendId;
        await (_db.update(_db.pendingChanges)..where((t) => t.id.equals(pc.id))).write(
          PendingChangesCompanion(payload: Value(encodePayload(p))),
        );
      }
    }

    return (createdNodes: createdNodes, createdSegments: createdSegments);
  }

  /// Применяет серверный ответ `POST /heating-network/segments/{id}/split` в Drift
  /// и перепривязывает локально закэшированные инциденты и фото к новым дочерним сегментам.
  Future<void> applyServerSplitResult({
    required int deletedSegmentId,
    required List<NetworkNodeModel> createdNodes,
    required List<PipeSegmentModel> createdSegments,
    List<NetworkNodeModel> updatedEndpointNodes = const [],
  }) async {
    await _db.transaction(() async {
      final deletedRow = await (_db.select(_db.pipeSegments)
            ..where((t) => t.backendId.equals(deletedSegmentId)))
          .getSingleOrNull();
      await (_db.delete(_db.pipeSegments)
            ..where((t) => t.backendId.equals(deletedSegmentId)))
          .go();
      await _db.batch((batch) {
        for (final node in [...createdNodes, ...updatedEndpointNodes]) {
          batch.insert(
            _db.networkNodes,
            _networkNodeCompanion(node.copyWith(syncStatus: 'synced')),
            mode: InsertMode.insertOrReplace,
          );
        }
        for (final seg in createdSegments) {
          batch.insert(
            _db.pipeSegments,
            _pipeSegmentCompanion(seg.copyWith(syncStatus: 'synced')),
            mode: InsertMode.insertOrReplace,
          );
        }
      });

      if (createdSegments.isNotEmpty) {
        final longest = createdSegments.reduce(
          (a, b) => a.calculatedLengthM >= b.calculatedLengthM ? a : b,
        );
        // Перепривязываем локальные инциденты (ближайший дочерний по defectLat/Lon, иначе самый длинный)
        final affectedIncs = await (_db.select(_db.incidents)
              ..where((t) => t.pipeSegmentId.equals(deletedSegmentId)))
            .get();
        for (final inc in affectedIncs) {
          var target = longest;
          if (inc.defectLatitude != null && inc.defectLongitude != null) {
            final pt = LatLng(inc.defectLatitude!, inc.defectLongitude!);
            var bestDist = double.infinity;
            for (final child in createdSegments) {
              if (child.coordinates.length >= 2) {
                final proj = projectPointOntoPolyline(pt, child.coordinates);
                if (proj.offsetM < bestDist) {
                  bestDist = proj.offsetM;
                  target = child;
                }
              }
            }
          }
          if (target.backendId != null) {
            await (_db.update(_db.incidents)
                  ..where((t) => t.backendId.equals(inc.backendId)))
                .write(
              IncidentsCompanion(pipeSegmentId: Value(target.backendId)),
            );
          }
        }

        if (deletedRow != null) {
          await (_db.update(_db.heatingNetworkPhotosLocal)
                ..where((t) =>
                    t.targetType.equals('pipe_segment') &
                    t.targetLocalUuid.equals(deletedRow.localUuid)))
              .write(
            HeatingNetworkPhotosLocalCompanion(
              targetLocalUuid: Value(longest.localUuid),
              targetBackendId: Value(longest.backendId),
            ),
          );
        }
      }
    });
  }

  /// Сливает ответ `POST /heating-network/batch-sync` (`local_uuid -> backend_id`),
  /// переводит синхронизированные сущности в `'synced'` и удаляет мягко удалённые.
  Future<void> reconcileBatchSyncResult(
    NetworkBatchSyncResult result, {
    Map<String, String?> sentNodes = const {},
    Map<String, String?> sentSegments = const {},
    List<String> deletedNodeUuids = const [],
    List<String> deletedSegmentUuids = const [],
  }) async {
    await _db.transaction(() async {
      // An edit may be made while the server processes the previous batch.
      // Preserve its geometry, attach the assigned id and rebase the next job.
      final laterNodes = <String>{};
      final laterSegments = <String>{};
      if (sentNodes.isNotEmpty || sentSegments.isNotEmpty) {
        final pending = await getPendingHeatingNetworkChanges();
        laterNodes.addAll(pending.pendingNodes.where((n) =>
            !sentNodes.containsKey(n.localUuid) || n.updatedAt != sentNodes[n.localUuid]).map((n) => n.localUuid));
        laterNodes.addAll(pending.deletedNodeUuids);
        laterSegments.addAll(pending.pendingSegments.where((s) =>
            !sentSegments.containsKey(s.localUuid) || s.updatedAt != sentSegments[s.localUuid]).map((s) => s.localUuid));
        laterSegments.addAll(pending.deletedSegmentUuids);
        for (final task in await _networkTasks()) {
          if (task.syncStatus != 'pending') continue;
          final payload = decodePayload(task);
          final nodes = networkVersions(payload, 'node_versions');
          final segments = networkVersions(payload, 'segment_versions');
          for (final n in result.nodes) {
            if (n.updatedAt != null && laterNodes.contains(n.localUuid)) nodes[n.localUuid] = n.updatedAt!;
          }
          for (final s in result.segments) {
            if (s.updatedAt != null && laterSegments.contains(s.localUuid)) segments[s.localUuid] = s.updatedAt!;
          }
          payload['node_versions'] = nodes;
          payload['segment_versions'] = segments;
          await (_db.update(_db.pendingChanges)..where((t) => t.id.equals(task.id)))
              .write(PendingChangesCompanion(payload: Value(encodePayload(payload))));
        }
      }
      await _db.batch((batch) {
        for (final node in result.nodes) {
          if (laterNodes.contains(node.localUuid)) {
            final id = node.backendId ?? result.nodeIdMap[node.localUuid];
            if (id != null) {
              batch.update(_db.networkNodes, NetworkNodesCompanion(backendId: Value(id)),
                  where: (t) => t.localUuid.equals(node.localUuid));
            }
            continue;
          }
          batch.insert(
            _db.networkNodes,
            _networkNodeCompanion(node.copyWith(syncStatus: 'synced')),
            mode: InsertMode.insertOrReplace,
          );
        }
        for (final seg in result.segments) {
          if (laterSegments.contains(seg.localUuid)) {
            final id = seg.backendId ?? result.segmentIdMap[seg.localUuid];
            if (id != null) {
              batch.update(_db.pipeSegments, PipeSegmentsCompanion(backendId: Value(id)),
                  where: (t) => t.localUuid.equals(seg.localUuid));
            }
            continue;
          }
          batch.insert(
            _db.pipeSegments,
            _pipeSegmentCompanion(seg.copyWith(syncStatus: 'synced')),
            mode: InsertMode.insertOrReplace,
          );
        }
      });

      // Проставляем реальные targetBackendId для отложенных фото шурфов/ТК
      for (final entry in result.nodeIdMap.entries) {
        await (_db.update(_db.heatingNetworkPhotosLocal)
              ..where((t) =>
                  t.targetType.equals('network_node') &
                  t.targetLocalUuid.equals(entry.key)))
            .write(HeatingNetworkPhotosLocalCompanion(targetBackendId: Value(entry.value)));
      }
      for (final entry in result.segmentIdMap.entries) {
        await (_db.update(_db.heatingNetworkPhotosLocal)
              ..where((t) =>
                  t.targetType.equals('pipe_segment') &
                  t.targetLocalUuid.equals(entry.key)))
            .write(HeatingNetworkPhotosLocalCompanion(targetBackendId: Value(entry.value)));
        await (_db.update(_db.pipeInspectionsLocal)
              ..where((t) => t.pipeSegmentLocalUuid.equals(entry.key)))
            .write(PipeInspectionsLocalCompanion(pipeSegmentId: Value(entry.value)));
      }

      // Проставляем реальные pipe_segment_id / network_node_id в отложенных инцидентах
      if (result.segmentIdMap.isNotEmpty || result.nodeIdMap.isNotEmpty) {
        final pendingIncs = await (_db.select(_db.pendingChanges)
              ..where((t) =>
                  t.entityType.equals('incident') & t.syncStatus.equals('pending')))
            .get();
        for (final row in pendingIncs) {
          final p = decodePayload(row);
          var changed = false;
          final segUuid = p['pipe_segment_local_uuid']?.toString();
          if (p['pipe_segment_id'] == null &&
              segUuid != null &&
              result.segmentIdMap.containsKey(segUuid)) {
            p['pipe_segment_id'] = result.segmentIdMap[segUuid];
            changed = true;
          }
          final nodeUuid = p['network_node_local_uuid']?.toString();
          if (p['network_node_id'] == null &&
              nodeUuid != null &&
              result.nodeIdMap.containsKey(nodeUuid)) {
            p['network_node_id'] = result.nodeIdMap[nodeUuid];
            changed = true;
          }
          if (changed) {
            await (_db.update(_db.pendingChanges)..where((t) => t.id.equals(row.id))).write(
              PendingChangesCompanion(payload: Value(encodePayload(p))),
            );
            if (row.entityId != null) {
              await (_db.update(_db.incidents)
                    ..where((t) => t.backendId.equals(row.entityId!)))
                  .write(
                IncidentsCompanion(
                  pipeSegmentId: p['pipe_segment_id'] is int
                      ? Value(p['pipe_segment_id'] as int)
                      : const Value.absent(),
                  networkNodeId: p['network_node_id'] is int
                      ? Value(p['network_node_id'] as int)
                      : const Value.absent(),
                ),
              );
            }
          }
        }
      }

      for (final segUuid in deletedSegmentUuids) {
        await (_db.delete(_db.pipeSegments)
              ..where((t) => t.localUuid.equals(segUuid) & t.isDeleted.equals(true)))
            .go();
      }
      for (final nodeUuid in deletedNodeUuids) {
        await (_db.delete(_db.networkNodes)
              ..where((t) => t.localUuid.equals(nodeUuid) & t.isDeleted.equals(true)))
            .go();
      }
    });
  }

  /// Постановка фото шурфа/ТК или Акта БП/ЭО в офлайн-очередь.
  Future<int> queueNetworkPhotoUpload({
    required String targetType,
    required String targetLocalUuid,
    int? targetBackendId,
    required Uint8List bytes,
    required String fileName,
    String? caption,
    NetworkDocumentType documentType = NetworkDocumentType.photo,
    String? contentType,
  }) async {
    return _db.into(_db.heatingNetworkPhotosLocal).insert(
          HeatingNetworkPhotosLocalCompanion.insert(
            targetType: targetType,
            targetLocalUuid: targetLocalUuid,
            targetBackendId: Value(targetBackendId),
            fileName: Value(fileName),
            caption: Value(caption),
            documentType: Value(documentType.wire),
            contentType: Value(contentType),
            localBytes: Value(bytes),
            syncStatus: const Value('pending'),
            createdAt: Value(DateTime.now().toUtc().toIso8601String()),
          ),
        );
  }

  // ---------------------------------------------------------------------------
  // Журнал опрессовок и шурфовок участков (Drift cache)
  // ---------------------------------------------------------------------------

  Future<List<PipeInspectionModel>> getPipeInspectionsLocal({
    int? pipeSegmentId,
    String? pipeSegmentLocalUuid,
  }) async {
    final rows = await (_db.select(_db.pipeInspectionsLocal)
          ..where((t) {
            Expression<bool> pred = t.isDeleted.equals(false);
            if (pipeSegmentId != null && pipeSegmentId > 0 &&
                pipeSegmentLocalUuid != null && pipeSegmentLocalUuid.isNotEmpty) {
              pred = pred &
                  (t.pipeSegmentId.equals(pipeSegmentId) |
                      t.pipeSegmentLocalUuid.equals(pipeSegmentLocalUuid));
            } else if (pipeSegmentId != null && pipeSegmentId > 0) {
              pred = pred & t.pipeSegmentId.equals(pipeSegmentId);
            } else if (pipeSegmentLocalUuid != null && pipeSegmentLocalUuid.isNotEmpty) {
              pred = pred & t.pipeSegmentLocalUuid.equals(pipeSegmentLocalUuid);
            }
            return pred;
          })
          ..orderBy([(t) => OrderingTerm.desc(t.inspectedAt)]))
        .get();
    return rows.map(_mapPipeInspectionDb).toList();
  }

  Future<Map<int, String>> cachedInspectionSegments() async {
    final rows = await (_db.select(_db.pipeInspectionsLocal)
          ..where((t) => t.pipeSegmentId.isBiggerThanValue(0))).get();
    return {for (final r in rows) r.pipeSegmentId!: r.pipeSegmentLocalUuid};
  }

  Future<void> upsertServerPipeInspections(
    int segmentId,
    List<PipeInspectionModel> items, {
    String segmentLocalUuid = '',
  }) async {
    await _db.transaction(() async {
      await (_db.delete(_db.pipeInspectionsLocal)
            ..where((t) =>
                t.pipeSegmentId.equals(segmentId) & t.syncStatus.equals('synced')))
          .go();
      final protected = (await getPendingPipeInspections()).map((item) => item.localUuid).toSet();
      await _db.batch((batch) {
        for (final item in items) {
          if (protected.contains(item.localUuid)) continue;
          batch.insert(
            _db.pipeInspectionsLocal,
            _pipeInspectionCompanion(
              PipeInspectionModel(
                backendId: item.backendId,
                localUuid: item.localUuid,
                pipeSegmentId: item.pipeSegmentId ?? segmentId,
                pipeSegmentLocalUuid: item.pipeSegmentLocalUuid.isNotEmpty
                    ? item.pipeSegmentLocalUuid
                    : segmentLocalUuid,
                inspectionType: item.inspectionType,
                inspectedAt: item.inspectedAt,
                testPressureMpa: item.testPressureMpa,
                result: item.result,
                residualWallMm: item.residualWallMm,
                residualWallPercent: item.residualWallPercent,
                corrosionState: item.corrosionState,
                insulationState: item.insulationState,
                notes: item.notes,
                createdBy: item.createdBy,
                createdAt: item.createdAt,
                updatedAt: item.updatedAt,
                syncStatus: 'synced',
                isDeleted: item.isDeleted,
              ),
            ),
            mode: InsertMode.insertOrReplace,
          );
        }
      });
    });
  }

  Future<void> upsertSinglePipeInspection(PipeInspectionModel item) async {
    final row = _pipeInspectionCompanion(item);
    await _db.into(_db.pipeInspectionsLocal).insert(
          row,
          onConflict: DoUpdate((_) => row, where: (old) => old.syncStatus.equals('synced')),
        );
  }

  /// Сохраняет опрессовку/шурфовку офлайн в Drift (`syncStatus='pending'`)
  /// и гарантирует наличие задачи `heating_network_batch` в `PendingChanges`.
  Future<void> savePipeInspectionOffline(PipeInspectionModel item) async {
    await _db.transaction(() async {
      await _db.into(_db.pipeInspectionsLocal).insert(
            _pipeInspectionCompanion(
              PipeInspectionModel(
                backendId: item.backendId,
                localUuid: item.localUuid,
                pipeSegmentId: item.pipeSegmentId,
                pipeSegmentLocalUuid: item.pipeSegmentLocalUuid,
                inspectionType: item.inspectionType,
                inspectedAt: item.inspectedAt,
                testPressureMpa: item.testPressureMpa,
                result: item.result,
                residualWallMm: item.residualWallMm,
                residualWallPercent: item.residualWallPercent,
                corrosionState: item.corrosionState,
                insulationState: item.insulationState,
                notes: item.notes,
                createdBy: item.createdBy,
                createdAt: item.createdAt ?? DateTime.now().toUtc().toIso8601String(),
                updatedAt: DateTime.now().toUtc().toIso8601String(),
                syncStatus: 'pending',
                isDeleted: false,
              ),
            ),
            mode: InsertMode.insertOrReplace,
          );
      final existingBatch = await (_db.select(_db.pendingChanges)
            ..where((t) =>
                t.entityType.equals('heating_network_batch') &
                t.syncStatus.equals('pending'))
            ..limit(1))
          .getSingleOrNull();
      if (existingBatch == null) {
        await enqueueChange(
          entityType: 'heating_network_batch',
          entityId: null,
          actionType: 'sync',
          payload: {'kind': 'heating_network_batch'},
        );
      }
    });
  }

  Future<List<PipeInspectionModel>> getPendingPipeInspections() async {
    final rows = await (_db.select(_db.pipeInspectionsLocal)
          ..where((t) =>
              t.syncStatus.equals('pending') & t.isDeleted.equals(false))
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
        .get();
    return rows.map(_mapPipeInspectionDb).toList();
  }

  Future<void> markPipeInspectionSynced(
    String localUuid,
    PipeInspectionModel serverItem,
  ) async {
    await (_db.update(_db.pipeInspectionsLocal)
          ..where((t) => t.localUuid.equals(localUuid)))
        .write(
      PipeInspectionsLocalCompanion(
        backendId: Value(serverItem.backendId),
        pipeSegmentId: Value(serverItem.pipeSegmentId),
        residualWallPercent: Value(serverItem.residualWallPercent),
        syncStatus: const Value('synced'),
        updatedAt: Value(serverItem.updatedAt ?? DateTime.now().toUtc().toIso8601String()),
      ),
    );
  }

  Future<void> deletePipeInspectionByBackendId(int backendId) async {
    await (_db.delete(_db.pipeInspectionsLocal)
          ..where((t) => t.backendId.equals(backendId) & t.syncStatus.equals('synced')))
        .go();
  }

  Future<void> deletePipeInspectionByLocalUuid(String localUuid) async {
    await (_db.delete(_db.pipeInspectionsLocal)
          ..where((t) => t.localUuid.equals(localUuid)))
        .go();
  }

  PipeInspectionsLocalCompanion _pipeInspectionCompanion(PipeInspectionModel item) {
    return PipeInspectionsLocalCompanion.insert(
      localUuid: item.localUuid,
      backendId: Value(item.backendId),
      pipeSegmentId: Value(item.pipeSegmentId),
      pipeSegmentLocalUuid: Value(item.pipeSegmentLocalUuid),
      inspectionType: item.inspectionType.wire,
      inspectedAt: item.inspectedAt,
      testPressureMpa: Value(item.testPressureMpa),
      result: Value(item.result.wire),
      residualWallMm: Value(item.residualWallMm),
      residualWallPercent: Value(item.residualWallPercent),
      corrosionState: Value(item.corrosionState?.wire),
      insulationState: Value(item.insulationState),
      notes: Value(item.notes),
      createdBy: Value(item.createdBy),
      syncStatus: Value(item.syncStatus),
      createdAt: Value(item.createdAt),
      updatedAt: Value(item.updatedAt),
      isDeleted: Value(item.isDeleted),
    );
  }

  PipeInspectionModel _mapPipeInspectionDb(PipeInspectionDb row) {
    return PipeInspectionModel(
      backendId: row.backendId,
      localUuid: row.localUuid,
      pipeSegmentId: row.pipeSegmentId,
      pipeSegmentLocalUuid: row.pipeSegmentLocalUuid,
      inspectionType: PipeInspectionType.fromWire(row.inspectionType),
      inspectedAt: row.inspectedAt,
      testPressureMpa: row.testPressureMpa,
      result: PipeInspectionResult.fromWire(row.result),
      residualWallMm: row.residualWallMm,
      residualWallPercent: row.residualWallPercent,
      corrosionState: CorrosionState.fromWire(row.corrosionState),
      insulationState: row.insulationState,
      notes: row.notes,
      createdBy: row.createdBy,
      syncStatus: row.syncStatus,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      isDeleted: row.isDeleted,
    );
  }

  Future<int?> getPipeSegmentBackendIdByUuid(String localUuid) async {
    final row = await (_db.select(_db.pipeSegments)
          ..where((t) => t.localUuid.equals(localUuid)))
        .getSingleOrNull();
    return row?.backendId;
  }

  Future<int?> getNetworkNodeBackendIdByUuid(String localUuid) async {
    final row = await (_db.select(_db.networkNodes)
          ..where((t) => t.localUuid.equals(localUuid)))
        .getSingleOrNull();
    return row?.backendId;
  }

  Future<bool> hasPendingHeatingNetworkBatch() async {
    final row = await (_db.select(_db.pendingChanges)
          ..where((t) =>
              t.entityType.equals('heating_network_batch') &
              t.syncStatus.equals('pending'))
          ..limit(1))
        .getSingleOrNull();
    return row != null;
  }

  Future<List<HeatingNetworkPhotoDb>> getPendingNetworkPhotos() {
    return (_db.select(_db.heatingNetworkPhotosLocal)
          ..where((t) => t.syncStatus.equals('pending')))
        .get();
  }

  Future<void> markNetworkPhotoSynced(int localPhotoId, HeatingNetworkPhotoModel serverPhoto) async {
    await (_db.update(_db.heatingNetworkPhotosLocal)
          ..where((t) => t.id.equals(localPhotoId)))
        .write(
      HeatingNetworkPhotosLocalCompanion(
        backendId: Value(serverPhoto.id),
        url: Value(serverPhoto.url),
        thumbnailUrl: Value(serverPhoto.thumbnailUrl),
        localBytes: const Value(null),
        syncStatus: const Value('synced'),
      ),
    );
  }

  NetworkNodesCompanion _networkNodeCompanion(NetworkNodeModel node) {
    return NetworkNodesCompanion.insert(
      localUuid: node.localUuid,
      backendId: Value(node.backendId),
      nodeType: node.nodeType.wire,
      name: Value(node.name),
      boilerHouseId: Value(node.boilerHouseId),
      locationId: Value(node.locationId),
      latitude: node.latitude,
      longitude: node.longitude,
      valvesJson: Value(jsonEncode(node.valves.map((v) => v.toJson()).toList())),
      equipmentJson: Value(jsonEncode(node.equipment.toJson())),
      abrisJson: Value(jsonEncode(node.abris.map((a) => a.toJson()).toList())),
      abrisNotes: Value(node.abrisNotes),
      balanceBoundaryPoint: Value(node.balanceBoundaryPoint),
      condition: Value(node.condition?.wire),
      notes: Value(node.notes),
      photosCount: Value(node.photosCount),
      balanceActsCount: Value(node.balanceActsCount),
      syncStatus: Value(node.syncStatus),
      createdAt: Value(node.createdAt),
      updatedAt: Value(node.updatedAt),
      isDeleted: Value(node.isDeleted),
    );
  }

  PipeSegmentsCompanion _pipeSegmentCompanion(PipeSegmentModel seg) {
    return PipeSegmentsCompanion.insert(
      localUuid: seg.localUuid,
      backendId: Value(seg.backendId),
      boilerHouseId: Value(seg.boilerHouseId),
      startNodeId: Value(seg.startNodeId),
      endNodeId: Value(seg.endNodeId),
      parentSegmentId: Value(seg.parentSegmentId),
      parentSegmentLocalUuid: Value(seg.parentSegmentLocalUuid),
      startNodeLocalUuid: seg.startNodeLocalUuid,
      endNodeLocalUuid: seg.endNodeLocalUuid,
      name: Value(seg.name),
      coordinatesJson: jsonEncode(
        seg.coordinates.map((p) => [p.latitude, p.longitude]).toList(),
      ),
      calculatedLengthM: Value(seg.calculatedLengthM),
      manualLengthM: Value(seg.manualLengthM),
      networkRole: Value(seg.networkRole.wire),
      contour: Value(seg.contour.wire),
      pipeCount: Value(seg.pipeCount),
      dnSupplyMm: Value(seg.dnSupplyMm),
      dnReturnMm: Value(seg.dnReturnMm),
      dhwDnSupplyMm: Value(seg.dhwDnSupplyMm),
      dhwDnReturnMm: Value(seg.dhwDnReturnMm),
      dhwMaterial: Value(seg.dhwMaterial?.wire),
      dhwInsulationType: Value(seg.dhwInsulationType?.wire),
      wallThicknessMm: Value(seg.wallThicknessMm),
      material: Value(seg.material?.wire),
      insulationType: Value(seg.insulationType?.wire),
      layingMethod: Value(seg.layingMethod.wire),
      hasOdk: Value(seg.hasOdk.wire),
      depthM: Value(seg.depthM),
      surfaceType: Value(seg.surfaceType?.wire),
      installYear: Value(seg.installYear),
      overhaulYear: Value(seg.overhaulYear),
      conditionStatus: Value(seg.conditionStatus?.wire),
      wearPercent: Value(seg.wearPercent),
      pressureClass: Value(seg.pressureClass?.wire),
      tempSchedule: Value(seg.tempSchedule?.wire),
      ownerBalance: Value(seg.ownerBalance?.wire),
      hasCasing: Value(seg.hasCasing),
      casingLengthM: Value(seg.casingLengthM),
      casingDiameterMm: Value(seg.casingDiameterMm),
      casingMaterial: Value(seg.casingMaterial?.wire),
      crossingsJson: Value(jsonEncode(seg.crossings.map((c) => c.toJson()).toList())),
      isDraft: Value(seg.isDraft),
      notes: Value(seg.notes),
      photosCount: Value(seg.photosCount),
      incidentsCount3y: Value(seg.incidentsCount3y),
      inspectionsCount: Value(seg.inspectionsCount),
      syncStatus: Value(seg.syncStatus),
      createdAt: Value(seg.createdAt),
      updatedAt: Value(seg.updatedAt),
      isDeleted: Value(seg.isDeleted),
    );
  }

  NetworkNodeModel _mapNetworkNodeDb(NetworkNodeDb row) {
    List<ValveItem> valves = const [];
    try {
      final decoded = jsonDecode(row.valvesJson);
      if (decoded is List) {
        valves = decoded
            .whereType<Map>()
            .map((m) => ValveItem.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
    } catch (_) {}

    NodeEquipment equip = const NodeEquipment();
    try {
      final decoded = jsonDecode(row.equipmentJson);
      if (decoded is Map) {
        equip = NodeEquipment.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}

    List<AbrisItem> abris = const [];
    try {
      final decoded = jsonDecode(row.abrisJson);
      if (decoded is List) {
        abris = decoded
            .whereType<Map>()
            .map((m) => AbrisItem.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
    } catch (_) {}

    return NetworkNodeModel(
      backendId: row.backendId,
      localUuid: row.localUuid,
      nodeType: NetworkNodeType.fromWire(row.nodeType),
      name: row.name,
      boilerHouseId: row.boilerHouseId,
      locationId: row.locationId,
      latitude: row.latitude,
      longitude: row.longitude,
      valves: valves,
      equipment: equip,
      abris: abris,
      abrisNotes: row.abrisNotes,
      balanceBoundaryPoint: row.balanceBoundaryPoint,
      condition: NetworkNodeCondition.fromWire(row.condition),
      notes: row.notes,
      photosCount: row.photosCount,
      balanceActsCount: row.balanceActsCount,
      syncStatus: row.syncStatus,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      isDeleted: row.isDeleted,
    );
  }

  PipeSegmentModel _mapPipeSegmentDb(PipeSegmentDb row) {
    final coords = <LatLng>[];
    try {
      final decoded = jsonDecode(row.coordinatesJson);
      if (decoded is List) {
        for (final pt in decoded) {
          if (pt is List && pt.length >= 2) {
            coords.add(LatLng((pt[0] as num).toDouble(), (pt[1] as num).toDouble()));
          }
        }
      }
    } catch (_) {}

    List<CrossingItem> crossings = const [];
    try {
      final decoded = jsonDecode(row.crossingsJson);
      if (decoded is List) {
        crossings = decoded
            .whereType<Map>()
            .map((m) => CrossingItem.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
    } catch (_) {}

    return PipeSegmentModel(
      backendId: row.backendId,
      localUuid: row.localUuid,
      boilerHouseId: row.boilerHouseId,
      startNodeId: row.startNodeId,
      endNodeId: row.endNodeId,
      parentSegmentId: row.parentSegmentId,
      parentSegmentLocalUuid: row.parentSegmentLocalUuid,
      startNodeLocalUuid: row.startNodeLocalUuid,
      endNodeLocalUuid: row.endNodeLocalUuid,
      name: row.name,
      coordinates: coords,
      calculatedLengthM: row.calculatedLengthM,
      manualLengthM: row.manualLengthM,
      networkRole: NetworkRole.fromWire(row.networkRole),
      contour: PipeContour.fromWire(row.contour),
      pipeCount: row.pipeCount,
      dnSupplyMm: row.dnSupplyMm,
      dnReturnMm: row.dnReturnMm,
      dhwDnSupplyMm: row.dhwDnSupplyMm,
      dhwDnReturnMm: row.dhwDnReturnMm,
      dhwMaterial: PipeMaterial.fromWire(row.dhwMaterial),
      dhwInsulationType: InsulationType.fromWire(row.dhwInsulationType),
      wallThicknessMm: row.wallThicknessMm,
      material: PipeMaterial.fromWire(row.material),
      insulationType: InsulationType.fromWire(row.insulationType),
      layingMethod: LayingMethod.fromWire(row.layingMethod),
      hasOdk: OdkStatus.fromWire(row.hasOdk),
      depthM: row.depthM,
      surfaceType: SurfaceType.fromWire(row.surfaceType),
      installYear: row.installYear,
      overhaulYear: row.overhaulYear,
      conditionStatus: SegmentCondition.fromWire(row.conditionStatus),
      wearPercent: row.wearPercent,
      pressureClass: PressureClass.fromWire(row.pressureClass),
      tempSchedule: TempSchedule.fromWire(row.tempSchedule),
      ownerBalance: OwnerBalance.fromWire(row.ownerBalance),
      hasCasing: row.hasCasing,
      casingLengthM: row.casingLengthM,
      casingDiameterMm: row.casingDiameterMm,
      casingMaterial: CasingMaterial.fromWire(row.casingMaterial),
      crossings: crossings,
      isDraft: row.isDraft,
      notes: row.notes,
      photosCount: row.photosCount,
      incidentsCount3y: row.incidentsCount3y,
      inspectionsCount: row.inspectionsCount,
      syncStatus: row.syncStatus,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      isDeleted: row.isDeleted,
    );
  }
}

extension IncidentsCompanionExtension on $IncidentsTable {
  IncidentsCompanion insertCompanionFromResponse(IncidentResponse incident) {
    return IncidentsCompanion.insert(
      backendId: Value(incident.id),
      incidentUUID: Value(incident.localUUID),
      boilerHouseId: Value(incident.boilerHouseId),
      type: Value(incident.title),
      details: Value(incident.description),
      status: Value(incident.status?.name),
      severity: Value(incidentSeverityCode(incident.severity)),
      resourceHotWaterStopped: Value(incident.resourceHotWaterStopped == 1),
      resourceHeatingStopped: Value(incident.resourceHeatingStopped == 1),
      createdAt: Value(incident.createdAt != null ? DateTime.parse(incident.createdAt!) : null),
      startedAt: Value(incident.startedAt != null ? DateTime.parse(incident.startedAt!) : 
                 (incident.createdAt != null ? DateTime.parse(incident.createdAt!) : null)),
      lastServerUpdateAt: Value(incident.updatedAt != null ? DateTime.parse(incident.updatedAt!) : null),
      finishedAt: Value(incident.finishedAt != null ? DateTime.parse(incident.finishedAt!) : null),
      resolvedAt: Value(incident.resolvedAt != null ? DateTime.parse(incident.resolvedAt!) : null),
      assignedTo: Value(incident.assignedTo),
      notificationConfigType: Value(incident.notificationConfig?.type.name),
      notificationConfigRoleIds: Value(incident.notificationConfig?.roleIds?.join(',')),
      notificationConfigUserIds: Value(incident.notificationConfig?.userIds?.join(',')),
      autoResolveOnFinish: Value(incident.autoResolveOnFinish),
      inactiveBoilerNumbers: Value(jsonEncode(incident.inactiveBoilerNumbers ?? [])),
      supplyFullyStopped: Value(incident.supplyFullyStopped ?? false),
      colorStatus: Value(incident.colorStatus),
      // ─── ГИС ЖКХ ───
      gisAppealGuid: Value(incident.gisAppealGuid),
      gisAppealNumber: Value(incident.gisAppealNumber),
      gisAppealDate: Value(incident.gisAppealDate),
      gisThemeCode: Value(incident.gisThemeCode),
      gisThemeName: Value(incident.gisThemeName),
      gisAddress: Value(incident.gisAddress),
      gisPremisesNumber: Value(incident.gisPremisesNumber),
      gisApplicantLastName: Value(incident.gisApplicantLastName),
      gisApplicantFirstName: Value(incident.gisApplicantFirstName),
      gisApplicantMiddleName: Value(incident.gisApplicantMiddleName),
      gisApplicantOrg: Value(incident.gisApplicantOrg),
      gisApplicantEmail: Value(incident.gisApplicantEmail),
      gisApplicantPhone: Value(incident.gisApplicantPhone),
      gisAppealStatus: Value(incident.gisAppealStatus),
      gisText: Value(incident.gisText),
      gisTopic: Value(incident.gisTopic),
      gisSummary: Value(incident.gisSummary),
      gisBriefSource: Value(incident.gisBriefSource),
      gisDueDate: Value(incident.gisDueDate),
      gisAnswerNotRequired: Value(incident.gisAnswerNotRequired),
      gisCollective: Value(incident.gisCollective),
      gisAnswerText: Value(incident.gisAnswerText),
      gisAnswerExecutorGuid: Value(incident.gisAnswerExecutorGuid),
      gisAnswerExecutorName: Value(incident.gisAnswerExecutorName),
      gisAnswerMarkDone: Value(incident.gisAnswerMarkDone),
      gisAnswerAutoSend: Value(incident.gisAnswerAutoSend),
      gisAnswerAt: Value(incident.gisAnswerAt),
      // Drift DateTime stores seconds. Preserve the exact revision in the
      // existing text field for all incident edits, including ordinary ones.
      gisServerUpdatedAt: Value(incident.updatedAt),
      accountId: Value(incident.accountId),
      gisAnswerPretrialEnabled: Value(incident.gisAnswerPretrialEnabled),
      gisAnswerPretrialAttachmentId: Value(incident.gisAnswerPretrialAttachmentId),
      gisAnswerPretrialDebtNoticeId: Value(incident.gisAnswerPretrialDebtNoticeId),
      gisAnswerPretrialDeadline: Value(incident.gisAnswerPretrialDeadline),
      gisAnswerPretrialAmount: Value(incident.gisAnswerPretrialAmount),
      gisAnswerPretrialText: Value(incident.gisAnswerPretrialText),
      gisAnswerPretrialGeneratedAt: Value(incident.gisAnswerPretrialGeneratedAt),
      gisAnswerFullText: Value(incident.gisAnswerFullText),
      gisAnswerPretrialIncludeBreakdown: Value(incident.gisAnswerPretrialIncludeBreakdown),
      gisAnswerPretrialPeriodDate: Value(incident.gisAnswerPretrialPeriodDate),
      gisAnswerPretrialPdfSha256: Value(incident.gisAnswerPretrialPdfSha256),
      gisAnswerPretrialStatus: Value(incident.gisAnswerPretrialStatus),
      pipeSegmentId: Value(incident.pipeSegmentId),
      networkNodeId: Value(incident.networkNodeId),
      defectLatitude: Value(incident.defectLatitude),
      defectLongitude: Value(incident.defectLongitude),
      isTemporaryRepair: Value(incident.isTemporaryRepair),
      temporaryRepairType: Value(incident.temporaryRepairType),
      temporaryRepairResolvedAt: Value(incident.temporaryRepairResolvedAt),
      equipmentUnitId: Value(incident.equipmentUnitId),
      boilerStopped: Value(incident.boilerStopped),
      powerLossPercent: Value(incident.powerLossPercent),
      powerLossMw: Value(incident.powerLossMw),
      powerLossGcalH: Value(incident.powerLossGcalH),
      boilerOperatingMode: Value(incident.boilerOperatingMode),
      rootCauseSummary: Value(incident.rootCauseSummary),
      equipmentUnitJson: Value(
        incident.equipmentUnit != null
            ? jsonEncode(incident.equipmentUnit!.toJson())
            : null,
      ),
      equipmentUnitImpactsJson: Value(
        incident.equipmentUnitImpacts.isNotEmpty
            ? jsonEncode(incident.equipmentUnitImpacts.map((u) => u.toJson()).toList())
            : null,
      ),
      equipmentDefectsJson: Value(
        incident.equipmentDefects.isNotEmpty
            ? jsonEncode(incident.equipmentDefects.map((d) => d.toJson()).toList())
            : null,
      ),
    );
  }
}

/// Методы Drift v29 для паспорта оборудования котельных, запчастей, замен и схем.
extension SyncRepositoryEquipmentExtension on SyncRepository {
  // ----------------------------------------------------------------------
  // Паспорт оборудования котельных, запчасти, замены и схемы (Drift v29)
  // ----------------------------------------------------------------------

  Future<List<BoilerEquipmentUnitModel>> getUnitsForBoilerHouse(
    int boilerHouseId,
  ) async {
    final rows = await (_db.select(_db.boilerEquipmentUnitsLocal)
          ..where((t) =>
              t.boilerHouseId.equals(boilerHouseId) & t.isDeleted.equals(false))
          ..orderBy([
            (t) => OrderingTerm(expression: t.unitType),
            (t) => OrderingTerm(expression: t.boilerNumber),
            (t) => OrderingTerm(expression: t.backendId),
          ]))
        .get();
    return rows.map(_mapEquipmentUnitRow).toList();
  }

  Future<List<EquipmentComponentModel>> getComponentsForBoilerHouse(
    int boilerHouseId, {
    bool includeArchived = false,
  }) async {
    final rows = await (_db.select(_db.equipmentComponentsLocal)
          ..where((t) {
            Expression<bool> pred =
                t.boilerHouseId.equals(boilerHouseId) & t.isDeleted.equals(false);
            if (!includeArchived) {
              pred = pred & t.status.equals('replaced').not();
            }
            return pred;
          }))
        .get();
    return rows.map(_mapEquipmentComponentRow).toList();
  }

  Future<BoilerHouseEquipmentSummaryModel> computeOfflineBoilerHouseSummary(
    int boilerHouseId,
  ) async {
    final units = await getUnitsForBoilerHouse(boilerHouseId);
    final comps = await getComponentsForBoilerHouse(boilerHouseId);
    final houses = _db.savedLocations;
    final count = houses.id.count();
    final heating = houses.heatLoadHeatingGcalH.sum();
    final dhw = houses.heatLoadDhwGcalH.sum();
    final totals = await (_db.selectOnly(houses)
          ..addColumns([count, heating, dhw])
          ..where(houses.boilerHouseId.equals(boilerHouseId) & houses.isOffBalance.equals(false)))
        .getSingle();
    final heatSum = totals.read(heating) ?? 0.0;
    final dhwSum = totals.read(dhw) ?? 0.0;

    // Учитываем частичные потери мощности по активным незапланированным инцидентам котельной
    final nowUtc = DateTime.now().toUtc();
    final incRows = await (_db.select(_db.incidents)
          ..where((t) => t.boilerHouseId.equals(boilerHouseId)))
        .get();
    final activeImpacts = <OfflineIncidentPowerImpact>[];
    for (final row in incRows) {
      final st = (row.status ?? 'open').toLowerCase();
      if (st == 'resolved' || st == 'closed') continue;
      if (row.startedAt != null && row.startedAt!.toUtc().isAfter(nowUtc)) continue;
      List<IncidentEquipmentUnitImpact> parsedImpacts = const [];
      final rawJson = row.equipmentUnitImpactsJson;
      if (rawJson != null && rawJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawJson);
          if (decoded is List) {
            parsedImpacts = decoded
                .whereType<Map>()
                .map((e) => IncidentEquipmentUnitImpact.fromJson(
                      Map<String, dynamic>.from(e),
                    ))
                .toList();
          }
        } catch (_) {}
      }
      if (parsedImpacts.isEmpty &&
          row.powerLossMw == null &&
          row.powerLossGcalH == null &&
          row.powerLossPercent == null) {
        continue;
      }
      activeImpacts.add(
        OfflineIncidentPowerImpact(
          equipmentUnitId: row.equipmentUnitId,
          boilerStopped: row.boilerStopped,
          powerLossPercent: row.powerLossPercent,
          powerLossMw: row.powerLossMw,
          powerLossGcalH: row.powerLossGcalH,
          unitImpacts: parsedImpacts,
        ),
      );
    }

    return BoilerHouseEquipmentSummaryModel.computeOffline(
      boilerHouseId: boilerHouseId,
      units: units,
      components: comps,
      connectedHousesCount: totals.read(count) ?? 0,
      housesHeatLoadHeatingGcalH: heatSum,
      housesHeatLoadDhwGcalH: dhwSum,
      activeIncidentImpacts: activeImpacts,
    );
  }

  Future<EquipmentUnitDetailModel?> getOfflineUnitDetail(
    int unitId, {
    bool includeArchived = false,
  }) async {
    final uRow = await (_db.select(_db.boilerEquipmentUnitsLocal)
          ..where((t) => t.backendId.equals(unitId) & t.isDeleted.equals(false)))
        .getSingleOrNull();
    if (uRow == null) return null;

    final compRows = await (_db.select(_db.equipmentComponentsLocal)
          ..where((t) {
            Expression<bool> pred =
                (t.equipmentUnitId.equals(unitId) |
                    t.equipmentUnitLocalUuid.equals(uRow.localUuid)) &
                t.isDeleted.equals(false);
            if (!includeArchived) {
              pred = pred & t.status.equals('replaced').not();
            }
            return pred;
          }))
        .get();
    final docRows = await (_db.select(_db.equipmentDocumentsLocal)
          ..where((t) =>
              t.equipmentUnitId.equals(unitId) & t.isDeleted.equals(false)))
        .get();
    final logRows = await (_db.select(_db.equipmentChangeLogsLocal)
          ..where((t) => t.equipmentUnitId.equals(unitId))
          ..orderBy([(t) => OrderingTerm.desc(t.performedAt)]))
        .get();

    return EquipmentUnitDetailModel(
      unit: _mapEquipmentUnitRow(uRow),
      components: compRows.map(_mapEquipmentComponentRow).toList(),
      documents: docRows.map(_mapEquipmentDocumentRow).toList(),
      changeLogs: logRows.map(_mapEquipmentChangeLogRow).toList(),
    );
  }

  Future<Set<int>> cachedEquipmentDetails() async {
    final ids = <int>{};
    for (final table in [
      _db.equipmentComponentsLocal.actualTableName,
      _db.equipmentDocumentsLocal.actualTableName,
      _db.equipmentChangeLogsLocal.actualTableName,
    ]) {
      final rows = await _db.customSelect(
        'SELECT DISTINCT equipment_unit_id FROM $table WHERE equipment_unit_id > 0',
      ).get();
      ids.addAll(rows.map((r) => r.read<int>('equipment_unit_id')));
    }
    const prefix = 'equipment:detail:';
    final markers = await (_db.select(_db.syncMetadata)
          ..where((t) => t.syncKey.like('$prefix%'))).get();
    ids.addAll(markers.map((row) => int.tryParse(row.syncKey.substring(prefix.length))).whereType<int>());
    return ids;
  }

  Future<void> _clearUnitChildren(int id) async {
    await (_db.delete(_db.equipmentComponentsLocal)
          ..where((t) => t.equipmentUnitId.equals(id) & t.syncStatus.equals('synced'))).go();
    await (_db.delete(_db.equipmentDocumentsLocal)
          ..where((t) => t.equipmentUnitId.equals(id))).go();
    await (_db.delete(_db.equipmentChangeLogsLocal)
          ..where((t) => t.equipmentUnitId.equals(id))).go();
    await (_db.delete(_db.syncMetadata)
          ..where((t) => t.syncKey.equals('equipment:detail:$id'))).go();
  }

  Future<void> upsertBoilerHouseEquipmentSummary(
    BoilerHouseEquipmentSummaryModel summary,
  ) async {
    await _db.transaction(() async {
      final serverUnitUuids = summary.units.map((u) => u.localUuid).toSet();
      for (final u in summary.units) {
        await upsertSingleEquipmentUnit(u);
      }
      // Удаляем исчезнувшие с сервера synced-агрегаты этой котельной, не трогая pending
      final existing = await (_db.select(_db.boilerEquipmentUnitsLocal)
            ..where((t) =>
                t.boilerHouseId.equals(summary.boilerHouseId) &
                t.syncStatus.equals('synced')))
          .get();
      for (final row in existing) {
        if (!serverUnitUuids.contains(row.localUuid)) {
          if (row.backendId != null) await _clearUnitChildren(row.backendId!);
          await (_db.delete(_db.boilerEquipmentUnitsLocal)
                ..where((t) => t.localUuid.equals(row.localUuid)))
              .go();
        }
      }
      await (_db.delete(_db.equipmentComponentsLocal)
            ..where((t) => t.boilerHouseId.equals(summary.boilerHouseId) &
                t.equipmentUnitId.isNull() & t.syncStatus.equals('synced'))).go();
      for (final c in summary.boilerHouseComponents) {
        await upsertSingleEquipmentComponent(c);
      }
    });
  }

  Future<void> upsertUnitDetail(EquipmentUnitDetailModel detail,
      {bool includeArchived = false}) async {
    await _db.transaction(() async {
      final id = detail.unit.id;
      if (id != null && id > 0) {
        // The default response excludes retired components.
        if (includeArchived) await _clearUnitChildren(id);
        await updateSyncCursor('equipment:detail:$id', 1);
      }
      await upsertSingleEquipmentUnit(detail.unit);
      for (final c in detail.components) {
        await upsertSingleEquipmentComponent(c);
      }
      for (final d in detail.documents) {
        await _db.into(_db.equipmentDocumentsLocal).insert(
              _equipmentDocumentCompanion(d),
              mode: InsertMode.insertOrReplace,
            );
      }
      for (final l in detail.changeLogs) {
        await _db.into(_db.equipmentChangeLogsLocal).insert(
              _equipmentChangeLogCompanion(l),
              mode: InsertMode.insertOrReplace,
            );
      }
    });
  }

  Future<void> upsertSingleEquipmentUnit(BoilerEquipmentUnitModel unit) async {
    final row = _equipmentUnitCompanion(unit);
    await _db.into(_db.boilerEquipmentUnitsLocal).insert(
      row,
      onConflict: DoUpdate((_) => row, where: (old) => old.syncStatus.equals('synced')),
    );
  }

  Future<void> deleteEquipmentUnitByBackendId(int backendId) => _db.transaction(() async {
    await _clearUnitChildren(backendId);
    await (_db.delete(_db.boilerEquipmentUnitsLocal)
          ..where((t) => t.backendId.equals(backendId) & t.syncStatus.equals('synced')))
        .go();
  });

  Future<void> upsertSingleEquipmentComponent(EquipmentComponentModel comp) async {
    final row = _equipmentComponentCompanion(comp);
    await _db.into(_db.equipmentComponentsLocal).insert(
      row,
      onConflict: DoUpdate((_) => row, where: (old) => old.syncStatus.equals('synced')),
    );
  }

  Future<void> deleteEquipmentComponentByBackendId(int backendId) async {
    await (_db.delete(_db.equipmentComponentsLocal)
          ..where((t) => t.backendId.equals(backendId) & t.syncStatus.equals('synced')))
        .go();
  }

  Future<void> upsertSingleEquipmentDocument(EquipmentDocumentModel doc) async {
    await _db.into(_db.equipmentDocumentsLocal).insert(
          _equipmentDocumentCompanion(doc),
          mode: InsertMode.insertOrReplace,
        );
  }

  Future<void> deleteEquipmentDocumentByBackendId(int backendId) async {
    await (_db.delete(_db.equipmentDocumentsLocal)
          ..where((t) => t.backendId.equals(backendId)))
        .go();
  }

  Future<void> upsertSingleEquipmentChangeLog(EquipmentChangeLogModel log) async {
    await _db.into(_db.equipmentChangeLogsLocal).insert(
          _equipmentChangeLogCompanion(log),
          mode: InsertMode.insertOrReplace,
        );
  }

  Future<void> saveEquipmentUnitOffline(BoilerEquipmentUnitModel unit) async {
    await _db.into(_db.boilerEquipmentUnitsLocal).insert(
          _equipmentUnitCompanion(unit, syncStatusOverride: 'pending'),
          mode: InsertMode.insertOrReplace,
        );
    await _ensureEquipmentBatchPending();
  }

  Future<void> saveEquipmentComponentOffline(EquipmentComponentModel comp) async {
    await _db.into(_db.equipmentComponentsLocal).insert(
          _equipmentComponentCompanion(comp, syncStatusOverride: 'pending'),
          mode: InsertMode.insertOrReplace,
        );
    await _ensureEquipmentBatchPending();
  }

  /// Офлайн-обновление агрегата/котла в Drift + постановка в `equipment_batch`.
  Future<BoilerEquipmentUnitModel?> updateEquipmentUnitOffline(
    int unitId,
    Map<String, dynamic> patch,
  ) async {
    final row = await (_db.select(_db.boilerEquipmentUnitsLocal)
          ..where((t) => t.backendId.equals(unitId) & t.isDeleted.equals(false)))
        .getSingleOrNull();
    if (row == null) return null;
    final current = _mapEquipmentUnitRow(row);
    final merged = BoilerEquipmentUnitModel.fromJson({
      ...current.toCreateJson(),
      'id': current.id,
      'local_uuid': current.localUuid,
      'boiler_house_id': current.boilerHouseId,
      ...patch,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
    await saveEquipmentUnitOffline(merged);
    return merged;
  }

  /// Офлайн-удаление агрегата/котла (soft-delete в Drift + постановка в `equipment_batch`).
  Future<void> deleteEquipmentUnitOffline(int unitId) async {
    await (_db.update(_db.boilerEquipmentUnitsLocal)
          ..where((t) => t.backendId.equals(unitId)))
        .write(
      BoilerEquipmentUnitsLocalCompanion(
        isDeleted: const Value(true),
        syncStatus: const Value('pending'),
        updatedAt: Value(DateTime.now().toUtc().toIso8601String()),
      ),
    );
    await _ensureEquipmentBatchPending();
  }

  /// Офлайн-обновление запчасти/узла в Drift + постановка в `equipment_batch`.
  Future<EquipmentComponentModel?> updateEquipmentComponentOffline(
    int componentId,
    Map<String, dynamic> patch,
  ) async {
    final row = await (_db.select(_db.equipmentComponentsLocal)
          ..where((t) => t.backendId.equals(componentId) & t.isDeleted.equals(false)))
        .getSingleOrNull();
    if (row == null) return null;
    final current = _mapEquipmentComponentRow(row);
    final merged = EquipmentComponentModel.fromJson({
      ...current.toCreateJson(),
      'id': current.id,
      'local_uuid': current.localUuid,
      'boiler_house_id': current.boilerHouseId,
      ...patch,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
    await saveEquipmentComponentOffline(merged);
    return merged;
  }

  /// Офлайн-удаление запчасти/узла (soft-delete в Drift + постановка в `equipment_batch`).
  Future<void> deleteEquipmentComponentOffline(int componentId) async {
    await (_db.update(_db.equipmentComponentsLocal)
          ..where((t) => t.backendId.equals(componentId)))
        .write(
      EquipmentComponentsLocalCompanion(
        isDeleted: const Value(true),
        syncStatus: const Value('pending'),
        updatedAt: Value(DateTime.now().toUtc().toIso8601String()),
      ),
    );
    await _ensureEquipmentBatchPending();
  }

  Future<void> _ensureEquipmentBatchPending() async {
    final existing = await (_db.select(_db.pendingChanges)
          ..where((t) =>
              t.entityType.equals('equipment_batch') &
              t.syncStatus.equals('pending'))
          ..limit(1))
        .getSingleOrNull();
    if (existing == null) {
      await enqueueChange(
        entityType: 'equipment_batch',
        entityId: null,
        actionType: 'batch',
        payload: {'kind': 'equipment_batch'},
      );
    }
  }

  Future<({
    List<BoilerEquipmentUnitModel> pendingUnits,
    List<EquipmentComponentModel> pendingComponents,
    List<String> deletedUnitUuids,
    List<String> deletedComponentUuids,
  })> getPendingEquipmentChanges() async {
    final uRows = await (_db.select(_db.boilerEquipmentUnitsLocal)
          ..where((t) => t.syncStatus.equals('pending')))
        .get();
    final cRows = await (_db.select(_db.equipmentComponentsLocal)
          ..where((t) => t.syncStatus.equals('pending')))
        .get();
    return (
      pendingUnits: uRows
          .where((r) => !r.isDeleted)
          .map(_mapEquipmentUnitRow)
          .toList(),
      pendingComponents: cRows
          .where((r) => !r.isDeleted)
          .map(_mapEquipmentComponentRow)
          .toList(),
      deletedUnitUuids: uRows
          .where((r) => r.isDeleted)
          .map((r) => r.localUuid)
          .toList(),
      deletedComponentUuids: cRows
          .where((r) => r.isDeleted)
          .map((r) => r.localUuid)
          .toList(),
    );
  }

  Future<void> applyEquipmentBatchSyncResult(
    EquipmentBatchSyncResult result,
  ) async {
    await _db.transaction(() async {
      for (final u in result.units) {
        await _db.into(_db.boilerEquipmentUnitsLocal).insert(
              _equipmentUnitCompanion(u, syncStatusOverride: 'synced'),
              mode: InsertMode.insertOrReplace,
            );
      }
      for (final c in result.components) {
        await _db.into(_db.equipmentComponentsLocal).insert(
              _equipmentComponentCompanion(c, syncStatusOverride: 'synced'),
              mode: InsertMode.insertOrReplace,
            );
      }
      for (final delUid in result.deletedUnitIds) {
        await (_db.delete(_db.boilerEquipmentUnitsLocal)
              ..where((t) => t.backendId.equals(delUid)))
            .go();
      }
      for (final delCid in result.deletedComponentIds) {
        await (_db.delete(_db.equipmentComponentsLocal)
              ..where((t) => t.backendId.equals(delCid)))
            .go();
      }

      // Проставляем реальные equipment_unit_id / component_id в отложенных инцидентах
      // (как в корне payload, так и внутри каждого элемента массива equipment_defects!)
      if (result.unitIdMap.isNotEmpty || result.componentIdMap.isNotEmpty) {
        final pendingIncs = await (_db.select(_db.pendingChanges)
              ..where((t) =>
                  t.entityType.equals('incident') &
                  t.syncStatus.isIn(['pending', 'failed'])))
            .get();
        for (final pc in pendingIncs) {
          final p = SyncRepository.decodePayload(pc);
          var changed = false;

          final rootUnitUuid = p['equipment_unit_local_uuid']?.toString();
          if (p['equipment_unit_id'] == null &&
              rootUnitUuid != null &&
              result.unitIdMap.containsKey(rootUnitUuid)) {
            p['equipment_unit_id'] = result.unitIdMap[rootUnitUuid];
            changed = true;
          }

          final rawImpacts = p['equipment_unit_impacts'];
          if (rawImpacts is List) {
            final updatedImpacts = <dynamic>[];
            var impactsChanged = false;
            for (final item in rawImpacts) {
              if (item is Map) {
                final m = Map<String, dynamic>.from(item);
                final iu = m['equipment_unit_local_uuid']?.toString();
                if (m['equipment_unit_id'] == null &&
                    iu != null &&
                    result.unitIdMap.containsKey(iu)) {
                  m['equipment_unit_id'] = result.unitIdMap[iu];
                  impactsChanged = true;
                  changed = true;
                }
                updatedImpacts.add(m);
              } else {
                updatedImpacts.add(item);
              }
            }
            if (impactsChanged) {
              p['equipment_unit_impacts'] = updatedImpacts;
            }
          }

          final rawDefects = p['equipment_defects'];
          if (rawDefects is List) {
            final updatedList = <dynamic>[];
            for (final item in rawDefects) {
              if (item is Map) {
                final m = Map<String, dynamic>.from(item);
                final du = m['equipment_unit_local_uuid']?.toString();
                if (m['equipment_unit_id'] == null &&
                    du != null &&
                    result.unitIdMap.containsKey(du)) {
                  m['equipment_unit_id'] = result.unitIdMap[du];
                  changed = true;
                }
                final dc = m['component_local_uuid']?.toString();
                if (m['component_id'] == null &&
                    dc != null &&
                    result.componentIdMap.containsKey(dc)) {
                  m['component_id'] = result.componentIdMap[dc];
                  changed = true;
                }
                updatedList.add(m);
              } else {
                updatedList.add(item);
              }
            }
            if (changed) {
              p['equipment_defects'] = updatedList;
            }
          }

          if (changed) {
            await (_db.update(_db.pendingChanges)
                  ..where((t) => t.id.equals(pc.id)))
                .write(PendingChangesCompanion(
                    payload: Value(SyncRepository.encodePayload(p))));
            if (pc.entityId != null) {
              await (_db.update(_db.incidents)
                    ..where((t) => t.backendId.equals(pc.entityId!)))
                  .write(IncidentsCompanion(
                equipmentUnitId: p['equipment_unit_id'] is int
                    ? Value(p['equipment_unit_id'] as int)
                    : const Value.absent(),
                equipmentUnitImpactsJson: p['equipment_unit_impacts'] is List
                    ? Value(jsonEncode(p['equipment_unit_impacts']))
                    : const Value.absent(),
                equipmentDefectsJson: p['equipment_defects'] is List
                    ? Value(jsonEncode(p['equipment_defects']))
                    : const Value.absent(),
              ));
            }
          }
        }
      }
    });
  }

  Future<int?> getEquipmentUnitBackendIdByUuid(String localUuid) async {
    final row = await (_db.select(_db.boilerEquipmentUnitsLocal)
          ..where((t) => t.localUuid.equals(localUuid)))
        .getSingleOrNull();
    return row?.backendId;
  }

  Future<int?> getEquipmentComponentBackendIdByUuid(String localUuid) async {
    final row = await (_db.select(_db.equipmentComponentsLocal)
          ..where((t) => t.localUuid.equals(localUuid)))
        .getSingleOrNull();
    return row?.backendId;
  }

  Future<bool> hasPendingEquipmentBatch() async {
    final row = await (_db.select(_db.pendingChanges)
          ..where((t) =>
              t.entityType.equals('equipment_batch') &
              t.syncStatus.equals('pending'))
          ..limit(1))
        .getSingleOrNull();
    return row != null;
  }

  BoilerEquipmentUnitsLocalCompanion _equipmentUnitCompanion(
    BoilerEquipmentUnitModel u, {
    String? syncStatusOverride,
  }) {
    return BoilerEquipmentUnitsLocalCompanion.insert(
      localUuid: u.localUuid,
      backendId: Value(u.id),
      boilerHouseId: u.boilerHouseId,
      unitType: Value(u.unitType),
      boilerNumber: Value(u.boilerNumber),
      name: u.name,
      manufacturer: Value(u.manufacturer),
      model: Value(u.model),
      serialNumber: Value(u.serialNumber),
      manufactureYear: Value(u.manufactureYear),
      commissionedYear: Value(u.commissionedYear),
      status: Value(u.status),
      statusBeforeFault: Value(u.statusBeforeFault),
      fuelType: Value(u.fuelType),
      ratedThermalPowerMw: Value(u.ratedThermalPowerMw),
      ratedThermalPowerGcalH: Value(u.ratedThermalPowerGcalH),
      actualThermalPowerMw: Value(u.actualThermalPowerMw),
      actualThermalPowerGcalH: Value(u.actualThermalPowerGcalH),
      actualElectricPowerKw: Value(u.actualElectricPowerKw),
      efficiencyPercent: Value(u.efficiencyPercent),
      workingPressureMpa: Value(u.workingPressureMpa),
      sectionsCount: Value(u.sectionsCount),
      operatingHours: Value(u.operatingHours),
      nextInspectionAt: Value(u.nextInspectionAt),
      specsJson: Value(jsonEncode(u.specs)),
      notes: Value(u.notes),
      componentsCount: Value(u.componentsCount),
      faultyComponentsCount: Value(u.faultyComponentsCount),
      documentsCount: Value(u.documentsCount),
      primarySchematicId: Value(u.primarySchematicId),
      primarySchematicUrl: Value(u.primarySchematicUrl),
      syncStatus: Value(syncStatusOverride ?? u.syncStatus),
      createdAt: Value(u.createdAt),
      updatedAt: Value(u.updatedAt),
      isDeleted: const Value(false),
    );
  }

  EquipmentComponentsLocalCompanion _equipmentComponentCompanion(
    EquipmentComponentModel c, {
    String? syncStatusOverride,
  }) {
    return EquipmentComponentsLocalCompanion.insert(
      localUuid: c.localUuid,
      backendId: Value(c.id),
      boilerHouseId: c.boilerHouseId,
      equipmentUnitId: Value(c.equipmentUnitId),
      equipmentUnitLocalUuid: Value(c.equipmentUnitLocalUuid),
      slotName: c.slotName,
      category: Value(c.category),
      manufacturer: Value(c.manufacturer),
      model: Value(c.model),
      articleSku: Value(c.articleSku),
      serialNumber: Value(c.serialNumber),
      status: Value(c.status),
      quantity: Value(c.quantity),
      thermalPowerKw: Value(c.thermalPowerKw),
      electricPowerKw: Value(c.electricPowerKw),
      flowRateM3H: Value(c.flowRateM3H),
      headM: Value(c.headM),
      dnMm: Value(c.dnMm),
      pressureMpa: Value(c.pressureMpa),
      specsJson: Value(jsonEncode(c.specs)),
      installedAt: Value(c.installedAt),
      dismantledAt: Value(c.dismantledAt),
      lastMaintenanceAt: Value(c.lastMaintenanceAt),
      nextVerificationAt: Value(c.nextVerificationAt),
      replacedByComponentId: Value(c.replacedByComponentId),
      schematicDocumentId: Value(c.schematicDocumentId),
      schematicX: Value(c.schematicX),
      schematicY: Value(c.schematicY),
      notes: Value(c.notes),
      failuresCount1y: Value(c.failuresCount1y),
      syncStatus: Value(syncStatusOverride ?? c.syncStatus),
      createdAt: Value(c.createdAt),
      updatedAt: Value(c.updatedAt),
      isDeleted: const Value(false),
    );
  }

  EquipmentDocumentsLocalCompanion _equipmentDocumentCompanion(
    EquipmentDocumentModel d,
  ) {
    return EquipmentDocumentsLocalCompanion.insert(
      localUuid: d.localUuid,
      backendId: Value(d.id),
      boilerHouseId: d.boilerHouseId,
      equipmentUnitId: Value(d.equipmentUnitId),
      componentId: Value(d.componentId),
      changeLogId: Value(d.changeLogId),
      documentType: Value(d.documentType),
      title: Value(d.title),
      url: d.url,
      thumbnailUrl: Value(d.thumbnailUrl),
      fileName: Value(d.fileName),
      contentType: Value(d.contentType),
      isPrimarySchematic: Value(d.isPrimarySchematic),
      createdBy: Value(d.createdBy),
      createdAt: Value(d.createdAt),
      isDeleted: const Value(false),
    );
  }

  EquipmentChangeLogsLocalCompanion _equipmentChangeLogCompanion(
    EquipmentChangeLogModel l,
  ) {
    return EquipmentChangeLogsLocalCompanion.insert(
      localUuid: l.localUuid,
      backendId: Value(l.id),
      boilerHouseId: l.boilerHouseId,
      equipmentUnitId: Value(l.equipmentUnitId),
      equipmentUnitName: Value(l.equipmentUnitName),
      oldComponentId: Value(l.oldComponentId),
      newComponentId: Value(l.newComponentId),
      componentSlotName: Value(l.componentSlotName),
      incidentId: Value(l.incidentId),
      eventType: l.eventType,
      reason: Value(l.reason),
      oldPartDisposition: Value(l.oldPartDisposition),
      changesDiffJson: Value(
        jsonEncode(l.changesDiff.map((e) => e.toJson()).toList()),
      ),
      powerImpactSummary: Value(l.powerImpactSummary),
      notes: Value(l.notes),
      performedBy: Value(l.performedBy),
      performedByName: Value(l.performedByName),
      performedAt: l.performedAt,
      createdAt: Value(l.createdAt),
    );
  }

  BoilerEquipmentUnitModel _mapEquipmentUnitRow(BoilerEquipmentUnitDb r) {
    Map<String, dynamic> specs = {};
    try {
      final d = jsonDecode(r.specsJson);
      if (d is Map) specs = Map<String, dynamic>.from(d);
    } catch (_) {}
    return BoilerEquipmentUnitModel(
      id: r.backendId,
      localUuid: r.localUuid,
      boilerHouseId: r.boilerHouseId,
      unitType: r.unitType,
      boilerNumber: r.boilerNumber,
      name: r.name,
      manufacturer: r.manufacturer,
      model: r.model,
      serialNumber: r.serialNumber,
      manufactureYear: r.manufactureYear,
      commissionedYear: r.commissionedYear,
      status: r.status,
      statusBeforeFault: r.statusBeforeFault,
      fuelType: r.fuelType,
      ratedThermalPowerMw: r.ratedThermalPowerMw,
      ratedThermalPowerGcalH: r.ratedThermalPowerGcalH,
      actualThermalPowerMw: r.actualThermalPowerMw,
      actualThermalPowerGcalH: r.actualThermalPowerGcalH,
      actualElectricPowerKw: r.actualElectricPowerKw,
      efficiencyPercent: r.efficiencyPercent,
      workingPressureMpa: r.workingPressureMpa,
      sectionsCount: r.sectionsCount,
      operatingHours: r.operatingHours,
      nextInspectionAt: r.nextInspectionAt,
      specs: specs,
      notes: r.notes,
      componentsCount: r.componentsCount,
      faultyComponentsCount: r.faultyComponentsCount,
      documentsCount: r.documentsCount,
      primarySchematicId: r.primarySchematicId,
      primarySchematicUrl: r.primarySchematicUrl,
      createdAt: r.createdAt,
      updatedAt: r.updatedAt,
      syncStatus: r.syncStatus,
    );
  }

  EquipmentComponentModel _mapEquipmentComponentRow(EquipmentComponentDb r) {
    Map<String, dynamic> specs = {};
    try {
      final d = jsonDecode(r.specsJson);
      if (d is Map) specs = Map<String, dynamic>.from(d);
    } catch (_) {}
    return EquipmentComponentModel(
      id: r.backendId,
      localUuid: r.localUuid,
      boilerHouseId: r.boilerHouseId,
      equipmentUnitId: r.equipmentUnitId,
      equipmentUnitLocalUuid: r.equipmentUnitLocalUuid,
      slotName: r.slotName,
      category: r.category,
      manufacturer: r.manufacturer,
      model: r.model,
      articleSku: r.articleSku,
      serialNumber: r.serialNumber,
      status: r.status,
      quantity: r.quantity,
      thermalPowerKw: r.thermalPowerKw,
      electricPowerKw: r.electricPowerKw,
      flowRateM3H: r.flowRateM3H,
      headM: r.headM,
      dnMm: r.dnMm,
      pressureMpa: r.pressureMpa,
      specs: specs,
      installedAt: r.installedAt,
      dismantledAt: r.dismantledAt,
      lastMaintenanceAt: r.lastMaintenanceAt,
      nextVerificationAt: r.nextVerificationAt,
      replacedByComponentId: r.replacedByComponentId,
      schematicDocumentId: r.schematicDocumentId,
      schematicX: r.schematicX,
      schematicY: r.schematicY,
      notes: r.notes,
      failuresCount1y: r.failuresCount1y,
      createdAt: r.createdAt,
      updatedAt: r.updatedAt,
      syncStatus: r.syncStatus,
    );
  }

  EquipmentDocumentModel _mapEquipmentDocumentRow(EquipmentDocumentDb r) {
    return EquipmentDocumentModel(
      id: r.backendId ?? 0,
      localUuid: r.localUuid,
      boilerHouseId: r.boilerHouseId,
      equipmentUnitId: r.equipmentUnitId,
      componentId: r.componentId,
      changeLogId: r.changeLogId,
      documentType: r.documentType,
      title: r.title,
      url: r.url,
      thumbnailUrl: r.thumbnailUrl,
      fileName: r.fileName,
      contentType: r.contentType,
      isPrimarySchematic: r.isPrimarySchematic,
      createdBy: r.createdBy,
      createdAt: r.createdAt,
    );
  }

  EquipmentChangeLogModel _mapEquipmentChangeLogRow(EquipmentChangeLogDb r) {
    var diffList = <EquipmentChangeDiffItem>[];
    try {
      final d = jsonDecode(r.changesDiffJson);
      if (d is List) {
        diffList = d
            .whereType<Map>()
            .map((e) =>
                EquipmentChangeDiffItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    } catch (_) {}
    return EquipmentChangeLogModel(
      id: r.backendId ?? 0,
      localUuid: r.localUuid,
      boilerHouseId: r.boilerHouseId,
      equipmentUnitId: r.equipmentUnitId,
      equipmentUnitName: r.equipmentUnitName,
      oldComponentId: r.oldComponentId,
      newComponentId: r.newComponentId,
      componentSlotName: r.componentSlotName,
      incidentId: r.incidentId,
      eventType: r.eventType,
      reason: r.reason,
      oldPartDisposition: r.oldPartDisposition,
      changesDiff: diffList,
      powerImpactSummary: r.powerImpactSummary,
      notes: r.notes,
      performedBy: r.performedBy,
      performedByName: r.performedByName,
      performedAt: r.performedAt,
      createdAt: r.createdAt,
    );
  }
}
