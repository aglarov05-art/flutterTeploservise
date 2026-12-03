import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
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
  Map<String, dynamic> _lastServerData = const {};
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
  }) : _baseVersion = initialVersion;

  String? get baseVersion => _baseVersion;
  Set<String> get dirtyFields => Set.unmodifiable(_dirtyFields);
  bool get isDirty => _dirtyFields.isNotEmpty;
  Map<String, dynamic> get conflictingFields => Map.unmodifiable(_conflictingFields);
  Map<String, dynamic> get lastServerData => Map.unmodifiable(_lastServerData);
  bool get hasConflict => _conflictingFields.isNotEmpty || _forcedConflict;
  bool get isDeletedRemotely => _isDeletedRemotely;
  bool get hasWarning => hasConflict || _isDeletedRemotely;
  bool get canSave => !_isDeletedRemotely;
  String? get lastActorName => _lastActorName;
  DateTime? get lastRemoteUpdateAt => _lastRemoteUpdateAt;

  /// Устанавливает/обновляет базовую версию (например, после async-загрузки карточки).
  void setBaseVersion(String? version) {
    if (version != null && version.isNotEmpty) {
      _baseVersion = version;
    }
  }

  /// Подключает контроллер к [RealtimeEventBus].
  void attach(RealtimeEventBus bus) {
    _sub?.cancel();
    _sub = bus
        .onEntity(entityType, entityId: entityId)
        .listen(handleRemoteEvent);
  }

  void markDirty(String field) {
    _dirtyFields.add(field);
  }

  void markClean(String field) {
    _dirtyFields.remove(field);
  }

  void resetDirty({String? newBaseVersion}) {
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

  /// Обрабатывает входящее WebSocket-событие по редактируемой сущности.
  void handleRemoteEvent(RealtimeDomainEvent event) {
    if (!event.matchesEntity(entityType) || !event.affectsId(entityId)) {
      return;
    }

    if (event.action == RealtimeAction.delete) {
      _isDeletedRemotely = true;
      _lastActorName = event.actorName;
      _lastRemoteUpdateAt = event.receivedAt;
      notifyListeners();
      return;
    }

    final data = event.entityData;
    if (data == null || data.isEmpty) return;

    _lastActorName = event.actorName;
    _lastRemoteUpdateAt = event.receivedAt;
    final serverVersion = event.updatedAt ?? data['updated_at']?.toString();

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
    _lastServerData = Map<String, dynamic>.from(data);
    final currentValues = readCurrentValues?.call();
    bool patchedAnyClean = false;
    bool foundConflict = false;

    for (final entry in data.entries) {
      final key = entry.key;
      if (_ignoredMetaKeys.contains(key)) continue;
      final serverVal = entry.value;

      if (_dirtyFields.contains(key)) {
        final localVal = currentValues?[key];
        final isSame = currentValues != null && _valuesEqual(localVal, serverVal);
        if (!isSame) {
          _conflictingFields[key] = serverVal;
          foundConflict = true;
        }
      } else {
        onSilentPatchCleanField?.call(key, serverVal);
        patchedAnyClean = true;
      }
    }

    if (forceConflictIfNone && !foundConflict && _conflictingFields.isEmpty) {
      _forcedConflict = true;
      foundConflict = true;
    }

    if (foundConflict || _conflictingFields.isNotEmpty || _forcedConflict) {
      _pendingServerVersion = serverVersion ?? _pendingServerVersion;
    } else if (serverVersion != null && serverVersion.isNotEmpty) {
      _baseVersion = serverVersion;
    }

    if (patchedAnyClean || foundConflict) {
      notifyListeners();
    }
  }

  /// Пользователь выбрал «Принять с сервера»: накатываем серверные данные и сбрасываем конфликт.
  void acceptServerValues() {
    if (_lastServerData.isNotEmpty) {
      onAcceptServerData?.call(Map<String, dynamic>.from(_lastServerData));
    }
    _dirtyFields.clear();
    _conflictingFields.clear();
    _forcedConflict = false;
    if (_pendingServerVersion != null && _pendingServerVersion!.isNotEmpty) {
      _baseVersion = _pendingServerVersion;
    }
    notifyListeners();
  }

  /// Пользователь выбрал «Оставить мой ввод»: скрываем баннер и продвигаем версию для сохранения.
  void keepMyInput() {
    _conflictingFields.clear();
    _forcedConflict = false;
    if (_pendingServerVersion != null && _pendingServerVersion!.isNotEmpty) {
      _baseVersion = _pendingServerVersion;
    }
    notifyListeners();
  }

  static bool _valuesEqual(dynamic a, dynamic b) {
    if (a == b) return true;
    if (a == null || b == null) return false;
    return a.toString().trim() == b.toString().trim();
  }

  @override
  void dispose() {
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
