import 'dart:convert';

/// Режим обработки отдельного поля при обновлении существующей записи.
enum FieldUpdateMode {
  overwrite,
  fillEmpty,
  skip;

  String get apiValue => switch (this) {
        FieldUpdateMode.overwrite => 'overwrite',
        FieldUpdateMode.fillEmpty => 'fill_empty',
        FieldUpdateMode.skip => 'skip',
      };

  String get label => switch (this) {
        FieldUpdateMode.overwrite => 'Перезаписать',
        FieldUpdateMode.fillEmpty => 'Если пусто',
        FieldUpdateMode.skip => 'Не менять',
      };

  String get shortLabel => switch (this) {
        FieldUpdateMode.overwrite => 'Замена',
        FieldUpdateMode.fillEmpty => 'Пустые',
        FieldUpdateMode.skip => 'Пропуск',
      };

  static FieldUpdateMode fromApi(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'overwrite':
        return FieldUpdateMode.overwrite;
      case 'skip':
        return FieldUpdateMode.skip;
      case 'fill_empty':
      default:
        return FieldUpdateMode.fillEmpty;
    }
  }
}

/// Политика обновления полей для одной сущности (houses / accounts / payment_documents).
class EntityFieldPolicy {
  final FieldUpdateMode defaultMode;
  final Map<String, FieldUpdateMode> fields;

  const EntityFieldPolicy({
    this.defaultMode = FieldUpdateMode.fillEmpty,
    this.fields = const {},
  });

  FieldUpdateMode modeFor(String fieldKey) => fields[fieldKey] ?? defaultMode;

  EntityFieldPolicy copyWith({
    FieldUpdateMode? defaultMode,
    Map<String, FieldUpdateMode>? fields,
  }) =>
      EntityFieldPolicy(
        defaultMode: defaultMode ?? this.defaultMode,
        fields: fields ?? Map<String, FieldUpdateMode>.from(this.fields),
      );

  EntityFieldPolicy withFieldMode(String fieldKey, FieldUpdateMode mode) {
    final next = Map<String, FieldUpdateMode>.from(fields);
    if (mode == defaultMode) {
      next.remove(fieldKey);
    } else {
      next[fieldKey] = mode;
    }
    return EntityFieldPolicy(defaultMode: defaultMode, fields: next);
  }

  EntityFieldPolicy withGroupMode(
    Iterable<String> fieldKeys,
    FieldUpdateMode mode,
  ) {
    final next = Map<String, FieldUpdateMode>.from(fields);
    for (final key in fieldKeys) {
      if (mode == defaultMode) {
        next.remove(key);
      } else {
        next[key] = mode;
      }
    }
    return EntityFieldPolicy(defaultMode: defaultMode, fields: next);
  }

  Map<String, dynamic> toJson() => {
        'default_mode': defaultMode.apiValue,
        'fields': fields.map((k, v) => MapEntry(k, v.apiValue)),
      };

  factory EntityFieldPolicy.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const EntityFieldPolicy();
    final rawFields = json['fields'];
    final parsed = <String, FieldUpdateMode>{};
    if (rawFields is Map) {
      rawFields.forEach((k, v) {
        parsed[k.toString()] = FieldUpdateMode.fromApi(v?.toString());
      });
    }
    return EntityFieldPolicy(
      defaultMode: FieldUpdateMode.fromApi(json['default_mode']?.toString()),
      fields: parsed,
    );
  }
}

/// Правила обработки отсутствующих домов и лицевых счетов.
class MissingEntityPolicy {
  final bool createMissingHouses;
  final bool requireBoilerHouseForNewHouse;
  final bool createMissingAccounts;

  /// Явная карта `address_key -> boiler_house_id` для создания домов под
  /// разными котельными (ключи совпадают с `MissingHouseItem.addressKey`).
  final Map<String, int> houseBoilerMap;

  const MissingEntityPolicy({
    this.createMissingHouses = false,
    this.requireBoilerHouseForNewHouse = true,
    this.createMissingAccounts = true,
    this.houseBoilerMap = const {},
  });

  MissingEntityPolicy copyWith({
    bool? createMissingHouses,
    bool? requireBoilerHouseForNewHouse,
    bool? createMissingAccounts,
    Map<String, int>? houseBoilerMap,
  }) =>
      MissingEntityPolicy(
        createMissingHouses: createMissingHouses ?? this.createMissingHouses,
        requireBoilerHouseForNewHouse:
            requireBoilerHouseForNewHouse ?? this.requireBoilerHouseForNewHouse,
        createMissingAccounts:
            createMissingAccounts ?? this.createMissingAccounts,
        houseBoilerMap:
            houseBoilerMap ?? Map<String, int>.from(this.houseBoilerMap),
      );

  MissingEntityPolicy withHouseBoiler(String addressKey, int? boilerHouseId) {
    final next = Map<String, int>.from(houseBoilerMap);
    if (boilerHouseId == null) {
      next.remove(addressKey);
    } else {
      next[addressKey] = boilerHouseId;
    }
    return copyWith(houseBoilerMap: next);
  }

  Map<String, dynamic> toJson() => {
        'create_missing_houses': createMissingHouses,
        'require_boiler_house_for_new_house': requireBoilerHouseForNewHouse,
        'create_missing_accounts': createMissingAccounts,
        'house_boiler_map': houseBoilerMap,
      };

  factory MissingEntityPolicy.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const MissingEntityPolicy();
    final mapRaw = json['house_boiler_map'];
    final map = <String, int>{};
    if (mapRaw is Map) {
      mapRaw.forEach((k, v) {
        final parsed = v is num ? v.toInt() : int.tryParse('$v');
        if (parsed != null) map[k.toString()] = parsed;
      });
    }
    return MissingEntityPolicy(
      createMissingHouses: json['create_missing_houses'] as bool? ?? false,
      requireBoilerHouseForNewHouse:
          json['require_boiler_house_for_new_house'] as bool? ?? true,
      createMissingAccounts: json['create_missing_accounts'] as bool? ?? true,
      houseBoilerMap: map,
    );
  }
}

/// Индивидуальное решение оператора по отсутствующему дому.
class MissingHouseAction {
  /// `'create'` или `'skip'`.
  final String action;
  final int? boilerHouseId;

  const MissingHouseAction({
    this.action = 'skip',
    this.boilerHouseId,
  });

  bool get isCreate => action == 'create';
  bool get isSkip => action != 'create';

  MissingHouseAction copyWith({
    String? action,
    int? boilerHouseId,
    bool clearBoilerHouse = false,
  }) =>
      MissingHouseAction(
        action: action ?? this.action,
        boilerHouseId:
            clearBoilerHouse ? null : (boilerHouseId ?? this.boilerHouseId),
      );

  Map<String, dynamic> toJson() => {
        'action': action,
        if (boilerHouseId != null) 'boiler_house_id': boilerHouseId,
      };

  factory MissingHouseAction.fromJson(Map<String, dynamic> json) =>
      MissingHouseAction(
        action: json['action']?.toString() == 'create' ? 'create' : 'skip',
        boilerHouseId: (json['boiler_house_id'] as num?)?.toInt(),
      );
}

/// Точечные ручные правки оператора из интерактивного предпросмотра Dry-Run.
///
/// Сериализуется как `item_overrides` внутри `ImportUpdatePolicy`.
class ItemOverrides {
  final Set<String> excludedItems;
  final Map<String, FieldUpdateMode> itemModes;
  final Map<String, Map<String, FieldUpdateMode>> fieldOverrides;

  /// `address / address_key` -> `int` (chosen location_id) или `'skip'`.
  final Map<String, Object> ambiguousResolutions;

  /// `address / address_key` -> [MissingHouseAction].
  final Map<String, MissingHouseAction> missingHouseActions;

  const ItemOverrides({
    this.excludedItems = const {},
    this.itemModes = const {},
    this.fieldOverrides = const {},
    this.ambiguousResolutions = const {},
    this.missingHouseActions = const {},
  });

  bool get isEmpty =>
      excludedItems.isEmpty &&
      itemModes.isEmpty &&
      fieldOverrides.isEmpty &&
      ambiguousResolutions.isEmpty &&
      missingHouseActions.isEmpty;

  bool get isNotEmpty => !isEmpty;

  int get totalOverridesCount {
    var fieldCount = 0;
    for (final m in fieldOverrides.values) {
      fieldCount += m.length;
    }
    return excludedItems.length +
        itemModes.length +
        fieldCount +
        ambiguousResolutions.length +
        missingHouseActions.length;
  }

  bool isExcluded(String itemKey) => excludedItems.contains(itemKey);

  FieldUpdateMode? itemModeFor(String itemKey) => itemModes[itemKey];

  FieldUpdateMode? fieldModeFor(String itemKey, String fieldName) =>
      fieldOverrides[itemKey]?[fieldName];

  Object? ambiguousResolutionFor(String address, [String? addressKey]) =>
      ambiguousResolutions[address] ??
      (addressKey != null ? ambiguousResolutions[addressKey] : null);

  MissingHouseAction? missingHouseActionFor(
    String address, [
    String? addressKey,
  ]) =>
      missingHouseActions[address] ??
      (addressKey != null ? missingHouseActions[addressKey] : null);

  ItemOverrides copyWith({
    Set<String>? excludedItems,
    Map<String, FieldUpdateMode>? itemModes,
    Map<String, Map<String, FieldUpdateMode>>? fieldOverrides,
    Map<String, Object>? ambiguousResolutions,
    Map<String, MissingHouseAction>? missingHouseActions,
  }) =>
      ItemOverrides(
        excludedItems:
            excludedItems ?? Set<String>.from(this.excludedItems),
        itemModes:
            itemModes ?? Map<String, FieldUpdateMode>.from(this.itemModes),
        fieldOverrides: fieldOverrides ??
            this.fieldOverrides.map(
                  (k, v) => MapEntry(k, Map<String, FieldUpdateMode>.from(v)),
                ),
        ambiguousResolutions: ambiguousResolutions ??
            Map<String, Object>.from(this.ambiguousResolutions),
        missingHouseActions: missingHouseActions ??
            Map<String, MissingHouseAction>.from(this.missingHouseActions),
      );

  ItemOverrides setExcluded(String itemKey, bool excluded) {
    final next = Set<String>.from(excludedItems);
    if (excluded) {
      next.add(itemKey);
    } else {
      next.remove(itemKey);
    }
    return copyWith(excludedItems: next);
  }

  ItemOverrides setExcludedBulk(Iterable<String> keys, bool excluded) {
    final next = Set<String>.from(excludedItems);
    if (excluded) {
      next.addAll(keys);
    } else {
      next.removeAll(keys);
    }
    return copyWith(excludedItems: next);
  }

  ItemOverrides setItemMode(String itemKey, FieldUpdateMode? mode) {
    final next = Map<String, FieldUpdateMode>.from(itemModes);
    if (mode == null) {
      next.remove(itemKey);
    } else {
      next[itemKey] = mode;
    }
    return copyWith(itemModes: next);
  }

  ItemOverrides setFieldOverride(
    String itemKey,
    String fieldName,
    FieldUpdateMode? mode,
  ) {
    final next = fieldOverrides.map(
      (k, v) => MapEntry(k, Map<String, FieldUpdateMode>.from(v)),
    );
    if (mode == null) {
      next[itemKey]?.remove(fieldName);
      if (next[itemKey]?.isEmpty ?? false) {
        next.remove(itemKey);
      }
    } else {
      next.putIfAbsent(itemKey, () => {})[fieldName] = mode;
    }
    return copyWith(fieldOverrides: next);
  }

  ItemOverrides setAmbiguousResolution(String addressKeyOrName, Object? value) {
    final next = Map<String, Object>.from(ambiguousResolutions);
    if (value == null) {
      next.remove(addressKeyOrName);
    } else {
      next[addressKeyOrName] = value;
    }
    return copyWith(ambiguousResolutions: next);
  }

  ItemOverrides setMissingHouseAction(
    String addressKeyOrName,
    MissingHouseAction? action,
  ) {
    final next = Map<String, MissingHouseAction>.from(missingHouseActions);
    if (action == null) {
      next.remove(addressKeyOrName);
    } else {
      next[addressKeyOrName] = action;
    }
    return copyWith(missingHouseActions: next);
  }

  Map<String, dynamic> toJson() => {
        if (excludedItems.isNotEmpty)
          'excluded_items': excludedItems.toList()..sort(),
        if (itemModes.isNotEmpty)
          'item_modes': itemModes.map((k, v) => MapEntry(k, v.apiValue)),
        if (fieldOverrides.isNotEmpty)
          'field_overrides': fieldOverrides.map(
            (k, v) => MapEntry(
              k,
              v.map((fk, fv) => MapEntry(fk, fv.apiValue)),
            ),
          ),
        if (ambiguousResolutions.isNotEmpty)
          'ambiguous_resolutions': ambiguousResolutions,
        if (missingHouseActions.isNotEmpty)
          'missing_house_actions': missingHouseActions.map(
            (k, v) => MapEntry(k, v.toJson()),
          ),
      };

  factory ItemOverrides.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const ItemOverrides();
    final excl = ((json['excluded_items'] as List?) ?? const [])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toSet();
    final iModes = <String, FieldUpdateMode>{};
    if (json['item_modes'] is Map) {
      (json['item_modes'] as Map).forEach((k, v) {
        iModes[k.toString()] = FieldUpdateMode.fromApi(v?.toString());
      });
    }
    final fOvr = <String, Map<String, FieldUpdateMode>>{};
    if (json['field_overrides'] is Map) {
      (json['field_overrides'] as Map).forEach((k, v) {
        if (v is Map) {
          final inner = <String, FieldUpdateMode>{};
          v.forEach((fk, fv) {
            inner[fk.toString()] = FieldUpdateMode.fromApi(fv?.toString());
          });
          if (inner.isNotEmpty) fOvr[k.toString()] = inner;
        }
      });
    }
    final amb = <String, Object>{};
    if (json['ambiguous_resolutions'] is Map) {
      (json['ambiguous_resolutions'] as Map).forEach((k, v) {
        if (v is num) {
          amb[k.toString()] = v.toInt();
        } else if (v?.toString() == 'skip') {
          amb[k.toString()] = 'skip';
        }
      });
    }
    final miss = <String, MissingHouseAction>{};
    if (json['missing_house_actions'] is Map) {
      (json['missing_house_actions'] as Map).forEach((k, v) {
        if (v is Map) {
          miss[k.toString()] =
              MissingHouseAction.fromJson(v.cast<String, dynamic>());
        }
      });
    }
    return ItemOverrides(
      excludedItems: excl,
      itemModes: iModes,
      fieldOverrides: fOvr,
      ambiguousResolutions: amb,
      missingHouseActions: miss,
    );
  }
}

/// Единая политика импорта — зеркалирует `ImportUpdatePolicy` на бэкенде.
class ImportUpdatePolicy {
  final String? presetId;
  final EntityFieldPolicy houses;
  final EntityFieldPolicy accounts;
  final EntityFieldPolicy paymentDocuments;
  final MissingEntityPolicy missing;
  final ItemOverrides? itemOverrides;

  const ImportUpdatePolicy({
    this.presetId,
    this.houses = const EntityFieldPolicy(),
    this.accounts = const EntityFieldPolicy(),
    this.paymentDocuments = const EntityFieldPolicy(),
    this.missing = const MissingEntityPolicy(),
    this.itemOverrides,
  });

  EntityFieldPolicy entityPolicy(String entityKey) => switch (entityKey) {
        'houses' => houses,
        'accounts' => accounts,
        'payment_documents' => paymentDocuments,
        _ => const EntityFieldPolicy(),
      };

  FieldUpdateMode modeFor(String entityKey, String fieldKey) =>
      entityPolicy(entityKey).modeFor(fieldKey);

  ImportUpdatePolicy copyWith({
    String? presetId,
    bool clearPresetId = false,
    EntityFieldPolicy? houses,
    EntityFieldPolicy? accounts,
    EntityFieldPolicy? paymentDocuments,
    MissingEntityPolicy? missing,
    ItemOverrides? itemOverrides,
    bool clearItemOverrides = false,
  }) =>
      ImportUpdatePolicy(
        presetId: clearPresetId ? null : (presetId ?? this.presetId),
        houses: houses ?? this.houses,
        accounts: accounts ?? this.accounts,
        paymentDocuments: paymentDocuments ?? this.paymentDocuments,
        missing: missing ?? this.missing,
        itemOverrides: clearItemOverrides
            ? null
            : (itemOverrides ?? this.itemOverrides),
      );

  ImportUpdatePolicy withEntityPolicy(
    String entityKey,
    EntityFieldPolicy updated, {
    bool clearPresetId = true,
  }) {
    return switch (entityKey) {
      'houses' => copyWith(houses: updated, clearPresetId: clearPresetId),
      'accounts' => copyWith(accounts: updated, clearPresetId: clearPresetId),
      'payment_documents' =>
        copyWith(paymentDocuments: updated, clearPresetId: clearPresetId),
      _ => this,
    };
  }

  /// Сколько полей в переданном списке имеют каждый из трёх режимов.
  ({int overwrite, int fillEmpty, int skip}) countModes(
    List<ImportEntityCatalog> entities,
  ) {
    var ow = 0;
    var fe = 0;
    var sk = 0;
    for (final entity in entities) {
      for (final group in entity.groups) {
        for (final field in group.fields) {
          switch (modeFor(entity.key, field.key)) {
            case FieldUpdateMode.overwrite:
              ow++;
            case FieldUpdateMode.fillEmpty:
              fe++;
            case FieldUpdateMode.skip:
              sk++;
          }
        }
      }
    }
    return (overwrite: ow, fillEmpty: fe, skip: sk);
  }

  bool hasOverwriteIn(List<ImportEntityCatalog> entities) =>
      countModes(entities).overwrite > 0;

  Map<String, dynamic> toJson() => {
        if (presetId != null && presetId!.isNotEmpty) 'preset_id': presetId,
        'houses': houses.toJson(),
        'accounts': accounts.toJson(),
        'payment_documents': paymentDocuments.toJson(),
        'missing': missing.toJson(),
        if (itemOverrides != null && itemOverrides!.isNotEmpty)
          'item_overrides': itemOverrides!.toJson(),
      };

  String toJsonString() => jsonEncode(toJson());

  factory ImportUpdatePolicy.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const ImportUpdatePolicy();
    final rawOvr = json['item_overrides'];
    final parsedOvr = rawOvr is Map
        ? ItemOverrides.fromJson(rawOvr.cast<String, dynamic>())
        : null;
    return ImportUpdatePolicy(
      presetId: json['preset_id']?.toString(),
      houses: EntityFieldPolicy.fromJson(
        (json['houses'] as Map?)?.cast<String, dynamic>(),
      ),
      accounts: EntityFieldPolicy.fromJson(
        (json['accounts'] as Map?)?.cast<String, dynamic>(),
      ),
      paymentDocuments: EntityFieldPolicy.fromJson(
        (json['payment_documents'] as Map?)?.cast<String, dynamic>(),
      ),
      missing: MissingEntityPolicy.fromJson(
        (json['missing'] as Map?)?.cast<String, dynamic>(),
      ),
      itemOverrides: (parsedOvr != null && parsedOvr.isNotEmpty)
          ? parsedOvr
          : null,
    );
  }
}

/// Описание одного поля каталога политики.
class ImportFieldMeta {
  final String key;
  final String label;
  final String group;
  final String groupLabel;
  final List<String> scenarios;
  final String? description;

  const ImportFieldMeta({
    required this.key,
    required this.label,
    required this.group,
    required this.groupLabel,
    required this.scenarios,
    this.description,
  });

  factory ImportFieldMeta.fromJson(Map<String, dynamic> json) =>
      ImportFieldMeta(
        key: json['key']?.toString() ?? '',
        label: json['label']?.toString() ?? '',
        group: json['group']?.toString() ?? '',
        groupLabel: json['group_label']?.toString() ?? '',
        scenarios: ((json['scenarios'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        description: json['description']?.toString(),
      );
}

class ImportFieldGroupMeta {
  final String key;
  final String label;
  final List<ImportFieldMeta> fields;

  const ImportFieldGroupMeta({
    required this.key,
    required this.label,
    required this.fields,
  });

  factory ImportFieldGroupMeta.fromJson(Map<String, dynamic> json) =>
      ImportFieldGroupMeta(
        key: json['key']?.toString() ?? '',
        label: json['label']?.toString() ?? '',
        fields: ((json['fields'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => ImportFieldMeta.fromJson(e.cast<String, dynamic>()))
            .toList(),
      );
}

class ImportEntityCatalog {
  final String key;
  final String label;
  final List<ImportFieldGroupMeta> groups;

  const ImportEntityCatalog({
    required this.key,
    required this.label,
    required this.groups,
  });

  Iterable<ImportFieldMeta> get allFields sync* {
    for (final g in groups) {
      yield* g.fields;
    }
  }

  factory ImportEntityCatalog.fromJson(String key, Map<String, dynamic> json) =>
      ImportEntityCatalog(
        key: key,
        label: json['label']?.toString() ?? key,
        groups: ((json['groups'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => ImportFieldGroupMeta.fromJson(e.cast<String, dynamic>()))
            .toList(),
      );
}

class ImportPresetMeta {
  final String id;
  final String label;
  final String description;
  final List<String> recommendedFor;
  final ImportUpdatePolicy policy;

  const ImportPresetMeta({
    required this.id,
    required this.label,
    required this.description,
    required this.recommendedFor,
    required this.policy,
  });

  factory ImportPresetMeta.fromJson(Map<String, dynamic> json) =>
      ImportPresetMeta(
        id: json['id']?.toString() ?? '',
        label: json['label']?.toString() ?? '',
        description: json['description']?.toString() ?? '',
        recommendedFor: ((json['recommended_for'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        policy: ImportUpdatePolicy.fromJson(
          (json['policy'] as Map?)?.cast<String, dynamic>(),
        ),
      );
}

/// Полная схема каталога полей и пресетов с бэкенда (+ встроенный fallback).
class ImportPolicySchema {
  final List<ImportEntityCatalog> entities;
  final List<ImportPresetMeta> presets;

  const ImportPolicySchema({
    required this.entities,
    required this.presets,
  });

  factory ImportPolicySchema.fromJson(Map<String, dynamic> json) {
    final catalog = (json['catalog'] as Map?)?.cast<String, dynamic>() ?? const {};
    final rawEntities =
        (catalog['entities'] as Map?)?.cast<String, dynamic>() ?? const {};
    const orderedKeys = ['houses', 'accounts', 'payment_documents'];
    final entities = <ImportEntityCatalog>[];
    for (final k in orderedKeys) {
      final raw = rawEntities[k];
      if (raw is Map) {
        entities.add(ImportEntityCatalog.fromJson(k, raw.cast<String, dynamic>()));
      }
    }
    for (final entry in rawEntities.entries) {
      if (!orderedKeys.contains(entry.key) && entry.value is Map) {
        entities.add(
          ImportEntityCatalog.fromJson(
            entry.key,
            (entry.value as Map).cast<String, dynamic>(),
          ),
        );
      }
    }
    final presets = ((json['presets'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => ImportPresetMeta.fromJson(e.cast<String, dynamic>()))
        .toList();

    if (entities.isEmpty || presets.isEmpty) {
      return ImportPolicySchema.fallback();
    }
    return ImportPolicySchema(entities: entities, presets: presets);
  }

  /// Сущности и поля, относящиеся к указанному сценарию (напр. `xls`, `gis_portal`).
  List<ImportEntityCatalog> entitiesForScenario(String scenarioTag) {
    final out = <ImportEntityCatalog>[];
    for (final entity in entities) {
      final groups = <ImportFieldGroupMeta>[];
      for (final group in entity.groups) {
        final matched = group.fields
            .where((f) => f.scenarios.contains(scenarioTag))
            .toList();
        if (matched.isNotEmpty) {
          groups.add(ImportFieldGroupMeta(
            key: group.key,
            label: group.label,
            fields: matched,
          ));
        }
      }
      if (groups.isNotEmpty) {
        out.add(ImportEntityCatalog(
          key: entity.key,
          label: entity.label,
          groups: groups,
        ));
      }
    }
    return out;
  }

  ImportPresetMeta? presetById(String id) {
    for (final p in presets) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Человекочитаемое название поля по ключу `entity.field` или `field`.
  String fieldLabel(String key) {
    final dot = key.indexOf('.');
    final entityKey = dot > 0 ? key.substring(0, dot) : null;
    final fieldKey = dot > 0 ? key.substring(dot + 1) : key;
    for (final e in entities) {
      if (entityKey != null && e.key != entityKey) continue;
      for (final f in e.allFields) {
        if (f.key == fieldKey) return f.label;
      }
    }
    return fieldKey;
  }

  /// Встроенный каталог — точное зеркало `IMPORT_FIELD_CATALOG` и `IMPORT_PRESETS`.
  factory ImportPolicySchema.fallback() {
    ImportFieldGroupMeta grp(
      String key,
      String label,
      List<(String, String, List<String>, String?)> specs,
    ) =>
        ImportFieldGroupMeta(
          key: key,
          label: label,
          fields: [
            for (final s in specs)
              ImportFieldMeta(
                key: s.$1,
                label: s.$2,
                group: key,
                groupLabel: label,
                scenarios: s.$3,
                description: s.$4,
              ),
          ],
        );

    final entities = <ImportEntityCatalog>[
      ImportEntityCatalog(
        key: 'houses',
        label: 'Дома (МКД)',
        groups: [
          grp('identity', 'Идентификаторы и адрес', [
            ('name', 'Адрес / название дома', ['gis_mkd', 'gis_portal', 'xls', 'data_import'], null),
            ('fias_house_guid', 'ФИАС GUID дома', ['gis_mkd', 'gis_portal', 'data_import'], 'Глобальный идентификатор дома по ФИАС'),
            ('fias_ao_guid', 'ФИАС GUID адресного объекта', ['gis_mkd', 'gis_portal', 'data_import'], null),
            ('cadastral_number', 'Кадастровый номер дома', ['gis_mkd', 'gis_portal', 'data_import'], null),
            ('gis_oktmo', 'ОКТМО', ['gis_mkd', 'gis_portal'], null),
          ]),
          grp('relations', 'Привязки инфраструктуры', [
            ('boiler_house_id', 'Котельная', ['gis_mkd', 'gis_portal', 'xls', 'data_import'], 'Привязка дома к котельной'),
            ('management_company_id', 'Управляющая компания', ['data_import'], null),
          ]),
          grp('specs', 'Технические характеристики', [
            ('total_area', 'Общая площадь дома, м²', ['gis_mkd', 'data_import'], null),
            ('floors', 'Количество этажей', ['gis_mkd', 'data_import'], null),
            ('underground_floors', 'Подземных этажей', ['gis_mkd'], null),
            ('year_built', 'Год постройки', ['gis_mkd', 'data_import'], null),
            ('entrances_count', 'Количество подъездов', ['gis_mkd', 'data_import'], null),
            ('rooms', 'Количество квартир', ['gis_mkd', 'data_import'], null),
            ('nonliving_count', 'Количество нежилых помещений', ['gis_mkd'], null),
            ('nonliving_area', 'Площадь нежилых помещений, м²', ['gis_mkd'], null),
            ('residents_count', 'Количество жильцов', ['gis_mkd', 'data_import'], null),
          ]),
          grp('gis_meta', 'Сведения ГИС ЖКХ', [
            ('gis_state', 'Состояние дома', ['gis_mkd'], null),
            ('gis_lifecycle_stage', 'Стадия жизненного цикла', ['gis_mkd'], null),
            ('gis_timezone', 'Часовая зона (Olson)', ['gis_mkd'], null),
            ('gis_cultural_heritage', 'Объект культурного наследия', ['gis_mkd'], null),
            ('gis_federal_property', 'Собственность субъекта РФ', ['gis_mkd', 'gis_portal'], null),
            ('gis_municipal_property', 'Муниципальная собственность', ['gis_mkd', 'gis_portal'], null),
            ('gis_hostel_type', 'Тип общежития', ['gis_mkd', 'gis_portal'], null),
          ]),
        ],
      ),
      ImportEntityCatalog(
        key: 'accounts',
        label: 'Лицевые счета',
        groups: [
          grp('identifiers', 'Идентификаторы', [
            ('account_number', 'Номер лицевого счёта', ['gis_ls', 'gis_portal', 'apartments', 'xls', 'data_import'], 'Уникальный номер ЛС в рамках организации'),
            ('jku_identifier', 'Идентификатор ЖКУ', ['gis_ls', 'gis_portal', 'apartments', 'xls', 'data_import'], 'Ключевой идентификатор ГИС ЖКХ для начислений и ПД'),
            ('gis_els', 'Единый лицевой счёт (ЕЛС)', ['gis_ls', 'gis_portal', 'apartments'], 'Уникальный ЕЛС портала ГИС ЖКХ'),
            ('cadastral_number', 'Кадастровый номер помещения', ['gis_mkd', 'gis_ls', 'gis_portal', 'apartments'], null),
          ]),
          grp('consumer', 'Потребитель и контакты', [
            ('fio', 'ФИО потребителя', ['gis_ls', 'gis_portal', 'apartments', 'xls', 'data_import'], null),
            ('gis_last_name', 'Фамилия', ['gis_ls', 'gis_portal', 'apartments', 'xls'], null),
            ('gis_first_name', 'Имя', ['gis_ls', 'gis_portal', 'apartments', 'xls'], null),
            ('gis_middle_name', 'Отчество', ['gis_ls', 'gis_portal', 'apartments', 'xls'], null),
            ('phone', 'Телефон', ['apartments', 'data_import'], null),
            ('email', 'Электронная почта', ['apartments', 'data_import'], null),
          ]),
          grp('premises', 'Адрес и помещение', [
            ('location_id', 'Привязка к дому', ['gis_mkd', 'gis_ls', 'gis_portal', 'apartments', 'xls', 'data_import'], null),
            ('address', 'Адрес помещения', ['gis_ls', 'apartments', 'xls', 'data_import'], null),
            ('gis_premises_type', 'Тип помещения', ['gis_mkd', 'gis_ls', 'gis_portal', 'apartments'], null),
            ('gis_premises_number', 'Номер квартиры / помещения', ['gis_mkd', 'gis_ls', 'gis_portal', 'apartments', 'xls'], null),
            ('gis_premise_unique_number', 'Уникальный номер помещения ГИС ЖКХ', ['gis_ls', 'gis_portal'], null),
            ('gis_room_number', 'Номер комнаты', ['gis_mkd', 'gis_ls', 'gis_portal', 'apartments'], null),
            ('gis_entrance_number', 'Номер подъезда', ['gis_mkd', 'apartments'], null),
            ('gis_premises_characteristic', 'Характеристика помещения', ['gis_mkd', 'apartments'], null),
            ('gis_payment_share', 'Доля внесения платы, %', ['gis_ls', 'gis_portal', 'apartments'], null),
            ('gis_common_property', 'Общее имущество МКД', ['gis_mkd'], null),
          ]),
          grp('areas_and_people', 'Площади и проживающие', [
            ('area', 'Общая площадь, м²', ['gis_mkd', 'gis_ls', 'gis_portal', 'apartments', 'xls', 'data_import'], null),
            ('living_area', 'Жилая площадь, м²', ['gis_mkd', 'gis_ls', 'gis_portal', 'apartments'], null),
            ('heated_area', 'Отапливаемая площадь, м²', ['gis_ls', 'gis_portal', 'apartments'], null),
            ('residents_count', 'Количество проживающих', ['gis_ls', 'gis_portal', 'apartments', 'xls'], null),
            ('rooms_count', 'Количество комнат', ['gis_mkd', 'apartments'], null),
          ]),
          grp('documents', 'Документы и реквизиты потребителя', [
            ('gis_snils', 'СНИЛС', ['gis_ls', 'gis_portal', 'apartments'], null),
            ('gis_doc_type', 'Вид документа', ['gis_ls', 'gis_portal', 'apartments'], null),
            ('gis_doc_series', 'Серия документа', ['gis_ls', 'gis_portal', 'apartments'], null),
            ('gis_doc_number', 'Номер документа', ['gis_ls', 'gis_portal', 'apartments'], null),
            ('gis_doc_date', 'Дата выдачи документа', ['gis_ls', 'gis_portal', 'apartments'], null),
            ('gis_ogrn', 'ОГРН / ОГРНИП', ['gis_ls', 'gis_portal', 'apartments'], null),
            ('gis_nza', 'НЗА (ФПИЮЛ)', ['gis_ls', 'gis_portal'], null),
            ('gis_kpp', 'КПП', ['gis_ls', 'gis_portal', 'apartments'], null),
          ]),
          grp('status_and_flags', 'Статус и флаги ГИС ЖКХ', [
            ('status', 'Статус лицевого счёта', ['gis_ls', 'apartments', 'xls', 'data_import'], null),
            ('service_type', 'Тип услуги', ['apartments', 'xls', 'data_import'], null),
            ('open_date', 'Дата открытия ЛС', ['gis_ls', 'data_import'], null),
            ('close_date', 'Дата закрытия ЛС', ['gis_ls', 'data_import'], null),
            ('gis_account_type', 'Тип ЛС (ГИС)', ['gis_ls', 'gis_portal', 'apartments'], null),
            ('gis_is_tenant', 'Является нанимателем', ['gis_ls', 'gis_portal'], null),
            ('gis_is_split', 'ЛС на помещение разделены', ['gis_ls', 'gis_portal'], null),
            ('gis_confirmed', 'Информация подтверждена поставщиком', ['gis_mkd', 'apartments'], null),
          ]),
        ],
      ),
      ImportEntityCatalog(
        key: 'payment_documents',
        label: 'Платёжные документы',
        groups: [
          grp('charges', 'Начисления и долги', [
            ('financial_amounts', 'Суммы начислений, долгов и оплат', ['xls', 'gis_pd', 'data_import'], 'Долги, начисления, оплаты и перерасчёты по услугам'),
            ('residents_count', 'Количество жильцов в ПД', ['xls'], null),
          ]),
          grp('gis_pd', 'Идентификаторы и реквизиты ПД (ГИС)', [
            ('gis_pd_identifier', 'Идентификатор ПД (ГИС)', ['gis_pd'], null),
            ('gis_pd_number', 'Номер платёжного документа', ['gis_pd'], null),
            ('gis_pd_type', 'Тип ПД (Текущий / Долговой)', ['gis_pd'], null),
            ('gis_total_due', 'Итого к оплате (ГИС)', ['gis_pd'], null),
            ('gis_capital_fields', 'Взнос на капитальный ремонт (Раздел 7)', ['gis_pd'], null),
            ('gis_payments_meta', 'Аванс, оплаты, субсидии и доп. сведения ПД', ['gis_pd'], null),
          ]),
        ],
      ),
    ];

    final presets = <ImportPresetMeta>[
      const ImportPresetMeta(
        id: 'safe_fill_empty',
        label: 'Только пустые',
        description:
            'Безопасно: заполняет только пустые поля, не перезаписывает ручные правки.',
        recommendedFor: ['gis_portal', 'apartments', 'gis_mkd', 'gis_ls', 'data_import'],
        policy: ImportUpdatePolicy(
          presetId: 'safe_fill_empty',
          houses: EntityFieldPolicy(defaultMode: FieldUpdateMode.fillEmpty),
          accounts: EntityFieldPolicy(defaultMode: FieldUpdateMode.fillEmpty),
          paymentDocuments: EntityFieldPolicy(defaultMode: FieldUpdateMode.fillEmpty),
          missing: MissingEntityPolicy(createMissingHouses: false),
        ),
      ),
      const ImportPresetMeta(
        id: 'gis_authoritative',
        label: 'Актуализация ГИС',
        description:
            'Перезаписывает ГИС-идентификаторы и характеристики (ФИАС, ОКТМО, ЕЛС, ЖКУ, кадастр), сохраняя котельные и контакты.',
        recommendedFor: ['gis_portal', 'gis_mkd', 'gis_ls', 'gis_pd'],
        policy: ImportUpdatePolicy(
          presetId: 'gis_authoritative',
          houses: EntityFieldPolicy(
            defaultMode: FieldUpdateMode.fillEmpty,
            fields: {
              'name': FieldUpdateMode.skip,
              'boiler_house_id': FieldUpdateMode.skip,
              'management_company_id': FieldUpdateMode.skip,
              'fias_house_guid': FieldUpdateMode.overwrite,
              'fias_ao_guid': FieldUpdateMode.overwrite,
              'cadastral_number': FieldUpdateMode.overwrite,
              'gis_oktmo': FieldUpdateMode.overwrite,
              'total_area': FieldUpdateMode.overwrite,
              'floors': FieldUpdateMode.overwrite,
              'underground_floors': FieldUpdateMode.overwrite,
              'year_built': FieldUpdateMode.overwrite,
              'entrances_count': FieldUpdateMode.overwrite,
              'rooms': FieldUpdateMode.overwrite,
              'nonliving_count': FieldUpdateMode.overwrite,
              'nonliving_area': FieldUpdateMode.overwrite,
              'gis_state': FieldUpdateMode.overwrite,
              'gis_lifecycle_stage': FieldUpdateMode.overwrite,
              'gis_timezone': FieldUpdateMode.overwrite,
              'gis_cultural_heritage': FieldUpdateMode.overwrite,
              'gis_federal_property': FieldUpdateMode.overwrite,
              'gis_municipal_property': FieldUpdateMode.overwrite,
              'gis_hostel_type': FieldUpdateMode.overwrite,
            },
          ),
          accounts: EntityFieldPolicy(
            defaultMode: FieldUpdateMode.fillEmpty,
            fields: {
              'jku_identifier': FieldUpdateMode.overwrite,
              'gis_els': FieldUpdateMode.overwrite,
              'cadastral_number': FieldUpdateMode.overwrite,
              'gis_account_type': FieldUpdateMode.overwrite,
              'gis_is_tenant': FieldUpdateMode.overwrite,
              'gis_is_split': FieldUpdateMode.overwrite,
              'gis_confirmed': FieldUpdateMode.overwrite,
              'gis_premises_type': FieldUpdateMode.overwrite,
              'gis_premises_characteristic': FieldUpdateMode.overwrite,
              'gis_payment_share': FieldUpdateMode.overwrite,
              'gis_common_property': FieldUpdateMode.overwrite,
              'gis_snils': FieldUpdateMode.overwrite,
              'gis_doc_type': FieldUpdateMode.overwrite,
              'gis_doc_series': FieldUpdateMode.overwrite,
              'gis_doc_number': FieldUpdateMode.overwrite,
              'gis_doc_date': FieldUpdateMode.overwrite,
              'gis_ogrn': FieldUpdateMode.overwrite,
              'gis_nza': FieldUpdateMode.overwrite,
              'gis_kpp': FieldUpdateMode.overwrite,
              'phone': FieldUpdateMode.skip,
              'email': FieldUpdateMode.skip,
              'location_id': FieldUpdateMode.skip,
              'address': FieldUpdateMode.skip,
              'service_type': FieldUpdateMode.skip,
            },
          ),
          paymentDocuments: EntityFieldPolicy(
            defaultMode: FieldUpdateMode.fillEmpty,
            fields: {
              'financial_amounts': FieldUpdateMode.skip,
              'gis_pd_identifier': FieldUpdateMode.overwrite,
              'gis_pd_number': FieldUpdateMode.overwrite,
              'gis_pd_type': FieldUpdateMode.overwrite,
              'gis_total_due': FieldUpdateMode.overwrite,
              'gis_capital_fields': FieldUpdateMode.overwrite,
              'gis_payments_meta': FieldUpdateMode.overwrite,
            },
          ),
          missing: MissingEntityPolicy(createMissingHouses: false),
        ),
      ),
      const ImportPresetMeta(
        id: 'billing_safe',
        label: 'Биллинг без порчи ГИС',
        description:
            'Обновляет финансовые начисления ПД на месте, дополняет пустые поля счетов и не трогает реквизиты ГИС ЖКХ.',
        recommendedFor: ['xls'],
        policy: ImportUpdatePolicy(
          presetId: 'billing_safe',
          houses: EntityFieldPolicy(
            defaultMode: FieldUpdateMode.skip,
            fields: {
              'name': FieldUpdateMode.fillEmpty,
              'boiler_house_id': FieldUpdateMode.fillEmpty,
            },
          ),
          accounts: EntityFieldPolicy(
            defaultMode: FieldUpdateMode.fillEmpty,
            fields: {
              'residents_count': FieldUpdateMode.overwrite,
              'jku_identifier': FieldUpdateMode.fillEmpty,
              'fio': FieldUpdateMode.fillEmpty,
              'gis_last_name': FieldUpdateMode.fillEmpty,
              'gis_first_name': FieldUpdateMode.fillEmpty,
              'gis_middle_name': FieldUpdateMode.fillEmpty,
              'area': FieldUpdateMode.fillEmpty,
              'address': FieldUpdateMode.fillEmpty,
              'gis_premises_number': FieldUpdateMode.fillEmpty,
              'location_id': FieldUpdateMode.fillEmpty,
              'service_type': FieldUpdateMode.fillEmpty,
              'status': FieldUpdateMode.fillEmpty,
              'gis_els': FieldUpdateMode.skip,
              'cadastral_number': FieldUpdateMode.skip,
              'gis_account_type': FieldUpdateMode.skip,
              'gis_snils': FieldUpdateMode.skip,
              'gis_doc_type': FieldUpdateMode.skip,
              'gis_doc_series': FieldUpdateMode.skip,
              'gis_doc_number': FieldUpdateMode.skip,
              'gis_doc_date': FieldUpdateMode.skip,
              'gis_ogrn': FieldUpdateMode.skip,
              'gis_nza': FieldUpdateMode.skip,
              'gis_kpp': FieldUpdateMode.skip,
              'gis_confirmed': FieldUpdateMode.skip,
              'gis_premises_type': FieldUpdateMode.skip,
              'gis_premises_characteristic': FieldUpdateMode.skip,
              'gis_payment_share': FieldUpdateMode.skip,
              'phone': FieldUpdateMode.skip,
              'email': FieldUpdateMode.skip,
            },
          ),
          paymentDocuments: EntityFieldPolicy(
            defaultMode: FieldUpdateMode.fillEmpty,
            fields: {
              'financial_amounts': FieldUpdateMode.overwrite,
              'residents_count': FieldUpdateMode.overwrite,
              'gis_pd_identifier': FieldUpdateMode.skip,
              'gis_pd_number': FieldUpdateMode.skip,
              'gis_pd_type': FieldUpdateMode.skip,
              'gis_total_due': FieldUpdateMode.skip,
              'gis_capital_fields': FieldUpdateMode.skip,
              'gis_payments_meta': FieldUpdateMode.skip,
            },
          ),
          missing: MissingEntityPolicy(createMissingHouses: false),
        ),
      ),
      const ImportPresetMeta(
        id: 'full_overwrite',
        label: 'Перезаписать всё',
        description:
            'Перезаписывает все непустые поля из файла поверх текущих значений в базе (пустые ячейки ничего не стирают).',
        recommendedFor: ['gis_mkd', 'gis_ls', 'gis_pd', 'xls', 'apartments', 'data_import'],
        policy: ImportUpdatePolicy(
          presetId: 'full_overwrite',
          houses: EntityFieldPolicy(defaultMode: FieldUpdateMode.overwrite),
          accounts: EntityFieldPolicy(defaultMode: FieldUpdateMode.overwrite),
          paymentDocuments: EntityFieldPolicy(defaultMode: FieldUpdateMode.overwrite),
          missing: MissingEntityPolicy(createMissingHouses: false),
        ),
      ),
      const ImportPresetMeta(
        id: 'create_only',
        label: 'Только новые',
        description:
            'Создаёт только новые записи; существующие дома, счета и ПД не изменяются.',
        recommendedFor: ['gis_mkd', 'gis_ls', 'apartments', 'data_import'],
        policy: ImportUpdatePolicy(
          presetId: 'create_only',
          houses: EntityFieldPolicy(defaultMode: FieldUpdateMode.skip),
          accounts: EntityFieldPolicy(defaultMode: FieldUpdateMode.skip),
          paymentDocuments: EntityFieldPolicy(defaultMode: FieldUpdateMode.skip),
          missing: MissingEntityPolicy(createMissingHouses: false),
        ),
      ),
    ];

    return ImportPolicySchema(entities: entities, presets: presets);
  }
}

/// Сохранённый пользовательский профиль политики в SharedPreferences.
class SavedPolicyProfile {
  final String id;
  final String name;
  final String scenarioTag;
  final ImportUpdatePolicy policy;
  final DateTime savedAt;

  const SavedPolicyProfile({
    required this.id,
    required this.name,
    required this.scenarioTag,
    required this.policy,
    required this.savedAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'scenario_tag': scenarioTag,
        'policy': policy.toJson(),
        'saved_at': savedAt.toIso8601String(),
      };

  factory SavedPolicyProfile.fromJson(Map<String, dynamic> json) =>
      SavedPolicyProfile(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? 'Профиль',
        scenarioTag: json['scenario_tag']?.toString() ?? '',
        policy: ImportUpdatePolicy.fromJson(
          (json['policy'] as Map?)?.cast<String, dynamic>(),
        ),
        savedAt: DateTime.tryParse(json['saved_at']?.toString() ?? '') ??
            DateTime.now(),
      );
}

/// Сценарии единого Центра импорта.
enum ImportScenario {
  mkdTemplate,
  accountsTable,
  gisAccountsTemplate,
  gisPortalBundle,
  gisExtraTemplates,
  billingXls,
  legacyMigration;

  /// Ключ сценария в `IMPORT_FIELD_CATALOG`.
  String get scenarioTag => switch (this) {
        ImportScenario.mkdTemplate => 'gis_mkd',
        ImportScenario.accountsTable => 'apartments',
        ImportScenario.gisAccountsTemplate => 'gis_ls',
        ImportScenario.gisPortalBundle => 'gis_portal',
        ImportScenario.gisExtraTemplates => 'gis_pd',
        ImportScenario.billingXls => 'xls',
        ImportScenario.legacyMigration => 'data_import',
      };

  /// Номер основного шага (1..4) или 5 для вкладки миграции.
  int get stepIndex => switch (this) {
        ImportScenario.mkdTemplate => 0,
        ImportScenario.accountsTable => 1,
        ImportScenario.gisAccountsTemplate => 1,
        ImportScenario.gisPortalBundle => 2,
        ImportScenario.gisExtraTemplates => 2,
        ImportScenario.billingXls => 3,
        ImportScenario.legacyMigration => 4,
      };

  String get title => switch (this) {
        ImportScenario.mkdTemplate => 'Жилой фонд (МКД)',
        ImportScenario.accountsTable => 'Лицевые счета из таблицы',
        ImportScenario.gisAccountsTemplate => 'Шаблон ЛС ГИС ЖКХ',
        ImportScenario.gisPortalBundle => 'Портал ГИС ЖКХ и сверка',
        ImportScenario.gisExtraTemplates => 'ПД, квитирование и извещения ГИС',
        ImportScenario.billingXls => 'Начисления и оплаты (XLS)',
        ImportScenario.legacyMigration => 'Миграция / Прежняя БД',
      };

  String get defaultPresetId => switch (this) {
        ImportScenario.billingXls => 'billing_safe',
        ImportScenario.gisPortalBundle => 'safe_fill_empty',
        ImportScenario.gisExtraTemplates => 'gis_authoritative',
        _ => 'safe_fill_empty',
      };
}

/// Сводка готовности базы (`GET /api/v1/import/status-overview`).
class ImportOverviewStats {
  final int housesTotal;
  final int housesWithBoiler;
  final int housesWithFias;
  final int accountsTotal;
  final int accountsWithLocation;
  final int accountsWithEls;
  final int accountsWithJku;
  final String? lastXlsPeriod;
  final String? lastXlsSource;
  final int paymentDocumentsTotal;

  const ImportOverviewStats({
    this.housesTotal = 0,
    this.housesWithBoiler = 0,
    this.housesWithFias = 0,
    this.accountsTotal = 0,
    this.accountsWithLocation = 0,
    this.accountsWithEls = 0,
    this.accountsWithJku = 0,
    this.lastXlsPeriod,
    this.lastXlsSource,
    this.paymentDocumentsTotal = 0,
  });

  factory ImportOverviewStats.fromJson(Map<String, dynamic> json) =>
      ImportOverviewStats(
        housesTotal: (json['houses_total'] as num?)?.toInt() ?? 0,
        housesWithBoiler: (json['houses_with_boiler'] as num?)?.toInt() ?? 0,
        housesWithFias: (json['houses_with_fias'] as num?)?.toInt() ?? 0,
        accountsTotal: (json['accounts_total'] as num?)?.toInt() ?? 0,
        accountsWithLocation:
            (json['accounts_with_location'] as num?)?.toInt() ?? 0,
        accountsWithEls: (json['accounts_with_els'] as num?)?.toInt() ?? 0,
        accountsWithJku: (json['accounts_with_jku'] as num?)?.toInt() ?? 0,
        lastXlsPeriod: json['last_xls_period']?.toString(),
        lastXlsSource: json['last_xls_source']?.toString(),
        paymentDocumentsTotal:
            (json['payment_documents_total'] as num?)?.toInt() ?? 0,
      );
}

class MissingHouseItem {
  final String address;
  final String addressKey;
  final int rowsCount;

  const MissingHouseItem({
    required this.address,
    required this.addressKey,
    required this.rowsCount,
  });

  factory MissingHouseItem.fromJson(Map<String, dynamic> json) {
    final addr = json['address']?.toString() ?? '';
    final key = json['address_key']?.toString();
    return MissingHouseItem(
      address: addr,
      addressKey: (key != null && key.isNotEmpty) ? key : addr,
      rowsCount: (json['rows_count'] as num?)?.toInt() ?? 1,
    );
  }
}

class CreatedHouseItem {
  final String address;
  final String addressKey;
  final int rowsCount;
  final int? boilerHouseId;
  final String? boilerHouseName;

  const CreatedHouseItem({
    required this.address,
    required this.addressKey,
    required this.rowsCount,
    this.boilerHouseId,
    this.boilerHouseName,
  });

  factory CreatedHouseItem.fromJson(Map<String, dynamic> json) {
    final addr = json['address']?.toString() ?? '';
    final key = json['address_key']?.toString();
    return CreatedHouseItem(
      address: addr,
      addressKey: (key != null && key.isNotEmpty) ? key : addr,
      rowsCount: (json['rows_count'] as num?)?.toInt() ?? 1,
      boilerHouseId: (json['boiler_house_id'] as num?)?.toInt(),
      boilerHouseName: json['boiler_house_name']?.toString(),
    );
  }
}

class AmbiguousHouseItem {
  final String address;
  final String addressKey;
  final List<String> candidates;
  final List<PreviewHouseCandidate> candidateDetails;
  final int rowsCount;

  const AmbiguousHouseItem({
    required this.address,
    required this.addressKey,
    required this.candidates,
    this.candidateDetails = const [],
    required this.rowsCount,
  });

  factory AmbiguousHouseItem.fromJson(Map<String, dynamic> json) {
    final addr = json['address']?.toString() ?? '';
    final key = json['address_key']?.toString();
    final rawCands = (json['candidates'] as List?) ?? const [];
    final cands = <String>[];
    final details = <PreviewHouseCandidate>[];
    for (final c in rawCands) {
      if (c is Map) {
        final m = c.cast<String, dynamic>();
        final cand = PreviewHouseCandidate.fromJson(m);
        details.add(cand);
        cands.add(
          cand.name.isNotEmpty ? '${cand.name} (#${cand.id})' : '#${cand.id}',
        );
      } else {
        final parsedId = c is num ? c.toInt() : int.tryParse('$c');
        cands.add('#$c');
        if (parsedId != null) {
          details.add(PreviewHouseCandidate(id: parsedId, name: 'Дом #$parsedId'));
        }
      }
    }
    return AmbiguousHouseItem(
      address: addr,
      addressKey: (key != null && key.isNotEmpty) ? key : addr,
      candidates: cands,
      candidateDetails: details,
      rowsCount: (json['rows_count'] as num?)?.toInt() ?? 1,
    );
  }
}

class KeyCollisionItem {
  final String field;
  final String value;
  final String warning;
  final int? existingId;

  const KeyCollisionItem({
    required this.field,
    required this.value,
    required this.warning,
    this.existingId,
  });

  factory KeyCollisionItem.fromJson(Map<String, dynamic> json) =>
      KeyCollisionItem(
        field: json['field']?.toString() ?? '',
        value: json['value']?.toString() ?? '',
        warning: json['warning']?.toString() ?? '',
        existingId: (json['existing_id'] as num?)?.toInt(),
      );
}

/// Изменение одного поля («Было → Стало») в интерактивном предпросмотре Dry-Run.
class PreviewFieldChange {
  final String field;
  final String policyKey;
  final String fieldLabel;
  final FieldUpdateMode mode;
  final dynamic oldValue;
  final dynamic newValue;
  final bool applied;

  const PreviewFieldChange({
    required this.field,
    required this.policyKey,
    required this.fieldLabel,
    required this.mode,
    this.oldValue,
    this.newValue,
    required this.applied,
  });

  String get oldDisplay => formatPreviewValue(oldValue);
  String get newDisplay => formatPreviewValue(newValue);

  static String formatPreviewValue(dynamic v) {
    if (v == null) return '—';
    if (v is bool) return v ? 'Да' : 'Нет';
    final s = v.toString().trim();
    return s.isEmpty ? '—' : s;
  }

  factory PreviewFieldChange.fromJson(Map<String, dynamic> json) =>
      PreviewFieldChange(
        field: json['field']?.toString() ?? '',
        policyKey:
            json['policy_key']?.toString() ?? json['field']?.toString() ?? '',
        fieldLabel:
            json['field_label']?.toString() ?? json['field']?.toString() ?? '',
        mode: FieldUpdateMode.fromApi(json['mode']?.toString()),
        oldValue: json['old_value'],
        newValue: json['new_value'],
        applied: json['applied'] as bool? ?? false,
      );
}

/// Кандидат дома в БД для разрешения неоднозначного адреса (`ambiguous`).
class PreviewHouseCandidate {
  final int id;
  final String name;
  final int? boilerHouseId;
  final String? boilerHouseName;
  final String? fiasHouseGuid;

  const PreviewHouseCandidate({
    required this.id,
    required this.name,
    this.boilerHouseId,
    this.boilerHouseName,
    this.fiasHouseGuid,
  });

  factory PreviewHouseCandidate.fromJson(Map<String, dynamic> json) =>
      PreviewHouseCandidate(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: json['name']?.toString() ?? 'Дом #${json['id']}',
        boilerHouseId: (json['boiler_house_id'] as num?)?.toInt(),
        boilerHouseName: json['boiler_house_name']?.toString(),
        fiasHouseGuid: json['fias_house_guid']?.toString(),
      );
}

/// Данные о владельце конфликтующего ключа (в БД или ранее в этом же файле).
class PreviewOwnerInfo {
  final String source; // 'db' | 'file'
  final int? id;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final int? rowNo;
  final String? itemKey;

  const PreviewOwnerInfo({
    this.source = 'db',
    this.id,
    this.accountNumber,
    this.fio,
    this.address,
    this.rowNo,
    this.itemKey,
  });

  bool get isFromFile => source == 'file';

  factory PreviewOwnerInfo.fromJson(Map<String, dynamic> json) =>
      PreviewOwnerInfo(
        source: json['source']?.toString() ?? 'db',
        id: (json['id'] as num?)?.toInt(),
        accountNumber: json['account_number']?.toString(),
        fio: json['fio']?.toString(),
        address: json['address']?.toString(),
        rowNo: (json['row_no'] as num?)?.toInt(),
        itemKey: json['item_key']?.toString(),
      );
}

/// Детали конфликта, дубля, неоднозначного или отсутствующего дома.
class PreviewConflictDetails {
  /// `'key_collision' | 'intra_file_duplicate' | 'ambiguous_house' | 'missing_house'`.
  final String kind;
  final String? field;
  final String? fieldLabel;
  final dynamic value;
  final String? source;
  final PreviewOwnerInfo? existingOwner;
  final Map<String, dynamic>? fileRecord;
  final String? warning;
  final String? address;
  final String? addressKey;
  final int? rowsCount;
  final int? defaultBoilerHouseId;
  final String? defaultBoilerHouseName;
  final List<PreviewHouseCandidate> candidates;

  const PreviewConflictDetails({
    required this.kind,
    this.field,
    this.fieldLabel,
    this.value,
    this.source,
    this.existingOwner,
    this.fileRecord,
    this.warning,
    this.address,
    this.addressKey,
    this.rowsCount,
    this.defaultBoilerHouseId,
    this.defaultBoilerHouseName,
    this.candidates = const [],
  });

  factory PreviewConflictDetails.fromJson(Map<String, dynamic> json) {
    final rawOwner = json['existing_owner'];
    final rawFileRec = json['file_record'];
    final rawCands = (json['candidates'] as List?) ?? const [];
    return PreviewConflictDetails(
      kind: json['kind']?.toString() ?? '',
      field: json['field']?.toString(),
      fieldLabel: json['field_label']?.toString(),
      value: json['value'],
      source: json['source']?.toString(),
      existingOwner: rawOwner is Map
          ? PreviewOwnerInfo.fromJson(rawOwner.cast<String, dynamic>())
          : null,
      fileRecord:
          rawFileRec is Map ? rawFileRec.cast<String, dynamic>() : null,
      warning: json['warning']?.toString(),
      address: json['address']?.toString(),
      addressKey: json['address_key']?.toString(),
      rowsCount: (json['rows_count'] as num?)?.toInt(),
      defaultBoilerHouseId: (json['default_boiler_house_id'] as num?)?.toInt(),
      defaultBoilerHouseName: json['default_boiler_house_name']?.toString(),
      candidates: rawCands
          .whereType<Map>()
          .map(
            (e) => PreviewHouseCandidate.fromJson(e.cast<String, dynamic>()),
          )
          .toList(),
    );
  }
}

/// Один элемент интерактивного предпросмотра Dry-Run.
class PreviewItem {
  final String itemKey;

  /// `'house' | 'account' | 'payment_document'`.
  final String entity;

  /// `'create' | 'update' | 'skip' | 'duplicate' | 'conflict' | 'ambiguous' | 'missing_house'`.
  final String status;
  final String title;
  final String subtitle;
  final String? houseKey;
  final String? houseLabel;
  final int? existingId;
  final int? rowNo;
  final List<PreviewFieldChange> changes;
  final PreviewConflictDetails? conflictDetails;

  const PreviewItem({
    required this.itemKey,
    required this.entity,
    required this.status,
    required this.title,
    this.subtitle = '',
    this.houseKey,
    this.houseLabel,
    this.existingId,
    this.rowNo,
    this.changes = const [],
    this.conflictDetails,
  });

  bool get isProblematic =>
      status == 'conflict' ||
      status == 'duplicate' ||
      status == 'ambiguous' ||
      status == 'missing_house';

  bool get isConflictOrDuplicate =>
      status == 'conflict' || status == 'duplicate' || status == 'ambiguous';

  String get entityLabelRu => switch (entity) {
        'house' => 'Дом',
        'account' => 'Лицевой счёт',
        'payment_document' => 'Платёжный документ',
        _ => entity,
      };

  factory PreviewItem.fromJson(Map<String, dynamic> json) {
    final rawConflict = json['conflict_details'];
    return PreviewItem(
      itemKey: json['item_key']?.toString() ?? '',
      entity: json['entity']?.toString() ?? 'account',
      status: json['status']?.toString() ?? 'skip',
      title: json['title']?.toString() ?? '',
      subtitle: json['subtitle']?.toString() ?? '',
      houseKey: json['house_key']?.toString(),
      houseLabel: json['house_label']?.toString(),
      existingId: (json['existing_id'] as num?)?.toInt(),
      rowNo: (json['row_no'] as num?)?.toInt(),
      changes: ((json['changes'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => PreviewFieldChange.fromJson(e.cast<String, dynamic>()))
          .toList(),
      conflictDetails: rawConflict is Map
          ? PreviewConflictDetails.fromJson(rawConflict.cast<String, dynamic>())
          : null,
    );
  }
}

/// Метаданные предпросмотра (`preview_meta` при `dry_run=true`).
class PreviewMeta {
  final int totalItems;
  final int returnedItems;
  final bool truncated;
  final int previewLimit;
  final Map<String, int> countsByStatus;
  final Map<String, int> countsByEntity;

  const PreviewMeta({
    this.totalItems = 0,
    this.returnedItems = 0,
    this.truncated = false,
    this.previewLimit = 1000,
    this.countsByStatus = const {},
    this.countsByEntity = const {},
  });

  int countStatus(String status) => countsByStatus[status] ?? 0;

  int get conflictsAndDuplicatesTotal =>
      countStatus('conflict') +
      countStatus('duplicate') +
      countStatus('ambiguous');

  factory PreviewMeta.fromJson(Map<String, dynamic> json) {
    Map<String, int> parseMap(dynamic raw) {
      if (raw is! Map) return const {};
      final out = <String, int>{};
      raw.forEach((k, v) {
        out[k.toString()] = v is num ? v.toInt() : int.tryParse('$v') ?? 0;
      });
      return out;
    }

    return PreviewMeta(
      totalItems: (json['total_items'] as num?)?.toInt() ?? 0,
      returnedItems: (json['returned_items'] as num?)?.toInt() ?? 0,
      truncated: json['truncated'] as bool? ?? false,
      previewLimit: (json['preview_limit'] as num?)?.toInt() ?? 1000,
      countsByStatus: parseMap(json['counts_by_status']),
      countsByEntity: parseMap(json['counts_by_entity']),
    );
  }
}

final _baosnaPeriodFilenameRe =
    RegExp(r'baosna[_-]?(\d{2})(\d{2})(?:\D|$)', caseSensitive: false);
final _bd9MonthFilenameRe =
    RegExp(r'(?:2?bd9gisto(?:odn)?)_?(\d{2})(?:\D|$)', caseSensitive: false);

String _filenameBasename(String filename) {
  final parts = filename.split(RegExp(r'[/\\]'));
  return parts.isEmpty ? filename : parts.last;
}

/// Распознаёт период расчётного месяца из имени файла вида `baosna0325.XLS` -> `2025-03-01`.
DateTime? tryParseBaosnaPeriodFromFilename(String? filename) {
  if (filename == null || filename.trim().isEmpty) return null;
  final base = _filenameBasename(filename.trim());
  final match = _baosnaPeriodFilenameRe.firstMatch(base);
  if (match == null) return null;
  final mm = int.tryParse(match.group(1) ?? '');
  final yy = int.tryParse(match.group(2) ?? '');
  if (mm == null || yy == null || mm < 1 || mm > 12) return null;
  return DateTime(2000 + yy, mm, 1);
}

/// Распознаёт номер месяца `1..12` из имени файла оплат `BD9GISTO10.Xls`.
/// Намеренно игнорирует суффиксы копий браузера через дефис (`BD9GISTO-1.Xls`, `BD9GISTO-3.Xls`).
int? tryParseBd9MonthFromFilename(String? filename) {
  if (filename == null || filename.trim().isEmpty) return null;
  final base = _filenameBasename(filename.trim());
  final match = _bd9MonthFilenameRe.firstMatch(base);
  if (match == null) return null;
  final mm = int.tryParse(match.group(1) ?? '');
  if (mm == null || mm < 1 || mm > 12) return null;
  return mm;
}

/// Один пункт структурированной автодиагностики XLS-импорта (`diagnostics.items`).
class XlsDiagnosticItem {
  final String code;

  /// `'critical' | 'warning' | 'info'`.
  final String severity;
  final String title;
  final String message;
  final Map<String, dynamic> details;

  const XlsDiagnosticItem({
    required this.code,
    required this.severity,
    required this.title,
    required this.message,
    this.details = const {},
  });

  bool get isCritical => severity == 'critical';
  bool get isWarning => severity == 'warning';
  bool get isInfo => severity == 'info';

  factory XlsDiagnosticItem.fromJson(Map<String, dynamic> json) {
    final rawDetails = json['details'];
    return XlsDiagnosticItem(
      code: json['code']?.toString() ?? '',
      severity: json['severity']?.toString() ?? 'info',
      title: json['title']?.toString() ?? '',
      message: json['message']?.toString() ?? '',
      details: rawDetails is Map ? rawDetails.cast<String, dynamic>() : const {},
    );
  }
}

/// Сводка автодиагностики XLS-импорта (`diagnostics` в ответе `/api/v1/import/xls`).
class XlsDiagnosticsSummary {
  final bool hasCriticalWarnings;
  final int criticalCount;
  final int warningCount;
  final int infoCount;
  final List<XlsDiagnosticItem> items;
  final Map<String, dynamic> periodCheck;
  final Map<String, dynamic> paymentsCheck;
  final Map<String, dynamic> balanceContinuity;
  final Map<String, dynamic> integrityCheck;

  const XlsDiagnosticsSummary({
    this.hasCriticalWarnings = false,
    this.criticalCount = 0,
    this.warningCount = 0,
    this.infoCount = 0,
    this.items = const [],
    this.periodCheck = const {},
    this.paymentsCheck = const {},
    this.balanceContinuity = const {},
    this.integrityCheck = const {},
  });

  bool get isEmpty => items.isEmpty;
  bool get isNotEmpty => items.isNotEmpty;
  List<XlsDiagnosticItem> get criticalItems =>
      items.where((e) => e.isCritical).toList();

  factory XlsDiagnosticsSummary.fromJson(Map<String, dynamic> json) {
    final parsedItems = ((json['items'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => XlsDiagnosticItem.fromJson(e.cast<String, dynamic>()))
        .toList();
    final critCount = (json['critical_count'] as num?)?.toInt() ??
        parsedItems.where((e) => e.isCritical).length;
    final warnCount = (json['warning_count'] as num?)?.toInt() ??
        parsedItems.where((e) => e.isWarning).length;
    final infCount = (json['info_count'] as num?)?.toInt() ??
        parsedItems.where((e) => e.isInfo).length;
    final hasCrit =
        (json['has_critical_warnings'] as bool?) ?? (critCount > 0);

    Map<String, dynamic> asMap(dynamic v) =>
        v is Map ? v.cast<String, dynamic>() : const {};

    return XlsDiagnosticsSummary(
      hasCriticalWarnings: hasCrit,
      criticalCount: critCount,
      warningCount: warnCount,
      infoCount: infCount,
      items: parsedItems,
      periodCheck: asMap(json['period_check']),
      paymentsCheck: asMap(json['payments_check']),
      balanceContinuity: asMap(json['balance_continuity']),
      integrityCheck: asMap(json['integrity_check']),
    );
  }
}

/// Результат read-only инспекции файлов XLS / 2BD9GISTOODN (`POST /api/v1/import/xls/inspect`).
class XlsInspectResult {
  final String? fileKind;
  final String? file2Kind;
  final bool swappedFiles;
  final DateTime? detectedPeriod;
  final String? detectedPeriodSource;
  final Map<String, dynamic>? periodConflict;
  final Map<String, dynamic>? baosna;
  final Map<String, dynamic>? bd9;
  final Map<String, dynamic> dbState;
  final List<Map<String, dynamic>> warnings;

  const XlsInspectResult({
    this.fileKind,
    this.file2Kind,
    this.swappedFiles = false,
    this.detectedPeriod,
    this.detectedPeriodSource,
    this.periodConflict,
    this.baosna,
    this.bd9,
    this.dbState = const {},
    this.warnings = const [],
  });

  bool get recommendedAutoBackfill =>
      dbState['recommended_auto_backfill'] == true;
  int get activeCashierOpsCount =>
      (dbState['active_cashier_ops_count'] as num?)?.toInt() ?? 0;
  int get activeCashierOpsAccounts =>
      (dbState['active_cashier_ops_accounts'] as num?)?.toInt() ?? 0;
  double get activeCashierOpsTotal =>
      (dbState['active_cashier_ops_total'] as num?)?.toDouble() ?? 0.0;
  bool get bundledTariffDetected => bd9?['bundled_tariff_detected'] == true;
  String? get bd9Format => bd9?['format']?.toString();
  List<String> get activeServiceLabels =>
      ((baosna?['active_service_labels'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList();

  String get detectedSourceLabel => switch (detectedPeriodSource) {
        'baosna_filename' => 'из имени файла baosna',
        'bd9_payment_dates' => 'из дат оплат 2BD9',
        'balance_continuity' => 'по преемственности сальдо БД',
        _ => 'из файла',
      };

  static XlsInspectResult? tryFromJson(Map<String, dynamic> json) {
    if (!json.containsKey('file_kind') &&
        !json.containsKey('swapped_files') &&
        !json.containsKey('detected_period') &&
        !json.containsKey('db_state')) {
      return null;
    }
    final detStr = json['detected_period']?.toString();
    final detDate = detStr != null ? DateTime.tryParse(detStr) : null;
    Map<String, dynamic>? optMap(dynamic v) =>
        v is Map ? v.cast<String, dynamic>() : null;
    return XlsInspectResult(
      fileKind: json['file_kind']?.toString(),
      file2Kind: json['file2_kind']?.toString(),
      swappedFiles: json['swapped_files'] == true,
      detectedPeriod:
          detDate != null ? DateTime(detDate.year, detDate.month, 1) : null,
      detectedPeriodSource: json['detected_period_source']?.toString(),
      periodConflict: optMap(json['period_conflict']),
      baosna: optMap(json['baosna']),
      bd9: optMap(json['bd9']),
      dbState: optMap(json['db_state']) ?? const {},
      warnings: ((json['warnings'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(),
    );
  }
}

/// Унифицированный итог Dry-Run / Apply для любого из 5 загрузчиков.
class ImportExecutionResult {
  final bool dryRun;
  final bool reconcileOnly;
  final int created;
  final int updated;
  final int skipped;
  final int matched;
  final int deleted;
  final int unchanged;
  final Map<String, int> byFieldUpdated;
  final Map<String, int> byFieldSkipped;
  final List<MissingHouseItem> missingHouses;
  final List<CreatedHouseItem> createdHouses;
  final List<AmbiguousHouseItem> ambiguousHouses;
  final List<KeyCollisionItem> keyCollisions;
  final List<PreviewItem> previewItems;
  final PreviewMeta? previewMeta;
  final XlsDiagnosticsSummary? xlsDiagnostics;
  final List<String> warnings;
  final int warningsTotal;
  final List<String> errors;
  final List<Map<String, dynamic>> reconciliationSessions;
  final Map<String, dynamic> raw;

  const ImportExecutionResult({
    required this.dryRun,
    this.reconcileOnly = false,
    this.created = 0,
    this.updated = 0,
    this.skipped = 0,
    this.matched = 0,
    this.deleted = 0,
    this.unchanged = 0,
    this.byFieldUpdated = const {},
    this.byFieldSkipped = const {},
    this.missingHouses = const [],
    this.createdHouses = const [],
    this.ambiguousHouses = const [],
    this.keyCollisions = const [],
    this.previewItems = const [],
    this.previewMeta,
    this.xlsDiagnostics,
    this.warnings = const [],
    this.warningsTotal = 0,
    this.errors = const [],
    this.reconciliationSessions = const [],
    this.raw = const {},
  });

  // Большие ответы содержат лишь примеры. Для старого API без счётчика
  // и локально созданных результатов используем длину списка.
  int _total(String key, int shown) {
    final total = raw[key];
    return total is num && total > shown ? total.toInt() : shown;
  }

  int get createdHousesTotal => _total('created_houses_total', createdHouses.length);
  int get missingHousesTotal => _total('missing_houses_total', missingHouses.length);
  int get ambiguousHousesTotal => _total('ambiguous_houses_total', ambiguousHouses.length);
  int get keyCollisionsTotal => _total('key_collisions_total', keyCollisions.length);
  int get errorsTotal => _total('errors_total', errors.length);
  int get totalHousesAttention => missingHousesTotal + ambiguousHousesTotal;

  bool get hasInteractivePreview =>
      dryRun && !reconcileOnly && (previewItems.isNotEmpty || previewMeta != null);

  bool get hasCriticalDiagnostics =>
      xlsDiagnostics?.hasCriticalWarnings == true;

  Map<String, dynamic> get _statsMap =>
      (raw['statistics'] is Map)
          ? (raw['statistics'] as Map).cast<String, dynamic>()
          : const {};

  Map<String, dynamic> get _stats2Map =>
      (raw['statistics_2bd9'] is Map)
          ? (raw['statistics_2bd9'] as Map).cast<String, dynamic>()
          : const {};

  int _statInt(Map<String, dynamic> m, String key) {
    final v = m[key];
    return v is num ? v.toInt() : 0;
  }

  bool get hasBillingXlsBreakdown =>
      _statsMap.containsKey('payment_docs_created') ||
      _statsMap.containsKey('payment_docs_updated');

  int get paymentDocsCreated => _statInt(_statsMap, 'payment_docs_created');
  int get paymentDocsUpdated => _statInt(_statsMap, 'payment_docs_updated');
  int get paymentDocsPreservedCashierOps =>
      _statInt(_statsMap, 'payment_docs_preserved_cashier_ops');
  int get accountsCreated => _statInt(_statsMap, 'accounts_created');
  int get accountsUpdated => _statInt(_statsMap, 'accounts_updated');
  int get locationsCreated => _statInt(_statsMap, 'locations_created');
  int get bd9Imported => _statInt(_stats2Map, 'imported');
  int get bd9Updated => _statInt(_stats2Map, 'updated');
  int get totalXlsRows => _statInt(_statsMap, 'total_rows');

  Map<String, dynamic> get _backfillMap =>
      (raw['backfill'] is Map)
          ? (raw['backfill'] as Map).cast<String, dynamic>()
          : const {};
  int get backfillMonthsCreated => _statInt(_backfillMap, 'months_created');
  int get backfillAccountsProcessed =>
      _statInt(_backfillMap, 'accounts_processed');
  int get appealsAccountsMatched => _statInt(raw, 'accounts_matched');
  int get appealsAccountsEnriched => _statInt(raw, 'accounts_enriched');

  factory ImportExecutionResult.fromJson(
    Map<String, dynamic> json, {
    bool? fallbackDryRun,
  }) {
    final stats =
        (json['statistics'] as Map?)?.cast<String, dynamic>() ?? const {};
    int? tryPickInt(List<String> keys) {
      for (final k in keys) {
        final v = json[k] ?? stats[k];
        if (v is num) return v.toInt();
      }
      return null;
    }

    int pickInt(List<String> keys) => tryPickInt(keys) ?? 0;

    Map<String, int> parseCountMap(dynamic rawMap) {
      if (rawMap is! Map) return const {};
      final out = <String, int>{};
      rawMap.forEach((k, v) {
        final n = v is num ? v.toInt() : int.tryParse('$v') ?? 0;
        if (n > 0) out[k.toString()] = n;
      });
      return out;
    }

    final hasXlsDocCounters = stats.containsKey('payment_docs_created') ||
        stats.containsKey('payment_docs_updated');

    final int createdCount;
    final int updatedCount;
    if (hasXlsDocCounters &&
        tryPickInt(['would_create', 'total_created', 'created']) == null) {
      createdCount = ((stats['locations_created'] as num?)?.toInt() ?? 0) +
          ((stats['accounts_created'] as num?)?.toInt() ?? 0) +
          ((stats['payment_docs_created'] as num?)?.toInt() ?? 0);
      updatedCount = ((stats['accounts_updated'] as num?)?.toInt() ?? 0) +
          ((stats['payment_docs_updated'] as num?)?.toInt() ?? 0);
    } else {
      createdCount = pickInt([
        'would_create',
        'total_created',
        'created',
        'payment_docs_created',
        'documents_created',
        'accounts_created',
      ]);
      updatedCount = pickInt([
        'total_updated',
        'updated',
        'payment_docs_updated',
        'documents_updated',
        'accounts_updated',
      ]);
    }
    final skippedCount = pickInt(['total_skipped', 'skipped', 'rows_skipped']);

    final warningsList = ((json['warnings'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList();
    final errorsList = ((json['errors'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList();

    final parsedPreviewItems = ((json['preview_items'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => PreviewItem.fromJson(e.cast<String, dynamic>()))
        .toList();
    final rawMeta = json['preview_meta'];
    final parsedPreviewMeta = rawMeta is Map
        ? PreviewMeta.fromJson(rawMeta.cast<String, dynamic>())
        : null;
    final rawDiag = json['diagnostics'];
    final parsedXlsDiag = rawDiag is Map
        ? XlsDiagnosticsSummary.fromJson(rawDiag.cast<String, dynamic>())
        : null;

    return ImportExecutionResult(
      dryRun: (json['dry_run'] as bool?) ?? fallbackDryRun ?? false,
      reconcileOnly: json['reconcile_only'] as bool? ?? false,
      created: createdCount,
      updated: updatedCount,
      skipped: skippedCount,
      matched: pickInt(['matched']),
      deleted: pickInt(['deleted', 'would_delete']),
      unchanged: pickInt(['unchanged']),
      byFieldUpdated: parseCountMap(json['by_field_updated']),
      byFieldSkipped: parseCountMap(json['by_field_skipped']),
      missingHouses: ((json['missing_houses'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => MissingHouseItem.fromJson(e.cast<String, dynamic>()))
          .toList(),
      createdHouses: ((json['created_houses'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => CreatedHouseItem.fromJson(e.cast<String, dynamic>()))
          .toList(),
      ambiguousHouses: ((json['ambiguous_houses'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => AmbiguousHouseItem.fromJson(e.cast<String, dynamic>()))
          .toList(),
      keyCollisions: ((json['key_collisions'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => KeyCollisionItem.fromJson(e.cast<String, dynamic>()))
          .toList(),
      previewItems: parsedPreviewItems,
      previewMeta: parsedPreviewMeta,
      xlsDiagnostics: parsedXlsDiag,
      warnings: warningsList,
      warningsTotal:
          (json['warnings_total'] as num?)?.toInt() ?? warningsList.length,
      errors: errorsList,
      reconciliationSessions:
          ((json['reconciliation_sessions'] as List?) ?? const [])
              .whereType<Map>()
              .map((e) => e.cast<String, dynamic>())
              .toList(),
      raw: json,
    );
  }
}
