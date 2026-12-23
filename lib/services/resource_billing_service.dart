import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

import '../utils/meter_number.dart';
import 'offline_cache_interceptor.dart';
import 'retry_interceptor.dart';
import 'tenant_service.dart';

typedef BillingRow = Map<String, dynamic>;

const basicBillingServices = {
  'heating': 'Отопление',
  'hot_water': 'Горячая вода',
  'maintenance': 'Техобслуживание',
  'waste': 'ТБО',
  'odn_electricity': 'ОДН Электричество',
  'odn_water': 'ОДН Вода',
};

const billingPolicyLabels = {
  'auto': 'Автоматически',
  'forced_normative': 'По нормативу',
  'forced_meter': 'По ИПУ',
  'exempt': 'Не начислять',
};

String billingModeLabel(Object? mode, {Object? gap}) => switch (mode) {
  'meter' => 'По ИПУ',
  'average' => gap == null ? 'По среднему' : 'По среднему · мес. $gap',
  'normative' => 'По нормативу',
  'odpu' => 'По ОДПУ',
  'flat_tariff' => 'По ставке',
  'copy_previous' => 'Копия прошлого месяца',
  'derived' => 'По объёму воды',
  _ => billingPolicyLabels[mode] ?? 'Расчёт',
};

String billingNumber(Object? raw, {bool money = false}) {
  final n = MeterNumber.tryParse(raw?.toString(), maxInt: 30);
  if (n == null) return '—';
  return money
      ? '${n.format(comma: true, minFrac: 2, maxFrac: 2)} ₽'
      : n.toDisplayString();
}

List<BillingRow> billingRows(Object? list) => list is List
    ? list.whereType<Map>().map(BillingRow.from).toList(growable: false)
    : const [];

Map<String, BillingRow> billingDetails(Object? source) => source is Map
    ? {
        for (final e in source.entries)
          if (e.value is Map)
            e.key.toString(): {'service': e.key, ...BillingRow.from(e.value)},
      }
    : const {};

String billingDate(DateTime date) => date.toIso8601String().substring(0, 10);

BillingRow billingSelection({
  required DateTime month,
  int? locationId,
  Iterable<String>? services,
  bool copyPrevious = false,
  int? accountId,
  String? resource,
}) => {
  'period_date': billingDate(DateTime(month.year, month.month)),
  'location_id': ?locationId,
  if (services != null) 'services': services.toList(growable: false),
  if (copyPrevious) 'copy_previous': true,
  'account_id': ?accountId,
  'resource': ?resource,
  if (accountId != null || resource != null) 'resource_only': true,
};

/// Предпросмотр хранит именно те параметры, с которыми сервер вычислил
/// ревизию. Локально не воспроизводим выбор тарифа или округление долей.
class ChargePreview {
  final BillingRow selection;
  final BillingRow data;
  final String revision;
  final int session;
  final List<BillingRow> groups, lines, errors, warnings;
  final BillingRow readiness;

  ChargePreview(this.selection, this.data, this.session)
    : revision = data['revision'] as String,
      groups = billingRows(data['groups']),
      lines = billingRows(data['lines']),
      errors = billingRows(data['errors']),
      warnings = billingRows(data['warnings']),
      readiness = BillingRow.from(data['readiness'] ?? const {});

  bool get readyOnly => selection['ready_only'] == true;
  int get readyCount => data['ready_count'] is int ? data['ready_count'] : 0;
  bool get canPreviewReady =>
      !readyOnly &&
      selection['account_id'] == null &&
      errors.isNotEmpty &&
      readyCount > 0 &&
      session == TenantService.sessionGeneration;

  bool get canApply =>
      revision.length == 64 &&
      data['house_required'] != true &&
      readyOnly == (data['ready_only'] == true) &&
      errors.isEmpty &&
      session == TenantService.sessionGeneration &&
      data['charges_made'] is int &&
      data['charges_made'] > 0 &&
      MeterNumber.tryParse(data['total_exact']?.toString(), maxInt: 30) != null;

  String? get chargeChange {
    if (data['prior_total_exact'] == null || !canApply) return null;
    final before = billingNumber(data['prior_total_exact'], money: true);
    final after = billingNumber(data['total_exact'], money: true);
    return 'Начисления по выбранным услугам без перерасчёта\nБыло $before → Станет $after';
  }

  String get readinessText =>
      'ИПУ ${readiness['individual_ready'] ?? 0}/${readiness['individual'] ?? 0}'
      '   ·   ОДПУ ${readiness['collective_ready'] ?? 0}/${readiness['collective'] ?? 0}';

  BillingRow toCommand() {
    if (!canApply) throw const FormatException();
    return {...selection, 'preview_revision': revision};
  }
}

class ResourceBillingService {
  ResourceBillingService(this.dio);
  final Dio dio;
  static const _timeout = Duration(seconds: 180);

  /// Reuses the full preview's revision without downloading all account lines.
  Future<ChargePreview> summary(BillingRow selection) async {
    final session = TenantService.sessionGeneration;
    final result = await dio.get(
      '/tariffs/mass-charge/summary',
      queryParameters: selection,
      options: Options(
        receiveTimeout: _timeout,
        listFormat: ListFormat.multi,
        extra: const {
          offlineNoStoreExtraKey: true,
          offlineSkipFallbackExtraKey: true,
          retrySkipExtraKey: true,
        },
      ),
    );
    final raw = result.data;
    if (session != TenantService.sessionGeneration ||
        result.extra[offlineCacheExtraKey] == true ||
        raw is! Map ||
        raw['requires_review'] is! bool ||
        raw['revision'] is! String ||
        MeterNumber.tryParse(
              raw['prior_total_exact']?.toString(),
              maxInt: 30,
            ) ==
            null) {
      throw const FormatException();
    }
    return ChargePreview(Map.unmodifiable(selection), {
      ...BillingRow.from(raw),
      'house_required': raw['requires_review'],
    }, session);
  }

  Future<ChargePreview> preview(BillingRow selection) async {
    final session = TenantService.sessionGeneration;
    final result = await dio.post(
      '/tariffs/mass-charge/preview',
      data: selection,
      options: Options(sendTimeout: _timeout, receiveTimeout: _timeout),
    );
    if (session != TenantService.sessionGeneration ||
        result.data is! Map ||
        result.data['revision'] is! String ||
        (result.data['ready_only'] == true) !=
            (selection['ready_only'] == true) ||
        (selection['ready_only'] == true &&
            (result.data['skipped_count'] is! int ||
                result.data['skipped'] is! List ||
                (result.data['skipped'] as List).any(
                  (item) => item is! Map,
                ))) ||
        result.data['errors'] is! List ||
        (result.data['errors'] as List).any((item) => item is! Map)) {
      throw const FormatException();
    }
    return ChargePreview(
      Map.unmodifiable(selection),
      BillingRow.from(result.data),
      session,
    );
  }

  Future<BillingRow> apply(BillingRow command) async {
    final result = await dio.post(
      '/tariffs/mass-charge',
      data: command,
      options: Options(
        headers: {'Idempotency-Key': const Uuid().v4()},
        sendTimeout: _timeout,
        receiveTimeout: _timeout,
      ),
    );
    return BillingRow.from(result.data);
  }

  Future<Map<String, String>> extraServices() async {
    final result = await dio.get(
      '/extra-services/',
      queryParameters: {'active_only': true},
    );
    return {
      for (final row in billingRows(result.data['items']))
        if (row['code'] != null)
          row['code'].toString(): (row['name'] ?? row['code']).toString(),
    };
  }

  Future<BillingRow> breakdown({int? accountId, int? documentId}) async {
    final result = await dio.get(
      '/tariffs/breakdown',
      queryParameters: {'account_id': ?accountId, 'document_id': ?documentId},
    );
    return BillingRow.from(result.data);
  }

  Future<List<BillingRow>> rules({int? accountId}) async {
    final result = await dio.get(
      '/tariffs/resource-rules',
      queryParameters: {'account_id': ?accountId},
    );
    if (result.data is! List) throw const FormatException();
    return billingRows(result.data);
  }

  Future<void> addRule(BillingRow command, List<BillingRow> history) async {
    // Новая версия должна опираться на снимок той же области действия.
    final scope = [
      'service',
      'kind',
      'account_id',
      if (command['account_id'] == null) 'location_id',
      if (command['kind'] == 'normative') 'category',
    ];
    BillingRow? previous;
    for (final item in history) {
      if (!scope.every((key) => command[key] == item[key])) continue;
      if (previous == null || item['id'] > previous['id']) previous = item;
    }
    await dio.post(
      '/tariffs/resource-rules',
      data: command,
      options: Options(
        headers: {
          'Idempotency-Key': const Uuid().v4(),
          'If-Unmodified-Since':
              ?previous?['updated_at'] ?? previous?['created_at'],
        },
      ),
    );
  }
}
