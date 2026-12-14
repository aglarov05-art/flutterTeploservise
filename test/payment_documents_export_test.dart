import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';

void main() {
  group('Параметры документов о взыскании', () {
    test('отклоняет несуществующие даты и срок оплаты раньше уведомления', () {
      expect(parseRuDate('2026-02-29'), isNull);
      expect(parseRuDate('31.04.2026'), isNull);
      expect(parseRuDate('2024-02-29'), DateTime(2024, 2, 29));
      expect(validateLegalExportParams({
        'notice_date': '14.12.2026',
        'deadline': '01.12.2026',
      }), contains('раньше'));
      expect(validateLegalExportParams({
        'notice_date': '14.12.2026',
        'deadline': '29.12.2026',
      }), isNull);
    });

    test('не указывает будущую дату для текущего месяца', () {
      final period = computeDefaultCourtOrderPeriod(
        availablePeriodsIso: const ['2026-04-01', '2026-12-01'],
        now: DateTime(2026, 12, 14),
      );
      expect(period.periodFrom, '01.04.2026');
      expect(period.periodTo, '14.12.2026');
    });

    test('Заявление учитывает оплаты после последнего ПД', () {
      for (final selected in [null, '2026-11-01']) {
        final period = computeDefaultCourtOrderPeriod(
          selectedPeriodIso: selected,
          availablePeriodsIso: const ['2024-01-01', '2026-11-01', '2027-02-01'],
          now: DateTime(2026, 12, 14),
        );
        expect(period.periodFrom, '01.01.2024');
        expect(period.periodTo, '14.12.2026');
      }
      expect(computeDefaultCourtOrderPeriod(
        selectedPeriodIso: '2026-10-01',
        availablePeriodsIso: const ['2026-10-01', '2026-11-01'],
        now: DateTime(2026, 12, 14),
      ).periodTo, '31.10.2026');
      expect(computeDefaultCourtOrderPeriod(
        selectedPeriodIso: '2027-02-01',
        now: DateTime(2026, 12, 14),
      ).periodTo, '14.12.2026');
    });

    test('проверяет период, фильтры, тариф и ручную оплату до отправки', () {
      const valid = {
        'period_from': '01.02.2026',
        'period_to': '30.04.2026',
        'penalty_rate_mode': 'JKU',
        'partial_payment_date': '30.04.2026',
        'partial_payment_amount': '531.12',
      };
      expect(validateLegalExportParams(valid), isNull);
      for (final entry in [
        {'period_from': '01.05.2026'},
        {'tariff_per_sqm': 'NaN'},
        {'penalty_rate_mode': 'UD'},
        {'partial_payment_date': '01.05.2026'},
        {'partial_payment_amount': '0'},
        {'partial_payment_date': ''},
      ]) {
        expect(validateLegalExportParams({...valid, ...entry}), isNotNull);
      }
      expect(validateLegalExportParams(
        valid, selectedPeriodIso: '2026-05-01',
      ), contains('месяц'));
      expect(validateLegalExportParams(
        {...valid, 'exclude_court_decisions': 'true'}, hasCourtDecision: true,
      ), contains('судебным решением'));
    });
  });

  group('sanitizeExportField', () {
    test('удаляет CR (%0D) и управляющие символы из ИНН и БИК', () {
      expect(sanitizeExportField('\r7707083893'), '7707083893');
      expect(sanitizeExportField('\r040702615\n'), '040702615');
      expect(sanitizeExportField('  ТСН\x00 "РИАЛ"\x0B '), 'ТСН "РИАЛ"');
      expect(sanitizeExportField(null), '');
    });

    test('сохраняет переносы строк при keepNewlines: true', () {
      expect(
        sanitizeExportField('БИК: \r040702615\r\nИНН: 7707083893\x00', keepNewlines: true),
        'БИК: 040702615\nИНН: 7707083893',
      );
    });
  });

  group('exportMimeTypeForExt', () {
    test('возвращает корректные MIME-типы для zip, docx, pdf и xlsx', () {
      expect(exportMimeTypeForExt('zip'), 'application/zip');
      expect(
        exportMimeTypeForExt('docx'),
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      );
      expect(exportMimeTypeForExt('pdf'), 'application/pdf');
      expect(exportMimeTypeForExt('xml'), 'application/xml');
      expect(exportMimeTypeForExt('json'), 'application/json');
      expect(
        exportMimeTypeForExt('xlsx'),
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      );
    });
  });

  group('formatPaymentExportError', () {
    final reqOpts = RequestOptions(
      path: '/payment-documents/export/court-order',
      baseUrl: 'https://standart.teploservis05.ru/api/v1',
    );

    test('превращает HttpException Connection closed в понятное сообщение без URL', () {
      final err = DioException(
        requestOptions: reqOpts,
        type: DioExceptionType.unknown,
        error: HttpException(
          'Connection closed while receiving data',
          uri: Uri.parse(
            'https://standart.teploservis05.ru/api/v1/payment-documents/export/court-order?org_inn=%0D7707083893',
          ),
        ),
      );
      final msg = formatPaymentExportError(err);
      expect(msg, contains('Соединение с сервером прервано'));
      expect(msg, isNot(contains('standart.teploservis05.ru')));
      expect(msg, isNot(contains('org_inn')));
    });

    test('декодирует JSON detail из байтов ответа 400', () {
      final bodyBytes = utf8.encode(
        jsonEncode({'detail': 'Нет должников по заданным фильтрам'}),
      );
      final err = DioException(
        requestOptions: reqOpts,
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: reqOpts,
          statusCode: 404,
          data: bodyBytes,
        ),
      );
      expect(
        formatPaymentExportError(err),
        'Нет должников по заданным фильтрам',
      );
    });

    test('обрабатывает 502 и receiveTimeout без дампа URL', () {
      final err502 = DioException(
        requestOptions: reqOpts,
        type: DioExceptionType.badResponse,
        response: Response(requestOptions: reqOpts, statusCode: 502),
      );
      expect(formatPaymentExportError(err502), contains('HTTP 502'));

      final errTimeout = DioException(
        requestOptions: reqOpts,
        type: DioExceptionType.receiveTimeout,
      );
      expect(formatPaymentExportError(errTimeout), contains('Превышено время ожидания'));
    });
  });

  group('detectExportExtension & formatDownloadProgress', () {
    test('переключает расширение на zip, если сервер отдал многотомный ZIP вместо PDF/DOCX', () {
      expect(
        detectExportExtension(
          fallbackExt: 'pdf',
          contentType: 'application/zip',
          contentDisposition: 'attachment; filename=dosudebnoye_20261123.zip',
        ),
        'zip',
      );
      expect(
        detectExportExtension(
          fallbackExt: 'docx',
          contentType: 'application/zip',
        ),
        'zip',
      );
      expect(
        detectExportExtension(
          fallbackExt: 'pdf',
          contentType: 'application/pdf',
          contentDisposition: 'attachment; filename=dosudebnoye_20261123.pdf',
        ),
        'pdf',
      );
    });

    test('форматирует прогресс загрузки в Б / КБ / МБ', () {
      expect(formatDownloadProgress(512), '512 Б');
      expect(formatDownloadProgress(2048), '2 КБ');
      expect(formatDownloadProgress(5 * 1024 * 1024), '5.0 МБ');
      expect(formatDownloadProgress(150 * 1024 * 1024), '150 МБ');
    });
  });
}
