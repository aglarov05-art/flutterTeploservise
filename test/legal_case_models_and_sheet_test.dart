import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/legal_case_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/services/legal_case_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/widgets/legal_case_badge.dart';
import 'package:teploservice_flutter/widgets/legal_case_sheet.dart';

class _StaticPermissionNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snapshot;
  _StaticPermissionNotifier(this._snapshot);

  @override
  PermissionSnapshot build() => _snapshot;
}

class _FakeDioAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  _FakeDioAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(
  Object body, {
  int statusCode = 200,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      ...?headers,
    },
  );
}

Map<String, dynamic> _sampleDetailJson({
  int accountId = 42,
  int id = 7,
  int cycleNumber = 1,
  String stage = 'none',
  bool hasCourtDecision = false,
  String recoveryStatus = 'unrecovered',
  String? updatedAt = '2026-12-04T10:00:00Z',
  String? courtDecisionFileName,
  String? courtDecisionFileMime,
  int? courtDecisionFileSize,
  List<Map<String, dynamic>> events = const [],
}) {
  final isRecovered = recoveryStatus != 'unrecovered';
  final isActiveDecision =
      stage == 'court_decision' && hasCourtDecision && !isRecovered;
  return {
    'id': id,
    'account_id': accountId,
    'organization_id': 1,
    'cycle_number': cycleNumber,
    'stage': stage,
    'has_court_decision': hasCourtDecision,
    'recovery_status': recoveryStatus,
    'is_active_court_decision': isActiveDecision,
    'is_recovered': isRecovered,
    'pretrial_sent_date': stage != 'none' ? '2026-11-01' : null,
    'pretrial_delivered_date':
        (stage == 'pretrial_delivered' ||
                stage == 'court_filed' ||
                stage == 'court_decision')
            ? '2026-11-05'
            : null,
    'pretrial_delivery_method': 'hand',
    'court_filed_date':
        (stage == 'court_filed' || stage == 'court_decision')
            ? '2026-11-20'
            : null,
    'court_name': 'Судебный участок № 12',
    'case_number': '2-415/2026',
    'court_decision_date': stage == 'court_decision' ? '2026-12-01' : null,
    'court_decision_number': stage == 'court_decision' ? 'СП-2026-415' : null,
    'decision_file_original_name': courtDecisionFileName,
    'decision_file_mime_type': courtDecisionFileMime,
    'decision_file_size_bytes': courtDecisionFileSize,
    'has_decision_file': courtDecisionFileName != null,
    'recovered_at': isRecovered ? '2026-12-04T11:30:00Z' : null,
    'recovery_method': recoveryStatus == 'recovered_auto'
        ? 'auto_payment'
        : (recoveryStatus == 'recovered_manual' ? 'fssp' : null),
    'current_debt': isRecovered ? 0.0 : 48350.75,
    'account_number': '100042',
    'fio': 'Магомедов Запир Гамидович',
    'address': 'г. Махачкала, ул. Ленина, д. 10, кв. 5',
    'updated_at': updatedAt,
    'events': events,
  };
}

class _FakeLegalCaseService extends LegalCaseService {
  _FakeLegalCaseService(this.detail) : super(Dio());

  LegalCaseDetail detail;
  Map<String, dynamic>? lastUpdatePayload;
  String? lastIfUnmodifiedSince;
  bool throwConflictOnUpdate = false;
  bool newCycleCalled = false;
  String? uploadedFilename;
  int? uploadedByteLength;

  @override
  Future<LegalCaseDetail> getAccountLegalCase(int accountId) async => detail;

  @override
  Future<LegalCaseDetail> updateAccountLegalCase(
    int accountId,
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    lastUpdatePayload = Map<String, dynamic>.from(payload);
    lastIfUnmodifiedSince = ifUnmodifiedSince;
    if (throwConflictOnUpdate) {
      final serverEntity = _sampleDetailJson(
        accountId: accountId,
        cycleNumber: detail.summary.cycleNumber,
        stage: 'pretrial_delivered',
        updatedAt: '2026-12-04T10:05:00Z',
      );
      throw DioException(
        requestOptions: RequestOptions(path: '/legal-cases/account/$accountId'),
        response: Response(
          requestOptions: RequestOptions(path: '/legal-cases/account/$accountId'),
          statusCode: 409,
          data: {
            'detail': {
              'code': 'version_conflict',
              'message': 'Запись была изменена другим пользователем',
              'updated_at': '2026-12-04T10:05:00Z',
              'current_entity': serverEntity,
            },
          },
        ),
        type: DioExceptionType.badResponse,
      );
    }
    final nextStage =
        payload['stage']?.toString() ?? detail.summary.stage.apiValue;
    final nextHasDec =
        payload['has_court_decision'] as bool? ?? detail.summary.hasCourtDecision;
    final nextRec =
        payload['recovery_status']?.toString() ??
        detail.summary.recoveryStatus.apiValue;
    detail = LegalCaseDetail.fromJson(
      _sampleDetailJson(
        accountId: accountId,
        cycleNumber: detail.summary.cycleNumber,
        stage: nextStage,
        hasCourtDecision: nextHasDec,
        recoveryStatus: nextRec,
        updatedAt: '2026-12-04T12:00:00Z',
      ),
    );
    return detail;
  }

  @override
  Future<LegalCaseDetail> startNewCycle(
    int accountId, {
    Map<String, dynamic>? payload,
    String? ifUnmodifiedSince,
  }) async {
    newCycleCalled = true;
    detail = LegalCaseDetail.fromJson(
      _sampleDetailJson(
        accountId: accountId,
        cycleNumber: detail.summary.cycleNumber + 1,
        stage: 'pretrial_sent',
        hasCourtDecision: false,
        recoveryStatus: 'unrecovered',
        updatedAt: '2026-12-04T13:00:00Z',
      ),
    );
    return detail;
  }

  @override
  Future<LegalCaseDetail> uploadDecisionFile(
    int accountId, {
    required Uint8List bytes,
    required String filename,
    String? ifUnmodifiedSince,
    void Function(int sent, int total)? onSendProgress,
  }) async {
    uploadedFilename = filename;
    uploadedByteLength = bytes.length;
    onSendProgress?.call(bytes.length, bytes.length);
    detail = LegalCaseDetail.fromJson(
      _sampleDetailJson(
        accountId: accountId,
        cycleNumber: detail.summary.cycleNumber,
        stage: detail.summary.stage.apiValue,
        hasCourtDecision: true,
        recoveryStatus: detail.summary.recoveryStatus.apiValue,
        courtDecisionFileName: filename,
        courtDecisionFileMime: 'application/pdf',
        courtDecisionFileSize: bytes.length,
      ),
    );
    return detail;
  }
}

void main() {
  group('LegalCaseSummary model', () {
    test('isActiveCourtDecision true only for unrecovered court_decision with hasCourtDecision', () {
      final active = LegalCaseSummary.fromJson({
        'account_id': 1,
        'stage': 'court_decision',
        'has_court_decision': true,
        'recovery_status': 'unrecovered',
      });
      expect(active.isActiveCourtDecision, isTrue);
      expect(active.isRecovered, isFalse);
      expect(active.isInWork, isTrue);

      final recoveredAuto = LegalCaseSummary.fromJson({
        'account_id': 1,
        'stage': 'court_decision',
        'has_court_decision': true,
        'recovery_status': 'recovered_auto',
      });
      expect(recoveredAuto.isActiveCourtDecision, isFalse);
      expect(recoveredAuto.isRecovered, isTrue);
      expect(recoveredAuto.isInWork, isFalse);

      final recoveredManual = LegalCaseSummary.fromJson({
        'account_id': 1,
        'stage': 'court_decision',
        'has_court_decision': true,
        'recovery_status': 'recovered_manual',
      });
      expect(recoveredManual.isActiveCourtDecision, isFalse);
      expect(recoveredManual.isRecovered, isTrue);
      expect(recoveredManual.isInWork, isFalse);

      final filed = LegalCaseSummary.fromJson({
        'account_id': 1,
        'stage': 'court_filed',
        'has_court_decision': false,
        'recovery_status': 'unrecovered',
      });
      expect(filed.isActiveCourtDecision, isFalse);
      expect(filed.isInWork, isTrue);

      final none = LegalCaseSummary.fromJson({
        'account_id': 1,
        'stage': 'none',
        'has_court_decision': false,
        'recovery_status': 'unrecovered',
      });
      expect(none.isActiveCourtDecision, isFalse);
      expect(none.isInWork, isFalse);
    });

    test('canPreviewDecisionFile true for PDF/JPG/PNG/WEBP and false for DOCX', () {
      final pdf = LegalCaseSummary.fromJson({
        'account_id': 1,
        'stage': 'court_decision',
        'has_court_decision': true,
        'recovery_status': 'unrecovered',
        'decision_file_original_name': 'prikaz.pdf',
        'decision_file_mime_type': 'application/pdf',
        'has_decision_file': true,
      });
      expect(pdf.canPreviewDecisionFile, isTrue);

      final docx = LegalCaseSummary.fromJson({
        'account_id': 1,
        'stage': 'court_decision',
        'has_court_decision': true,
        'recovery_status': 'unrecovered',
        'decision_file_original_name': 'prikaz.docx',
        'decision_file_mime_type':
            'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'has_decision_file': true,
      });
      expect(docx.canPreviewDecisionFile, isFalse);
    });
  });

  group('LegalCaseService HTTP contract', () {
    test('sends If-Unmodified-Since, parses RFC 5987 filename, uses exact archived event path', () async {
      final captured = <RequestOptions>[];
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
      dio.httpClientAdapter = _FakeDioAdapter((options) async {
        captured.add(options);
        if (options.method == 'PUT' && options.path == '/legal-cases/account/42') {
          return _jsonResponse(
            _sampleDetailJson(stage: 'pretrial_sent', accountId: 42),
          );
        }
        if (options.method == 'GET' &&
            options.path == '/legal-cases/account/42/decision-file') {
          return ResponseBody.fromBytes(
            Uint8List.fromList([0x25, 0x50, 0x44, 0x46]),
            200,
            headers: {
              Headers.contentTypeHeader: ['application/pdf'],
              'content-disposition': [
                "attachment; filename=\"fallback.pdf\"; filename*=UTF-8''%D0%A0%D0%B5%D1%88%D0%B5%D0%BD%D0%B8%D0%B5_%D1%81%D1%83%D0%B4%D0%B0.pdf",
              ],
            },
          );
        }
        if (options.method == 'GET' &&
            options.path == '/legal-cases/account/42/events/99/decision-file') {
          return ResponseBody.fromBytes(
            Uint8List.fromList([1, 2, 3, 4]),
            200,
            headers: {
              Headers.contentTypeHeader: ['image/png'],
              'content-disposition': ['attachment; filename="archive_1.png"'],
            },
          );
        }
        return _jsonResponse({'detail': 'not found'}, statusCode: 404);
      });

      final service = LegalCaseService(dio);

      await service.updateAccountLegalCase(
        42,
        {'stage': 'pretrial_sent'},
        ifUnmodifiedSince: '2026-12-04T10:00:00Z',
      );
      expect(
        captured.first.headers['If-Unmodified-Since'],
        '2026-12-04T10:00:00Z',
      );

      final dl = await service.downloadDecisionFile(42);
      expect(dl.filename, 'Решение_суда.pdf');
      expect(dl.mimeType, 'application/pdf');
      expect(dl.bytes, equals(Uint8List.fromList([0x25, 0x50, 0x44, 0x46])));

      final arch = await service.downloadEventArchivedDecisionFile(
        99,
        accountId: 42,
      );
      expect(arch.filename, 'archive_1.png');
      expect(arch.mimeType, 'image/png');
    });
  });

  group('LegalCaseStatusBadge widget', () {
    testWidgets('shows active court decision badge and hides it when recovered_auto or recovered_manual', (tester) async {
      final active = LegalCaseSummary.fromJson({
        'account_id': 42,
        'stage': 'court_decision',
        'has_court_decision': true,
        'recovery_status': 'unrecovered',
      });
      final recoveredAuto = LegalCaseSummary.fromJson({
        'account_id': 42,
        'stage': 'court_decision',
        'has_court_decision': true,
        'recovery_status': 'recovered_auto',
      });
      final pretrial = LegalCaseSummary.fromJson({
        'account_id': 42,
        'stage': 'pretrial_sent',
        'has_court_decision': false,
        'recovery_status': 'unrecovered',
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                LegalCaseStatusBadge(legalCase: active),
                LegalCaseStatusBadge(legalCase: pretrial),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Есть судебное решение'), findsOneWidget);
      expect(find.text('Досудебное отправлено'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                LegalCaseStatusBadge(legalCase: recoveredAuto),
                LegalCaseStatusBadge(
                  legalCase: recoveredAuto,
                  showRecovered: true,
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Есть судебное решение'), findsNothing);
      expect(find.text('Взыскано (авто)'), findsOneWidget);
    });
  });

  group('LegalCaseSheet widget', () {
    PermissionSnapshot allPerms() => const PermissionSnapshot(
          permissions: {
            PermissionKey.legalCaseRead: true,
            PermissionKey.legalCaseUpdate: true,
            PermissionKey.legalCaseUploadDecision: true,
          },
          isLoaded: true,
        );

    testWidgets('RBAC: blocks screen without legal_case.read', (tester) async {
      final fakeService = _FakeLegalCaseService(
        LegalCaseDetail.fromJson(_sampleDetailJson()),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            legalCaseServiceProvider.overrideWithValue(fakeService),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(
                const PermissionSnapshot(permissions: {}, isLoaded: true),
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: LegalCaseSheet(accountId: 42)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Недостаточно прав'), findsOneWidget);
      expect(find.text('Этап 1: Досудебное отправлено'), findsNothing);
    });

    testWidgets('sequential unlocking, default unrecovered on Stage 5, and Web-safe upload validation', (tester) async {
      final fakeService = _FakeLegalCaseService(
        LegalCaseDetail.fromJson(_sampleDetailJson(stage: 'court_filed')),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            legalCaseServiceProvider.overrideWithValue(fakeService),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(allPerms()),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: LegalCaseSheet(
                accountId: 42,
                filePickerOverride: () async => PickedLegalFile(
                  bytes: Uint8List.fromList([0x25, 0x50, 0x44, 0x46, 0x2D]),
                  filename: 'reshenie_42.pdf',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final mainScrollable = find.byType(Scrollable).first;

      // Этап 4 разблокирован из court_filed: включаем тумблер «Есть решение суда» и сохраняем
      final switchFinder = find.byKey(const Key('legal_case_has_decision_switch'));
      await tester.scrollUntilVisible(
        switchFinder,
        250,
        scrollable: mainScrollable,
      );
      expect(find.text('Есть решение суда'), findsOneWidget);
      await tester.tap(switchFinder);
      await tester.pumpAndSettle();

      final saveStage4Btn = find.byKey(const Key('legal_case_stage4_save'));
      await tester.scrollUntilVisible(
        saveStage4Btn,
        250,
        scrollable: mainScrollable,
      );
      await tester.tap(saveStage4Btn);
      await tester.pumpAndSettle();

      // Прокрутим к загрузке файла и загрузим PDF через Uint8List
      final uploadBtn = find.byKey(const Key('legal_case_upload_file_btn'));
      await tester.scrollUntilVisible(
        uploadBtn,
        250,
        scrollable: mainScrollable,
      );
      await tester.tap(uploadBtn);
      await tester.pumpAndSettle();

      expect(fakeService.uploadedFilename, 'reshenie_42.pdf');
      expect(fakeService.uploadedByteLength, 5);
      expect(find.text('reshenie_42.pdf'), findsOneWidget);

      // Статус взыскания по умолчанию — «Не взыскано»
      final stage5Title = find.text('Этап 5: Статус взыскания');
      await tester.scrollUntilVisible(
        stage5Title,
        250,
        scrollable: mainScrollable,
      );
      expect(stage5Title, findsOneWidget);
      final unrecoveredChip = tester.widget<ChoiceChip>(
        find.byKey(const Key('legal_case_recovery_unrecovered')),
      );
      expect(unrecoveredChip.selected, isTrue);
    });

    testWidgets('rejects oversized file (> 25 MB) before sending HTTP request', (tester) async {
      final fakeService = _FakeLegalCaseService(
        LegalCaseDetail.fromJson(
          _sampleDetailJson(stage: 'court_decision', hasCourtDecision: true),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            legalCaseServiceProvider.overrideWithValue(fakeService),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(allPerms()),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: LegalCaseSheet(
                accountId: 42,
                filePickerOverride: () async => PickedLegalFile(
                  bytes: Uint8List(kLegalDecisionMaxFileBytes + 1),
                  filename: 'too_big.pdf',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final uploadBtn = find.byKey(const Key('legal_case_upload_file_btn'));
      await tester.scrollUntilVisible(
        uploadBtn,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(uploadBtn);
      await tester.pumpAndSettle();

      expect(fakeService.uploadedFilename, isNull);
      expect(find.textContaining('25 МБ'), findsWidgets);
    });

    testWidgets('Уточнение данных отправки не отменяет судебное решение', (tester) async {
      final service = _FakeLegalCaseService(
        LegalCaseDetail.fromJson(_sampleDetailJson(stage: 'court_decision', hasCourtDecision: true)),
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          legalCaseServiceProvider.overrideWithValue(service),
          permissionStateProvider.overrideWith(() => _StaticPermissionNotifier(allPerms())),
        ],
        child: const MaterialApp(home: Scaffold(body: LegalCaseSheet(accountId: 42))),
      ));
      await tester.pumpAndSettle();
      final button = find.byKey(const Key('legal_case_stage1_save'));
      await tester.scrollUntilVisible(button, 250, scrollable: find.byType(Scrollable).first);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(service.lastUpdatePayload?['stage'], 'court_decision');
      expect(service.detail.summary.hasCourtDecision, isTrue);
    });

    testWidgets('shows LiveConflictBanner on HTTP 409 Conflict', (tester) async {
      final fakeService = _FakeLegalCaseService(
        LegalCaseDetail.fromJson(_sampleDetailJson(stage: 'none')),
      )..throwConflictOnUpdate = true;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            legalCaseServiceProvider.overrideWithValue(fakeService),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(allPerms()),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: LegalCaseSheet(accountId: 42)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final saveBtn = find.byKey(const Key('legal_case_stage1_save'));
      await tester.scrollUntilVisible(
        saveBtn,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(fakeService.lastIfUnmodifiedSince, '2026-12-04T10:00:00Z');
      expect(find.text('Принять с сервера'), findsOneWidget);
      expect(find.text('Оставить мой ввод'), findsOneWidget);
    });

    testWidgets('live WS recovered_auto removes active badge and enables Start New Cycle', (tester) async {
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      final fakeService = _FakeLegalCaseService(
        LegalCaseDetail.fromJson(
          _sampleDetailJson(
            stage: 'court_decision',
            hasCourtDecision: true,
            recoveryStatus: 'unrecovered',
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            legalCaseServiceProvider.overrideWithValue(fakeService),
            realtimeEventBusProvider.overrideWithValue(bus),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(allPerms()),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: LegalCaseSheet(accountId: 42)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Есть судебное решение'), findsOneWidget);

      // Бэкенд перевёл дело в recovered_auto после оплаты и прислал WS-событие
      final recoveredJson = _sampleDetailJson(
        stage: 'court_decision',
        hasCourtDecision: true,
        recoveryStatus: 'recovered_auto',
        updatedAt: '2026-12-04T12:15:00Z',
      );
      fakeService.detail = LegalCaseDetail.fromJson(recoveredJson);

      bus.publish(
        RealtimeDomainEvent(
          entityType: 'legal_case',
          action: RealtimeAction.update,
          rawAction: 'update',
          entityId: '7',
          parentType: 'account',
          parentId: 42,
          entityData: recoveredJson,
          receivedAt: DateTime.now(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Есть судебное решение'), findsNothing);
      expect(find.text('Взыскано (авто)'), findsOneWidget);

      final newCycleBtn = find.byKey(const Key('legal_case_new_cycle_btn'));
      expect(newCycleBtn, findsOneWidget);
      expect(find.text('Начать новый цикл (№2)'), findsOneWidget);

      await tester.ensureVisible(newCycleBtn);
      await tester.tap(newCycleBtn);
      await tester.pumpAndSettle();

      // Подтверждение в диалоге
      final confirmBtn = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Начать новый цикл'),
      );
      await tester.tap(confirmBtn);
      await tester.pumpAndSettle();

      expect(fakeService.newCycleCalled, isTrue);
      expect(find.text('Цикл №2'), findsOneWidget);
    });
  });
}
