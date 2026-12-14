import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/gis_pretrial_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';

class _Device extends Fake implements DeviceIdService {}

const _version = '2026-12-14T10:20:30.123456Z';
const _pdfSha =
    '70d7a4a010b0591aecc04107abff8730ce41d1b4f5f1e797d8909af07681ca96';
const _summary = {
  'id': 42,
  'account_number': '00042',
  'fio': 'Петров Пётр',
  'address': 'Дом 1',
};
const _incident = {
  'id': 7,
  'updated_at': _version,
  'gis_appeal_guid': '00000000-0000-0000-0000-000000000007',
  'gis_answer_text': 'Ответ',
  'account_id': 42,
  'gis_answer_pretrial_enabled': true,
  'gis_answer_pretrial_attachment_id': 27,
  'gis_answer_pretrial_debt_notice_id': 52,
  'gis_answer_pretrial_amount': '1234.56',
  'gis_answer_pretrial_deadline': '2027-01-03',
  'gis_answer_pretrial_include_breakdown': false,
  'gis_answer_pretrial_text': 'Уведомление',
  'gis_answer_full_text':
      'Ответ\n\n========================================\n\nУведомление',
  'gis_answer_pretrial_period_date': '2026-11-01',
  'gis_answer_pretrial_generated_at': '2026-12-14T10:20:30Z',
  'gis_answer_pretrial_status': 'draft',
  'gis_answer_pretrial_pdf_sha256': _pdfSha,
};

void main() {
  test(
    'v35 → v36 сохраняет ответ и не подключает уведомление автоматически',
    () async {
      final db = AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (sqlite) {
            sqlite.execute('PRAGMA user_version = 35;');
            sqlite.execute('''
        CREATE TABLE incidents (
          backend_id INTEGER PRIMARY KEY, gis_answer_text TEXT, gis_appeal_guid TEXT
        );
        INSERT INTO incidents VALUES (7, 'Черновик', 'guid');
      ''');
          },
        ),
      );
      addTearDown(db.close);
      final original = await db.select(db.incidents).getSingle();
      expect(original.backendId, 7);
      expect(original.gisAnswerText, 'Черновик');
      expect(original.gisAnswerPretrialEnabled, isFalse);
      expect(original.gisAnswerPretrialIncludeBreakdown, isTrue);
      expect(original.gisAnswerPretrialAmount, isNull);
      expect(original.accountId, isNull);
      expect(original.gisAnswerFullText, isNull);

      final repo = SyncRepository(db);
      await repo.upsertIncidents([IncidentResponse.fromJson(_incident)]);
      final snapshot = (await repo.watchIncidentById(7).first)!.toJson();
      for (final entry in _incident.entries) {
        expect(
          snapshot[entry.key],
          entry.key == 'gis_answer_pretrial_amount' ? 1234.56 : entry.value,
          reason: entry.key,
        );
      }
      expect(await repo.incidentBaseVersion(7), _version);
      // После снятия права account.read новый ответ уже не содержит финансов.
      await repo.upsertIncidents([
        IncidentResponse.fromJson({
          'id': 7,
          'gis_appeal_guid': 'guid',
          'gis_answer_pretrial_enabled': true,
        }),
      ]);
      final redacted = (await repo.watchIncidentById(7).first)!;
      expect(redacted.gisAnswerPretrialEnabled, isTrue);
      expect(redacted.accountId, isNull);
      expect(redacted.gisAnswerPretrialAmount, isNull);
      expect(redacted.gisAnswerPretrialText, isNull);
      expect(redacted.gisAnswerFullText, isNull);
    },
  );

  test('Обычный PUT не меняет ЛС, явный null и настройки не теряются', () {
    expect(IncidentUpdate(title: 'Тема').toJson(), {'title': 'Тема'});
    final update = {
      'account_id': null,
      'gis_answer_pretrial_enabled': false,
      'gis_answer_pretrial_deadline': '2027-01-10',
      'gis_answer_pretrial_include_breakdown': false,
      'gis_answer_pretrial_regenerate': true,
      'gis_answer_pretrial_confirm_recipient': true,
      'gis_answer_pretrial_expected_text_sha256': 'a' * 64,
      'boiler_house_id': null,
    };
    expect(IncidentUpdate.fromJson(update).toJson(), update);
    expect(
      IncidentUpdate.fromJson(_incident).toJson(),
      isNot(contains('gis_answer_pretrial_text')),
    );
  });

  test('Разделитель появляется только между непустыми частями ответа', () {
    expect(composeGisAnswer(' Ответ ', '\n'), 'Ответ');
    expect(composeGisAnswer('  ', 'Уведомление'), 'Уведомление');
    expect(
      composeGisAnswer(' Ответ ', 'Уведомление'),
      _incident['gis_answer_full_text'],
    );
    expect(
      () =>
          GisPretrialPreview.fromJson({'eligible': true, 'debt_amount': 'NaN'}),
      throwsFormatException,
    );
    expect(
      GisPretrialPreview.fromJson({
        'eligible': false,
        'reason': 'no_account',
      }).eligible,
      isFalse,
    );
  });

  group('Сервис ГИС ЖКХ', () {
    late AppDatabase db;
    late Dio dio;
    late IncidentService service;
    late RequestOptions request;
    late dynamic payload;
    late bool cached;
    late int code;
    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      cached = false;
      code = 200;
      dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              request = options;
              final response = Response<dynamic>(
                requestOptions: options,
                statusCode: code,
                data: payload,
                extra: {offlineCacheExtraKey: cached},
              );
              if (code >= 400) {
                handler.reject(
                  DioException(requestOptions: options, response: response),
                );
              } else {
                handler.resolve(response);
              }
            },
          ),
        );
      service = IncidentService(dio, SyncRepository(db), _Device());
    });
    tearDown(() async {
      dio.close();
      await db.close();
    });

    test(
      'Поиск и предпросмотр используют свежий ответ без HTTP-кэша',
      () async {
        payload = {
          'candidates': [_summary],
        };
        final results = await service.searchGisPretrialAccounts(7, ' Петров ');
        expect(results.single.accountNumber, '00042');
        expect(request.path, '/incidents/7/gis-pretrial/preview');
        expect(request.queryParameters, {'search': 'Петров'});
        expect(request.extra[offlineNoStoreExtraKey], true);
        payload = {
          'eligible': true,
          'stale': true,
          'debt_amount': '1 002,50',
          'account_summary': _summary,
          'service_breakdown': [
            {'service': 'ГВС', 'amount': '1002.50'},
          ],
          'warnings': [
            {
              'code': 'stale_amount',
              'severity': 'warning',
              'message': 'Обновите PDF',
            },
          ],
          'pretrial_text_preview': 'Текст',
          'answer_separator': '\n---\n',
        };
        final preview = await service.getGisPretrialPreview(
          7,
          deadline: DateTime(2027, 1, 3),
        );
        expect(request.queryParameters, {
          'deadline': '2027-01-03',
          'include_breakdown': true,
        });
        expect(preview.stale, isTrue);
        expect(preview.warnings.single.code, 'stale_amount');
        expect(preview.debtAmount, 1002.50);
        expect(preview.serviceBreakdown.single.amount, 1002.50);
        expect(preview.accountSummary!.id, 42);
        expect(preview.composeAnswer('Ответ'), 'Ответ\n---\nТекст');
        cached = true;
        await expectLater(service.getGisPretrialPreview(7), throwsStateError);
      },
    );

    test(
      'PDF не выдаёт HTML и старый файл, сохраняет сообщение ошибки API',
      () async {
        payload = utf8.encode('%PDF-1.7');
        final bytes = await service.downloadGisPretrialPdfPreview(
          7,
          includeBreakdown: false,
        );
        expect(request.path, '/incidents/7/gis-pretrial/pdf-preview');
        expect(request.responseType, ResponseType.bytes);
        expect(request.queryParameters, {'include_breakdown': false});
        expect(request.extra[offlineNoStoreExtraKey], true);
        expect(bytes, payload);
        cached = true;
        await expectLater(
          service.downloadGisPretrialPdfPreview(7),
          throwsStateError,
        );
        cached = false;
        payload = utf8.encode('<html>');
        await expectLater(
          service.downloadGisPretrialPdfPreview(7),
          throwsFormatException,
        );
        code = 400;
        payload = utf8.encode('{"detail":"Задолженности нет"}');
        await expectLater(
          service.downloadGisPretrialPdfPreview(7),
          throwsA(
            isA<DioException>().having(
              (e) => e.response?.data['detail'],
              'detail',
              'Задолженности нет',
            ),
          ),
        );
      },
    );

    test(
      'Подтверждение события требует сервера, версии, сохранённого PDF и обновляет Drift',
      () async {
        Future<IncidentResponse> send() => service.confirmGisPretrial(
          7,
          status: 'sent',
          eventDate: DateTime(2026, 12, 16),
          evidence: ' Запись № 21 ',
          pdfSha256: _pdfSha,
          debtNoticeId: 52,
          ifUnmodifiedSince: _version,
        );
        payload = {..._incident, 'gis_answer_pretrial_status': 'sent'};
        await send();
        expect(request.path, '/incidents/7/gis-pretrial/confirm');
        expect(request.method, 'POST');
        expect(request.extra[offlineBypassExtraKey], true);
        expect(request.headers['If-Unmodified-Since'], _version);
        expect(request.data, {
          'status': 'sent',
          'event_date': '2026-12-16',
          'evidence': 'Запись № 21',
          'pdf_sha256': _pdfSha,
          'debt_notice_id': 52,
        });
        payload = _incident;
        await expectLater(send(), throwsFormatException);
        cached = true;
        await expectLater(send(), throwsStateError);
        expect(
          (await db.select(db.incidents).getSingle()).gisAnswerPretrialStatus,
          'sent',
        );
      },
    );

    test('Вложение открывается только при совпадении SHA-256', () async {
      payload = utf8.encode('%PDF-1.7\nОригинал');
      final hash = sha256.convert(payload as List<int>).toString();
      expect(await service.downloadGisPretrialAttachment(7, 27, hash), payload);
      expect(request.path, '/incidents/7/attachments/27/file');
      expect(request.extra[offlineNoStoreExtraKey], true);
      payload = utf8.encode('%PDF-1.7\nЗамена');
      await expectLater(
        service.downloadGisPretrialAttachment(7, 27, hash),
        throwsFormatException,
      );
      await expectLater(
        service.downloadGisPretrialAttachment(7, 27, null),
        throwsStateError,
      );
    });

    test(
      'PUT смены и отвязки передаёт версию, 409 не затирает сохранённую запись',
      () async {
        payload = _incident;
        await service.linkIncidentAccount(7, 42, ifUnmodifiedSince: _version);
        expect(request.method, 'PUT');
        expect(request.path, '/incidents/7');
        expect(request.data, {'account_id': 42});
        expect(request.headers['If-Unmodified-Since'], _version);
        code = 409;
        payload = {'detail': 'Обновите данные'};
        await expectLater(
          service.linkIncidentAccount(7, null, ifUnmodifiedSince: _version),
          throwsA(isA<DioException>()),
        );
        expect(request.data, {'account_id': null});
        expect((await db.select(db.incidents).getSingle()).accountId, 42);
      },
    );
  });
}
