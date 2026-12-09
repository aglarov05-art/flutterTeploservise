/// Модели модуля WhatsApp-рассылки абонентам.
library;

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

class WhatsappRecipientItem {
  final int accountId;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final String apartment;
  final int? locationId;
  final String? locationName;
  final int? boilerHouseId;
  final String? boilerHouseName;
  final String? phone;
  final String? phoneDisplay;
  final String? rawAccountPhone;
  final String? phoneSource; // account | resident | null
  final bool hasPhone;
  final int? paymentDocumentId;
  final String? periodDate;
  final String periodLabel;
  final double debtAmount;

  const WhatsappRecipientItem({
    required this.accountId,
    this.accountNumber,
    this.fio,
    this.address,
    this.apartment = '',
    this.locationId,
    this.locationName,
    this.boilerHouseId,
    this.boilerHouseName,
    this.phone,
    this.phoneDisplay,
    this.rawAccountPhone,
    this.phoneSource,
    required this.hasPhone,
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
        apartment: (j['apartment'] ?? '').toString(),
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

  const WhatsappRecipientsPage({
    required this.items,
    required this.total,
    required this.withPhoneCount,
    required this.debtorsCount,
    required this.totalDebt,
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
    );
  }
}

class WhatsappPreviewSample {
  final int accountId;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final String phone;
  final String? phoneDisplay;
  final double debtAmount;
  final String renderedMessage;

  const WhatsappPreviewSample({
    required this.accountId,
    this.accountNumber,
    this.fio,
    this.address,
    required this.phone,
    this.phoneDisplay,
    required this.debtAmount,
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
        renderedMessage: (j['rendered_message'] ?? '').toString(),
      );
}

class WhatsappPreviewResponse {
  final int totalRecipients;
  final int debtorsCount;
  final double totalDebt;
  final List<WhatsappPreviewSample> samples;

  const WhatsappPreviewResponse({
    required this.totalRecipients,
    required this.debtorsCount,
    required this.totalDebt,
    required this.samples,
  });

  factory WhatsappPreviewResponse.fromJson(Map<String, dynamic> j) {
    final raw = (j['samples'] as List?) ?? const [];
    return WhatsappPreviewResponse(
      totalRecipients: _toInt(j['total_recipients']),
      debtorsCount: _toInt(j['debtors_count']),
      totalDebt: _toDouble(j['total_debt']),
      samples: raw
          .whereType<Map>()
          .map(
            (e) => WhatsappPreviewSample.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
    );
  }
}

class WhatsappCampaignItem {
  final int id;
  final String title;
  final String messageTemplate;
  final String status; // queued | running | completed | cancelled | failed
  final Map<String, dynamic> filterSnapshot;
  final int delayMinSec;
  final int delayMaxSec;
  final int totalCount;
  final int sentCount;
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
    required this.status,
    required this.filterSnapshot,
    required this.delayMinSec,
    required this.delayMaxSec,
    required this.totalCount,
    required this.sentCount,
    required this.failedCount,
    required this.skippedCount,
    required this.pendingCount,
    this.lastError,
    this.createdAt,
    this.startedAt,
    this.finishedAt,
  });

  bool get isActive => status == 'queued' || status == 'running';
  double get progress =>
      totalCount <= 0 ? 0.0 : (sentCount + failedCount + skippedCount) / totalCount;

  factory WhatsappCampaignItem.fromJson(Map<String, dynamic> j) =>
      WhatsappCampaignItem(
        id: _toInt(j['id']),
        title: (j['title'] ?? '').toString(),
        messageTemplate: (j['message_template'] ?? '').toString(),
        status: (j['status'] ?? 'queued').toString(),
        filterSnapshot: j['filter_snapshot'] is Map
            ? Map<String, dynamic>.from(j['filter_snapshot'] as Map)
            : const {},
        delayMinSec: _toInt(j['delay_min_sec'], 5),
        delayMaxSec: _toInt(j['delay_max_sec'], 12),
        totalCount: _toInt(j['total_count']),
        sentCount: _toInt(j['sent_count']),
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
  final String renderedMessage;
  final String status; // pending | sent | failed | skipped
  final String? waMessageId;
  final String? errorMessage;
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
    required this.renderedMessage,
    required this.status,
    this.waMessageId,
    this.errorMessage,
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
        renderedMessage: (j['rendered_message'] ?? '').toString(),
        status: (j['status'] ?? 'pending').toString(),
        waMessageId: j['wa_message_id']?.toString(),
        errorMessage: j['error_message']?.toString(),
        sentAt: j['sent_at']?.toString(),
      );
}

class WhatsappCampaignDetail {
  final WhatsappCampaignItem campaign;
  final List<WhatsappCampaignRecipientLog> recipients;
  final int recipientsTotal;

  const WhatsappCampaignDetail({
    required this.campaign,
    required this.recipients,
    required this.recipientsTotal,
  });

  factory WhatsappCampaignDetail.fromJson(Map<String, dynamic> j) {
    final raw = (j['recipients'] as List?) ?? const [];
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
    );
  }
}
