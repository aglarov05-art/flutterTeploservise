import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/receipt_reconcile_models.dart';
import 'package:teploservice_flutter/screens/receipt_reconcile_screen.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/receipt_reconcile_service.dart';
import 'package:teploservice_flutter/widgets/receipt_reconcile_sheet.dart';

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

Map<String, dynamic> _sampleItemJson({
  int id = 101,
  int batchId = 10,
  int? accountId = 120,
  String status = 'ready',
  String scenario = 'new_payment_or_advance',
  bool canApply = true,
  String roundingMode = 'advance',
  String? handwrittenNotes = '13.750 перевод.',
  String updatedAt = '2026-12-04T12:00:00+00:00',
  double afterDebtEnd = -0.04,
  double afterAdvance = 0.04,
}) {
  return {
    'id': id,
    'organization_id': 7,
    'batch_id': batchId,
    'account_id': accountId,
    'target_doc_id': 501,
    'has_file': true,
    'file_original_name': 'receipt_kv120.jpg',
    'file_mime_type': 'image/jpeg',
    'file_size_bytes': 124800,
    'file_sha256': 'abc123def456',
    'notice_number': '55001122',
    'payment_date': '2026-12-04',
    'period_from': '2026-12-01',
    'period_to': '2027-01-31',
    'recognized_total_paid': 5297.82,
    'ocr_engine': 'qr:zxingcpp+tesseract',
    'confidence': 0.9476,
    'handwritten_notes': handwrittenNotes,
    'math_validation_json': {
      'valid': true,
      'corrections_count': 2,
      'corrections': [
        {
          'field': 'monthly_charge',
          'service': 'maintenance',
          'ocr_raw': '2510.9',
          'restored_value': 2510.91,
          'formula': 'rate * area',
        },
        {
          'field': 'total_paid',
          'ocr_raw': '5297.8',
          'restored_value': 5297.82,
          'formula': 'sum(services.paid_amount)',
        },
      ],
      'sum_services_monthly': 2648.91,
      'sum_services_paid': 5297.82,
      'total_paid_matches_sum': true,
      'qr_sum_matches': true,
      'all_period_multiples_ok': true,
    },
    'warnings_json': [
      {
        'code': 'TRUNCATED_DIGIT_RESTORED',
        'severity': 'info',
        'message': 'Восстановлена обрезанная цифра: 2510.9 -> 2510.91 ₽.',
      },
      {
        'code': 'CHAT_QR_IGNORED',
        'severity': 'info',
        'message': 'Проигнорировано 2 неплатёжных QR-кода чатов.',
      },
    ],
    'ocr_parsed_json': {
      'account_number': '236128В1200',
      'payer_name': 'Иванова А. Б.',
      'notice_number': '55001122',
      'payment_date': '2026-12-04',
      'period_from': '2026-12-01',
      'period_to': '2027-01-31',
      'total_paid': 5297.82,
      'services': [
        {
          'service': 'maintenance',
          'label': 'Техобслуживание',
          'rate': 36.39,
          'monthly_charge': 2510.91,
          'paid_amount': 5021.82,
        },
        {
          'service': 'odn_electricity',
          'label': 'ОДН Электричество',
          'rate': 2.00,
          'monthly_charge': 138.00,
          'paid_amount': 276.00,
        },
      ],
    },
    'scenario': scenario,
    'rounding_mode': roundingMode,
    'diff_preview_json': {
      'scenario': scenario,
      'can_apply': canApply,
      'rounding_mode': roundingMode,
      'account_id': accountId,
      'account_number': '236128В1200',
      'target_doc_id': 501,
      'target_period_date': '2026-12-01',
      'effective_payload': {
        'account_id': accountId,
        'notice_number': '55001122',
        'payment_date': '2026-12-04',
        'period_from': '2026-12-01',
        'period_to': '2027-01-31',
        'total_paid': 5297.82,
        'rounding_mode': roundingMode,
        'services': [
          {
            'service': 'maintenance',
            'label': 'Техобслуживание',
            'rate': 36.39,
            'monthly_charge': 2510.91,
            'paid_amount': 5021.82,
          },
          {
            'service': 'odn_electricity',
            'label': 'ОДН Электричество',
            'rate': 2.00,
            'monthly_charge': 138.00,
            'paid_amount': 276.00,
          },
        ],
      },
      'before': {
        'services': {
          'maintenance': {
            'debt_start': 0.0,
            'charged': 2510.91,
            'paid': 5297.82,
            'recalc': 0.0,
            'debt_end': -2786.91,
          },
          'odn_electricity': {
            'debt_start': 0.0,
            'charged': 138.00,
            'paid': 0.0,
            'recalc': 0.0,
            'debt_end': 138.00,
          },
        },
        'totals': {
          'debt_start': 0.0,
          'charged': 2648.91,
          'paid': 5297.82,
          'recalc': 0.0,
          'debt_end': -2648.91,
        },
        'closed_period_label': 'Декабрь 2026',
        'advance_amount': 2648.91,
      },
      'after': {
        'services': {
          'maintenance': {
            'debt_start': 0.0,
            'charged': 2510.91,
            'paid': 5021.82,
            'recalc': 0.0,
            'debt_end': -2510.91,
          },
          'odn_electricity': {
            'debt_start': 0.0,
            'charged': 138.00,
            'paid': 276.00,
            'recalc': 0.0,
            'debt_end': -138.00,
          },
        },
        'totals': {
          'debt_start': 0.0,
          'charged': 2648.91,
          'paid': 5297.82,
          'recalc': 0.0,
          'debt_end': afterDebtEnd,
        },
        'closed_period_label': 'Декабрь 2026 — Январь 2027',
        'advance_amount': afterAdvance,
        'rounding_residual': roundingMode == 'writeoff' ? 0.0 : -0.04,
      },
      'planned_steps': canApply
          ? [
              {
                'step_type': 'repost_payment',
                'description':
                    'Сторнировать ошибочный слив в ТО и провести оплату по чеку (ТО 5021.82 ₽ + ОДН 276.00 ₽).',
              },
            ]
          : [],
      'explanations': [
        'Аванс равномерно распределён между ТО и ОДН Эл. на 2 месяца.',
      ],
      'warnings': scenario == 'duplicate'
          ? [
              {
                'code': 'DUPLICATE_RECEIPT_BLOCKED',
                'severity': 'error',
                'message':
                    'Чек уже проведён ранее — повторное применение заблокировано.',
              },
            ]
          : [],
    },
    'status': status,
    'applied_doc_ids_json': status == 'applied' ? [501] : [],
    'updated_at': updatedAt,
  };
}

class _FakeReceiptReconcileService extends ReceiptReconcileService {
  _FakeReceiptReconcileService({
    required this.itemsById,
    List<ReceiptReconcileItemModel>? scanResultItems,
  })  : scanResultItems = scanResultItems ?? [],
        super(Dio());

  final Map<int, ReceiptReconcileItemModel> itemsById;
  final List<ReceiptReconcileItemModel> scanResultItems;

  String? lastPreviewRoundingMode;
  Map<String, dynamic>? lastPreviewEditedPayload;
  String? lastApplyIfUnmodifiedSince;
  String? lastUndoIfUnmodifiedSince;
  bool throwConflictOnApply = false;
  bool throwConflictOnUndo = false;
  int? lastAppliedBatchId;

  @override
  Future<ReceiptReconcileItemModel> getItem(int itemId) async {
    return itemsById[itemId]!;
  }

  @override
  Future<ReceiptReconcileItemListResponse> getItems({
    int? batchId,
    int? accountId,
    String? status,
    int limit = 50,
    int offset = 0,
  }) async {
    final list = itemsById.values.where((it) {
      if (batchId != null && it.batchId != batchId) return false;
      if (accountId != null && it.accountId != accountId) return false;
      return true;
    }).toList();
    return ReceiptReconcileItemListResponse(
      total: list.length,
      limit: limit,
      offset: offset,
      items: list,
    );
  }

  @override
  Future<ReceiptScanResponse> scanReceipts({
    required List<({Uint8List bytes, String filename})> files,
    int? accountId,
    String? note,
    ProgressCallback? onSendProgress,
  }) async {
    onSendProgress?.call(100, 100);
    for (final it in scanResultItems) {
      itemsById[it.id] = it;
    }
    return ReceiptScanResponse(
      batch: ReceiptReconcileBatchModel(
        id: 10,
        status: 'ready',
        totalFiles: scanResultItems.length,
        appliedCount: 0,
        items: scanResultItems,
      ),
      items: scanResultItems,
    );
  }

  @override
  Future<ReceiptPreviewResponse> previewItem(
    int itemId, {
    Map<String, dynamic>? editedPayload,
    String? roundingMode,
  }) async {
    lastPreviewEditedPayload = editedPayload;
    lastPreviewRoundingMode = roundingMode;
    final mode = roundingMode ?? 'advance';
    final updated = ReceiptReconcileItemModel.fromJson(
      _sampleItemJson(
        id: itemId,
        roundingMode: mode,
        afterDebtEnd: mode == 'writeoff' ? 0.0 : -0.04,
        afterAdvance: mode == 'writeoff' ? 0.0 : 0.04,
      ),
    );
    itemsById[itemId] = updated;
    return ReceiptPreviewResponse(
      item: updated,
      preview: updated.diffPreview!,
    );
  }

  @override
  Future<ReceiptApplyResponse> applyItem(
    int itemId, {
    Map<String, dynamic>? editedPayload,
    String? roundingMode,
    String? ifUnmodifiedSince,
  }) async {
    lastApplyIfUnmodifiedSince = ifUnmodifiedSince;
    if (throwConflictOnApply) {
      throw DioException(
        requestOptions:
            RequestOptions(path: '/receipt-reconcile/items/$itemId/apply'),
        response: Response(
          requestOptions:
              RequestOptions(path: '/receipt-reconcile/items/$itemId/apply'),
          statusCode: 409,
          data: {
            'code': 'conflict',
            'detail': 'Элемент сверки уже изменён другим оператором',
            'updated_at': '2026-12-04T12:05:00+00:00',
          },
        ),
        type: DioExceptionType.badResponse,
      );
    }
    final applied = ReceiptReconcileItemModel.fromJson(
      _sampleItemJson(
        id: itemId,
        status: 'applied',
        roundingMode: roundingMode ?? 'advance',
        updatedAt: '2026-12-04T12:06:00+00:00',
      ),
    );
    itemsById[itemId] = applied;
    return ReceiptApplyResponse(
      status: 'applied',
      item: applied,
      affectedDocIds: const [501],
      createdOpIds: const [801, 802],
    );
  }

  @override
  Future<ReceiptBatchApplyResponse> applyBatch(int batchId) async {
    lastAppliedBatchId = batchId;
    int appliedCnt = 0;
    int skippedCnt = 0;
    for (final entry in itemsById.entries.toList()) {
      if (entry.value.batchId != batchId) continue;
      if (entry.value.canApply) {
        appliedCnt++;
        itemsById[entry.key] = ReceiptReconcileItemModel.fromJson(
          _sampleItemJson(id: entry.key, batchId: batchId, status: 'applied'),
        );
      } else {
        skippedCnt++;
      }
    }
    return ReceiptBatchApplyResponse(
      batch: ReceiptReconcileBatchModel(
        id: batchId,
        status: 'partially_applied',
        totalFiles: appliedCnt + skippedCnt,
        appliedCount: appliedCnt,
      ),
      totalItems: appliedCnt + skippedCnt,
      appliedCount: appliedCnt,
      skippedCount: skippedCnt,
      errorCount: 0,
    );
  }

  @override
  Future<ReceiptUndoResponse> undoItem(
    int itemId, {
    String? ifUnmodifiedSince,
    String? reason,
  }) async {
    lastUndoIfUnmodifiedSince = ifUnmodifiedSince;
    if (throwConflictOnUndo) {
      throw DioException(
        requestOptions:
            RequestOptions(path: '/receipt-reconcile/items/$itemId/undo'),
        response: Response(
          requestOptions:
              RequestOptions(path: '/receipt-reconcile/items/$itemId/undo'),
          statusCode: 409,
          data: {
            'code': 'conflict',
            'detail': 'После сверки уже проведены новые кассовые операции',
          },
        ),
        type: DioExceptionType.badResponse,
      );
    }
    final undone = ReceiptReconcileItemModel.fromJson(
      _sampleItemJson(
        id: itemId,
        status: 'undone',
        updatedAt: '2026-12-04T12:10:00+00:00',
      ),
    );
    itemsById[itemId] = undone;
    return ReceiptUndoResponse(
      status: 'undone',
      item: undone,
      restoredDocIds: const [501],
    );
  }
}

PermissionSnapshot _permsSnapshot({
  bool read = true,
  bool scan = true,
  bool apply = true,
  bool undo = true,
}) {
  return PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.receiptReconcileRead: read,
      PermissionKey.receiptReconcileScan: scan,
      PermissionKey.receiptReconcileApply: apply,
      PermissionKey.receiptReconcileUndo: undo,
    },
  );
}

Future<void> _scrollAndEnsureVisible(
  WidgetTester tester,
  Finder finder, {
  double delta = 300,
}) async {
  await tester.scrollUntilVisible(
    finder,
    delta,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

void main() {
  group('ReceiptReconcile models & ActionLogEntry', () {
    test('parses ReceiptReconcileItemModel, ReceiptDiffState and math corrections', () {
      final item = ReceiptReconcileItemModel.fromJson(_sampleItemJson());

      expect(item.id, 101);
      expect(item.status, ReceiptReconcileStatus.previewed);
      expect(item.scenario, ReceiptReconcileScenario.newPaymentOrAdvance);
      expect(item.roundingMode, ReceiptRoundingMode.advance);
      expect(item.handwrittenNotes, '13.750 перевод.');
      expect(item.ocrEngine, 'qr:zxingcpp+tesseract');
      expect(item.confidence, closeTo(0.9476, 0.0001));
      expect(item.mathValidation?.valid, isTrue);
      expect(item.mathValidation?.corrections.length, 2);
      expect(
        item.mathValidation!.corrections.first.displaySummary,
        contains('2510.9 → 2510.91'),
      );
      expect(item.effectiveServices.length, 2);
      expect(item.diffPreview?.canApply, isTrue);
      expect(item.diffPreview?.before.closedPeriodLabel, 'Декабрь 2026');
      expect(
        item.diffPreview?.after.closedPeriodLabel,
        'Декабрь 2026 — Январь 2027',
      );
      expect(item.diffPreview?.plannedSteps.length, 1);
      expect(item.canApply, isTrue);
      expect(item.isDuplicate, isFalse);
    });

    test('maps duplicate scenario to ReceiptReconcileStatus.duplicate and locks apply', () {
      final dup = ReceiptReconcileItemModel.fromJson(
        _sampleItemJson(
          status: 'needs_review',
          scenario: 'duplicate',
          canApply: false,
        ),
      );

      expect(dup.status, ReceiptReconcileStatus.duplicate);
      expect(dup.scenario, ReceiptReconcileScenario.duplicate);
      expect(dup.isDuplicate, isTrue);
      expect(dup.canApply, isFalse);
    });

    test('parses OrgDiagnosticsReport and OrgPeriodShiftPreview/Result', () {
      final report = OrgDiagnosticsReport.fromJson({
        'organization_id': 7,
        'filters': {'location_id': 3, 'period_date': null, 'anomaly_type': null},
        'checked_accounts_count': 165,
        'checked_documents_count': 330,
        'total_anomalies': 2,
        'total_all_anomalies': 2,
        'affected_accounts_count': 2,
        'summary': {
          'period_shift_import': 1,
          'bundled_tariff_odn_doubling': 1,
          'service_months_mismatch': 0,
          'false_overpayment_or_advance': 0,
          'single_service_advance_dump': 0,
        },
        'tariff_anomalies': [
          {'tariff_id': 11, 'rate': 38.39},
        ],
        'items': [
          {
            'anomaly_type': 'period_shift_import',
            'label': 'Сдвиг периода при импорте',
            'severity': 'high',
            'account_id': 108,
            'account_number': '236128В1080',
            'fio': 'Петрова В. Г.',
            'payment_document_id': 400,
            'period_date': '2026-12-01',
            'explanation': 'Файл baosna1126 загружен в Декабрь 2026.',
          },
        ],
      });

      expect(report.organizationId, 7);
      expect(report.checkedAccountsCount, 165);
      expect(report.summary['period_shift_import'], 1);
      expect(report.items.single.accountNumber, '236128В1080');

      final shiftPreview = OrgPeriodShiftPreview.fromJson({
        'organization_id': 7,
        'from_period_date': '2026-12-01',
        'to_period_date': '2026-11-01',
        'from_period_label': 'Декабрь 2026',
        'to_period_label': 'Ноябрь 2026',
        'can_apply': true,
        'source_docs_count': 165,
        'affected_accounts_count': 165,
        'conflicts_count': 0,
        'confirm_token': 'hmac_token_1234567890',
      });
      expect(shiftPreview.canApply, isTrue);
      expect(shiftPreview.confirmToken, 'hmac_token_1234567890');

      final shiftRes = OrgPeriodShiftResult.fromJson({
        'status': 'applied',
        'organization_id': 7,
        'from_period_date': '2026-12-01',
        'to_period_date': '2026-11-01',
        'shifted_docs_count': 165,
        'affected_accounts_count': 165,
        'deactivated_tariff_ids': [11],
      });
      expect(shiftRes.shiftedDocsCount, 165);
      expect(shiftRes.deactivatedTariffIds, [11]);
    });

    test('ActionLogEntry renders Russian labels for receipt_reconcile', () {
      final entry = ActionLogEntry.fromJson({
        'id': 500,
        'user_id': 1,
        'action_type': 'reconcile_apply',
        'entity_type': 'receipt_reconcile',
        'entity_id': '101',
        'timestamp': '2026-12-04T12:00:00Z',
      });

      expect(entry.entityLabel, 'сверки по чеку');
      expect(entry.actionLabel, 'Применение сверки по чеку');
      expect(entry.displayDescription, 'Применение сверки по чеку сверки по чеку #101');
      expect(entry.actionIcon, Icons.fact_check_rounded);
    });
  });

  group('ReceiptReconcileService (Dio Web-safe client)', () {
    test('sends MultipartFile.fromBytes, If-Unmodified-Since and decodes RFC 5987 filename', () async {
      final capturedHeaders = <String, dynamic>{};
      String? capturedPath;
      String? capturedContentType;

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
      dio.httpClientAdapter = _FakeDioAdapter((opts) async {
        capturedPath = opts.path;
        capturedHeaders.addAll(opts.headers);
        capturedContentType = opts.contentType;

        if (opts.path.endsWith('/scan')) {
          expect(opts.data, isA<FormData>());
          final fd = opts.data as FormData;
          expect(fd.files.length, 1);
          expect(fd.files.first.key, 'files');
          expect(fd.files.first.value.filename, 'kv120.jpg');
          return _jsonResponse({
            'batch': {'id': 10, 'status': 'ready', 'total_files': 1, 'applied_count': 0},
            'items': [_sampleItemJson()],
          }, statusCode: 201);
        }
        if (opts.path.endsWith('/apply')) {
          return _jsonResponse({
            'status': 'applied',
            'item': _sampleItemJson(status: 'applied'),
            'affected_doc_ids': [501],
            'created_op_ids': [801],
          });
        }
        if (opts.path.endsWith('/file')) {
          return ResponseBody.fromBytes(
            Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
            200,
            headers: {
              Headers.contentTypeHeader: ['image/jpeg'],
              'content-disposition': [
                "inline; filename=\"receipt.jpg\"; filename*=UTF-8''%D1%87%D0%B5%D0%BA_120.jpg",
              ],
            },
          );
        }
        return _jsonResponse({});
      });

      final service = ReceiptReconcileService(dio);

      final scan = await service.scanReceipts(
        files: [
          (bytes: Uint8List.fromList([1, 2, 3, 4]), filename: 'kv120.jpg'),
        ],
        accountId: 120,
      );
      expect(scan.items.single.id, 101);
      expect(capturedPath, '/receipt-reconcile/scan');
      expect(capturedContentType, contains('multipart/form-data'));

      final applied = await service.applyItem(
        101,
        ifUnmodifiedSince: '2026-12-04T12:00:00+00:00',
      );
      expect(applied.status, 'applied');
      expect(
        capturedHeaders['If-Unmodified-Since'],
        '2026-12-04T12:00:00+00:00',
      );

      final file = await service.downloadItemFile(101);
      expect(file.bytes, [0xFF, 0xD8, 0xFF, 0xD9]);
      expect(file.filename, 'чек_120.jpg');
      expect(file.mimeType, 'image/jpeg');
    });
  });

  group('ReceiptReconcileSheet widget tests', () {
    testWidgets(
      'renders handwrittenNotes warning box, validator corrections, roundingMode toggle and live preview recalc',
      (tester) async {
        final item = ReceiptReconcileItemModel.fromJson(_sampleItemJson());
        final fakeService = _FakeReceiptReconcileService(itemsById: {101: item});

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              receiptReconcileServiceProvider.overrideWithValue(fakeService),
              permissionStateProvider.overrideWith(
                () => _StaticPermissionNotifier(_permsSnapshot()),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: ReceiptReconcileSheet(initialItem: item),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Блок рукописной заметки отдельно выделен
        expect(
          find.byKey(const Key('receipt_reconcile_handwritten_box')),
          findsOneWidget,
        );
        expect(find.textContaining('13.750 перевод.'), findsOneWidget);
        expect(
          find.textContaining('НЕ подменила печатную сумму'),
          findsOneWidget,
        );

        // Блок автокоррекций и предупреждений валидатора
        expect(
          find.byKey(const Key('receipt_reconcile_warnings_box')),
          findsOneWidget,
        );
        expect(find.textContaining('2510.9 → 2510.91'), findsOneWidget);
        expect(
          find.textContaining('Проигнорировано 2 неплатёжных QR-кода чатов'),
          findsOneWidget,
        );

        // Переключаем roundingMode на writeoff → немедленный POST /preview
        final writeoffChip =
            find.byKey(const Key('receipt_reconcile_rounding_writeoff'));
        await _scrollAndEnsureVisible(tester, writeoffChip);
        await tester.tap(writeoffChip);
        await tester.pumpAndSettle();

        expect(fakeService.lastPreviewRoundingMode, 'writeoff');
        expect(find.text('0.00 ₽'), findsWidgets);
      },
    );

    testWidgets('locks Apply button on duplicate scenario', (tester) async {
      final dupItem = ReceiptReconcileItemModel.fromJson(
        _sampleItemJson(
          status: 'needs_review',
          scenario: 'duplicate',
          canApply: false,
        ),
      );
      final fakeService = _FakeReceiptReconcileService(itemsById: {101: dupItem});

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            receiptReconcileServiceProvider.overrideWithValue(fakeService),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_permsSnapshot()),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ReceiptReconcileSheet(initialItem: dupItem),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dupBox = find.byKey(const Key('receipt_reconcile_duplicate_lock'));
      await _scrollAndEnsureVisible(tester, dupBox);
      expect(dupBox, findsOneWidget);
      expect(find.textContaining('Дубль заблокирован'), findsOneWidget);

      final applyBtnFinder = find.byKey(const Key('receipt_reconcile_apply_btn'));
      await _scrollAndEnsureVisible(tester, applyBtnFinder);
      final applyBtn = tester.widget<FilledButton>(applyBtnFinder);
      expect(applyBtn.onPressed, isNull);
    });

    testWidgets('enforces RBAC for apply/undo and handles 409 Conflict with reload', (tester) async {
      final item = ReceiptReconcileItemModel.fromJson(_sampleItemJson());
      final fakeService = _FakeReceiptReconcileService(itemsById: {101: item});

      // 1) Без права apply кнопка «Применить сверку» заблокирована
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            receiptReconcileServiceProvider.overrideWithValue(fakeService),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(
                _permsSnapshot(apply: false, undo: false),
              ),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ReceiptReconcileSheet(initialItem: item),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final applyFinder = find.byKey(const Key('receipt_reconcile_apply_btn'));
      await _scrollAndEnsureVisible(tester, applyFinder);
      expect(tester.widget<FilledButton>(applyFinder).onPressed, isNull);
      expect(find.textContaining('receipt_reconcile.apply'), findsOneWidget);

      // 2) С правами apply+undo, но сервер возвращает 409 Conflict → показываем баннер конфликта
      fakeService.throwConflictOnApply = true;
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('full_perms_scope'),
          overrides: [
            receiptReconcileServiceProvider.overrideWithValue(fakeService),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_permsSnapshot()),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ReceiptReconcileSheet(initialItem: item),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await _scrollAndEnsureVisible(tester, applyFinder);
      await tester.tap(applyFinder);
      await tester.pumpAndSettle();

      expect(fakeService.lastApplyIfUnmodifiedSince, '2026-12-04T12:00:00+00:00');
      final conflictBanner = find.byKey(const Key('receipt_reconcile_conflict_banner'));
      await _scrollAndEnsureVisible(tester, conflictBanner, delta: -300);
      expect(conflictBanner, findsOneWidget);
      expect(find.textContaining('409'), findsOneWidget);

      // 3) Успешный Apply → появляется Undo → сначала 409 на Undo, затем успешный Undo
      fakeService.throwConflictOnApply = false;
      await _scrollAndEnsureVisible(tester, applyFinder);
      await tester.tap(applyFinder);
      await tester.pumpAndSettle();

      final undoFinder = find.byKey(const Key('receipt_reconcile_undo_btn'));
      await _scrollAndEnsureVisible(tester, undoFinder);
      expect(undoFinder, findsOneWidget);

      fakeService.throwConflictOnUndo = true;
      await tester.tap(undoFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('receipt_reconcile_undo_confirm_btn')));
      await tester.pumpAndSettle();
      await _scrollAndEnsureVisible(tester, conflictBanner, delta: -300);
      expect(conflictBanner, findsOneWidget);

      fakeService.throwConflictOnUndo = false;
      await _scrollAndEnsureVisible(tester, undoFinder);
      await tester.tap(undoFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('receipt_reconcile_undo_confirm_btn')));
      await tester.pumpAndSettle();

      expect(fakeService.lastUndoIfUnmodifiedSince, '2026-12-04T12:06:00+00:00');
      await _scrollAndEnsureVisible(
        tester,
        find.byKey(const Key('receipt_reconcile_step2_card')),
        delta: -300,
      );
      expect(find.text('Откачено'), findsWidgets);
    });

    testWidgets('rejects file larger than 25 MB before sending to backend', (tester) async {
      final fakeService = _FakeReceiptReconcileService(itemsById: {});
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            receiptReconcileServiceProvider.overrideWithValue(fakeService),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_permsSnapshot()),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ReceiptReconcileSheet(
                filePickerOverride: () async => [
                  PickedReceiptFile(
                    bytes: Uint8List(kReceiptReconcileMaxFileBytes + 1),
                    filename: 'huge_scan.pdf',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('receipt_reconcile_upload_btn')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('receipt_reconcile_error_banner')),
        findsOneWidget,
      );
      expect(
        find.textContaining('превышает максимальный лимит 25 МБ'),
        findsOneWidget,
      );
    });

    testWidgets('updates open sheet in real time on RealtimeEventBus receipt_reconcile event', (tester) async {
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      final item = ReceiptReconcileItemModel.fromJson(_sampleItemJson());
      final appliedJson = _sampleItemJson(
        status: 'applied',
        updatedAt: '2026-12-04T12:15:00+00:00',
      );
      final fakeService = _FakeReceiptReconcileService(
        itemsById: {101: ReceiptReconcileItemModel.fromJson(appliedJson)},
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            realtimeEventBusProvider.overrideWithValue(bus),
            receiptReconcileServiceProvider.overrideWithValue(fakeService),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_permsSnapshot()),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ReceiptReconcileSheet(initialItem: item),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Готов к применению'), findsOneWidget);

      bus.publish(
        RealtimeDomainEvent(
          entityType: 'receipt_reconcile',
          action: RealtimeAction.update,
          rawAction: 'update',
          entityId: '101',
          entityIdInt: 101,
          parentType: 'account',
          parentId: 120,
          entityData: appliedJson,
          receivedAt: DateTime.now(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Применено'), findsWidgets);
    });
  });

  group('ReceiptReconcileScreen widget tests', () {
    testWidgets('uploads batch, applies all ready items and patches history live via RealtimeListPatcher', (tester) async {
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      final readyItem = ReceiptReconcileItemModel.fromJson(
        _sampleItemJson(id: 201, batchId: 10, status: 'ready'),
      );
      final dupItem = ReceiptReconcileItemModel.fromJson(
        _sampleItemJson(
          id: 202,
          batchId: 10,
          status: 'needs_review',
          scenario: 'duplicate',
          canApply: false,
        ),
      );
      final fakeService = _FakeReceiptReconcileService(
        itemsById: {},
        scanResultItems: [readyItem, dupItem],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            realtimeEventBusProvider.overrideWithValue(bus),
            receiptReconcileServiceProvider.overrideWithValue(fakeService),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_permsSnapshot()),
            ),
          ],
          child: MaterialApp(
            home: ReceiptReconcileScreen(
              filePickerOverride: () async => [
                PickedReceiptFile(
                  bytes: Uint8List.fromList([1, 2, 3]),
                  filename: 'scan_1.jpg',
                ),
                PickedReceiptFile(
                  bytes: Uint8List.fromList([4, 5, 6]),
                  filename: 'scan_2.jpg',
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Мульти-загрузка пакета
      await tester.tap(find.byKey(const Key('reconcile_batch_upload_btn')));
      await tester.pumpAndSettle();

      expect(find.text('Готово: 1'), findsOneWidget);
      expect(find.text('Дублей: 1'), findsOneWidget);
      expect(find.byKey(const Key('reconcile_item_card_201')), findsOneWidget);
      final card202 = find.byKey(const Key('reconcile_item_card_202'));
      await tester.scrollUntilVisible(
        card202,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(card202, findsOneWidget);

      // 2) Применить все готовые → POST /batches/10/apply
      final applyAllBtn = find.byKey(const Key('reconcile_batch_apply_all_btn'));
      await tester.scrollUntilVisible(
        applyAllBtn,
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(applyAllBtn);
      await tester.pumpAndSettle();
      expect(fakeService.lastAppliedBatchId, 10);

      // 3) Переходим на вкладку «История сверок» и проверяем in-place WS патч
      await tester.tap(find.byKey(const Key('reconcile_tab_history')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('reconcile_item_card_201')), findsOneWidget);

      // Входящее WS-событие откатывает #201 без сброса списка
      bus.publish(
        RealtimeDomainEvent(
          entityType: 'receipt_reconcile',
          action: RealtimeAction.update,
          rawAction: 'update',
          entityId: '201',
          entityIdInt: 201,
          parentType: 'account',
          parentId: 120,
          entityData: _sampleItemJson(
            id: 201,
            batchId: 10,
            status: 'undone',
            updatedAt: '2026-12-04T12:20:00+00:00',
          ),
          receivedAt: DateTime.now(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Откачено'), findsWidgets);
    });
  });
}
