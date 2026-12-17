import 'package:intl/intl.dart';

import '../models/action_log_models.dart';
import '../models/finance_action.dart';
import '../models/legal_case_models.dart';
import '../models/meter_models.dart';
import 'action_log_format.dart';
import 'money_format.dart';

part 'finance_audit_labels.dart';
part 'finance_audit_address.dart';

/// Все суммы берём из события. Адрес из текущего справочника показываем
/// отдельно и только при отсутствии адреса на момент операции.
class FinanceAudit {
  FinanceAudit(this.log, Map<int, String> users)
    : data = log.changes ?? const {},
      action = financeAction(log.entityType, log.actionType, log.changes) {
    final fields = <String, dynamic>{};
    void pair(String name, String from, String to) {
      if (!data.containsKey(from) && !data.containsKey(to)) return;
      fields[name] = {
        if (data.containsKey(from)) 'old': data[from],
        if (data.containsKey(to)) 'new': data[to],
      };
    }

    pair('stage', 'from_stage', 'to_stage');
    pair('recovery_status', 'from_recovery_status', 'to_recovery_status');
    pair('period_change', 'from_period_date', 'to_period_date');

    if (isPaymentRecord) {
      address = _paymentAddress(data);
    }
    for (final key in {
      'reason',
      'comment',
      'gis_recalc_reason',
      'note',
      'total_debt_end',
      'document_debt_end',
      'total_paid',
      'document_paid',
      'changed_count',
      'updated_count',
      'marked_sent_count',
      'saved_count',
      'total_charged',
      'total_undone',
      'total_debt',
      'value_t1',
      'delta_t1',
      if (isCash) ...[
        'client_created_at',
        'payment_date',
        'payment_method',
        'period_date',
        'period_from',
        'period_to',
        'service',
      ],
      ...data.keys,
    }) {
      final item = data[key];
      if (item == null || fields.containsKey(key)) continue;
      if (key == 'source_op' && item == 'manual_ui') continue;
      if (_explanations.contains(key) && item is String && item != 'updated') {
        final value = item.trim();
        if (value.isEmpty) continue;
        final label = switch (key) {
          'note' when _reversal => 'Примечание исходной операции',
          'note' when action == 'correction' => 'Основание корректировки',
          'reason' when action == 'undo' || action == 'reconcile_undo' =>
            'Причина отмены',
          'reason' when action == 'redo' => 'Причина восстановления',
          _ => _labels[key]!,
        };
        final field = JournalField(label, _value(key, value) ?? value);
        if (_reversal && key == 'note') {
          originalNote = field;
        } else if (!explanations.any((e) => e.value == field.value)) {
          explanations.add(field);
        }
        continue;
      }
      if (_ignore.contains(key) || key.startsWith('_')) continue;
      if (isPaymentRecord && const {'fio', 'phone', 'email'}.contains(key)) {
        continue;
      }
      if (isPaymentRecord && item is! Map && _addressKeys.contains(key)) {
        continue;
      }
      if (isPaymentRecord && key == 'client_created_at' && item is String) {
        final time = ActionLogEntry.parseTimestamp(item);
        if (time != null) {
          cashierTime = JournalField(
            _reversal ? 'Время исходной операции на кассе' : 'Время на кассе',
            DateFormat('dd.MM.yyyy HH:mm:ss').format(time.toLocal()),
          );
        }
        continue;
      }
      if (key == 'is_undone' && item == false) continue;
      if (isCash &&
          (key == 'period_from' || key == 'period_to') &&
          item is String) {
        final from = _text(data['period_from']);
        final to = _text(data['period_to']);
        if (from != null && to != null) {
          fields['payment_period'] = from == to
              ? _period(from)
              : '${_period(from)} — ${_period(to)}';
          continue;
        }
      }
      if (isCash &&
          item == 0 &&
          (key == 'overpayment_amount' || key == 'capped_excess')) {
        continue;
      }
      if (_markers.contains(key) && item != 'updated') continue;
      if (key == 'period' && data['period_date'] != null) continue;
      if (key == 'omitted_count' && item == 0) continue;
      if (action == 'reload' &&
          log.entityType == 'account_extra_service' &&
          data['changed_count'] == 1 &&
          const {
            'added',
            'reactivated',
            'changed_count',
            'rate_changed',
            'skipped_count',
            'unchanged_count',
          }.contains(key) &&
          (item == 0 || data['account_number'] != null)) {
        continue;
      }
      if (key == 'source' && action == 'reload' && _sources.containsKey(item)) {
        continue;
      }
      if (key == 'amount' && isCash && _number(item) != null && !_reversal) {
        continue;
      }
      if (_label(key) == null &&
          !_russian.hasMatch(log.fieldLabels[key] ?? '')) {
        continue;
      }
      if (item is Map && !item.keys.any(_pairKeys.contains)) continue;
      fields[key] = item;
    }

    event = JournalEvent(
      log,
      users,
      fields: fields,
      labelFor: _label,
      valueFor: _value,
    );
    final saved = data['operations'];
    final hasOperations = saved is List && saved.isNotEmpty;
    final rows = hasOperations
        ? saved
        : switch (action) {
            'undo' => data['undone_operations'],
            'redo' => data['restored_operations'],
            _ => null,
          };
    if (rows is List && rows.isNotEmpty) {
      for (final row in rows.whereType<Map>()) {
        _operation(row, legacyUndo: action == 'undo' && !hasOperations);
      }
    } else if (cashActions.contains(action) ||
        log.entityType == 'cashier_operation') {
      _operation(data);
    }
    final readings = data['readings'];
    if (readings is List) {
      for (final row in readings.whereType<Map>()) {
        _reading(row);
      }
    }
    // В ранних чеках распределение иногда записано только в явном
    // сообщении кассы. Автоматический текст API может содержать имена полей.
    final message = _text(
      data['message'] ?? (data.isNotEmpty ? log.message : null),
    );
    if (isCash && details.isEmpty && distribution.isEmpty && message != null) {
      final text = _cashMessage(message);
      if (_meaningfulMessage(text)) {
        event.context.insert(0, JournalField('Запись кассы', text));
      }
    }
    if (originalNote != null) event.context.insert(0, originalNote!);
  }

  final ActionLogEntry log;
  final Map<String, dynamic> data;
  final String action;
  late final JournalEvent event;
  final explanations = <JournalField>[];
  JournalField? originalNote;
  final details = <JournalField>[];
  final distribution = <JournalField>[];
  PaymentAuditAddress? address;
  JournalField? cashierTime;
  bool get isPaymentRecord => const {
    'payment_document',
    'cashier_operation',
    'receipt_reconcile',
  }.contains(log.entityType);
  bool get _reversal => action == 'undo' || action == 'redo';
  bool get isCash =>
      cashActions.contains(action) &&
      (log.entityType == 'payment_document' ||
          log.entityType == 'cashier_operation');
  bool get automatic =>
      action == 'recovered_auto_payment' || action == 'reopened_auto_undo';
  String get author => automatic
      ? (log.userId > 0
            ? 'Автоматически · инициатор — ${event.author}'
            : 'Автоматически')
      : event.author;

  String get title {
    final message = log.message?.trim() ?? '';
    if (data.isEmpty) {
      final title = isCash ? _cashMessage(message) : message;
      if (_meaningfulMessage(title)) return title;
    }
    if (log.entityType == 'meter_value' &&
        data['superseded_value_id'] != null) {
      return 'Заменены показания за период';
    }
    if (isCash) {
      final verb = _reversal ? _reversalTitle : _actions[action]!;
      final amount = _number(data['amount'] ?? data['total_amount']);
      if (amount == null) return verb;
      // При отмене показываем номинал операции, знак изменения виден в проводке.
      return '$verb · ${formatRub(_reversal ? amount.abs() : amount)}';
    }
    if (_actions.containsKey(action)) return _actions[action]!;
    if (action == 'reload') {
      if (log.entityType == 'account_extra_service') {
        if (data['changed_count'] == 1) {
          if (data['added'] == 1) return 'Подключена дополнительная услуга';
          if (data['reactivated'] == 1) return 'Услуга подключена повторно';
          if (data['rate_changed'] == 1) return 'Изменена ставка услуги';
        }
        return 'Изменены подключения услуги';
      }
      if (data.containsKey('marked_sent_count')) {
        return 'Уведомления отмечены отправленными';
      }
      if (data.containsKey('bulk_created')) return 'Созданы лицевые счета';
      if (log.entityType == 'debt_notice' && data.containsKey('created')) {
        return 'Созданы уведомления о долге';
      }
      if (data.containsKey('import_kind') &&
          log.entityType.startsWith('meter')) {
        return log.entityType == 'meter'
            ? 'Загружены приборы из ГИС ЖКХ'
            : 'Загружены показания из ГИС ЖКХ';
      }
      final source = _sources[data['source']];
      if (source != null) return source;
      if (_meaningfulMessage(message)) return message;
    }
    if (action == 'update' && log.entityType == 'account_extra_service') {
      final status = data['is_active'];
      if (status is Map && status['new'] == false) {
        return 'Отключена дополнительная услуга';
      }
    }
    final object = _objects[log.entityType];
    if (object != null) {
      final verb = switch (action) {
        'create' => 'Создание',
        'update' => 'Изменение',
        'delete' => 'Удаление',
        _ => null,
      };
      if (verb != null) return '$verb $object';
    }
    if (_meaningfulMessage(message)) return message;
    return log.actionLabel == action ? 'Операция' : log.actionLabel;
  }

  String get _reversalTitle {
    final undo = action == 'undo';
    final rows =
        data[undo ? 'undone_operations' : 'restored_operations'] ??
        data['operations'];
    final kinds = rows is List
        ? rows.whereType<Map>().map((e) => e['type']).toSet()
        : const <dynamic>{};
    final kind =
        data['original_operation_type'] ??
        (kinds.length == 1 ? kinds.first : null);
    return switch (kind) {
      'payment' ||
      'pay_auto' => undo ? 'Отменена оплата' : 'Восстановлена оплата',
      'recalc' => undo ? 'Отменён перерасчёт' : 'Восстановлен перерасчёт',
      'charge' => undo ? 'Отменено начисление' : 'Восстановлено начисление',
      'correction' =>
        undo ? 'Отменена корректировка' : 'Восстановлена корректировка',
      _ => undo ? 'Отменена операция' : 'Восстановлена операция',
    };
  }

  String get subject {
    final account = _text(data['account_number']);
    final period = _text(
      data['period_date'] ?? data['period'] ?? data['anchor_period'],
    );
    final name =
        address?.summary ??
        _text(data['_entity_name']) ??
        _text(data['name']) ??
        _text(data['location_name']);
    final serial = _text(data['serial_number']);
    final service = _text(data['service']);
    final id = event.objectId;
    final parts = <String>[
      if (account != null)
        'ЛС № $account'
      else if (data['account_id'] is int && name == null)
        'Счёт в системе №${data['account_id']}',
      if (serial != null)
        'ПУ № $serial'
      else if (name != null &&
          name != account &&
          !name.contains('ЛС № $account'))
        name,
      if (period != null) _period(period),
      if (service != null && service != 'all') _service(service),
    ];
    if (parts.isEmpty && id != null) {
      return '${_entities[log.entityType] ?? 'Запись'} #$id';
    }
    return parts.join(' · ');
  }

  bool get lacksComparison =>
      event.differences.isEmpty &&
      !details.any((f) => f.before != null) &&
      (action == 'update' ||
          isCash ||
          const {
            'case_updated',
            'stage_changed',
            'cancel',
            'reconcile_undo',
          }.contains(action));

  bool get lacksReason =>
      (action == 'reconcile_undo'
          ? _text(data['reason']) == null
          : explanations.isEmpty) &&
      (_reversal ||
          const {
            'correction',
            'recalc',
            'reconcile_undo',
            'cancel',
            'case_reset',
            'period_close_undo',
          }.contains(action));

  String? get preview {
    if (event.differences.isNotEmpty) return event.differences.first.summary;
    if (distribution.isNotEmpty) {
      return distribution.map((e) => '${e.label} · ${e.value}').join('  •  ');
    }
    if (details.isNotEmpty && action != 'batch_upsert') {
      return details.first.summary;
    }
    final headline = title;
    final caption = subject;
    final parts = caption.split(' · ');
    for (final field in event.context) {
      if (field == originalNote ||
          headline.contains(field.value) ||
          parts.contains(field.value) ||
          caption.contains('№ ${field.value}') &&
              const {'Номер ЛС', 'Заводской номер'}.contains(field.label)) {
        continue;
      }
      if (field.label.startsWith('ID ') || field.label.startsWith('№ ')) {
        continue;
      }
      return field.summary;
    }
    if (lacksComparison) return 'Значения до и после не записаны';
    return null;
  }

  String? _label(String key) {
    if (key == 'total_paid' && log.entityType == 'receipt_reconcile') {
      return 'Сумма по чеку';
    }
    if (key == 'total_charged' && action == 'reload') return 'Начислено всего';
    if (key == 'amount' && _reversal) return 'Изменение суммы';
    if (key == 'is_undone' && action == 'undo') return 'Операция восстановлена';
    if (key == 'payment_date' &&
        isCash &&
        action != 'payment' &&
        action != 'pay_auto' &&
        !(_reversal && data['original_operation_type'] == 'payment')) {
      return _reversal ? 'Дата исходной операции' : 'Дата операции';
    }
    if (_labels.containsKey(key)) return _labels[key];
    final parts = _serviceField.firstMatch(key);
    if (parts != null) {
      final code = parts[2]!;
      final kind = parts[3] == null ? parts[1]! : 'debt_${parts[3]}';
      return '${_components[kind]} · ${_service(code)}';
    }
    return null;
  }

  static String serviceLabel(String code, {String? label}) {
    if (label != null && _russian.hasMatch(label)) return label.trim();
    final key = code.trim().toLowerCase();
    if (_services.containsKey(key)) return _services[key]!;
    if (label != null && _services.containsKey(label.toLowerCase())) {
      return _services[label.toLowerCase()]!;
    }
    return _russian.hasMatch(code) ? code.trim() : 'Дополнительная услуга';
  }

  String _service(String code, {String? label}) {
    if (code.contains(',')) {
      return code.split(',').map((part) => _service(part.trim())).join(', ');
    }
    final labels = data['service_labels'];
    return serviceLabel(
      code,
      label: labels is Map ? _text(labels[code]) ?? label : label,
    );
  }

  static ({int id, String type})? reversalTarget(String note) {
    final match = _operationNote.firstMatch(note.trim());
    if (match == null) return null;
    final id = int.tryParse(match[2]!);
    return id == null ? null : (id: id, type: match[3]!);
  }

  static String noteText(String note) {
    final match = _operationNote.firstMatch(note.trim());
    if (match == null) return note;
    final kind = switch (match[3]) {
      'payment' || 'pay_auto' => 'оплаты',
      'recalc' => 'перерасчёта',
      'correction' => 'корректировки',
      'charge' => 'начисления',
      _ => 'операции',
    };
    return '${match[1]} $kind №${match[2]}';
  }

  String? _value(String key, dynamic raw) {
    if (raw is List || raw is Map || raw is bool) return null;
    final text = raw.toString();
    if (key == 'note') return noteText(text);
    if (key == 'reason' && text == 'delete_all_payment_documents') {
      return 'Удаление всех платёжных документов';
    }
    if (_periodKeys.contains(key)) return _period(text);
    if (_readingFields.contains(key) && data['resource'] is String) {
      final unit = MeterUiHelper.unitLabel(
        data['resource'],
        _text(data['unit_code']),
      );
      return '$text $unit'.trim();
    }
    if (key.endsWith('_date') || _dates.contains(key)) {
      return formatDateRu(text);
    }
    if (_money.contains(key) ||
        _serviceField.hasMatch(key) ||
        key.startsWith('amount_')) {
      final n = _number(raw);
      if (n != null) return _rub(n, key.contains('debt'));
    }
    return switch (key) {
      'stage' => _stages[text],
      'recovery_status' => _recovery[text],
      'payment_method' =>
        _methods[text.toLowerCase()] ?? _translated(text, 'Другой способ'),
      'status' when isPaymentRecord =>
        _statuses[text] ?? _translated(text, 'Статус не распознан'),
      'status' => _statuses[text],
      'scenario' =>
        _scenarios[text] ?? _translated(text, 'Другой результат сверки'),
      'source_op' =>
        _sources[text] ??
            _actions[text] ??
            _translated(text, 'Другая операция'),
      'service' || 'service_type' || 'services' => _service(text),
      'notice_type' => _noticeTypes[text],
      'meter_kind' => MeterUiHelper.meterKindLabel(text),
      'reading_type' => MeterUiHelper.readingTypeLabel(text),
      'resource' => MeterUiHelper.resourceLabel(text),
      'unit_code' => MeterUiHelper.unitLabel(
        _text(data['resource']) ?? '',
        text,
      ),
      'source' when _sources.containsKey(text) => _sources[text],
      'source' when isPaymentRecord => _translated(text, 'Другой источник'),
      'source' when log.entityType.startsWith('meter') =>
        MeterUiHelper.valueSourceLabel(text),
      'archive_reason' => MeterUiHelper.archiveReasonLabel(text),
      'gis_sync_status' => MeterUiHelper.gisSyncStatusLabel(text),
      'recovery_method' ||
      'pretrial_delivery_method' ||
      'purpose' ||
      'volume_mode' ||
      'rate_source' => _modes[text],
      _ => null,
    };
  }

  void _operation(Map row, {bool legacyUndo = false}) {
    final field = _text(
      row['field_name'] ?? row['reverted_field'] ?? row['field'],
    );
    final parts = field == null ? null : _serviceField.firstMatch(field);
    final code =
        _text(row['service']) ?? parts?[2] ?? _text(row['service_label']);
    final service = code == null
        ? null
        : _service(code, label: _text(row['service_label']));
    final id = row['id'] ?? row['operation_id'];
    final suffix = [
      if (action == 'fix_declared_periods' && row['account_number'] != null)
        'ЛС № ${row['account_number']}',
      ?service,
      if (id is int) '№$id',
    ].join(' · ');
    String label(String text) => suffix.isEmpty ? text : '$text · $suffix';
    if (action == 'fix_declared_periods') {
      details.add(
        JournalField(
          label('Период оплаты'),
          _text(row['now']) ?? 'Не указан',
          before: _text(row['was']) ?? 'Не указан',
        ),
      );
      return;
    }
    final key = parts == null
        ? field
        : (parts[3] == null ? parts[1] : 'debt_${parts[3]}');
    final type = row['type'] ?? data['original_operation_type'] ?? action;
    final component = _components[key] ?? _components[type] ?? 'Сумма';
    final start = details.length;
    void change(String name, String oldKey, String newKey, bool debt) {
      if (!row.containsKey(oldKey) && !row.containsKey(newKey)) return;
      String value(String k) {
        final n = _number(row[k]);
        if (n != null) return _rub(n, debt);
        return row.containsKey(k) ? 'Пусто' : 'Не записано';
      }

      final before = value(oldKey);
      final after = value(newKey);
      if (before != after) {
        details.add(JournalField(label(name), after, before: before));
      }
    }

    change(
      component,
      row.containsKey('value_was') ? 'value_was' : 'old_value',
      row.containsKey('value_now') ? 'value_now' : 'new_value',
      key?.startsWith('debt') == true,
    );
    if (key != 'debt_end' || details.length == start) {
      change(
        'Долг на конец периода',
        row.containsKey('debt_end_was') ? 'debt_end_was' : 'old_debt_end',
        row.containsKey('debt_end_now') ? 'debt_end_now' : 'new_debt_end',
        true,
      );
    }
    final amount = _number(row['amount']);
    if (amount != null && !identical(row, data)) {
      final name = switch (type) {
        'recalc' => 'Перерасчёт',
        'charge' => 'Начисление',
        'correction' => 'Корректировка',
        'payment' || 'pay_auto' => 'Оплата',
        _ => 'Сумма операции',
      };
      final caption = [
        if (service == null || name != 'Оплата') name,
        ?service,
        if (id is int && details.length == start) '№$id',
      ].join(' · ');
      // В undone_operations записана исходная сумма, в operations — изменение.
      distribution.add(
        JournalField(caption, formatRub(legacyUndo ? -amount : amount)),
      );
    }
  }

  void _reading(Map row) {
    final meter = _text(row['serial_number']) ?? _text(row['meter_id']);
    final resource = _text(row['resource']);
    final prefix = [
      if (meter != null) 'ПУ № $meter',
      if (resource != null) MeterUiHelper.resourceLabel(resource),
    ].join(' · ');
    final unit = MeterUiHelper.unitLabel(
      resource ?? '',
      _text(row['unit_code']),
    );
    for (final key in _readingFields) {
      final item = row[key];
      if (item == null) continue;
      String value(dynamic v) => v == null ? 'Пусто' : '$v $unit'.trim();
      final name = [if (prefix.isNotEmpty) prefix, _labels[key]!].join(' · ');
      details.add(
        item is Map
            ? JournalField(name, value(item['new']), before: value(item['old']))
            : JournalField(name, value(item)),
      );
    }
  }
}

String? _text(dynamic value) {
  if (value is! String && value is! num) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}

num? _number(dynamic raw) {
  final n = raw is num ? raw : parseMoneyInput(_text(raw) ?? '');
  return n != null && n.isFinite ? n : null;
}

String _rub(num n, bool debt) =>
    debt && n < 0 ? 'Переплата ${formatRub(n.abs())}' : formatRub(n);
String _period(String value) => formatPeriodRu(
  RegExp(r'^\d{4}-\d{2}$').hasMatch(value) ? '$value-01' : value,
);

final _russian = RegExp(r'[А-Яа-яЁё]');
final _operationNote = RegExp(
  r'^(Отмена|Восстановление) операции #(\d+) \(([a-z_]+)\)$',
);
String _translated(String value, String fallback) =>
    _russian.hasMatch(value) ? value : fallback;
String _cashMessage(String text) => text.replaceAllMapped(
  RegExp(r'[A-Za-z_]+'),
  (match) => _services[match[0]!] ?? match[0]!,
);

bool _meaningfulMessage(String text) =>
    _russian.hasMatch(text) &&
    !RegExp(
      r'^(Обновление|Изменение|Создание|Удаление)( |$)|[{}]|[a-z]_[a-z]|[a-z]{3,}',
    ).hasMatch(text);
