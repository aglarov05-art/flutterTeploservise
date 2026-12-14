import 'dart:math' show min;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

typedef ReportRow = Map<String, dynamic>;

/// Один запрос для экрана, тот же набор фильтров для всех страниц PDF.
class ReportPages {
  ReportPages(this.dio, this.type, Map<String, dynamic> filters)
    : filters = Map.unmodifiable(filters);

  final Dio dio;
  final String type;
  final Map<String, dynamic> filters;

  static const paymentPdfLimit = 50000;
  bool get _payments => type == 'payments-register';

  Future<ReportRow> fetch({int offset = 0, int limit = 200}) async {
    final response = await dio.get(
      '/payment-documents/reports/$type',
      queryParameters: {
        ...filters,
        if (type == 'turnover') 'include_accounts': true,
        if (_payments) 'skip': offset else 'offset': offset,
        'limit': limit,
      },
    );
    final data = Map<String, dynamic>.from(response.data as Map);
    final key = switch (type) {
      'payments-register' => 'rows',
      'turnover' => 'accounts',
      _ => 'items',
    };
    final docs = (data.remove(key) as List? ?? const []).cast<ReportRow>();
    final matched =
        (data[_payments ? 'count' : 'total_matched'] as num?)?.toInt() ??
        docs.length;
    if ((docs.isEmpty && offset < matched) || offset + docs.length > matched) {
      throw StateError('Сервер вернул неполную страницу. Обновите отчёт.');
    }
    return {
      if (type == 'turnover') 'turnover': data else ...data,
      'type': type,
      'total_matched': matched,
      'docs': docs,
    };
  }

  static void checkPage(ReportRow first, ReportRow next) {
    final firstTotals = first['totals'] ?? first['turnover']?['total'];
    final nextTotals = next['totals'] ?? next['turnover']?['total'];
    if (first['total_matched'] != next['total_matched'] ||
        first['total'] != next['total'] ||
        !mapEquals(firstTotals as Map?, nextTotals as Map?)) {
      throw StateError('Данные изменились во время загрузки. Обновите отчёт.');
    }
  }

  /// Отдельный снимок для печати, не меняющий прокрутку и страницы экрана.
  Future<ReportRow> forPdf() async {
    const batch = 1000;
    final first = await fetch(limit: batch);
    final matched = first['total_matched'] as int;
    final target = _payments ? min(matched, paymentPdfLimit) : matched;
    final rows = List<ReportRow>.of(first['docs'] as List<ReportRow>);
    while (rows.length < target) {
      final page = await fetch(
        offset: rows.length,
        limit: min(batch, target - rows.length),
      );
      checkPage(first, page);
      rows.addAll(page['docs'] as List<ReportRow>);
    }
    if (_payments) {
      final printedCents = rows.fold<int>(
        0,
        (sum, row) => sum + ((row['amount'] as num) * 100).round(),
      );
      if (rows.length == matched &&
          printedCents != ((first['total'] as num) * 100).round()) {
        throw StateError('Сумма чеков не совпала с реестром. Обновите отчёт.');
      }
      first['printed_total'] = printedCents / 100;
    }
    return {...first, 'docs': rows};
  }
}

/// Берём даты из отправляемого запроса, в том числе для расчётного диапазона.
String reportDateSuffix(Map<String, dynamic> params) {
  final from =
      params['period_from'] ?? params['date_from'] ?? params['period_date'];
  final to = params['period_to'] ?? params['date_to'] ?? params['period_date'];
  return from == to ? '${to ?? 'all'}' : '${from}_to_$to';
}
