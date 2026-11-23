import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';

void main() {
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
