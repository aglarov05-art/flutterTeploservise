import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/activity_models.dart';
import '../../providers/activity_providers.dart';
import '../../services/user_service.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';
import '../user_avatar_widget.dart';

class IncidentActivityCard extends ConsumerStatefulWidget {
  final int incidentId;

  const IncidentActivityCard({super.key, required this.incidentId});

  @override
  ConsumerState<IncidentActivityCard> createState() =>
      _IncidentActivityCardState();
}

class _IncidentActivityCardState extends ConsumerState<IncidentActivityCard> {
  static const int _collapsedLimit = 5;
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final activityState = ref.watch(
      incidentActivityFeedProvider(widget.incidentId),
    );
    final usersMap = ref.watch(usersMapProvider).value ?? {};
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final totalCount = activityState.value?.length ?? 0;

    return BaseCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IosSquircleIcon(
                icon: Icons.history_rounded,
                color: AppTheme.systemIndigo,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'История изменений',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.25,
                    color: onSurface,
                  ),
                ),
              ),
              if (totalCount > 0)
                IosStatusPill(
                  label: '$totalCount',
                  color: AppTheme.systemIndigo,
                ),
            ],
          ),
          const SizedBox(height: 14),
          activityState.when(
            data: (activities) {
              if (activities.isEmpty) {
                return _buildEmptyState(context);
              }

              final hasMore = activities.length > _collapsedLimit;
              final visibleActivities = (_showAll || !hasMore)
                  ? activities
                  : activities.take(_collapsedLimit).toList();

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (int i = 0; i < visibleActivities.length; i++)
                    _buildTimelineItem(
                      context,
                      visibleActivities[i],
                      usersMap,
                      isLast: i == visibleActivities.length - 1,
                    ),
                  if (hasMore) ...[
                    const SizedBox(height: 8),
                    _buildExpandToggle(context, activities.length),
                  ],
                ],
              );
            },
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              ),
            ),
            error: (err, _) => IosGlassCard(
              tintColor: AppTheme.red(context),
              borderRadius: 14,
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  IosSquircleIcon(
                    icon: Icons.error_outline_rounded,
                    color: AppTheme.red(context),
                    size: 28,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Не удалось загрузить историю: $err',
                      style: TextStyle(
                        color: AppTheme.red(context),
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: AppTheme.cardBorderWidth,
        ),
      ),
      child: Row(
        children: [
          const IosSquircleIcon(
            icon: Icons.history_rounded,
            color: AppTheme.systemIndigo,
            size: 34,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'История изменений пока пуста',
              style: TextStyle(
                color: onSurface.withAlpha(155),
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpandToggle(BuildContext context, int totalCount) {
    final accent = AppTheme.accent(context);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () => setState(() => _showAll = !_showAll),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: AppTheme.glassBorder(context),
              width: AppTheme.cardBorderWidth,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                _showAll ? 'Свернуть' : 'Показать всю историю ($totalCount)',
                style: TextStyle(
                  color: accent,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                _showAll
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: accent,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTimelineItem(
    BuildContext context,
    IncidentActivity activity,
    Map<int, dynamic> usersMap, {
    required bool isLast,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final changes = <ActivityChange>[];
    final reference = <ActivityChange>[];
    for (final change in activity.parsedChanges) {
      final field = change.field;
      if (const {'_entity_name', 'parent_type', 'parent_id'}.contains(field) ||
          _sameTimestamp(change)) {
        continue;
      }
      // Старый ответ журнала мог дополняться текущими полями карточки.
      // Скалярный статус «closed» сам по себе не доказывает закрытие.
      if (activity.actionType.toLowerCase() == 'update' &&
          const {
            'title',
            'status',
            'severity',
            'description',
          }.contains(field) &&
          activity.changesData?[field] is! Map) {
        reference.add(change);
      } else {
        changes.add(change);
      }
    }
    final meta = _resolveActionMeta(context, activity, changes);
    final activityUserId = activity.userId;

    String? avatarUrl;
    if (usersMap.containsKey(activityUserId)) {
      avatarUrl = usersMap[activityUserId]?.avatarUrl;
    }

    final displayName = _resolveAuthorName(activity, usersMap);
    final formattedTime = _formatTime(activity.timestamp);
    final changeChips = _buildChangeChips(context, activity, changes, usersMap);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 28,
            child: Column(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: meta.color.withAlpha(isDark ? 42 : 26),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: meta.color.withAlpha(isDark ? 125 : 95),
                      width: 1.2,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Icon(meta.icon, size: 14, color: meta.color),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 1.5,
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      color: AppTheme.glassBorder(context),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 2 : 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      UserAvatarWidget(
                        avatarUrl: avatarUrl,
                        displayName: displayName,
                        userId: activityUserId,
                        radius: 11,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          displayName,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: onSurface,
                            fontSize: 13.5,
                            letterSpacing: -0.1,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (formattedTime.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          formattedTime,
                          style: TextStyle(
                            color: onSurface.withAlpha(125),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    meta.label,
                    style: TextStyle(
                      color: onSurface.withAlpha(205),
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      height: 1.3,
                    ),
                  ),
                  if (changeChips.isNotEmpty) ...[
                    const SizedBox(height: 7),
                    Wrap(spacing: 6, runSpacing: 6, children: changeChips),
                  ],
                  if (reference.isNotEmpty) ...[
                    const SizedBox(height: 7),
                    Text(
                      'Данные без сравнения',
                      style: TextStyle(
                        fontSize: 12,
                        color: onSurface.withAlpha(180),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: _buildChangeChips(
                        context,
                        activity,
                        reference,
                        usersMap,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _resolveAuthorName(
    IncidentActivity activity,
    Map<int, dynamic> usersMap,
  ) {
    final raw = activity.userName?.trim();
    if (raw != null && raw.isNotEmpty) return raw;
    if (usersMap.containsKey(activity.userId)) {
      final user = usersMap[activity.userId];
      if (user != null) {
        if (user.lastName != null && user.firstName != null) {
          return '${user.lastName} ${user.firstName}';
        }
        final fallback = (user.fullName ?? user.username)?.toString().trim();
        if (fallback != null && fallback.isNotEmpty) return fallback;
      }
    }
    return 'Пользователь';
  }

  _ActivityMeta _resolveActionMeta(
    BuildContext context,
    IncidentActivity activity,
    List<ActivityChange> changes,
  ) {
    final type = activity.actionType.toLowerCase();

    // В ленту из WebSocket попадают также события дочерних объектов.
    // Например, create комментария не означает создание инцидента.
    final child = switch (activity.entityType.toLowerCase()) {
      'incident_comment' ||
      'comment' => ('комментарий', Icons.chat_bubble_outline_rounded),
      'incident_photo' => ('фото', Icons.photo_outlined),
      'incident_attachment' => ('вложение', Icons.attach_file_rounded),
      _ => null,
    };
    if (child != null) {
      final (name, icon) = child;
      final label = switch (type) {
        'create' || 'comment' =>
          name == 'комментарий' ? 'Оставил комментарий' : 'Добавил $name',
        'delete' => 'Удалил $name',
        'update' || 'edit' => 'Изменил $name',
        _ => 'Действие с записью • $name',
      };
      return _ActivityMeta(
        icon: icon,
        color: type == 'delete'
            ? AppTheme.red(context)
            : AppTheme.accent(context),
        label: label,
      );
    }

    switch (type) {
      case 'create':
        return _ActivityMeta(
          icon: Icons.add_rounded,
          color: AppTheme.green(context),
          label: 'Создал инцидент',
        );
      case 'delete':
        return _ActivityMeta(
          icon: Icons.delete_outline_rounded,
          color: AppTheme.red(context),
          label: 'Удалил инцидент',
        );
      case 'comment':
        return _ActivityMeta(
          icon: Icons.chat_bubble_outline_rounded,
          color: AppTheme.accent(context),
          label: 'Оставил комментарий',
        );
      case 'close':
        return _ActivityMeta(
          icon: Icons.check_rounded,
          color: AppTheme.green(context),
          label: 'Закрыл инцидент',
        );
      case 'resolve':
        return _ActivityMeta(
          icon: Icons.check_rounded,
          color: AppTheme.green(context),
          label: 'Отметил инцидент решённым',
        );
      case 'assign':
        return _ActivityMeta(
          icon: Icons.person_outline_rounded,
          color: AppTheme.accent(context),
          label: 'Изменил ответственного',
        );
      case 'status':
      case 'status_change':
        final statusChange = _findChange(changes, 'status');
        return _resolveStatusMeta(context, statusChange?.newValue);
      case 'update':
        final statusChange = _findChange(changes, 'status');
        if (statusChange != null) {
          final statusStr = statusChange.newValue?.toString().toLowerCase();
          if (statusStr == 'closed' && changes.length > 1) {
            return _ActivityMeta(
              icon: Icons.check_rounded,
              color: AppTheme.green(context),
              label: 'Обновил и закрыл инцидент',
            );
          }
          if (changes.length == 1 || statusStr == 'resolved') {
            return _resolveStatusMeta(context, statusChange.newValue);
          }
        }
        if (changes.length == 1 && changes.first.field == 'assigned_to') {
          return _ActivityMeta(
            icon: Icons.person_outline_rounded,
            color: AppTheme.accent(context),
            label: 'Изменил ответственного',
          );
        }
        return const _ActivityMeta(
          icon: Icons.edit_rounded,
          color: AppTheme.systemPurple,
          label: 'Изменил параметры инцидента',
        );
      default:
        final cleanedMsg = _cleanMessage(activity.message, activity.userName);
        return _ActivityMeta(
          icon: Icons.history_rounded,
          color: AppTheme.systemIndigo,
          label: cleanedMsg ?? 'Выполнил действие',
        );
    }
  }

  _ActivityMeta _resolveStatusMeta(BuildContext context, dynamic newStatus) {
    final normalized = newStatus?.toString().toLowerCase();
    switch (normalized) {
      case 'closed':
        return _ActivityMeta(
          icon: Icons.check_rounded,
          color: AppTheme.green(context),
          label: 'Закрыл инцидент',
        );
      case 'resolved':
        return _ActivityMeta(
          icon: Icons.check_rounded,
          color: AppTheme.green(context),
          label: 'Отметил инцидент решённым',
        );
      case 'in_progress':
        return _ActivityMeta(
          icon: Icons.sync_rounded,
          color: AppTheme.orange(context),
          label: 'Перевёл в работу',
        );
      case 'open':
        return _ActivityMeta(
          icon: Icons.flag_outlined,
          color: AppTheme.accent(context),
          label: 'Открыл инцидент',
        );
      default:
        return _ActivityMeta(
          icon: Icons.swap_horiz_rounded,
          color: AppTheme.orange(context),
          label: 'Изменил статус',
        );
    }
  }

  ActivityChange? _findChange(List<ActivityChange> changes, String field) {
    for (final change in changes) {
      if (change.field == field) return change;
    }
    return null;
  }

  String? _cleanMessage(String? message, String? userName) {
    final text = message?.trim();
    if (text == null || text.isEmpty) return null;
    final name = userName?.trim();
    if (name != null && name.isNotEmpty && text.startsWith(name)) {
      final stripped = text.substring(name.length).trim();
      if (stripped.isNotEmpty) {
        return stripped[0].toUpperCase() + stripped.substring(1);
      }
    }
    return text;
  }

  List<Widget> _buildChangeChips(
    BuildContext context,
    IncidentActivity activity,
    List<ActivityChange> changes,
    Map<int, dynamic> usersMap,
  ) {
    final chips = <Widget>[];
    final isCreate = activity.actionType.toLowerCase() == 'create';

    for (final change in changes) {
      final field = change.field;
      final oldVal = change.oldValue;
      final newVal = change.newValue;
      final raw = activity.changesData?[field];
      // Отсутствие old отличается от явно переданного old: null.
      final hasPrevious =
          raw is Map &&
          (raw.containsKey('old') || raw.containsKey('old_value')) &&
          !(isCreate && oldVal == null);

      if (field == 'affected_house_ids') {
        final houseLabel = _formatAffectedHouses(oldVal, newVal);
        if (houseLabel != null) {
          chips.add(
            _buildBadgeChip(
              context,
              icon: Icons.home_work_outlined,
              text: houseLabel,
              color: AppTheme.accent(context),
            ),
          );
        }
      } else if (field == 'resource_hot_water_stopped') {
        if (_isTruthy(newVal)) {
          chips.add(
            _buildBadgeChip(
              context,
              icon: Icons.warning_amber_rounded,
              text: 'ГВС остановлено',
              color: AppTheme.orange(context),
            ),
          );
        } else if (oldVal != null && _isTruthy(oldVal)) {
          chips.add(
            _buildBadgeChip(
              context,
              icon: Icons.check_circle_outline_rounded,
              text: 'ГВС восстановлено',
              color: AppTheme.green(context),
            ),
          );
        }
      } else if (field == 'resource_heating_stopped') {
        if (_isTruthy(newVal)) {
          chips.add(
            _buildBadgeChip(
              context,
              icon: Icons.local_fire_department_rounded,
              text: 'Отопление остановлено',
              color: AppTheme.orange(context),
            ),
          );
        } else if (oldVal != null && _isTruthy(oldVal)) {
          chips.add(
            _buildBadgeChip(
              context,
              icon: Icons.check_circle_outline_rounded,
              text: 'Отопление восстановлено',
              color: AppTheme.green(context),
            ),
          );
        }
      } else if (field == 'supply_fully_stopped') {
        if (_isTruthy(newVal)) {
          chips.add(
            _buildBadgeChip(
              context,
              icon: Icons.power_off_rounded,
              text: 'Подача остановлена полностью',
              color: AppTheme.red(context),
            ),
          );
        } else if (oldVal != null && _isTruthy(oldVal)) {
          chips.add(
            _buildBadgeChip(
              context,
              icon: Icons.power_rounded,
              text: 'Подача восстановлена',
              color: AppTheme.green(context),
            ),
          );
        }
      } else if (field == 'assigned_to') {
        final newText = _formatUserValue(newVal, usersMap);
        final oldText = !hasPrevious
            ? null
            : _formatUserValue(oldVal, usersMap);
        chips.add(
          _buildTransitionChip(
            context,
            icon: Icons.person_outline_rounded,
            label: 'Ответственный',
            oldText: oldText,
            newText: newText,
            accentColor: AppTheme.accent(context),
          ),
        );
      } else if (field == 'status') {
        final newText = _formatFieldValue(field, newVal);
        final oldText = hasPrevious ? _formatFieldValue(field, oldVal) : null;
        chips.add(
          _buildTransitionChip(
            context,
            icon: Icons.flag_outlined,
            label: 'Статус',
            oldText: oldText,
            newText: newText,
            accentColor: _statusColor(context, newVal),
          ),
        );
      } else if (field == 'severity' || field == 'priority') {
        final newText = _formatFieldValue(field, newVal);
        final oldText = hasPrevious ? _formatFieldValue(field, oldVal) : null;
        chips.add(
          _buildTransitionChip(
            context,
            icon: Icons.priority_high_rounded,
            label: _translateField(field),
            oldText: oldText,
            newText: newText,
            accentColor: _severityColor(context, newVal),
          ),
        );
      } else if (field == 'title' || field == 'description') {
        final before = hasPrevious ? _formatFieldValue(field, oldVal) : null;
        final after = _formatFieldValue(field, newVal);
        var newText = _truncate(after, 44);
        var oldText = before == null ? null : _truncate(before, 44);
        if (oldText == newText && before != after) {
          oldText = before;
          newText = after;
        }
        chips.add(
          _buildTransitionChip(
            context,
            icon: Icons.short_text_rounded,
            label: _translateField(field),
            oldText: oldText,
            newText: newText,
            accentColor: AppTheme.systemPurple,
          ),
        );
      } else if (field == 'started_at' ||
          field == 'finished_at' ||
          field == 'resolved_at') {
        var newText = _formatDateValue(newVal);
        var oldText = hasPrevious ? _formatDateValue(oldVal) : null;
        if (oldText == newText && oldVal != newVal) {
          oldText = _formatDateValue(oldVal, precise: true);
          newText = _formatDateValue(newVal, precise: true);
          if (oldText == newText) {
            oldText = oldVal.toString();
            newText = newVal.toString();
          }
        }
        chips.add(
          _buildTransitionChip(
            context,
            icon: Icons.schedule_rounded,
            label: _translateField(field),
            oldText: oldText,
            newText: newText,
            accentColor: AppTheme.systemIndigo,
          ),
        );
      }
    }

    return chips;
  }

  String? _formatAffectedHouses(dynamic oldVal, dynamic newVal) {
    if (newVal is List) {
      if (oldVal is List) {
        final oldSet = oldVal.map((e) => e.toString()).toSet();
        final newSet = newVal.map((e) => e.toString()).toSet();
        final added = newSet.difference(oldSet).length;
        final removed = oldSet.difference(newSet).length;

        final deltas = <String>[
          if (added > 0) '+$added',
          if (removed > 0) '−$removed',
        ];
        final deltaText = deltas.isNotEmpty ? ' (${deltas.join(', ')})' : '';
        return 'Затронуто домов: ${oldVal.length} → ${newVal.length}$deltaText';
      }

      if (newVal.isEmpty) {
        return 'Список затронутых домов очищен';
      }

      final named = newVal
          .whereType<String>()
          .where((s) => int.tryParse(s.trim()) == null && s.trim().isNotEmpty)
          .toList();
      if (named.isNotEmpty) {
        final preview = named.take(2).join(', ');
        final rest = named.length > 2 ? ' и ещё ${named.length - 2}' : '';
        return 'Затронуто домов (${newVal.length}): $preview$rest';
      }

      return 'Затронуто домов: ${newVal.length}';
    }

    if (newVal != null) {
      return 'Затронуто домов: $newVal';
    }
    return null;
  }

  Widget _buildTransitionChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String? oldText,
    required String newText,
    required Color accentColor,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: AppTheme.cardBorderWidth,
        ),
      ),
      child: Text.rich(
        TextSpan(
          style: TextStyle(
            fontSize: 12,
            height: 1.3,
            color: onSurface.withAlpha(220),
          ),
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 5),
                child: Icon(icon, size: 13.5, color: accentColor),
              ),
            ),
            TextSpan(
              text: '$label: ',
              style: TextStyle(
                color: onSurface.withAlpha(140),
                fontWeight: FontWeight.w500,
              ),
            ),
            if (oldText != null) ...[
              TextSpan(
                text: oldText,
                style: TextStyle(color: onSurface.withAlpha(145)),
              ),
              TextSpan(
                text: ' → ',
                style: TextStyle(
                  color: accentColor,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            TextSpan(
              text: newText,
              style: TextStyle(color: onSurface, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBadgeChip(
    BuildContext context, {
    required IconData icon,
    required String text,
    required Color color,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: AppTheme.cardBorderWidth,
        ),
      ),
      child: Text.rich(
        TextSpan(
          style: TextStyle(
            fontSize: 12,
            height: 1.3,
            color: onSurface.withAlpha(225),
            fontWeight: FontWeight.w500,
          ),
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 5),
                child: Icon(icon, size: 13.5, color: color),
              ),
            ),
            TextSpan(text: text),
          ],
        ),
      ),
    );
  }

  Color _statusColor(BuildContext context, dynamic value) {
    switch (value?.toString().toLowerCase()) {
      case 'resolved':
      case 'closed':
        return AppTheme.green(context);
      case 'in_progress':
        return AppTheme.orange(context);
      case 'open':
      default:
        return AppTheme.accent(context);
    }
  }

  Color _severityColor(BuildContext context, dynamic value) {
    switch (value?.toString().toLowerCase()) {
      case 'critical':
      case 'high':
        return AppTheme.red(context);
      case 'medium':
        return AppTheme.orange(context);
      case 'low':
        return AppTheme.green(context);
      default:
        return AppTheme.systemPurple;
    }
  }

  bool _isTruthy(dynamic value) {
    if (value == null) return false;
    if (value is int) return value == 1;
    if (value is bool) return value;
    if (value is String) return value == '1' || value.toLowerCase() == 'true';
    return false;
  }

  String _translateField(String field) {
    switch (field) {
      case 'status':
        return 'Статус';
      case 'assigned_to':
        return 'Ответственный';
      case 'title':
        return 'Название';
      case 'description':
        return 'Описание';
      case 'severity':
        return 'Серьёзность';
      case 'priority':
        return 'Приоритет';
      case 'started_at':
        return 'Начало';
      case 'finished_at':
        return 'План завершения';
      case 'resolved_at':
        return 'Решён';
      default:
        return field;
    }
  }

  String _formatUserValue(dynamic value, Map<int, dynamic> usersMap) {
    if (value == null || value.toString().trim().isEmpty) return 'Не назначен';

    int? intVal;
    if (value is int) {
      intVal = value;
    } else if (value is String) {
      intVal = int.tryParse(value);
    }

    if (intVal != null && usersMap.containsKey(intVal)) {
      final user = usersMap[intVal];
      if (user != null) {
        final fio = (user.lastName != null && user.firstName != null)
            ? '${user.lastName} ${user.firstName}'
            : (user.fullName ?? user.username ?? 'ID $intVal');

        if (user.position != null && user.position!.isNotEmpty) {
          return '$fio (${user.position})';
        }
        return fio.toString();
      }
    }

    return value.toString();
  }

  String _formatFieldValue(String field, dynamic value) {
    if (value == null || value.toString().trim().isEmpty) return 'Пусто';

    if (value is String) {
      final lower = value.toLowerCase();
      if (field == 'status') {
        switch (lower) {
          case 'open':
            return 'Открыт';
          case 'in_progress':
            return 'В работе';
          case 'resolved':
            return 'Решён';
          case 'closed':
            return 'Закрыт';
        }
      } else if (field == 'severity' || field == 'priority') {
        switch (lower) {
          case 'low':
            return 'Низкая';
          case 'medium':
            return 'Средняя';
          case 'high':
            return 'Высокая';
          case 'critical':
            return 'Критическая';
        }
      }
    }

    return value.toString();
  }

  // Flutter Web хранит DateTime с точностью до миллисекунд. Проверяем
  // исходную дробную часть отдельно, чтобы сохранить реальные микросекунды.
  String _fraction(String iso) =>
      RegExp(
        r':\d\d[.,](\d+)',
      ).firstMatch(iso)?.group(1)?.replaceFirst(RegExp(r'0+$'), '') ??
      '';

  bool _sameTimestamp(ActivityChange change) {
    if (!const {
      'started_at',
      'finished_at',
      'resolved_at',
    }.contains(change.field)) {
      return false;
    }
    final before = change.oldValue;
    final after = change.newValue;
    if (before is! String || after is! String) return false;
    if (before == after) return true;
    final a = DateTime.tryParse(before);
    final b = DateTime.tryParse(after);
    return a != null &&
        b != null &&
        a.isUtc &&
        b.isUtc &&
        a.isAtSameMomentAs(b) &&
        _fraction(before) == _fraction(after);
  }

  String _formatDateValue(dynamic value, {bool precise = false}) {
    if (value == null || value.toString().trim().isEmpty) return 'Не указано';
    final raw = value.toString();
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    final dt = parsed.toLocal();
    if (!precise) return DateFormat('dd.MM.yyyy, HH:mm').format(dt);
    final fraction = _fraction(raw);
    final seconds = DateFormat('dd.MM.yyyy, HH:mm:ss').format(dt);
    return fraction.isEmpty ? seconds : '$seconds.$fraction';
  }

  String _truncate(String value, int maxLen) {
    if (value.length <= maxLen) return value;
    return '${value.substring(0, maxLen - 1)}…';
  }

  String _formatTime(String createdAt) {
    try {
      final dt = DateTime.parse(createdAt).toLocal();
      final now = DateTime.now();

      if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
        return DateFormat('HH:mm').format(dt);
      }
      return DateFormat('dd.MM.yyyy, HH:mm').format(dt);
    } catch (_) {
      return '';
    }
  }
}

class _ActivityMeta {
  final IconData icon;
  final Color color;
  final String label;

  const _ActivityMeta({
    required this.icon,
    required this.color,
    required this.label,
  });
}
