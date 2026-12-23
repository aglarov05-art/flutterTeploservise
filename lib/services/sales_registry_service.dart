import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import 'pulse_query_export.dart';
import 'realtime_transport.dart' show httpOnlyExtraKey;
import 'retry_interceptor.dart';

final salesRegistryServiceProvider = Provider(
  (ref) => SalesRegistryService(ref.watch(dioProvider)),
);

enum SalesEntity { houses, premises }

enum SalesScope { all, missing }

class RegistrySource {
  RegistrySource.fromJson(Map<String, dynamic> json)
    : id = json['id'] as String,
      name = json['name'] as String,
      houses = json['houses'] as int,
      premises = json['premises'] as int?,
      missingHouses = json['missing_houses'] as int,
      missingPremises = json['missing_premises'] as int? {
    if (id.isEmpty || name.trim().isEmpty) throw const FormatException();
  }

  final String id;
  final String name;
  final int houses;
  final int? premises;
  final int missingHouses;
  final int? missingPremises;

  bool hasMissing(SalesEntity entity) => entity == SalesEntity.houses
      ? missingHouses > 0
      : (missingPremises ?? 0) > 0;
}

class SalesFilter {
  const SalesFilter({
    required this.sourceId,
    required this.entity,
    required this.scope,
    required this.search,
  });

  final String sourceId;
  final SalesEntity entity;
  final SalesScope scope;
  final String search;

  Map<String, Object> toJson() => {
    'source_id': sourceId,
    'entity': entity.name,
    'scope': scope.name,
    'search': search.trim(),
  };
}

class SalesRow {
  SalesRow.fromJson(Map<String, dynamic> json)
    : id = json['id'] as int,
      houseId = json['house_id'] as int,
      address = json['address'] as String,
      number = json['number'] as String?,
      missing = json['missing'] as bool,
      notes = json['notes'] as String? ?? '',
      details = Map<String, String>.from(json['details'] as Map);

  final int id;
  final int houseId;
  final String address;
  final String? number;
  final bool missing;
  final String notes;
  final Map<String, String> details;
}

typedef SalesPage = ({int total, List<SalesRow> rows});

class SalesRegistryService {
  const SalesRegistryService(this._dio);
  final Dio _dio;

  static const _path = '/ai-reports/sales-registry';
  static const pageSize = 50;

  // Запросы только читают данные текущей организации. При обрыве связи
  // их нельзя ставить в очередь на отправку или подменять локальным кэшем.
  Options _options({bool export = false}) => Options(
    responseType: export ? ResponseType.bytes : ResponseType.json,
    receiveTimeout: export
        ? const Duration(minutes: 5)
        : const Duration(seconds: 45),
    headers: const {'Cache-Control': 'no-store'},
    extra: const {
      offlineBypassExtraKey: true,
      offlineNoStoreExtraKey: true,
      offlineSkipFallbackExtraKey: true,
      retrySkipExtraKey: true,
      httpOnlyExtraKey: true,
    },
  );

  Future<List<RegistrySource>> sources(CancelToken token) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '$_path/sources',
      data: const <String, Object>{},
      options: _options(),
      cancelToken: token,
    );
    return (response.data!['sources'] as List)
        .cast<Map<String, dynamic>>()
        .map(RegistrySource.fromJson)
        .toList(growable: false);
  }

  Future<SalesPage> read(
    SalesFilter filter,
    int offset,
    CancelToken token,
  ) async {
    final response = await _dio.post<Map<String, dynamic>>(
      _path,
      data: {...filter.toJson(), 'offset': offset, 'limit': pageSize},
      options: _options(),
      cancelToken: token,
    );
    final data = response.data!;
    final rows = (data['rows'] as List)
        .cast<Map<String, dynamic>>()
        .map(SalesRow.fromJson)
        .toList(growable: false);
    return (total: data['total'] as int, rows: rows);
  }

  /// Экспорт повторяет фильтры просмотра без ограничений текущей страницы.
  Future<Uint8List> download(
    SalesFilter filter,
    QueryFile format,
    CancelToken token,
  ) async {
    final signature = switch (format) {
      QueryFile.xlsx => const [0x50, 0x4b, 0x03, 0x04],
      QueryFile.pdf => const [0x25, 0x50, 0x44, 0x46, 0x2d],
      _ => throw ArgumentError.value(format),
    };
    final response = await _dio.post<List<int>>(
      '$_path/export',
      data: {...filter.toJson(), 'format': format.name},
      options: _options(export: true),
      cancelToken: token,
    );
    final bytes = response.data;
    if (bytes == null ||
        !listEquals(bytes.take(signature.length).toList(), signature)) {
      throw const FormatException();
    }
    return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  }
}
