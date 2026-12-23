import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/billing_screen.dart';
import 'package:teploservice_flutter/screens/charge_preview_screen.dart';
import 'package:teploservice_flutter/screens/resource_rules_screen.dart';
import 'package:teploservice_flutter/screens/tariffs_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/resource_billing_service.dart';
import 'package:teploservice_flutter/widgets/charge_breakdown.dart';

import 'offline/fake_adapter.dart';

class _Permissions extends PermissionStateNotifier {
  final bool writable;
  _Permissions(this.writable);

  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountCreate: writable,
      PermissionKey.accountRead: true,
      PermissionKey.meterRead: true,
    },
  );
}

const line = {
  'service': 'hot_water',
  'mode': 'meter',
  'amount': '0.00',
  'volume': '0.0000000',
  'unit': 'м³',
  'rate': '48.5000000',
  'formula': '0 м³ × 48,50 = 0,00 ₽',
  'account_id': 8,
  'location_id': 3,
  'auto_recalc': '-30.01',
  'meters': [
    {
      'meter_id': 1,
      'serial': '0099',
      'prev': ['12.125'],
      'curr': ['12.125'],
      'unit_code': '113',
      'coeff': '1',
      'reading_type': 'control',
    },
  ],
};

const revision =
    'abababababababababababababababababababababababababababababababab';
const response = {
  'revision': revision,
  'total_exact': '0.00',
  'prior_total_exact': '349.20',
  'recalc_exact': '-30.01',
  'payable_exact': '-30.01',
  'accounts_processed': 1,
  'charges_made': 1,
  'errors': [],
  'warnings': [],
  'lines': [line],
  'groups': [
    {
      'location_id': 3,
      'service': 'hot_water',
      'counts': {'meter': 1},
      'total': '0.00',
      'missing_percent': '0',
    },
  ],
  'readiness': {
    'individual_ready': 1,
    'individual': 1,
    'collective': 0,
    'collective_ready': 0,
  },
};
const endpoint = '/api/v1/tariffs';

void main() {
  late FakeAdapter api;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = FakeAdapter()
      ..on(
        'GET',
        '/api/v1/extra-services/',
        (_) => const FakeReply(200, {
          'items': [
            {'code': 'electricity', 'name': 'Электричество'},
          ],
        }),
      )
      ..on('GET', '$endpoint/', (_) => const FakeReply(200, []))
      ..on('GET', '$endpoint/billing-periods', (_) => const FakeReply(200, []))
      ..on('GET', '$endpoint/resource-rules', (_) => const FakeReply(200, []))
      ..on(
        'GET',
        '$endpoint/breakdown',
        (_) => const FakeReply(200, {
          'period_date': '2026-03-01',
          'charge_breakdown': {'hot_water': line},
        }),
      )
      ..on('POST', '$endpoint/resource-rules', (_) => const FakeReply(201, {}))
      ..on(
        'POST',
        '$endpoint/mass-charge/preview',
        (_) => const FakeReply(200, response),
      )
      ..on(
        'POST',
        '$endpoint/mass-charge',
        (_) => const FakeReply(200, {
          'docs_processed': 1,
          'charges_made': 1,
          'total_exact': '0.00',
        }),
      );
  });

  Future<void> start(
    WidgetTester t,
    Widget page, {
    Size size = const Size(375, 720),
    bool writable = true,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    final dio = fakeDio(api);
    addTearDown(dio.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(false),
          permissionStateProvider.overrideWith(() => _Permissions(writable)),
        ],
        child: MaterialApp(home: page),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> input(WidgetTester t, String key, String value) =>
      t.enterText(find.byKey(ValueKey(key)), value);

  test('Десятичные строки, точные копейки и знак корректировки', () {
    expect(
      billingNumber('999999999999999.005', money: true),
      '999999999999999,01 ₽',
    );
    expect(billingNumber('-0.005', money: true), '-0,01 ₽');
    expect(billingNumber('0', money: true), '0,00 ₽');
    expect(billingNumber('1e-10'), '—');
    expect(billingModeLabel('average', gap: 2), contains('мес. 2'));
  });

  test(
    'Режим ЛС сверяется с его предыдущей версией вне зависимости от категории',
    () async {
      final dio = fakeDio(api);
      addTearDown(dio.close);
      const command = {
        'kind': 'policy',
        'service': 'hot_water',
        'account_id': 8,
      };
      await ResourceBillingService(dio).addRule(command, [
        {...command, 'id': 4, 'created_at': 'ignored'},
        {
          ...command,
          'id': 6,
          'created_at': 'expected',
          'location_id': 3,
          'category': 'дом',
        },
        {...command, 'id': 7, 'created_at': 'ignored', 'account_id': 10},
      ]);
      final headers = api.requests.single.headers;
      expect(headers['If-Unmodified-Since'], 'expected');
      expect(headers['Idempotency-Key'], isNotEmpty);
    },
  );

  testWidgets(
    'Предпросмотр не делает проводок, явное подтверждение передаёт ревизию',
    (t) async {
      await start(t, const BillingScreen(), size: const Size(1280, 920));
      await tap(t, find.text('Предпросмотр расчёта'));
      expect(find.textContaining('ИПУ 1/1'), findsOneWidget);
      expect(find.textContaining('12,125 → 12,125 м³'), findsOneWidget);
      expect(find.text('Перерасчёт -30,01 ₽'), findsOneWidget);
      expect(find.textContaining('Было 349,20 ₽ → Станет 0,00 ₽'), findsOneWidget);
      expect(
        api.requests.where((r) => r.path.endsWith('mass-charge')),
        isEmpty,
      );
      await tap(t, find.text('Подтвердить начисление'));
      final command = api.requests.singleWhere(
        (r) => r.path.endsWith('mass-charge'),
      );
      final preview = api.requests.singleWhere(
        (r) => r.path.endsWith('preview'),
      );
      expect(command.data, {
        ...preview.data as Map,
        'preview_revision': revision,
      });
      expect(command.headers['Idempotency-Key'], isNotEmpty);
      expect(find.text('Начисление завершено'), findsOneWidget);
    },
  );

  testWidgets(
    'Касса не применяет изменённый снимок и сохраняет ограничение ЛС',
    (t) async {
      api.on(
        'POST',
        '$endpoint/mass-charge',
        (_) => const FakeReply(409, {'detail': 'Изменились показания'}),
      );
      await start(
        t,
        ChargePreviewScreen(
          selection: billingSelection(
            month: DateTime(2026, 3, 28),
            accountId: 8,
          ),
          scope: 'ЛС 8',
        ),
        size: const Size(320, 568),
      );
      await tap(t, find.text('Обновить начисление ЛС'));
      expect(find.text('Изменились показания'), findsOneWidget);
      expect(find.text('Обновить начисление ЛС'), findsNothing);
      expect(api.requests.last.data, {
        'period_date': '2026-03-01',
        'account_id': 8,
        'resource_only': true,
        'preview_revision': revision,
      });
    },
  );

  testWidgets(
    'СОИ из кассы требует отдельного расчёта дома по исходному ресурсу',
    (t) async {
      final selection = billingSelection(
        month: DateTime(2026, 3),
        accountId: 8,
        resource: 'cold_water',
      );
      api.on('POST', '$endpoint/mass-charge/preview', (request) {
        return FakeReply(200, {
          ...response,
          if (request.data['account_id'] != null) ...{
            'revision': '0' * 64,
            'house_required': true,
            'location_id': 3,
            'lines': [],
            'errors': [
              {'message': 'СОИ зависит от этого ЛС'},
            ],
          },
        });
      });
      BillingRow? result;
      await start(
        t,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await Navigator.of(context).push<BillingRow>(
                  MaterialPageRoute(
                    builder: (_) => ChargePreviewScreen(
                      selection: selection,
                      scope: 'ЛС 8',
                    ),
                  ),
                );
              },
              child: const Text('Проверить ЛС'),
            ),
          ),
        ),
      );
      await tap(t, find.text('Проверить ЛС'));
      expect(find.text('Обновить начисление ЛС'), findsNothing);
      expect(api.requests.single.data, selection);
      await tap(t, find.text('Проверить расчёт по дому'));
      const house = {
        'location_id': 3,
        'resource': 'cold_water',
        'resource_only': true,
        'period_date': '2026-03-01',
      };
      expect(api.requests.last.data, house);
      expect(api.calls.where((c) => c.endsWith('/mass-charge')), isEmpty);
      await tap(t, find.text('Подтвердить начисление'));
      expect(api.requests.last.data, {...house, 'preview_revision': revision});
      expect(result?['docs_processed'], 1);
      expect(find.text('Проверить ЛС'), findsOneWidget);
    },
  );

  testWidgets(
    'При ошибке дома есть переход к ведомости, подтверждение скрыто',
    (t) async {
      api.on(
        'POST',
        '$endpoint/mass-charge/preview',
        (_) => FakeReply(200, {
          ...response,
          'errors': [
            {'account_id': 8, 'location_id': 3, 'message': 'Нет ОДПУ'},
          ],
        }),
      );
      await start(
        t,
        ChargePreviewScreen(
          selection: billingSelection(month: DateTime(2026, 3), locationId: 3),
          scope: 'Дом 3',
        ),
      );
      expect(find.text('Нет ОДПУ'), findsOneWidget);
      expect(find.text('Ведомость'), findsOneWidget);
      expect(find.text('Открыть ЛС'), findsOneWidget);
      expect(find.text('Подтвердить начисление'), findsNothing);
    },
  );

  testWidgets('Без права создания видны формулы, без изменения режима', (
    t,
  ) async {
    await start(t, const ResourceRulesScreen(accountId: 8), writable: false);
    expect(find.byType(ChargeBreakdownCard), findsOneWidget);
    expect(find.text('По ИПУ'), findsOneWidget);
    expect(find.text('Режим начисления'), findsNothing);
  });

  testWidgets(
    'Две компоненты ГВС передаются точными строками, форма не заменяет старый тариф',
    (t) async {
      await start(t, const TariffsScreen(), size: const Size(320, 640));
      await tap(t, find.byTooltip('Ресурсные тарифы и нормативы'));
      await tap(t, find.text('Ресурсный тариф'));
      await tap(t, find.text('Отопление').last);
      await tap(t, find.text('Горячая вода').last);
      await tap(t, find.text('Два компонента ГВС'));
      await input(t, 'rate', '48,50');
      await input(t, 'heat_rate', '2048,25');
      await input(t, 'heat_norm', '0,03210001');
      await tap(t, find.text('Сохранить версию'));
      expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
      await input(t, 'heat_norm', '0,0321001');
      await tap(t, find.text('Сохранить версию'));
      final body = api.requests.singleWhere((r) => r.method == 'POST').data;
      expect(body['rate'], '48.5');
      expect(body['heat_rate'], '2048.25');
      expect(body['heat_norm'], '0.0321001');
      expect(body['resource'], 'hot_water');
      expect(body['kind'], 'tariff');
    },
  );

  testWidgets('Норматив отопления сохраняет назначенные месяцы и базу', (
    t,
  ) async {
    await start(t, const ResourceRulesScreen());
    await tap(t, find.text('Норматив'));
    await input(t, 'value', '0,0123');
    await tap(t, find.text('Дек'));
    await tap(t, find.text('Янв'));
    await tap(t, find.text('Сохранить версию'));
    final body = api.requests.singleWhere((r) => r.method == 'POST').data;
    expect(body['basis'], 'area');
    expect(body['months'], [1, 12]);
    expect(body['value'], '0.0123');
    expect(body['resource'], 'heat');
  });

  testWidgets(
    'Ручной режим требует основание и сохраняет число собственников',
    (t) async {
      await start(t, const ResourceRulesScreen(accountId: 8));
      await tap(t, find.text('Режим начисления'));
      await tap(t, find.text('Отопление').last);
      await tap(t, find.text('Горячая вода').last);
      await tap(t, find.text('Автоматически'));
      await tap(t, find.text('По нормативу').last);
      await tap(t, find.text('Наследовать правило'));
      await tap(t, find.text('Только при нуле проживающих').last);
      await input(t, 'owners_count', '2');
      await tap(t, find.text('Сохранить версию'));
      expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
      await input(t, 'reason', 'Акт 57');
      await tap(t, find.text('Сохранить версию'));
      final body = api.requests.singleWhere((r) => r.method == 'POST').data;
      expect(body['account_id'], 8);
      expect(body['mode'], 'forced_normative');
      expect(body['owners_count'], 2);
      expect(body['owners_mode'], 'zero');
      expect(body.containsKey('current_gap_months'), isFalse);
      expect(body['reason'], 'Акт 57');
    },
  );

  testWidgets(
    'Динамическая услуга ЭЭ отправляет три зоны и отдельную ставку для норматива',
    (t) async {
      await start(t, const ResourceRulesScreen(), size: const Size(1024, 800));
      await tap(t, find.text('Ресурсный тариф'));
      await tap(t, find.text('Отопление').last);
      await tap(t, find.text('Электричество').last);
      await tap(t, find.text('Одна зона').last);
      await tap(t, find.text('Т1, Т2 и Т3').last);
      await input(t, 'rate', '6,1234567');
      await input(t, 'rate_t2', '5,9');
      await input(t, 'rate_t3', '7,3');
      await input(t, 'single_rate', '6,8');
      await tap(t, find.text('Сохранить версию'));
      final body = api.requests.singleWhere((r) => r.method == 'POST').data;
      expect(body['resource'], 'electricity');
      expect(body['service'], 'electricity');
      expect(body['rate'], '6.1234567');
      expect(body['rate_t2'], '5.9');
      expect(body['rate_t3'], '7.3');
      expect(body['single_rate'], '6.8');
    },
  );

  testWidgets(
    'В карточке суммы используются снимок и только выбранная услуга',
    (t) async {
      await start(
        t,
        Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showChargeBreakdown(
                context,
                ref,
                documentId: 9,
                service: 'hot_water',
                snapshot: const {
                  'hot_water': line,
                  'heating': {'mode': 'flat_tariff', 'amount': '12.00'},
                },
                pending: true,
              ),
              child: const Text('Сумма'),
            ),
          ),
        ),
      );
      await tap(t, find.text('Сумма'));
      expect(find.text('Горячая вода'), findsOneWidget);
      expect(find.text('Отопление'), findsNothing);
      expect(find.textContaining('офлайн-очереди'), findsOneWidget);
      expect(find.textContaining('ПУ № 0099'), findsOneWidget);
      expect(api.requests, isEmpty);
    },
  );

  testWidgets(
    'Ошибка чтения расшифровки открывается в диалоге без сбоя кассы',
    (t) async {
      api.on(
        'GET',
        '$endpoint/breakdown',
        (_) => const FakeReply(404, {'detail': 'Документ уже удалён'}),
      );
      await start(
        t,
        Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showChargeBreakdown(context, ref, documentId: 9),
              child: const Text('Сумма'),
            ),
          ),
        ),
      );
      await tap(t, find.text('Сумма'));
      expect(find.text('Документ уже удалён'), findsOneWidget);
      expect(api.requests.single.queryParameters['document_id'], 9);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Политика организации разрешает текущие за два месяца и задаёт число собственников при неизвестных данных',
    (t) async {
      await start(t, const ResourceRulesScreen(), size: const Size(1024, 850));
      await tap(t, find.text('Режим начисления'));
      await tap(t, find.text('Отопление').last);
      await tap(t, find.text('Горячая вода').last);
      await tap(t, find.text('Наследовать срок'));
      await tap(t, find.text('Пропуск до 2 месяцев').last);
      await tap(t, find.text('Наследовать правило'));
      await tap(t, find.text('При нуле или отсутствии данных').last);
      await input(t, 'reason', 'Утверждённое правило учёта');
      await tap(t, find.text('Сохранить версию'));
      expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
      await input(t, 'owners_count', '1');
      await tap(t, find.text('Сохранить версию'));
      final body = api.requests.singleWhere((r) => r.method == 'POST').data;
      expect(body['current_gap_months'], 2);
      expect(body['owners_mode'], 'zero_or_unknown');
      expect(body['owners_count'], 1);
      expect(body.containsKey('account_id'), isFalse);
      expect(body.containsKey('location_id'), isFalse);
    },
  );

  testWidgets(
    'Строгий режим ЛС отменяет унаследованные значения и передаёт явный ноль месяцев',
    (t) async {
      await start(t, const ResourceRulesScreen(accountId: 8));
      await tap(t, find.text('Режим начисления'));
      expect(find.text('Наследовать правило'), findsNothing);
      await tap(t, find.text('Отопление').last);
      await tap(t, find.text('Электричество').last);
      await tap(t, find.text('Наследовать срок'));
      await tap(t, find.text('Только контрольное показание').last);
      await tap(t, find.text('Наследовать правило'));
      await tap(t, find.text('Требовать уточнение данных').last);
      await input(t, 'reason', 'Акт проверки');
      await tap(t, find.text('Сохранить версию'));
      final body = api.requests.singleWhere((r) => r.method == 'POST').data;
      expect(body['current_gap_months'], 0);
      expect(body['owners_mode'], 'strict');
      expect(body.containsKey('owners_count'), isFalse);
    },
  );

  for (final (raw, expected) in [('0', '0'), ('123,0045678', '123.0045678')]) {
    testWidgets(
      'При прямом договоре передаём $raw кВт·ч только за один месяц',
      (t) async {
        await start(t, const ResourceRulesScreen(accountId: 8));
        await tap(t, find.text('Режим начисления'));
        await tap(t, find.text('Отопление').last);
        await tap(t, find.text('Электричество').last);
        await tap(t, find.text('Автоматически'));
        await tap(t, find.text('Не начислять').last);
        await tap(t, find.text('Прямой договор с РСО'));
        await input(t, 'reason', 'Договор с поставщиком');
        await tap(t, find.text('Сохранить версию'));
        expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
        await input(t, 'direct_volume', raw);
        await tap(t, find.text('Сохранить версию'));
        final body = api.requests.singleWhere((r) => r.method == 'POST').data;
        final month = DateTime.parse(body['effective_from']);
        expect(
          body['effective_to'],
          billingDate(DateTime(month.year, month.month + 1, 0)),
        );
        expect(body['mode'], 'exempt');
        expect(body['account_id'], 8);
        expect(body['direct_volume'], expected);
      },
    );
  }

  const readyRevision =
      'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';
  const skip = {
    'account_id': 9,
    'account_number': '345',
    'location_id': 3,
    'message': 'Общий баланс требует проверки',
  };
  void partialPreview({bool stale = false}) {
    api.on('POST', '$endpoint/mass-charge/preview', (req) {
      final readyOnly = req.data['ready_only'] == true;
      return FakeReply(200, {
        ...response,
        'revision': readyOnly && !stale ? readyRevision : revision,
        'ready_only': readyOnly,
        'ready_count': 1,
        'accounts_processed': readyOnly ? 1 : 2,
        'skipped_count': 1,
        'skipped': [skip],
        'errors': readyOnly ? [] : [skip],
      });
    });
    api.on(
      'POST',
      '$endpoint/mass-charge',
      (_) => const FakeReply(200, {
        'docs_processed': 1,
        'charges_made': 1,
        'total_exact': '0.00',
        'ready_only': true,
        'skipped_count': 1,
        'skipped': [skip],
      }),
    );
  }

  testWidgets(
    'Частичный расчёт требует нового предпросмотра, отдельного подтверждения и отчёта после записи',
    (t) async {
      partialPreview();
      await start(t, const BillingScreen());
      await tap(t, find.text('Предпросмотр расчёта'));
      expect(find.text('Подтвердить начисление'), findsNothing);
      await tap(t, find.text('Проверить готовые ЛС'));
      expect(find.text('Только готовые ЛС · 1'), findsOneWidget);
      expect(
        api.requests.where((r) => r.path.endsWith('mass-charge')),
        isEmpty,
      );
      final previews = api.requests
          .where((r) => r.path.endsWith('preview'))
          .toList();
      expect(previews.length, 2);
      expect(previews.last.data, {
        ...previews.first.data as Map,
        'ready_only': true,
      });
      await tap(t, find.text('Провести готовые ЛС'));
      final command = api.requests.singleWhere(
        (r) => r.path.endsWith('mass-charge'),
      );
      expect(command.data, {
        ...previews.last.data as Map,
        'preview_revision': readyRevision,
      });
      expect(find.text('Готовые ЛС проведены'), findsOneWidget);
      await tap(t, find.text('Отчёт о пропусках (1)'));
      expect(find.text('Дом №3 · ЛС 345'), findsOneWidget);
      expect(find.text('Общий баланс требует проверки'), findsOneWidget);
    },
  );

  testWidgets(
    'Выход из частичного предпросмотра не превращает его в команду обычного запуска',
    (t) async {
      partialPreview();
      await start(t, const BillingScreen());
      await tap(t, find.text('Предпросмотр расчёта'));
      await tap(t, find.text('Проверить готовые ЛС'));
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(t, find.textContaining('Запустить начисление'));
      expect(api.requests.last.path, '/tariffs/mass-charge/preview');
      expect(api.requests.last.data.containsKey('ready_only'), isFalse);
      expect(find.text('Проверить готовые ЛС'), findsOneWidget);
    },
  );

  testWidgets(
    'Старая ревизия полного списка не проходит для готового подмножества',
    (t) async {
      partialPreview(stale: true);
      await start(t, const BillingScreen());
      await tap(t, find.text('Предпросмотр расчёта'));
      await tap(t, find.text('Проверить готовые ЛС'));
      expect(find.text('Провести готовые ЛС'), findsNothing);
      expect(
        api.requests.where((r) => r.path.endsWith('mass-charge')),
        isEmpty,
      );
    },
  );
}
