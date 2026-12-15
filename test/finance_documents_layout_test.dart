import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/activity_monitor_screen.dart';
import 'package:teploservice_flutter/screens/audit_finance_screen.dart';
import 'package:teploservice_flutter/screens/off_balance_screen.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';
import 'package:teploservice_flutter/screens/receipt_diagnostics_screen.dart';
import 'package:teploservice_flutter/screens/receipt_reconcile_screen.dart';
import 'package:teploservice_flutter/services/action_log_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/ios_ui.dart' show IosStatusPill;

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountCreate: true,
      PermissionKey.dataImport: true,
      PermissionKey.dataExport: true,
      PermissionKey.savedLocationUpdate: true,
      PermissionKey.receiptReconcileRead: true,
      PermissionKey.receiptReconcileScan: true,
      PermissionKey.legalCaseRead: true,
    },
  );
}

class _Logs extends Fake implements ActionLogService {
  @override
  Future<void> requestFlush() async {}

  @override
  Future<List<ActionLogUser>> getActionLogUsers() async => [
    ActionLogUser(id: 1, username: 'operator', fullName: 'Оператор'),
  ];

  @override
  Future<List<ActionLogEntry>> getActionLogs({
    int limit = 50,
    int offset = 0,
    int? userId,
    String? entityType,
    String? actionType,
    DateTime? dateFrom,
    DateTime? dateTo,
    String? search,
  }) async => [
    ActionLogEntry.fromJson({
      'id': 42,
      'user_id': 1,
      'action_type': 'update',
      'entity_type': 'payment_document',
      'timestamp': '2026-12-04T11:37:00',
    }),
  ];
}

const _name = 'Александрова Александра Александровна';
const _address = 'ул. Длинное название улицы, д. 123, корп. 4, кв. 567Б';
const _doc = {
  'id': 12,
  'account_id': 7,
  'account_number': '123456789012',
  'address': _address,
  'fio': _name,
  'total_debt_end': 12345678.91,
  'period_date': '2026-12-01',
  'last_payment_date': '2026-12-04',
};
const _small = Size(320, 568);
const _short = Size(568, 300);

Future<void> _open(
  WidgetTester tester,
  Widget screen,
  Size size, {
  bool paged = false,
  double charged = 0,
  double paid = 0,
  double debt = 12345678.91,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final dio = Dio();
  addTearDown(dio.close);
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        final Object data = switch (options.path) {
          '/payment-documents/statistics' => {
            'total_charged': charged,
            'total_paid': paid,
            'total_debt': debt,
          },
          '/payment-documents/' => {
            'total': paged ? 14320 : 1,
            'items': paged
                ? [
                    for (var i = 1; i <= 100; i++) {..._doc, 'id': i},
                  ]
                : [
                    {
                      ..._doc,
                      'total_charged': charged,
                      'total_paid': paid,
                      'total_debt_end': debt,
                    },
                  ],
          },
          '/activity-monitor/' => {
            'summary': {'total_accounts': 1, 'irregular_count': 1},
            'categories': {
              'irregular': [
                {..._doc, 'current_debt': -12345678.91},
              ],
            },
          },
          '/locations/off-balance/summary' => {
            'gross_debt': 12345678.91,
            'total_overpayment': 8765432.19,
            'houses': [
              {
                'id': 15,
                'name': 'Длинное название улицы, д. 123, корп. 4',
                'gross_debt': 24681357.99,
                'accounts_count': 12345,
                'debtors_count': 9876,
              },
            ],
          },
          '/receipt-reconcile/diagnostics' => {
            'total_all_anomalies': 1,
            'summary': {'period_shift_import': 1},
            'items': [
              {
                ..._doc,
                'anomaly_type': 'period_shift_import',
                'label': 'Сдвиг периода импорта',
                'severity': 'high',
                'location_id': 1,
                'location_name': 'Мира, 20',
              },
            ],
          },
          '/receipt-reconcile/items' => {'items': [], 'total': 0},
          _ => [],
        };
        handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200),
        );
      },
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        permissionStateProvider.overrideWith(_Permissions.new),
        actionLogServiceProvider.overrideWithValue(_Logs()),
        outboxSummaryProvider.overrideWith(
          (_) => Stream.value(const OutboxSummary()),
        ),
        outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
        outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
        serverReachabilityProvider.overrideWith(
          () => ServerReachabilityNotifier(() async => true),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: const SizedBox.shrink(),
        initialRoute: '/screen',
        routes: {'/screen': (_) => screen},
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

void _complete(WidgetTester tester, String label) {
  final text = find.text(label);
  expect(text, findsOneWidget);
  expect(
    tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
    isFalse,
    reason: label,
  );
}

Finder _debtPill(String amount) => find.descendant(
  of: find.byType(IosStatusPill),
  matching: find.text(amount),
);

void _completeDebt(WidgetTester tester, String amount) {
  final text = _debtPill(amount);
  expect(text, findsOneWidget);
  expect(tester.renderObject<RenderParagraph>(text).didExceedMaxLines, isFalse);
}

void main() {
  for (final (charged, paid, debt, c, p, d) in [
    (200.0, 50.25, 149.75, '200,00 ₽', '50,25 ₽', '149,75 ₽'),
    (0.25, 0.26, -0.01, '0,25 ₽', '0,26 ₽', '−0,01 ₽'),
    (
      12345678.91,
      9876543.21,
      2469135.70,
      '12 345 678,91 ₽',
      '9 876 543,21 ₽',
      '2 469 135,70 ₽',
    ),
  ]) {
    testWidgets('ПД — точные копейки в сводке и строке, сальдо $d', (t) async {
      await _open(
        t,
        const PaymentDocumentsScreen(),
        _small,
        charged: charged,
        paid: paid,
        debt: debt,
      );
      final filter = find.text(debt > 0 ? 'Должники' : 'Переплата');
      await t.ensureVisible(filter);
      await t.pumpAndSettle();
      await t.tap(filter);
      await t.pumpAndSettle();
      expect(
        t
            .widget<FilterChip>(
              find.ancestor(of: filter, matching: find.byType(FilterChip)),
            )
            .selected,
        isTrue,
      );
      for (final width in [320.0, 960.0]) {
        t.view.physicalSize = Size(width, width == 320 ? 568 : 900);
        await t.pumpAndSettle();
        _complete(t, c);
        _complete(t, p);
        _complete(t, 'Начисл.: $c');
        _complete(t, 'Оплач.: $p');
        expect(find.text(d), findsNWidgets(2));
        for (final text in t.renderObjectList<RenderParagraph>(find.text(d))) {
          expect(text.didExceedMaxLines, isFalse);
        }
        _completeDebt(t, d);
        expect(t.takeException(), isNull);
      }
    });
  }

  testWidgets('ПД — меню и реквизиты при узкой ширине и по обе стороны 900', (
    tester,
  ) async {
    await _open(tester, const PaymentDocumentsScreen(), _small);
    _complete(tester, 'Платежные документы');
    _complete(tester, _name);
    _completeDebt(tester, '12 345 678,91 ₽');
    expect(find.textContaining('кв. 567Б'), findsOneWidget);
    expect(find.textContaining('ЛС 123456789012'), findsOneWidget);
    for (final width in [320.0, 360.0, 899.0, 900.0]) {
      tester.view.physicalSize = Size(width, 740);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Ещё'));
      await tester.pumpAndSettle();
      expect(find.text('Сверка по чекам').hitTestable(), findsOneWidget);
      expect(find.text('Диагностика').hitTestable(), findsOneWidget);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('Ещё'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Диагностика'));
    await tester.pumpAndSettle();
    expect(find.byType(ReceiptDiagnosticsScreen), findsOneWidget);
  });

  testWidgets(
    'ПД — длинный счётчик оставляет место обмену и поиск сохраняет фокус',
    (tester) async {
      await _open(tester, const PaymentDocumentsScreen(), _small, paged: true);
      final count = find.byKey(const Key('payment_docs_count_text'));
      final exchange = find.byKey(const Key('payment_docs_gis_import_btn'));
      expect(
        tester.getBottomLeft(count).dy,
        lessThanOrEqualTo(tester.getTopLeft(exchange).dy),
      );
      await tester.enterText(find.byType(TextField), '123');
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('ПД — прокрутка по итогам открывает запись целиком в 568×300', (
    tester,
  ) async {
    await _open(tester, const PaymentDocumentsScreen(), _short);
    await tester.drag(find.text('Долг').first, const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(find.text(_name).hitTestable(), findsOneWidget);
    expect(_debtPill('12 345 678,91 ₽').hitTestable(), findsOneWidget);
    expect(find.text('Опл. 04.12.2026').hitTestable(), findsOneWidget);
  });

  testWidgets('Нерегулярные — переход с пустой вкладки и доступ к списку', (
    tester,
  ) async {
    await _open(tester, const ActivityMonitorScreen(), _short);
    await tester.tap(find.widgetWithText(Tab, 'Нерегулярные'));
    await tester.pumpAndSettle();
    expect(find.text(_name).hitTestable(), findsOneWidget);
    await tester.tap(find.text('Всего 1'));
    await tester.pumpAndSettle();
    await tester.drag(find.text('Всего'), const Offset(0, -235));
    await tester.pumpAndSettle();
    expect(find.text(_name).hitTestable(), findsOneWidget);
    tester.view.physicalSize = _small;
    await tester.pumpAndSettle();
    _complete(tester, 'Монитор активности');
    await tester.tap(find.byTooltip('Все категории'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckedPopupMenuItem<int>), findsNWidgets(6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Аудит — дата целиком и все фильтры без прокрутки вбок', (
    tester,
  ) async {
    await _open(tester, const AuditFinanceScreen(), _small);
    for (final width in [320.0, 360.0]) {
      tester.view.physicalSize = Size(width, 568);
      await tester.pumpAndSettle();
      final date = find.text('04.12.26 11:37');
      final badge = find.text('Платёжный документ');
      expect(
        tester.getTopLeft(date).dy,
        greaterThan(tester.getBottomLeft(badge).dy),
      );
      expect(tester.getTopRight(date).dx, lessThan(width - 40));
      expect(
        find.byType(DropdownButtonHideUnderline).hitTestable(),
        findsNWidgets(4),
      );
    }
  });

  testWidgets('Снятые с баланса — все суммы и вкладки доступны на телефоне', (
    tester,
  ) async {
    await _open(tester, const OffBalanceScreen(), _small);
    for (final label in [
      'Снятые с баланса',
      'Лицевых счетов',
      'Остаток долга',
      'Переплата',
      '12 345 678,91 ₽',
      '8 765 432,19 ₽',
    ]) {
      _complete(tester, label);
    }
    for (final (tab, label) in [
      ('houses', 'Дома'),
      ('accounts', 'Лицевые счета'),
      ('documents', 'Платёжные документы'),
    ]) {
      final title = find.descendant(
        of: find.byKey(Key('off_balance_tab_$tab')),
        matching: find.textContaining(label),
      );
      expect(title.hitTestable(), findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(title).didExceedMaxLines,
        isFalse,
      );
      expect(tester.getRect(title).right, lessThanOrEqualTo(_small.width));
    }
    final houseLink = find.widgetWithText(
      OutlinedButton,
      'Платёжные документы',
    );
    await tester.ensureVisible(houseLink);
    await tester.pumpAndSettle();
    await tester.tap(houseLink);
    await tester.pumpAndSettle();
    expect(find.text('С долгом'), findsOneWidget);
    expect(find.text('долг · 12 345 678,91 ₽'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Сверка — краткие вкладки и выбор статуса в истории', (
    tester,
  ) async {
    await _open(tester, const ReceiptReconcileScreen(), _small);
    _complete(tester, 'Новая сверка');
    await tester.tap(find.text('История'));
    await tester.pumpAndSettle();
    expect(find.textContaining('№ извещения'), findsOneWidget);
    expect(
      find.byKey(const Key('reconcile_status_menu')).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('reconcile_status_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Готов').last);
    await tester.pumpAndSettle();
    expect(find.text('Готов').hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const Key('reconcile_status_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Все статусы (0)').last);
    await tester.pumpAndSettle();
    expect(find.text('Все статусы (0)').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Диагностика — первый результат сразу виден при ширине 320', (
    tester,
  ) async {
    await _open(tester, const ReceiptDiagnosticsScreen(), _small);
    expect(find.text('Сдвиг периода импорта').hitTestable(), findsOneWidget);
    expect(find.text('Проверено ЛС'), findsNothing);
    await tester.tap(find.byKey(const Key('diag_category_menu')));
    await tester.pumpAndSettle();
    expect(find.text('Формула сальдо (0)'), findsNothing);
    await tester.tap(find.text('Сдвиг периода (1)').last);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Для проверки'));
    await tester.pumpAndSettle();
    expect(find.text('Проверено ЛС'), findsOneWidget);
  });
}
