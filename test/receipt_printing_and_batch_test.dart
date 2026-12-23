import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_receipt_dialog.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/print_service.dart';
import 'package:teploservice_flutter/services/receipt_pdf_generator.dart';
import 'package:teploservice_flutter/utils/error_message_mapper.dart';
import 'package:teploservice_flutter/utils/money_format.dart';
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
        text: 'Аванс в счёт Ноября 2026 (частично): 500,00 ₽',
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

  test('Квитанции из batch-data сохраняют суммы, включая перерасчёт и аванс', () {
    const batch = {
      'totals': {
        'debt_start': '7.01',
        'charged': '99.90',
        'recalc': '-5.00',
        'paid': '111.91',
        'debt_end': '-10.00',
      },
      'overpayment': 10,
      'total_debt': 0,
    };
    final receipt = ReceiptDataModel.fromJson(batch);
    expect(receipt.totalDebtStart, 7.01);
    expect(receipt.totalCharged, 99.90);
    expect(receipt.totalRecalc, -5);
    expect(receipt.totalPaid, 111.91);
    expect(receipt.totalDebt, 0);
    expect(receipt.overpayment, 10);
    final operation = ReceiptDataModel.fromJson({...batch, 'total_paid': 0});
    expect(operation.totalPaid, 0);
  });

  test('Offline receipts preserve zero usage, extra resources and all N-up layouts', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final details = CashierDocumentDetails.fromJson(
      OfflineResolver.buildFallbackDocDetails({
        'id': 42,
        'period_date': '2026-07-01',
        'charged_hot_water': 0,
        'charged_extra': 12,
        'extra_charges': [
          {'code': 'gas', 'name': 'Газ', 'charged': 12, 'debt_end': 12},
        ],
        'charge_breakdown': {
          'hot_water': {
            'amount': '0.00',
            'summary': 'ИПУ (2) · 0 м³ × 55 ₽',
            'reading_summary': 'ИПУ №012 · 123,0000001 → 123,0000001 м³',
            'formula': '0 × 55 = 0 ₽',
          },
          'gas': {
            'amount': '12.00',
            'summary': 'Норм. (1) · 1 м³ × 12 ₽',
          },
        },
      }),
    );
    final receipt = ReceiptDataModel.fromLocalDetails(details);
    expect(receipt.services.map((s) => s.key), ['hot_water', 'gas']);
    expect(receipt.services.first.readings, contains('123,0000001'));
    expect(receipt.services.last.summary, contains('Норм.'));
    expect(details.receiptBreakdown(details.services.last.copyWith(charged: 13)), isNull);
    for (final template in ['standard', 'compact', 'bank', 'epd43']) {
      for (final count in [1, 2, 4, 6, 8]) {
        final bytes = await ReceiptPdfGenerator.generateBatch(
          List.filled(count, receipt), template: template, perPage: count,
        );
        expect(String.fromCharCodes(bytes!.take(4)), '%PDF');
      }
    }
  });

  test('ReceiptPdfGenerator generates valid PDF bytes for all 7 layouts and sectors (including 8-month advance + overpayment)', () async {
    final fontBytes = File('assets/fonts/Roboto-Regular.ttf').readAsBytesSync();
    final boldBytes = File('assets/fonts/Roboto-Bold.ttf').readAsBytesSync();
    final cyrillicFont = pw.Font.ttf(fontBytes.buffer.asByteData());
    final cyrillicBold = pw.Font.ttf(boldBytes.buffer.asByteData());
    final data = _sampleReceipt();
    for (final layout in ReceiptPrintLayout.values) {
      for (var sector = 1; sector <= layout.maxSectors; sector++) {
        final bytes = await ReceiptPdfGenerator.generate(
          data: data,
          layout: layout,
          sector: sector,
          cutLines: true,
          overrideFont: cyrillicFont,
          overrideBoldFont: cyrillicBold,
        );
        expect(bytes.length, greaterThan(400), reason: '${layout.code} sector=$sector');
        expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      }
    }

    // Пользовательский кейс: 03.26..08.26 (долг) + 09.26..10.26 (авансом) + Переплата за Ноябрь 2026
    final longAdvanceData = ReceiptDataModel(
      docId: 99,
      receiptScope: 'operation',
      receiptNumber: 'Ч-99-1',
      paymentDate: '2026-08-25',
      cashierName: 'Иванова М.П.',
      accountNumber: '236128В0020',
      fio: 'Абдуллаев Магомед Расулович',
      address: 'г. Махачкала, ул. Ленина, д. 10, кв. 4',
      area: 62.5,
      periodDate: '2026-08-01',
      periodLabel: 'Август 2026',
      services: const [
        ReceiptServiceLine(
          key: 'maintenance',
          label: 'Содержание и ремонт',
          debtStart: 5000.0,
          charged: 1000.0,
          paid: 8350.0,
          debtEnd: -2350.0,
        ),
      ],
      totalDebtStart: 5000.0,
      totalPaid: 8350.0,
      totalCharged: 1000.0,
      totalDebt: 0.0,
      overpayment: 2350.0,
      paidMonthsBreakdown: const [
        PaidMonthBreakdown(periodDate: '2026-03-01', periodLabel: 'Март 2026', shortLabel: 'Мар 2026', amount: 1000.0, status: 'closed'),
        PaidMonthBreakdown(periodDate: '2026-04-01', periodLabel: 'Апрель 2026', shortLabel: 'Апр 2026', amount: 1000.0, status: 'closed'),
        PaidMonthBreakdown(periodDate: '2026-05-01', periodLabel: 'Май 2026', shortLabel: 'Май 2026', amount: 1000.0, status: 'closed'),
        PaidMonthBreakdown(periodDate: '2026-06-01', periodLabel: 'Июнь 2026', shortLabel: 'Июн 2026', amount: 1000.0, status: 'closed'),
        PaidMonthBreakdown(periodDate: '2026-07-01', periodLabel: 'Июль 2026', shortLabel: 'Июл 2026', amount: 1000.0, status: 'closed'),
        PaidMonthBreakdown(periodDate: '2026-08-01', periodLabel: 'Август 2026', shortLabel: 'Авг 2026', amount: 1000.0, status: 'closed'),
      ],
      advanceBreakdown: const AdvanceBreakdown(
        amount: 2350.0,
        monthlyCharge: 1000.0,
        fullMonthsCount: 2,
        remainder: 350.0,
        remainderPeriodDate: '2026-11-01',
        remainderPeriodLabel: 'Ноябрь 2026',
        remainderText: 'Аванс в счёт Ноября 2026 (частично): 350,00 ₽',
        targetPeriodDate: '2026-09-01',
        targetPeriodLabel: 'Сентябрь 2026',
        monthsLabel: 'Сентябрь, Октябрь 2026 и частично Ноябрь 2026',
        coveredMonths: [
          AdvanceCoveredMonth(periodDate: '2026-09-01', periodLabel: 'Сентябрь 2026', amount: 1000.0, isFull: true),
          AdvanceCoveredMonth(periodDate: '2026-10-01', periodLabel: 'Октябрь 2026', amount: 1000.0, isFull: true),
          AdvanceCoveredMonth(periodDate: '2026-11-01', periodLabel: 'Ноябрь 2026', amount: 350.0, isFull: false),
        ],
        text: 'Аванс за Сентябрь, Октябрь 2026 и частично Ноябрь 2026: 2 350,00 ₽',
      ),
      balanceAfterPayment: const BalanceAfterPayment(
        debtBefore: 6000.0,
        paidAmount: 8350.0,
        balanceAfter: -2350.0,
        status: 'overpaid',
        label: 'Переплата (аванс) после оплаты: 2 350,00 ₽',
      ),
      paymentPeriodLines: const [],
      recalcLines: const [],
      debtPeriodLabel: '',
      qrAmount: 0.0,
      org: const {
        'name': 'ТСН «ЗВЕЗДА ВОСТОКА»',
        'inn': '0571012345',
        'kpp': '057101001',
        'bank_name': 'ПАО Сбербанк',
        'bik': '044525225',
        'account_number': '40703810100000012345',
        'corr_account': '30101810400000000225',
      },
    );

    final ppd = longAdvanceData.effectivePaymentPeriodDisplay;
    expect(ppd, isNotNull);
    expect(ppd!.header, 'Оплачено от 03.2026 по 10.2026 включительно');
    expect(ppd.items.length, 8);
    expect(ppd.items[0].displayLabel, 'Март');
    expect(ppd.items[0].isAdvance, isFalse);
    expect(ppd.items[6].displayLabel, 'Сентябрь');
    expect(ppd.items[6].isAdvance, isTrue);
    expect(ppd.items[7].displayLabel, 'Октябрь');
    expect(ppd.items[7].isAdvance, isTrue);
    expect(ppd.hasOverpayment, isTrue);
    expect(ppd.overpaymentText, 'Аванс в счёт Ноября 2026 (частично): 350,00 ₽');

    // Все 5 стандартов × все 7 макетов генерируют валидный и реально различающийся PDF.
    final a4HalfByStyle = <ReceiptDisplayStyle, int>{};
    for (final style in ReceiptDisplayStyle.values) {
      for (final layout in ReceiptPrintLayout.values) {
        final bytes = await ReceiptPdfGenerator.generate(
          data: longAdvanceData,
          layout: layout,
          style: style,
          sector: 1,
          cutLines: true,
          overrideFont: cyrillicFont,
          overrideBoldFont: cyrillicBold,
        );
        expect(bytes.length, greaterThan(400), reason: '${style.code} ${layout.code}');
        expect(String.fromCharCodes(bytes.take(4)), '%PDF');
        if (layout == ReceiptPrintLayout.a4Half) {
          a4HalfByStyle[style] = bytes.length;
        }
      }
    }
    expect(a4HalfByStyle.values.toSet().length, greaterThanOrEqualTo(4));
  });

  testWidgets('CashierReceiptDialog shows paid months, advance breakdown, 5 styles, 7 layouts & sector selector',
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

    // Видны «Период оплаты» (с полным годом), оплаченные месяцы, полные подписи без сокращений.
    expect(find.byKey(const Key('receipt_breakdown_card')), findsOneWidget);
    expect(find.textContaining('Период оплаты: Оплачено от 09.2026 по 10.2026 включительно'), findsOneWidget);
    expect(find.textContaining('Долг на начало:'), findsWidgets);
    expect(find.textContaining('Начислено:'), findsWidgets);
    expect(find.textContaining('• Сентябрь'), findsOneWidget);
    expect(find.textContaining('1\u00A0200,00\u00A0₽'), findsWidgets);
    expect(find.byKey(const Key('receipt_advance_box')), findsOneWidget);
    expect(find.textContaining('Аванс в счёт Ноября 2026 (частично): 500,00 ₽'), findsWidgets);
    expect(find.byKey(const Key('receipt_balance_after_text')), findsOneWidget);

    // По умолчанию выбран Подробный — виден бейдж «По умолчанию».
    expect(find.byKey(const Key('receipt_style_is_default_badge')), findsOneWidget);

    // Все 5 стандартов отображения присутствуют и переключают живое WYSIWYG-превью.
    for (final style in ReceiptDisplayStyle.values) {
      final chip = find.byKey(Key('receipt_style_${style.code}'));
      expect(chip, findsOneWidget);
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(find.byKey(Key('preview_style_${style.code}')), findsOneWidget);
    }
    // Пока не нажали «По умолчанию», сохранённый стандарт остаётся detailed, а кнопка доступна.
    expect(find.byKey(const Key('receipt_style_set_default_btn')), findsOneWidget);
    final beforeDefault = await PrintService(isWebOverride: true).loadPreferences();
    expect(beforeDefault.receiptStyle, ReceiptDisplayStyle.detailed);

    // Нажимаем «По умолчанию» для kkt54 -> сохраняется в SharedPreferences и бейдж активен.
    final setDefBtn = find.byKey(const Key('receipt_style_set_default_btn'));
    await tester.ensureVisible(setDefBtn);
    await tester.tap(setDefBtn);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('receipt_style_is_default_badge')), findsOneWidget);
    final savedPrefs = await PrintService(isWebOverride: true).loadPreferences();
    expect(savedPrefs.receiptStyle, ReceiptDisplayStyle.kkt54);

    // Возвращаем Подробный (и делаем его по умолчанию обратно) + проверяем все 7 форматов печати.
    final detChip = find.byKey(const Key('receipt_style_detailed'));
    await tester.ensureVisible(detChip);
    await tester.tap(detChip);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('receipt_style_set_default_btn')));
    await tester.pumpAndSettle();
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

    test('PrintService passes dynamicLayout=false and finite page format to net.nfet.printing (prevents macOS/iOS main-thread deadlock)', () async {
      const channel = MethodChannel('net.nfet.printing');
      final recordedCalls = <Map<String, dynamic>>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'printingInfo') {
          return <String, dynamic>{
            'canPrint': true,
            'directPrint': true,
            'dynamicLayout': true,
            'canListPrinters': true,
            'canShare': true,
            'canRaster': true,
          };
        }
        if (call.method == 'printPdf') {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          recordedCalls.add(args);
          // Эмулируем завершение задания печати от нативного плагина.
          final jobId = args['job'] as int;
          Future<void>.microtask(() async {
            final codec = const StandardMethodCodec();
            final encoded = codec.encodeMethodCall(
              MethodCall('onCompleted', <String, dynamic>{
                'job': jobId,
                'completed': true,
                'error': null,
              }),
            );
            await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .handlePlatformMessage('net.nfet.printing', encoded, (_) {});
          });
          return 1;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final svc = PrintService(
        isWebOverride: false,
        isDesktopOverride: true,
      );

      // 1. Системный диалог печати с рулонным чеком (height = double.infinity)
      final thermalFormat =
          ReceiptPdfGenerator.pageFormatFor(ReceiptPrintLayout.thermal80);
      expect(thermalFormat.height, double.infinity);

      final layoutRes = await svc.printPdf(
        bytes: sampleBytes,
        jobName: 'Чек_80мм',
        format: thermalFormat,
      );
      expect(layoutRes.outcome, PrintOutcome.printed);

      // 2. Прямая печать на выбранный принтер
      final directRes = await svc.printPdf(
        bytes: sampleBytes,
        jobName: 'Чек_A4',
        format: PdfPageFormat.a4,
        printer: const Printer(url: 'Brother_HL', name: 'Brother HL'),
      );
      expect(directRes.outcome, PrintOutcome.printed);

      expect(recordedCalls, hasLength(2));
      for (final args in recordedCalls) {
        expect(args['dynamic'], isFalse,
            reason: 'dynamicLayout=true causes main-thread semaphore.wait() deadlock on Flutter macOS/iOS');
        expect((args['width'] as num).toDouble().isFinite, isTrue);
        expect((args['height'] as num).toDouble().isFinite, isTrue);
        expect((args['height'] as num).toDouble(), greaterThan(0));
      }
      expect(recordedCalls[0]['printer'], isNull);
      expect(recordedCalls[1]['printer'], 'Brother_HL');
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
        'Аванс за Ноябрь, Декабрь 2026: 2 124,00 ₽',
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

    testWidgets(
      '13-month payment shows ALL 3 services & ALL 13 months without truncation, full Russian labels, and remembers default style across openings',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final paidMonths = <PaidMonthBreakdown>[
          for (var m = 1; m <= 11; m++)
            PaidMonthBreakdown(
              periodDate: '2026-${m.toString().padLeft(2, '0')}-01',
              periodLabel: '${monthsRu[m]} 2026',
              shortLabel: '${monthsRu[m].substring(0, 3)} 2026',
              amount: 1479.0,
              status: 'closed',
            ),
        ];
        final data13 = ReceiptDataModel(
          docId: 381598,
          receiptScope: 'operation',
          receiptNumber: 'Ч-381598-597788',
          paymentDate: '2026-11-29',
          cashierName: 'Магомедова Р.Д.',
          accountNumber: '10232169000010',
          fio: 'Не указано',
          address: 'г. Махачкала, ул. Мирзабекова, д. 169, кв. 1',
          periodDate: '2026-11-01',
          periodLabel: 'Ноябрь 2026',
          services: const [
            ReceiptServiceLine(key: 'heating', label: 'Отопление', debtStart: 4930, charged: 493, paid: 6666.66, debtEnd: -1243.66),
            ReceiptServiceLine(key: 'hot_water', label: 'Горячая вода', debtStart: 4930, charged: 493, paid: 6666.67, debtEnd: -1243.67),
            ReceiptServiceLine(key: 'maintenance', label: 'Техобслуживание', debtStart: 4930, charged: 493, paid: 6666.67, debtEnd: -1243.67),
          ],
          totalDebtStart: 14790.0,
          totalPaid: 20000.0,
          totalCharged: 1479.0,
          totalDebt: 0.0,
          overpayment: 3731.0,
          paidMonthsBreakdown: paidMonths,
          advanceBreakdown: const AdvanceBreakdown(
            amount: 3731.0,
            monthlyCharge: 1479.0,
            fullMonthsCount: 2,
            remainder: 773.0,
            remainderPeriodDate: '2027-02-01',
            remainderPeriodLabel: 'Февраль 2027',
            remainderText: 'Переплата за Февраль 2027: 773,00 ₽',
            targetPeriodDate: '2026-12-01',
            targetPeriodLabel: 'Декабрь 2026',
            monthsLabel: 'Декабрь 2026, Январь 2027 и частично Февраль 2027',
            coveredMonths: [
              AdvanceCoveredMonth(periodDate: '2026-12-01', periodLabel: 'Декабрь 2026', amount: 1479.0, isFull: true),
              AdvanceCoveredMonth(periodDate: '2027-01-01', periodLabel: 'Январь 2027', amount: 1479.0, isFull: true),
              AdvanceCoveredMonth(periodDate: '2027-02-01', periodLabel: 'Февраль 2027', amount: 773.0, isFull: false),
            ],
            text: 'Переплата за Декабрь 2026, Январь 2027 и частично Февраль 2027: 3 731,00 ₽',
          ),
          paymentPeriodLines: const [],
          recalcLines: const [],
          debtPeriodLabel: '',
          qrAmount: 0.0,
          org: const {'name': 'АО Единый оператор', 'inn': '0571012345'},
        );

        // Проверяем генерацию PDF для всех 5 стандартов × 7 форматов (13 месяцев без ошибок/переполнения).
        final fontBytes = File('assets/fonts/Roboto-Regular.ttf').readAsBytesSync();
        final boldBytes = File('assets/fonts/Roboto-Bold.ttf').readAsBytesSync();
        final cyrFont = pw.Font.ttf(fontBytes.buffer.asByteData());
        final cyrBold = pw.Font.ttf(boldBytes.buffer.asByteData());
        for (final st in ReceiptDisplayStyle.values) {
          for (final lay in ReceiptPrintLayout.values) {
            final pdf = await ReceiptPdfGenerator.generate(
              data: data13,
              layout: lay,
              style: st,
              overrideFont: cyrFont,
              overrideBoldFont: cyrBold,
            );
            expect(String.fromCharCodes(pdf.take(4)), '%PDF', reason: '${st.code}/${lay.code}');
          }
        }

        await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: CashierReceiptDialog(docId: 381598, preloadedData: data13),
            ),
          ),
        ));
        await tester.pumpAndSettle();

        // В «Подробном» видна полная таблица всех 3 услуг (Услуга / Долг на начало / Начислено / Оплачено / Итого) и все 13 месяцев!
        expect(find.byKey(const Key('preview_services_table')), findsOneWidget);
        expect(find.text('Отопление'), findsWidgets);
        expect(find.text('Горячая вода'), findsWidgets);
        expect(find.text('Техобслуживание'), findsWidgets);
        expect(find.text('ИТОГО'), findsOneWidget);
        expect(find.text('ОПЛАЧЕНО · ДОЛГА НЕТ'), findsOneWidget);
        expect(find.textContaining('Долг на начало'), findsWidgets);
        expect(find.textContaining('Начислено'), findsWidgets);
        expect(find.textContaining('…и ещё'), findsNothing);
        expect(find.textContaining('Январь 2026'), findsWidgets);
        expect(find.textContaining('Январь 2027'), findsWidgets);

        // В Кассовом (54-ФЗ) видны ВСЕ 3 услуги (включая 3. Техобслуживание) и ВСЕ 13 месяцев!
        final kktChip = find.byKey(const Key('receipt_style_kkt54'));
        await tester.ensureVisible(kktChip);
        await tester.pumpAndSettle();
        await tester.tap(kktChip);
        await tester.pumpAndSettle();
        expect(find.textContaining('1. Отопление'), findsOneWidget);
        expect(find.textContaining('2. Горячая вода'), findsOneWidget);
        expect(find.textContaining('3. Техобслуживание'), findsOneWidget);
        expect(find.textContaining('…и ещё'), findsNothing);
        expect(find.textContaining('Январь 2027'), findsWidgets);

        // Ставим Кассовый (54-ФЗ) по умолчанию -> переоткрытие диалога сразу открывает его!
        final setDefBtn = find.byKey(const Key('receipt_style_set_default_btn'));
        await tester.ensureVisible(setDefBtn);
        await tester.pumpAndSettle();
        await tester.tap(setDefBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('receipt_style_is_default_badge')), findsOneWidget);

        await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: CashierReceiptDialog(
                key: const Key('reopened_dialog'),
                docId: 381598,
                preloadedData: data13,
              ),
            ),
          ),
        ));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('preview_style_kkt54')), findsOneWidget);
        expect(find.byKey(const Key('receipt_style_is_default_badge')), findsOneWidget);
      },
    );

    testWidgets(
      'CashierReceiptDialog opens full-month (document) receipt by default when opened from doc header even if latestPayment exists, and shows partial-operation banner with 1-tap switch when viewing single operation',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final requestedUrls = <String>[];
        final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'));
        final adapter = _ReceiptsMockAdapter();
        dio.httpClientAdapter = adapter;

        adapter.handlers['GET /payment-documents/423087/receipt-data'] = (req) {
          final hasOp = req.queryParameters['tx_group_id'] != null ||
              req.queryParameters['operation_id'] != null;
          requestedUrls.add(hasOp ? 'operation' : 'document');
          if (hasOp) {
            return {
              'doc_id': 423087,
              'receipt_scope': 'operation',
              'receipt_number': 'Ч-423087-600009',
              'tx_group_id': 'grp-odn',
              'payment_date': '2026-12-07',
              'account_number': '236128B1300',
              'fio': 'Раджабова Э.М.',
              'address': 'ул. Ирчи Казака, д. 128В, кв. 130',
              'period_date': '2026-12-01',
              'period_label': 'Декабрь 2026',
              'services': [
                {
                  'key': 'odn_electricity',
                  'label': 'ОДН Электричество',
                  'debt_start': 230.2,
                  'charged': 230.2,
                  'recalc': 0.0,
                  'paid': 460.4,
                  'debt_end': 0.0,
                },
              ],
              'total_debt_start': 230.2,
              'total_charged': 230.2,
              'total_paid': 460.4,
              'document_total_paid': 8837.31,
              'total_debt': 0.0,
              'overpayment': 0.0,
              'paid_months_breakdown': [],
              'payment_period_lines': [],
              'recalc_lines': [],
              'debt_period_label': '',
              'qr_amount': 0.0,
              'org': {'name': 'ТСН Звезда Востока'},
            };
          }
          return {
            'doc_id': 423087,
            'receipt_scope': 'document',
            'receipt_number': 'Ч-423087',
            'payment_date': '2026-12-07',
            'account_number': '236128B1300',
            'fio': 'Раджабова Э.М.',
            'address': 'ул. Ирчи Казака, д. 128В, кв. 130',
            'period_date': '2026-12-01',
            'period_label': 'Декабрь 2026',
            'services': [
              {
                'key': 'maintenance',
                'label': 'Техобслуживание',
                'debt_start': 4188.42,
                'charged': 4188.49,
                'recalc': 0.0,
                'paid': 8376.91,
                'debt_end': 0.0,
              },
              {
                'key': 'odn_electricity',
                'label': 'ОДН Электричество',
                'debt_start': 230.2,
                'charged': 230.2,
                'recalc': 0.0,
                'paid': 460.4,
                'debt_end': 0.0,
              },
            ],
            'total_debt_start': 4418.62,
            'total_charged': 4418.69,
            'total_paid': 8837.31,
            'document_total_paid': 8837.31,
            'total_debt': 0.0,
            'overpayment': 0.0,
            'paid_months_breakdown': [],
            'payment_period_lines': [],
            'recalc_lines': [],
            'debt_period_label': '',
            'qr_amount': 0.0,
            'org': {'name': 'ТСН Звезда Востока'},
          };
        };

        await tester.pumpWidget(ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: CashierReceiptDialog(
                docId: 423087,
                latestPaymentTxGroupId: 'grp-odn',
                latestPaymentOperationId: 600009,
              ),
            ),
          ),
        ));
        await tester.pumpAndSettle();

        // По умолчанию запрошен сводный чек «Весь месяц» (document) со ВСЕМИ оплаченными услугами!
        expect(requestedUrls, ['document']);
        expect(find.textContaining('Чек Ч-423087'), findsOneWidget);
        expect(find.textContaining('Техобслуживание'), findsWidgets);
        expect(find.textContaining('ОДН Электричество'), findsWidgets);
        expect(find.textContaining('8\u00A0837,31\u00A0₽'), findsWidgets);
        expect(find.byKey(const Key('receipt_partial_operation_banner')), findsNothing);

        // Переключаемся на «Последняя оплата» -> появляется баннер-подсказка о других оплатах месяца
        await tester.tap(find.text('Последняя оплата'));
        await tester.pumpAndSettle();
        expect(requestedUrls, ['document', 'operation']);
        expect(find.byKey(const Key('receipt_partial_operation_banner')), findsOneWidget);
        expect(find.textContaining('460,40\u00A0₽'), findsWidgets);
        expect(find.textContaining('8\u00A0837,31\u00A0₽'), findsWidgets);

        // Клик по кнопке в баннере возвращает полный чек со всеми услугами
        await tester.tap(find.byKey(const Key('receipt_switch_to_full_month_btn')));
        await tester.pumpAndSettle();
        expect(requestedUrls, ['document', 'operation', 'document']);
        expect(find.byKey(const Key('receipt_partial_operation_banner')), findsNothing);
        expect(find.textContaining('Техобслуживание'), findsWidgets);
      },
    );
  });
}
