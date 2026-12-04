import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/activity_monitor_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';

class _StaticPermissionNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snapshot;
  _StaticPermissionNotifier(this._snapshot);

  @override
  PermissionSnapshot build() => _snapshot;
}

class _MockAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) onFetch;
  _MockAdapter(this.onFetch);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      onFetch(options);

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _mockActivityMonitorPayload() {
  final acc101 = {
    'account_id': 101,
    'account_number': '100101',
    'fio': 'Магомедов Запир Гамидович',
    'address': 'ул. Ленина, д. 10, кв. 5',
    'current_debt': 54200.0,
    'total_periods': 12,
    'paid_periods': 1,
    'unpaid_streak': 9,
    'never_paid': false,
    'pay_ratio': 8.3,
    'total_paid': 4000.0,
    'total_charged': 58200.0,
    'promises': <Map<String, dynamic>>[],
    'has_active_promise': false,
    'category': 'chronic',
    'category_label': 'Злостный неплательщик',
    'has_court_decision': true,
    'legal_case': {
      'id': 11,
      'account_id': 101,
      'cycle_number': 1,
      'stage': 'court_decision',
      'has_court_decision': true,
      'recovery_status': 'unrecovered',
      'is_active_court_decision': true,
      'is_recovered': false,
      'updated_at': '2026-12-04T10:00:00Z',
    },
  };

  final acc102 = {
    'account_id': 102,
    'account_number': '100102',
    'fio': 'Алиев Али Алиевич',
    'address': 'ул. Гамидова, д. 22, кв. 14',
    'current_debt': 18500.0,
    'total_periods': 12,
    'paid_periods': 2,
    'unpaid_streak': 7,
    'never_paid': false,
    'pay_ratio': 16.7,
    'total_paid': 5000.0,
    'total_charged': 23500.0,
    'promises': <Map<String, dynamic>>[],
    'has_active_promise': false,
    'category': 'chronic',
    'category_label': 'Злостный неплательщик',
    'has_court_decision': false,
    'legal_case': {
      'id': 12,
      'account_id': 102,
      'cycle_number': 1,
      'stage': 'pretrial_sent',
      'has_court_decision': false,
      'recovery_status': 'unrecovered',
      'is_active_court_decision': false,
      'is_recovered': false,
      'updated_at': '2026-12-04T09:00:00Z',
    },
  };

  final acc103 = {
    'account_id': 103,
    'account_number': '100103',
    'fio': 'Иванова Мария Петровна',
    'address': 'ул. Мира, д. 3, кв. 8',
    'current_debt': 0.0,
    'total_periods': 12,
    'paid_periods': 12,
    'unpaid_streak': 0,
    'never_paid': false,
    'pay_ratio': 100.0,
    'total_paid': 36000.0,
    'total_charged': 36000.0,
    'promises': <Map<String, dynamic>>[],
    'has_active_promise': false,
    'category': 'stable',
    'category_label': 'Стабильный',
    'has_court_decision': false,
    'legal_case': null,
  };

  return {
    'summary': {
      'total_accounts': 3,
      'chronic_count': 2,
      'irregular_count': 0,
      'stable_count': 1,
      'promised_count': 0,
      'pretrial_sent_count': 1,
      'pretrial_delivered_count': 0,
      'court_filed_count': 0,
      'recovered_count': 0,
      'legal_in_work_count': 2,
      'court_decision_count': 1,
      'total_debt': 72700.0,
      'total_overpayment': 0.0,
      'net_debt': 72700.0,
    },
    'categories': {
      'chronic': [acc101, acc102],
      'irregular': <Map<String, dynamic>>[],
      'stable': [acc103],
      'promised': <Map<String, dynamic>>[],
      'legal_in_work': [acc101, acc102],
      'court_decision': [acc101],
    },
  };
}

void main() {
  testWidgets(
    'ActivityMonitorScreen displays legal tabs, KPI tiles, badges, and patches in-place on WS recovered_auto without extra HTTP refetch',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      var monitorFetchCount = 0;
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
      dio.httpClientAdapter = _MockAdapter((options) async {
        if (options.path == '/activity-monitor/') {
          monitorFetchCount++;
          return ResponseBody.fromString(
            jsonEncode(_mockActivityMonitorPayload()),
            200,
            headers: {
              Headers.contentTypeHeader: ['application/json; charset=utf-8'],
            },
          );
        }
        return ResponseBody.fromString('{}', 404);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            realtimeEventBusProvider.overrideWithValue(bus),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(
                const PermissionSnapshot(
                  permissions: {
                    PermissionKey.legalCaseRead: true,
                    PermissionKey.legalCaseUpdate: true,
                    PermissionKey.legalCaseUploadDecision: true,
                  },
                  isLoaded: true,
                ),
              ),
            ),
          ],
          child: const MaterialApp(home: ActivityMonitorScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(monitorFetchCount, 1);

      // На вкладке «Злостные» видны оба должника и их бейджи
      expect(find.text('Магомедов Запир Гамидович'), findsOneWidget);
      expect(find.text('Алиев Али Алиевич'), findsOneWidget);
      expect(find.text('Есть судебное решение'), findsOneWidget);
      expect(find.text('Досудебное отправлено'), findsOneWidget);

      // KPI плитки показывают 2 и 1
      final kpiInWork = find.byKey(const ValueKey('kpi_legal_in_work'));
      final kpiDecision = find.byKey(const ValueKey('kpi_court_decision'));
      expect(
        find.descendant(of: kpiInWork, matching: find.text('2')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: kpiDecision, matching: find.text('1')),
        findsOneWidget,
      );

      // Тап по KPI «Судебные решения» открывает вкладку «Суд. решение» с одним ЛС #101
      await tester.tap(kpiDecision);
      await tester.pumpAndSettle();

      expect(find.text('Магомедов Запир Гамидович'), findsOneWidget);
      expect(find.text('Алиев Али Алиевич'), findsNothing);
      expect(find.text('Иванова Мария Петровна'), findsNothing);

      // Переходим обратно на вкладку «Злостные» и убеждаемся в in-place WS-патче
      final chronicTab = find.descendant(
        of: find.byType(TabBar),
        matching: find.text('Злостные'),
      );
      await tester.ensureVisible(chronicTab);
      await tester.tap(chronicTab);
      await tester.pumpAndSettle();

      // Публикуем WS-событие: по ЛС #101 пришло авто-взыскание после оплаты
      bus.publish(
        RealtimeDomainEvent(
          entityType: 'legal_case',
          action: RealtimeAction.update,
          rawAction: 'update',
          entityId: '11',
          parentType: 'account',
          parentId: 101,
          entityData: const {
            'id': 11,
            'account_id': 101,
            'cycle_number': 1,
            'stage': 'court_decision',
            'has_court_decision': true,
            'recovery_status': 'recovered_auto',
            'is_active_court_decision': false,
            'is_recovered': true,
            'updated_at': '2026-12-04T11:30:00Z',
          },
          receivedAt: DateTime.now(),
        ),
      );
      // Ждём coalesce debounce (180ms в RealtimeScreenMixin)
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      // Ни одного лишнего HTTP GET не должно быть — чистый in-place patch!
      expect(monitorFetchCount, 1);

      // Бейдж «Есть судебное решение» мгновенно исчез, появился «Взыскано (авто)»
      expect(find.text('Есть судебное решение'), findsNothing);
      expect(find.text('Взыскано (авто)'), findsOneWidget);

      // KPI счётчики мгновенно пересчитались: Досудебка / Суд = 1, Суд. решения = 0
      expect(
        find.descendant(of: kpiInWork, matching: find.text('1')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: kpiDecision, matching: find.text('0')),
        findsOneWidget,
      );

      // Тап по KPI «Досудебка / Суд» — остался только Алиев (Магомедов уже взыскан)
      await tester.tap(kpiInWork);
      await tester.pumpAndSettle();
      expect(find.text('Алиев Али Алиевич'), findsOneWidget);
      expect(find.text('Магомедов Запир Гамидович'), findsNothing);
    },
  );
}
