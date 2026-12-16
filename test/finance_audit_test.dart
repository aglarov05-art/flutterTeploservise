import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/screens/audit_finance_screen.dart';
import 'package:teploservice_flutter/services/action_log_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_resolver_domains.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/utils/finance_audit.dart';
import 'package:teploservice_flutter/services/cashier_service.dart';

const _base = {
  'id': 42,
  'user_id': 3,
  'action_type': 'update',
  'entity_type': 'payment_document',
  'entity_id': 7,
  'timestamp': '2026-12-10T12:15:32+03:00',
};

Future<RealtimeEventBus> _open(
  WidgetTester tester,
  List<Map<String, dynamic>> rows,
) async {
  final dio = Dio();
  final bus = RealtimeEventBus();
  addTearDown(bus.dispose);
  addTearDown(dio.close);
  final requests = <RequestOptions>[];
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        requests.add(options);
        handler.resolve(
          Response(
            requestOptions: options,
            statusCode: 200,
            data: switch (options.path) {
              '/action-logs/' => rows,
              '/action-logs/users' => [
                {'id': 3, 'username': 'dispatcher', 'full_name': 'Светлана'},
                {'id': 5, 'username': 'worker', 'full_name': 'Олег'},
              ],
              _ => {},
            },
          ),
        );
      },
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        actionLogServiceProvider.overrideWithValue(ActionLogService(dio)),
        realtimeEventBusProvider.overrideWithValue(bus),
      ],
      child: const MaterialApp(home: AuditFinanceScreen()),
    ),
  );
  await tester.pumpAndSettle();
  expect(
    requests
        .firstWhere((r) => r.path == '/action-logs/')
        .queryParameters['history_only'],
    true,
  );
  return bus;
}

const _operation = {
  'type': 'payment',
  'service': 'heating',
  'field_name': 'paid_heating',
  'id': 143,
  'old_value': 1200,
  'new_value': 0,
  'old_debt_end': 300,
  'new_debt_end': 1500,
};
const _undo = {
  'account_number': '000123',
  'period_date': '2026-12-01',
  'amount': -1200,
  'original_operation_id': 143,
  'original_operation_type': 'payment',
  'total_paid': {'old': 1200, 'new': 0},
  'total_debt_end': {'old': 300, 'new': 1500},
  'reason': 'Один чек провели дважды',
  'note': 'За отопление',
  'payment_method': 'bank',
  'payment_date': '2026-12-09',
  'operations': [_operation],
  'tx_group_id': 'internal-id',
};

FinanceAudit _event(
  String action,
  Map<String, dynamic> data, [
  String type = 'payment_document',
]) => FinanceAudit(
  ActionLogEntry.fromJson({
    ..._base,
    'entity_type': type,
    'action_type': action,
    'changes': data,
    'user_name': 'ID 3',
  }),
  const {3: 'Светлана'},
);

void main() {
  test(
    'Отмена сохраняет направление сумм и отделяет причину от заметки об оплате',
    () {
      final audit = _event('undo', _undo);
      expect(audit.title, 'Отменена оплата · 1 200,00 ₽');
      expect(audit.subject, 'ЛС № 000123 · Декабрь 2026');
      expect(audit.author, 'Светлана');
      expect(audit.preview, 'Долг на конец периода · 300,00 ₽ → 1 500,00 ₽');
      expect(
        audit.explanations.single.summary,
        'Причина отмены · Один чек провели дважды',
      );
      expect(
        audit.event.context.map((e) => e.summary),
        containsAll([
          'Дата платежа · 09.12.2026',
          'Способ оплаты · Банк',
          'Примечание исходной операции · За отопление',
        ]),
      );
      expect(audit.details.map((e) => e.summary), [
        'Оплачено · Отопление · №143 · 1 200,00 ₽ → 0,00 ₽',
        'Долг на конец периода · Отопление · №143 · 300,00 ₽ → 1 500,00 ₽',
      ]);
      final old = _event('redo', {
        'note': 'Уточнение исходного платежа',
        'restored_operations': [
          {
            'type': 'recalc',
            'service_label': 'Стоянка',
            'value_was': -35,
            'value_now': 0,
            'debt_end_was': -5,
            'debt_end_now': 30,
          },
        ],
      });
      expect(old.title, 'Восстановлен перерасчёт');
      expect(old.lacksReason, isTrue);
      expect(
        old.details.last.summary,
        'Долг на конец периода · Стоянка · Переплата 5,00 ₽ → 30,00 ₽',
      );
    },
  );

  test(
    'Данные старой операции, ноль, очистка и неизвестное значение различаются',
    () {
      final old = _event('charge', {
        'old_value': 0,
        'new_value': 200,
        'service': 'hot_water',
        'amount': 200,
        'old_debt_end': 0,
        'new_debt_end': 200,
        'note': 'Уточнена площадь',
      });
      expect(
        old.details.first.summary,
        'Начислено · Горячая вода · 0,00 ₽ → 200,00 ₽',
      );
      final flat = _event('update', {
        'payment_date': {'old': '2026-09-10', 'new': null},
        'paid_parking': {'new_value': 0},
        'service_labels': {'parking': 'Стоянка'},
        'debt_odn_water_end': {'old': 10, 'new': -0.01},
        'password': {'old': 'секрет', 'new': 'новый'},
        'bank_details': 'секрет',
        'tx_group_id': 'секрет',
        'snapshot_before': {'name': 'секрет'},
        'document': {'data': 'секрет'},
        'service': 'maintenance',
      });
      expect(flat.event.differences.map((f) => f.summary), [
        'Дата платежа · 10.09.2026 → Пусто',
        'Оплачено · Стоянка · Не записано → 0,00 ₽',
        'Долг на конец периода · ОДН по воде · 10,00 ₽ → Переплата 0,01 ₽',
      ]);
      expect(flat.event.context.single.summary, 'Услуга · Содержание');
      final legacy = _event('update', {'account_number': '022'});
      expect(legacy.lacksComparison, isTrue);
      expect(legacy.preview, 'Значения до и после не записаны');
      final commission = _event('correction', {
        'service': 'heating',
        'field_name': 'debt_heating_end',
        'old_value': 5,
        'new_value': 0,
        'old_debt_end': 5,
        'new_debt_end': 0,
      });
      expect(
        commission.details.single.label,
        'Долг на конец периода · Отопление',
      );
      expect(commission.lacksReason, isTrue);
    },
  );

  test('Сверка отличает сумму чека от итога ПД и перенос от диапазона дат', () {
    final audit = _event('update', {
      'operation': 'apply',
      'total_paid': 1000,
      'scenario': 'missing_payment',
      'document_paid': {'old': 500, 'new': 1500},
      'status': {'old': 'ready', 'new': 'applied'},
      'period_from': '2026-10-01',
      'period_to': '2026-11-01',
    }, 'receipt_reconcile');
    expect(audit.title, 'Сверка по чеку применена');
    expect(audit.explanations.single.value, 'Платёж не найден');
    expect(audit.event.differences.map((e) => e.summary), [
      'Оплачено по документу · 500,00 ₽ → 1 500,00 ₽',
      'Статус · Готово к применению → Применено',
    ]);
    expect(audit.event.context.first.summary, 'Сумма по чеку · 1 000,00 ₽');
    final moved = _event('reload', {
      'operation': 'org_period_shift',
      'from_period_date': '2026-10-01',
      'to_period_date': '2026-11-01',
    });
    expect(moved.preview, 'Расчётный период · Октябрь 2026 → Ноябрь 2026');
  });

  test(
    'Судебное дело показывает переход и основание автоматического изменения',
    () {
      final court = _event('update', {
        'event_type': 'stage_changed',
        'from_stage': 'pretrial_delivered',
        'to_stage': 'court_filed',
        'comment': 'Срок оплаты истёк',
        'document_secret': 'секрет',
      }, 'legal_case');
      expect(court.title, 'Изменён этап дела');
      expect(
        court.preview,
        'Этап дела · Получено досудебное → В суд направлен материал',
      );
      final auto = _event('update', {
        'event_type': 'recovered_auto_payment',
        'from_recovery_status': 'unrecovered',
        'to_recovery_status': 'recovered_auto',
        'source_op': 'pay',
        'debt_snapshot': 0,
      }, 'legal_case');
      expect(auto.author, contains('Автоматически'));
      expect(auto.explanations.single.summary, 'Основание · Оплата');
      expect(auto.preview, contains('Не взыскано → Взыскано полностью'));
    },
  );

  test('Ведомость показаний не теряет точность и число пропущенных строк', () {
    final meter = _event('batch_upsert', {
      'saved_count': 31,
      'error_count': 2,
      'omitted_count': 1,
      'readings': [
        {
          'serial_number': '8990',
          'resource': 'hot_water',
          'unit_code': '113',
          'value_t1': {'old': '13.220', 'new': '13.225'},
        },
      ],
    }, 'meter_value');
    expect(
      meter.details.single.summary,
      'ПУ № 8990 · Горячая вода · Показание Т1 · 13.220 м³ → 13.225 м³',
    );
    expect(meter.event.context.last.summary, 'Строк без расшифровки · 1');
    expect(meter.preview, 'Сохранено показаний · 31');
  });

  test('Фильтры групп и действий работают в офлайн-кэше', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final store = OfflineCacheStore(db, organizationId: 1);
    await store.putRecords(OfflineCollections.actionLog, [
      OfflineRecord('42', {..._base, 'action_type': 'undo', 'changes': _undo}),
      OfflineRecord('43', {
        ..._base,
        'id': 43,
        'entity_type': 'legal_case',
        'changes': {'event_type': 'case_updated'},
      }),
      OfflineRecord('44', {
        ..._base,
        'id': 44,
        'entity_type': 'receipt_reconcile',
        'changes': {'operation': 'apply'},
      }),
      OfflineRecord('45', {..._base, 'id': 45, 'entity_type': 'incident'}),
    ]);
    Future<List> ids(Map<String, String> filters) async {
      final rows =
          await OfflineResolverDomains.resolve(store, '/action-logs', {
                'history_only': 'true',
                ...filters,
              })
              as List;
      return rows.map((r) => r['id']).toList();
    }

    expect(
      await ids({
        'entity_type': 'payment_document,legal_case,receipt_reconcile',
      }),
      [44, 43, 42],
    );
    expect(
      await ids({'entity_type': 'cashier_operation', 'search': 'дважды'}),
      [42],
    );
    expect(
      await ids({'entity_type': 'cashier_operation', 'entity_id': '7'}),
      isEmpty,
    );
    expect(await ids({'action_type': 'case_updated'}), [43]);
    expect(await ids({'action_type': 'reconcile_apply'}), [44]);
  });

  test('Касса передаёт только введённую причину отмены или повтора', () async {
    final dio = Dio();
    addTearDown(dio.close);
    final requests = <RequestOptions>[];
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          handler.resolve(
            Response(requestOptions: options, statusCode: 200, data: {}),
          );
        },
      ),
    );
    final service = CashierService(dio);
    await service.undo(7, reason: '  Двойной ввод ');
    await service.redo(7, reason: '  ');
    expect(requests.first.data, {'reason': 'Двойной ввод'});
    expect(requests.last.data, isNull);
  });

  test('История подключений, массовых начислений и старых чеков', () {
    final rate = _event('reload', {
      'account_number': '001',
      '_entity_name': 'Стоянка',
      'rate_override': {'old': 170, 'new': 0},
      'changed_count': 1,
      'rate_changed': 1,
    }, 'account_extra_service');
    expect(rate.title, 'Изменена ставка услуги');
    expect(rate.subject, 'ЛС № 001 · Стоянка');
    expect(rate.preview, 'Индивидуальная ставка · 170 → 0');
    final batch = _event('reload', {
      'source': 'mass_charge',
      'charges_made': 18,
      'total_charged': 9000,
      'period': '2026-02-01',
    });
    expect(batch.title, 'Массовое начисление');
    expect(batch.preview, 'Начислено всего · 9 000,00 ₽');
    expect(batch.subject, 'Февраль 2026');
    final legacy = _event('payment', {
      'amount': 950,
      'message': 'Оплата 950 ₽ (Отопление 800 ₽, ГВС 150 ₽)',
    });
    expect(legacy.preview, contains('ГВС 150 ₽'));
    expect(legacy.lacksComparison, isTrue);
    final receipt = _event('update', {
      'operation': 'undo',
      'scenario': 'amount_mismatch',
    }, 'receipt_reconcile');
    expect(receipt.title, 'Сверка по чеку отменена');
    expect(receipt.lacksReason, isTrue);
  });

  testWidgets(
    'На телефоне видны автор, время, результат и подробности операции',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _open(tester, [
        {
          ..._base,
          'action_type': 'undo',
          'user_name': 'Анна Иванова',
          'changes': _undo,
        },
        {
          ..._base,
          'id': 41,
          'action_type': 'recalc',
          'timestamp': '2026-12-10T11:03:07+03:00',
          'changes': {
            'service': 'heating',
            'period_date': '2026-11-01',
            'account_number': '000125',
            'amount': -180,
            'old_value': 0,
            'new_value': -180,
            'note': 'Уточнили площадь квартиры',
          },
        },
      ]);
      expect(find.text('Анна Иванова'), findsOneWidget);
      expect(
        find.text('Долг на конец периода · 300,00 ₽ → 1 500,00 ₽'),
        findsOneWidget,
      );
      expect(
        find.text('Причина отмены · Один чек провели дважды'),
        findsOneWidget,
      );
      await tester.tap(find.text('Отменена оплата · 1 200,00 ₽'));
      await tester.pumpAndSettle();
      expect(find.text('Анна Иванова · ID 3'), findsOneWidget);
      expect(
        find.text(ActionLogEntry.fromJson(_base).formattedTime()),
        findsOneWidget,
      );
      expect(find.text('Один чек провели дважды'), findsOneWidget);
      expect(find.text('Было'), findsWidgets);
      expect(find.text('Стало'), findsWidgets);
      expect(find.text('Оплачено · Отопление · №143'), findsOneWidget);
      expect(find.textContaining('internal-id'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
