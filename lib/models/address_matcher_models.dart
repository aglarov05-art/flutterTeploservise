// Модели данных для модуля «Сравнение адресов».

class MatcherSheetInfo {
  final String name;
  final List<String> columns;
  final int rowCount;
  final bool rowCountEstimated;
  final bool largeFileWarning;
  final bool exceedsMaxRows;
  final List<Map<String, dynamic>> previewRows;

  const MatcherSheetInfo({
    required this.name,
    required this.columns,
    required this.rowCount,
    this.rowCountEstimated = false,
    this.largeFileWarning = false,
    this.exceedsMaxRows = false,
    required this.previewRows,
  });

  factory MatcherSheetInfo.fromJson(Map<String, dynamic> json) =>
      MatcherSheetInfo(
        name: json['name'] as String? ?? '',
        columns: ((json['columns'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        rowCount: (json['row_count'] as num?)?.toInt() ?? 0,
        rowCountEstimated: json['row_count_estimated'] as bool? ?? false,
        largeFileWarning: json['large_file_warning'] as bool? ?? false,
        exceedsMaxRows: json['exceeds_max_rows'] as bool? ?? false,
        previewRows: ((json['preview_rows'] as List?) ?? const [])
            .map((e) => (e as Map).cast<String, dynamic>())
            .toList(),
      );
}

class InspectedFileInfo {
  final String? fileId;
  final String? templateKey;
  final String filename;
  final String fileType;
  final String? encoding;
  final String? delimiter;
  final bool largeFileWarning;
  final int maxRowsLimit;
  final List<MatcherSheetInfo> sheets;

  const InspectedFileInfo({
    this.fileId,
    this.templateKey,
    required this.filename,
    required this.fileType,
    this.encoding,
    this.delimiter,
    this.largeFileWarning = false,
    this.maxRowsLimit = 250000,
    required this.sheets,
  });

  factory InspectedFileInfo.fromJson(Map<String, dynamic> json) =>
      InspectedFileInfo(
        fileId: json['file_id'] as String?,
        templateKey: json['template_key'] as String?,
        filename: json['filename'] as String? ?? '',
        fileType: json['file_type'] as String? ?? 'xlsx',
        encoding: json['encoding'] as String?,
        delimiter: json['delimiter'] as String?,
        largeFileWarning: json['large_file_warning'] as bool? ?? false,
        maxRowsLimit: (json['max_rows_limit'] as num?)?.toInt() ?? 250000,
        sheets: ((json['sheets'] as List?) ?? const [])
            .map((e) =>
                MatcherSheetInfo.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

class ServerDbBoilerHouse {
  final int id;
  final String name;

  const ServerDbBoilerHouse({required this.id, required this.name});

  factory ServerDbBoilerHouse.fromJson(Map<String, dynamic> json) =>
      ServerDbBoilerHouse(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: json['name'] as String? ?? '',
      );
}

class ServerDbSummary {
  final int totalLocations;
  final int unlinkedLocations;
  final int linkedLocations;
  final int totalAccounts;
  final List<ServerDbBoilerHouse> boilerHouses;

  const ServerDbSummary({
    required this.totalLocations,
    required this.unlinkedLocations,
    required this.linkedLocations,
    this.totalAccounts = 0,
    required this.boilerHouses,
  });

  factory ServerDbSummary.fromJson(Map<String, dynamic> json) =>
      ServerDbSummary(
        totalLocations: (json['total_locations'] as num?)?.toInt() ?? 0,
        unlinkedLocations: (json['unlinked_locations'] as num?)?.toInt() ?? 0,
        linkedLocations: (json['linked_locations'] as num?)?.toInt() ?? 0,
        totalAccounts: (json['total_accounts'] as num?)?.toInt() ?? 0,
        boilerHouses: ((json['boiler_houses'] as List?) ?? const [])
            .map((e) => ServerDbBoilerHouse.fromJson(
                (e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

class MatcherTemplatesSummary {
  final bool templatesAvailable;
  final bool referenceTemplateAvailable;
  final bool compareTemplateAvailable;
  final ServerDbSummary serverDb;

  const MatcherTemplatesSummary({
    required this.templatesAvailable,
    required this.referenceTemplateAvailable,
    required this.compareTemplateAvailable,
    required this.serverDb,
  });

  factory MatcherTemplatesSummary.fromJson(Map<String, dynamic> json) {
    final tpls = (json['templates'] as Map?)?.cast<String, dynamic>() ?? const {};
    final refMap = (tpls['reference'] as Map?)?.cast<String, dynamic>() ?? const {};
    final cmpMap = (tpls['compare'] as Map?)?.cast<String, dynamic>() ?? const {};
    final sdb = (json['server_db'] as Map?)?.cast<String, dynamic>() ?? const {};
    return MatcherTemplatesSummary(
      templatesAvailable: json['templates_available'] as bool? ?? false,
      referenceTemplateAvailable: refMap['available'] as bool? ?? false,
      compareTemplateAvailable: cmpMap['available'] as bool? ?? false,
      serverDb: ServerDbSummary.fromJson(sdb),
    );
  }
}

class ServerDbPreview {
  final String label;
  final int totalCount;
  final List<String> columns;
  final List<Map<String, dynamic>> previewRows;

  const ServerDbPreview({
    required this.label,
    required this.totalCount,
    required this.columns,
    required this.previewRows,
  });

  factory ServerDbPreview.fromJson(Map<String, dynamic> json) => ServerDbPreview(
        label: json['label'] as String? ?? 'База адресов сервера',
        totalCount: (json['total_count'] as num?)?.toInt() ?? 0,
        columns: ((json['columns'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        previewRows: ((json['preview_rows'] as List?) ?? const [])
            .map((e) => (e as Map).cast<String, dynamic>())
            .toList(),
      );
}

/// Конфигурация одной стороны сравнения (Проверяемый или Эталон).
class MatcherSideState {
  /// 'upload' | 'server_db' | 'template'
  final String kind;
  final InspectedFileInfo? fileInfo;
  final String? sheetName;
  /// 'single' | 'multi'
  final String columnMode;
  final String? addressColumn;
  final String? localityColumn;
  final String? streetColumn;
  final String? houseColumn;
  final String? corpusColumn;
  final String? buildingColumn;
  final String? letterColumn;
  final String? apartmentColumn;
  final String? fiasColumn;
  /// Для kind == 'server_db': 'all' | 'unlinked' | 'linked'
  final String serverScope;
  final int? boilerHouseId;
  final ServerDbPreview? serverPreview;

  const MatcherSideState({
    this.kind = 'upload',
    this.fileInfo,
    this.sheetName,
    this.columnMode = 'single',
    this.addressColumn,
    this.localityColumn,
    this.streetColumn,
    this.houseColumn,
    this.corpusColumn,
    this.buildingColumn,
    this.letterColumn,
    this.apartmentColumn,
    this.fiasColumn,
    this.serverScope = 'all',
    this.boilerHouseId,
    this.serverPreview,
  });

  /// Одна и та же разметка при загрузке книги и при ручной смене листа.
  factory MatcherSideState.fromFile(
    InspectedFileInfo info, {
    required String kind,
    MatcherSheetInfo? sheet,
  }) {
    String normalize(String text) => text.trim().toLowerCase()
        .replaceAll('ё', 'е')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceFirst(RegExp(r'\.$'), '');
    const addresses = [
      'полный адрес', 'адрес', 'новый адрес', 'адрес помещения',
      'адрес дома', 'адрес ожф', 'адрес объекта', 'адрес квартиры',
      'адрес абонента', 'адрес проживания', 'адрес мкд', 'address',
    ];
    final selected = sheet ??
        info.sheets.where((s) => s.columns.any((c) => addresses.contains(normalize(c)))).firstOrNull ??
        info.sheets.firstOrNull;
    final cols = selected?.columns ?? const <String>[];
    final preview = selected?.previewRows ?? const <Map<String, dynamic>>[];
    bool populated(String column) => preview.isEmpty || preview.any((row) {
      final value = (row[column] ?? '').toString().trim().toLowerCase();
      return !const {'', '-', '—', 'null', 'none', 'nan'}.contains(value);
    });
    String? find(List<String> names, {bool requireData = false}) {
      for (final name in names) {
        for (final c in cols) {
          if (normalize(c) == name && (!requireData || populated(c))) return c;
        }
      }
      return null;
    }

    final address = find(addresses, requireData: true);
    final street = find(['улица', 'ул', 'наименование улицы', 'street']);
    final house = find(['номер дома', '№ дома', 'дом', 'д', 'дом / корпус', 'house']);
    final multi = street != null && house != null && address == null;
    final unitHeader = RegExp(
      r'^(?:(?:номер|№|n)\s*)?(?:кв(?:арт(?:ир[аы])?)?|пом(?:ещ(?:ени[ея])?)?|apt|flat)'
      r'\.?(?:\s*/\s*(?:блока|квартиры|помещения))?(?:\s*(?:номер|№|no))?$',
    );
    return MatcherSideState(
      kind: kind,
      fileInfo: info,
      sheetName: selected?.name,
      columnMode: multi ? 'multi' : 'single',
      addressColumn: address ?? find(addresses) ?? cols.firstOrNull,
      localityColumn: find(['населенный пункт', 'город', 'н.п', 'нп', 'locality', 'city']),
      streetColumn: street,
      houseColumn: house,
      corpusColumn: find(['номер корпуса', '№ корпуса', 'корпус', 'корп']),
      buildingColumn: find(['номер строения', '№ строения', 'строение', 'стр']),
      letterColumn: find(['литера', 'литер', 'лит']),
      apartmentColumn: cols.where((c) => unitHeader.hasMatch(normalize(c)) && populated(c)).firstOrNull,
      // В одной выгрузке бывают отдельные идентификаторы дома и улицы.
      fiasColumn: find([
        'фиас guid', 'фиас дома', 'фиас код дома', 'house_fias_id',
        'fias_house_guid', 'фиас', 'fias', 'fias_guid', 'код фиас',
      ]) ?? cols.where((c) {
        final name = normalize(c);
        return (name.contains('фиас') || name.contains('fias')) &&
            (name.contains('дома') || name.contains('house'));
      }).firstOrNull,
    );
  }

  MatcherSheetInfo? get currentSheet {
    final sheets = fileInfo?.sheets ?? const [];
    if (sheets.isEmpty) return null;
    if (sheetName != null) {
      for (final s in sheets) {
        if (s.name == sheetName) return s;
      }
    }
    return sheets.first;
  }

  bool get isServerKind => kind == 'server_db' || kind == 'server_accounts';

  bool get isReady {
    if (isServerKind) {
      return (serverPreview?.totalCount ?? 1) > 0;
    }
    if (columnMode == 'multi') {
      final columns = currentSheet?.columns ?? const <String>[];
      if (!columns.contains(streetColumn) || !columns.contains(houseColumn) ||
          streetColumn == houseColumn) {
        return false;
      }
    }
    if (kind == 'template') {
      return fileInfo?.templateKey != null;
    }
    return fileInfo?.fileId != null;
  }

  String get displayLabel {
    if (kind == 'server_accounts') {
      return serverPreview?.label ?? 'База сервера: Лицевые счета';
    }
    if (kind == 'server_db') {
      return serverPreview?.label ?? 'База адресов сервера';
    }
    if (fileInfo != null) {
      return fileInfo!.filename;
    }
    return 'Файл не выбран';
  }

  Map<String, dynamic> toApiJson() => {
        'kind': kind,
        if (fileInfo?.fileId != null) 'file_id': fileInfo!.fileId,
        if (fileInfo?.templateKey != null) 'template_key': fileInfo!.templateKey,
        if (sheetName != null) 'sheet_name': sheetName,
        'column_mode': columnMode,
        if (columnMode == 'single' && addressColumn != null)
          'address_column': addressColumn,
        if (columnMode == 'multi') ...{
          if (localityColumn != null) 'locality_column': localityColumn,
          if (streetColumn != null) 'street_column': streetColumn,
          if (houseColumn != null) 'house_column': houseColumn,
          if (corpusColumn != null) 'corpus_column': corpusColumn,
          if (buildingColumn != null) 'building_column': buildingColumn,
          if (letterColumn != null) 'letter_column': letterColumn,
        },
        if (apartmentColumn != null) 'apartment_column': apartmentColumn,
        if (fiasColumn != null) 'fias_column': fiasColumn,
        'server_scope': serverScope,
        if (boilerHouseId != null) 'boiler_house_id': boilerHouseId,
      };

  MatcherSideState copyWith({
    String? kind,
    InspectedFileInfo? fileInfo,
    bool clearFileInfo = false,
    String? sheetName,
    bool clearSheetName = false,
    String? columnMode,
    String? addressColumn,
    bool clearAddressColumn = false,
    String? localityColumn,
    bool clearLocalityColumn = false,
    String? streetColumn,
    bool clearStreetColumn = false,
    String? houseColumn,
    bool clearHouseColumn = false,
    String? corpusColumn,
    bool clearCorpusColumn = false,
    String? buildingColumn,
    bool clearBuildingColumn = false,
    String? letterColumn,
    bool clearLetterColumn = false,
    String? apartmentColumn,
    bool clearApartmentColumn = false,
    String? fiasColumn,
    bool clearFiasColumn = false,
    String? serverScope,
    int? boilerHouseId,
    bool clearBoilerHouseId = false,
    ServerDbPreview? serverPreview,
  }) {
    return MatcherSideState(
      kind: kind ?? this.kind,
      fileInfo: clearFileInfo ? null : (fileInfo ?? this.fileInfo),
      sheetName: clearSheetName ? null : (sheetName ?? this.sheetName),
      columnMode: columnMode ?? this.columnMode,
      addressColumn:
          clearAddressColumn ? null : (addressColumn ?? this.addressColumn),
      localityColumn:
          clearLocalityColumn ? null : (localityColumn ?? this.localityColumn),
      streetColumn:
          clearStreetColumn ? null : (streetColumn ?? this.streetColumn),
      houseColumn: clearHouseColumn ? null : (houseColumn ?? this.houseColumn),
      corpusColumn: clearCorpusColumn ? null : (corpusColumn ?? this.corpusColumn),
      buildingColumn: clearBuildingColumn ? null : (buildingColumn ?? this.buildingColumn),
      letterColumn: clearLetterColumn ? null : (letterColumn ?? this.letterColumn),
      apartmentColumn: clearApartmentColumn
          ? null
          : (apartmentColumn ?? this.apartmentColumn),
      fiasColumn: clearFiasColumn ? null : (fiasColumn ?? this.fiasColumn),
      serverScope: serverScope ?? this.serverScope,
      boilerHouseId:
          clearBoilerHouseId ? null : (boilerHouseId ?? this.boilerHouseId),
      serverPreview: serverPreview ?? this.serverPreview,
    );
  }
}

class ScoreHistogramBucket {
  final String bucket;
  final int min;
  final int max;
  final int count;

  const ScoreHistogramBucket({
    required this.bucket,
    required this.min,
    required this.max,
    required this.count,
  });

  factory ScoreHistogramBucket.fromJson(Map<String, dynamic> json) =>
      ScoreHistogramBucket(
        bucket: json['bucket'] as String? ?? '',
        min: (json['min'] as num?)?.toInt() ?? 0,
        max: (json['max'] as num?)?.toInt() ?? 100,
        count: (json['count'] as num?)?.toInt() ?? 0,
      );
}

class MatcherStats {
  final int total;
  final int auto;
  final int autoImperfect;
  final int disputed;
  final int disputedInitial;
  final int disputedRemaining;
  final int manual;
  final int customText;
  final int notFound;
  final int noAddressData;
  final int skipped;
  final int referenceTotal;
  final int unmatchedReference;
  final int collisionRefsCount;
  final int collisionRowsCount;
  final bool canUndo;
  final bool canRedo;
  final List<ScoreHistogramBucket> scoreHistogram;

  const MatcherStats({
    this.total = 0,
    this.auto = 0,
    this.autoImperfect = 0,
    this.disputed = 0,
    this.disputedInitial = 0,
    this.disputedRemaining = 0,
    this.manual = 0,
    this.customText = 0,
    this.notFound = 0,
    this.noAddressData = 0,
    this.skipped = 0,
    this.referenceTotal = 0,
    this.unmatchedReference = 0,
    this.collisionRefsCount = 0,
    this.collisionRowsCount = 0,
    this.canUndo = false,
    this.canRedo = false,
    this.scoreHistogram = const [],
  });

  factory MatcherStats.fromJson(Map<String, dynamic> json) => MatcherStats(
        total: (json['total'] as num?)?.toInt() ?? 0,
        auto: (json['auto'] as num?)?.toInt() ?? 0,
        autoImperfect: (json['auto_imperfect'] as num?)?.toInt() ?? 0,
        disputed: (json['disputed'] as num?)?.toInt() ?? 0,
        disputedInitial: (json['disputed_initial'] as num?)?.toInt() ?? 0,
        disputedRemaining: (json['disputed_remaining'] as num?)?.toInt() ?? 0,
        manual: (json['manual'] as num?)?.toInt() ?? 0,
        customText: (json['custom_text'] as num?)?.toInt() ?? 0,
        notFound: (json['not_found'] as num?)?.toInt() ?? 0,
        noAddressData: (json['no_address_data'] as num?)?.toInt() ?? 0,
        skipped: (json['skipped'] as num?)?.toInt() ?? 0,
        referenceTotal: (json['reference_total'] as num?)?.toInt() ?? 0,
        unmatchedReference:
            (json['unmatched_reference'] as num?)?.toInt() ?? 0,
        collisionRefsCount: (json['collision_refs_count'] as num?)?.toInt() ?? 0,
        collisionRowsCount: (json['collision_rows_count'] as num?)?.toInt() ?? 0,
        canUndo: json['can_undo'] as bool? ?? false,
        canRedo: json['can_redo'] as bool? ?? false,
        scoreHistogram: ((json['score_histogram'] as List?) ?? const [])
            .map((e) => ScoreHistogramBucket.fromJson(
                (e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

class MatcherSessionInfo {
  final String sessionId;
  final String status; // pending | running | completed | cancelled | failed
  final String stage;
  final int progressCurrent;
  final int progressTotal;
  final String message;
  final Map<String, dynamic> sourceMeta;
  final Map<String, dynamic> referenceMeta;
  final Map<String, dynamic> config;
  final MatcherStats stats;
  final String enrichmentStatus; // idle | running | completed | partial
  final String enrichmentProvider; // '' | llm | dadata | pulse
  final String enrichmentScope; // disputed | below_100 | selected | unresolved
  final int pulseThreshold;
  final List<int>? pulseRowIds;
  final String? enrichmentWarning;
  final int enrichedDone;
  final int enrichedRemaining;
  final int enrichedTotal;
  final String createdAt;

  const MatcherSessionInfo({
    required this.sessionId,
    required this.status,
    required this.stage,
    required this.progressCurrent,
    required this.progressTotal,
    required this.message,
    required this.sourceMeta,
    required this.referenceMeta,
    required this.config,
    required this.stats,
    this.enrichmentStatus = 'idle',
    this.enrichmentProvider = '',
    this.enrichmentScope = 'disputed',
    this.pulseThreshold = 100,
    this.pulseRowIds,
    this.enrichmentWarning,
    this.enrichedDone = 0,
    this.enrichedRemaining = 0,
    this.enrichedTotal = 0,
    required this.createdAt,
  });

  bool get isRunning => status == 'running' || status == 'pending';
  bool get isCompleted => status == 'completed';
  bool get hasPartialEnrichment =>
      enrichmentStatus == 'partial' &&
      ((enrichmentWarning?.trim().isNotEmpty == true) ||
          enrichedRemaining > 0);

  double get progressFraction {
    if (progressTotal <= 0) return 0;
    return (progressCurrent / progressTotal).clamp(0.0, 1.0);
  }

  String get sourceLabel =>
      (sourceMeta['label'] ?? sourceMeta['filename'] ?? 'Источник').toString();

  String get referenceLabel =>
      (referenceMeta['label'] ?? referenceMeta['filename'] ?? 'Эталон')
          .toString();

  String get entityType =>
      (sourceMeta['entity_type'] ?? referenceMeta['entity_type'] ?? 'houses')
          .toString();

  /// Режим сравнения: 'houses' (дома) | 'apartments' (квартиры).
  String get matchMode =>
      (config['match_mode'] ?? sourceMeta['match_mode'] ?? 'houses')
          .toString();

  bool get isApartmentsMode => matchMode == 'apartments';

  bool get isAccountsSession => entityType == 'accounts';

  bool get isGisReconciliation => sourceMeta['origin'] == 'gis_portal_bundle';

  factory MatcherSessionInfo.fromJson(Map<String, dynamic> json) =>
      MatcherSessionInfo(
        sessionId: json['session_id'] as String? ?? '',
        status: json['status'] as String? ?? 'pending',
        stage: json['stage'] as String? ?? '',
        progressCurrent: (json['progress_current'] as num?)?.toInt() ?? 0,
        progressTotal: (json['progress_total'] as num?)?.toInt() ?? 0,
        message: json['message'] as String? ?? '',
        sourceMeta:
            (json['source_meta'] as Map?)?.cast<String, dynamic>() ?? const {},
        referenceMeta:
            (json['reference_meta'] as Map?)?.cast<String, dynamic>() ??
                const {},
        config: (json['config'] as Map?)?.cast<String, dynamic>() ?? const {},
        stats: MatcherStats.fromJson(
          (json['stats'] as Map?)?.cast<String, dynamic>() ?? const {},
        ),
        enrichmentStatus: json['enrichment_status'] as String? ?? 'idle',
        enrichmentProvider: json['enrichment_provider'] as String? ?? '',
        enrichmentScope: json['enrichment_scope'] as String? ?? 'disputed',
        pulseThreshold: (json['pulse_threshold'] as num?)?.toInt() ?? 100,
        pulseRowIds: (json['pulse_row_ids'] as List?)?.cast<int>(),
        enrichmentWarning: json['enrichment_warning'] as String?,
        enrichedDone: (json['enriched_done'] as num?)?.toInt() ?? 0,
        enrichedRemaining: (json['enriched_remaining'] as num?)?.toInt() ?? 0,
        enrichedTotal: (json['enriched_total'] as num?)?.toInt() ?? 0,
        createdAt: json['created_at'] as String? ?? '',
      );
}

class MatcherCandidate {
  final int refIndex;
  final String refRaw;
  final double score;
  final double streetSim;
  final String matchedVia;
  final List<String> diffReasons;
  final bool autoBlocked;
  final int collisionCount;
  final Map<String, String> structDiffs;

  const MatcherCandidate({
    required this.refIndex,
    required this.refRaw,
    required this.score,
    required this.streetSim,
    required this.matchedVia,
    required this.diffReasons,
    required this.autoBlocked,
    required this.collisionCount,
    this.structDiffs = const {},
  });

  factory MatcherCandidate.fromJson(Map<String, dynamic> json) =>
      MatcherCandidate(
        refIndex: (json['ref_index'] as num?)?.toInt() ?? 0,
        refRaw: json['ref_raw'] as String? ?? '',
        score: (json['score'] as num?)?.toDouble() ?? 0,
        streetSim: (json['street_sim'] as num?)?.toDouble() ?? 0,
        matchedVia: json['matched_via'] as String? ?? 'local',
        diffReasons: ((json['diff_reasons'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        autoBlocked: json['auto_blocked'] as bool? ?? false,
        collisionCount: (json['collision_count'] as num?)?.toInt() ?? 0,
        structDiffs: ((json['struct_diffs'] as Map?) ?? const {}).map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        ),
      );
}

/// Рекомендация Pulse не меняет выбранную пользователем запись.
class MatcherPulseResult {
  final String reason;
  final bool checked;
  final bool? browserChecked;
  final bool hasError;
  final String statusRu;
  final String houseVerdict;
  final String aiComment;
  final String unitComment;
  final String commentSource;
  final String suggestedAddress;
  final int? bestCandidateId;
  final String bestCandidateRaw;

  const MatcherPulseResult({
    required this.reason,
    required this.checked,
    this.browserChecked,
    this.hasError = false,
    this.statusRu = '',
    this.houseVerdict = '',
    this.aiComment = '',
    this.unitComment = '',
    this.commentSource = '',
    this.suggestedAddress = '',
    this.bestCandidateId,
    this.bestCandidateRaw = '',
  });

  static MatcherPulseResult? fromRow(Map<String, dynamic> row) {
    // Явный null означает, что сервер уже отозвал подсказку.
    final result =
        row.containsKey('pulse_result') ? row['pulse_result'] : row['llm_result'];
    if (result is! Map ||
        result['provider'] != 'pulse' ||
        result['checked'] is! bool) {
      return null;
    }
    String field(String key) => result[key]?.toString().trim() ?? '';
    final checked = result['checked'] == true;
    final error = result['error'];
    final browserChecked = result['browser_checked'] as bool?;
    final verdict = field('house_verdict').toUpperCase();
    final status =
        result['verdict_conflict'] == true ? 'Неясно' : field('status_ru');
    return MatcherPulseResult(
      reason: field('reason_ru'),
      checked: checked,
      browserChecked: browserChecked,
      hasError: error == true || (error is String && error.trim().isNotEmpty),
      statusRu: status.isNotEmpty
          ? status
          : switch (verdict) {
              'ДА' => 'Подтверждён',
              'НЕТ' => 'Не подтверждён',
              'НЕЯСНО' => 'Неясно',
              _ when !checked => 'Не проверялось',
              _ when browserChecked == false => 'Локально',
              _ => '',
            },
      houseVerdict: verdict,
      aiComment: field('ai_comment'),
      unitComment: field('unit_comment'),
      commentSource: field('comment_source'),
      suggestedAddress: field('suggested_address'),
      bestCandidateId: checked ? int.tryParse(field('best_candidate_id')) : null,
      bestCandidateRaw: field('best_candidate_raw'),
    );
  }
}

typedef PulseSuggestion = ({int refIndex, String address, int? rank});

class MatcherRowItem {
  final int rowIndex;
  final String? updatedAt;
  final String rawAddress;
  final String? workingQuery;
  final Map<String, dynamic> originalRow;
  final Map<String, dynamic> parsed;
  final List<MatcherCandidate> topCandidates;
  final double margin;
  final bool autoBlocked;
  final String? llmRelation;
  final MatcherPulseResult? pulseResult;
  final String computedStatus;
  final int? autoRefIndex;
  final String? autoRefRaw;
  final String? manualAction;
  final String? manualStatus;
  final String? manualText;
  final String manualComment;
  final String effectiveStatus;
  final int? effectiveRefIndex;
  final String? effectiveRefRaw;
  final double confidence;
  final String method;
  final String reason;
  final int collisionCount;

  const MatcherRowItem({
    required this.rowIndex,
    this.updatedAt,
    required this.rawAddress,
    this.workingQuery,
    this.originalRow = const {},
    required this.parsed,
    required this.topCandidates,
    required this.margin,
    required this.autoBlocked,
    this.llmRelation,
    this.pulseResult,
    required this.computedStatus,
    this.autoRefIndex,
    this.autoRefRaw,
    this.manualAction,
    this.manualStatus,
    this.manualText,
    this.manualComment = '',
    required this.effectiveStatus,
    this.effectiveRefIndex,
    this.effectiveRefRaw,
    required this.confidence,
    required this.method,
    required this.reason,
    required this.collisionCount,
  });

  bool get hasManualOverride =>
      (manualAction != null && manualAction!.isNotEmpty) ||
      (manualStatus != null && manualStatus!.isNotEmpty);

  PulseSuggestion? get pulseSuggestion {
    final result = pulseResult;
    final id = result?.bestCandidateId;
    if (result == null ||
        !result.checked ||
        result.hasError ||
        result.browserChecked == false ||
        (result.statusRu.isNotEmpty && result.statusRu != 'Подтверждён') ||
        (result.houseVerdict.isNotEmpty && result.houseVerdict != 'ДА') ||
        id == null ||
        id < 0 ||
        hasManualOverride ||
        effectiveRefIndex != null ||
        (effectiveStatus != 'DISPUTED' && effectiveStatus != 'NOT_FOUND')) {
      return null;
    }
    final index = topCandidates.indexWhere((c) => c.refIndex == id);
    final candidate = index < 0 ? null : topCandidates[index];
    // auto_blocked запрещает автоматическую привязку. Подсказка при
    // переименовании улицы требует отдельного ручного подтверждения.
    if (candidate != null && candidate.collisionCount > 0) return null;
    final raw = result.bestCandidateRaw.isNotEmpty
        ? result.bestCandidateRaw
        : candidate?.refRaw.trim() ?? '';
    if (raw.isEmpty) return null;
    return (refIndex: id, address: raw, rank: index < 0 ? null : index + 1);
  }

  factory MatcherRowItem.fromJson(Map<String, dynamic> json) => MatcherRowItem(
        rowIndex: (json['row_index'] as num?)?.toInt() ?? 0,
        updatedAt: json['updated_at']?.toString(),
        rawAddress: json['raw_address'] as String? ?? '',
        workingQuery: json['working_query'] as String?,
        originalRow:
            (json['original_row'] as Map?)?.cast<String, dynamic>() ?? const {},
        parsed: (json['parsed'] as Map?)?.cast<String, dynamic>() ?? const {},
        topCandidates: ((json['top_candidates'] as List?) ?? const [])
            .map((e) =>
                MatcherCandidate.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        margin: (json['margin'] as num?)?.toDouble() ?? 0,
        autoBlocked: json['auto_blocked'] as bool? ?? false,
        llmRelation: json['llm_result'] is Map &&
                json['llm_result']['provider'] == 'pulse'
            ? null
            : json['llm_relation'] as String?,
        pulseResult: MatcherPulseResult.fromRow(json),
        computedStatus: json['computed_status'] as String? ?? 'NOT_FOUND',
        autoRefIndex: (json['auto_ref_index'] as num?)?.toInt(),
        autoRefRaw: json['auto_ref_raw'] as String?,
        manualAction: json['manual_action'] as String?,
        manualStatus: json['manual_status'] as String?,
        manualText: json['manual_text'] as String?,
        manualComment: json['manual_comment'] as String? ?? '',
        effectiveStatus: json['effective_status'] as String? ?? 'NOT_FOUND',
        effectiveRefIndex: (json['effective_ref_index'] as num?)?.toInt(),
        effectiveRefRaw: json['effective_ref_raw'] as String?,
        confidence: (json['confidence'] as num?)?.toDouble() ?? 0,
        method: json['method'] as String? ?? '',
        reason: json['reason'] as String? ?? '',
        collisionCount: (json['collision_count'] as num?)?.toInt() ?? 0,
      );
}

class MatcherStreetGroup {
  final String groupKey;
  final String srcStreet;
  final String refStreet;
  final int count;
  final bool hasConflicts;
  final List<int> recommendedRowIds;
  final List<MatcherRowItem> items;

  const MatcherStreetGroup({
    required this.groupKey,
    required this.srcStreet,
    required this.refStreet,
    required this.count,
    required this.hasConflicts,
    required this.recommendedRowIds,
    required this.items,
  });

  factory MatcherStreetGroup.fromJson(Map<String, dynamic> json) =>
      MatcherStreetGroup(
        groupKey: json['group_key'] as String? ?? '',
        srcStreet: json['src_street'] as String? ?? '',
        refStreet: json['ref_street'] as String? ?? '',
        count: (json['count'] as num?)?.toInt() ?? 0,
        hasConflicts: json['has_conflicts'] as bool? ?? false,
        recommendedRowIds: ((json['recommended_row_ids'] as List?) ?? const [])
            .map((e) => (e as num).toInt())
            .toList(),
        items: ((json['items'] as List?) ?? const [])
            .map((e) =>
                MatcherRowItem.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

class MatcherItemsPage {
  final int total;
  final int offset;
  final int limit;
  final List<MatcherRowItem> items;
  final List<MatcherStreetGroup> streetGroups;

  const MatcherItemsPage({
    required this.total,
    required this.offset,
    required this.limit,
    required this.items,
    this.streetGroups = const [],
  });

  factory MatcherItemsPage.fromJson(Map<String, dynamic> json) =>
      MatcherItemsPage(
        total: (json['total'] as num?)?.toInt() ?? 0,
        offset: (json['offset'] as num?)?.toInt() ?? 0,
        limit: (json['limit'] as num?)?.toInt() ?? 50,
        items: ((json['items'] as List?) ?? const [])
            .map((e) =>
                MatcherRowItem.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        streetGroups: ((json['street_groups'] as List?) ?? const [])
            .map((e) =>
                MatcherStreetGroup.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

class MatcherReferenceItem {
  final int refIndex;
  final String refRaw;
  final Map<String, dynamic> meta;

  const MatcherReferenceItem({
    required this.refIndex,
    required this.refRaw,
    required this.meta,
  });

  factory MatcherReferenceItem.fromJson(Map<String, dynamic> json) =>
      MatcherReferenceItem(
        refIndex: (json['ref_index'] as num?)?.toInt() ?? 0,
        refRaw: json['ref_raw'] as String? ?? '',
        meta: (json['meta'] as Map?)?.cast<String, dynamic>() ?? const {},
      );
}

class MatcherUnmatchedReferenceItem {
  final int refIndex;
  final String rawAddress;
  final Map<String, dynamic> extraFields;
  final Map<String, dynamic> meta;

  const MatcherUnmatchedReferenceItem({
    required this.refIndex,
    required this.rawAddress,
    this.extraFields = const {},
    this.meta = const {},
  });

  factory MatcherUnmatchedReferenceItem.fromJson(Map<String, dynamic> json) =>
      MatcherUnmatchedReferenceItem(
        refIndex: (json['ref_index'] as num?)?.toInt() ?? 0,
        rawAddress: json['raw_address'] as String? ?? '',
        extraFields:
            (json['extra_fields'] as Map?)?.cast<String, dynamic>() ?? const {},
        meta: (json['meta'] as Map?)?.cast<String, dynamic>() ?? const {},
      );
}

class MatcherUnmatchedReferencePage {
  final int total;
  final int offset;
  final int limit;
  final List<MatcherUnmatchedReferenceItem> items;

  const MatcherUnmatchedReferencePage({
    required this.total,
    required this.offset,
    required this.limit,
    required this.items,
  });

  factory MatcherUnmatchedReferencePage.fromJson(Map<String, dynamic> json) =>
      MatcherUnmatchedReferencePage(
        total: (json['total'] as num?)?.toInt() ?? 0,
        offset: (json['offset'] as num?)?.toInt() ?? 0,
        limit: (json['limit'] as num?)?.toInt() ?? 50,
        items: ((json['items'] as List?) ?? const [])
            .map((e) => MatcherUnmatchedReferenceItem.fromJson(
                (e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

// Каждый row_ids передаётся отдельным параметром URL при расчёте сметы.
const maxPulseSelectedRows = 300;

class EnrichmentEstimate {
  final String provider;
  final String scope;
  final int? pulseThreshold;
  final int? selectedCount;
  final List<int>? rowIds;
  final int grayZoneTotal;
  final int cachedCount;
  final int uncachedCount;
  final int alreadyChecked;
  final int localOnlyCount;
  final int batchSize;
  final int estimatedRequests;
  final int estimatedMinutesMin;
  final int estimatedMinutesMax;
  final double estimatedCostRub;
  final int maxApiCalls;
  final bool exceedsLimit;

  const EnrichmentEstimate({
    required this.provider,
    this.scope = 'disputed',
    this.pulseThreshold,
    this.selectedCount,
    this.rowIds,
    required this.grayZoneTotal,
    required this.cachedCount,
    required this.uncachedCount,
    this.alreadyChecked = 0,
    this.localOnlyCount = 0,
    required this.batchSize,
    required this.estimatedRequests,
    this.estimatedMinutesMin = 0,
    this.estimatedMinutesMax = 0,
    required this.estimatedCostRub,
    required this.maxApiCalls,
    required this.exceedsLimit,
  });

  factory EnrichmentEstimate.fromJson(Map<String, dynamic> json) =>
      EnrichmentEstimate(
        provider: json['provider'] as String? ?? 'llm',
        scope: json['scope'] as String? ?? 'disputed',
        pulseThreshold: (json['pulse_threshold'] as num?)?.toInt(),
        selectedCount: json['selected_count'] as int?,
        rowIds: (json['row_ids'] as List?)?.cast<int>(),
        grayZoneTotal: (json['gray_zone_total'] as num?)?.toInt() ?? 0,
        cachedCount: (json['cached_count'] as num?)?.toInt() ?? 0,
        uncachedCount: (json['uncached_count'] as num?)?.toInt() ?? 0,
        alreadyChecked: (json['already_checked'] as num?)?.toInt() ?? 0,
        localOnlyCount: (json['local_only_count'] as num?)?.toInt() ?? 0,
        batchSize: (json['batch_size'] as num?)?.toInt() ?? 1,
        estimatedRequests: (json['estimated_requests'] as num?)?.toInt() ?? 0,
        estimatedMinutesMin:
            (json['estimated_minutes_min'] as num?)?.toInt() ?? 0,
        estimatedMinutesMax:
            (json['estimated_minutes_max'] as num?)?.toInt() ?? 0,
        estimatedCostRub:
            (json['estimated_cost_rub'] as num?)?.toDouble() ?? 0.0,
        maxApiCalls: (json['max_api_calls'] as num?)?.toInt() ?? 200,
        exceedsLimit: json['exceeds_limit'] as bool? ?? false,
      );
}

class LearnedStreetRule {
  final int id;
  final String srcStreetKey;
  final String refStreetKey;
  final String createdAt;

  const LearnedStreetRule({
    required this.id,
    required this.srcStreetKey,
    required this.refStreetKey,
    required this.createdAt,
  });

  factory LearnedStreetRule.fromJson(Map<String, dynamic> json) =>
      LearnedStreetRule(
        id: (json['id'] as num?)?.toInt() ?? 0,
        srcStreetKey: json['src_street_key'] as String? ?? '',
        refStreetKey: json['ref_street_key'] as String? ?? '',
        createdAt: json['created_at'] as String? ?? '',
      );
}

class CustomAbbreviation {
  final int id;
  final String abbr;
  final String expansion;
  final String? updatedAt;

  const CustomAbbreviation({
    required this.id,
    required this.abbr,
    required this.expansion,
    this.updatedAt,
  });

  factory CustomAbbreviation.fromJson(Map<String, dynamic> json) =>
      CustomAbbreviation(
        id: (json['id'] as num?)?.toInt() ?? 0,
        abbr: json['abbr'] as String? ?? '',
        expansion: json['expansion'] as String? ?? '',
        updatedAt: json['updated_at']?.toString(),
      );
}

class MatcherRulesData {
  final Map<String, String> defaultAbbreviations;
  final List<CustomAbbreviation> customAbbreviations;
  final List<LearnedStreetRule> streetRules;

  const MatcherRulesData({
    required this.defaultAbbreviations,
    required this.customAbbreviations,
    required this.streetRules,
  });

  factory MatcherRulesData.fromJson(Map<String, dynamic> json) =>
      MatcherRulesData(
        defaultAbbreviations:
            ((json['default_abbreviations'] as Map?) ?? const {}).map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        ),
        customAbbreviations: ((json['custom_abbreviations'] as List?) ?? const [])
            .map((e) =>
                CustomAbbreviation.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        streetRules: ((json['street_rules'] as List?) ?? const [])
            .map((e) =>
                LearnedStreetRule.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

/// Быстрые пресеты выбора столбцов при выгрузке Excel на Шаге 3.
enum ExportPreset {
  linkWithIds,
  standard,
  allData,
}

class ExportColumnMeta {
  final String key;
  final String label;
  final String excelHeader;
  final List<String> samples;
  final bool isIdentifier;
  final bool defaultSelected;

  const ExportColumnMeta({
    required this.key,
    required this.label,
    String? excelHeader,
    this.samples = const [],
    this.isIdentifier = false,
    this.defaultSelected = true,
  }) : excelHeader = excelHeader ?? label;

  factory ExportColumnMeta.fromJson(Map<String, dynamic> json) {
    final key = (json['key'] ?? json['label'] ?? '').toString();
    final label = (json['label'] ?? key).toString();
    final excelHeader = (json['excel_header'] ?? label).toString();
    return ExportColumnMeta(
      key: key,
      label: label,
      excelHeader: excelHeader,
      samples: ((json['samples'] as List?) ?? const [])
          .map((e) => e.toString())
          .where((s) => s.trim().isNotEmpty)
          .toList(),
      isIdentifier: json['is_identifier'] as bool? ?? false,
      defaultSelected: json['default_selected'] as bool? ?? true,
    );
  }
}

class ExportPreviewRow {
  final int rowIndex;
  final String effectiveStatus;
  final Map<String, String> sourceValues;
  final Map<String, String> resultValues;
  final Map<String, String> referenceValues;

  const ExportPreviewRow({
    required this.rowIndex,
    required this.effectiveStatus,
    required this.sourceValues,
    required this.resultValues,
    required this.referenceValues,
  });

  factory ExportPreviewRow.fromJson(Map<String, dynamic> json) =>
      ExportPreviewRow(
        rowIndex: (json['row_index'] as num?)?.toInt() ?? 0,
        effectiveStatus: json['effective_status'] as String? ?? 'NOT_FOUND',
        sourceValues: ((json['source_values'] as Map?) ?? const {}).map(
          (k, v) => MapEntry(k.toString(), (v ?? '').toString()),
        ),
        resultValues: ((json['result_values'] as Map?) ?? const {}).map(
          (k, v) => MapEntry(k.toString(), (v ?? '').toString()),
        ),
        referenceValues: ((json['reference_values'] as Map?) ?? const {}).map(
          (k, v) => MapEntry(k.toString(), (v ?? '').toString()),
        ),
      );
}

class ExportSchemaData {
  final String sessionId;
  final String sourceLabel;
  final String referenceSourceType; // 'server_db' | 'file'
  final String referenceSourceLabel;
  final String referenceFilename;
  final String referenceAddressColumn;
  final int referenceTotalColumns;
  final bool needsRecreateForExtraColumns;
  final bool canAttachServerDb;
  final bool serverDbAttached;
  final int serverDbMatchedCount;
  final int serverDbTotalLocations;
  final int totalRows;
  final int referenceTotal;
  final int unmatchedReference;
  final List<ExportColumnMeta> sourceColumns;
  final List<ExportColumnMeta> resultColumns;
  final List<ExportColumnMeta> referenceColumns;
  final List<ExportPreviewRow> previewRows;

  const ExportSchemaData({
    required this.sessionId,
    required this.sourceLabel,
    required this.referenceSourceType,
    required this.referenceSourceLabel,
    this.referenceFilename = '',
    this.referenceAddressColumn = '',
    this.referenceTotalColumns = 0,
    this.needsRecreateForExtraColumns = false,
    this.canAttachServerDb = false,
    this.serverDbAttached = false,
    this.serverDbMatchedCount = 0,
    this.serverDbTotalLocations = 0,
    required this.totalRows,
    this.referenceTotal = 0,
    this.unmatchedReference = 0,
    required this.sourceColumns,
    required this.resultColumns,
    required this.referenceColumns,
    required this.previewRows,
  });

  bool get isServerDbReference => referenceSourceType == 'server_db';

  List<ExportColumnMeta> get identifierReferenceColumns =>
      referenceColumns.where((c) => c.isIdentifier).toList();

  int get identifierCount => identifierReferenceColumns.length;

  bool get hasReferenceIdentifiers =>
      referenceColumns.any((c) => c.isIdentifier);

  static const pulseColumnKeys = {
    'pulse_status',
    'pulse_suggestion',
    'pulse_comment',
    'unit_comment',
  };

  bool get hasPulseColumns =>
      resultColumns.any((column) => pulseColumnKeys.contains(column.key));

  /// В пресете с ID оставляем также пояснение оператора в столбце reason.
  /// Если сервер ещё не знает о Pulse, сохраняем прежний состав пресета.
  List<String> get linkResultKeys {
    final keys = {
      'matched_address',
      'status',
      if (hasPulseColumns) 'reason',
      ...pulseColumnKeys,
    };
    final available = resultColumns.map((column) => column.key);
    final selected = available.where(keys.contains).toList();
    return selected.isEmpty ? available.toList() : selected;
  }

  factory ExportSchemaData.fromJson(Map<String, dynamic> json) =>
      ExportSchemaData(
        sessionId: json['session_id'] as String? ?? '',
        sourceLabel: json['source_label'] as String? ?? 'Проверяемый список',
        referenceSourceType:
            json['reference_source_type'] as String? ?? 'file',
        referenceSourceLabel:
            json['reference_source_label'] as String? ?? 'Из эталона',
        referenceFilename: json['reference_filename'] as String? ?? '',
        referenceAddressColumn:
            json['reference_address_column'] as String? ?? '',
        referenceTotalColumns:
            (json['reference_total_columns'] as num?)?.toInt() ?? 0,
        needsRecreateForExtraColumns:
            json['needs_recreate_for_extra_columns'] as bool? ?? false,
        canAttachServerDb: json['can_attach_server_db'] as bool? ?? false,
        serverDbAttached: json['server_db_attached'] as bool? ?? false,
        serverDbMatchedCount:
            (json['server_db_matched_count'] as num?)?.toInt() ?? 0,
        serverDbTotalLocations:
            (json['server_db_total_locations'] as num?)?.toInt() ?? 0,
        totalRows: (json['total_rows'] as num?)?.toInt() ?? 0,
        referenceTotal: (json['reference_total'] as num?)?.toInt() ?? 0,
        unmatchedReference:
            (json['unmatched_reference'] as num?)?.toInt() ?? 0,
        sourceColumns: ((json['source_columns'] as List?) ?? const [])
            .map((e) =>
                ExportColumnMeta.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        resultColumns: ((json['result_columns'] as List?) ?? const [])
            .map((e) =>
                ExportColumnMeta.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        referenceColumns: ((json['reference_columns'] as List?) ?? const [])
            .map((e) =>
                ExportColumnMeta.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        previewRows: ((json['preview_rows'] as List?) ?? const [])
            .map((e) =>
                ExportPreviewRow.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

class ExportConfigPayload {
  final List<String> sourceColumns;
  final List<String> resultColumns;
  final List<String> referenceColumns;
  final bool putReferenceFirst;
  final List<String>? onlyStatuses;
  final bool highlight;
  final bool includeSummary;
  final bool? includeUnmatchedReference;

  const ExportConfigPayload({
    required this.sourceColumns,
    required this.resultColumns,
    required this.referenceColumns,
    this.putReferenceFirst = false,
    this.onlyStatuses,
    this.highlight = true,
    this.includeSummary = true,
    this.includeUnmatchedReference,
  });

  Map<String, dynamic> toJson() => {
        'source_columns': sourceColumns,
        'result_columns': resultColumns,
        'reference_columns': referenceColumns,
        'put_reference_first': putReferenceFirst,
        if (onlyStatuses != null && onlyStatuses!.isNotEmpty)
          'only_statuses': onlyStatuses,
        'highlight': highlight,
        'include_summary': includeSummary,
        if (includeUnmatchedReference != null)
          'include_unmatched_reference': includeUnmatchedReference,
      };
}
