import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/account_details_screen.dart';
import 'package:teploservice_flutter/screens/account_form_screen.dart';
import 'package:teploservice_flutter/screens/accountant_help_screen.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountRead: true,
      PermissionKey.accountCreate: true,
      PermissionKey.accountUpdate: true,
    },
  );
}

Future<void> _openHelp(
  WidgetTester tester,
  Widget entry, {
  double width = 320,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 800);
  addTearDown(tester.view.reset);
  final requests = <String>[];
  final dio = Dio();
  addTearDown(dio.close);
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (request, handler) {
        requests.add(request.path);
        final data = switch (request.path) {
          '/payment-documents/77/details' => {
            'id': 77,
            'period_date': '2026-01-01',
            'account_id': 7,
            'account_number': '007',
            'services': [
              {
                'key': 'heating',
                'label': 'Отопление',
                'charged': 100,
                'debt_end': 100,
              },
            ],
            'totals': {'charged': 100, 'debt_end': 100},
          },
          '/accounts/7/phones' || '/extra-services/accounts/7' => {'items': []},
          _ => [],
        };
        handler.resolve(
          Response(requestOptions: request, data: data, statusCode: 200),
        );
      },
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(true),
        permissionStateProvider.overrideWith(_Permissions.new),
        outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
        outboxSummaryProvider.overrideWith(
          (_) => Stream.value(const OutboxSummary(pending: 12)),
        ),
        outboxDocItemsProvider(77).overrideWith((_) => Stream.value(const [])),
      ],
      child: const MaterialApp(home: SizedBox.shrink()),
    ),
  );
  // Реальный переход оставляет кнопку возврата в шапке узкого экрана.
  tester
      .state<NavigatorState>(find.byType(Navigator))
      .push(MaterialPageRoute<void>(builder: (_) => entry));
  await tester.pumpAndSettle();
  final button = find.byKey(const ValueKey('accountant_help_button'));
  expect(find.byTooltip('Инструкция бухгалтера'), findsOneWidget);
  expect(button.hitTestable(), findsOneWidget);
  expect(tester.takeException(), isNull);
  final count = requests.length;
  await tester.tap(button);
  await tester.pumpAndSettle();
  final help = tester.widget<AccountantHelpScreen>(
    find.byType(AccountantHelpScreen),
  );
  expect(help.initialTopic, AccountantTopic.account);
  expect(
    find.text(
      'Режим расчёта жильца, пересчёт в кассе, зачёт среднего и авансы',
    ),
    findsWidgets,
  );
  expect(tester.takeException(), isNull);
  await tester.pageBack();
  await tester.pumpAndSettle();
  expect(requests, hasLength(count));
  expect(find.byType(entry.runtimeType), findsOneWidget);
  expect(button.hitTestable(), findsOneWidget);
}

void main() {
  testWidgets('Сведения ГИС по ЛС открывают раздел расчёта без сети', (
    tester,
  ) async {
    await _openHelp(
      tester,
      const AccountDetailsScreen(
        accountId: 7,
        accountTitle: 'ЛС 007 · ул. Советская, д. 10, кв. 8',
      ),
    );
    expect(find.text('Режимы и расчёт начислений'), findsOneWidget);
  });

  testWidgets('Инструкция доступна при создании лицевого счёта', (
    tester,
  ) async {
    await _openHelp(tester, const AccountFormScreen(locationId: 1));
    expect(find.text('Новый лицевой счёт'), findsOneWidget);
  });

  testWidgets('Редактирование ЛС сохраняет кнопку записи рядом с инструкцией', (
    tester,
  ) async {
    await _openHelp(
      tester,
      AccountFormScreen(
        locationId: 1,
        account: AccountResponse(
          id: 7,
          accountNumber: '007',
          createdAt: '2026-01-01T00:00:00Z',
        ),
      ),
    );
    expect(
      find
          .descendant(of: find.byType(AppBar), matching: find.text('Сохранить'))
          .hitTestable(),
      findsOneWidget,
    );
  });

  for (final width in [320.0, 1280.0]) {
    testWidgets('Касса при ширине $width сохраняет обе инструкции и очередь', (
      tester,
    ) async {
      await _openHelp(
        tester,
        const CashierDetailScreen(docId: 77),
        width: width,
      );
      expect(find.text('Очередь: 12').hitTestable(), findsOneWidget);
      expect(find.byType(BackButton).hitTestable(), findsOneWidget);
      if (width < 720) {
        expect(
          find.byKey(const Key('cashier_mobile_bottom_bar')),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip('Ещё'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Инструкция'));
      } else {
        expect(find.byKey(const Key('cashier_split_view')), findsOneWidget);
        await tester.tap(find.byTooltip('Инструкция'));
      }
      await tester.pumpAndSettle();
      expect(find.text('Инструкция кассира'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
