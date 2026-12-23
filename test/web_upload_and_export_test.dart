import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart' show AppDatabase;
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/accounts_bulk_service.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/comment_service.dart';
import 'package:teploservice_flutter/services/data_import_service.dart';
import 'package:teploservice_flutter/services/gis_service.dart';
import 'package:teploservice_flutter/services/incident_report_service.dart';
import 'package:teploservice_flutter/services/meter_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';

class _MockDioAdapter implements HttpClientAdapter {
  RequestOptions? lastRequest;
  List<int> responseBytes = utf8.encode('{}');
  Map<String, List<String>> responseHeaders = {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  };

  void replyJson(Map<String, dynamic> body) {
    responseBytes = utf8.encode(jsonEncode(body));
    responseHeaders = {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    };
  }

  void replyBytes(
    List<int> bytes, {
    Map<String, List<String>>? headers,
  }) {
    responseBytes = bytes;
    responseHeaders = headers ??
        {
          Headers.contentTypeHeader: ['application/octet-stream'],
        };
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastRequest = options;
    return ResponseBody.fromBytes(
      responseBytes,
      200,
      headers: responseHeaders,
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
      if (call.method == 'getTemporaryDirectory' ||
          call.method == 'getApplicationDocumentsDirectory') {
        return Directory.systemTemp.path;
      }
      return null;
    });
  });

  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
  });

  Dio createDio(_MockDioAdapter adapter) {
    final dio = Dio(BaseOptions(baseUrl: 'https://standart.teploservis05.ru/api/v1'));
    dio.httpClientAdapter = adapter;
    return dio;
  }

  group('UploadFile', () {
    test('creates MultipartFile from bytes with filename and unique key', () async {
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final file = UploadFile(name: 'export.xlsx', bytes: bytes);

      expect(file.hasBytes, isTrue);
      expect(file.key, equals('export.xlsx:4'));

      final multipart = await file.toMultipartFile();
      expect(multipart.filename, equals('export.xlsx'));
      expect(multipart.length, equals(4));
    });

    test('fromPath resolves filename on Unix and Windows separators', () {
      final unix = UploadFile.fromPath('/tmp/data/houses.xlsx');
      final win = UploadFile.fromPath(r'C:\Users\op\notices.zip');

      expect(unix.name, equals('houses.xlsx'));
      expect(unix.key, equals('/tmp/data/houses.xlsx'));
      expect(win.name, equals('notices.zip'));
    });
  });

  group('GisService Web-compatible bytes & UploadFile', () {
    test('downloadBlank returns bytes, decoded filename and export headers', () async {
      final adapter = _MockDioAdapter();
      final payload = [0x50, 0x4B, 0x03, 0x04, 0x01, 0x02];
      adapter.replyBytes(
        payload,
        headers: {
          Headers.contentTypeHeader: [
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          ],
          'content-disposition': [
            "attachment; filename*=utf-8''%D0%A8%D0%B0%D0%B1%D0%BB%D0%BE%D0%BD%20%D0%9C%D0%9A%D0%94.xlsx",
          ],
          'x-export-exported': ['12'],
          'x-export-skipped': ['1'],
          'x-export-warnings': [Uri.encodeComponent('Нет ФИАС у дома #5')],
        },
      );

      final service = GisService(createDio(adapter));
      final result = await service.downloadBlank('mkd');

      expect(result.bytes, equals(Uint8List.fromList(payload)));
      expect(result.fileName, equals('Шаблон МКД.xlsx'));
      expect(result.exported, equals(12));
      expect(result.skipped, equals(1));
      expect(result.warnings, equals(['Нет ФИАС у дома #5']));
    });

    test('GIS preserves ZIP downloads without Content-Disposition', () async {
      final adapter = _MockDioAdapter();
      final dio = createDio(adapter);
      final gis = GisService(dio);
      adapter.replyBytes([80, 75, 3, 4], headers: {
        Headers.contentTypeHeader: ['application/zip'],
        'x-export-exported': ['5001'],
      });
      final period = DateTime(2026, 11, 18);
      final result = await gis.exportPaymentDocuments(period: period);
      expect(result.fileName, endsWith('.zip'));
      expect(result.isArchive, isTrue);
      expect(result.bytes, [80, 75, 3, 4]);
      expect(result.exported, 5001);
      expect(adapter.lastRequest!.queryParameters, {'period': '2026-11-01'});
      final meters = await MeterService(dio).exportGisInfo();
      expect(meters.fileName, endsWith('.zip'));
      expect(adapter.lastRequest!.queryParameters['only_valid'], isTrue);
    });

    test('GIS answers can be downloaded again without a new mark', () async {
      final adapter = _MockDioAdapter();
      final gis = GisService(createDio(adapter));
      adapter.replyBytes([1, 2], headers: {
        'x-export-warnings': [Uri.encodeComponent('Ответ слишком длинный')],
      });
      final first = await gis.exportAnswers(onlyUnsent: true);
      expect(adapter.lastRequest!.queryParameters, {
        'only_unsent': true,
        'mark_sent': true,
      });
      expect(first.hasIssues, isTrue);
      expect(first.warnings.single, 'Ответ слишком длинный');
      await gis.exportAnswers(markSent: false);
      expect(adapter.lastRequest!.queryParameters, {
        'only_unsent': false,
        'mark_sent': false,
      });
    });

    test('importUpload and importPortalBundleFiles send FormData from bytes', () async {
      final adapter = _MockDioAdapter();
      adapter.replyJson({
        'created': 3,
        'updated': 2,
        'skipped': 0,
        'errors': [],
        'errors_total': 0,
        'warnings': [],
      });

      final service = GisService(createDio(adapter));
      final upload = UploadFile(
        name: 'houses.xlsx',
        bytes: Uint8List.fromList([1, 2, 3]),
      );

      final res = await service.importUpload('mkd', upload, fillEmptyOnly: true);
      expect(res.created, equals(3));
      expect(res.updated, equals(2));
      expect(adapter.lastRequest!.path, equals('/gis/import/houses'));
      expect(adapter.lastRequest!.data, isA<FormData>());
      final form = adapter.lastRequest!.data as FormData;
      expect(form.files.single.value.filename, equals('houses.xlsx'));

      adapter.replyJson({'matched': 5});
      final bundle = await service.importPortalBundleFiles([upload]);
      expect(bundle['matched'], equals(5));
      expect(adapter.lastRequest!.path, equals('/gis/import/portal-bundle'));
    });

    test('exportAcknowledgments with noticesUpload posts multipart file', () async {
      final adapter = _MockDioAdapter();
      adapter.replyBytes([10, 20, 30]);

      final service = GisService(createDio(adapter));
      final upload = UploadFile(
        name: 'notices.zip',
        bytes: Uint8List.fromList([9, 8, 7]),
      );
      final res = await service.exportAcknowledgments(noticesUpload: upload);

      expect(adapter.lastRequest!.method, equals('POST'));
      expect(adapter.lastRequest!.path, equals('/gis/export/acknowledgments'));
      expect(res.bytes, equals(Uint8List.fromList([10, 20, 30])));
    });
  });

  group('AccountsBulkService & DataImportService bytes/UploadFile', () {
    test('Имя реестра идёт в форму файла или в корень JSON только при заполнении', () async {
      final adapter = _MockDioAdapter();
      final service = AccountsBulkService(createDio(adapter));
      final file = UploadFile(name: 'ЛС.xlsx', bytes: Uint8List(4));
      const rows = [{'apartment': '17'}];
      for (final name in [null, '   ', '  Отдел продаж  ']) {
        await service.importUploadFile(
          file: file,
          registryName: name,
          numberTemplate: '{apt}',
          premisesType: 'Жилое помещение',
          accountType: 'ЛС УО',
        );
        final upload = adapter.lastRequest!;
        expect(upload.path, '/accounts/import-apartments/file');
        expect(upload.queryParameters, isNot(contains('registry_name')));
        final fields = Map.fromEntries((upload.data as FormData).fields);
        await service.importRows(
          rows: rows,
          registryName: name,
          numberTemplate: '{apt}',
          premisesType: 'Жилое помещение',
          accountType: 'ЛС УО',
        );
        expect(adapter.lastRequest!.path, '/accounts/import-apartments/multi');
        final body = adapter.lastRequest!.data as Map;
        expect(body['apartments'], rows);
        for (final payload in [fields, body]) {
          if (name == null || name.trim().isEmpty) {
            expect(payload, isNot(contains('registry_name')));
          } else {
            expect(payload['registry_name'], 'Отдел продаж');
          }
        }
      }
    });

    test('Слишком длинное или многострочное имя реестра не отправляется', () async {
      final adapter = _MockDioAdapter();
      final service = AccountsBulkService(createDio(adapter));
      for (final name in ['Продажи\n2026', 'А' * 141]) {
        await expectLater(
          service.importRows(
            rows: const [{'apartment': '7'}],
            registryName: name,
            numberTemplate: '{apt}',
            premisesType: 'Жилое помещение',
            accountType: 'ЛС УО',
          ),
          throwsArgumentError,
        );
      }
      expect(adapter.lastRequest, isNull);
    });

    test('downloadTemplateBytes & previewUploadFile work without filesystem', () async {
      final adapter = _MockDioAdapter();
      adapter.replyBytes([1, 3, 5, 7]);
      final service = AccountsBulkService(createDio(adapter));

      final tpl = await service.downloadTemplateBytes(prefill: true);
      expect(tpl.bytes, equals(Uint8List.fromList([1, 3, 5, 7])));
      expect(tpl.fileName.endsWith('.xlsx'), isTrue);

      adapter.replyJson({
        'count': 2,
        'rows': [],
        'columns': {},
        'warnings': [],
        'multi_house': false,
      });
      final upload = UploadFile(
        name: 'apts.xlsx',
        bytes: Uint8List.fromList([4, 5, 6]),
      );
      final parsed = await service.previewUploadFile(upload);
      expect(parsed.count, equals(2));
      expect(adapter.lastRequest!.path, equals('/accounts/import-apartments/preview'));
    });

    test('DataImportService previewUpload and uploadFile use UploadFile bytes', () async {
      final adapter = _MockDioAdapter();
      final service = DataImportService(createDio(adapter));
      final upload = UploadFile(
        name: 'boilerhouses.json',
        bytes: Uint8List.fromList(utf8.encode('[]')),
      );

      adapter.replyJson({
        'format': 'boilerhouses_json',
        'entities': {'BoilerHouse': 4},
      });
      final preview = await service.previewUpload(upload);
      expect(preview.totalRecords, equals(4));
      expect(adapter.lastRequest!.path, equals('/data-import/preview'));

      adapter.replyJson({
        'format': 'boilerhouses_json',
        'entities': [],
        'total_created': 4,
        'total_updated': 0,
        'total_skipped': 0,
        'warnings': [],
        'warnings_total': 0,
      });
      final result = await service.uploadFile(upload);
      expect(result.totalCreated, equals(4));
      expect(adapter.lastRequest!.path, equals('/data-import/upload'));
    });
  });

  group('Chat attachments, BoilerHouse photo, IncidentReport bytes', () {
    test('CommentService.postCommentWithAttachmentBytes sends multipart + idempotency', () async {
      final adapter = _MockDioAdapter();
      adapter.replyJson({
        'id': 99,
        'incident_id': 7,
        'text': 'Фото утечки',
        'created_at': '2026-11-25T00:00:00Z',
        'attachment_name': 'leak.jpg',
        'attachment_url': '/api/v1/incidents/7/comments/99/attachment',
      });

      final service = CommentService(createDio(adapter));
      final comment = await service.postCommentWithAttachmentBytes(
        7,
        bytes: [0xFF, 0xD8, 0xFF],
        fileName: 'leak.jpg',
        text: 'Фото утечки',
        clientMessageId: 'msg-uuid-1',
      );

      expect(comment.id, equals(99));
      expect(adapter.lastRequest!.path, equals('/incidents/7/comments/with-attachment'));
      expect(adapter.lastRequest!.headers['Idempotency-Key'], equals('msg-uuid-1'));
      final form = adapter.lastRequest!.data as FormData;
      expect(form.files.single.value.filename, equals('leak.jpg'));
    });

    test('BoilerHouseService.uploadBoilerHousePhotoBytes posts bytes multipart', () async {
      final adapter = _MockDioAdapter();
      adapter.replyJson({
        'id': 11,
        'url': '/uploads/photos/boiler_house/3/boiler_11.jpg',
        'created_at': '2026-11-25T00:00:00Z',
      });

      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      final dio = createDio(adapter);
      final service = BoilerHouseService(dio, repo);
      final photo = await service.uploadBoilerHousePhotoBytes(
        3,
        [0xFF, 0xD8, 0xFF],
        filename: 'boiler.jpg',
        deviceId: 'web-browser-1',
      );

      expect(photo.id, equals(11));
      final saved = await db.select(db.boilerPhotos).getSingle();
      expect(saved.boilerHouseId, 3);
      expect(saved.backendId, 11);
      final key = OfflineCacheInterceptor.cacheKey(
        RequestOptions(baseUrl: dio.options.baseUrl, path: photo.url),
      );
      final cached = await repo.getPhotoBytes('http:$key');
      expect(cached?.bytes, orderedEquals([0xFF, 0xD8, 0xFF]));
      expect(adapter.lastRequest!.path, equals('/boiler-houses/3/photos/'));
      final form = adapter.lastRequest!.data as FormData;
      expect(form.files.single.value.filename, equals('boiler.jpg'));
    });

    test('IncidentReportService.downloadShiftPdfBytes decodes filename and bytes', () async {
      final adapter = _MockDioAdapter();
      final pdfBytes = utf8.encode('%PDF-1.4 test');
      adapter.replyBytes(
        pdfBytes,
        headers: {
          Headers.contentTypeHeader: ['application/pdf'],
          'content-disposition': [
            "attachment; filename*=utf-8''%D0%9E%D1%82%D1%87%D1%91%D1%82%20%D1%81%D0%BC%D0%B5%D0%BD%D1%8B.pdf",
          ],
        },
      );

      final service = IncidentReportService(createDio(adapter));
      final res = await service.downloadShiftPdfBytes(shiftDate: '2026-11-25');

      expect(res.bytes, equals(Uint8List.fromList(pdfBytes)));
      expect(res.fileName, equals('Отчёт смены.pdf'));
      expect(adapter.lastRequest!.path, equals('/incident-reports/shift'));
    });
  });
}
