import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:teploservice_flutter/utils/cp1251.dart';
import 'package:teploservice_flutter/utils/pdf_qr.dart';

/// QR в PDF-чеке: векторный, из CP1251-байтов, на белом поле с тихой зоной.
///
/// Раньше вставлялась PNG с прозрачным фоном без тихой зоны (80 pt) — банки
/// её не читали. Читаемость проверена декодером Apple Vision по отрисованному
/// PDF; здесь — что в код уходят именно байты CP1251, а не UTF-8 строки.
void main() {
  const payload = 'ST00011|Name=ООО «Теплосервис»|PersonalAcc=40702810860310001234|'
      'BankName=ОТДЕЛЕНИЕ N8590 СБЕРБАНКА|BIC=048209631|CorrespAcc=30101810907020000615|'
      'PayeeINN=0541012345|KPP=057201001|PersAcc=123456789|Sum=1234567|Purpose=Оплата ЖКУ';

  test('код строится из тех же байтов и на белом поле', () {
    final bytes = cp1251Encode(payload);
    final widget = pdfQrCode(bytes) as pw.Container;
    expect((widget.decoration as pw.BoxDecoration).color, PdfColors.white,
        reason: 'белое поле: прозрачный фон в тёмных просмотрщиках становился чёрным');
    final barcode = widget.child as pw.BarcodeWidget;
    expect(barcode.data, bytes, reason: 'байты CP1251 как есть, без utf8.encode');
    expect(barcode.drawText, isFalse);
    expect(widget.padding, isNotNull, reason: 'тихая зона вокруг кода');
  });

  test('PDF с QR собирается', () async {
    final doc = pw.Document()
      ..addPage(pw.Page(
        pageFormat: PdfPageFormat.a5,
        build: (_) => pw.Center(child: pdfQrCode(cp1251Encode(payload))),
      ));
    final bytes = await doc.save();
    expect(bytes.length, greaterThan(1000));
  });
}
