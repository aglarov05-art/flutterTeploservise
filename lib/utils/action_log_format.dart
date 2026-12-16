import 'package:intl/intl.dart';

import '../models/action_log_models.dart';
import '../models/equipment_models.dart';
import '../models/user_role.dart';

/// Пара значений есть только там, где её записал сервер. Скалярные поля
/// старых обновлений могут быть справочными данными из текущей карточки.
class JournalField {
  const JournalField(this.label, this.value, {this.before});

  final String label;
  final String value;
  final String? before;

  String get summary =>
      before == null ? '$label · $value' : '$label · $before → $value';
}

class JournalEvent {
  JournalEvent(
    this.log,
    this.users, {
    Map<String, dynamic>? fields,
    this.labelFor,
    this.valueFor,
  }) {
    final values = fields ?? log.changes ?? const {};
    for (final entry in values.entries) {
      final key = entry.key;
      final raw = entry.value;
      if (key.isEmpty || (_hidden(key) && raw != 'updated')) continue;
      if (raw is Map && _isChange(raw)) {
        _addChange(key, raw);
      } else if (key.startsWith('old_') &&
          values.containsKey('new_${key.substring(4)}')) {
        final field = key.substring(4);
        _addChange(field, {'old': raw, 'new': values['new_$field']});
      } else if (key.startsWith('new_') &&
          values.containsKey('old_${key.substring(4)}')) {
        continue;
      } else if (!_metadata.contains(key) && raw != null && raw != '') {
        if (key == 'additional_data' && raw != 'updated') continue;
        final text = _format(key, raw);
        if (text.isNotEmpty) context.add(JournalField(_label(key), text));
      }
    }
  }

  final String? Function(String key)? labelFor;
  final String? Function(String key, dynamic value)? valueFor;
  final ActionLogEntry log;
  final Map<int, String> users;
  final differences = <JournalField>[];
  final context = <JournalField>[];

  static bool _isChange(Map raw) =>
      raw.containsKey('old') ||
      raw.containsKey('new') ||
      raw.containsKey('old_value') ||
      raw.containsKey('new_value');

  void _addChange(String key, Map raw) {
    if (_hidden(key) || key == 'additional_data') return;
    final oldKey = raw.containsKey('old') ? 'old' : 'old_value';
    final newKey = raw.containsKey('new') ? 'new' : 'new_value';
    final hasOld = raw.containsKey(oldKey);
    final hasNew = raw.containsKey(newKey);
    final old = raw[oldKey];
    final next = raw[newKey];
    if (hasOld && hasNew && old == next) return;
    final label = _label(key);
    if (log.actionType == 'create' && old == null && hasNew) {
      context.add(JournalField(label, _format(key, next)));
      return;
    }
    if (log.actionType == 'delete' && next == null && hasOld) {
      context.add(JournalField(label, _format(key, old)));
      return;
    }
    final before = hasOld ? _format(key, old) : 'Не записано';
    final after = hasNew ? _format(key, next) : 'Не записано';
    if (before == after && (old is List || old is Map)) return;
    differences.add(JournalField(label, after, before: before));
  }

  String? get automation =>
      ActionLogEntry.automaticAuthor(log.entityType, log.changes);

  String get author {
    if (automation != null) return automation!;
    final name = log.userName?.trim() ?? '';
    if (name.isNotEmpty &&
        name != 'ID ${log.userId}' &&
        name != 'null' &&
        name != 'None' &&
        !name.endsWith(' None')) {
      return name;
    }
    final directoryName = users[log.userId];
    if (directoryName != null && directoryName.isNotEmpty) return directoryName;
    return log.userId > 0 ? 'Сотрудник #${log.userId}' : 'Автор не записан';
  }

  String? get objectId {
    final value = log.entityId?.toString().trim();
    return value == null || value.isEmpty || value == '0' ? null : value;
  }

  String get title {
    final message = log.message?.trim() ?? '';
    final data = log.changes ?? const {};
    if (log.actionType == 'login' || log.actionType == 'logout') {
      return message.isEmpty ? log.actionLabel : message;
    }
    final isCrud = const {
      'update',
      'create',
      'delete',
    }.contains(log.actionType);
    if (!isCrud) return log.displayDescription;
    // Сохраняем содержательные сообщения операций (импорт, перенос и т.п.).
    if (message.isNotEmpty &&
        !RegExp(
          r'^(Обновление|Изменение|Создание|Удаление)( |$)',
        ).hasMatch(message)) {
      return message;
    }
    String? name;
    for (final key in [
      '_entity_name',
      'account_number',
      'title',
      'name',
      'address',
      'username',
      'fio',
    ]) {
      var value = data[key];
      if (value is Map) value = value['new'] ?? value['new_value'];
      if (value is String && value.trim().isNotEmpty) {
        name = key == 'account_number' ? '№ ${value.trim()}' : value.trim();
        break;
      }
    }
    final id = objectId;
    if (name == null &&
        message.isNotEmpty &&
        (message.contains(':') || message.contains('#'))) {
      return message;
    }
    final action = log.actionType == 'update' ? 'Изменение' : log.actionLabel;
    final label = '$action ${log.entityLabel}';
    return [if (id == null) label else '$label #$id', ?name].join(' · ');
  }

  String? get extraDetails {
    if (differences.isNotEmpty ||
        (log.changes?.keys.any(_hiddenSecret) ?? false)) {
      return null;
    }
    final text = log.messageDetails?.trim() ?? '';
    return text.isEmpty || (log.actionType != 'update' && context.isNotEmpty)
        ? null
        : text;
  }

  String? get preview {
    if (mergedCreation) return 'Создание и правки в одной записи';
    if (differences.isNotEmpty) return differences.first.summary;
    if (extraDetails != null) return extraDetails;
    if (log.actionType == 'update') {
      return context.isEmpty
          ? 'Изменённые поля не записаны'
          : 'Данные записи · ${context.first.summary}';
    }
    for (final item in context) {
      if (!title.contains(item.value)) return item.summary;
    }
    return null;
  }

  // Старый сервер объединял правки с созданием, в том числе от другого сотрудника.
  bool get mergedCreation =>
      log.actionType == 'create' &&
      differences.isNotEmpty &&
      const {'boiler_house', 'saved_location'}.contains(log.entityType);

  String _label(String key) =>
      labelFor?.call(key) ?? log.fieldLabels[key] ?? _labels[key] ?? key.replaceAll('_', ' ');

  String _format(String key, dynamic value) {
    if (value == null || value == '') return 'Пусто';
    final custom = valueFor?.call(key, value);
    if (custom != null) return custom;
    if (value is bool) return value ? 'Да' : 'Нет';
    if (value is List) {
      if (value.isEmpty) return 'Нет';
      return value
          .map((v) => _format(key, v))
          .where((v) => v.isNotEmpty)
          .join(', ');
    }
    if (value is Map) {
      if (value.isEmpty) return 'Пусто';
      return [
        for (final e in value.entries)
          if (e.key is String && !_hidden(e.key) && !_metadata.contains(e.key))
            '${_label(e.key)} · ${_format(e.key, e.value)}',
      ].join('\n');
    }
    final text = value.toString();
    if (key == 'assigned_to' ||
        key == 'site_manager_id' ||
        key == 'author_user_id') {
      final id = int.tryParse(text);
      if (id != null) {
        return users[id] == null ? 'ID $id' : '${users[id]} (#$id)';
      }
    }
    if (key == 'status') {
      final labels = switch (log.entityType) {
        'boiler_equipment_unit' => EquipmentCatalogs.unitStatusLabels,
        'equipment_component' => EquipmentCatalogs.componentStatusLabels,
        _ => _statuses,
      };
      return labels[text.toLowerCase()] ?? text;
    }
    if (key == 'unit_type') {
      return EquipmentCatalogs.unitTypeLabels[text] ?? text;
    }
    if (key == 'unit') {
      return const {
            'fixed': 'Фиксированная сумма',
            'per_sqm': 'За м²',
            'per_person': 'За человека',
          }[text] ??
          text;
    }
    if (key == 'source' && log.entityType == 'subsidy') {
      return const {
            'budget': 'Бюджет',
            'federal': 'Федеральный бюджет',
            'regional': 'Региональный бюджет',
            'municipal': 'Муниципальный бюджет',
          }[text] ??
          text;
    }
    if (key == 'target_type') {
      return const {
            'all': 'Все',
            'location': 'По домам',
            'account': 'По лицевому счёту',
          }[text] ??
          text;
    }
    if (key == 'role') {
      for (final role in UserRole.values) {
        if (role.serverValue == text.toUpperCase()) return role.title;
      }
    }
    if (key == 'severity' || key == 'priority') {
      return const {
            'low': 'Низкий',
            'medium': 'Средний',
            'high': 'Высокий',
            'critical': 'Критический',
            'info': 'Информация',
            'warning': 'Предупреждение',
            'urgent': 'Срочное',
          }[text.toLowerCase()] ??
          text;
    }
    if (key == 'fields') return _label(text);
    if (key.endsWith('_at') && value is String) {
      final dt = DateTime.tryParse(value);
      if (dt != null && dt.isUtc) {
        final fraction = RegExp(r'[.,](\d+)').firstMatch(value)?.group(1);
        return DateFormat('dd.MM.yyyy HH:mm:ss').format(dt.toLocal()) +
            (fraction == null ? '' : '.$fraction');
      }
    }
    if (text == 'updated') return 'Изменено';
    return text;
  }
}

const _metadata = {
  'scope',
  'screen',
  'type',
  'message',
  'message_details',
  'parent_type',
  'parent_id',
  'affected_scopes',
  'affected_ids',
  'full_scope',
  'subscriber_ids',
  'device_id',
  'local_uuid',
  'company_uuid',
  'organization_id',
  'id',
  'entity_id',
  'entity_type',
  'updated_at',
  'created_at',
  'updated_by',
  'created_by',
  'actor_name',
  'user_name',
  'automated',
  'start_push_sent',
  'url',
  'thumbnail_url',
  'avatar_url',
};

bool _hiddenSecret(String key) => RegExp(
  r'password|token|secret|salt|verification_code|base64|file_rel_path|snapshot_before|passport|snils',
  caseSensitive: false,
).hasMatch(key);

bool _hidden(String key) => key.startsWith('_') || _hiddenSecret(key);

const _statuses = {
  'open': 'Открыт',
  'in_progress': 'В работе',
  'closed': 'Закрыт',
  'resolved': 'Решён',
  'active': 'Активен',
  'inactive': 'Неактивен',
  'assigned': 'Назначена',
  'applied': 'Учтена',
  'paid': 'Выплачена',
  'cancelled': 'Отменена',
  'expired': 'Истекла',
};

// Пока не пришёл HTTP-ответ с полным словарём сервера, эти же подписи
// используются для событий WebSocket и старых версий API.
const _labels = {
  'title': 'Заголовок',
  'name': 'Название',
  'address': 'Адрес',
  'status': 'Статус',
  'description': 'Описание',
  'severity': 'Приоритет',
  'priority': 'Приоритет',
  'type': 'Тип',
  'message': 'Сообщение',
  'assigned_to': 'Исполнитель',
  'affected_house_ids': 'Затронутые дома',
  'latitude': 'Широта',
  'longitude': 'Долгота',
  'site_number': 'Номер участка',
  'site_manager': 'Ответственный',
  'site_manager_id': 'ID ответственного',
  'location_id': 'Дом',
  'boiler_house_id': 'Котельная',
  'management_company_id': 'Управляющая компания',
  'floors': 'Этажей',
  'residents_count': 'Жильцов',
  'rooms': 'Квартир',
  'area': 'Площадь',
  'provides_heating': 'Отопление',
  'provides_hot_water': 'Горячая вода',
  'resource_heating_stopped': 'Отопление остановлено',
  'resource_hot_water_stopped': 'ГВС остановлена',
  'started_at': 'Начало',
  'finished_at': 'Окончание',
  'resolved_at': 'Время решения',
  'username': 'Логин',
  'first_name': 'Имя',
  'last_name': 'Фамилия',
  'role': 'Роль',
  'is_active': 'Активность',
  'is_blocked': 'Заблокирован',
  'fio': 'ФИО',
  'phone': 'Телефон',
  'email': 'Эл. почта',
  'account_number': 'Лицевой счёт',
  'service': 'Услуга',
  'amount': 'Сумма',
  'value': 'Значение',
  'debt_end': 'Долг на конец периода',
  'additional_data': 'Доп. данные',
  'count': 'Количество',
  'reason': 'Причина',
  'section': 'Раздел',
  'note': 'Примечание',
  'incident_id': 'Инцидент',
  'updated': 'Обновлено',
  'fields': 'Поля',
  'activated': 'Активирован по расписанию',
  'auto_resolved': 'Закрыт автоматически',
  'batch_sync': 'Пакетная синхронизация',
};
