/// Модели модуля WhatsApp-рассылки абонентам.
library;

import '../utils/pulse_ai.dart';

double _toDouble(dynamic v) {
  if (v == null) return 0.0;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString().replaceAll(',', '.')) ?? 0.0;
}

int _toInt(dynamic v, [int fallback = 0]) {
  if (v == null) return fallback;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString()) ?? fallback;
}

class WhatsappProxyConfig {
  final bool configured;
  final String? scheme; // http | socks5
  final String? host;
  final int? port;
  final String? username;
  final bool hasPassword;
  final String? maskedUrl;
  final String? summary;
  final String source; // org | env | none
  final String? updatedAt;

  const WhatsappProxyConfig({
    this.configured = false,
    this.scheme,
    this.host,
    this.port,
    this.username,
    this.hasPassword = false,
    this.maskedUrl,
    this.summary,
    this.source = 'none',
    this.updatedAt,
  });

  factory WhatsappProxyConfig.fromJson(Map<String, dynamic> j) =>
      WhatsappProxyConfig(
        configured: j['configured'] == true,
        scheme: j['scheme']?.toString(),
        host: j['host']?.toString(),
        port: j['port'] != null ? _toInt(j['port']) : null,
        username: j['username']?.toString(),
        hasPassword: j['has_password'] == true,
        maskedUrl: j['masked_url']?.toString(),
        summary: j['summary']?.toString(),
        source: (j['source'] ?? 'none').toString(),
        updatedAt: j['updated_at']?.toString(),
      );
}

class WhatsappSessionStatus {
  final String orgId;
  final String status; // ready | qr | initializing | authenticated | disconnected | auth_failure | gateway_offline
  final String? qr;
  final int qrSeq;
  final String? qrIssuedAt;
  final String? qrExpiresAt;
  final int? qrTtlSec;
  final int? qrRemainingSec;
  final bool qrExpired;
  final String? phoneNumber;
  final String? pushname;
  final String? lastError;
  final bool hasSavedSession;
  final String? updatedAt;
  final WhatsappProxyConfig? proxy;

  const WhatsappSessionStatus({
    required this.orgId,
    required this.status,
    this.qr,
    this.qrSeq = 0,
    this.qrIssuedAt,
    this.qrExpiresAt,
    this.qrTtlSec,
    this.qrRemainingSec,
    this.qrExpired = false,
    this.phoneNumber,
    this.pushname,
    this.lastError,
    this.hasSavedSession = false,
    this.updatedAt,
    this.proxy,
  });

  bool get isReady => status == 'ready';
  bool get hasQr => status == 'qr' && qr != null && qr!.isNotEmpty;
  bool get isConnecting => status == 'initializing' || status == 'authenticated';
  bool get isGatewayOffline => status == 'gateway_offline';

  factory WhatsappSessionStatus.fromJson(Map<String, dynamic> j) =>
      WhatsappSessionStatus(
        orgId: (j['org_id'] ?? '').toString(),
        status: (j['status'] ?? 'disconnected').toString(),
        qr: j['qr']?.toString(),
        qrSeq: _toInt(j['qr_seq']),
        qrIssuedAt: j['qr_issued_at']?.toString(),
        qrExpiresAt: j['qr_expires_at']?.toString(),
        qrTtlSec: j['qr_ttl_sec'] != null ? _toInt(j['qr_ttl_sec']) : null,
        qrRemainingSec:
            j['qr_remaining_sec'] != null ? _toInt(j['qr_remaining_sec']) : null,
        qrExpired: j['qr_expired'] == true,
        phoneNumber: j['phone_number']?.toString(),
        pushname: j['pushname']?.toString(),
        lastError: j['last_error']?.toString(),
        hasSavedSession: j['has_saved_session'] == true,
        updatedAt: j['updated_at']?.toString(),
        proxy: j['proxy'] is Map
            ? WhatsappProxyConfig.fromJson(
                Map<String, dynamic>.from(j['proxy'] as Map),
              )
            : null,
      );
}

/// Пресеты родства/роли для дополнительных номеров лицевого счёта.
const List<(String, String)> kAccountPhoneRelationPresets = <(String, String)>[
  ('mother', 'Мать'),
  ('father', 'Отец'),
  ('brother', 'Брат'),
  ('sister', 'Сестра'),
  ('spouse', 'Супруг / супруга'),
  ('child', 'Сын / дочь'),
  ('relative', 'Родственник'),
  ('tenant', 'Квартирант'),
  ('owner', 'Собственник'),
  ('other', 'Другой контакт'),
];

String accountPhoneRelationLabel(String? key) {
  if (key == AccountPhoneItem.gisCandidate) return 'ГИС ЖКХ · не подтверждён';
  if (key == AccountPhoneItem.gisOwnerMatch) return 'ГИС ЖКХ · подтверждено по адресу и ФИО';
  for (final (k, lbl) in kAccountPhoneRelationPresets) {
    if (k == key) return lbl;
  }
  return 'Другой контакт';
}

class AccountPhoneItem {
  final String? updatedAt;
  static const gisCandidate = 'gis_candidate';
  static const gisOwnerMatch = 'gis_owner_match';
  bool get isGisCandidate => relationType == gisCandidate;
  bool get isGisOwnerMatch => relationType == gisOwnerMatch;
  bool get isGisImport => isGisCandidate || isGisOwnerMatch;
  final int id;
  final int? accountId;
  final String phone;
  final String? phoneDisplay;
  final String? canonicalPhone;
  final String relationType;
  final String relationLabel;
  final String? label;
  final String? note;
  final bool isPrimary;
  final bool waOptedIn;
  final bool waUnsubscribed;
  final bool gisOwnerMatchDirect;
  final bool hasWhatsappFlags;

  const AccountPhoneItem({
    this.updatedAt,
    required this.id,
    this.accountId,
    required this.phone,
    this.phoneDisplay,
    this.canonicalPhone,
    this.relationType = 'relative',
    this.relationLabel = 'Родственник',
    this.label,
    this.note,
    this.isPrimary = false,
    this.waOptedIn = false,
    this.waUnsubscribed = false,
    this.gisOwnerMatchDirect = false,
    this.hasWhatsappFlags = false,
  });

  String get displayTitle {
    final lbl = (label ?? '').trim();
    if (lbl.isEmpty) return relationLabel;
    return isGisImport ? '$relationLabel\n$lbl' : '$relationLabel · $lbl';
  }

  // Статус именно этого дополнительного телефона. В старых ответах и
  // локальных снимках оба флага могут отсутствовать.
  String? get gisWhatsappStatus {
    if (!isGisOwnerMatch) return null;
    if (waUnsubscribed) return 'WhatsApp · отписка';
    if (!hasWhatsappFlags) return null;
    return waOptedIn ? 'WhatsApp · есть согласие' : 'WhatsApp · нет согласия';
  }

  factory AccountPhoneItem.fromJson(Map<String, dynamic> j) {
    final rel = (j['relation_type'] ?? 'relative').toString();
    return AccountPhoneItem(
      updatedAt: j['updated_at']?.toString(),
      id: _toInt(j['id']),
      accountId: j['account_id'] != null ? _toInt(j['account_id']) : null,
      phone: (j['phone'] ?? '').toString(),
      phoneDisplay: j['phone_display']?.toString(),
      canonicalPhone: j['canonical_phone']?.toString(),
      relationType: rel,
      relationLabel: (j['relation_label'] ?? accountPhoneRelationLabel(rel))
          .toString(),
      label: j['label']?.toString(),
      note: j['note']?.toString(),
      isPrimary: j['is_primary'] == true,
      waOptedIn: j['wa_opted_in'] == true,
      waUnsubscribed: j['wa_unsubscribed'] == true,
      gisOwnerMatchDirect: j['gis_owner_match_direct'] == true,
      hasWhatsappFlags: j['wa_opted_in'] is bool && j['wa_unsubscribed'] is bool,
    );
  }
}

class WhatsappRecipientItem {
  final int accountId;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final String? addressWithApt;
  final String apartment;
  final String serviceName;
  final int? locationId;
  final String? locationName;
  final int? boilerHouseId;
  final String? boilerHouseName;
  final String? phone;
  final String? phoneDisplay;
  final String? rawAccountPhone;
  final String? phoneSource; // account | resident | extra_phone | dossier | null
  final bool hasPhone;
  final List<AccountPhoneItem> extraPhones;
  final int phonesCount;
  final List<String> missingDossierFields;
  final List<String> missingDossierLabels;
  final bool dossierReady;
  final bool waOptedIn;
  final bool waUnsubscribed;
  final bool gisOwnerMatchDirect;
  final String? waLastIncomingAt;
  final int sentThisMonthCount;
  final String? lastSentThisMonthAt;
  final String? lastSentThisMonthCampaign;
  final String monthStatus; // sent | in_progress | failed | skipped | unsubscribed | not_sent
  final String? monthLatestStatus;
  final int? paymentDocumentId;
  final String? periodDate;
  final String periodLabel;
  final double debtAmount;

  const WhatsappRecipientItem({
    required this.accountId,
    this.accountNumber,
    this.fio,
    this.address,
    this.addressWithApt,
    this.apartment = '',
    this.serviceName = 'жилищно-коммунальные услуги',
    this.locationId,
    this.locationName,
    this.boilerHouseId,
    this.boilerHouseName,
    this.phone,
    this.phoneDisplay,
    this.rawAccountPhone,
    this.phoneSource,
    required this.hasPhone,
    this.extraPhones = const [],
    this.phonesCount = 0,
    this.missingDossierFields = const [],
    this.missingDossierLabels = const [],
    this.dossierReady = false,
    this.waOptedIn = false,
    this.waUnsubscribed = false,
    this.gisOwnerMatchDirect = false,
    this.waLastIncomingAt,
    this.sentThisMonthCount = 0,
    this.lastSentThisMonthAt,
    this.lastSentThisMonthCampaign,
    this.monthStatus = 'not_sent',
    this.monthLatestStatus,
    this.paymentDocumentId,
    this.periodDate,
    this.periodLabel = '',
    required this.debtAmount,
  });

  factory WhatsappRecipientItem.fromJson(Map<String, dynamic> j) =>
      WhatsappRecipientItem(
        accountId: _toInt(j['account_id']),
        accountNumber: j['account_number']?.toString(),
        fio: j['fio']?.toString(),
        address: j['address']?.toString(),
        addressWithApt: j['address_with_apt']?.toString(),
        apartment: (j['apartment'] ?? '').toString(),
        serviceName: (j['service_name'] ?? 'жилищно-коммунальные услуги').toString(),
        locationId: j['location_id'] != null ? _toInt(j['location_id']) : null,
        locationName: j['location_name']?.toString(),
        boilerHouseId:
            j['boiler_house_id'] != null ? _toInt(j['boiler_house_id']) : null,
        boilerHouseName: j['boiler_house_name']?.toString(),
        phone: j['phone']?.toString(),
        phoneDisplay: j['phone_display']?.toString(),
        rawAccountPhone: j['raw_account_phone']?.toString(),
        phoneSource: j['phone_source']?.toString(),
        hasPhone: j['has_phone'] == true,
        extraPhones: ((j['extra_phones'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => AccountPhoneItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        phonesCount: _toInt(j['phones_count'], j['has_phone'] == true ? 1 : 0),
        missingDossierFields:
            ((j['missing_dossier_fields'] as List?) ?? const [])
                .map((e) => e.toString())
                .toList(),
        missingDossierLabels:
            ((j['missing_dossier_labels'] as List?) ?? const [])
                .map((e) => e.toString())
                .toList(),
        dossierReady: j['dossier_ready'] == true,
        waOptedIn: j['wa_opted_in'] == true,
        waUnsubscribed: j['wa_unsubscribed'] == true,
        gisOwnerMatchDirect: j['gis_owner_match_direct'] == true,
        waLastIncomingAt: j['wa_last_incoming_at']?.toString(),
        sentThisMonthCount: _toInt(j['sent_this_month_count']),
        lastSentThisMonthAt: j['last_sent_this_month_at']?.toString(),
        lastSentThisMonthCampaign:
            j['last_sent_this_month_campaign']?.toString(),
        monthStatus: (j['month_status'] ?? 'not_sent').toString(),
        monthLatestStatus: j['month_latest_status']?.toString(),
        paymentDocumentId: j['payment_document_id'] != null
            ? _toInt(j['payment_document_id'])
            : null,
        periodDate: j['period_date']?.toString(),
        periodLabel: (j['period_label'] ?? '').toString(),
        debtAmount: _toDouble(j['debt_amount']),
      );
}

class WhatsappRecipientsPage {
  final List<WhatsappRecipientItem> items;
  final int total;
  final int withPhoneCount;
  final int debtorsCount;
  final double totalDebt;
  final int optedInCount;
  final int gisOwnerMatchCount;
  final int? gisPolicyVersion;
  final bool allowGisOwnerMatchWithoutConsent;
  final int coldCount;
  final int unsubscribedCount;
  final String? statsMonth;
  final String? statsMonthLabel;
  final int sentThisMonthAccountsCount;
  final int notSentThisMonthAccountsCount;

  const WhatsappRecipientsPage({
    required this.items,
    required this.total,
    required this.withPhoneCount,
    required this.debtorsCount,
    required this.totalDebt,
    this.optedInCount = 0,
    this.gisOwnerMatchCount = 0,
    this.gisPolicyVersion,
    this.allowGisOwnerMatchWithoutConsent = false,
    this.coldCount = 0,
    this.unsubscribedCount = 0,
    this.statsMonth,
    this.statsMonthLabel,
    this.sentThisMonthAccountsCount = 0,
    this.notSentThisMonthAccountsCount = 0,
  });

  factory WhatsappRecipientsPage.fromJson(Map<String, dynamic> j) {
    final raw = (j['items'] as List?) ?? const [];
    return WhatsappRecipientsPage(
      items: raw
          .whereType<Map>()
          .map(
            (e) => WhatsappRecipientItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      total: _toInt(j['total']),
      withPhoneCount: _toInt(j['with_phone_count']),
      debtorsCount: _toInt(j['debtors_count']),
      totalDebt: _toDouble(j['total_debt']),
      optedInCount: _toInt(j['opted_in_count']),
      gisOwnerMatchCount: _toInt(j['gis_owner_match_count']),
      gisPolicyVersion: int.tryParse('${j['gis_policy_version']}'),
      allowGisOwnerMatchWithoutConsent:
          j['allow_gis_owner_match_without_consent'] == true,
      coldCount: _toInt(j['cold_count']),
      unsubscribedCount: _toInt(j['unsubscribed_count']),
      statsMonth: j['stats_month']?.toString(),
      statsMonthLabel: j['stats_month_label']?.toString(),
      sentThisMonthAccountsCount: _toInt(j['sent_this_month_accounts_count']),
      notSentThisMonthAccountsCount:
          _toInt(j['not_sent_this_month_accounts_count']),
    );
  }
}

class WhatsappScheduleEstimate {
  final int recipientsCount;
  final String? estimatedStartAt;
  final String? estimatedFinishAt;
  final int estimatedDays;
  final int estimatedDurationMinutes;

  const WhatsappScheduleEstimate({
    this.recipientsCount = 0,
    this.estimatedStartAt,
    this.estimatedFinishAt,
    this.estimatedDays = 0,
    this.estimatedDurationMinutes = 0,
  });

  factory WhatsappScheduleEstimate.fromJson(Map<String, dynamic> j) =>
      WhatsappScheduleEstimate(
        recipientsCount: _toInt(j['recipients_count']),
        estimatedStartAt: j['estimated_start_at']?.toString(),
        estimatedFinishAt: j['estimated_finish_at']?.toString(),
        estimatedDays: _toInt(j['estimated_days']),
        estimatedDurationMinutes: _toInt(j['estimated_duration_minutes']),
      );
}

class WhatsappPreviewSample {
  final int accountId;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final String phone;
  final String? phoneDisplay;
  final double debtAmount;
  final bool waOptedIn;
  final bool waUnsubscribed;
  final bool gisOwnerMatchDirect;
  final String? greetingMessage;
  final String renderedMessage;

  const WhatsappPreviewSample({
    required this.accountId,
    this.accountNumber,
    this.fio,
    this.address,
    required this.phone,
    this.phoneDisplay,
    required this.debtAmount,
    this.waOptedIn = false,
    this.waUnsubscribed = false,
    this.gisOwnerMatchDirect = false,
    this.greetingMessage,
    required this.renderedMessage,
  });

  factory WhatsappPreviewSample.fromJson(Map<String, dynamic> j) =>
      WhatsappPreviewSample(
        accountId: _toInt(j['account_id']),
        accountNumber: j['account_number']?.toString(),
        fio: j['fio']?.toString(),
        address: j['address']?.toString(),
        phone: (j['phone'] ?? '').toString(),
        phoneDisplay: j['phone_display']?.toString(),
        debtAmount: _toDouble(j['debt_amount']),
        waOptedIn: j['wa_opted_in'] == true,
        waUnsubscribed: j['wa_unsubscribed'] == true,
        gisOwnerMatchDirect: j['gis_owner_match_direct'] == true,
        greetingMessage: j['greeting_message']?.toString(),
        renderedMessage: (j['rendered_message'] ?? '').toString(),
      );
}

class WhatsappPreviewResponse {
  final String? previewToken;
  final int totalRecipients;
  final int activeRecipients;
  final int optedInCount;
  final int gisOwnerMatchCount;
  final int? gisPolicyVersion;
  final bool allowGisOwnerMatchWithoutConsent;
  final int coldCount;
  final int unsubscribedCount;
  final int debtorsCount;
  final double totalDebt;
  final String effectiveSendMode;
  final String campaignPurpose;
  final String? defaultGreetingTemplate;
  final List<String> greetingWarnings;
  final List<String> collectWarnings;
  final WhatsappScheduleEstimate? scheduleEstimate;
  final List<WhatsappPreviewSample> samples;

  const WhatsappPreviewResponse({
    this.previewToken,
    required this.totalRecipients,
    this.activeRecipients = 0,
    this.optedInCount = 0,
    this.gisOwnerMatchCount = 0,
    this.gisPolicyVersion,
    this.allowGisOwnerMatchWithoutConsent = false,
    this.coldCount = 0,
    this.unsubscribedCount = 0,
    required this.debtorsCount,
    required this.totalDebt,
    this.effectiveSendMode = 'two_step',
    this.campaignPurpose = 'debt',
    this.defaultGreetingTemplate,
    this.greetingWarnings = const [],
    this.collectWarnings = const [],
    this.scheduleEstimate,
    required this.samples,
  });

  factory WhatsappPreviewResponse.fromJson(Map<String, dynamic> j) {
    final raw = (j['samples'] as List?) ?? const [];
    final rawWarn = (j['greeting_warnings'] as List?) ?? const [];
    final rawCollectWarn = (j['collect_warnings'] as List?) ?? const [];
    final totalRec = _toInt(j['total_recipients']);
    return WhatsappPreviewResponse(
      previewToken: j['preview_token']?.toString().trim(),
      totalRecipients: totalRec,
      activeRecipients: _toInt(j['active_recipients'], totalRec),
      optedInCount: _toInt(j['opted_in_count']),
      gisOwnerMatchCount: _toInt(j['gis_owner_match_count']),
      gisPolicyVersion: int.tryParse('${j['gis_policy_version']}'),
      allowGisOwnerMatchWithoutConsent:
          j['allow_gis_owner_match_without_consent'] == true,
      coldCount: _toInt(j['cold_count']),
      unsubscribedCount: _toInt(j['unsubscribed_count']),
      debtorsCount: _toInt(j['debtors_count']),
      totalDebt: _toDouble(j['total_debt']),
      effectiveSendMode: (j['effective_send_mode'] ?? 'two_step').toString(),
      campaignPurpose: (j['campaign_purpose'] ?? 'debt').toString(),
      defaultGreetingTemplate: j['default_greeting_template']?.toString(),
      greetingWarnings: rawWarn.map((e) => e.toString()).toList(),
      collectWarnings: rawCollectWarn.map((e) => e.toString()).toList(),
      scheduleEstimate: j['schedule_estimate'] is Map
          ? WhatsappScheduleEstimate.fromJson(
              Map<String, dynamic>.from(j['schedule_estimate'] as Map),
            )
          : null,
      samples: raw
          .whereType<Map>()
          .map(
            (e) => WhatsappPreviewSample.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
    );
  }
}

class WhatsappCampaignEventItem {
  final int id;
  final int? campaignId;
  final int? recipientId;
  final String? phone;
  final String eventType;
  final String message;
  final Map<String, dynamic> payload;
  final String? createdAt;

  const WhatsappCampaignEventItem({
    required this.id,
    this.campaignId,
    this.recipientId,
    this.phone,
    required this.eventType,
    required this.message,
    this.payload = const {},
    this.createdAt,
  });

  factory WhatsappCampaignEventItem.fromJson(Map<String, dynamic> j) =>
      WhatsappCampaignEventItem(
        id: _toInt(j['id']),
        campaignId: j['campaign_id'] != null ? _toInt(j['campaign_id']) : null,
        recipientId:
            j['recipient_id'] != null ? _toInt(j['recipient_id']) : null,
        phone: j['phone']?.toString(),
        eventType: (j['event_type'] ?? '').toString(),
        message: (j['message'] ?? '').toString(),
        payload: j['payload'] is Map
            ? Map<String, dynamic>.from(j['payload'] as Map)
            : const {},
        createdAt: j['created_at']?.toString(),
      );
}

class WhatsappCampaignItem {
  final int id;
  final String title;
  final String messageTemplate;
  final String? greetingTemplate;
  final String status; // queued | running | waiting_replies | paused | completed | cancelled | failed
  final String sendMode; // two_step | opted_in_only | instant_single
  final String campaignPurpose; // debt | collect_dossier | announcement
  final List<String> collectFields;
  final Map<String, dynamic> filterSnapshot;
  final int delayMinSec;
  final int delayMaxSec;
  final int batchSizeMin;
  final int batchSizeMax;
  final int batchPauseMinSec;
  final int batchPauseMaxSec;
  final int workStartHour;
  final int workEndHour;
  final String timezone;
  final bool skipWeekends;
  final int dailyLimit;
  final int sentTodayCount;
  final int consecutiveErrors;
  final int circuitBreakerLimit;
  final String? pauseReason;
  final bool sendStopConfirmation;
  final bool dryRun;
  final int replyTtlDays;
  final String? nextSendAt;
  final int totalCount;
  final int queuedCount;
  final int greetingSentCount;
  final int optedInCount;
  final int sentCount;
  final int unsubscribedCount;
  final int failedCount;
  final int skippedCount;
  final int pendingCount;
  final String? lastError;
  final String? createdAt;
  final String? startedAt;
  final String? finishedAt;

  const WhatsappCampaignItem({
    required this.id,
    required this.title,
    required this.messageTemplate,
    this.greetingTemplate,
    required this.status,
    this.sendMode = 'two_step',
    this.campaignPurpose = 'debt',
    this.collectFields = const [],
    required this.filterSnapshot,
    required this.delayMinSec,
    required this.delayMaxSec,
    this.batchSizeMin = 5,
    this.batchSizeMax = 8,
    this.batchPauseMinSec = 2400,
    this.batchPauseMaxSec = 5400,
    this.workStartHour = 9,
    this.workEndHour = 19,
    this.timezone = 'Europe/Moscow',
    this.skipWeekends = false,
    this.dailyLimit = 20,
    this.sentTodayCount = 0,
    this.consecutiveErrors = 0,
    this.circuitBreakerLimit = 3,
    this.pauseReason,
    this.sendStopConfirmation = false,
    this.dryRun = false,
    this.replyTtlDays = 7,
    this.nextSendAt,
    required this.totalCount,
    this.queuedCount = 0,
    this.greetingSentCount = 0,
    this.optedInCount = 0,
    required this.sentCount,
    this.unsubscribedCount = 0,
    required this.failedCount,
    required this.skippedCount,
    required this.pendingCount,
    this.lastError,
    this.createdAt,
    this.startedAt,
    this.finishedAt,
  });

  bool get isActive =>
      status == 'queued' || status == 'running' || status == 'waiting_replies';
  bool get isPaused => status == 'paused';
  bool get isCircuitBreakerPaused =>
      status == 'paused' && (pauseReason ?? '').contains('Circuit Breaker');
  double get progress => totalCount <= 0
      ? 0.0
      : (sentCount + failedCount + skippedCount + unsubscribedCount) /
          totalCount;

  factory WhatsappCampaignItem.fromJson(Map<String, dynamic> j) =>
      WhatsappCampaignItem(
        id: _toInt(j['id']),
        title: (j['title'] ?? '').toString(),
        messageTemplate: (j['message_template'] ?? '').toString(),
        greetingTemplate: j['greeting_template']?.toString(),
        status: (j['status'] ?? 'queued').toString(),
        sendMode: (j['send_mode'] ?? 'two_step').toString(),
        campaignPurpose: (j['campaign_purpose'] ?? 'debt').toString(),
        collectFields: ((j['collect_fields'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        filterSnapshot: j['filter_snapshot'] is Map
            ? Map<String, dynamic>.from(j['filter_snapshot'] as Map)
            : const {},
        delayMinSec: _toInt(j['delay_min_sec'], 1500),
        delayMaxSec: _toInt(j['delay_max_sec'], 3900),
        batchSizeMin: _toInt(j['batch_size_min'], 5),
        batchSizeMax: _toInt(j['batch_size_max'], 8),
        batchPauseMinSec: _toInt(j['batch_pause_min_sec'], 2400),
        batchPauseMaxSec: _toInt(j['batch_pause_max_sec'], 5400),
        workStartHour: _toInt(j['work_start_hour'], 9),
        workEndHour: _toInt(j['work_end_hour'], 19),
        timezone: (j['timezone'] ?? 'Europe/Moscow').toString(),
        skipWeekends: j['skip_weekends'] == true,
        dailyLimit: _toInt(j['daily_limit'], 20),
        sentTodayCount: _toInt(j['sent_today_count']),
        consecutiveErrors: _toInt(j['consecutive_errors']),
        circuitBreakerLimit: _toInt(j['circuit_breaker_limit'], 3),
        pauseReason: j['pause_reason']?.toString(),
        sendStopConfirmation: j['send_stop_confirmation'] == true,
        dryRun: j['dry_run'] == true,
        replyTtlDays: _toInt(j['reply_ttl_days'], 7),
        nextSendAt: j['next_send_at']?.toString(),
        totalCount: _toInt(j['total_count']),
        queuedCount: _toInt(j['queued_count'], _toInt(j['pending_count'])),
        greetingSentCount: _toInt(j['greeting_sent_count']),
        optedInCount: _toInt(j['opted_in_count']),
        sentCount: _toInt(j['sent_count']),
        unsubscribedCount: _toInt(j['unsubscribed_count']),
        failedCount: _toInt(j['failed_count']),
        skippedCount: _toInt(j['skipped_count']),
        pendingCount: _toInt(j['pending_count']),
        lastError: j['last_error']?.toString(),
        createdAt: j['created_at']?.toString(),
        startedAt: j['started_at']?.toString(),
        finishedAt: j['finished_at']?.toString(),
      );
}

class WhatsappCampaignRecipientLog {
  final int id;
  final int campaignId;
  final int? accountId;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final String phone;
  final String? phoneDisplay;
  final double debtAmount;
  final String? greetingMessage;
  final String renderedMessage;
  final String status; // queued | sending | greeting_sent | opted_in | sent | unsubscribed | failed | skipped | cancelled
  final String? sendingStep;
  final String? greetingSentAt;
  final String? optedInAt;
  final String? waMessageId;
  final String? errorMessage;
  final String? nextAttemptAt;
  final String? sentAt;

  const WhatsappCampaignRecipientLog({
    required this.id,
    required this.campaignId,
    this.accountId,
    this.accountNumber,
    this.fio,
    this.address,
    required this.phone,
    this.phoneDisplay,
    required this.debtAmount,
    this.greetingMessage,
    required this.renderedMessage,
    required this.status,
    this.sendingStep,
    this.greetingSentAt,
    this.optedInAt,
    this.waMessageId,
    this.errorMessage,
    this.nextAttemptAt,
    this.sentAt,
  });

  factory WhatsappCampaignRecipientLog.fromJson(Map<String, dynamic> j) =>
      WhatsappCampaignRecipientLog(
        id: _toInt(j['id']),
        campaignId: _toInt(j['campaign_id']),
        accountId: j['account_id'] != null ? _toInt(j['account_id']) : null,
        accountNumber: j['account_number']?.toString(),
        fio: j['fio']?.toString(),
        address: j['address']?.toString(),
        phone: (j['phone'] ?? '').toString(),
        phoneDisplay: j['phone_display']?.toString(),
        debtAmount: _toDouble(j['debt_amount']),
        greetingMessage: j['greeting_message']?.toString(),
        renderedMessage: (j['rendered_message'] ?? '').toString(),
        status: (j['status'] ?? 'queued').toString(),
        sendingStep: j['sending_step']?.toString(),
        greetingSentAt: j['greeting_sent_at']?.toString(),
        optedInAt: j['opted_in_at']?.toString(),
        waMessageId: j['wa_message_id']?.toString(),
        errorMessage: j['error_message']?.toString(),
        nextAttemptAt: j['next_attempt_at']?.toString(),
        sentAt: j['sent_at']?.toString(),
      );
}

class WhatsappCampaignDetail {
  final WhatsappCampaignItem campaign;
  final List<WhatsappCampaignRecipientLog> recipients;
  final int recipientsTotal;
  final List<WhatsappCampaignEventItem> events;

  const WhatsappCampaignDetail({
    required this.campaign,
    required this.recipients,
    required this.recipientsTotal,
    this.events = const [],
  });

  factory WhatsappCampaignDetail.fromJson(Map<String, dynamic> j) {
    final raw = (j['recipients'] as List?) ?? const [];
    final rawEvents = (j['events'] as List?) ?? const [];
    return WhatsappCampaignDetail(
      campaign: WhatsappCampaignItem.fromJson(j),
      recipients: raw
          .whereType<Map>()
          .map(
            (e) => WhatsappCampaignRecipientLog.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .toList(),
      recipientsTotal: _toInt(j['recipients_total'], raw.length),
      events: rawEvents
          .whereType<Map>()
          .map(
            (e) => WhatsappCampaignEventItem.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .toList(),
    );
  }
}

class WhatsappMonthlyDeliveryItem {
  final int recipientId;
  final int campaignId;
  final String campaignTitle;
  final String sendMode;
  final bool dryRun;
  final String status;
  final String? sentAt;
  final String? greetingSentAt;
  final String? optedInAt;
  final String? eventAt;
  final String? errorMessage;

  const WhatsappMonthlyDeliveryItem({
    required this.recipientId,
    required this.campaignId,
    required this.campaignTitle,
    this.sendMode = 'two_step',
    this.dryRun = false,
    required this.status,
    this.sentAt,
    this.greetingSentAt,
    this.optedInAt,
    this.eventAt,
    this.errorMessage,
  });

  factory WhatsappMonthlyDeliveryItem.fromJson(Map<String, dynamic> j) =>
      WhatsappMonthlyDeliveryItem(
        recipientId: _toInt(j['recipient_id']),
        campaignId: _toInt(j['campaign_id']),
        campaignTitle: (j['campaign_title'] ?? '').toString(),
        sendMode: (j['send_mode'] ?? 'two_step').toString(),
        dryRun: j['dry_run'] == true,
        status: (j['status'] ?? 'queued').toString(),
        sentAt: j['sent_at']?.toString(),
        greetingSentAt: j['greeting_sent_at']?.toString(),
        optedInAt: j['opted_in_at']?.toString(),
        eventAt: j['event_at']?.toString(),
        errorMessage: j['error_message']?.toString(),
      );
}

class WhatsappMonthlyAccountRow {
  final int accountId;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final String? locationName;
  final String? boilerHouseName;
  final String? phone;
  final String? phoneDisplay;
  final double debtAmount;
  final bool waOptedIn;
  final bool waUnsubscribed;
  final String monthStatus; // sent | in_progress | failed | skipped | not_sent | unsubscribed
  final String? monthLatestStatus;
  final int sentCount;
  final int inProgressCount;
  final int failedCount;
  final int skippedCount;
  final String? lastSentAt;
  final String? lastEventAt;
  final String? lastCampaignTitle;
  final String? lastError;
  final List<WhatsappMonthlyDeliveryItem> deliveries;

  const WhatsappMonthlyAccountRow({
    required this.accountId,
    this.accountNumber,
    this.fio,
    this.address,
    this.locationName,
    this.boilerHouseName,
    this.phone,
    this.phoneDisplay,
    required this.debtAmount,
    this.waOptedIn = false,
    this.waUnsubscribed = false,
    required this.monthStatus,
    this.monthLatestStatus,
    this.sentCount = 0,
    this.inProgressCount = 0,
    this.failedCount = 0,
    this.skippedCount = 0,
    this.lastSentAt,
    this.lastEventAt,
    this.lastCampaignTitle,
    this.lastError,
    this.deliveries = const [],
  });

  factory WhatsappMonthlyAccountRow.fromJson(Map<String, dynamic> j) {
    final rawDel = (j['deliveries'] as List?) ?? const [];
    return WhatsappMonthlyAccountRow(
      accountId: _toInt(j['account_id']),
      accountNumber: j['account_number']?.toString(),
      fio: j['fio']?.toString(),
      address: j['address']?.toString(),
      locationName: j['location_name']?.toString(),
      boilerHouseName: j['boiler_house_name']?.toString(),
      phone: j['phone']?.toString(),
      phoneDisplay: j['phone_display']?.toString(),
      debtAmount: _toDouble(j['debt_amount']),
      waOptedIn: j['wa_opted_in'] == true,
      waUnsubscribed: j['wa_unsubscribed'] == true,
      monthStatus: (j['month_status'] ?? 'not_sent').toString(),
      monthLatestStatus: j['month_latest_status']?.toString(),
      sentCount: _toInt(j['sent_count']),
      inProgressCount: _toInt(j['in_progress_count']),
      failedCount: _toInt(j['failed_count']),
      skippedCount: _toInt(j['skipped_count']),
      lastSentAt: j['last_sent_at']?.toString(),
      lastEventAt: j['last_event_at']?.toString(),
      lastCampaignTitle: j['last_campaign_title']?.toString(),
      lastError: j['last_error']?.toString(),
      deliveries: rawDel
          .whereType<Map>()
          .map(
            (e) => WhatsappMonthlyDeliveryItem.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .toList(),
    );
  }
}

class WhatsappMonthlySummary {
  final int totalWithPhone;
  final int sentAccountsCount;
  final int sentMessagesCount;
  final int notSentCount;
  final int skippedCount;
  final int failedCount;
  final int inProgressCount;
  final int unsubscribedCount;
  final int campaignsCount;

  const WhatsappMonthlySummary({
    this.totalWithPhone = 0,
    this.sentAccountsCount = 0,
    this.sentMessagesCount = 0,
    this.notSentCount = 0,
    this.skippedCount = 0,
    this.failedCount = 0,
    this.inProgressCount = 0,
    this.unsubscribedCount = 0,
    this.campaignsCount = 0,
  });

  factory WhatsappMonthlySummary.fromJson(Map<String, dynamic> j) =>
      WhatsappMonthlySummary(
        totalWithPhone: _toInt(j['total_with_phone']),
        sentAccountsCount: _toInt(j['sent_accounts_count']),
        sentMessagesCount: _toInt(j['sent_messages_count']),
        notSentCount: _toInt(j['not_sent_count']),
        skippedCount: _toInt(j['skipped_count']),
        failedCount: _toInt(j['failed_count']),
        inProgressCount: _toInt(j['in_progress_count']),
        unsubscribedCount: _toInt(j['unsubscribed_count']),
        campaignsCount: _toInt(j['campaigns_count']),
      );
}

class WhatsappMonthlyReport {
  final String month;
  final String monthLabel;
  final List<String> availableMonths;
  final WhatsappMonthlySummary summary;
  final List<WhatsappCampaignItem> campaigns;
  final List<WhatsappMonthlyAccountRow> items;
  final int total;
  final List<int> notSentAccountIds;

  const WhatsappMonthlyReport({
    required this.month,
    required this.monthLabel,
    this.availableMonths = const [],
    required this.summary,
    this.campaigns = const [],
    this.items = const [],
    this.total = 0,
    this.notSentAccountIds = const [],
  });

  factory WhatsappMonthlyReport.fromJson(Map<String, dynamic> j) {
    final rawMonths = (j['available_months'] as List?) ?? const [];
    final rawCamps = (j['campaigns'] as List?) ?? const [];
    final rawItems = (j['items'] as List?) ?? const [];
    final rawNotSent = (j['not_sent_account_ids'] as List?) ?? const [];
    return WhatsappMonthlyReport(
      month: (j['month'] ?? '').toString(),
      monthLabel: (j['month_label'] ?? '').toString(),
      availableMonths: rawMonths.map((e) => e.toString()).toList(),
      summary: j['summary'] is Map
          ? WhatsappMonthlySummary.fromJson(
              Map<String, dynamic>.from(j['summary'] as Map),
            )
          : const WhatsappMonthlySummary(),
      campaigns: rawCamps
          .whereType<Map>()
          .map(
            (e) => WhatsappCampaignItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      items: rawItems
          .whereType<Map>()
          .map(
            (e) => WhatsappMonthlyAccountRow.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .toList(),
      total: _toInt(j['total'], rawItems.length),
      notSentAccountIds: rawNotSent
          .map((e) => _toInt(e))
          .where((id) => id > 0)
          .toList(),
    );
  }
}

class WhatsappBotSummary {
  final String? updatedAt;
  final int? gisPolicyVersion;
  final bool botEnabled;
  final bool? pulseDmEnabled;
  final bool? pulseDmAutomatic;
  final String? pulseDmStatusText;
  final bool allowGisOwnerMatchWithoutConsent;
  final int totalDialogs;
  final int activeDialogsCount;
  final int closedDialogsCount;
  final int nonResidentsCount;
  final int needsOperatorCount;
  final int ownerPhonesPendingCount;
  final int botActiveCount;
  final int totalUnreadCount;
  final int totalGroupsCount;
  final int monitoredGroupsCount;
  final int groupIncidentsCount;
  final int groupSpamWarningsCount;

  const WhatsappBotSummary({
    this.updatedAt,
    this.botEnabled = true,
    this.pulseDmEnabled,
    this.pulseDmAutomatic,
    this.pulseDmStatusText,
    this.gisPolicyVersion,
    this.allowGisOwnerMatchWithoutConsent = false,
    this.totalDialogs = 0,
    this.activeDialogsCount = 0,
    this.closedDialogsCount = 0,
    this.nonResidentsCount = 0,
    this.needsOperatorCount = 0,
    this.ownerPhonesPendingCount = 0,
    this.botActiveCount = 0,
    this.totalUnreadCount = 0,
    this.totalGroupsCount = 0,
    this.monitoredGroupsCount = 0,
    this.groupIncidentsCount = 0,
    this.groupSpamWarningsCount = 0,
  });

  int get attentionCount =>
      needsOperatorCount > ownerPhonesPendingCount
          ? needsOperatorCount
          : ownerPhonesPendingCount;

  bool get pulseDmWaiting => pulseDmAutomatic == true && pulseDmEnabled == false;

  factory WhatsappBotSummary.fromJson(Map<String, dynamic> j) =>
      WhatsappBotSummary(
        updatedAt: j['updated_at']?.toString(),
        botEnabled: j['bot_enabled'] != false,
        pulseDmEnabled: j['pulse_dm_enabled'] is bool
            ? j['pulse_dm_enabled'] as bool
            : null,
        pulseDmAutomatic: j['pulse_dm_automatic'] is bool
            ? j['pulse_dm_automatic'] as bool
            : null,
        pulseDmStatusText: pulseAiStatus(j['pulse_dm_status_text']?.toString()),
        gisPolicyVersion: int.tryParse('${j['gis_policy_version']}'),
        allowGisOwnerMatchWithoutConsent:
            j['allow_gis_owner_match_without_consent'] == true,
        totalDialogs: _toInt(j['total_dialogs']),
        activeDialogsCount: _toInt(j['active_dialogs_count']),
        closedDialogsCount: _toInt(j['closed_dialogs_count']),
        nonResidentsCount: _toInt(j['non_residents_count']),
        needsOperatorCount: _toInt(j['needs_operator_count']),
        ownerPhonesPendingCount: _toInt(j['owner_phones_pending_count']),
        botActiveCount: _toInt(j['bot_active_count']),
        totalUnreadCount: _toInt(j['total_unread_count']),
        totalGroupsCount: _toInt(j['total_groups_count']),
        monitoredGroupsCount: _toInt(j['monitored_groups_count']),
        groupIncidentsCount: _toInt(j['group_incidents_count']),
        groupSpamWarningsCount: _toInt(j['group_spam_warnings_count']),
      );
}

class WhatsappDialogMessage {
  final int id;
  final String direction; // in | out
  final String senderType; // resident | bot | campaign | operator
  final int? senderUserId;
  final String text;
  final String? intent;
  final String deliveryStatus; // received | queued | sending | sent | failed
  final String? scheduledSendAt;
  final String? errorMessage;
  final String? createdAt;

  const WhatsappDialogMessage({
    required this.id,
    required this.direction,
    required this.senderType,
    this.senderUserId,
    required this.text,
    this.intent,
    required this.deliveryStatus,
    this.scheduledSendAt,
    this.errorMessage,
    this.createdAt,
  });

  bool get isIncoming => direction == 'in';

  factory WhatsappDialogMessage.fromJson(Map<String, dynamic> j) =>
      WhatsappDialogMessage(
        id: _toInt(j['id']),
        direction: (j['direction'] ?? 'in').toString(),
        senderType: (j['sender_type'] ?? 'resident').toString(),
        senderUserId: j['sender_user_id'] == null
            ? null
            : _toInt(j['sender_user_id']),
        text: (j['text'] ?? '').toString(),
        intent: j['intent']?.toString(),
        deliveryStatus: (j['delivery_status'] ?? 'received').toString(),
        scheduledSendAt: j['scheduled_send_at']?.toString(),
        errorMessage: j['sender_type'] == 'bot'
            ? pulseAiStatus(j['error_message']?.toString())
            : j['error_message']?.toString(),
        createdAt: j['created_at']?.toString(),
      );
}

class WhatsappDialogItem {
  final String? updatedAt;
  final int id;
  final int? accountId;
  final int? campaignId;
  final String phone;
  final String? phoneDisplay;
  final String canonicalPhone;
  final String? contactName;
  final String? address;
  final String? accountNumber;
  final String state;
  final String missionType; // general | collect_dossier
  final List<String> collectFields;
  final Map<String, String> collectedFields;
  final bool botPaused;
  final bool needsOperator;
  final String? operatorReason;
  final String? extractedOwnerPhone;
  final String? extractedOwnerPhoneDisplay;
  final String? extractedOwnerNote;
  final bool ownerPhoneApplied;
  final String? previousAccountPhone;
  final String? previousAccountPhoneDisplay;
  final int autoReplyCount;
  final int unreadCount;
  final String? lastMessageText;
  final String? lastMessageDirection;
  final String? lastMessageAt;
  final String? createdAt;
  final List<WhatsappDialogMessage> messages;

  const WhatsappDialogItem({
    this.updatedAt,
    required this.id,
    this.accountId,
    this.campaignId,
    required this.phone,
    this.phoneDisplay,
    required this.canonicalPhone,
    this.contactName,
    this.address,
    this.accountNumber,
    required this.state,
    this.missionType = 'general',
    this.collectFields = const [],
    this.collectedFields = const {},
    this.botPaused = false,
    this.needsOperator = false,
    this.operatorReason,
    this.extractedOwnerPhone,
    this.extractedOwnerPhoneDisplay,
    this.extractedOwnerNote,
    this.ownerPhoneApplied = false,
    this.previousAccountPhone,
    this.previousAccountPhoneDisplay,
    this.autoReplyCount = 0,
    this.unreadCount = 0,
    this.lastMessageText,
    this.lastMessageDirection,
    this.lastMessageAt,
    this.createdAt,
    this.messages = const [],
  });

  bool get hasPendingOwnerPhone =>
      extractedOwnerPhone != null &&
      extractedOwnerPhone!.isNotEmpty &&
      !ownerPhoneApplied;

  factory WhatsappDialogItem.fromJson(Map<String, dynamic> j) {
    final rawMsgs = (j['messages'] as List?) ?? const [];
    return WhatsappDialogItem(
      updatedAt: j['updated_at']?.toString(),
      id: _toInt(j['id']),
      accountId: j['account_id'] == null ? null : _toInt(j['account_id']),
      campaignId: j['campaign_id'] == null ? null : _toInt(j['campaign_id']),
      phone: (j['phone'] ?? '').toString(),
      phoneDisplay: j['phone_display']?.toString(),
      canonicalPhone: (j['canonical_phone'] ?? '').toString(),
      contactName: j['contact_name']?.toString(),
      address: j['address']?.toString(),
      accountNumber: j['account_number']?.toString(),
      state: (j['state'] ?? 'bot_active').toString(),
      missionType: (j['mission_type'] ?? 'general').toString(),
      collectFields: ((j['collect_fields'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      collectedFields: j['collected_fields'] is Map
          ? (j['collected_fields'] as Map).map(
              (k, v) => MapEntry(k.toString(), (v ?? '').toString()),
            )
          : const {},
      botPaused: j['bot_paused'] == true,
      needsOperator: j['needs_operator'] == true,
      operatorReason: j['operator_reason']?.toString(),
      extractedOwnerPhone: j['extracted_owner_phone']?.toString(),
      extractedOwnerPhoneDisplay: j['extracted_owner_phone_display']?.toString(),
      extractedOwnerNote: j['extracted_owner_note']?.toString(),
      ownerPhoneApplied: j['owner_phone_applied'] == true,
      previousAccountPhone: j['previous_account_phone']?.toString(),
      previousAccountPhoneDisplay: j['previous_account_phone_display']?.toString(),
      autoReplyCount: _toInt(j['auto_reply_count']),
      unreadCount: _toInt(j['unread_count']),
      lastMessageText: j['last_message_text']?.toString(),
      lastMessageDirection: j['last_message_direction']?.toString(),
      lastMessageAt: j['last_message_at']?.toString(),
      createdAt: j['created_at']?.toString(),
      messages: rawMsgs
          .whereType<Map>()
          .map(
            (e) => WhatsappDialogMessage.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
    );
  }
}

class WhatsappDialogsPage {
  final List<WhatsappDialogItem> items;
  final int total;
  final WhatsappBotSummary summary;

  const WhatsappDialogsPage({
    this.items = const [],
    this.total = 0,
    this.summary = const WhatsappBotSummary(),
  });

  factory WhatsappDialogsPage.fromJson(Map<String, dynamic> j) {
    final raw = (j['items'] as List?) ?? const [];
    return WhatsappDialogsPage(
      items: raw
          .whereType<Map>()
          .map(
            (e) => WhatsappDialogItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      total: _toInt(j['total'], raw.length),
      summary: j['summary'] is Map
          ? WhatsappBotSummary.fromJson(
              Map<String, dynamic>.from(j['summary'] as Map),
            )
          : const WhatsappBotSummary(),
    );
  }
}

class WhatsappGroupDecision {
  final DateTime? at;
  final String outcome;
  final String reason;

  const WhatsappGroupDecision(this.at, this.outcome, this.reason);

  static List<WhatsappGroupDecision>? recent(dynamic raw) {
    if (raw is! List) return null;
    final items = [
      for (final item in raw.whereType<Map>())
        WhatsappGroupDecision(
          DateTime.tryParse('${item['at']}'),
          item['outcome']?.toString() ?? '',
          pulseAiStatus(item['reason']?.toString()) ?? '',
        ),
    ];
    items.sort((a, b) => (b.at?.millisecondsSinceEpoch ?? 0)
        .compareTo(a.at?.millisecondsSinceEpoch ?? 0));
    return items.take(5).toList(growable: false);
  }
}

class WhatsappGroupChatItem {
  final String? updatedAt;
  final int id;
  final String groupJid;
  final String subject;
  final String? description;
  final int participantsCount;
  final bool announceOnly;
  final bool monitoringEnabled;
  /// Старые серверы не сообщают о поддержке часовых ответов.
  final bool? pulseHourlyEnabled;
  final bool? pulseHourlyAutomatic;
  final String? pulseHourlyError;
  final String? pulseHourlyStatus;
  final String? pulseHourlyStatusText;
  final DateTime? pulseHourlyNextAt;
  final DateTime? pulseHourlyLastAt;
  final int? pulseHourlyPendingCount;
  final List<WhatsappGroupDecision>? pulseRecentDecisions;
  final bool autoCreateIncidents;
  final bool spamModerationEnabled;
  final String groupRulesText;
  final bool hasCustomRules;
  final int spamCooldownMinutes;
  final int autoCreateTimeoutMinutes;
  final int? savedLocationId;
  final String? savedLocationName;
  final int? boilerHouseId;
  final int messagesCount;
  final int incidentsCreatedCount;
  final int spamWarningsCount;
  final int activeSessionsCount;
  final String? lastMessageAt;
  final String? lastSpamWarningAt;

  const WhatsappGroupChatItem({
    this.updatedAt,
    required this.id,
    required this.groupJid,
    required this.subject,
    this.description,
    this.participantsCount = 0,
    this.announceOnly = false,
    this.monitoringEnabled = false,
    this.pulseHourlyEnabled,
    this.pulseHourlyAutomatic,
    this.pulseHourlyError,
    this.pulseHourlyStatus,
    this.pulseHourlyStatusText,
    this.pulseHourlyNextAt,
    this.pulseHourlyLastAt,
    this.pulseHourlyPendingCount,
    this.pulseRecentDecisions,
    this.autoCreateIncidents = true,
    this.spamModerationEnabled = true,
    this.groupRulesText = '',
    this.hasCustomRules = false,
    this.spamCooldownMinutes = 10,
    this.autoCreateTimeoutMinutes = 15,
    this.savedLocationId,
    this.savedLocationName,
    this.boilerHouseId,
    this.messagesCount = 0,
    this.incidentsCreatedCount = 0,
    this.spamWarningsCount = 0,
    this.activeSessionsCount = 0,
    this.lastMessageAt,
    this.lastSpamWarningAt,
  });

  bool get pulseHourlyWaiting =>
      pulseHourlyAutomatic == true && pulseHourlyEnabled == false;

  // No explicit choice means that monitoring changes leave automatic mode intact.
  // When waiting, both true and false are meaningful manual overrides.
  bool? pulseHourlyChange(bool? choice) {
    if (choice == null || pulseHourlyEnabled == null) return null;
    return pulseHourlyAutomatic == true || pulseHourlyEnabled != choice ? choice : null;
  }

  factory WhatsappGroupChatItem.fromJson(Map<String, dynamic> j) =>
      WhatsappGroupChatItem(
        updatedAt: j['updated_at']?.toString(),
        id: _toInt(j['id']),
        groupJid: (j['group_jid'] ?? '').toString(),
        subject: (j['subject'] ?? '').toString(),
        description: j['description']?.toString(),
        participantsCount: _toInt(j['participants_count']),
        announceOnly: j['announce_only'] == true,
        monitoringEnabled: j['monitoring_enabled'] == true,
        pulseHourlyEnabled: j['pulse_hourly_enabled'] is bool
            ? j['pulse_hourly_enabled'] as bool
            : null,
        pulseHourlyAutomatic: j['pulse_hourly_automatic'] is bool
            ? j['pulse_hourly_automatic'] as bool
            : null,
        pulseHourlyError: pulseAiStatus(j['pulse_hourly_error']?.toString()),
        pulseHourlyStatus: j['pulse_hourly_status']?.toString().trim(),
        pulseHourlyStatusText: pulseAiStatus(j['pulse_hourly_status_text']?.toString()),
        pulseHourlyNextAt: DateTime.tryParse('${j['pulse_hourly_next_at']}'),
        pulseHourlyLastAt: DateTime.tryParse('${j['pulse_hourly_last_at']}'),
        pulseHourlyPendingCount: j['pulse_hourly_pending_count'] == null
            ? null
            : _toInt(j['pulse_hourly_pending_count']),
        pulseRecentDecisions: WhatsappGroupDecision.recent(j['pulse_recent_decisions']),
        autoCreateIncidents: j['auto_create_incidents'] != false,
        spamModerationEnabled: j['spam_moderation_enabled'] != false,
        groupRulesText: (j['group_rules_text'] ?? '').toString(),
        hasCustomRules: j['has_custom_rules'] == true,
        spamCooldownMinutes: _toInt(j['spam_cooldown_minutes'], 10),
        autoCreateTimeoutMinutes: _toInt(j['auto_create_timeout_minutes'], 15),
        savedLocationId:
            j['saved_location_id'] == null ? null : _toInt(j['saved_location_id']),
        savedLocationName: j['saved_location_name']?.toString(),
        boilerHouseId:
            j['boiler_house_id'] == null ? null : _toInt(j['boiler_house_id']),
        messagesCount: _toInt(j['messages_count']),
        incidentsCreatedCount: _toInt(j['incidents_created_count']),
        spamWarningsCount: _toInt(j['spam_warnings_count']),
        activeSessionsCount: _toInt(j['active_sessions_count']),
        lastMessageAt: j['last_message_at']?.toString(),
        lastSpamWarningAt: j['last_spam_warning_at']?.toString(),
      );
}

class WhatsappGroupsPage {
  final List<WhatsappGroupChatItem> items;
  final int total;
  final int monitoredCount;
  final int totalIncidentsCreated;
  final int totalSpamWarnings;
  final String defaultRulesText;
  final int? syncedCount;
  final int? createdCount;

  const WhatsappGroupsPage({
    this.items = const [],
    this.total = 0,
    this.monitoredCount = 0,
    this.totalIncidentsCreated = 0,
    this.totalSpamWarnings = 0,
    this.defaultRulesText = '',
    this.syncedCount,
    this.createdCount,
  });

  factory WhatsappGroupsPage.fromJson(Map<String, dynamic> j) {
    final raw = (j['items'] as List?) ?? const [];
    return WhatsappGroupsPage(
      items: raw
          .whereType<Map>()
          .map(
            (e) => WhatsappGroupChatItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      total: _toInt(j['total'], raw.length),
      monitoredCount: _toInt(j['monitored_count']),
      totalIncidentsCreated: _toInt(j['total_incidents_created']),
      totalSpamWarnings: _toInt(j['total_spam_warnings']),
      defaultRulesText: (j['default_rules_text'] ?? '').toString(),
      syncedCount:
          j['synced_count'] == null ? null : _toInt(j['synced_count']),
      createdCount:
          j['created_count'] == null ? null : _toInt(j['created_count']),
    );
  }
}

class WhatsappGroupMessageItem {
  final int id;
  final int groupChatId;
  final int? complaintSessionId;
  final int? incidentId;
  final String direction;
  final String senderType;
  final String? senderPhone;
  final String? senderPhoneDisplay;
  final String? senderName;
  final String text;
  final String classification;
  final String deliveryStatus;
  final String? errorMessage;
  final String? createdAt;

  const WhatsappGroupMessageItem({
    required this.id,
    required this.groupChatId,
    this.complaintSessionId,
    this.incidentId,
    required this.direction,
    required this.senderType,
    this.senderPhone,
    this.senderPhoneDisplay,
    this.senderName,
    required this.text,
    this.classification = 'normal',
    this.deliveryStatus = 'received',
    this.errorMessage,
    this.createdAt,
  });

  bool get isBot => senderType == 'bot';
  bool get isOutgoing => direction == 'out';

  factory WhatsappGroupMessageItem.fromJson(Map<String, dynamic> j) =>
      WhatsappGroupMessageItem(
        id: _toInt(j['id']),
        groupChatId: _toInt(j['group_chat_id']),
        complaintSessionId: j['complaint_session_id'] == null
            ? null
            : _toInt(j['complaint_session_id']),
        incidentId:
            j['incident_id'] == null ? null : _toInt(j['incident_id']),
        direction: (j['direction'] ?? 'in').toString(),
        senderType: (j['sender_type'] ?? 'resident').toString(),
        senderPhone: j['sender_phone']?.toString(),
        senderPhoneDisplay: j['sender_phone_display']?.toString(),
        senderName: j['sender_name']?.toString(),
        text: (j['text'] ?? '').toString(),
        classification: (j['classification'] ?? 'normal').toString(),
        deliveryStatus: (j['delivery_status'] ?? 'received').toString(),
        errorMessage: j['sender_type'] == 'bot'
            ? pulseAiStatus(j['error_message']?.toString())
            : j['error_message']?.toString(),
        createdAt: j['created_at']?.toString(),
      );
}

class WhatsappGroupSessionItem {
  final int id;
  final int groupChatId;
  final String? senderPhoneDisplay;
  final String? senderName;
  final String status;
  final String category;
  final String categoryLabel;
  final String severity;
  final String severityLabel;
  final String? extractedAddress;
  final String? extractedEntrance;
  final String? extractedFloor;
  final String? extractedApartment;
  final String? extractedSince;
  final String? extractedSummary;
  final int clarificationRounds;
  final int? incidentId;
  final String? firstComplaintAt;

  const WhatsappGroupSessionItem({
    required this.id,
    required this.groupChatId,
    this.senderPhoneDisplay,
    this.senderName,
    required this.status,
    required this.category,
    required this.categoryLabel,
    required this.severity,
    required this.severityLabel,
    this.extractedAddress,
    this.extractedEntrance,
    this.extractedFloor,
    this.extractedApartment,
    this.extractedSince,
    this.extractedSummary,
    this.clarificationRounds = 0,
    this.incidentId,
    this.firstComplaintAt,
  });

  factory WhatsappGroupSessionItem.fromJson(Map<String, dynamic> j) =>
      WhatsappGroupSessionItem(
        id: _toInt(j['id']),
        groupChatId: _toInt(j['group_chat_id']),
        senderPhoneDisplay: j['sender_phone_display']?.toString(),
        senderName: j['sender_name']?.toString(),
        status: (j['status'] ?? 'gathering').toString(),
        category: (j['category'] ?? 'other_jkh').toString(),
        categoryLabel: (j['category_label'] ?? 'Вопрос ЖКХ').toString(),
        severity: (j['severity'] ?? 'medium').toString(),
        severityLabel: (j['severity_label'] ?? 'Средний').toString(),
        extractedAddress: j['extracted_address']?.toString(),
        extractedEntrance: j['extracted_entrance']?.toString(),
        extractedFloor: j['extracted_floor']?.toString(),
        extractedApartment: j['extracted_apartment']?.toString(),
        extractedSince: j['extracted_since']?.toString(),
        extractedSummary: j['extracted_summary']?.toString(),
        clarificationRounds: _toInt(j['clarification_rounds']),
        incidentId:
            j['incident_id'] == null ? null : _toInt(j['incident_id']),
        firstComplaintAt: j['first_complaint_at']?.toString(),
      );
}

class WhatsappGroupActivity {
  final WhatsappGroupChatItem group;
  final List<WhatsappGroupMessageItem> messages;
  final List<WhatsappGroupSessionItem> sessions;

  const WhatsappGroupActivity({
    required this.group,
    this.messages = const [],
    this.sessions = const [],
  });

  factory WhatsappGroupActivity.fromJson(Map<String, dynamic> j) {
    final rawMsgs = (j['messages'] as List?) ?? const [];
    final rawSess = (j['sessions'] as List?) ?? const [];
    return WhatsappGroupActivity(
      group: WhatsappGroupChatItem.fromJson(
        Map<String, dynamic>.from((j['group'] as Map?) ?? const {}),
      ),
      messages: rawMsgs
          .whereType<Map>()
          .map(
            (e) =>
                WhatsappGroupMessageItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      sessions: rawSess
          .whereType<Map>()
          .map(
            (e) =>
                WhatsappGroupSessionItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
    );
  }
}
