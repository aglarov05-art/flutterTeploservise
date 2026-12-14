import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';

/// Контроллер защиты открытых форм редактирования от потери пользовательского ввода
/// при параллельных WebSocket-изменениях с других устройств.
///
/// Политика (утверждённый контракт):
/// 1. Неизменённые (`clean`) поля формы тихо патчатся свежими данными сервера,
///    а `baseVersion` обновляется.
/// 2. Если серверное изменение затронуло поле, которое пользователь уже правил
///    (`dirty`), пользовательский ввод НЕ перезаписывается — поднимается
///    неблокирующий [LiveConflictBanner] с выбором «Принять с сервера» / «Оставить мой ввод».
/// 3. Если сущность удалена на сервере — красный баннер с блокировкой сохранения.
class LiveConflictController extends ChangeNotifier {
  final String entityType;
  final Object entityId;
  final void Function(String field, dynamic value)? onSilentPatchCleanField;
  final void Function(Map<String, dynamic> serverData)? onAcceptServerData;
  final Map<String, dynamic> Function()? readCurrentValues;
  final Future<Map<String, dynamic>?> Function()? reloadSnapshot;
  final void Function(Map<String, dynamic> fields)? onCleanPatch;
  final bool detectChanges;

  static const Set<String> _ignoredMetaKeys = {
    'id',
    'created_at',
    'updated_at',
    'organization_id',
    'user_id',
    'device_id',
    'last_server_update_at',
  };

  String? _baseVersion;
  String? _pendingServerVersion;
  final Set<String> _dirtyFields = {};
  final Map<String, dynamic> _conflictingFields = {};
  final _baseline = <String, dynamic>{};
  final _lastServerData = <String, dynamic>{};
  WidgetRef? _ref;
  Timer? _refresh;
  int _generation = 0;
  bool _reloadFailed = false;
  bool _forcedConflict = false;
  bool _isDeletedRemotely = false;
  String? _lastActorName;
  DateTime? _lastRemoteUpdateAt;
  StreamSubscription<RealtimeDomainEvent>? _sub;

  LiveConflictController({
    required this.entityType,
    required this.entityId,
    String? initialVersion,
    this.onSilentPatchCleanField,
    this.onAcceptServerData,
    this.readCurrentValues,
    this.reloadSnapshot,
    this.onCleanPatch,
    this.detectChanges = false,
  }) : _baseVersion = initialVersion;

  String? get baseVersion => _baseVersion;
  Set<String> get dirtyFields => Set.unmodifiable(_dirtyFields);
  bool get isDirty => _dirtyFields.isNotEmpty;
  Map<String, dynamic> get conflictingFields => Map.unmodifiable(_conflictingFields);
  Map<String, dynamic> get lastServerData => Map.unmodifiable(_lastServerData);
  bool get hasConflict => _conflictingFields.isNotEmpty || _forcedConflict;
  bool get isDeletedRemotely => _isDeletedRemotely;
  bool get hasWarning => hasConflict || _isDeletedRemotely || _reloadFailed;
  bool get canSave => !_isDeletedRemotely && !_reloadFailed;
  bool get reloadFailed => _reloadFailed;
  String? get lastActorName => _lastActorName;
  DateTime? get lastRemoteUpdateAt => _lastRemoteUpdateAt;

  /// Устанавливает/обновляет базовую версию (например, после async-загрузки карточки).
  void setBaseVersion(String? version) {
    if (!hasConflict && version != null && version.isNotEmpty && !_older(version)) {
      _baseVersion = version;
    }
  }

  /// Подключает контроллер к [RealtimeEventBus].
  void attach(RealtimeEventBus bus, {WidgetRef? ref, Map<String, dynamic>? initialValues}) {
    _ref = ref;
    _baseline.addAll(initialValues ?? readCurrentValues?.call() ?? const {});
    _sub?.cancel();
    _sub = bus
        .onEntity(entityType, entityId: entityId)
        .listen(handleRemoteEvent);
  }

  bool _older(String? version) {
    final incoming = DateTime.tryParse(version ?? '');
    final base = DateTime.tryParse(_pendingServerVersion ?? _baseVersion ?? '');
    return incoming != null && base != null && incoming.isBefore(base);
  }

  // У этих форм есть адресное чтение. Остальные (ГИС, досье, составные
  // ведомости) перечитывают снимок в своём владельце состояния.
  static const _paths = {
    'account': 'accounts',
    'incident': 'incidents',
    'saved_location': 'locations',
    'boiler_house': 'boiler-houses',
    'management_company': 'management-companies',
    'user': 'users',
    'resident': 'residents',
    'organization': 'organizations',
  };

  void reload() {
    final ref = _ref;
    final path = _paths[entityType];
    final snapshot = reloadSnapshot;
    if ((snapshot == null && (ref == null || path == null)) || _isDeletedRemotely) return;
    if (entityId is int && (entityId as int) <= 0) return;
    _refresh?.cancel();
    final generation = ++_generation;
    _refresh = Timer(Duration.zero, () async {
      try {
        final data = snapshot != null
            ? await snapshot()
            : Map<String, dynamic>.from((await ref!.read(dioProvider).get('/$path/$entityId')).data as Map);
        if (generation != _generation) return;
        if (data == null) {
          _isDeletedRemotely = true;
          notifyListeners();
          return;
        }
        _reloadFailed = false;
        _applyServerData(data, serverVersion: data['updated_at']?.toString(), forceConflictIfNone: false);
        notifyListeners();
      } catch (error) {
        if (generation != _generation) return;
        if (error is DioException && error.response?.statusCode == 404) {
          _isDeletedRemotely = true;
        } else {
          _reloadFailed = true;
        }
        notifyListeners();
      }
    });
  }

  void markDirty(String field) {
    _dirtyFields.add(field);
  }

  void markClean(String field) {
    _dirtyFields.remove(field);
  }

  void resetDirty({String? newBaseVersion}) {
    ++_generation;
    _refresh?.cancel();
    _pendingServerVersion = null;
    _lastServerData.clear();
    _reloadFailed = false;
    _baseline
      ..clear()
      ..addAll(readCurrentValues?.call() ?? const {});
    _dirtyFields.clear();
    _conflictingFields.clear();
    _forcedConflict = false;
    if (newBaseVersion != null && newBaseVersion.isNotEmpty) {
      _baseVersion = newBaseVersion;
    }
    notifyListeners();
  }

  /// HTTP-заголовок оптимистичной блокировки для `PUT`/`PATCH`.
  Map<String, String> buildConcurrencyHeaders() {
    final v = _baseVersion;
    if (v == null || v.isEmpty) return const {};
    return {'If-Unmodified-Since': v};
  }

  /// Обрабатывает HTTP `409 Conflict` с `current_entity` и `updated_at` от сервера.
  ///
  /// Возвращает `true`, если ошибка является 409-конфликтом версий и обработана
  /// (поднят [LiveConflictBanner], чистые поля пропатчены, `_pendingServerVersion`
  /// обновлён), чтобы вызывающий код не показывал сырую ошибку Dio.
  bool handleHttpConflict(Object error) {
    if (error is! DioException) return false;
    final resp = error.response;
    if (resp == null || resp.statusCode != 409) return false;

    Map<String, dynamic>? root;
    if (resp.data is Map) {
      root = Map<String, dynamic>.from(resp.data as Map);
    }
    Map<String, dynamic>? detailMap;
    if (root?['detail'] is Map) {
      detailMap = Map<String, dynamic>.from(root!['detail'] as Map);
    }

    final rawEntity = root?['current_entity'] ?? detailMap?['current_entity'];
    final currentEntity = rawEntity is Map
        ? Map<String, dynamic>.from(rawEntity)
        : null;

    final serverVersion = root?['updated_at']?.toString() ??
        detailMap?['updated_at']?.toString() ??
        currentEntity?['updated_at']?.toString() ??
        resp.headers.value('last-modified');

    final codeStr = (root?['code'] ?? detailMap?['code'] ?? '').toString().toLowerCase();
    final isVersionConflict = codeStr == 'conflict' ||
        codeStr == 'version_conflict' ||
        currentEntity != null ||
        (serverVersion != null && serverVersion.isNotEmpty);
    if (!isVersionConflict) return false;

    final actor = root?['actor_name']?.toString() ??
        detailMap?['actor_name']?.toString();

    _lastRemoteUpdateAt = DateTime.now();
    if (actor != null && actor.isNotEmpty) {
      _lastActorName = actor;
    }

    if (currentEntity != null && currentEntity.isNotEmpty) {
      _applyServerData(
        currentEntity,
        serverVersion: serverVersion,
        forceConflictIfNone: true,
      );
    } else {
      _forcedConflict = true;
      if (serverVersion != null && serverVersion.isNotEmpty) {
        _pendingServerVersion = serverVersion;
      }
      notifyListeners();
    }
    return true;
  }

  /// Применяет дочитанный владельцем формы снимок в том же формате, что и черновик.
  void applySnapshot(Map<String, dynamic> data, {String? version}) {
    if (_isDeletedRemotely || _older(version)) return;
    _reloadFailed = false;
    _applyServerData(data, serverVersion: version, forceConflictIfNone: false);
  }

  /// Обрабатывает входящее WebSocket-событие по редактируемой сущности.
  void handleRemoteEvent(RealtimeDomainEvent event) {
    if (!event.matchesEntity(entityType) || !event.affectsId(entityId)) {
      return;
    }

    if (event.isBulkReload || event.entityType != entityType) {
      reload();
      return;
    }
    if (_isDeletedRemotely) return;
    final data = event.entityData;
    final version = data?['updated_at']?.toString() ?? event.updatedAt;
    if (_older(version)) return;
    if (event.action == RealtimeAction.delete) {
      ++_generation;
      _refresh?.cancel();
      _isDeletedRemotely = true;
      _lastActorName = event.actorName;
      _lastRemoteUpdateAt = event.receivedAt;
      notifyListeners();
      return;
    }

    if (data == null || data.isEmpty || event.action == RealtimeAction.batchUpsert) {
      reload();
      return;
    }
    ++_generation;
    _refresh?.cancel();
    _reloadFailed = false;

    _lastActorName = event.actorName;
    _lastRemoteUpdateAt = event.receivedAt;
    final serverVersion = version;

    _applyServerData(
      data,
      serverVersion: serverVersion,
      forceConflictIfNone: false,
    );
  }

  void _applyServerData(
    Map<String, dynamic> data, {
    String? serverVersion,
    required bool forceConflictIfNone,
  }) {
    if (_older(serverVersion)) return;
    _lastServerData.addAll(data);
    final currentValues = readCurrentValues?.call();
    if (detectChanges && currentValues != null) {
      for (final key in currentValues.keys) {
        if (_ignoredMetaKeys.contains(key)) continue;
        if (_valuesEqual(key, _baseline[key], currentValues[key])) {
          _dirtyFields.remove(key);
        } else {
          _dirtyFields.add(key);
        }
      }
    }
    final cleanPatch = <String, dynamic>{};
    bool patchedAnyClean = false;
    bool foundConflict = false;

    for (final entry in data.entries) {
      final key = entry.key;
      if (_ignoredMetaKeys.contains(key)) continue;
      final serverVal = entry.value;

      final sameLocal = currentValues != null && currentValues.containsKey(key) &&
          _valuesEqual(key, currentValues[key], serverVal);
      if (_dirtyFields.contains(key)) {
        if (sameLocal) {
          _dirtyFields.remove(key);
          _conflictingFields.remove(key);
          _baseline[key] = serverVal;
          patchedAnyClean = true;
        } else if (_baseline.containsKey(key) && _valuesEqual(key, _baseline[key], serverVal)) {
          // Полный снимок с прежним значением не пересекается с черновиком.
          _conflictingFields.remove(key);
          patchedAnyClean = true;
        } else {
          _conflictingFields[key] = serverVal;
          foundConflict = true;
        }
      } else {
        _baseline[key] = serverVal;
        if (!sameLocal) {
          cleanPatch[key] = serverVal;
          onSilentPatchCleanField?.call(key, serverVal);
        }
        patchedAnyClean = true;
      }
    }

    if (cleanPatch.isNotEmpty) onCleanPatch?.call(cleanPatch);
    if (forceConflictIfNone && !foundConflict && _conflictingFields.isEmpty) {
      _forcedConflict = true;
      foundConflict = true;
    }

    if (foundConflict || _conflictingFields.isNotEmpty || _forcedConflict) {
      _pendingServerVersion = serverVersion ?? _pendingServerVersion;
    } else if (serverVersion != null && serverVersion.isNotEmpty) {
      _baseVersion = serverVersion;
      _pendingServerVersion = null;
    }

    if (patchedAnyClean || foundConflict) {
      notifyListeners();
    }
  }

  /// Пользователь выбрал «Принять с сервера»: накатываем серверные данные и сбрасываем конфликт.
  void acceptServerValues() {
    if (_conflictingFields.isNotEmpty && (onSilentPatchCleanField != null || onCleanPatch != null)) {
      onCleanPatch?.call(Map.of(_conflictingFields));
      for (final entry in _conflictingFields.entries.toList()) {
        onSilentPatchCleanField?.call(entry.key, entry.value);
        _baseline[entry.key] = entry.value;
        _dirtyFields.remove(entry.key);
      }
    } else if (_lastServerData.isNotEmpty) {
      onAcceptServerData?.call(Map<String, dynamic>.from(_lastServerData));
      _baseline.addAll(_lastServerData);
      _dirtyFields.clear();
    }
    _conflictingFields.clear();
    _forcedConflict = false;
    if (_pendingServerVersion != null && _pendingServerVersion!.isNotEmpty) {
      _baseVersion = _pendingServerVersion;
      _pendingServerVersion = null;
    }
    notifyListeners();
  }

  /// Пользователь выбрал «Оставить мой ввод»: скрываем баннер и продвигаем версию для сохранения.
  void keepMyInput() {
    _baseline.addAll(_conflictingFields);
    _conflictingFields.clear();
    _forcedConflict = false;
    if (_pendingServerVersion != null && _pendingServerVersion!.isNotEmpty) {
      _baseVersion = _pendingServerVersion;
      _pendingServerVersion = null;
    }
    notifyListeners();
  }

  static bool _valuesEqual(String field, dynamic a, dynamic b) {
    if (a == b) return true;
    if (a is List && b is List) {
      return a.length == b.length && a.asMap().entries.every((item) =>
          _valuesEqual(field, item.value, b[item.key]));
    }
    if (a is Map && b is Map) {
      return a.length == b.length && a.keys.every((key) =>
          b.containsKey(key) && _valuesEqual(key.toString(), a[key], b[key]));
    }
    final left = a?.toString().trim() ?? '';
    final right = b?.toString().trim() ?? '';
    if (left == right) return true;
    if (field.endsWith('_at')) {
      final aDate = DateTime.tryParse(left);
      final bDate = DateTime.tryParse(right);
      if (aDate != null && bDate != null) return aDate.isAtSameMomentAs(bDate);
    }
    if (field == 'phone' || field == 'phone_number') {
      String digits(String text) => text.replaceAll(RegExp(r'\D'), '');
      return digits(left) == digits(right);
    }
    if (a is num || b is num) {
      final x = num.tryParse(left.replaceAll(',', '.'));
      return x != null && x == num.tryParse(right.replaceAll(',', '.'));
    }
    return false;
  }

  @override
  void dispose() {
    ++_generation;
    _refresh?.cancel();
    _ref = null;
    _sub?.cancel();
    super.dispose();
  }
}

/// Неблокирующий баннер конфликта / удалённого удаления для открытых форм редактирования.
class LiveConflictBanner extends StatelessWidget {
  final LiveConflictController controller;
  final VoidCallback? onCloseDeleted;
  final String entityLabel;

  const LiveConflictBanner({
    super.key,
    required this.controller,
    this.onCloseDeleted,
    this.entityLabel = 'Запись',
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!controller.hasWarning) return const SizedBox.shrink();

        final actor = (controller.lastActorName ?? '').trim();
        final who = actor.isNotEmpty ? ' ($actor)' : '';

        if (controller.reloadFailed && !controller.isDeletedRemotely) {
          return TextButton.icon(
            icon: const Icon(Icons.refresh),
            label: const Text('Не удалось обновить данные. Повторить загрузку'),
            onPressed: controller.reload,
          );
        }
        if (controller.isDeletedRemotely) {
          return Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.red(context).withAlpha(24),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppTheme.red(context).withAlpha(110)),
            ),
            child: Row(
              children: [
                Icon(Icons.delete_forever_rounded, color: AppTheme.red(context)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '$entityLabel удалена на другом устройстве$who. Сохранение недоступно.',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.red(context),
                    ),
                  ),
                ),
                if (onCloseDeleted != null)
                  TextButton(
                    onPressed: onCloseDeleted,
                    child: const Text('Закрыть'),
                  ),
              ],
            ),
          );
        }

        return Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppTheme.orange(context).withAlpha(26),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppTheme.orange(context).withAlpha(120)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.sync_problem_rounded, color: AppTheme.orange(context), size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$entityLabel обновлена на другом устройстве$who — есть конфликт в изменённых полях.',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.tonal(
                    onPressed: controller.acceptServerValues,
                    child: const Text('Принять с сервера'),
                  ),
                  OutlinedButton(
                    onPressed: controller.keepMyInput,
                    child: const Text('Оставить мой ввод'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
