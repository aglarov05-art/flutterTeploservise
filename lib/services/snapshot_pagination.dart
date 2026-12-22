import 'package:dio/dio.dart';

import '../models/location_models.dart';
import 'offline_cache_interceptor.dart';
import 'tenant_service.dart';

/// after_id has priority on current servers. Older servers ignore it and
/// honour skip, so fallback does not require a duplicate first-page request.
class SnapshotCursor {
  int limit;
  final bool company;
  int? _afterId = 0;
  int _skip = 0;

  SnapshotCursor({this.limit = 500, this.company = false});

  Map<String, int> get parameters => {
    'after_id': ?_afterId,
    'skip': _skip,
    'limit': limit,
  };

  /// Reject ambiguous snapshots before they can trigger reconciliation.
  bool advance(List<dynamic> rows) {
    if (rows.length > limit) {
      throw const FormatException('Oversized snapshot page');
    }
    for (final row in rows) {
      if (row is! Map) throw const FormatException('Invalid snapshot row');
      // Companies keep their public UUID. Pre-cursor servers return no
      // cursor_id, in which case subsequent pages use only skip and limit.
      if (company && !row.containsKey('cursor_id')) {
        if (_afterId == 0) _afterId = null;
        if (_afterId == null) continue;
      }
      final id = row[company ? 'cursor_id' : 'id'];
      if (id is! int || _afterId == null || id <= _afterId!) {
        throw const FormatException('Invalid or unordered snapshot cursor');
      }
      _afterId = id;
    }
    _skip += rows.length;
    return rows.length == limit;
  }
}

Future<List<T>> readServerSnapshot<T>(
  Dio dio,
  String path, {
  required void Function() checkCurrent,
  required T Function(Map<String, dynamic>) decode,
  Map<String, dynamic> query = const {},
  int limit = 500,
}) async {
  final session = TenantService.sessionGeneration;
  final cursor = SnapshotCursor(limit: limit);
  final result = <T>[];
  while (true) {
    final response = await dio.get(
      path,
      queryParameters: {...query, ...cursor.parameters},
      // A local page cannot authorize reconciliation (including deletes).
      // Use the normal network deadline, not the short interactive fallback.
      options: Options(extra: const {offlineNoStoreExtraKey: true}),
    );
    if (session != TenantService.sessionGeneration) {
      throw StateError('Session changed during snapshot');
    }
    checkCurrent();
    if (response.extra[offlineCacheExtraKey] == true) {
      throw StateError('Offline page is not an authoritative snapshot');
    }
    final page = response.data as List;
    final more = cursor.advance(page);
    result.addAll(page.cast<Map<String, dynamic>>().map(decode));
    if (!more) return result;
  }
}

/// Pickers can read a complete directory from Drift, but must never combine
/// local pages (sorted by display name) with ID-ordered server pages. Unlike
/// readServerSnapshot, this result must not be used for reconciliation.
Future<List<Map<String, dynamic>>> readDirectoryRows(
  Dio dio,
  String path, {
  bool Function()? isCurrent,
  void Function()? onOffline,
  bool assignedOnly = false,
  int? boilerHouseId,
  HouseBuildingKind? houseKind,
  String? query,
  int pageSize = 500,
}) async {
  final session = TenantService.sessionGeneration;
  final company = path == '/management-companies/';
  // Ranked search results are not monotone by id. Do not mix the
  // relevance-ordered first page with an ID-ordered continuation.
  final ranked = path == '/locations/' && query?.trim().isNotEmpty == true;
  final cursor = SnapshotCursor(company: company, limit: pageSize);
  final result = <Map<String, dynamic>>[];
  final ids = <Object>{};
  bool? offline;
  while (true) {
    final response = await dio.get(
      path,
      queryParameters: {
        if (path == '/locations/') ...{
          'off_balance': 'exclude', 'directory': true,
          'boiler_house_id': ?boilerHouseId,
          'gis_house_kind': ?houseKind?.filterCode,
          if (ranked) 'q': query!.trim(),
        },
        if (path == '/locations/' && assignedOnly) 'assigned_only': true,
        if (offline == true || ranked) ...{
          'skip': result.length,
          'limit': cursor.limit,
        } else
          ...cursor.parameters,
      },
      options: company ? Options(extra: {deferSnapshotSaveKey: true}) : null,
    );
    if (TenantService.sessionGeneration != session ||
        isCurrent?.call() == false) {
      throw StateError('Stale directory request');
    }
    final cached = response.extra[offlineCacheExtraKey] == true;
    if (offline != null && cached != offline) {
      throw StateError('Directory source changed during pagination');
    }
    offline = cached;
    final data = response.data;
    final page =
        (data is Map
                ? data['items'] ?? data['locations'] ?? data['boiler_houses']
                : data)
            as List;
    // The company resolver returns the entire local directory in one batch.
    if (ranked && page.length > cursor.limit) {
      throw const FormatException('Oversized house search page');
    }
    final more = cached || ranked
        ? !company && page.length == cursor.limit
        : cursor.advance(page);
    for (final item in page.cast<Map>()) {
      if (houseKind != null && HouseBuildingKind.fromGis(item['gis_house_kind']) != houseKind) {
        throw const FormatException('Unexpected house type in directory');
      }
      final id = item['id'];
      if (id == null || id == '' || !ids.add(id)) {
        throw const FormatException('Missing or repeated directory id');
      }
      result.add(Map<String, dynamic>.from(item));
    }
    // Older servers only accept up to 1000 full cards. Only increase
    // the cursor window after the server returned the compact directory.
    if (path == '/locations/' && more && result.length >= 5000 &&
        cursor.limit == 500 && (cached || !page.first.containsKey('latitude'))) {
      cursor.limit = 2500;
    }
    if (!more) {
      if (cached) onOffline?.call();
      return result;
    }
  }
}
