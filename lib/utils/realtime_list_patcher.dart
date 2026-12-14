import '../services/realtime_event_bus.dart';

/// Утилита точечного in-place патча списков UI по WebSocket-событиям.
///
/// Сохраняет позицию скролла, пагинацию и выделение пользователя:
/// - `delete` — удаляет элемент(ы) по ID (в т.ч. `affectedIds`);
/// - `update` — обновляет элемент на месте (если перестал проходить [matchesFilter], удаляет;
///   если раньше отсутствовал и теперь проходит фильтр, добавляет);
/// - `create` — добавляет без дублирования, если проходит [matchesFilter];
/// - `batchUpsert` — атомарно применяет пачку элементов из `entityData['items']`.
///
/// Возвращает `null`, если событие требует полной перезагрузки списка (`reload`)
/// или не содержит достаточно данных для безопасного in-place патча.
class RealtimeListPatcher {
  const RealtimeListPatcher._();

  static Set<String> _deleteTargetIds(RealtimeDomainEvent event) {
    final ids = <String>{};
    final single = event.entityId;
    if (single != null && single.isNotEmpty && single != '0') {
      ids.add(single);
    }
    if (event.affectedIds != null) {
      for (final raw in event.affectedIds!) {
        final s = raw?.toString() ?? '';
        if (s.isNotEmpty && s != '0') ids.add(s);
      }
    }
    return ids;
  }

  /// Окно серверной пагинации нельзя расширять по одному событию.
  /// Строки за его пределами, вставки и смена порядка требуют свежего окна.
  static bool canPatchWindow(
    RealtimeDomainEvent event,
    Set<int> loadedIds,
  ) {
    if (event.action == RealtimeAction.delete) {
      final ids = _deleteTargetIds(event);
      return ids.isNotEmpty && ids.every((id) => loadedIds.contains(int.tryParse(id)));
    }
    if (event.action != RealtimeAction.update || event.entityData == null) return false;
    final rawId = event.entityData?['id'] ?? event.entityId;
    return loadedIds.contains(int.tryParse('$rawId'));
  }

  /// Очищает множество выбранных элементов [selected] от ID, которых больше нет
  /// в обновлённом списке [nextItems], не сбрасывая остальное выделение.
  static Set<K> pruneSelection<K, T>(
    Set<K> selected,
    List<T> nextItems,
    K? Function(T item) idOf,
  ) {
    if (selected.isEmpty) return selected;
    final alive = <K>{};
    for (final item in nextItems) {
      final id = idOf(item);
      if (id != null) alive.add(id);
    }
    // Все экраны держат final Set и используют его для отправки массовой команды.
    selected.retainAll(alive);
    return selected;
  }

  /// Применяет [event] к списку [current].
  ///
  /// Возвращает новый список при успешном точечном патче, либо `null` если
  /// экрану нужно выполнить тихий refetch (например при `reload` или при
  /// `create`/`update`/`batchUpsert` без `entityData`).
  static List<T>? apply<T>(
    List<T> current,
    RealtimeDomainEvent event, {
    required Object? Function(T item) idOf,
    required T? Function(Map<String, dynamic> json) fromJson,
    bool Function(T item)? matchesFilter,
    int Function(T a, T b)? sortBy,
    bool prependOnCreate = true,
  }) {
    if (event.isBulkReload) return null;

    if (event.action == RealtimeAction.delete) {
      final targetIds = _deleteTargetIds(event);
      if (targetIds.isEmpty) return null;
      var changed = false;
      final next = <T>[];
      for (final item in current) {
        final itemId = idOf(item)?.toString();
        if (itemId != null && targetIds.contains(itemId)) {
          changed = true;
          continue;
        }
        next.add(item);
      }
      return changed ? next : current;
    }

    final data = event.entityData;
    if (data == null || data.isEmpty) {
      return null;
    }

    if (event.action == RealtimeAction.batchUpsert) {
      final rawItems = data['items'];
      if (rawItems is! List || rawItems.isEmpty) return null;
      final next = List<T>.from(current);
      var anyApplied = false;
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final map = Map<String, dynamic>.from(raw);
        final parsed = fromJson(map);
        if (parsed == null) continue;
        final parsedId = idOf(parsed)?.toString();
        if (parsedId == null || parsedId.isEmpty) continue;
        anyApplied = true;
        final passes = matchesFilter == null ? true : matchesFilter(parsed);
        final idx = next.indexWhere((e) => idOf(e)?.toString() == parsedId);
        if (idx >= 0) {
          if (passes) {
            next[idx] = parsed;
          } else {
            next.removeAt(idx);
          }
        } else if (passes) {
          if (prependOnCreate) {
            next.insert(0, parsed);
          } else {
            next.add(parsed);
          }
        }
      }
      if (!anyApplied) return null;
      if (sortBy != null) {
        next.sort(sortBy);
      }
      return next;
    }

    final parsed = fromJson(data);
    if (parsed == null) return null;

    final parsedId = idOf(parsed)?.toString() ?? event.entityId;
    if (parsedId == null || parsedId.isEmpty) return null;

    final passes = matchesFilter == null ? true : matchesFilter(parsed);
    final next = List<T>.from(current);
    final idx = next.indexWhere((e) => idOf(e)?.toString() == parsedId);

    if (idx >= 0) {
      if (passes) {
        next[idx] = parsed;
      } else {
        next.removeAt(idx);
      }
    } else if (passes) {
      if (prependOnCreate) {
        next.insert(0, parsed);
      } else {
        next.add(parsed);
      }
    } else {
      return current;
    }

    if (sortBy != null) {
      next.sort(sortBy);
    }
    return next;
  }

  /// Точечно патчит список сырых `Map<String, dynamic>` (используется на экранах
  /// ПД, тарифов, льгот, субсидий, показаний, уведомлений, заявок).
  static List<Map<String, dynamic>>? applyMaps(
    List<Map<String, dynamic>> current,
    RealtimeDomainEvent event, {
    String idKey = 'id',
    bool Function(Map<String, dynamic> item)? matchesFilter,
    int Function(Map<String, dynamic> a, Map<String, dynamic> b)? sortBy,
    bool prependOnCreate = true,
    bool mergeExistingFields = true,
  }) {
    if (event.isBulkReload) return null;

    if (event.action == RealtimeAction.delete) {
      final targetIds = _deleteTargetIds(event);
      if (targetIds.isEmpty) return null;
      var changed = false;
      final next = <Map<String, dynamic>>[];
      for (final item in current) {
        final itemId = item[idKey]?.toString();
        if (itemId != null && targetIds.contains(itemId)) {
          changed = true;
          continue;
        }
        next.add(item);
      }
      return changed ? next : current;
    }

    final data = event.entityData;
    if (data == null || data.isEmpty) return null;

    if (event.action == RealtimeAction.batchUpsert) {
      final rawItems = data['items'];
      if (rawItems is! List || rawItems.isEmpty) return null;
      final next = List<Map<String, dynamic>>.from(current);
      var anyApplied = false;
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final itemData = Map<String, dynamic>.from(raw);
        final targetId = itemData[idKey]?.toString();
        if (targetId == null || targetId.isEmpty) continue;
        anyApplied = true;
        final idx = next.indexWhere((e) => e[idKey]?.toString() == targetId);
        final Map<String, dynamic> merged = (idx >= 0 && mergeExistingFields)
            ? (Map<String, dynamic>.from(next[idx])..addAll(itemData))
            : itemData;
        final passes = matchesFilter == null ? true : matchesFilter(merged);
        if (idx >= 0) {
          if (passes) {
            next[idx] = merged;
          } else {
            next.removeAt(idx);
          }
        } else if (passes) {
          if (prependOnCreate) {
            next.insert(0, merged);
          } else {
            next.add(merged);
          }
        }
      }
      if (!anyApplied) return null;
      if (sortBy != null) {
        next.sort(sortBy);
      }
      return next;
    }

    final targetId = (data[idKey] ?? event.entityId)?.toString();
    if (targetId == null || targetId.isEmpty) return null;

    final next = List<Map<String, dynamic>>.from(current);
    final idx = next.indexWhere((e) => e[idKey]?.toString() == targetId);

    final Map<String, dynamic> merged;
    if (idx >= 0 && mergeExistingFields) {
      merged = Map<String, dynamic>.from(next[idx])..addAll(data);
    } else {
      merged = Map<String, dynamic>.from(data);
    }

    final passes = matchesFilter == null ? true : matchesFilter(merged);

    if (idx >= 0) {
      if (passes) {
        next[idx] = merged;
      } else {
        next.removeAt(idx);
      }
    } else if (passes) {
      if (prependOnCreate) {
        next.insert(0, merged);
      } else {
        next.add(merged);
      }
    } else {
      return current;
    }

    if (sortBy != null) {
      next.sort(sortBy);
    }
    return next;
  }
}
