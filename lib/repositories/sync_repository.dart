import 'dart:async';
import 'dart:convert';
import 'dart:developer' as dev;
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../database/database.dart';
import '../models/incident_models.dart';
import '../models/boiler_house_models.dart';
import '../models/location_models.dart';
import '../utils/constants.dart';
import '../utils/app_logger.dart';

final syncRepositoryProvider = Provider<SyncRepository>((ref) {
  final db = ref.watch(databaseProvider);
  return SyncRepository(db);
});

class SyncRepository {
  final AppDatabase _db;

  SyncRepository(this._db);

  // ----------------------------------------------------------------------
  // Incidents
  // ----------------------------------------------------------------------

  Future<void> upsertIncidents(List<IncidentResponse> incidents) async {
    if (incidents.isEmpty) return;
    
    final incidentIds = incidents.map((i) => i.id).toList();

    await _db.transaction(() async {
      // 1. Clear old relations for these incidents to ensure consistency
      await (_db.delete(_db.affectedHouses)
            ..where((t) => t.incidentId.isIn(incidentIds)))
          .go();

      // КРИТИЧНО: Удаляем фото ТОЛЬКО для тех инцидентов, у которых photos != null.
      // Если photos == null (например, WS incident update без photos), оставляем
      // существующие фото нетронутыми — их обновляют отдельные incident_photo WS-события.
      final incidentIdsWithPhotos = incidents
          .where((i) => i.photos != null)
          .map((i) => i.id)
          .toList();
      if (incidentIdsWithPhotos.isNotEmpty) {
        await (_db.delete(_db.incidentPhotos)
              ..where((t) => t.incidentId.isIn(incidentIdsWithPhotos)))
            .go();
      }

      // 1.5. Clean up temporary offline duplicate rows that have the same incidentUUID
      for (final incident in incidents) {
        if (incident.localUUID != null && incident.localUUID!.isNotEmpty) {
          // Find any existing offline record with this UUID that isn't the real backend ID
          final existingLocals = await (_db.select(_db.incidents)
                ..where((t) => t.incidentUUID.equals(incident.localUUID!) & t.backendId.equals(incident.id).not()))
              .get();
              
          for (final local in existingLocals) {
            // Delete the offline relations and the offline incident itself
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

          if (incident.affectedHouseIds != null) {
            for (final houseId in incident.affectedHouseIds!) {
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
        }
      });
    });
    
    dev.log('✅ [SyncRepo] Upserted ${incidents.length} incidents', name: 'SYNC');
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
            createdAt: DateTime.parse(comment.createdAt),
            isSystemMessage: Value(comment.isSystemMessage),
            userId: Value(comment.userId),
            // Имя берём по цепочке сотрудник → жилец → имя в самом
            // сообщении. Раньше сохранялся только author?.fullName, поэтому
            // автор-жилец терялся при записи в локальную БД, и чат, который
            // читает из Drift (а не из API), подписывал его «ID 0».
            authorName: Value(comment.author?.fullName ??
                comment.residentAuthor?.fullName ??
                comment.senderName),
            authorPosition: Value(null),
            authorAvatarUrl: Value(comment.author?.avatarUrl),
            id: comment.id.toString(),
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }

  /// Удаляет комментарий из локальной БД — чтобы он исчез из чата сразу,
  /// не дожидаясь полной пересинхронизации.
  Future<void> deleteComment(int commentId) async {
    await (_db.delete(_db.incidentComments)
          ..where((t) => t.backendId.equals(commentId)))
        .go();
  }

  Stream<List<IncidentComment>> watchComments(int incidentId) {
    return (_db.select(_db.incidentComments)
          ..where((t) => t.incidentId.equals(incidentId))
          ..orderBy([(t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.asc)]))
        .watch()
        .map((rows) {
      return rows.map((row) {
        final uid = row.userId;
        final isStaff = uid != null && uid != 0;
        return IncidentComment(
          id: row.backendId,
          incidentId: row.incidentId ?? 0,
          text: row.commentText,
          createdAt: row.createdAt.toIso8601String(),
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
        );
      }).toList();
    });
  }

  Future<void> upsertIncidentPhotos(int incidentId, List<PhotoInfo> photos) async {
    await _db.batch((batch) {
      for (final photo in photos) {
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
  }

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
      },
    ).watch()
      .transform(_DebounceStreamTransformer(const Duration(milliseconds: 300), leading: true))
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
          // Affected houses mapping (join to get SavedLocation details)
          (_db.select(_db.affectedHouses).join([
            innerJoin(_db.savedLocations, _db.savedLocations.backendId.equalsExp(_db.affectedHouses.savedLocationId)),
          ])..where(_db.affectedHouses.incidentId.isIn(incidentIds))).get(),
        ]);

        final fetchMs = stopwatch.elapsedMilliseconds;
        
        final allPhotos = results[0] as List<IncidentPhotoDb>;
        final allAffectedHouses = results[1] as List<TypedResult>;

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

        final responses = <IncidentResponse>[];
        for (final row in rows) {
          final inc = row.readTable(_db.incidents);
          final bh = row.readTableOrNull(_db.boilerHouses);
          final incidentId = inc.backendId;

          final res = _mapIncidentToResponse(
            inc,
            boilerHouse: bh,
            affectedHousesRows: housesByIncident[incidentId] ?? [],
            photos: photosByIncident[incidentId] ?? [],
          );

          responses.add(res);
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
      },
    ).watch()
      .transform(_DebounceStreamTransformer(const Duration(milliseconds: 100), leading: true))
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
          innerJoin(_db.savedLocations,
              _db.savedLocations.backendId.equalsExp(_db.affectedHouses.savedLocationId)),
        ])
              ..where(_db.affectedHouses.incidentId.equals(inc.backendId)))
            .get();

        return _mapIncidentToResponse(inc,
            boilerHouse: bh,
            affectedHousesRows: affectedHousesRows,
            photos: photos);
      });
  }

  Future<void> saveIncidentOffline({IncidentCreate? create, IncidentUpdate? update}) async {
    final isCreate = create != null;
    final payload = (isCreate ? create.toJson() : update!.toJson());
    
    final localUUID = isCreate ? const Uuid().v4() : update!.id.toString();
    if (isCreate) payload['local_uuid'] = localUUID;

    final tempId = isCreate ? -(DateTime.now().millisecondsSinceEpoch ~/ 1000) : update!.id!;

    await _db.batch((batch) {
      batch.insert(
        _db.incidents,
        IncidentsCompanion.insert(
          backendId: Value(tempId),
          incidentUUID: Value(isCreate ? localUUID : null),
          boilerHouseId: Value(isCreate ? create.boilerHouseId : update!.boilerHouseId),
          type: Value(isCreate ? create.title : update!.title),
          details: Value(isCreate ? create.description : update!.description),
          status: Value(isCreate ? create.status?.name : update!.status?.name),
          severity: Value(int.tryParse(isCreate ? (create.severity ?? '1') : (update!.severity ?? '1')) ?? 1),
          resourceHotWaterStopped: Value((isCreate ? create.resourceHotWaterStopped : update!.resourceHotWaterStopped) == 1),
          resourceHeatingStopped: Value((isCreate ? create.resourceHeatingStopped : update!.resourceHeatingStopped) == 1),
          createdAt: Value(DateTime.now()),
          startedAt: Value(isCreate
              ? (create.startedAt != null ? DateTime.parse(create.startedAt!) : DateTime.now())
              : (update!.startedAt != null ? DateTime.parse(update.startedAt!) : DateTime.now())),
          lastLocalEditAt: Value(DateTime.now()),
          assignedTo: Value(isCreate ? create.assignedTo : update!.assignedTo),
          localPendingAck: const Value(true),
        ),
        mode: InsertMode.insertOrReplace,
      );

      final affectedHouseIds = isCreate ? create.affectedHouseIds : update!.affectedHouseIds;
      if (affectedHouseIds != null) {
        if (!isCreate) {
           (_db.delete(_db.affectedHouses)..where((t) => t.incidentId.equals(tempId))).go();
        }
        for (final houseId in affectedHouseIds) {
          batch.insert(
            _db.affectedHouses,
            AffectedHousesCompanion.insert(
              incidentId: tempId,
              savedLocationId: houseId,
            ),
            mode: InsertMode.insertOrIgnore,
          );
        }
      }
    });

    await enqueueChange(
      entityType: 'incident',
      entityId: isCreate ? tempId : update!.id!,
      actionType: isCreate ? 'create' : 'update',
      payload: payload,
    );
  }

  Future<void> resolveTemporaryId(String entityType, int tempId, int realId) async {
    if (tempId > 0) return;

    await _db.transaction(() async {
      if (entityType == 'incident') {
        await (_db.update(_db.incidents)..where((t) => t.backendId.equals(tempId)))
            .write(IncidentsCompanion(
              backendId: Value(realId),
              localPendingAck: const Value(false),
            ));
            
        await (_db.update(_db.affectedHouses)..where((t) => t.incidentId.equals(tempId)))
            .write(AffectedHousesCompanion(
              incidentId: Value(realId),
            ));
            
        await (_db.update(_db.incidentPhotos)..where((t) => t.incidentId.equals(tempId)))
            .write(IncidentPhotosCompanion(
              incidentId: Value(realId),
            ));
            
        await (_db.update(_db.incidentComments)..where((t) => t.incidentId.equals(tempId)))
            .write(IncidentCommentsCompanion(
              incidentId: Value(realId),
            ));
            
        await (_db.update(_db.pendingChanges)
            ..where((t) => t.entityType.equals(entityType) & t.entityId.equals(tempId)))
            .write(PendingChangesCompanion(
              entityId: Value(realId),
            ));
      }
    });
  }

  Future<void> upsertBoilerHouses(List<BoilerHouseResponse> boilerHouses) async {
    await _db.batch((batch) {
      for (final bh in boilerHouses) {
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
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }


  Stream<List<BoilerHouseResponse>> watchAllBoilerHouses() {
    return _db.select(_db.boilerHouses).watch()
      .transform(_DebounceStreamTransformer(const Duration(milliseconds: 500), leading: true))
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
    await (_db.delete(_db.affectedHouses)).go();
    await (_db.delete(_db.housePhotos)).go();
    await _db.delete(_db.savedLocations).go();
    logDebug('🗑️ [SyncRepo] Cleared cached saved locations');
  }

  /// Полная очистка кэша домов и котельных для принудительной пересинхронизации
  Future<void> clearAllCachedData() async {
    await _db.transaction(() async {
      await _db.delete(_db.savedLocations).go();
      await _db.delete(_db.boilerHouses).go();
    });
    logDebug('🗑️ [SyncRepo] Cleared all cached locations and boiler houses');
  }

  Future<void> upsertSavedLocations(List<SavedLocationResponse> locations) async {
    if (locations.isEmpty) return;
    final backendIds = locations.where((l) => l.id > 0).map((l) => l.id).toList();
    
    await _db.transaction(() async {
      // Батчим DELETE по 500 — SQLite лимит 999 переменных
      for (var i = 0; i < backendIds.length; i += 500) {
        final chunk = backendIds.sublist(i, (i + 500).clamp(0, backendIds.length));
        await (_db.delete(_db.savedLocations)
          ..where((t) => t.backendId.isIn(chunk)))
          .go();
      }

      await _db.batch((batch) {
        for (final loc in locations) {
          batch.insert(
            _db.savedLocations,
            SavedLocationsCompanion.insert(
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
              updatedAt: Value(loc.updatedAt != null ? DateTime.parse(loc.updatedAt!) : null),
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
            ),
          );

          if (loc.accounts != null) {
            for (final acc in loc.accounts!) {
              batch.insert(
                _db.myAccounts,
                MyAccountsCompanion.insert(
                  accountNumber: Value(acc.accountNumber),
                  address: Value(acc.address),
                  area: Value(acc.area),
                  closeDate: Value(acc.closeDate != null ? DateTime.parse(acc.closeDate!) : null),
                  email: Value(acc.email),
                  fio: Value(acc.fio),
                  jkuIdentifier: Value(acc.jkuIdentifier),
                  locationUUID: acc.locationUUID ?? loc.locationUUID ?? '',
                  openDate: Value(acc.openDate != null ? DateTime.parse(acc.openDate!) : null),
                  phone: Value(acc.phone),
                  serviceType: Value(acc.serviceType),
                  status: Value(acc.status),
                  // Поля ГИС лицевого счёта — та же причина.
                  backendId: Value(acc.id),
                  locationId: Value(acc.locationId),
                  cadastralNumber: Value(acc.cadastralNumber),
                  roomsCount: Value(acc.roomsCount),
                  gisEls: Value(acc.gisEls),
                  gisAccountType: Value(acc.gisAccountType),
                  gisIsTenant: Value(acc.gisIsTenant),
                  gisIsSplit: Value(acc.gisIsSplit),
                  gisLastName: Value(acc.gisLastName),
                  gisFirstName: Value(acc.gisFirstName),
                  gisMiddleName: Value(acc.gisMiddleName),
                  gisSnils: Value(acc.gisSnils),
                  gisDocType: Value(acc.gisDocType),
                  gisDocNumber: Value(acc.gisDocNumber),
                  gisDocSeries: Value(acc.gisDocSeries),
                  gisDocDate: Value(acc.gisDocDate),
                  gisOgrn: Value(acc.gisOgrn),
                  gisNza: Value(acc.gisNza),
                  gisKpp: Value(acc.gisKpp),
                  livingArea: Value(acc.livingArea),
                  heatedArea: Value(acc.heatedArea),
                  residentsCount: Value(acc.residentsCount),
                  gisPremisesType: Value(acc.gisPremisesType),
                  gisPremisesNumber: Value(acc.gisPremisesNumber),
                  gisRoomNumber: Value(acc.gisRoomNumber),
                  gisPaymentShare: Value(acc.gisPaymentShare),
                  gisPremisesCharacteristic:
                      Value(acc.gisPremisesCharacteristic),
                  gisEntranceNumber: Value(acc.gisEntranceNumber),
                  gisCommonProperty: Value(acc.gisCommonProperty),
                  gisConfirmed: Value(acc.gisConfirmed),
                  gisStatus: Value(acc.gisStatus),
                ),
                mode: InsertMode.insertOrReplace,
              );
            }
          }

          if (loc.photos != null) {
            for (final photo in loc.photos!) {
              batch.insert(
                _db.housePhotos,
                HousePhotosCompanion.insert(
                  backendId: Value(photo.id),
                  url: Value(photo.url),
                  thumbnailUrl: Value(photo.thumbnailUrl),
                  createdAt: DateTime.parse(photo.createdAt ?? DateTime.now().toIso8601String()),
                  // url не nullable — `?.` и fallback были недостижимы.
                  // Пустая строка даёт '' у .last, поэтому подстраховка остаётся.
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
    });
  }

  Future<void> deduplicateSavedLocations() async {
    final allLocs = await _db.select(_db.savedLocations).get();
    final seen = <int>{};
    final toDelete = <int>[];

    for (final loc in allLocs) {
      final bid = loc.backendId;
      if (bid == null || bid == 0) continue;
      if (seen.contains(bid)) {
        toDelete.add(loc.id);
      } else {
        seen.add(bid);
      }
    }

    if (toDelete.isNotEmpty) {
      await (_db.delete(_db.savedLocations)..where((t) => t.id.isIn(toDelete))).go();
    }
  }

  Stream<List<SavedLocationResponse>> watchAllLocations() {
    final query = _db.select(_db.savedLocations).join([
      leftOuterJoin(_db.housePhotos, _db.housePhotos.houseId.equalsExp(_db.savedLocations.backendId)),
    ]);

    return query.watch()
      .transform(_DebounceStreamTransformer(const Duration(milliseconds: 500), leading: true))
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

  Future<void> enqueueChange({
    required String entityType,
    int? entityId,
    required String actionType,
    required Map<String, dynamic> payload,
    int priority = 1,
  }) async {
    await _db.into(_db.pendingChanges).insert(
          PendingChangesCompanion.insert(
            entityType: entityType,
            entityId: Value(entityId ?? 0),
            actionType: actionType,
            payload: Value(Uint8List.fromList(utf8.encode(jsonEncode(payload)))),
            priority: Value(priority),
            syncStatus: const Value('pending'),
            createdAt: DateTime.now(),
          ),
        );
  }

  Future<List<PendingChangeDb>> getPendingChanges() {
    return (_db.select(_db.pendingChanges)
          ..where((t) => t.syncStatus.equals('pending'))
          ..orderBy([
            (t) => OrderingTerm(expression: t.priority, mode: OrderingMode.asc),
            (t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.asc),
          ]))
        .get();
  }

  Future<void> updatePendingStatus(int id, String status, {int? retryCount}) async {
    await (_db.update(_db.pendingChanges)..where((t) => t.id.equals(id))).write(
      PendingChangesCompanion(
        syncStatus: Value(status),
        retryCount: retryCount != null ? Value(retryCount) : const Value.absent(),
      ),
    );
  }

  Future<int?> getSyncCursor(String key) async {
    final row = await (_db.select(_db.syncMetadata)
          ..where((t) => t.syncKey.equals(key)))
        .getSingleOrNull();
    return row?.lastActionId;
  }

  Future<void> updateSyncCursor(String key, int actionId) async {
    await _db.into(_db.syncMetadata).insertOnConflictUpdate(
      SyncMetadataCompanion.insert(
        syncKey: key,
        lastActionId: Value(actionId),
        lastQueriedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> deleteIncident(int backendId) async {
    await (_db.delete(_db.affectedHouses)..where((t) => t.incidentId.equals(backendId))).go();
    await (_db.delete(_db.incidentPhotos)..where((t) => t.incidentId.equals(backendId))).go();
    await (_db.delete(_db.incidents)..where((t) => t.backendId.equals(backendId))).go();
  }

  /// Remove local incidents that no longer exist on the server.
  /// Called after a full GET /incidents/ refresh to reconcile stale data.
  Future<void> reconcileIncidents(List<int> serverIncidentIds) async {
    if (serverIncidentIds.isEmpty) return;

    final localIncidents = await _db.select(_db.incidents).get();
    final serverIdSet = serverIncidentIds.toSet();

    final toDelete = localIncidents
        .where((inc) => inc.backendId > 0 && !serverIdSet.contains(inc.backendId))
        .map((inc) => inc.backendId)
        .toList();

    if (toDelete.isEmpty) return;

    await _db.transaction(() async {
      for (final id in toDelete) {
        await (_db.delete(_db.affectedHouses)..where((t) => t.incidentId.equals(id))).go();
        await (_db.delete(_db.incidentPhotos)..where((t) => t.incidentId.equals(id))).go();
        await (_db.delete(_db.incidents)..where((t) => t.backendId.equals(id))).go();
      }
    });

    dev.log('🗑️ [SyncRepo] Reconciled: removed ${toDelete.length} stale incidents', name: 'SYNC');
  }

  /// Remove local boiler houses that no longer exist on the server.
  /// Called after a full GET /boiler-houses/ refresh to reconcile stale data.
  Future<void> reconcileBoilerHouses(List<int> serverIds) async {
    if (serverIds.isEmpty) return;

    final local = await _db.select(_db.boilerHouses).get();
    final serverIdSet = serverIds.toSet();

    final toDelete = local
        .where((bh) => bh.backendId > 0 && !serverIdSet.contains(bh.backendId))
        .map((bh) => bh.backendId)
        .toList();

    if (toDelete.isEmpty) return;

    await _db.transaction(() async {
      for (final id in toDelete) {
        await deleteBoilerHouseCascade(id);
      }
    });

    dev.log('🗑️ [SyncRepo] Reconciled: removed ${toDelete.length} stale boiler houses', name: 'SYNC');
  }

  /// Remove local saved locations that no longer exist on the server.
  /// Called after a full GET /locations/ refresh to reconcile stale data.
  Future<void> reconcileSavedLocations(List<int> serverIds) async {
    if (serverIds.isEmpty) return;

    final local = await _db.select(_db.savedLocations).get();
    final serverIdSet = serverIds.toSet();

    final toDelete = local
        .where((loc) => (loc.backendId ?? 0) > 0 && !serverIdSet.contains(loc.backendId))
        .map((loc) => loc.backendId!)
        .toList();

    if (toDelete.isEmpty) return;

    await _db.transaction(() async {
      for (final id in toDelete) {
        await deleteSavedLocation(id);
      }
    });

    dev.log('🗑️ [SyncRepo] Reconciled: removed ${toDelete.length} stale saved locations', name: 'SYNC');
  }

  Future<void> deleteBoilerHouse(int backendId) async {
    await (_db.delete(_db.boilerHouses)..where((t) => t.backendId.equals(backendId))).go();
  }

  /// Каскадное удаление котельной: удаляет связанные дома, инциденты и саму котельную.
  /// Зеркалит CASCADE delete на уровне PostgreSQL в бэкенде.
  Future<void> deleteBoilerHouseCascade(int boilerHouseBackendId) async {
    await _db.transaction(() async {
      // 1. Найти и удалить все дома этой котельной
      final locations = await (_db.select(_db.savedLocations)
        ..where((t) => t.boilerHouseId.equals(boilerHouseBackendId))).get();
      for (final loc in locations) {
        final locId = loc.backendId ?? 0;
        if (locId > 0) {
          await deleteSavedLocation(locId);
        }
      }

      // 2. Найти и удалить все инциденты этой котельной
      final incidents = await (_db.select(_db.incidents)
        ..where((t) => t.boilerHouseId.equals(boilerHouseBackendId))).get();
      for (final inc in incidents) {
        await deleteIncident(inc.backendId);
      }

      // 3. Удалить саму котельную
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
  }) {
    final baseUrlPrefix = AppConstants.baseUrl.split('/api/v1')[0];

    return IncidentResponse(
      id: incident.backendId,
      boilerHouseId: incident.boilerHouseId,
      title: incident.type,
      description: incident.details,
      status: IncidentStatus.fromAny(incident.status),
      severity: incident.severity?.toString() ?? '1',
      resourceHotWaterStopped: (incident.resourceHotWaterStopped == true) ? 1 : 0,
      resourceHeatingStopped: (incident.resourceHeatingStopped == true) ? 1 : 0,
      createdAt: incident.createdAt?.toIso8601String(),
      updatedAt: incident.lastServerUpdateAt?.toIso8601String(),
      resolvedAt: incident.resolvedAt?.toIso8601String(),
      startedAt: incident.startedAt?.toIso8601String(),
      finishedAt: incident.finishedAt?.toIso8601String(),
      autoResolveOnFinish: incident.autoResolveOnFinish ?? false,
      localUUID: incident.incidentUUID,
      localPendingAck: incident.localPendingAck,
      assignedTo: incident.assignedTo,
      affectedHouseIds: affectedHousesRows.map((r) => r.readTable(_db.affectedHouses).savedLocationId).toList(),
      affectedHouseDetails: affectedHousesRows.map((r) => AffectedHouseDetail(
        savedLocationId: r.readTable(_db.affectedHouses).savedLocationId,
        residentsCount: r.readTable(_db.savedLocations).residentsCount,
        savedLocation: _mapSavedLocationToInfo(r.readTable(_db.savedLocations)),
      )).toList(),
      boilerHouse: boilerHouse != null ? _mapBoilerHouseToSummary(boilerHouse) : null,
      photos: photos.map((p) {
        final url = (p.url != null && p.url!.isNotEmpty) ? p.url! : '';
        final thumb = (p.thumbnailUrl != null && p.thumbnailUrl!.isNotEmpty) ? p.thumbnailUrl : null;
        final fullUrl = url.isEmpty ? '' : (url.startsWith('http') ? url : '$baseUrlPrefix$url');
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
      gisDueDate: incident.gisDueDate,
      gisCollective: incident.gisCollective,
      gisAnswerText: incident.gisAnswerText,
      gisAnswerExecutorGuid: incident.gisAnswerExecutorGuid,
      gisAnswerExecutorName: incident.gisAnswerExecutorName,
      gisAnswerMarkDone: incident.gisAnswerMarkDone,
      gisAnswerAutoSend: incident.gisAnswerAutoSend,
      gisAnswerAt: incident.gisAnswerAt,
    );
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
    return BoilerHouseResponse(
      id: bh.backendId,
      address: bh.name ?? '',
      latitude: bh.latitude ?? 0.0,
      longitude: bh.longitude ?? 0.0,
      siteNumber: bh.siteNumber,
      siteManager: bh.siteManager,
      siteManagerId: bh.siteManagerId,
      boilerHouseUUID: bh.boilerHouseUUID,
      createdAt: bh.updatedAt?.toIso8601String() ?? DateTime.now().toIso8601String(),
      updatedAt: bh.updatedAt?.toIso8601String(),
      totalBoilersCount: bh.totalBoilersCount,
    );
  }


  SavedLocationResponse _mapLocationToResponse(SavedLocationDb loc, {List<HousePhotoDb>? photos}) {
    final baseUrlPrefix = AppConstants.baseUrl.split('/api/v1')[0];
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
      createdAt: loc.updatedAt?.toIso8601String() ?? DateTime.now().toIso8601String(),
      updatedAt: loc.updatedAt?.toIso8601String(),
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
      severity: Value(int.tryParse(incident.severity ?? '1') ?? 1),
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
      gisDueDate: Value(incident.gisDueDate),
      gisCollective: Value(incident.gisCollective),
      gisAnswerText: Value(incident.gisAnswerText),
      gisAnswerExecutorGuid: Value(incident.gisAnswerExecutorGuid),
      gisAnswerExecutorName: Value(incident.gisAnswerExecutorName),
      gisAnswerMarkDone: Value(incident.gisAnswerMarkDone),
      gisAnswerAutoSend: Value(incident.gisAnswerAutoSend),
      gisAnswerAt: Value(incident.gisAnswerAt),
    );
  }
}


class _DebounceStreamTransformer<T> extends StreamTransformerBase<T, T> {
  final Duration duration;
  final bool leading;
  
  _DebounceStreamTransformer(this.duration, {this.leading = false});

  @override
  Stream<T> bind(Stream<T> stream) {
    Timer? timer;
    StreamController<T>? controller;
    StreamSubscription<T>? subscription;
    bool isFirstEvent = true;

    controller = StreamController<T>(
      onListen: () {
        subscription = stream.listen((event) {
          if (leading && isFirstEvent) {
            isFirstEvent = false;
            if (controller != null && !controller.isClosed) {
              controller.add(event);
            }
            return;
          }
          isFirstEvent = false;
          timer?.cancel();
          timer = Timer(duration, () {
            if (controller != null && !controller.isClosed) {
              controller.add(event);
            }
          });
        });
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        subscription?.cancel();
        timer?.cancel();
      },
    );

    return controller.stream;
  }
}
