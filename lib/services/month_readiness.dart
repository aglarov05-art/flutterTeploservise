import 'package:dio/dio.dart';

import 'offline_cache_interceptor.dart';
import 'resource_billing_service.dart';
import 'retry_interceptor.dart';
import 'tenant_service.dart';

/// Данные только на момент проверки. Сохранённая копия не подходит для закрытия.
class MonthReadiness {
  final BillingRow totals, carry;
  final int errors, warnings, documents, accounts;
  final bool metersChecked;
  final Map<String, String> houses, services;
  final List<BillingRow> issues, balances, volumes, plants;

  MonthReadiness._(BillingRow data)
    : totals = BillingRow.from(data['totals']),
      carry = BillingRow.from(data['carry']),
      errors = data['counts']['error'] as int,
      warnings = data['counts']['warning'] as int,
      documents = data['documents'] as int,
      accounts = data['active_accounts'] as int,
      metersChecked = data['meters_checked'] as bool,
      houses = Map<String, String>.from(data['houses']),
      services = {
        ...basicBillingServices,
        ...Map<String, String>.from(data['services']),
      },
      issues = billingRows(data['issues']),
      balances = billingRows(data['balances']),
      volumes = billingRows(data['volumes']),
      plants = billingRows(data['plants']);

  String get counts => 'Ошибок $errors · Предупреждений $warnings';

  String get projection =>
      'Входящее сальдо следующего месяца по выбранным ЛС'
      '\n${billingNumber(carry['before'], money: true)} → ${billingNumber(carry['after'], money: true)}'
      '\nНовых ПД ${carry['create']} · Изменятся ${carry['update']} · Импорт без изменений ${carry['imported']}';

  static Future<MonthReadiness> load(
    Dio dio,
    DateTime month,
    int? locationId, {
    bool summary = false,
    bool heat = false,
  }) async {
    final session = TenantService.sessionGeneration;
    final period = billingDate(DateTime(month.year, month.month));
    final response = await dio.get(
      '/payment-documents/month-readiness',
      queryParameters: {
        'period_date': period,
        'location_id': ?locationId,
        if (summary) 'summary_only': true,
        if (heat && !summary && locationId == null) 'include_heat': true,
      },
      options: Options(
        receiveTimeout: const Duration(seconds: 120),
        extra: const {
          offlineNoStoreExtraKey: true,
          offlineSkipFallbackExtraKey: true,
          retrySkipExtraKey: true,
        },
      ),
    );
    final raw = response.data;
    if (session != TenantService.sessionGeneration ||
        response.extra[offlineCacheExtraKey] == true ||
        raw is! Map ||
        raw['period_date'] != period ||
        raw['location_id'] != locationId) {
      throw const FormatException();
    }
    final result = MonthReadiness._(BillingRow.from(raw));
    if (!summary && result.issues.length != result.errors + result.warnings) {
      throw const FormatException();
    }
    return result;
  }
}
