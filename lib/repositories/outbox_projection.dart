part of 'offline_outbox_repository.dart';

/// Only ID fields and whole URL segments may refer to a local parent.
/// Amounts, temperatures, deltas and free-form notes can also be negative.
bool _isId(String key) =>
    key == 'id' || key.endsWith('_id') || key.endsWith('_ids');

Object? _mapIds(Object? value, int Function(int) map, {String key = ''}) {
  if (value is Map) {
    return <String, dynamic>{
      for (final entry in value.entries)
        entry.key as String: _mapIds(
          entry.value,
          map,
          key: entry.key as String,
        ),
    };
  }
  if (value is List) {
    return [for (final item in value) _mapIds(item, map, key: key)];
  }
  if (_isId(key)) {
    final id = int.tryParse('$value');
    if (id != null && id < 0) return value is String ? '${map(id)}' : map(id);
  }
  return value;
}

Set<int> unresolvedOutboxIds(String endpoint, Map<String, dynamic> payload) {
  final result = <int>{};
  for (final segment in endpoint.split('/')) {
    final id = int.tryParse(segment);
    if (id != null && id < 0) result.add(id);
  }
  void collect(Object? data) {
    _mapIds(data, (id) {
      result.add(id);
      return id;
    });
  }

  if (payload.containsKey('projection')) {
    collect(payload['body']);
    collect(payload['query']);
  } else {
    collect(payload);
  }
  if (payload['multipart'] case final Map form) {
    for (final pair in form['fields'] as List) {
      collect({pair[0]: pair[1]});
    }
  }
  return result;
}

OfflineRecord _record(String collection, int id, Map<String, dynamic> data) =>
    OfflineRecord(
      '$id',
      data,
      parentId: OfflineCacheStore.parentFor(collection, data),
    );

extension OutboxProjection on OfflineOutboxRepository {
  Future<void> writePayload(int id, Map<String, dynamic> payload) async {
    await (_db.update(_db.offlineOutbox)..where((t) => t.id.equals(id))).write(
      OfflineOutboxCompanion(payloadJson: Value(jsonEncode(payload))),
    );
  }

  /// Called inside the transaction that accepts an ID from the server.
  /// Update queued requests and the corresponding cached child projections.
  Future<void> resolveOutboxId(
    int localId,
    int realId, {
    int? except,
    int? userId,
    int? organizationId,
  }) async {
    if (realId <= 0 || localId >= 0) return;
    final q = _db.select(_db.offlineOutbox)
      ..where((t) => t.status.isNotValue(OutboxStatus.synced));
    if (userId != null) q.where((t) => t.userId.equals(userId));
    if (organizationId != null) {
      q.where((t) => t.organizationId.equals(organizationId));
    }
    final store = OfflineCacheStore(_db);
    for (final row in await q.get()) {
      if (row.id == except) continue;
      if (row.docId != localId &&
          !row.endpoint.contains('$localId') &&
          !row.payloadJson.contains('$localId')) {
        continue;
      }
      final endpoint = row.endpoint
          .split('/')
          .map((part) => part == '$localId' ? '$realId' : part)
          .join('/');
      final payload =
          _mapIds(
                OfflineOutboxRepository.decodePayload(row),
                (id) => id == localId ? realId : id,
              )
              as Map<String, dynamic>;
      if (payload['multipart'] case final Map form) {
        for (final pair in form['fields'] as List) {
          if (_isId(pair[0] as String) && pair[1] == '$localId') {
            pair[1] = '$realId';
          }
        }
      }
      final docId = row.docId == localId ? realId : row.docId;
      if (row.docId != null &&
          OutboxOperationType.isMutation(row.operationType)) {
        final collection = row.operationType.substring('mutation:'.length);
        final cached = await store.getRecord(collection, '${row.docId}');
        if (cached != null) {
          if (docId != row.docId) {
            await store.deleteRecord(collection, '${row.docId}');
          }
          final value =
              _mapIds(cached, (id) => id == localId ? realId : id)
                  as Map<String, dynamic>;
          await store.putRecords(collection, [
            _record(collection, docId!, value),
          ]);
        }
      }
      await (_db.update(
        _db.offlineOutbox,
      )..where((t) => t.id.equals(row.id))).write(
        OfflineOutboxCompanion(
          endpoint: Value(endpoint),
          docId: Value(docId),
          payloadJson: Value(jsonEncode(payload)),
        ),
      );
    }
  }

  Future<List<OfflineOutboxDb>> _related(OfflineOutboxDb row) async {
    return (_db.select(_db.offlineOutbox)
          ..where(
            (t) =>
                t.operationType.equals(row.operationType) &
                t.organizationId.equals(row.organizationId) &
                t.userId.equals(row.userId) &
                t.docId.equals(row.docId!) &
                t.status.isNotValue(OutboxStatus.synced),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.id)]))
        .get();
  }

  Future<List<OfflineOutboxDb>> _cashierSequence(OfflineOutboxDb row) async {
    if (row.docId == null) return [];
    return (_db.select(_db.offlineOutbox)
          ..where(
            (t) =>
                t.operationType.like('cashier_%') &
                t.organizationId.equals(row.organizationId) &
                t.userId.equals(row.userId) &
                t.docId.equals(row.docId!) &
                t.status.isNotValue(OutboxStatus.synced),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.id)]))
        .get();
  }

  // Only advance the version seen by this cashier, never a newer version
  // from another device or a payment document belonging to another actor.
  Future<void> rebaseCashier(
    OfflineOutboxDb row,
    String from,
    String to,
  ) async {
    for (final successor in await _cashierSequence(row)) {
      if (successor.id <= row.id || successor.status != OutboxStatus.pending) {
        continue;
      }
      final data = OfflineOutboxRepository.decodePayload(successor);
      if (data['_cashier_version'] != from) continue;
      data['_cashier_version'] = to;
      await writePayload(successor.id, data);
    }
  }

  Future<bool> isBlocked(OfflineOutboxDb row) async {
    final payload = OfflineOutboxRepository.decodePayload(row);
    if (unresolvedOutboxIds(row.endpoint, payload).isNotEmpty) return true;
    if (OutboxOperationType.isCashierOperation(row.operationType) &&
        payload['_cashier_version'] != null) {
      return (await _cashierSequence(row)).any((other) => other.id < row.id);
    }
    if (!OutboxOperationType.isMutation(row.operationType) ||
        row.docId == null) {
      return false;
    }
    return (await _related(row)).any((other) => other.id < row.id);
  }

  /// Reconcile a confirmed write with local data and rebase the immediate
  /// successor. Never replace a later unsent edit with an earlier response.
  Future<void> acceptMutation(
    OfflineOutboxDb row,
    dynamic data,
  ) => transaction(() async {
    final payload = OfflineOutboxRepository.decodePayload(row);
    final collection = row.operationType.substring('mutation:'.length);
    final store = OfflineCacheStore(_db);
    final id = row.docId!;
    final response = data is Map
        ? Map<String, dynamic>.from(data)
        : <String, dynamic>{};
    final wrapped = response['completed_task'] ?? response['meter'];
    final server = wrapped is Map
        ? Map<String, dynamic>.from(wrapped)
        : response;
    if (collection == OfflineCollections.maintenanceTask &&
        response['next_task'] is Map) {
      final next = response['next_task'] as Map;
      final nextId = next['id'];
      if (nextId is int) {
        await store.putRecords(collection, [
          _record(collection, nextId, Map<String, dynamic>.from(next)),
        ]);
      }
    }
    final create = payload['create'] == true;
    final realId = create ? int.tryParse('${server['id']}') : id;
    if (realId == null || (create && realId <= 0)) {
      throw const FormatException('Сервер не вернул номер созданной записи');
    }
    final later = (await _related(
      row,
    )).where((other) => other.id > row.id).toList();
    if (create) {
      if (later.isEmpty) await store.deleteRecord(collection, '$id');
      await resolveOutboxId(
        id,
        realId,
        except: row.id,
        userId: row.userId,
        organizationId: row.organizationId,
      );
    }
    final confirmed = <String, dynamic>{
      ...?payload['projection'] as Map<String, dynamic>?,
      if (create) 'id': realId,
      ...server,
    }..remove('_local_pending');
    // A CRUD acknowledgement may also carry the version for the next edit.
    if (server.keys.every(const {'id', 'status', 'updated_at'}.contains) &&
        const {'created', 'updated'}.contains(server['status'])) {
      confirmed.remove('status');
      if (payload['projection']?['status'] != null) {
        confirmed['status'] = payload['projection']['status'];
      }
    }
    final photos = BuildingPhotoProjection.handles(collection)
        ? BuildingPhotoProjection(_db, collection)
        : null;
    if (photos != null && create) await photos.write(id, null);
    if (later.isNotEmpty) {
      final next = (await getById(later.first.id))!;
      final pending = OfflineOutboxRepository.decodePayload(next)
        ..['previous'] = confirmed
        ..['version'] = server['updated_at'];
      await writePayload(next.id, pending);
    } else if (photos != null) {
      await photos.write(realId, payload['delete'] == true ? null : confirmed);
    } else if (payload['delete'] == true) {
      await store.deleteRecord(collection, '$realId');
    } else if (payload['gis_group'] == true) {
      for (final item in await store.getRecords(collection)) {
        if (item['owner_id'] == confirmed['owner_id'] &&
            item['owner_type'] == confirmed['owner_type'] &&
            item['group_key'] == confirmed['group_key']) {
          await store.deleteRecord(collection, '${item['id']}');
        }
      }
      await store.putRecords(collection, [
        for (final item in (server['params'] as List? ?? []).whereType<Map>())
          if (item['id'] is int)
            _record(
              collection,
              item['id'] as int,
              Map<String, dynamic>.from(item),
            ),
      ]);
    } else if (payload['work_list'] == true) {
      await store.deleteRecord(collection, '$realId');
      final parent = confirmed['location_id'] as int;
      final old = await store.getRecords(collection, parentId: parent);
      for (final item in old) {
        if (item['year'] == confirmed['year'] &&
            item['month'] == confirmed['month']) {
          await store.deleteRecord(collection, '${item['id']}');
        }
      }
      await store.putRecords(collection, [
        for (final item in (server['items'] as List? ?? []).whereType<Map>())
          if (item['id'] is int)
            OfflineRecord('${item['id']}', {
              'location_id': parent,
              'year': ?confirmed['year'],
              'month': ?confirmed['month'],
              ...item.cast<String, dynamic>(),
            }, parentId: parent),
      ]);
    } else {
      await store.putRecords(collection, [
        _record(collection, realId, confirmed),
      ]);
    }
    await staging.discard(payload);
    await markSynced(row.id);
  });

  Future<void> undoProjection(OfflineOutboxDb row) async {
    final payload = OfflineOutboxRepository.decodePayload(row);
    final collection = row.operationType.substring('mutation:'.length);
    final store = OfflineCacheStore(_db);
    final successors = (await _related(
      row,
    )).where((other) => other.id > row.id);
    if (successors.isNotEmpty) {
      throw StateError('Сначала отмените более поздние изменения этой записи');
    }
    if (payload['create'] == true) {
      final rows = await getUnsyncedForOrganization(
        row.organizationId,
        userId: row.userId,
      );
      if (rows.any(
        (r) =>
            r.id != row.id &&
            unresolvedOutboxIds(
              r.endpoint,
              OfflineOutboxRepository.decodePayload(r),
            ).contains(row.docId),
      )) {
        throw StateError('Сначала отмените операции, связанные с этой записью');
      }
    }
    var previous = payload['previous'] as Map<String, dynamic>?;
    final conflict = payload['_server_conflict'];
    if (conflict is Map && conflict['code'] == 'conflict') {
      final current = conflict['current_entity'];
      // Discarding the local edit should reveal the server's newer copy.
      // Retain read-only display fields absent from the conflict response.
      if (current is Map &&
          current['id'] == row.docId &&
          (current['organization_id'] == null ||
              current['organization_id'] == row.organizationId)) {
        previous = {
          ...?previous,
          ...Map<String, dynamic>.from(current),
          'updated_at': ?conflict['updated_at'],
        }..remove('_local_pending');
      }
    }
    if (BuildingPhotoProjection.handles(collection)) {
      await BuildingPhotoProjection(
        _db,
        collection,
      ).write(row.docId!, previous);
    } else if (previous == null) {
      await store.deleteRecord(collection, '${row.docId}');
    } else {
      await store.putRecords(collection, [
        _record(collection, row.docId!, previous),
      ]);
    }
  }
}
