import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/widgets/debt_backfill_dialog.dart';

class _StubBackfillAdapter implements HttpClientAdapter {
  final List<Map<String, dynamic>> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final data = Map<String, dynamic>.from((options.data as Map?) ?? {});
    requests.add(data);
    final dryRun = data['dry_run'] == true;
    final maxMonths = (data['max_months'] as num?)?.toInt() ?? 120;
    final payload = '''
    {
      "status": "ok",
      "dry_run": $dryRun,
      "anchor_period": "2026-10-01",
      "anchor_label": "Октябрь 2026",
      "backfill_tag": "debt_backfill_2026-10-01",
      "rate_source": "${data['rate_source'] ?? 'tariff_then_anchor'}",
      "max_months": $maxMonths,
      "heating_season_only": ${data['heating_season_only'] == true},
      "accounts_total": 218,
      "accounts_with_debt": 194,
      "accounts_processed": 194,
      "accounts_replaced_existing_backfill": 0,
      "accounts_skipped_has_history": 0,
      "accounts_skipped_no_rate": 0,
      "accounts_skipped_protected": 0,
      "months_created": ${maxMonths <= 12 ? 1200 : 2856},
      "months_deleted_before_replace": 0,
      "distinct_periods_count": ${maxMonths <= 12 ? 12 : 80},
      "earliest_period": "${maxMonths <= 12 ? '2025-10-01' : '2020-02-01'}",
      "earliest_label": "${maxMonths <= 12 ? 'Октябрь 2025' : 'Февраль 2020'}",
      "latest_period": "2026-09-01",
      "latest_label": "Сентябрь 2026",
      "total_debt_distributed": 1850420.55,
      "total_debt_uncovered": ${maxMonths <= 12 ? 420000.0 : 0.0},
      "tariff_exact_matches": 194,
      "tariff_mismatches": 0,
      "used_historical_tariff_accounts": 0,
      "used_anchor_fallback_accounts": 194,
      "by_service": {},
      "sample_accounts": [
        {
          "account_id": 10,
          "account_number": "00102700020",
          "fio": "Зилфикарова Заира А",
          "area": 85.6,
          "debt_start": 8515.81,
          "monthly_charge": 1027.20,
          "months_count": 9,
          "period_from": "2026-01-01",
          "period_from_label": "Январь 2026",
          "period_to": "2026-09-01",
          "period_to_label": "Сентябрь 2026",
          "oldest_month_amount": 298.21,
          "uncovered_remainder": 0.0,
          "tariff_check": "matched",
          "rate_sources": ["anchor_charge"]
        }
      ],
      "skipped_samples": []
    }
    ''';
    return ResponseBody.fromString(
      payload,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  testWidgets(
    'DebtBackfillDialog loads dry-run preview, recalculates on depth change, and applies',
    (tester) async {
      final adapter = _StubBackfillAdapter();
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      Map<String, dynamic>? dialogResult;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [dioProvider.overrideWithValue(dio)],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      dialogResult = await showDebtBackfillDialog(
                        ctx,
                        anchorPeriod: DateTime(2026, 10, 1),
                        locationName: 'Все дома',
                      );
                    },
                    child: const Text('Открыть'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();

      // 1) Initial dry-run request was sent automatically
      expect(adapter.requests.length, 1);
      expect(adapter.requests.first['dry_run'], isTrue);
      expect(adapter.requests.first['anchor_period'], '2026-10-01');
      expect(adapter.requests.first['max_months'], 120);

      // Summary KPIs, explanation cards, legend & sample row visible
      expect(find.text('Рекомендуется'), findsOneWidget);
      expect(find.text('Расшифровка таблицы:'), findsOneWidget);
      expect(find.textContaining('2856 ПД'), findsWidgets);
      expect(find.textContaining('00102700020'), findsOneWidget);
      expect(find.textContaining('8 полн. ×'), findsOneWidget);
      expect(find.textContaining('остаток за Январь 2026'), findsOneWidget);
      expect(find.text('✓ Совпало с тарифом'), findsNWidgets(2));
      expect(find.textContaining('Сверка тарифа OK: 194'), findsOneWidget);

      // 2) Switching depth to 12 months triggers fresh dry-run preview
      final depth12 = find.byKey(const ValueKey('backfill_depth_12'));
      await tester.ensureVisible(depth12);
      await tester.pumpAndSettle();
      await tester.tap(depth12);
      await tester.pumpAndSettle();
      expect(adapter.requests.length, 2);
      expect(adapter.requests.last['max_months'], 12);
      expect(adapter.requests.last['dry_run'], isTrue);
      expect(find.textContaining('1200 ПД'), findsWidgets);

      // 3) Clicking apply calls dry_run=false and returns result
      await tester.tap(find.byKey(const Key('backfill_apply_btn')));
      await tester.pumpAndSettle();
      expect(adapter.requests.length, 3);
      expect(adapter.requests.last['dry_run'], isFalse);
      expect(dialogResult, isNotNull);
      expect(dialogResult!['months_created'], 1200);
    },
  );

  group('pickDefaultDebtBackfillAnchor', () {
    test('picks earliest real period with opening debt from DESC list', () {
      final periods = <Map<String, dynamic>>[
        {'period': '2026-12-01', 'accounts_with_opening_debt': 199, 'is_backfill_only': false},
        {'period': '2026-11-01', 'accounts_with_opening_debt': 195, 'is_backfill_only': false},
        {'period': '2025-03-01', 'accounts_with_opening_debt': 179, 'is_backfill_only': false},
        {'period': '2020-02-01', 'accounts_with_opening_debt': 50, 'is_backfill_only': true},
      ];
      expect(pickDefaultDebtBackfillAnchor(periods), DateTime(2025, 3, 1));
    });

    test('falls back to earliest real period with debt, or earliest real if no debt', () {
      expect(
        pickDefaultDebtBackfillAnchor([
          {'period': '2026-06-01', 'accounts_with_opening_debt': 10},
          {'period': '2025-04-01', 'accounts_with_opening_debt': 5},
          {'period': '2025-03-01', 'accounts_with_opening_debt': 0},
        ]),
        DateTime(2025, 4, 1),
      );
      expect(
        pickDefaultDebtBackfillAnchor([
          {'period': '2026-06-01', 'accounts_with_opening_debt': 0},
          {'period': '2025-03-01', 'accounts_with_opening_debt': 0},
        ]),
        DateTime(2025, 3, 1),
      );
      expect(pickDefaultDebtBackfillAnchor(const []), isNull);
    });
  });

  testWidgets(
    'DebtBackfillDialog offers one-click jump to earliest period when skipped by history',
    (tester) async {
      final adapter = _HistorySwitchAdapter();
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [dioProvider.overrideWithValue(dio)],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () {
                      showDebtBackfillDialog(
                        ctx,
                        anchorPeriod: DateTime(2026, 12, 1),
                        suggestedEarliestPeriod: DateTime(2025, 3, 1),
                        locationName: 'Все дома',
                      );
                    },
                    child: const Text('Открыть'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();

      expect(adapter.requests.length, 1);
      expect(adapter.requests.first['anchor_period'], '2026-12-01');

      final jumpBtn = find.byKey(const Key('backfill_jump_earliest_btn'));
      expect(jumpBtn, findsOneWidget);
      expect(find.text('Выбрать самый ранний период (Март 2025)'), findsOneWidget);

      await tester.ensureVisible(jumpBtn);
      await tester.pumpAndSettle();
      await tester.tap(jumpBtn);
      await tester.pumpAndSettle();

      expect(adapter.requests.length, 2);
      expect(adapter.requests.last['anchor_period'], '2025-03-01');
      expect(adapter.requests.last['dry_run'], isTrue);
      expect(find.textContaining('1567 ПД'), findsWidgets);
    },
  );
}

class _HistorySwitchAdapter implements HttpClientAdapter {
  final List<Map<String, dynamic>> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final data = Map<String, dynamic>.from((options.data as Map?) ?? {});
    requests.add(data);
    final anchor = data['anchor_period']?.toString() ?? '2026-12-01';
    final isEarliest = anchor == '2025-03-01';
    final payload = isEarliest
        ? '''
        {
          "status": "ok",
          "dry_run": true,
          "anchor_period": "2025-03-01",
          "anchor_label": "Март 2025",
          "backfill_tag": "debt_backfill_2025-03-01",
          "rate_source": "tariff_then_anchor",
          "max_months": 120,
          "heating_season_only": false,
          "accounts_total": 218,
          "accounts_with_debt": 179,
          "accounts_processed": 179,
          "accounts_replaced_existing_backfill": 0,
          "accounts_skipped_has_history": 0,
          "accounts_skipped_no_rate": 0,
          "accounts_skipped_protected": 0,
          "months_created": 1567,
          "months_deleted_before_replace": 0,
          "distinct_periods_count": 61,
          "earliest_period": "2020-02-01",
          "earliest_label": "Февраль 2020",
          "latest_period": "2025-02-01",
          "latest_label": "Февраль 2025",
          "total_debt_distributed": 1531168.04,
          "total_debt_uncovered": 0.0,
          "tariff_exact_matches": 179,
          "tariff_mismatches": 0,
          "used_historical_tariff_accounts": 179,
          "used_anchor_fallback_accounts": 30,
          "by_service": {},
          "sample_accounts": [],
          "skipped_samples": []
        }
        '''
        : '''
        {
          "status": "ok",
          "dry_run": true,
          "anchor_period": "2026-12-01",
          "anchor_label": "Декабрь 2026",
          "backfill_tag": "debt_backfill_2026-12-01",
          "rate_source": "tariff_then_anchor",
          "max_months": 120,
          "heating_season_only": false,
          "accounts_total": 218,
          "accounts_with_debt": 199,
          "accounts_processed": 0,
          "accounts_replaced_existing_backfill": 0,
          "accounts_skipped_has_history": 199,
          "accounts_skipped_no_rate": 0,
          "accounts_skipped_protected": 0,
          "months_created": 0,
          "months_deleted_before_replace": 0,
          "distinct_periods_count": 0,
          "earliest_period": null,
          "earliest_label": null,
          "latest_period": null,
          "latest_label": null,
          "total_debt_distributed": 0.0,
          "total_debt_uncovered": 0.0,
          "tariff_exact_matches": 0,
          "tariff_mismatches": 0,
          "used_historical_tariff_accounts": 0,
          "used_anchor_fallback_accounts": 0,
          "by_service": {},
          "sample_accounts": [],
          "skipped_samples": []
        }
        ''';
    return ResponseBody.fromString(
      payload,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
