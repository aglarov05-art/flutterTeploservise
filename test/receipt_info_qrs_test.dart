import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/services/print_service.dart';
import 'package:teploservice_flutter/services/receipt_pdf_generator.dart';

const _sampleInviteToken = 'k9P2mX7vQ4wL8nRt';
const _samplePersonalJkhUrl =
    'https://standart.teploservis05.ru/jkh/?r=$_sampleInviteToken';

ReceiptDataModel _sampleReceipt({
  required double totalDebt,
  double overpayment = 0,
  String inviteToken = _sampleInviteToken,
}) {
  final personalUrl = ReceiptDataModel.buildJkhPortalUrl(inviteToken);
  return ReceiptDataModel.fromJson({
    'doc_id': 101,
    'receipt_scope': 'document',
    'receipt_number': 'Ч-101',
    'payment_date': '2026-12-06',
    'account_number': '555001',
    'account_qr_invite_token': inviteToken,
    'jkh_portal_url': personalUrl,
    'fio': 'Иванов Иван Иванович',
    'address': 'г. Махачкала, ул. Ленина, д. 10, кв. 5',
    'area': 52.0,
    'period_date': '2026-12-01',
    'period_label': 'Декабрь 2026',
    'services': [
      {
        'key': 'heating',
        'label': 'Отопление',
        'debt_start': 0.0,
        'charged': 1500.0,
        'recalc': 0.0,
        'paid': totalDebt > 0 ? 500.0 : 1500.0 + overpayment,
        'debt_end': overpayment > 0 ? -overpayment : totalDebt,
      },
    ],
    'total_debt_start': 0.0,
    'total_charged': 1500.0,
    'total_recalc': 0.0,
    'total_paid': totalDebt > 0 ? 500.0 : 1500.0 + overpayment,
    'total_debt': totalDebt,
    'overpayment': overpayment,
    'info_qrs': [
      {
        'key': 'jkh_portal',
        'title': 'Кабинет жильца',
        'label': 'Кабинет жильца',
        'url': personalUrl,
      },
      {
        'key': 'org_channel',
        'title': 'Канал УК MAX',
        'label': 'Канал УК MAX',
        'url': 'https://max.ru/id500048586_biz',
      },
      {
        'key': 'org_requisites',
        'title': 'Реквизиты УК',
        'label': 'Реквизиты УК',
        'url': 'https://standart.teploservis05.ru/uk-standart',
      },
    ],
    'org': {
      'name': 'ООО «Стандарт»',
      'inn': '0572012345',
      'kpp': '057201001',
      'bik': '040702615',
      'bank_name': 'ПАО Сбербанк',
      'account_number': '40702810960320001234',
      'corr_account': '30101810907020000615',
      'channel_name': 'Канал УК MAX',
      'channel_url': 'https://max.ru/id500048586_biz',
      'public_slug': 'uk-standart',
      'public_requisites_url': 'https://standart.teploservis05.ru/uk-standart',
      'jkh_portal_url': personalUrl,
      'account_qr_invite_token': inviteToken,
    },
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('ReceiptDataModel parses personal QR 1 (?r=token) and all 3 info QRs regardless of debt', () {
    final zeroDebt = _sampleReceipt(totalDebt: 0.0);
    expect(zeroDebt.accountQrInviteToken, _sampleInviteToken);
    expect(zeroDebt.effectiveInfoQrs.length, 3);
    expect(zeroDebt.effectiveInfoQrs[0].url, _samplePersonalJkhUrl);
    expect(zeroDebt.effectiveInfoQrs[1].url, 'https://max.ru/id500048586_biz');
    expect(zeroDebt.effectiveInfoQrs[2].url, 'https://standart.teploservis05.ru/uk-standart');

    // copyWithCashierName сохраняет персональный QR-токен Л/С
    final withCashier = zeroDebt.copyWithCashierName('Иванова М.П.');
    expect(withCashier.accountQrInviteToken, _sampleInviteToken);
    expect(withCashier.effectiveInfoQrs[0].url, _samplePersonalJkhUrl);
  });

  test('ReceiptDataModel builds personal QR 1 in offline mode (fromLocalDetails)', () {
    final details = CashierDocumentDetails.fromJson({
      'id': 205,
      'account_id': 77,
      'account_number': 'LS-OFFLINE-77',
      'account_qr_invite_token': 'OffLineTok123456',
      'fio': 'Петров Пётр Петрович',
      'address': 'ул. Мира, д. 7, кв. 14',
      'period_date': '2026-12-01',
      'services': const [],
      'totals': {
        'debt_start': 0,
        'charged': 1200,
        'paid': 1200,
        'recalc': 0,
        'debt_end': 0,
      },
    });
    expect(details.accountQrInviteToken, 'OffLineTok123456');

    final offlineReceipt = ReceiptDataModel.fromLocalDetails(
      details,
      orgRequisites: {
        'org_name': 'ООО «УК Тепло»',
        'channel_name': 'Канал Тепло',
        'channel_url': 'https://t.me/uk_teplo',
        'public_slug': 'uk-teplo',
        'public_requisites_url': 'https://standart.teploservis05.ru/uk-teplo',
      },
    );
    expect(offlineReceipt.accountQrInviteToken, 'OffLineTok123456');
    expect(offlineReceipt.effectiveInfoQrs.length, 3);
    expect(
      offlineReceipt.effectiveInfoQrs[0].url,
      'https://standart.teploservis05.ru/jkh/?r=OffLineTok123456',
    );
    expect(offlineReceipt.effectiveInfoQrs[1].url, 'https://t.me/uk_teplo');
    expect(
      offlineReceipt.effectiveInfoQrs[2].url,
      'https://standart.teploservis05.ru/uk-teplo',
    );
  });

  test('ReceiptDataModel supports info_qr_codes alias, upgrades generic QR 1 via token, and filters unsafe channel URLs', () {
    final fromAlias = ReceiptDataModel.fromJson({
      'doc_id': 102,
      'period_label': 'Декабрь 2026',
      'account_qr_invite_token': 'AliasToken998877',
      'services': const [],
      'total_paid': 0,
      'total_charged': 0,
      'total_debt': 0,
      'overpayment': 0,
      'info_qr_codes': [
        {
          'key': 'jkh_portal',
          'label': 'Кабинет жильца',
          'url': 'https://standart.teploservis05.ru/jkh',
        },
        {
          'key': 'org_requisites',
          'label': 'Реквизиты УК',
          'url': 'https://standart.teploservis05.ru/uk-18',
        },
      ],
      'org': const {},
    });
    expect(fromAlias.effectiveInfoQrs.length, 2);
    expect(fromAlias.effectiveInfoQrs[0].title, 'Кабинет жильца');
    expect(
      fromAlias.effectiveInfoQrs[0].url,
      'https://standart.teploservis05.ru/jkh/?r=AliasToken998877',
    );
    expect(fromAlias.effectiveInfoQrs[1].url, 'https://standart.teploservis05.ru/uk-18');

    final fallbackUnsafe = ReceiptDataModel.fromJson({
      'doc_id': 103,
      'period_label': 'Декабрь 2026',
      'services': const [],
      'total_paid': 0,
      'total_charged': 0,
      'total_debt': 0,
      'overpayment': 0,
      'org': {
        'channel_name': 'Bad',
        'channel_url': 'javascript:alert(1)',
        'public_slug': 'uk-18',
      },
    });
    expect(
      fallbackUnsafe.effectiveInfoQrs.map((e) => e.key).toList(),
      ['jkh_portal', 'org_requisites'],
    );
  });

  test('resolveBatchReceiptItemInfoQrs keeps personal QR 1 per account while sharing org QR 2 & QR 3', () {
    final batchFallback = <Map<String, dynamic>>[
      {
        'key': 'jkh_portal',
        'title': 'Кабинет жильца',
        'url': 'https://standart.teploservis05.ru/jkh',
      },
      {
        'key': 'org_channel',
        'title': 'Канал УК',
        'url': 'https://max.ru/id500048586_biz',
      },
      {
        'key': 'org_requisites',
        'title': 'Реквизиты УК',
        'url': 'https://standart.teploservis05.ru/uk-18',
      },
    ];

    final qrsA = resolveBatchReceiptItemInfoQrs(
      {
        'account_number': '1001',
        'account_qr_invite_token': 'TokenAccA1111111',
      },
      batchFallback,
    );
    final qrsB = resolveBatchReceiptItemInfoQrs(
      {
        'account_number': '1002',
        'info_qrs': [
          {
            'key': 'jkh_portal',
            'label': 'Кабинет жильца',
            'url': 'https://standart.teploservis05.ru/jkh/?r=TokenAccB2222222',
          },
          {
            'key': 'org_channel',
            'label': 'Канал УК',
            'url': 'https://max.ru/id500048586_biz',
          },
          {
            'key': 'org_requisites',
            'label': 'Реквизиты УК',
            'url': 'https://standart.teploservis05.ru/uk-18',
          },
        ],
      },
      batchFallback,
    );

    expect(qrsA[0]['url'], 'https://standart.teploservis05.ru/jkh/?r=TokenAccA1111111');
    expect(qrsB[0]['url'], 'https://standart.teploservis05.ru/jkh/?r=TokenAccB2222222');
    expect(qrsA[0]['url'], isNot(qrsB[0]['url']));
    expect(qrsA[1]['url'], qrsB[1]['url']);
    expect(qrsA[2]['url'], qrsB[2]['url']);
  });

  test('ReceiptPdfGenerator renders all 5 styles x 7 layouts with personal QR 1 and info QRs (debt, zero debt, overpayment)', () async {
    final scenarios = <(double debt, double overpayment)>[
      (1000.0, 0.0),
      (0.0, 0.0),
      (0.0, 450.0),
    ];
    for (final (debt, overpayment) in scenarios) {
      final data = _sampleReceipt(totalDebt: debt, overpayment: overpayment);
      for (final style in ReceiptDisplayStyle.values) {
        for (final layout in ReceiptPrintLayout.values) {
          final bytes = await ReceiptPdfGenerator.generate(
            data: data,
            layout: layout,
            style: style,
          );
          // Exercise the production asset loader. The built-in Helvetica
          // fallback can produce a non-empty PDF without any Cyrillic text.
          final pdf = String.fromCharCodes(bytes);
          expect(
            pdf.contains('/FontFile2') && pdf.contains('/ToUnicode'),
            isTrue,
            reason: 'Missing embedded Unicode font for ${style.name}/${layout.name}',
          );
          expect(
            bytes.length,
            greaterThan(1500),
            reason: 'PDF failed for debt=$debt overpayment=$overpayment style=$style layout=$layout',
          );
        }
      }
    }
  });
}
