import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/whatsapp_broadcast_models.dart';
import 'base_api_service.dart';
import 'snapshot_pagination.dart';
import 'offline_cache_interceptor.dart';
import 'retry_interceptor.dart' show retrySkipExtraKey;

/// Сервис API WhatsApp-рассылок и быстрого обновления телефона Л/С.
class WhatsappBroadcastService {
  static const _uuid = Uuid();
  final Dio _dio;
  WhatsappBroadcastService(this._dio);

  Options _retryableOptions({
    String? ifUnmodifiedSince,
    Duration connectTimeout = const Duration(seconds: 20),
    Duration receiveTimeout = const Duration(seconds: 35),
  }) {
    return Options(
      headers: {
        'Idempotency-Key': _uuid.v4(),
        'If-Unmodified-Since': ?ifUnmodifiedSince,
      },
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
    );
  }

  Future<WhatsappSessionStatus> getSessionStatus() async {
    final resp = await _dio.get(
      '/whatsapp/session/status',
      options: Options(connectTimeout: const Duration(seconds: 20)),
    );
    return WhatsappSessionStatus.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappSessionStatus> connectSession({bool force = false}) async {
    final resp = await _dio.post(
      '/whatsapp/session/connect',
      data: {'force': force},
      options: _retryableOptions(),
    );
    return WhatsappSessionStatus.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappSessionStatus> disconnectSession({bool logout = false}) async {
    final resp = await _dio.post(
      '/whatsapp/session/disconnect',
      data: {'logout': logout},
      options: _retryableOptions(),
    );
    return WhatsappSessionStatus.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappProxyConfig> getProxyConfig() async {
    final resp = await _dio.get(
      '/whatsapp/proxy',
      options: Options(connectTimeout: const Duration(seconds: 20)),
    );
    return WhatsappProxyConfig.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<Map<String, dynamic>> testProxy({
    String? proxy,
    String scheme = 'auto',
  }) async {
    final resp = await _dio.post(
      '/whatsapp/proxy/test',
      data: {
        if (proxy != null && proxy.trim().isNotEmpty) 'proxy': proxy.trim(),
        'scheme': scheme,
      },
      options: _retryableOptions(receiveTimeout: const Duration(seconds: 45)),
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> updateProxyConfig({
    required String proxy,
    String scheme = 'auto',
    bool testBeforeSave = true,
    bool restartSession = true,
    String? ifUnmodifiedSince,
  }) async {
    final version = ifUnmodifiedSince?.trim();
    final resp = await _dio.put(
      '/whatsapp/proxy',
      data: {
        'proxy': proxy.trim(),
        'scheme': scheme,
        'test_before_save': testBeforeSave,
        'restart_session': restartSession,
      },
      // Применение перезапускает сеанс. Даже при 409 с Retry-After
      // повтор возможен только после явного подтверждения пользователем.
      options: _retryableOptions(
        ifUnmodifiedSince: version == '' ? null : version,
        receiveTimeout: const Duration(seconds: 45),
      ).copyWith(extra: const {retrySkipExtraKey: true}),
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<WhatsappRecipientsPage> fetchRecipients({
    bool onlyWithPhone = true,
    bool onlyDebtors = false,
    bool onlyNotSentThisMonth = false,
    bool onlyMissingDossier = false,
    String? statsMonth,
    double? debtMin,
    double? debtMax,
    int? boilerHouseId,
    int? locationId,
    String? periodDate,
    String? search,
    bool? allowGisOwnerMatchWithoutConsent,
    String sortBy = 'debt_desc',
    int skip = 0,
    int limit = 100,
    bool requireFresh = false,
  }) async {
    final resp = await _dio.get(
      '/whatsapp/recipients',
      options: requireFresh ? Options(extra: const {offlineBypassExtraKey: true}) : null,
      queryParameters: {
        'only_with_phone': onlyWithPhone,
        'only_debtors': onlyDebtors,
        'only_not_sent_this_month': onlyNotSentThisMonth,
        if (onlyMissingDossier) 'only_missing_dossier': true,
        if (statsMonth != null && statsMonth.isNotEmpty)
          'stats_month': statsMonth,
        'debt_min': ?debtMin,
        'debt_max': ?debtMax,
        'boiler_house_id': ?boilerHouseId,
        'location_id': ?locationId,
        if (periodDate != null && periodDate.isNotEmpty)
          'period_date': periodDate,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        'allow_gis_owner_match_without_consent':
            ?allowGisOwnerMatchWithoutConsent,
        'sort_by': sortBy,
        'skip': skip,
        'limit': limit,
      },
    );
    return WhatsappRecipientsPage.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappMonthlyReport> fetchMonthlyReport({
    String? month,
    String deliveryStatus = 'all',
    int? boilerHouseId,
    int? locationId,
    String? search,
    bool includeDryRun = false,
    int skip = 0,
    int limit = 250,
  }) async {
    final resp = await _dio.get(
      '/whatsapp/monthly-report',
      queryParameters: {
        if (month != null && month.isNotEmpty) 'month': month,
        'delivery_status': deliveryStatus,
        'boiler_house_id': ?boilerHouseId,
        'location_id': ?locationId,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        'include_dry_run': includeDryRun,
        'skip': skip,
        'limit': limit,
      },
    );
    return WhatsappMonthlyReport.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappPreviewResponse> previewCampaign({
    required String messageTemplate,
    String? greetingTemplate,
    String? sendMode,
    String campaignPurpose = 'debt',
    List<String>? collectFields,
    bool includeExtraPhones = true,
    List<int>? accountIds,
    bool onlyDebtors = false,
    bool onlyNotSentThisMonth = false,
    bool onlyMissingDossier = false,
    double? debtMin,
    double? debtMax,
    int? boilerHouseId,
    int? locationId,
    String? periodDate,
    String? search,
    int delayMinSec = 1500,
    int delayMaxSec = 3900,
    int batchSizeMin = 5,
    int batchSizeMax = 8,
    int batchPauseMinSec = 2400,
    int batchPauseMaxSec = 5400,
    int workStartHour = 9,
    int workEndHour = 19,
    String timezone = 'Europe/Moscow',
    bool skipWeekends = false,
    int dailyLimit = 20,
    bool forceGreeting = false,
    int? expectedGisPolicyVersion,
    bool? allowGisOwnerMatchWithoutConsent,
    int sampleLimit = 5,
  }) async {
    final resp = await _dio.post(
      '/whatsapp/campaigns/preview',
      data: {
        'message_template': messageTemplate,
        if (greetingTemplate != null && greetingTemplate.trim().isNotEmpty)
          'greeting_template': greetingTemplate.trim(),
        if (sendMode != null && sendMode.isNotEmpty) 'send_mode': sendMode,
        'campaign_purpose': campaignPurpose,
        if (collectFields != null && collectFields.isNotEmpty)
          'collect_fields': collectFields,
        'include_extra_phones': includeExtraPhones,
        'sample_limit': sampleLimit,
        if (accountIds != null && accountIds.isNotEmpty)
          'account_ids': accountIds,
        'only_debtors': onlyDebtors,
        'only_not_sent_this_month': onlyNotSentThisMonth,
        'only_missing_dossier': onlyMissingDossier,
        'debt_min': ?debtMin,
        'debt_max': ?debtMax,
        'boiler_house_id': ?boilerHouseId,
        'location_id': ?locationId,
        if (periodDate != null && periodDate.isNotEmpty)
          'period_date': periodDate,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        'delay_min_sec': delayMinSec,
        'delay_max_sec': delayMaxSec,
        'batch_size_min': batchSizeMin,
        'batch_size_max': batchSizeMax,
        'batch_pause_min_sec': batchPauseMinSec,
        'batch_pause_max_sec': batchPauseMaxSec,
        'work_start_hour': workStartHour,
        'work_end_hour': workEndHour,
        'timezone': timezone,
        'skip_weekends': skipWeekends,
        'daily_limit': dailyLimit,
        'force_greeting': forceGreeting && (sendMode ?? 'two_step') == 'two_step',
        'expected_gis_policy_version': ?expectedGisPolicyVersion,
        'allow_gis_owner_match_without_consent':
            ?allowGisOwnerMatchWithoutConsent,
      },
      options: _retryableOptions(),
    );
    return WhatsappPreviewResponse.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappCampaignItem> createCampaign({
    required String title,
    required String messageTemplate,
    String? greetingTemplate,
    String? sendMode,
    String campaignPurpose = 'debt',
    List<String>? collectFields,
    bool includeExtraPhones = true,
    List<int>? accountIds,
    bool onlyDebtors = false,
    bool onlyNotSentThisMonth = false,
    bool onlyMissingDossier = false,
    double? debtMin,
    double? debtMax,
    int? boilerHouseId,
    int? locationId,
    String? periodDate,
    String? search,
    int delayMinSec = 1500,
    int delayMaxSec = 3900,
    int batchSizeMin = 5,
    int batchSizeMax = 8,
    int batchPauseMinSec = 2400,
    int batchPauseMaxSec = 5400,
    int workStartHour = 9,
    int workEndHour = 19,
    String timezone = 'Europe/Moscow',
    bool skipWeekends = false,
    int dailyLimit = 20,
    int circuitBreakerLimit = 3,
    bool sendStopConfirmation = false,
    bool dryRun = false,
    int replyTtlDays = 7,
    bool forceGreeting = false,
    int? expectedGisPolicyVersion,
    bool? allowGisOwnerMatchWithoutConsent,
    String? previewToken,
    bool startImmediately = true,
  }) async {
    final resp = await _dio.post(
      '/whatsapp/campaigns',
      data: {
        'title': title,
        'message_template': messageTemplate,
        if (greetingTemplate != null && greetingTemplate.trim().isNotEmpty)
          'greeting_template': greetingTemplate.trim(),
        if (sendMode != null && sendMode.isNotEmpty) 'send_mode': sendMode,
        'campaign_purpose': campaignPurpose,
        if (collectFields != null && collectFields.isNotEmpty)
          'collect_fields': collectFields,
        'include_extra_phones': includeExtraPhones,
        if (accountIds != null && accountIds.isNotEmpty)
          'account_ids': accountIds,
        'only_debtors': onlyDebtors,
        'only_not_sent_this_month': onlyNotSentThisMonth,
        'only_missing_dossier': onlyMissingDossier,
        'debt_min': ?debtMin,
        'debt_max': ?debtMax,
        'boiler_house_id': ?boilerHouseId,
        'location_id': ?locationId,
        if (periodDate != null && periodDate.isNotEmpty)
          'period_date': periodDate,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        'delay_min_sec': delayMinSec,
        'delay_max_sec': delayMaxSec,
        'batch_size_min': batchSizeMin,
        'batch_size_max': batchSizeMax,
        'batch_pause_min_sec': batchPauseMinSec,
        'batch_pause_max_sec': batchPauseMaxSec,
        'work_start_hour': workStartHour,
        'work_end_hour': workEndHour,
        'timezone': timezone,
        'skip_weekends': skipWeekends,
        'daily_limit': dailyLimit,
        'circuit_breaker_limit': circuitBreakerLimit,
        'send_stop_confirmation': sendStopConfirmation,
        'dry_run': dryRun,
        'reply_ttl_days': replyTtlDays,
        'force_greeting': forceGreeting && (sendMode ?? 'two_step') == 'two_step',
        'expected_gis_policy_version': ?expectedGisPolicyVersion,
        'allow_gis_owner_match_without_consent':
            ?allowGisOwnerMatchWithoutConsent,
        'preview_token': ?previewToken,
        'start_immediately': startImmediately,
      },
      options: _retryableOptions(),
    );
    return WhatsappCampaignItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<List<WhatsappCampaignItem>> listCampaigns({
    int skip = 0,
    int limit = 30,
  }) async {
    final resp = await _dio.get(
      '/whatsapp/campaigns',
      queryParameters: {'skip': skip, 'limit': limit},
    );
    final raw = (resp.data as Map)['items'] as List? ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => WhatsappCampaignItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<WhatsappCampaignDetail> getCampaignDetail(
    int campaignId, {
    String? statusFilter,
    int skip = 0,
    int limit = 100,
  }) async {
    final resp = await _dio.get(
      '/whatsapp/campaigns/$campaignId',
      queryParameters: {
        if (statusFilter != null && statusFilter.isNotEmpty)
          'status_filter': statusFilter,
        'skip': skip,
        'limit': limit,
      },
    );
    return WhatsappCampaignDetail.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappCampaignItem> pauseCampaign(
    int campaignId, {
    String? reason,
  }) async {
    final resp = await _dio.post(
      '/whatsapp/campaigns/$campaignId/pause',
      data: {if (reason != null && reason.isNotEmpty) 'reason': reason},
      options: _retryableOptions(),
    );
    return WhatsappCampaignItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappCampaignItem> resumeCampaign(int campaignId) async {
    final resp = await _dio.post(
      '/whatsapp/campaigns/$campaignId/resume',
      options: _retryableOptions(),
    );
    return WhatsappCampaignItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappCampaignItem> cancelCampaign(int campaignId) async {
    final resp = await _dio.post(
      '/whatsapp/campaigns/$campaignId/cancel',
      options: _retryableOptions(),
    );
    return WhatsappCampaignItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappCampaignItem> retryFailed(int campaignId) async {
    final resp = await _dio.post(
      '/whatsapp/campaigns/$campaignId/retry-failed',
      options: _retryableOptions(),
    );
    return WhatsappCampaignItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  /// Быстро сохраняет или очищает номер телефона лицевого счёта.
  Future<Map<String, dynamic>> updateAccountPhone(
    int accountId,
    String? phone, {
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.patch(
      '/accounts/$accountId/phone',
      data: {'phone': (phone ?? '').trim()},
      options: _retryableOptions(ifUnmodifiedSince: ifUnmodifiedSince),
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  /// Загружает список всех дополнительных номеров Л/С (родственники / доп. контакты).
  Future<List<AccountPhoneItem>> listAccountPhones(int accountId) async =>
      (await accountPhonesSnapshot(accountId)).items;

  Future<({List<AccountPhoneItem> items, String? updatedAt, String? primary})>
      accountPhonesSnapshot(int accountId) async {
    final resp = await _dio.get('/accounts/$accountId/phones');
    final data = resp.data as Map;
    final raw = data['items'] as List? ?? const [];
    return (
      items: raw.whereType<Map>()
          .map((e) => AccountPhoneItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      updatedAt: data['updated_at']?.toString(),
      primary: data['primary_phone']?.toString(),
    );
  }

  /// Добавляет дополнительный телефон лицевого счёта (мать, отец, брат, родственник и т.д.).
  Future<AccountPhoneItem> addAccountExtraPhone(
    int accountId, {
    required String phone,
    String relationType = 'relative',
    String? label,
    String? note,
    bool isPrimary = false,
  }) async {
    final resp = await _dio.post(
      '/accounts/$accountId/phones',
      data: {
        'phone': phone.trim(),
        'relation_type': relationType,
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        'is_primary': isPrimary,
      },
      options: _retryableOptions(),
    );
    return AccountPhoneItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  /// Обновляет дополнительный телефон лицевого счёта.
  Future<AccountPhoneItem> updateAccountExtraPhone(
    int accountId,
    int phoneId, {
    String? phone,
    String? relationType,
    String? label,
    String? note,
    bool? isPrimary,
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.patch(
      '/accounts/$accountId/phones/$phoneId',
      data: {
        if (phone != null) 'phone': phone.trim(),
        'relation_type': ?relationType,
        'label': ?label,
        'note': ?note,
        'is_primary': ?isPrimary,
      },
      options: _retryableOptions(ifUnmodifiedSince: ifUnmodifiedSince),
    );
    return AccountPhoneItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  /// Удаляет дополнительный телефон лицевого счёта.
  Future<Map<String, dynamic>> deleteAccountExtraPhone(
    int accountId,
    int phoneId,
  ) async {
    final resp = await _dio.delete(
      '/accounts/$accountId/phones/$phoneId',
      options: _retryableOptions(),
    );
    if (resp.data is Map) {
      return (resp.data as Map).cast<String, dynamic>();
    }
    return const <String, dynamic>{};
  }

  /// Подтягивает телефоны всех зарегистрированных жильцов и досье в пустые Л/С.
  Future<Map<String, dynamic>> syncResidentPhones() async {
    final resp = await _dio.post(
      '/whatsapp/sync-resident-phones',
      options: _retryableOptions(),
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<List<Map<String, dynamic>>> fetchBoilerHouses() =>
      readDirectoryRows(_dio, '/boiler-houses/');

  Future<List<Map<String, dynamic>>> fetchLocations() =>
      readDirectoryRows(_dio, '/locations/');

  // ── Встроенный WhatsApp-бот и вкладка «Диалоги» ──

  Future<WhatsappBotSummary> getBotSettings({
    bool residentsOnly = false,
  }) async {
    final resp = await _dio.get(
      '/whatsapp/bot/settings',
      queryParameters: {
        if (residentsOnly) 'residents_only': true,
      },
    );
    return WhatsappBotSummary.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappBotSummary> updateBotSettings({
    bool? botEnabled,
    bool? pulseDmEnabled,
    int? expectedGisPolicyVersion,
    bool? allowGisOwnerMatchWithoutConsent,
    bool residentsOnly = false,
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.patch(
      '/whatsapp/bot/settings',
      queryParameters: {
        if (residentsOnly) 'residents_only': true,
      },
      data: {
        'bot_enabled': ?botEnabled,
        'pulse_dm_enabled': ?pulseDmEnabled,
        'expected_gis_policy_version': ?expectedGisPolicyVersion,
        'allow_gis_owner_match_without_consent':
            ?allowGisOwnerMatchWithoutConsent,
      },
      options: _retryableOptions(ifUnmodifiedSince: ifUnmodifiedSince),
    );
    return WhatsappBotSummary.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappDialogsPage> listDialogs({
    String filter = 'active',
    bool residentsOnly = false,
    String? search,
    int limit = 100,
  }) async {
    final resp = await _dio.get(
      '/whatsapp/dialogs',
      queryParameters: {
        'filter': filter,
        'residents_only': residentsOnly,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        'limit': limit,
      },
    );
    return WhatsappDialogsPage.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappDialogItem> getDialogDetail(int conversationId) async {
    final resp = await _dio.get('/whatsapp/dialogs/$conversationId');
    return WhatsappDialogItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappDialogItem> replyDialog(
    int conversationId,
    String text,
  ) async {
    final resp = await _dio.post(
      '/whatsapp/dialogs/$conversationId/reply',
      data: {'text': text.trim()},
      options: _retryableOptions(),
    );
    return WhatsappDialogItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappDialogItem> updateDialogState(
    int conversationId, {
    bool? botPaused,
    bool? needsOperator,
    String? state,
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.patch(
      '/whatsapp/dialogs/$conversationId',
      data: {
        'bot_paused': ?botPaused,
        'needs_operator': ?needsOperator,
        'state': ?state,
      },
      options: _retryableOptions(ifUnmodifiedSince: ifUnmodifiedSince),
    );
    return WhatsappDialogItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<Map<String, dynamic>> applyOwnerPhone(
    int conversationId, {
    String? phone,
  }) async {
    final resp = await _dio.post(
      '/whatsapp/dialogs/$conversationId/apply-owner-phone',
      data: {
        if (phone != null && phone.trim().isNotEmpty) 'phone': phone.trim(),
      },
      options: _retryableOptions(),
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> revertOwnerPhone(int conversationId) async {
    final resp = await _dio.post(
      '/whatsapp/dialogs/$conversationId/revert-owner-phone',
      options: _retryableOptions(),
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  // ── Групповые чаты WhatsApp (мониторинг 24/7, авто-инциденты ЖКХ и антиспам) ──

  Future<WhatsappGroupsPage> listGroups() async {
    final resp = await _dio.get('/whatsapp/groups');
    return WhatsappGroupsPage.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappGroupsPage> syncGroups() async {
    final resp = await _dio.post(
      '/whatsapp/groups/sync',
      options: _retryableOptions(),
    );
    return WhatsappGroupsPage.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappGroupChatItem> updateGroupSettings(
    int groupId, {
    bool? monitoringEnabled,
    bool? pulseHourlyEnabled,
    bool? autoCreateIncidents,
    bool? spamModerationEnabled,
    String? groupRulesText,
    bool updateGroupRulesText = false,
    int? spamCooldownMinutes,
    int? autoCreateTimeoutMinutes,
    int? savedLocationId,
    bool updateSavedLocationId = false,
    String? ifUnmodifiedSince,
  }) async {
    final data = <String, dynamic>{
      'monitoring_enabled': ?monitoringEnabled,
      'pulse_hourly_enabled': ?pulseHourlyEnabled,
      'auto_create_incidents': ?autoCreateIncidents,
      'spam_moderation_enabled': ?spamModerationEnabled,
      if (updateGroupRulesText) 'group_rules_text': groupRulesText,
      'spam_cooldown_minutes': ?spamCooldownMinutes,
      'auto_create_timeout_minutes': ?autoCreateTimeoutMinutes,
      if (updateSavedLocationId) 'saved_location_id': savedLocationId,
    };
    final resp = await _dio.patch(
      '/whatsapp/groups/$groupId',
      data: data,
      options: _retryableOptions(ifUnmodifiedSince: ifUnmodifiedSince),
    );
    return WhatsappGroupChatItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappGroupActivity> getGroupActivity(
    int groupId, {
    int limit = 100,
  }) async {
    final resp = await _dio.get(
      '/whatsapp/groups/$groupId/messages',
      queryParameters: {'limit': limit},
    );
    return WhatsappGroupActivity.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WhatsappGroupMessageItem> sendGroupMessage(
    int groupId,
    String text,
  ) async {
    final resp = await _dio.post(
      '/whatsapp/groups/$groupId/send',
      data: {'text': text.trim()},
      options: _retryableOptions(),
    );
    return WhatsappGroupMessageItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }
}

final whatsappBroadcastServiceProvider =
    Provider<WhatsappBroadcastService>((ref) {
  return WhatsappBroadcastService(ref.watch(dioProvider));
});
