import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../utils/app_theme.dart';

/// Максимальный размер файла решения суда (25 МБ — зеркалирует backend).
const int kLegalDecisionMaxFileBytes = 25 * 1024 * 1024;

/// Разрешённые расширения файлов решения суда.
const List<String> kLegalDecisionAllowedExtensions = [
  'pdf',
  'jpg',
  'jpeg',
  'png',
  'webp',
  'docx',
  'doc',
  'rtf',
  'odt',
];

/// Этап судебно-претензионной воронки (зеркалирует `app/models/legal_case.py`).
enum LegalCaseStage {
  none('none', 0, 'Не в работе', 'Нет'),
  pretrialSent('pretrial_sent', 1, 'Отправлено досудебное', 'Досудебное отправлено'),
  pretrialDelivered('pretrial_delivered', 2, 'Получено досудебное', 'Досудебное получено'),
  courtFiled('court_filed', 3, 'В суд направлен материал', 'В суде'),
  courtDecision('court_decision', 4, 'Есть судебное решение', 'Есть судебное решение');

  final String apiValue;
  final int order;
  final String label;
  final String shortLabel;

  const LegalCaseStage(this.apiValue, this.order, this.label, this.shortLabel);

  static LegalCaseStage fromApi(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final v in LegalCaseStage.values) {
      if (v.apiValue == normalized) return v;
    }
    return LegalCaseStage.none;
  }

  Color color(BuildContext context) {
    switch (this) {
      case LegalCaseStage.none:
        return Theme.of(context).colorScheme.onSurface.withAlpha(130);
      case LegalCaseStage.pretrialSent:
        return AppTheme.orange(context);
      case LegalCaseStage.pretrialDelivered:
        return AppTheme.systemIndigo;
      case LegalCaseStage.courtFiled:
        return AppTheme.systemPurple;
      case LegalCaseStage.courtDecision:
        return AppTheme.red(context);
    }
  }

  IconData get icon {
    switch (this) {
      case LegalCaseStage.none:
        return Icons.radio_button_unchecked_rounded;
      case LegalCaseStage.pretrialSent:
        return Icons.outgoing_mail;
      case LegalCaseStage.pretrialDelivered:
        return Icons.mark_email_read_rounded;
      case LegalCaseStage.courtFiled:
        return Icons.account_balance_rounded;
      case LegalCaseStage.courtDecision:
        return Icons.gavel_rounded;
    }
  }
}

/// Статус взыскания / исполнительного производства (Этап 5).
enum LegalRecoveryStatus {
  unrecovered('unrecovered', 'Не взыскано', 'Не взыскано'),
  recoveredManual('recovered_manual', 'Взыскано', 'Взыскано'),
  recoveredAuto(
    'recovered_auto',
    'Взыскано полностью (авто по оплате)',
    'Взыскано (авто)',
  );

  final String apiValue;
  final String label;
  final String shortLabel;

  const LegalRecoveryStatus(this.apiValue, this.label, this.shortLabel);

  bool get isRecovered => this != LegalRecoveryStatus.unrecovered;

  static LegalRecoveryStatus fromApi(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final v in LegalRecoveryStatus.values) {
      if (v.apiValue == normalized) return v;
    }
    return LegalRecoveryStatus.unrecovered;
  }
}

/// Способ вручения досудебного уведомления (Этап 2).
enum LegalDeliveryMethod {
  hand('hand', 'Вручено лично'),
  registeredMail('registered_mail', 'Заказным письмом'),
  electronic('electronic', 'Электронно (ГИС / портал)'),
  other('other', 'Другое');

  final String apiValue;
  final String label;

  const LegalDeliveryMethod(this.apiValue, this.label);

  static LegalDeliveryMethod? fromApi(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final normalized = raw.trim().toLowerCase();
    for (final v in LegalDeliveryMethod.values) {
      if (v.apiValue == normalized) return v;
    }
    return null;
  }
}

/// Способ взыскания (Этап 5 — ручное закрытие).
enum LegalRecoveryMethod {
  bailiff('bailiff', 'Судебный пристав (ФССП)'),
  voluntaryCashier('voluntary_cashier', 'Добровольная оплата в кассу'),
  bankTransfer('bank_transfer', 'Оплата через банк / перевод'),
  other('other', 'Другое');

  final String apiValue;
  final String label;

  const LegalRecoveryMethod(this.apiValue, this.label);

  static LegalRecoveryMethod? fromApi(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final normalized = raw.trim().toLowerCase();
    for (final v in LegalRecoveryMethod.values) {
      if (v.apiValue == normalized) return v;
    }
    return null;
  }
}

int? _parseInt(dynamic v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString());
}

double? _parseDouble(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString().replaceAll(',', '.'));
}

bool _isPreviewableMimeOrName(String? mimeType, String? filename) {
  final m = (mimeType ?? '').toLowerCase().trim();
  if (m == 'application/pdf' ||
      m == 'image/jpeg' ||
      m == 'image/jpg' ||
      m == 'image/png' ||
      m == 'image/webp') {
    return true;
  }
  final f = (filename ?? '').toLowerCase().trim();
  return f.endsWith('.pdf') ||
      f.endsWith('.jpg') ||
      f.endsWith('.jpeg') ||
      f.endsWith('.png') ||
      f.endsWith('.webp');
}

/// Плоский снимок судебно-претензионного дела по ЛС (`serialize_legal_case_summary`).
class LegalCaseSummary {
  final int? id;
  final int? organizationId;
  final int? accountId;
  final int? locationId;
  final int cycleNumber;

  final LegalCaseStage stage;
  final String stageLabel;

  // Этап 1
  final String? pretrialSentDate;
  final int? pretrialSentById;
  final String? pretrialSentNote;
  final int? debtNoticeId;

  // Этап 2
  final String? pretrialDeliveredDate;
  final int? pretrialDeliveredById;
  final String? pretrialDeliveryMethod;
  final String? pretrialDeliveryMethodLabel;
  final String? pretrialDeliveredNote;

  // Этап 3
  final String? courtFiledDate;
  final int? courtFiledById;
  final String? courtName;
  final String? caseNumber;
  final double? claimedPrincipal;
  final double? claimedPenalty;
  final double? claimedStateDuty;
  final String? courtFiledNote;

  // Этап 4
  final bool hasCourtDecision;
  final String? courtDecisionDate;
  final String? courtDecisionNumber;
  final int? courtDecisionById;
  final String? courtDecisionNote;

  // Файл решения суда
  final bool hasDecisionFile;
  final String? decisionFileOriginalName;
  final String? decisionFileMimeType;
  final int? decisionFileSizeBytes;
  final String? decisionFileUploadedAt;

  // Этап 5
  final LegalRecoveryStatus recoveryStatus;
  final String recoveryStatusLabel;
  final String? recoveredAt;
  final int? recoveredById;
  final String? recoveryMethod;
  final String? recoveryMethodLabel;
  final String? recoveryNote;
  final String? autoRecoveredPeriodDate;
  final int? autoRecoveredDocId;
  final String? autoRecoveredTxGroupId;

  final String? createdAt;
  final String? updatedAt;

  const LegalCaseSummary({
    this.id,
    this.organizationId,
    this.accountId,
    this.locationId,
    this.cycleNumber = 1,
    this.stage = LegalCaseStage.none,
    this.stageLabel = 'Не в работе',
    this.pretrialSentDate,
    this.pretrialSentById,
    this.pretrialSentNote,
    this.debtNoticeId,
    this.pretrialDeliveredDate,
    this.pretrialDeliveredById,
    this.pretrialDeliveryMethod,
    this.pretrialDeliveryMethodLabel,
    this.pretrialDeliveredNote,
    this.courtFiledDate,
    this.courtFiledById,
    this.courtName,
    this.caseNumber,
    this.claimedPrincipal,
    this.claimedPenalty,
    this.claimedStateDuty,
    this.courtFiledNote,
    this.hasCourtDecision = false,
    this.courtDecisionDate,
    this.courtDecisionNumber,
    this.courtDecisionById,
    this.courtDecisionNote,
    this.hasDecisionFile = false,
    this.decisionFileOriginalName,
    this.decisionFileMimeType,
    this.decisionFileSizeBytes,
    this.decisionFileUploadedAt,
    this.recoveryStatus = LegalRecoveryStatus.unrecovered,
    this.recoveryStatusLabel = 'Не взыскано',
    this.recoveredAt,
    this.recoveredById,
    this.recoveryMethod,
    this.recoveryMethodLabel,
    this.recoveryNote,
    this.autoRecoveredPeriodDate,
    this.autoRecoveredDocId,
    this.autoRecoveredTxGroupId,
    this.createdAt,
    this.updatedAt,
  });

  /// Единый критерий активного бейджа «Есть судебное решение».
  bool get isActiveCourtDecision =>
      stage == LegalCaseStage.courtDecision &&
      hasCourtDecision &&
      recoveryStatus == LegalRecoveryStatus.unrecovered;

  bool get isRecovered => recoveryStatus.isRecovered;

  /// Дело активно в работе (Этапы 1–4, ещё не взыскано).
  bool get isInWork => stage != LegalCaseStage.none && !isRecovered;

  /// Можно ли открыть файл решения во встроенном просмотрщике (PDF / изображения).
  bool get canPreviewDecisionFile =>
      hasDecisionFile &&
      _isPreviewableMimeOrName(decisionFileMimeType, decisionFileOriginalName);

  factory LegalCaseSummary.fromJson(Map<String, dynamic> json) {
    final stage = LegalCaseStage.fromApi(json['stage']?.toString());
    final recoveryStatus =
        LegalRecoveryStatus.fromApi(json['recovery_status']?.toString());
    final rawHasDecision = json['has_court_decision'];
    final serverActive = json['is_active_court_decision'] == true;
    final hasCourtDecision = rawHasDecision is bool
        ? rawHasDecision
        : (serverActive && stage == LegalCaseStage.courtDecision);

    return LegalCaseSummary(
      id: _parseInt(json['id']),
      organizationId: _parseInt(json['organization_id']),
      accountId: _parseInt(json['account_id']),
      locationId: _parseInt(json['location_id']),
      cycleNumber: _parseInt(json['cycle_number']) ?? 1,
      stage: stage,
      stageLabel: (json['stage_label'] as String?) ?? stage.label,
      pretrialSentDate: json['pretrial_sent_date']?.toString(),
      pretrialSentById: _parseInt(json['pretrial_sent_by_id']),
      pretrialSentNote: json['pretrial_sent_note']?.toString(),
      debtNoticeId: _parseInt(json['debt_notice_id']),
      pretrialDeliveredDate: json['pretrial_delivered_date']?.toString(),
      pretrialDeliveredById: _parseInt(json['pretrial_delivered_by_id']),
      pretrialDeliveryMethod: json['pretrial_delivery_method']?.toString(),
      pretrialDeliveryMethodLabel:
          json['pretrial_delivery_method_label']?.toString(),
      pretrialDeliveredNote: json['pretrial_delivered_note']?.toString(),
      courtFiledDate: json['court_filed_date']?.toString(),
      courtFiledById: _parseInt(json['court_filed_by_id']),
      courtName: json['court_name']?.toString(),
      caseNumber: json['case_number']?.toString(),
      claimedPrincipal: _parseDouble(json['claimed_principal']),
      claimedPenalty: _parseDouble(json['claimed_penalty']),
      claimedStateDuty: _parseDouble(json['claimed_state_duty']),
      courtFiledNote: json['court_filed_note']?.toString(),
      hasCourtDecision: hasCourtDecision,
      courtDecisionDate: json['court_decision_date']?.toString(),
      courtDecisionNumber: json['court_decision_number']?.toString(),
      courtDecisionById: _parseInt(json['court_decision_by_id']),
      courtDecisionNote: json['court_decision_note']?.toString(),
      hasDecisionFile: json['has_decision_file'] == true,
      decisionFileOriginalName:
          json['decision_file_original_name']?.toString(),
      decisionFileMimeType: json['decision_file_mime_type']?.toString(),
      decisionFileSizeBytes: _parseInt(json['decision_file_size_bytes']),
      decisionFileUploadedAt: json['decision_file_uploaded_at']?.toString(),
      recoveryStatus: recoveryStatus,
      recoveryStatusLabel:
          (json['recovery_status_label'] as String?) ?? recoveryStatus.label,
      recoveredAt: json['recovered_at']?.toString(),
      recoveredById: _parseInt(json['recovered_by_id']),
      recoveryMethod: json['recovery_method']?.toString(),
      recoveryMethodLabel: json['recovery_method_label']?.toString(),
      recoveryNote: json['recovery_note']?.toString(),
      autoRecoveredPeriodDate: json['auto_recovered_period_date']?.toString(),
      autoRecoveredDocId: _parseInt(json['auto_recovered_doc_id']),
      autoRecoveredTxGroupId: json['auto_recovered_tx_group_id']?.toString(),
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
    );
  }

  /// Безопасный парсер из nullable `Map` (например `row['legal_case']`).
  static LegalCaseSummary? tryFromDynamic(dynamic raw) {
    if (raw is LegalCaseSummary) return raw;
    if (raw is Map<String, dynamic>) return LegalCaseSummary.fromJson(raw);
    if (raw is Map) {
      return LegalCaseSummary.fromJson(Map<String, dynamic>.from(raw));
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'organization_id': organizationId,
        'account_id': accountId,
        'location_id': locationId,
        'cycle_number': cycleNumber,
        'stage': stage.apiValue,
        'stage_label': stageLabel,
        'pretrial_sent_date': pretrialSentDate,
        'pretrial_sent_by_id': pretrialSentById,
        'pretrial_sent_note': pretrialSentNote,
        'debt_notice_id': debtNoticeId,
        'pretrial_delivered_date': pretrialDeliveredDate,
        'pretrial_delivered_by_id': pretrialDeliveredById,
        'pretrial_delivery_method': pretrialDeliveryMethod,
        'pretrial_delivery_method_label': pretrialDeliveryMethodLabel,
        'pretrial_delivered_note': pretrialDeliveredNote,
        'court_filed_date': courtFiledDate,
        'court_filed_by_id': courtFiledById,
        'court_name': courtName,
        'case_number': caseNumber,
        'claimed_principal': claimedPrincipal,
        'claimed_penalty': claimedPenalty,
        'claimed_state_duty': claimedStateDuty,
        'court_filed_note': courtFiledNote,
        'has_court_decision': hasCourtDecision,
        'court_decision_date': courtDecisionDate,
        'court_decision_number': courtDecisionNumber,
        'court_decision_by_id': courtDecisionById,
        'court_decision_note': courtDecisionNote,
        'has_decision_file': hasDecisionFile,
        'decision_file_original_name': decisionFileOriginalName,
        'decision_file_mime_type': decisionFileMimeType,
        'decision_file_size_bytes': decisionFileSizeBytes,
        'decision_file_uploaded_at': decisionFileUploadedAt,
        'recovery_status': recoveryStatus.apiValue,
        'recovery_status_label': recoveryStatusLabel,
        'recovered_at': recoveredAt,
        'recovered_by_id': recoveredById,
        'recovery_method': recoveryMethod,
        'recovery_method_label': recoveryMethodLabel,
        'recovery_note': recoveryNote,
        'auto_recovered_period_date': autoRecoveredPeriodDate,
        'auto_recovered_doc_id': autoRecoveredDocId,
        'auto_recovered_tx_group_id': autoRecoveredTxGroupId,
        'is_active_court_decision': isActiveCourtDecision,
        'is_recovered': isRecovered,
        'created_at': createdAt,
        'updated_at': updatedAt,
      };
}

/// Запись таймлайна истории этапов (`serialize_legal_case_event`).
class LegalCaseEventItem {
  final int id;
  final int? legalCaseId;
  final int? accountId;
  final int cycleNumber;
  final String eventType;
  final LegalCaseStage? fromStage;
  final LegalCaseStage? toStage;
  final LegalRecoveryStatus? fromRecoveryStatus;
  final LegalRecoveryStatus? toRecoveryStatus;
  final String? sourceOp;
  final int? paymentDocumentId;
  final String? txGroupId;
  final double? debtSnapshot;
  final String? comment;
  final int? actorId;
  final String? actorName;
  final bool hasArchivedFile;
  final String? archivedFileOriginalName;
  final Map<String, dynamic>? metadataJson;
  final String? createdAt;

  const LegalCaseEventItem({
    required this.id,
    this.legalCaseId,
    this.accountId,
    this.cycleNumber = 1,
    required this.eventType,
    this.fromStage,
    this.toStage,
    this.fromRecoveryStatus,
    this.toRecoveryStatus,
    this.sourceOp,
    this.paymentDocumentId,
    this.txGroupId,
    this.debtSnapshot,
    this.comment,
    this.actorId,
    this.actorName,
    this.hasArchivedFile = false,
    this.archivedFileOriginalName,
    this.metadataJson,
    this.createdAt,
  });

  /// MIME-тип архивного файла прошлого цикла (если сохранён в `archived_snapshot`).
  String? get archivedFileMimeType =>
      metadataJson?['decision_file_mime_type']?.toString();

  bool get canPreviewArchivedFile =>
      hasArchivedFile &&
      _isPreviewableMimeOrName(archivedFileMimeType, archivedFileOriginalName);

  String get eventTitle {
    switch (eventType) {
      case 'stage_changed':
        return toStage != null
            ? 'Этап: ${toStage!.label}'
            : 'Изменён этап дела';
      case 'auto_recovered':
        return 'Взыскано автоматически (оплата в ПД)';
      case 'auto_reopened':
        return 'Авто-взыскание отменено (долг вернулся)';
      case 'recovery_changed':
        return toRecoveryStatus != null
            ? 'Взыскание: ${toRecoveryStatus!.label}'
            : 'Изменён статус взыскания';
      case 'new_cycle_started':
        return 'Начат новый цикл взыскания (цикл №$cycleNumber)';
      case 'file_uploaded':
        return 'Загружен файл решения суда';
      case 'file_replaced':
        return 'Заменён файл решения суда';
      case 'file_deleted':
        return 'Удалён файл решения суда';
      default:
        return 'Обновление дела';
    }
  }

  factory LegalCaseEventItem.fromJson(Map<String, dynamic> json) {
    final rawMeta = json['archived_snapshot'] ?? json['metadata_json'];
    final meta = rawMeta is Map ? Map<String, dynamic>.from(rawMeta) : null;
    final fromStageRaw = json['from_stage']?.toString();
    final toStageRaw = json['to_stage']?.toString();
    final fromRecRaw = json['from_recovery_status']?.toString();
    final toRecRaw = json['to_recovery_status']?.toString();

    return LegalCaseEventItem(
      id: _parseInt(json['id']) ?? 0,
      legalCaseId: _parseInt(json['legal_case_id']),
      accountId: _parseInt(json['account_id']),
      cycleNumber: _parseInt(json['cycle_number']) ?? 1,
      eventType: (json['event_type'] ?? 'stage_changed').toString(),
      fromStage: fromStageRaw != null && fromStageRaw.isNotEmpty
          ? LegalCaseStage.fromApi(fromStageRaw)
          : null,
      toStage: toStageRaw != null && toStageRaw.isNotEmpty
          ? LegalCaseStage.fromApi(toStageRaw)
          : null,
      fromRecoveryStatus: fromRecRaw != null && fromRecRaw.isNotEmpty
          ? LegalRecoveryStatus.fromApi(fromRecRaw)
          : null,
      toRecoveryStatus: toRecRaw != null && toRecRaw.isNotEmpty
          ? LegalRecoveryStatus.fromApi(toRecRaw)
          : null,
      sourceOp: json['source_op']?.toString(),
      paymentDocumentId: _parseInt(json['payment_document_id']),
      txGroupId: json['tx_group_id']?.toString(),
      debtSnapshot: _parseDouble(json['debt_snapshot']),
      comment: json['comment']?.toString(),
      actorId: _parseInt(json['actor_id']),
      actorName: json['actor_name']?.toString(),
      hasArchivedFile: json['has_archived_file'] == true,
      archivedFileOriginalName:
          json['archived_file_original_name']?.toString() ??
              meta?['decision_file_original_name']?.toString(),
      metadataJson: meta,
      createdAt: json['created_at']?.toString(),
    );
  }
}

/// Полная карточка дела ЛС (`GET/PUT /api/v1/legal-cases/account/{account_id}`).
class LegalCaseDetail {
  final LegalCaseSummary summary;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final String? locationName;
  final double currentDebt;
  final List<LegalCaseEventItem> events;

  const LegalCaseDetail({
    required this.summary,
    this.accountNumber,
    this.fio,
    this.address,
    this.locationName,
    this.currentDebt = 0.0,
    this.events = const [],
  });

  int? get id => summary.id;
  int? get accountId => summary.accountId;
  int get cycleNumber => summary.cycleNumber;
  LegalCaseStage get stage => summary.stage;
  LegalRecoveryStatus get recoveryStatus => summary.recoveryStatus;
  bool get isActiveCourtDecision => summary.isActiveCourtDecision;
  bool get isRecovered => summary.isRecovered;
  String? get updatedAt => summary.updatedAt;

  factory LegalCaseDetail.fromJson(Map<String, dynamic> json) {
    final rawEvents = json['events'];
    final events = rawEvents is List
        ? rawEvents
            .whereType<Map>()
            .map((e) => LegalCaseEventItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <LegalCaseEventItem>[];

    return LegalCaseDetail(
      summary: LegalCaseSummary.fromJson(json),
      accountNumber: json['account_number']?.toString(),
      fio: json['fio']?.toString(),
      address: json['address']?.toString(),
      locationName: json['location_name']?.toString(),
      currentDebt: _parseDouble(json['current_debt']) ?? 0.0,
      events: events,
    );
  }

  LegalCaseDetail copyWith({
    LegalCaseSummary? summary,
    double? currentDebt,
    List<LegalCaseEventItem>? events,
  }) {
    return LegalCaseDetail(
      summary: summary ?? this.summary,
      accountNumber: accountNumber,
      fio: fio,
      address: address,
      locationName: locationName,
      currentDebt: currentDebt ?? this.currentDebt,
      events: events ?? this.events,
    );
  }
}

/// Элемент списка дел (`GET /api/v1/legal-cases/`).
class LegalCaseListItem {
  final LegalCaseSummary summary;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final String? locationName;
  final double currentDebt;

  const LegalCaseListItem({
    required this.summary,
    this.accountNumber,
    this.fio,
    this.address,
    this.locationName,
    this.currentDebt = 0.0,
  });

  factory LegalCaseListItem.fromJson(Map<String, dynamic> json) {
    return LegalCaseListItem(
      summary: LegalCaseSummary.fromJson(json),
      accountNumber: json['account_number']?.toString(),
      fio: json['fio']?.toString(),
      address: json['address']?.toString(),
      locationName: json['location_name']?.toString(),
      currentDebt: _parseDouble(json['current_debt']) ?? 0.0,
    );
  }
}

/// Сводка счётчиков воронки (`GET /api/v1/legal-cases/` → `counts`).
class LegalCaseCounts {
  final int total;
  final int inWork;
  final int pretrialSent;
  final int pretrialDelivered;
  final int courtFiled;
  final int courtDecision;
  final int activeCourtDecision;
  final int recoveredManual;
  final int recoveredAuto;
  final int recoveredTotal;

  const LegalCaseCounts({
    this.total = 0,
    this.inWork = 0,
    this.pretrialSent = 0,
    this.pretrialDelivered = 0,
    this.courtFiled = 0,
    this.courtDecision = 0,
    this.activeCourtDecision = 0,
    this.recoveredManual = 0,
    this.recoveredAuto = 0,
    this.recoveredTotal = 0,
  });

  factory LegalCaseCounts.fromJson(Map<String, dynamic> json) {
    return LegalCaseCounts(
      total: _parseInt(json['total']) ?? 0,
      inWork: _parseInt(json['in_work']) ?? 0,
      pretrialSent: _parseInt(json['pretrial_sent']) ?? 0,
      pretrialDelivered: _parseInt(json['pretrial_delivered']) ?? 0,
      courtFiled: _parseInt(json['court_filed']) ?? 0,
      courtDecision: _parseInt(json['court_decision']) ?? 0,
      activeCourtDecision: _parseInt(json['active_court_decision']) ?? 0,
      recoveredManual: _parseInt(json['recovered_manual']) ?? 0,
      recoveredAuto: _parseInt(json['recovered_auto']) ?? 0,
      recoveredTotal: _parseInt(json['recovered_total']) ?? 0,
    );
  }
}

/// Ответ `GET /api/v1/legal-cases/`.
class LegalCaseListResponse {
  final List<LegalCaseListItem> items;
  final int total;
  final int skip;
  final int limit;
  final LegalCaseCounts counts;

  const LegalCaseListResponse({
    required this.items,
    required this.total,
    required this.skip,
    required this.limit,
    required this.counts,
  });

  factory LegalCaseListResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final items = rawItems is List
        ? rawItems
            .whereType<Map>()
            .map((e) => LegalCaseListItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <LegalCaseListItem>[];
    final rawCounts = json['counts'];
    final counts = rawCounts is Map
        ? LegalCaseCounts.fromJson(Map<String, dynamic>.from(rawCounts))
        : const LegalCaseCounts();
    return LegalCaseListResponse(
      items: items,
      total: _parseInt(json['total']) ?? items.length,
      skip: _parseInt(json['skip']) ?? 0,
      limit: _parseInt(json['limit']) ?? 200,
      counts: counts,
    );
  }
}

/// Скачанный бинарный файл решения суда (100% Web-safe `Uint8List` в памяти).
class LegalDecisionFileDownload {
  final Uint8List bytes;
  final String filename;
  final String mimeType;

  const LegalDecisionFileDownload({
    required this.bytes,
    required this.filename,
    required this.mimeType,
  });

  bool get canPreviewInline => _isPreviewableMimeOrName(mimeType, filename);
}
