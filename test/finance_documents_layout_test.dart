import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/accountant_help_screen.dart';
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
import 'package:teploservice_flutter/widgets/money_label.dart';
import 'package:teploservice_flutter/widgets/ios_ui.dart' show IosStatusPill;
import 'package:teploservice_flutter/widgets/payment_document_actions.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountRead: true,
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

class _DocumentsOnly extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {PermissionKey.accountRead: true},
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
                {
                  ..._doc,
                  'current_debt': -12345678.91,
                  'total_periods': 5,
                  'paid_periods': 2,
                  'pay_ratio': 40.0,
                },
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
  matching: find.text(amount.replaceAll(' ', '\u00A0')),
);

void _completeDebt(WidgetTester tester, String amount) {
  final text = _debtPill(amount);
  expect(text, findsOneWidget);
  expect(tester.renderObject<RenderParagraph>(text).didExceedMaxLines, isFalse);
}

Finder _metric(String caption, String amount) => find.descendant(
  of: find.ancestor(of: find.text(caption), matching: find.byType(MoneyLabel)),
  matching: find.text(amount),
);

void main() {
  testWidgets('ПД — в карточке начислено 3 366,80 ₽ и оплачено 0,00 ₽', (
    tester,
  ) async {
    await _open(
      tester,
      const PaymentDocumentsScreen(),
      const Size(420, 915),
      charged: 3366.80,
      paid: 0.00,
      debt: 17658.60,
    );
    for (final size in const [
      Size(420, 915),
      Size(320, 640),
      Size(500, 800),
      Size(900, 900),
      Size(960, 900),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      _completeDebt(tester, '17 658,60 ₽');
      for (final (label, amount) in [
        ('Начислено:', '3\u00A0366,80\u00A0₽'),
        ('Оплачено:', '0,00\u00A0₽'),
      ]) {
        final metric = _metric(label, amount);
        expect(metric.hitTestable(), findsOneWidget, reason: '$size $label');
        final text = tester.renderObject<RenderParagraph>(metric);
        expect(text.text.toPlainText(), amount);
        expect(text.didExceedMaxLines, isFalse);
      }
      expect(tester.takeException(), isNull);
    }
  });

  for (final (charged, paid, debt, c, p, d) in [
    (200.0, 50.25, 149.75, '200,00\u00A0₽', '50,25\u00A0₽', '149,75\u00A0₽'),
    (0.25, 0.26, -0.01, '0,25\u00A0₽', '0,26\u00A0₽', '−0,01\u00A0₽'),
    (
      12345678.91,
      9876543.21,
      2469135.70,
      '12\u00A0345\u00A0678,91\u00A0₽',
      '9\u00A0876\u00A0543,21\u00A0₽',
      '2\u00A0469\u00A0135,70\u00A0₽',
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
        for (final (label, amount) in [
          ('Начислено:', c),
          ('Оплачено:', p),
          if (width > 900) ...[
            ('На начало:', '0,00\u00A0₽'),
            ('Перерасчёт:', '0,00\u00A0₽'),
          ],
        ]) {
          final metric = _metric(label, amount);
          expect(metric, findsOneWidget);
          expect(
            t.renderObject<RenderParagraph>(metric).didExceedMaxLines,
            isFalse,
          );
        }
        for (final amount in [c, p]) {
          expect(find.text(amount), findsNWidgets(2));
          for (final text in t.renderObjectList<RenderParagraph>(
            find.text(amount),
          )) {
            expect(text.didExceedMaxLines, isFalse);
          }
        }
        expect(find.text(d), findsNWidgets(2));
        for (final text in t.renderObjectList<RenderParagraph>(find.text(d))) {
          expect(text.didExceedMaxLines, isFalse);
        }
        _completeDebt(t, d);
        expect(t.takeException(), isNull);
      }
    });
  }

  test('Доступ к меню ПД для сканирования, чтения и финансовых отчётов', () {
    for (final permission in [
      PermissionKey.receiptReconcileScan,
      PermissionKey.receiptReconcileRead,
      PermissionKey.reportRead,
      PermissionKey.analyticsRead,
      PermissionKey.accountRead,
      PermissionKey.dataImport,
    ]) {
      final perms = PermissionSnapshot(
        isLoaded: true,
        permissions: {permission: true},
      );
      final actions = documentActions(
        perms,
        mobile: true,
      ).values.expand((g) => g);
      expect(
        actions.contains(DocumentAction.reconcile),
        [
          PermissionKey.receiptReconcileScan,
          PermissionKey.receiptReconcileRead,
        ].contains(permission),
      );
      expect(
        actions.contains(DocumentAction.diagnostics),
        permission == PermissionKey.receiptReconcileRead,
      );
      expect(
        actions.contains(DocumentAction.export),
        [
          PermissionKey.reportRead,
          PermissionKey.analyticsRead,
          PermissionKey.accountRead,
        ].contains(permission),
      );
      for (final item in [
        ...documentExports.values.expand((g) => g),
        ...baosnaFormats.values.first,
      ]) {
        expect(item.allowed(perms), actions.contains(DocumentAction.export));
      }
    }
  });

  testWidgets(
    'ПД — у действий общая ось, справка бухгалтера открывается из панели',
    (t) async {
      await _open(t, const PaymentDocumentsScreen(), const Size(420, 915));
      expect(find.byTooltip('Обновить'), findsOneWidget);
      await t.tap(find.byTooltip('Ещё'));
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      final sheet = find.byKey(const Key('payment_docs_action_sheet'));
      expect(t.getSize(sheet).height, lessThan(915 * .85));
      expect(
        t
            .widgetList<ModalBarrier>(find.byType(ModalBarrier))
            .any(
              (barrier) => barrier.dismissible && (barrier.color?.a ?? 0) > .3,
            ),
        isTrue,
      );
      final left = t.getTopLeft(find.text('Сверка по чекам')).dx;
      for (final action in [
        DocumentAction.reconcile,
        DocumentAction.diagnostics,
        DocumentAction.offBalance,
        DocumentAction.cashier,
        DocumentAction.accountant,
        DocumentAction.export,
      ]) {
        expect(
          find.descendant(of: sheet, matching: find.byIcon(action.icon)),
          findsOneWidget,
        );
        expect(t.getTopLeft(find.text(action.label)).dx, left);
      }
      expect(find.text('Excel (.xlsx)'), findsNothing);
      expect(find.textContaining('БАОСНА'), findsNothing);
      await t.tap(find.text('Инструкция бухгалтера'));
      await t.pumpAndSettle();
      expect(find.byType(AccountantHelpScreen), findsOneWidget);
      expect(
        t
            .widget<AccountantHelpScreen>(find.byType(AccountantHelpScreen))
            .initialTopic,
        AccountantTopic.account,
      );
      expect(find.byType(BottomSheet), findsNothing);
    },
  );

  for (final size in [_small, _short, const Size(720, 780)]) {
    testWidgets('ПД — выбор экспорта и БАОСНА, крупный шрифт при $size', (
      t,
    ) async {
      await _open(t, const PaymentDocumentsScreen(), size);
      t.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpAndSettle();
      Future<void> tap(Finder item) async {
        await t.ensureVisible(item);
        await t.pumpAndSettle();
        await t.tap(item);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }

      if (size.width < 720) {
        await tap(find.byTooltip('Ещё'));
        expect(find.text('PDF таблица'), findsNothing);
        await tap(find.text('Экспорт'));
      } else {
        await tap(find.byTooltip('Экспорт'));
      }
      for (final label in [
        'Таблицы',
        'Excel (.xlsx)',
        'PDF таблица',
        'Взыскание и суд',
        'Досудебное (личное)',
        'Досудебное (общее)',
        'Заявление на судебный приказ (DOCX)',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('БАОСНА (JSON)'), findsNothing);
      expect(find.text('XML / JSON / XLS'), findsOneWidget);
      await tap(find.text('Экспорт БАОСНА'));
      for (final format in ['XML', 'JSON', 'XLS']) {
        final row = find.text('БАОСНА ($format)');
        await t.ensureVisible(row);
        await t.pumpAndSettle();
        expect(row.hitTestable(), findsOneWidget);
      }
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byType(PaymentDocumentsScreen), findsOneWidget);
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
    for (final width in [320.0, 360.0, 719.0, 720.0, 899.0, 900.0]) {
      tester.view.physicalSize = Size(width, 740);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Ещё'));
      await tester.pumpAndSettle();
      expect(
        find.byType(BottomSheet),
        width < 720 ? findsOneWidget : findsNothing,
      );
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

  testWidgets('ПД — длинный счётчик рядом с ГИС и поиск сохраняет фокус', (
    tester,
  ) async {
    await _open(tester, const PaymentDocumentsScreen(), _small, paged: true);
    final count = find.byKey(const Key('payment_docs_count_text'));
    final exchange = find.byKey(const Key('payment_docs_gis_import_btn'));
    final sort = find.byKey(const Key('payment_docs_sort_dropdown'));
    for (final width in [820.0, 420.0, 320.0]) {
      tester.view.physicalSize = Size(width, 568);
      await tester.pumpAndSettle();
      _complete(tester, 'Показано 100 из 14320 док.');
      expect(
        tester.getCenter(count).dy,
        closeTo(tester.getCenter(exchange).dy, 1),
      );
      expect(tester.getRect(count).overlaps(tester.getRect(exchange)), isFalse);
      if (width >= 820) {
        expect(
          tester.getCenter(sort).dy,
          closeTo(tester.getCenter(count).dy, 1),
        );
      } else {
        final gap =
            tester.getTopLeft(find.text('Сортировка')).dy -
            tester.getBottomLeft(count).dy;
        expect(gap, inInclusiveRange(0, 20));
      }
    }
    await tester.enterText(find.byType(TextField), '123');
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('ПД — без прав на обмен счётчик и сортировка в одном ряду', (
    tester,
  ) async {
    await _open(
      tester,
      ProviderScope(
        overrides: [permissionStateProvider.overrideWith(_DocumentsOnly.new)],
        child: const PaymentDocumentsScreen(),
      ),
      _small,
      paged: true,
    );
    final count = find.byKey(const Key('payment_docs_count_text'));
    final sort = find.byKey(const Key('payment_docs_sort_dropdown'));
    final order = find.byKey(const Key('payment_docs_sort_order_btn'));
    expect(find.byKey(const Key('payment_docs_gis_import_btn')), findsNothing);
    expect(find.byKey(const Key('payment_docs_gis_export_btn')), findsNothing);
    expect(find.byTooltip('Сортировка'), findsOneWidget);
    expect(tester.getCenter(sort).dy, closeTo(tester.getCenter(count).dy, 1));
    await tester.tap(sort);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Последние оплаты').last);
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<String>>(sort).value, 'last_payment');
    expect(tester.getCenter(order).dy, closeTo(tester.getCenter(count).dy, 1));
    expect(find.byTooltip('По убыванию'), findsOneWidget);
    await tester.tap(order);
    await tester.pumpAndSettle();
    expect(find.byTooltip('По возрастанию'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ПД — края фильтров затухают только со стороны скрытых кнопок', (
    tester,
  ) async {
    await _open(tester, const PaymentDocumentsScreen(), _small);
    final edges = find.byKey(const Key('payment_docs_filter_edges'));
    final size = tester.getSize(edges);
    void paintEdges(Canvas canvas) => tester
        .widget<CustomPaint>(edges)
        .foregroundPainter!
        .paint(canvas, tester.getSize(edges));

    expect(paintEdges, paintsExactlyCountTimes(#drawRect, 1));
    expect(
      paintEdges,
      paints..rect(rect: Rect.fromLTWH(size.width - 24, 0, 24, size.height)),
    );
    await tester.drag(edges, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(paintEdges, paintsExactlyCountTimes(#drawRect, 2));
    await tester.drag(edges, const Offset(-1400, 0));
    await tester.pumpAndSettle();
    expect(find.text('Сумма долга').hitTestable(), findsOneWidget);
    expect(paintEdges, paintsExactlyCountTimes(#drawRect, 1));
    expect(
      paintEdges,
      paints..rect(rect: Rect.fromLTWH(0, 0, 24, size.height)),
    );
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    expect(paintEdges, paintsNothing);
    expect(tester.takeException(), isNull);
  });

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

  testWidgets('Монитор — выбор в единой сетке и доступ к списку при повороте', (
    tester,
  ) async {
    await _open(tester, const ActivityMonitorScreen(), _short);
    expect(find.text('Нет записей'), findsOneWidget);
    expect(find.byType(TabBar), findsNothing);
    expect(find.byTooltip('Все категории'), findsNothing);
    final tiles = [
      for (final id in [
        'chronic',
        'irregular',
        'stable',
        'promised',
        'legal_in_work',
        'court_decision',
      ])
        find.byKey(ValueKey('kpi_$id')),
    ];
    void checkGrid(int columns) {
      final rects = tiles.map(tester.getRect).toList();
      expect(rects.map((r) => r.left).toSet().length, columns);
      expect(rects.map((r) => r.top).toSet().length, 6 ~/ columns);
      for (final rect in rects) {
        expect(rect.width, closeTo(rects.first.width, 0.1));
        expect(rect.height, rects.first.height);
        expect(rect.height, greaterThanOrEqualTo(44));
      }
      _complete(tester, 'Нерегулярные');
    }

    checkGrid(3);
    await tester.tap(find.text('Нерегулярные'));
    await tester.pumpAndSettle();
    expect(find.text(_name).hitTestable(), findsOneWidget);
    await tester.drag(find.text('Нерегулярные'), const Offset(0, -235));
    await tester.pumpAndSettle();
    expect(find.text(_name).hitTestable(), findsOneWidget);
    tester.view.physicalSize = _small;
    await tester.pumpAndSettle();
    _complete(tester, 'Монитор активности');
    await tester.ensureVisible(tiles.first);
    await tester.pumpAndSettle();
    checkGrid(2);
    for (final tile in tiles) {
      expect(tile.hitTestable(), findsOneWidget);
    }
    _complete(tester, 'С оплатой 2 из 5 мес.');
    expect(find.text('2/5'), findsNothing);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.4,
    );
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
