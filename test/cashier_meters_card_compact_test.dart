import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/meter_models.dart';
import 'package:teploservice_flutter/providers/meter_providers.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_meters_card.dart';
import 'package:teploservice_flutter/services/meter_service.dart';
import 'package:teploservice_flutter/widgets/meters/meter_help_sheet.dart';

class _Meters extends MeterService {
  _Meters(this.load) : super(Dio());

  final Future<AccountMetersSummary> Function(int id) load;

  @override
  Future<AccountMetersSummary> getByAccount(
    int accountId, {
    bool includeArchived = false,
  }) => load(accountId);
}

const _empty = AccountMetersSummary(
  accountId: 7,
  accountNumber: '107',
  total: 0,
);
const _active = AccountMetersSummary(
  accountId: 7,
  total: 1,
  expiredCount: 1,
  items: [
    MeterModel(
      id: 21,
      meterKind: 'individual',
      meterKindLabel: 'ИПУ',
      serialNumber: 'ABC-1234567890',
      brand: 'А',
      model: 'Б',
      verificationStatus: 'expired',
      daysUntilVerification: -30,
    ),
  ],
);

final _help = find.byKey(const Key('meter_help_btn'));
final _toggle = find.byKey(const Key('cashier_meters_header_toggle'));
final _create = find.byKey(const Key('cashier_meters_add_btn'));
final _read = find.byKey(const Key('cashier_meter_add_reading_21'));
final _manage = find.byKey(const Key('cashier_meter_actions_21'));

Future<void> _pump(
  WidgetTester tester,
  Size size,
  _Meters service,
  Widget child,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [meterServiceProvider.overrideWithValue(service)],
      child: MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: child,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openHelp(WidgetTester tester, MeterHelpSection expected) async {
  await tester.tap(_help);
  await tester.pumpAndSettle();
  expect(
    tester.widget<MeterHelpSheet>(find.byType(MeterHelpSheet)).initialSection,
    expected,
  );
  await tester.tap(find.byKey(const Key('meter_help_close_btn')));
  await tester.pumpAndSettle();
}

void main() {
  for (final size in [const Size(320, 568), const Size(390, 844)]) {
    testWidgets('Касса $size — один плюс и инструкция при пустом списке ИПУ', (
      tester,
    ) async {
      await _pump(
        tester,
        size,
        _Meters((_) async => _empty),
        const CashierMetersCard(
          accountId: 7,
          initiallyExpanded: false,
          canWrite: true,
          canAddReadings: true,
        ),
      );
      expect(_help, findsNothing);
      expect(
        find.descendant(of: _create, matching: find.byIcon(Icons.add_rounded)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _create, matching: find.text('ИПУ')),
        findsOneWidget,
      );
      expect(find.textContaining('+ ИПУ'), findsNothing);
      await tester.tap(_create);
      await tester.pumpAndSettle();
      expect(find.text('Новый ИПУ · Л/С 107'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(_help, findsNothing);
      await tester.tap(_toggle);
      await tester.pumpAndSettle();
      expect(find.text('Как добавить ИПУ'), findsOneWidget);
      expect(find.textContaining('нет активных приборов'), findsOneWidget);
      expect(find.textContaining('не сбрасывается'), findsNothing);
      await _openHelp(tester, MeterHelpSection.meters);
      await tester.tap(_toggle);
      await tester.pumpAndSettle();
      expect(_help, findsNothing);
      expect(_create, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Права на показания и управление ИПУ независимы, чип раскрывает карточку',
    (tester) async {
      final trigger = ValueNotifier(0);
      final rights = ValueNotifier((false, true));
      addTearDown(trigger.dispose);
      addTearDown(rights.dispose);
      await _pump(
        tester,
        const Size(320, 568),
        _Meters((_) async => _active),
        ValueListenableBuilder(
          valueListenable: rights,
          builder: (_, value, _) => CashierMetersCard(
            accountId: 7,
            initiallyExpanded: false,
            expandTrigger: trigger,
            canWrite: value.$1,
            canAddReadings: value.$2,
          ),
        ),
      );
      trigger.value++;
      await tester.pumpAndSettle();
      expect(_create, findsNothing);
      expect(_manage, findsNothing);
      expect(_read, findsOneWidget);
      expect(find.text('Как внести показания'), findsOneWidget);
      expect(find.textContaining('не сбрасывается'), findsOneWidget);
      await _openHelp(tester, MeterHelpSection.readings);
      rights.value = (true, true);
      await tester.pumpAndSettle();
      expect(_create, findsOneWidget);
      expect(_manage, findsOneWidget);
      expect(_read, findsOneWidget);
      rights.value = (true, false);
      await tester.pumpAndSettle();
      expect(_manage, findsOneWidget);
      expect(_read, findsNothing);
      expect(find.textContaining('не сбрасывается'), findsNothing);
      expect(find.text('Счётчики и поверка'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'При ошибке загрузки доступны повтор и справка, без прав записи нет призыва добавить',
    (tester) async {
      var attempt = 0;
      await _pump(
        tester,
        const Size(390, 844),
        _Meters((_) async {
          if (++attempt == 1) throw const MeterApiError(message: 'Нет связи');
          return _empty;
        }),
        const CashierMetersCard(accountId: 7),
      );
      expect(find.text('Нет связи'), findsOneWidget);
      expect(_help, findsOneWidget);
      await tester.tap(find.text('Повторить'));
      await tester.pumpAndSettle();
      expect(find.text('Повторить'), findsNothing);
      expect(_create, findsNothing);
      expect(find.text('Как добавить ИПУ'), findsNothing);
      await _openHelp(tester, MeterHelpSection.meters);
    },
  );

  testWidgets(
    'При смене ЛС не видны старые данные и подсказки, при 403 карточка скрыта',
    (tester) async {
      final id = ValueNotifier(7);
      final pending = Completer<AccountMetersSummary>();
      addTearDown(id.dispose);
      await _pump(
        tester,
        const Size(390, 844),
        _Meters((accountId) async {
          if (accountId == 7) return _active;
          if (accountId == 8) return pending.future;
          final request = RequestOptions(path: '/meters/by-account/$accountId');
          throw DioException(
            requestOptions: request,
            response: Response<void>(requestOptions: request, statusCode: 403),
          );
        }),
        ValueListenableBuilder(
          valueListenable: id,
          builder: (_, value, _) =>
              CashierMetersCard(accountId: value, canAddReadings: true),
        ),
      );
      expect(_read, findsOneWidget);
      id.value = 8;
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
      expect(find.text('Как внести показания'), findsNothing);
      id.value = 9;
      await tester.pumpAndSettle();
      pending.complete(const AccountMetersSummary(accountId: 8, total: 0));
      await tester.pumpAndSettle();
      expect(_toggle, findsNothing);
      expect(_help, findsNothing);
      id.value = 7;
      await tester.pumpAndSettle();
      expect(_read, findsOneWidget);
    },
  );
}
