/// Models for Action Logs (журнал действий).
/// Matches the backend response from /api/v1/action-logs/
library;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../utils/app_theme.dart';

class ActionLogEntry {
  final int id;
  final String? uuid;
  final int userId;
  final String actionType;   // create, update, delete, login, logout
  final String entityType;   // boiler_house, incident, saved_location, account, user, etc.
  final dynamic entityId;    // int or String (UUID for management_company)
  final Map<String, dynamic>? changes;
  final Map<String, dynamic>? entityData;
  final DateTime? timestamp;
  final String? deviceId;
  final String? requestId;
  final String? message;
  final String? messageDetails;
  final Map<String, String> fieldLabels;
  final String? scope;
  final String? screen;
  final String? type;
  final String? userName;

  ActionLogEntry({
    required this.id,
    this.uuid,
    required this.userId,
    required this.actionType,
    required this.entityType,
    this.entityId,
    this.changes,
    this.entityData,
    required this.timestamp,
    this.deviceId,
    this.requestId,
    this.message,
    this.messageDetails,
    this.fieldLabels = const {},
    this.scope,
    this.screen,
    this.type,
    this.userName,
  });

  // Сервер передаёт смещение UTC. У старых локальных записей без
  // смещения сохраняем исходное время, как в финансовом аудите.
  static DateTime? parseTimestamp(Object? value) {
    return DateTime.tryParse(value?.toString().trim() ?? '');
  }

  static String? automaticAuthor(
    String entityType,
    Map? changes,
  ) {
    if (entityType != 'incident') return null;
    final data = changes ?? const {};
    if ('${data['source']}'.startsWith('whatsapp_group_bot')) {
      return 'Бот WhatsApp';
    }
    if (data['automated'] == true ||
        data['auto_resolved'] == true ||
        (data['activated'] == true && data['start_push_sent'] == true)) {
      return 'Система (расписание)';
    }
    return null;
  }

  String formattedTime([String pattern = 'dd.MM.yyyy HH:mm:ss']) {
    final local = timestamp?.toLocal();
    return local == null ? 'Время не записано' : DateFormat(pattern).format(local);
  }

  factory ActionLogEntry.fromJson(Map<String, dynamic> json) {
    return ActionLogEntry(
      id: json['id'] is int ? json['id'] : int.tryParse('${json['id']}') ?? 0,
      uuid: json['uuid'] as String?,
      userId: json['user_id'] is int ? json['user_id'] : int.tryParse('${json['user_id']}') ?? 0,
      actionType: json['action_type'] as String? ?? '',
      entityType: json['entity_type'] as String? ?? '',
      entityId: json['entity_id'],
      changes: json['changes'] is Map ? Map<String, dynamic>.from(json['changes']) : null,
      entityData: json['entity_data'] is Map ? Map<String, dynamic>.from(json['entity_data']) : null,
      timestamp: parseTimestamp(json['timestamp']),
      deviceId: json['device_id'] as String?,
      requestId: json['request_id'] as String?,
      message: json['message'] is String ? json['message'] : null,
      messageDetails: json['message_details'] is String ? json['message_details'] : null,
      fieldLabels: json['field_labels'] is Map
          ? Map<String, String>.from(json['field_labels'])
          : const {},
      scope: json['scope'] is String ? json['scope'] : null,
      screen: json['screen'] is String ? json['screen'] : null,
      type: json['type'] is String ? json['type'] : null,
      userName: json['user_name']?.toString().trim().isNotEmpty == true
          ? json['user_name'].toString()
          : json['actor_name']?.toString(),
    );
  }

  /// Human-readable description of the action.
  String get displayDescription {
    if (message != null && message!.isNotEmpty) return message!;

    return '$actionLabel $entityLabel${entityId == null || entityId == 0 ? '' : ' #$entityId'}';
  }

  String get actionLabel {
    switch (actionType) {
      case 'create': return 'Создание';
      case 'update': return 'Обновление';
      case 'delete': return 'Удаление';
      case 'self_delete': return 'Удаление своего профиля';
      case 'block': return 'Блокировка';
      case 'unblock': return 'Разблокировка';
      case 'activate': return 'Активация';
      case 'deactivate': return 'Деактивация';
      case 'stop': return 'Остановка';
      case 'extend': return 'Продление';
      case 'report': return 'Жалоба';
      case 'login':  return 'Вход';
      case 'logout': return 'Выход';
      case 'payment': return 'Оплата';
      case 'pay_auto': return 'Автооплата';
      case 'undo': return 'Отмена операции';
      case 'redo': return 'Восстановление';
      case 'recalc': return 'Перерасчёт';
      case 'charge': return 'Начисление';
      case 'correction': return 'Корректировка';
      case 'period_close': return 'Закрытие периода';
      case 'period_close_undo': return 'Отмена закрытия периода';
      case 'period_delete': return 'Удаление периодов';
      case 'debt_backfill': return 'Разбивка входящего долга';
      case 'debt_backfill_undo': return 'Отмена разбивки долга';
      case 'fix_declared_periods': return 'Пересчёт периодов оплаты';
      case 'reload': return 'Массовое обновление';
      case 'delete_all': return 'Массовое удаление';
      case 'stage_changed': return 'Смена этапа';
      case 'file_uploaded': return 'Загрузка решения суда';
      case 'file_deleted': return 'Удаление файла решения';
      case 'recovered_manual': return 'Взыскано (вручную)';
      case 'recovered_auto_payment': return 'Взыскано (авто по оплате)';
      case 'reopened_auto_undo': return 'Возврат из взысканных';
      case 'new_cycle_started': return 'Новый цикл взыскания';
      case 'reconcile_scan':
      case 'scan':
        return 'Сканирование чека';
      case 'reconcile_apply':
      case 'apply':
        return 'Применение сверки по чеку';
      case 'reconcile_undo':
        return 'Откат сверки по чеку';
      case 'org_period_shift':
        return 'Сдвиг расчётного периода';
      case 'verify':
        return 'Поверка';
      case 'archive':
        return 'Архивация';
      case 'restore':
        return 'Восстановление';
      case 'replace':
        return 'Замена';
      case 'cancel':
        return 'Отмена показания';
      case 'batch_upsert':
        return 'Массовое внесение';
      default: return actionType;
    }
  }

  String get entityLabel {
    switch (entityType) {
      case 'boiler_house': return 'котельной';
      case 'incident': return 'инцидента';
      case 'saved_location': return 'дома';
      case 'account': return 'лицевого счёта';
      case 'user': return 'пользователя';
      case 'management_company': return 'управляющей компании';
      case 'payment_document': return 'платёжного документа';
      case 'cashier_operation': return 'кассовой операции';
      case 'tariff': return 'тарифа';
      case 'benefit': return 'льготы';
      case 'subsidy': return 'субсидии';
      case 'extra_service': return 'доп. услуги';
      case 'extra_service_subscriber': return 'подписки на доп. услугу';
      case 'gis_pd_penalty': return 'пени / неустойки ГИС';
      case 'gis_pd_debt': return 'долга ДПД ГИС';
      case 'gis_pd_energy': return 'составляющей стоимости ГИС';
      case 'gis_pd_requisite': return 'реквизита ПД ГИС';
      case 'debt_notice': return 'уведомления о долге';
      case 'meter_reading': return 'показания счётчика';
      case 'meter': return 'прибора учёта';
      case 'meter_value': return 'показания ПУ';
      case 'legal_case': return 'судебного дела';
      case 'receipt_reconcile': return 'сверки по чеку';
      case 'incident_photo': return 'фото инцидента';
      case 'incident_comment': return 'комментария к инциденту';
      case 'incident_attachment': return 'вложения инцидента';
      case 'incident_equipment_defect': return 'дефекта оборудования';
      case 'resident_announcement': return 'объявления жильцам';
      case 'resident': return 'жильца';
      case 'resident_profile': return 'досье жильца';
      case 'resident_document': return 'документа жильца';
      case 'house_document': return 'документа дома';
      case 'user_permission': return 'прав пользователя';
      case 'network_node': return 'узла теплосети';
      case 'pipe_segment': return 'участка теплотрассы';
      case 'pipe_inspection': return 'проверки теплотрассы';
      case 'boiler_equipment_unit': return 'котла';
      case 'equipment_component': return 'детали оборудования';
      case 'equipment_document': return 'документа оборудования';
      case 'equipment_change_log': return 'записи о замене';
      case 'organization': return 'организации';
      case 'saved_location_photo': return 'фото дома';
      case 'boiler_house_photo': return 'фото котельной';
      default: return entityType;
    }
  }

  /// Единая иконка для типа действия / сущности (включая `legal_case` и `receipt_reconcile`).
  IconData get actionIcon {
    switch (actionType) {
      case 'stage_changed':
        return Icons.gavel_rounded;
      case 'file_uploaded':
        return Icons.upload_file_rounded;
      case 'file_deleted':
        return Icons.delete_sweep_rounded;
      case 'recovered_manual':
      case 'recovered_auto_payment':
        return Icons.verified_rounded;
      case 'reopened_auto_undo':
        return Icons.history_rounded;
      case 'new_cycle_started':
        return Icons.restart_alt_rounded;
      case 'reconcile_scan':
      case 'scan':
        return Icons.document_scanner_rounded;
      case 'reconcile_apply':
      case 'apply':
        return Icons.fact_check_rounded;
      case 'reconcile_undo':
        return Icons.undo_rounded;
      case 'org_period_shift':
        return Icons.date_range_rounded;
      case 'verify':
        return Icons.verified_outlined;
      case 'archive':
        return Icons.archive_outlined;
      case 'restore':
        return Icons.unarchive_outlined;
      case 'replace':
        return Icons.swap_horiz_rounded;
      case 'cancel':
        return Icons.cancel_outlined;
      case 'batch_upsert':
        return Icons.playlist_add_check_rounded;
      case 'create':
        if (entityType == 'legal_case') return Icons.gavel_rounded;
        if (entityType == 'receipt_reconcile') return Icons.document_scanner_rounded;
        if (entityType == 'meter' || entityType == 'meter_value') {
          return Icons.speed_rounded;
        }
        return Icons.add_circle_outline_rounded;
      case 'update':
        if (entityType == 'legal_case') return Icons.gavel_rounded;
        if (entityType == 'receipt_reconcile') return Icons.fact_check_rounded;
        return Icons.edit_outlined;
      case 'delete':
      case 'delete_all':
        return Icons.delete_outline_rounded;
      case 'login':
        return Icons.login_rounded;
      case 'logout':
        return Icons.logout_rounded;
      case 'payment':
      case 'pay_auto':
        return Icons.payments_outlined;
      case 'undo':
        return Icons.undo_rounded;
      case 'redo':
        return Icons.redo_rounded;
      case 'recalc':
        return Icons.calculate_outlined;
      case 'charge':
        return Icons.receipt_long_outlined;
      case 'correction':
        return Icons.tune_rounded;
      case 'period_close':
        return Icons.calendar_today_rounded;
      default:
        if (entityType == 'legal_case') return Icons.gavel_rounded;
        if (entityType == 'receipt_reconcile') return Icons.document_scanner_rounded;
        return Icons.info_outline_rounded;
    }
  }

  /// Единый цвет для типа действия / сущности (включая `legal_case` и `receipt_reconcile`).
  Color actionColor(BuildContext context) {
    switch (actionType) {
      case 'stage_changed':
        return AppTheme.systemPurple;
      case 'file_uploaded':
        return AppTheme.accent(context);
      case 'file_deleted':
        return AppTheme.red(context);
      case 'recovered_manual':
      case 'recovered_auto_payment':
        return AppTheme.green(context);
      case 'reopened_auto_undo':
        return AppTheme.orange(context);
      case 'new_cycle_started':
        return AppTheme.systemIndigo;
      case 'reconcile_scan':
      case 'scan':
        return AppTheme.accent(context);
      case 'reconcile_apply':
      case 'apply':
        return AppTheme.green(context);
      case 'reconcile_undo':
        return AppTheme.orange(context);
      case 'org_period_shift':
        return AppTheme.systemIndigo;
      case 'verify':
        return AppTheme.green(context);
      case 'archive':
      case 'cancel':
        return AppTheme.orange(context);
      case 'restore':
        return AppTheme.systemMint;
      case 'replace':
        return AppTheme.systemPurple;
      case 'batch_upsert':
        return AppTheme.accent(context);
      case 'create':
        if (entityType == 'legal_case') return AppTheme.systemPurple;
        if (entityType == 'receipt_reconcile') return AppTheme.accent(context);
        return AppTheme.green(context);
      case 'update':
        if (entityType == 'legal_case') return AppTheme.systemPurple;
        if (entityType == 'receipt_reconcile') return AppTheme.green(context);
        return AppTheme.accent(context);
      case 'delete':
      case 'delete_all':
        return AppTheme.red(context);
      case 'login':
      case 'payment':
      case 'pay_auto':
        return AppTheme.green(context);
      case 'logout':
      case 'undo':
        return AppTheme.orange(context);
      case 'redo':
        return AppTheme.systemMint;
      case 'recalc':
        return AppTheme.systemPurple;
      case 'charge':
        return AppTheme.systemIndigo;
      case 'correction':
        return Colors.brown;
      case 'period_close':
        return Colors.blueGrey;
      default:
        if (entityType == 'legal_case') return AppTheme.systemPurple;
        if (entityType == 'receipt_reconcile') return AppTheme.accent(context);
        return Colors.blueGrey;
    }
  }
}

class ActionLogUser {
  final int id;
  final String username;
  final String? fullName;

  ActionLogUser({
    required this.id,
    required this.username,
    this.fullName,
  });

  factory ActionLogUser.fromJson(Map<String, dynamic> json) {
    return ActionLogUser(
      id: json['id'] as int,
      username: json['username'] as String,
      fullName: json['full_name'] as String?,
    );
  }

  String get displayName => fullName?.trim().isNotEmpty == true
      ? fullName!.trim()
      : username.trim();
}
