import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_receipt_dialog.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/print_service.dart';
import 'package:teploservice_flutter/services/receipt_pdf_generator.dart';
import 'package:teploservice_flutter/utils/error_message_mapper.dart';
import 'package:teploservice_flutter/utils/web_print.dart';

class _ReceiptsMockAdapter implements HttpClientAdapter {
  final Map<String, dynamic Function(RequestOptions)> handlers = {};
  final List<String> calls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add('${options.method} ${options.path}');
    final fn = handlers['${options.method} ${options.path}'];
    if (fn == null) {
      return ResponseBody.fromString(
        jsonEncode({'detail': 'not found'}),
        404,
        headers: {
          Headers.contentTypeHeader: ['application/json']
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode(fn(options)),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json']
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

ReceiptDataModel _sampleReceipt({bool offline = false}) => ReceiptDataModel(
      docId: 42,
      receiptScope: 'operation',
      receiptNumber: 'Ч-42-901',
      txGroupId: 'grp-901',
      paymentDate: '2026-10-20',
      cashierName: 'Иванов И.И.',
      accountNumber: '100-42',
      fio: 'Сидоров Сергей Сергеевич',
      address: 'г. Махачкала, ул. Мира, д. 5, кв. 12',
      periodDate: '2026-10-01',
      periodLabel: 'Октябрь 2026',
      services: const [
        ReceiptServiceLine(
          key: 'maintenance',
          label: 'Техобслуживание',
          debtStart: 1200.0,
          charged: 1800.0,
          paid: 3500.0,
          debtEnd: -500.0,
        ),
      ],
      totalDebtStart: 1200.0,
      totalPaid: 3500.0,
      totalCharged: 1800.0,
      totalDebt: 0.0,
      overpayment: 500.0,
      penaltiesTotal: 45.0,
      paidMonthsBreakdown: const [
        PaidMonthBreakdown(
          periodDate: '2026-09-01',
          periodLabel: 'Сентябрь 2026',
          shortLabel: 'Сен 2026',
          amount: 1200.0,
          status: 'closed',
        ),
        PaidMonthBreakdown(
          periodDate: '2026-10-01',
          periodLabel: 'Октябрь 2026',
          shortLabel: 'Окт 2026',
          amount: 1800.0,
          status: 'closed',
        ),
      ],
      advanceBreakdown: const AdvanceBreakdown(
        amount: 500.0,
        monthlyCharge: 1800.0,
        fullMonthsCount: 0,
        remainder: 500.0,
        targetPeriodDate: '2026-11-01',
        targetPeriodLabel: 'Ноябрь 2026',
        monthsLabel: 'Ноябрь 2026 (частично)',
        text: 'Переплата в счёт Ноябрь 2026 (частично): 500,00 ₽',
      ),
      balanceAfterPayment: const BalanceAfterPayment(
        debtBefore: 3000.0,
        paidAmount: 3500.0,
        balanceAfter: -500.0,
        status: 'overpaid',
        label: 'Переплата (аванс) после оплаты: 500,00 ₽',
      ),
      paymentPeriodLines: const [],
      recalcLines: const [],
      debtPeriodLabel: '',
      qrString: null,
      qrBytesBase64: null,
      qrAmount: 0.0,
      org: const {
        'name': 'ООО УК "Тест"',
        'inn': '0571012345',
        'bik': '044525225',
        'account_number': '40702810100000012345',
      },
      isOfflinePending: offline,
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('ReceiptPdfGenerator generates valid PDF bytes for all 7 layouts and sectors', () async {
    final fontBytes = File('assets/fonts/Roboto-Regular.ttf').readAsBytesSync();
    final cyrillicFont = pw.Font.ttf(fontBytes.buffer.asByteData());
    final data = _sampleReceipt();
    for (final layout in ReceiptPrintLayout.values) {
      for (var sector = 1; sector <= layout.maxSectors; sector++) {
        final bytes = await ReceiptPdfGenerator.generate(
          data: data,
          layout: layout,
          sector: sector,
          cutLines: true,
          overrideFont: cyrillicFont,
        );
        expect(bytes.length, greaterThan(400), reason: '${layout.code} sector=$sector');
        expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      }
    }
  });

  testWidgets('CashierReceiptDialog shows paid months, advance breakdown, 7 layouts & sector selector',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: CashierReceiptDialog(
            docId: 42,
            preloadedData: _sampleReceipt(),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // Видны оплаченные месяцы, переплата/аванс и итоговое сальдо.
    expect(find.byKey(const Key('receipt_breakdown_card')), findsOneWidget);
    expect(find.textContaining('Сентябрь 2026: 1 200,00 ₽'), findsOneWidget);
    expect(find.byKey(const Key('receipt_advance_box')), findsOneWidget);
    expect(find.byKey(const Key('receipt_balance_after_text')), findsOneWidget);

    // Все 7 шаблонов присутствуют.
    for (final layout in ReceiptPrintLayout.values) {
      expect(find.byKey(Key('receipt_layout_${layout.code}')), findsOneWidget);
    }

    // По умолчанию a4_quarter -> видны 4 сектора, переключение на сектор 3 работает!
    final tile3 = find.byKey(const Key('receipt_sector_tile_3'));
    expect(tile3, findsOneWidget);
    await tester.ensureVisible(tile3);
    await tester.pumpAndSettle();
    await tester.tap(tile3);
    await tester.pumpAndSettle();
    expect(find.text('Сектор 3 из 4'), findsOneWidget);
  });

  testWidgets('ReceiptGenerationScreen Desktop Split View: N-up 1/2/4/6/8 & paper usage summary',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final adapter = _ReceiptsMockAdapter();
    adapter.handlers['GET /locations/'] = (_) => [
          {'id': 10, 'name': 'ул. Ленина, д. 1', 'address': 'ул. Ленина, д. 1'},
        ];
    adapter.handlers['GET /payment-documents/periods'] = (_) => ['2026-10-01'];
    adapter.handlers['GET /org-requisites/'] = (_) => [
          {'id': 1, 'org_name': 'ООО УК Тест', 'is_default': 1},
        ];
    adapter.handlers['GET /receipts/templates'] = (_) => [
          {'key': 'standard', 'label': 'Стандартная', 'description': 'Полная'},
          {'key': 'compact', 'label': 'Компактная', 'description': 'N-up'},
        ];
    adapter.handlers['GET /receipts/stats'] = (_) => {
          'total_accounts': 10,
          'with_debt': 9,
          'without_debt': 1,
          'total_debt': 12500.0,
        };
    adapter.handlers['GET /receipts/batch-data'] = (req) {
      final perPage = int.tryParse('${req.queryParameters['per_page'] ?? 4}') ?? 4;
      final items = List.generate(
        10,
        (i) => {
          'doc_id': 100 + i,
          'account_id': 10 + i,
          'account_number': 'LS-${i + 1}',
          'apartment': '${i + 1}',
          'fio': 'Абонент ${i + 1}',
          'address': 'ул. Ленина, д. 1, кв. ${i + 1}',
          'period_label': 'Октябрь 2026',
          'total_debt': 1000.0,
          'overpayment': 0.0,
          'penalties_total': 0.0,
          'services': [
            {'key': 'maintenance', 'label': 'ТО', 'debt_end': 1000.0},
          ],
          'qr_string': 'ST00011|Name=Test|Sum=100000',
        },
      );
      return {
        'org': {'name': 'ООО УК Тест'},
        'qr_valid': true,
        'qr_ready': true,
        'per_page': perPage,
        'total_receipts': items.length,
        'total_pages': (items.length / perPage).ceil(),
        'items': items,
      };
    };

    final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
      ],
      child: const MaterialApp(home: ReceiptGenerationScreen()),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('receipts_split_view')), findsOneWidget);

    // Выбираем дом -> подгружается batch-data и расчёт листов А4!
    await tester.tap(find.byKey(const Key('receipts_select_house_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ул. Ленина, д. 1'));
    await tester.pumpAndSettle();

    // 10 квитанций при 4 на лист -> 3 листа А4!
    expect(find.textContaining('10 квитанций → 3 листа А4 при 4 на лист'), findsOneWidget);
    expect(find.byKey(const Key('print_preview_pane')), findsOneWidget);

    // Переключаем на 8 на лист -> 2 листа А4!
    await tester.tap(find.byKey(const Key('receipts_nup_8')));
    await tester.pumpAndSettle();
    expect(find.textContaining('10 квитанций → 2 листа А4 при 8 на лист'), findsOneWidget);
  });

  group('PrintService MissingPluginException & Web fallback protection', () {
    final sampleBytes = Uint8List.fromList([0x25, 0x50, 0x44, 0x46, 0x2d]);

    test('Native MissingPluginException on layoutPdf falls back to PDF export without raw exception text',
        () async {
      String? exportedName;
      final svc = PrintService(
        isWebOverride: false,
        isDesktopOverride: true,
        infoLoader: () async => const PrintingInfo(
          canPrint: true,
          directPrint: true,
          canListPrinters: true,
        ),
        directPrinter: ({
          required printer,
          required onLayout,
          required name,
          required format,
        }) async {
          throw MissingPluginException(
            'No implementation found for method printPdf on channel net.nfet.printing',
          );
        },
        layoutPrinter: ({
          required onLayout,
          required name,
          required format,
        }) async {
          throw MissingPluginException(
            'No implementation found for method printPdf on channel net.nfet.printing',
          );
        },
        fallbackExporter: ({
          required bytes,
          required fileName,
          mimeType,
          subject,
        }) async {
          exportedName = fileName;
          return '/tmp/$fileName';
        },
      );

      final result = await svc.printPdf(
        bytes: sampleBytes,
        jobName: 'Чек_42',
        fallbackFileName: 'receipt_42.pdf',
        printer: const Printer(url: 'usb://printer-1', name: 'LaserJet'),
      );

      expect(result.outcome, PrintOutcome.savedFallback);
      expect(result.usedFallback, isTrue);
      expect(exportedName, 'receipt_42.pdf');
      expect(result.savedPath, '/tmp/receipt_42.pdf');
      expect(result.message, isNot(contains('MissingPluginException')));
      expect(result.message, isNot(contains('net.nfet.printing')));
      expect(result.message, contains('PDF сохранён'));
    });

    test('Native Printing.info() MissingPluginException & PlatformException trigger safe PDF fallback and empty printers list',
        () async {
      var layoutCalled = false;
      final svc = PrintService(
        isWebOverride: false,
        isDesktopOverride: true,
        infoLoader: () async => throw MissingPluginException(
          'No implementation found for method printingInfo on channel net.nfet.printing',
        ),
        printersLoader: () async => throw PlatformException(
          code: 'PRINT_ERR',
          message: 'CUPS unavailable',
        ),
        layoutPrinter: ({
          required onLayout,
          required name,
          required format,
        }) async {
          layoutCalled = true;
          return true;
        },
        fallbackExporter: ({
          required bytes,
          required fileName,
          mimeType,
          subject,
        }) async =>
            '/Users/test/Downloads/$fileName',
      );

      expect(await svc.listPrinters(), isEmpty);

      final result = await svc.printPdf(
        bytes: sampleBytes,
        jobName: 'Квитанции',
      );
      expect(layoutCalled, isFalse);
      expect(result.outcome, PrintOutcome.savedFallback);
      expect(result.message, isNot(contains('MissingPluginException')));
      expect(result.message, contains('Системный модуль печати недоступен'));
    });

    test('Web printing bypasses MethodChannel and handles printed, openedInTab & downloaded outcomes',
        () async {
      var infoCalled = false;
      var layoutCalled = false;

      PrintService buildWebSvc(WebPrintOutcome outcome) => PrintService(
            isWebOverride: true,
            isDesktopOverride: false,
            infoLoader: () async {
              infoCalled = true;
              return PrintingInfo.unavailable;
            },
            layoutPrinter: ({
              required onLayout,
              required name,
              required format,
            }) async {
              layoutCalled = true;
              throw MissingPluginException('must not be called on web');
            },
            webPrinter: ({required bytes, required fileName}) async => outcome,
          );

      final printed = await buildWebSvc(WebPrintOutcome.printed).printPdf(
        bytes: sampleBytes,
        jobName: 'Чек_1',
      );
      expect(printed.outcome, PrintOutcome.printed);

      final tab = await buildWebSvc(WebPrintOutcome.openedInTab).printPdf(
        bytes: sampleBytes,
        jobName: 'Чек_1',
      );
      expect(tab.outcome, PrintOutcome.openedInTab);
      expect(tab.usedFallback, isTrue);

      final dl = await buildWebSvc(WebPrintOutcome.downloaded).printPdf(
        bytes: sampleBytes,
        jobName: 'Чек_1',
      );
      expect(dl.outcome, PrintOutcome.savedFallback);
      expect(dl.usedFallback, isTrue);

      // На Web никогда не вызываем Printing.info() (CDN!) и MethodChannel layoutPdf.
      expect(infoCalled, isFalse);
      expect(layoutCalled, isFalse);
    });

    test('ErrorMessageMapper never leaks raw MissingPluginException or PlatformException', () {
      final mappedMissing = ErrorMessageMapper.map(
        MissingPluginException(
          'No implementation found for method printPdf on channel net.nfet.printing',
        ),
      );
      expect(mappedMissing, isNot(contains('MissingPluginException')));
      expect(mappedMissing, isNot(contains('net.nfet.printing')));

      final mappedPlatform = ErrorMessageMapper.map(
        PlatformException(
          code: 'NO_PRINTER',
          message: 'Exception: channel net.nfet.printing failed',
        ),
      );
      expect(mappedPlatform, isNot(contains('PlatformException')));
      expect(mappedPlatform, isNot(contains('net.nfet.printing')));
    });

    testWidgets(
      'CashierReceiptDialog auto-advances sector 1->2->3->4->1 (a4_quarter) and 1->2->1 (a4_half) & persists to SharedPreferences',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        // Тестовый PrintService, возвращающий успешную печать (без MethodChannel).
        final fakePrintSvc = PrintService(
          isWebOverride: true,
          isDesktopOverride: false,
          webPrinter: ({required bytes, required fileName}) async =>
              WebPrintOutcome.printed,
        );

        // В widget-тесте подменяем шрифт? ReceiptPdfGenerator грузит assets/fonts/Roboto-Regular.ttf
        // через rootBundle — в flutter test он доступен из pubspec assets!
        await tester.pumpWidget(ProviderScope(
          overrides: [
            printServiceProvider.overrideWithValue(fakePrintSvc),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: CashierReceiptDialog(
                docId: 42,
                preloadedData: _sampleReceipt(),
              ),
            ),
          ),
        ));
        await tester.pumpAndSettle();

        // По умолчанию a4_quarter, сектор 1 из 4, автосдвиг включён.
        expect(find.text('Сектор 1 из 4'), findsOneWidget);

        // 4 печати подряд: 1 -> 2 -> 3 -> 4 -> 1 + проверка SharedPreferences!
        for (final expectedNext in [2, 3, 4, 1]) {
          await tester.tap(find.byKey(const Key('receipt_print_btn')));
          await tester.pumpAndSettle();
          expect(find.text('Сектор $expectedNext из 4'), findsOneWidget);
          final saved = await fakePrintSvc.loadPreferences();
          expect(saved.receiptSector, expectedNext);
        }

        // Переключаем на a4_half -> цикл 1 -> 2 -> 1!
        final halfChip = find.byKey(const Key('receipt_layout_a4_half'));
        await tester.ensureVisible(halfChip);
        await tester.tap(halfChip);
        await tester.pumpAndSettle();
        expect(find.text('Сектор 1 из 2'), findsOneWidget);

        for (final expectedNext in [2, 1]) {
          await tester.tap(find.byKey(const Key('receipt_print_btn')));
          await tester.pumpAndSettle();
          expect(find.text('Сектор $expectedNext из 2'), findsOneWidget);
          final saved = await fakePrintSvc.loadPreferences();
          expect(saved.receiptSector, expectedNext);
        }
      },
    );
  });

  group('Advance months breakdown & detailed PDF receipt', () {
    test('ReceiptDataModel.fromLocalDetails computes exact advance months (Nov, Dec 2026) and unpaid wording', () {
      final overpaidDetails = CashierDocumentDetails.fromJson({
        'id': 208748,
        'account_id': 100,
        'account_number': '00103500100',
        'fio': 'Зияутдинов Залимхан Гасанович',
        'address': 'ул. КРАСНОЯРСКАЯ, д. 35, кв. 10',
        'area': 54.0,
        'period_date': '2026-10-01',
        'services': [
          {
            'key': 'maintenance',
            'label': 'Техобслуживание',
            'debt_start': 1062.0,
            'charged': 1062.0,
            'paid': 4248.0,
            'recalc': 0.0,
            'debt_end': -2124.0,
          },
        ],
        'totals': {
          'debt_start': 1062.0,
          'charged': 1062.0,
          'paid': 4248.0,
          'recalc': 0.0,
          'debt_end': -2124.0,
        },
      });

      final overpaidModel = ReceiptDataModel.fromLocalDetails(
        overpaidDetails,
        isOfflinePending: false,
      );
      expect(overpaidModel.totalDebtStart, 1062.0);
      expect(overpaidModel.services.first.debtStart, 1062.0);
      expect(overpaidModel.advanceBreakdown, isNotNull);
      expect(overpaidModel.advanceBreakdown!.fullMonthsCount, 2);
      expect(overpaidModel.advanceBreakdown!.monthsLabel, 'Ноябрь, Декабрь 2026');
      expect(
        overpaidModel.advanceBreakdown!.text,
        'Переплата за Ноябрь, Декабрь 2026: 2 124,00 ₽',
      );
      expect(overpaidModel.advanceBreakdown!.coveredMonths.length, 2);
      expect(overpaidModel.cashierName, isNull);
      expect(
        overpaidModel.copyWithCashierName('Иванова М.П.').cashierName,
        'Иванова М.П.',
      );
      expect(
        overpaidModel.copyWithCashierName('   ').cashierName,
        isNull,
      );

      final unpaidDetails = CashierDocumentDetails.fromJson({
        'id': 208748,
        'account_id': 100,
        'account_number': '00103500100',
        'fio': 'Зияутдинов Залимхан Гасанович',
        'address': 'ул. КРАСНОЯРСКАЯ, д. 35, кв. 10',
        'area': 54.0,
        'period_date': '2026-10-01',
        'services': [
          {
            'key': 'maintenance',
            'label': 'Техобслуживание',
            'debt_start': 1062.0,
            'charged': 1062.0,
            'paid': 0.0,
            'recalc': 0.0,
            'debt_end': 2124.0,
          },
        ],
        'totals': {
          'debt_start': 1062.0,
          'charged': 1062.0,
          'paid': 0.0,
          'recalc': 0.0,
          'debt_end': 2124.0,
        },
      });

      final unpaidModel = ReceiptDataModel.fromLocalDetails(
        unpaidDetails,
        isOfflinePending: false,
      );
      expect(unpaidModel.balanceAfterPayment!.label, 'Итого к оплате (долг): 2 124,00 ₽');
      expect(unpaidModel.debtBreakdown.length, 2);
      expect(unpaidModel.debtBreakdown.last.periodLabel, 'Октябрь 2026');
    });

    test('ReceiptDataModel.fromJson parses full breakdown fields and generates detailed PDF in all layouts', () async {
      final fontBytes = File('assets/fonts/Roboto-Regular.ttf').readAsBytesSync();
      final cyrillicFont = pw.Font.ttf(fontBytes.buffer.asByteData());

      final model = ReceiptDataModel.fromJson({
        'doc_id': 208748,
        'receipt_scope': 'document',
        'receipt_number': 'Ч-208748',
        'payment_date': '2026-10-01',
        'account_number': '00103500100',
        'fio': 'Зияутдинов Залимхан Гасанович',
        'address': 'ул. КРАСНОЯРСКАЯ, д. 35, кв. 10',
        'area': 54.0,
        'period_date': '2026-10-01',
        'period_label': 'Октябрь 2026',
        'services': [
          {
            'key': 'maintenance',
            'label': 'Техобслуживание',
            'debt_start': 1062.0,
            'charged': 1062.0,
            'recalc': -100.0,
            'paid': 0.0,
            'debt_end': 2024.0,
          },
        ],
        'total_debt_start': 1062.0,
        'total_charged': 1062.0,
        'total_recalc': -100.0,
        'total_paid': 0.0,
        'total_debt': 2024.0,
        'overpayment': 0.0,
        'debt_period_label': 'Сентябрь — Октябрь 2026',
        'debt_breakdown': [
          {
            'kind': 'period',
            'period_date': '2026-09-01',
            'period_label': 'Сентябрь 2026',
            'amount': 962.0,
            'obligation': 1062.0,
            'is_full_period': false,
          },
          {
            'kind': 'period',
            'period_date': '2026-10-01',
            'period_label': 'Октябрь 2026',
            'amount': 1062.0,
            'obligation': 1062.0,
            'is_full_period': true,
          },
        ],
        'recalc_lines': [
          {'label': 'Учтён перерасчёт:', 'value': '-100,00 ₽ (Сентябрь 2026)'},
        ],
        'balance_after_payment': {
          'debt_before': 2024.0,
          'paid_amount': 0.0,
          'balance_after': 2024.0,
          'status': 'debt',
          'label': 'Итого к оплате (долг): 2 024,00 ₽',
        },
        'org': {
          'name': 'ООО УК "Стандарт-Сервис"',
          'inn': '0571014230',
          'kpp': '0571014230',
          'bank_name': 'ПАО Сбербанк',
          'bik': '040702615',
          'account_number': '40702810160320001234',
          'corr_account': '30101810907020000615',
        },
      });

      expect(model.totalDebtStart, 1062.0);
      expect(model.totalRecalc, -100.0);
      expect(model.services.first.debtStart, 1062.0);
      expect(model.services.first.recalc, -100.0);
      expect(model.debtBreakdown.length, 2);

      for (final layout in ReceiptPrintLayout.values) {
        final bytes = await ReceiptPdfGenerator.generate(
          data: model,
          layout: layout,
          sector: 1,
          cutLines: true,
          overrideFont: cyrillicFont,
        );
        expect(bytes.length, greaterThan(400), reason: layout.code);
        expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      }
    });

    testWidgets('CashierReceiptDialog uses fullscreen readable mobile layout on smartphones (<680px)',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: CashierReceiptDialog(
              docId: 42,
              latestPaymentTxGroupId: 'grp-901',
              preloadedData: _sampleReceipt(),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('mobile_receipt_dialog')), findsOneWidget);
      expect(find.byKey(const Key('mobile_receipt_sheet')), findsOneWidget);
      expect(find.textContaining('ИТОГО ОПЛАЧЕНО:'), findsOneWidget);
      expect(find.byKey(const Key('receipt_save_pdf_btn')), findsOneWidget);
      expect(find.byKey(const Key('receipt_print_btn')), findsOneWidget);

      // Переключение на вкладку «Настройки печати» открывает 7 форматов и поле кассира
      await tester.tap(find.text('Настройки печати'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('receipt_cashier_name_field')), findsOneWidget);
      expect(find.byKey(const Key('receipt_layout_a4_quarter')), findsOneWidget);
    });
  });
}
