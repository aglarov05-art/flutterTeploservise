import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/accountant_help_screen.dart';
import 'package:teploservice_flutter/screens/billing_screen.dart';
import 'package:teploservice_flutter/screens/charge_preview_screen.dart';
import 'package:teploservice_flutter/screens/resource_rule_form.dart';
import 'package:teploservice_flutter/screens/resource_rules_screen.dart';
import 'package:teploservice_flutter/screens/tariffs_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/resource_billing_service.dart';

import 'offline/fake_adapter.dart';

class _Rights extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountCreate: true,
      PermissionKey.accountRead: true,
      PermissionKey.meterRead: true,
    },
  );
}

void main() {
  const tariffs = 'Тарифы, нормативы и режимы';
  const billing = 'Ежемесячное начисление, предпросмотр и разбор ошибок';
  const endpoint = '/api/v1/tariffs';
  for (final (screen, title, width) in const <(Widget, String, double)>[
    (TariffsScreen(), tariffs, 320),
    (ResourceRulesScreen(), tariffs, 1280),
    (ResourceRulesScreen(accountId: 8), tariffs, 375),
    (
      ResourceRuleForm(
        kind: 'tariff',
        services: basicBillingServices,
        history: [],
      ),
      tariffs,
      375,
    ),
    (BillingScreen(), billing, 390),
    (
      ChargePreviewScreen(
        selection: {'period_date': '2026-03-01'},
        scope: 'Все дома',
      ),
      billing,
      1280,
    ),
  ]) {
    testWidgets(
      'Инструкция без сети из ${screen.runtimeType} при ширине $width',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 760);
        addTearDown(tester.view.reset);
        final api = FakeAdapter()
          ..on(
            'GET',
            '/api/v1/extra-services/',
            (_) => const FakeReply(200, {'items': []}),
          )
          ..on('GET', '$endpoint/', (_) => const FakeReply(200, []))
          ..on(
            'GET',
            '$endpoint/billing-periods',
            (_) => const FakeReply(200, []),
          )
          ..on(
            'GET',
            '$endpoint/resource-rules',
            (_) => const FakeReply(200, []),
          )
          ..on(
            'GET',
            '$endpoint/breakdown',
            (_) => const FakeReply(200, {
              'period_date': null,
              'charge_breakdown': {},
            }),
          )
          ..on(
            'POST',
            '$endpoint/mass-charge/preview',
            (_) => FakeReply(200, {
              'revision': 'a' * 64,
              'total_exact': '0.00',
              'accounts_processed': 1,
              'charges_made': 1,
              'errors': [],
              'warnings': [],
              'lines': [],
              'groups': [],
            }),
          );
        final dio = fakeDio(api);
        addTearDown(dio.close);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              dioProvider.overrideWithValue(dio),
              isOfflineProvider.overrideWithValue(true),
              permissionStateProvider.overrideWith(_Rights.new),
            ],
            child: MaterialApp(
              home: const SizedBox.shrink(),
              initialRoute: '/entry',
              routes: {'/entry': (_) => screen},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (screen is ResourceRuleForm) {
          await tester.enterText(find.byKey(const ValueKey('rate')), '123,45');
          await tester.pumpAndSettle();
        }

        final help = find.byKey(const ValueKey('accountant_help_button'));
        expect(
          find.descendant(of: find.byType(AppBar), matching: help),
          findsOneWidget,
        );
        expect(find.byTooltip('Инструкция бухгалтера'), findsOneWidget);
        final initialCalls = List.of(api.calls);
        await tester.tap(help);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final guide = tester.widget<AccountantHelpScreen>(
          find.byType(AccountantHelpScreen),
        );
        expect(
          guide.initialTopic,
          title == tariffs ? AccountantTopic.tariffs : AccountantTopic.billing,
        );
        expect(find.text(title).hitTestable(), findsWidgets);
        expect(api.calls, initialCalls);

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(screen.runtimeType), findsOneWidget);
        if (screen is ResourceRuleForm) {
          expect(find.text('123,45'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
