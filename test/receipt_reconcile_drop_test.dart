import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/receipt_reconcile_models.dart';
import 'package:teploservice_flutter/screens/receipt_reconcile_screen.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/receipt_reconcile_service.dart';
import 'package:teploservice_flutter/widgets/receipt_file_drop_zone.dart';
import 'package:teploservice_flutter/widgets/receipt_reconcile_sheet.dart';

class _StaticPermissionNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snapshot;
  _StaticPermissionNotifier(this._snapshot);

  @override
  PermissionSnapshot build() => _snapshot;
}

class _FailingDropFile extends DropItem {
  _FailingDropFile({
    required String name,
    super.extraAppleBookmark,
  }) : super.fromData(
          Uint8List.fromList([1]),
          path: '/mock/$name',
          name: name,
        );

  @override
  Future<Uint8List> readAsBytes() async {
    throw StateError('Permission denied');
  }
}

DropItemFile _memDropFile(
  String name, {
  Uint8List? bytes,
  Uint8List? bookmark,
}) {
  final item = DropItemFile.fromData(
    bytes ?? Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
    path: '/mock/$name',
    name: name,
  );
  item.extraAppleBookmark = bookmark;
  return item;
}

ReceiptReconcileItemModel _makeItem({
  required int id,
  required int batchId,
  required String filename,
  String status = 'ready',
  bool canApply = true,
}) {
  return ReceiptReconcileItemModel.fromJson({
    'id': id,
    'organization_id': 7,
    'batch_id': batchId,
    'account_id': 1000 + id,
    'target_doc_id': 5000 + id,
    'has_file': true,
    'file_original_name': filename,
    'file_mime_type': 'image/jpeg',
    'file_size_bytes': 4096,
    'file_sha256': 'sha_$id',
    'notice_number': '9161$id',
    'payment_date': '2026-12-04',
    'period_from': '2026-11-01',
    'period_to': '2026-11-30',
    'recognized_total_paid': 2500.0,
    'ocr_engine': 'qr:zxingcpp+tesseract',
    'confidence': 0.96,
    'status': status,
    'scenario': 'new_payment_or_advance',
    'rounding_mode': 'advance',
    'is_duplicate': false,
    'can_apply': canApply,
    'can_undo': status == 'applied',
    'created_at': '2026-12-04T12:00:00+00:00',
    'updated_at': '2026-12-04T12:00:00+00:00',
    'ocr_parsed_json': {
      'account_number': '236128В${id.toString().padLeft(4, '0')}',
      'payer_name': 'Тестовый Плательщик $id',
      'notice_number': '9161$id',
      'payment_date': '2026-12-04',
      'period_from': '2026-11-01',
      'period_to': '2026-11-30',
      'total_paid': 2500.0,
      'services': const [],
    },
    'diff_preview_json': {
      'scenario': 'new_payment_or_advance',
      'scenario_label': 'Новый платёж',
      'can_apply': canApply,
      'blocking_reasons': const [],
      'warnings': const [],
      'before': {
        'total_payments_amount': 0.0,
        'debt_end': 2500.0,
        'advance_balance': 0.0,
      },
      'after': {
        'total_payments_amount': 2500.0,
        'debt_end': 0.0,
        'advance_balance': 0.0,
      },
    },
  });
}

class _FakeReconcileDropService extends ReceiptReconcileService {
  _FakeReconcileDropService() : super(Dio());

  final List<List<String>> scanChunkFilenames = [];
  final List<int> appliedBatchIds = [];
  final Map<int, List<ReceiptReconcileItemModel>> _itemsByBatch = {};
  int _nextBatchId = 100;
  int _nextItemId = 1;

  @override
  Future<ReceiptReconcileItemListResponse> getItems({
    int? batchId,
    int? accountId,
    String? status,
    int limit = 50,
    int offset = 0,
  }) async {
    final list = batchId != null
        ? List<ReceiptReconcileItemModel>.from(_itemsByBatch[batchId] ?? const [])
        : _itemsByBatch.values.expand((e) => e).toList();
    return ReceiptReconcileItemListResponse(
      items: list,
      total: list.length,
      limit: limit,
      offset: offset,
    );
  }

  @override
  Future<ReceiptScanResponse> scanReceipts({
    required List<({Uint8List bytes, String filename})> files,
    int? accountId,
    String? note,
    ProgressCallback? onSendProgress,
  }) async {
    onSendProgress?.call(1, 1);
    scanChunkFilenames.add(files.map((f) => f.filename).toList());
    final batchId = ++_nextBatchId;
    final items = <ReceiptReconcileItemModel>[];
    for (final f in files) {
      items.add(
        _makeItem(
          id: _nextItemId++,
          batchId: batchId,
          filename: f.filename,
        ),
      );
    }
    _itemsByBatch[batchId] = items;

    final batch = ReceiptReconcileBatchModel.fromJson({
      'id': batchId,
      'organization_id': 7,
      'status': 'ready',
      'total_items': items.length,
      'ready_items': items.length,
      'applied_items': 0,
      'error_items': 0,
      'note': note,
      'created_at': '2026-12-04T12:00:00+00:00',
    });
    return ReceiptScanResponse(batch: batch, items: items);
  }

  @override
  Future<ReceiptBatchApplyResponse> applyBatch(int batchId) async {
    appliedBatchIds.add(batchId);
    final oldItems = _itemsByBatch[batchId] ?? const [];
    final updatedItems = [
      for (final it in oldItems)
        _makeItem(
          id: it.id,
          batchId: batchId,
          filename: it.fileOriginalName,
          status: 'applied',
          canApply: false,
        ),
    ];
    _itemsByBatch[batchId] = updatedItems;

    final batch = ReceiptReconcileBatchModel.fromJson({
      'id': batchId,
      'organization_id': 7,
      'status': 'applied',
      'total_items': updatedItems.length,
      'ready_items': 0,
      'applied_items': updatedItems.length,
      'error_items': 0,
      'created_at': '2026-12-04T12:00:00+00:00',
    });
    return ReceiptBatchApplyResponse(
      batch: batch,
      totalItems: updatedItems.length,
      appliedCount: updatedItems.length,
      skippedCount: 0,
      errorCount: 0,
      results: const [],
    );
  }
}

PermissionSnapshot _fullReconcilePermissions() {
  return const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.receiptReconcileRead: true,
      PermissionKey.receiptReconcileScan: true,
      PermissionKey.receiptReconcileApply: true,
      PermissionKey.receiptReconcileUndo: true,
    },
  );
}

void main() {
  group('extractReceiptFilesFromDropItems (unit)', () {
    test('рекурсивно разворачивает папки, игнорирует мусор ОС и отсеивает невалидные файлы', () async {
      final oversized = Uint8List(kReceiptReconcileMaxFileBytes + 1);
      final dropped = <DropItem>[
        _memDropFile('kv_10.JPG'),
        _memDropFile('.DS_Store'),
        _memDropFile('._kv_10.JPG'),
        _memDropFile('Thumbs.db'),
        _memDropFile('desktop.ini'),
        _memDropFile('notes.txt'),
        _memDropFile('huge_scan.pdf', bytes: oversized),
        DropItemDirectory.fromData(
          Uint8List(0),
          [
            _memDropFile('kv_20.png'),
            DropItemDirectory.fromData(
              Uint8List(0),
              [
                _memDropFile('kv_30.webp'),
                _memDropFile('kv_40.pdf'),
                _memDropFile('report.xlsx'),
              ],
              name: 'december',
            ),
          ],
          name: 'receipts_folder',
        ),
      ];

      final result = await extractReceiptFilesFromDropItems(dropped);

      expect(
        result.files.map((f) => f.filename).toList(),
        ['kv_10.JPG', 'kv_20.png', 'kv_30.webp', 'kv_40.pdf'],
      );
      expect(result.skippedUnsupported, ['notes.txt', 'report.xlsx']);
      expect(result.skippedOversized, ['huge_scan.pdf']);
      expect(result.readErrors, isEmpty);

      final notice = result.buildNoticeMessage();
      expect(notice, isNotNull);
      expect(notice, contains('Пропущены неподдерживаемые (2)'));
      expect(notice, contains('Превышают лимит 25 МБ (1)'));
    });

    test('открывает и гарантированно закрывает macOS security-scoped bookmark даже при ошибке чтения', () async {
      final started = <int>[];
      final stopped = <int>[];
      final bmOk = Uint8List.fromList([1, 2, 3]);
      final bmFail = Uint8List.fromList([9, 8, 7]);

      final result = await extractReceiptFilesFromDropItems(
        [
          _memDropFile('ok.jpg', bookmark: bmOk),
          _FailingDropFile(name: 'broken.jpg', extraAppleBookmark: bmFail),
        ],
        startBookmarkAccess: (bm) async {
          started.add(bm.first);
          return true;
        },
        stopBookmarkAccess: (bm) async {
          stopped.add(bm.first);
          return true;
        },
      );

      expect(result.files.map((f) => f.filename), ['ok.jpg']);
      expect(result.readErrors, ['broken.jpg']);
      expect(started, [1, 9]);
      expect(stopped, [1, 9]);
    });
  });

  group('ReceiptReconcileScreen Drag & Drop (widget)', () {
    testWidgets('показывает подсветку при наведении и массово загружает >50 файлов чанками + применяет все 1 кликом', (tester) async {
      final service = _FakeReconcileDropService();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_fullReconcilePermissions()),
            ),
            receiptReconcileServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(
            home: ReceiptReconcileScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final targetFinder = find.byKey(const Key('reconcile_batch_drop_target'));
      expect(targetFinder, findsOneWidget);
      final dropTarget = tester.widget<DropTarget>(targetFinder);
      expect(dropTarget.enable, isTrue);

      // 1) Подсветка всей вкладки при наведении файлов мышкой
      dropTarget.onDragEntered!(
        DropEventDetails(localPosition: Offset.zero, globalPosition: Offset.zero),
      );
      await tester.pump();
      expect(find.byKey(const Key('reconcile_batch_drop_overlay')), findsOneWidget);

      dropTarget.onDragExited!(
        DropEventDetails(localPosition: Offset.zero, globalPosition: Offset.zero),
      );
      await tester.pump();
      expect(find.byKey(const Key('reconcile_batch_drop_overlay')), findsNothing);

      // 2) Перетаскиваем папку с 52 валидными чеками + 1 .txt
      final folderChildren = <DropItem>[
        for (var i = 1; i <= 52; i++) _memDropFile('check_$i.jpg'),
        _memDropFile('readme.txt'),
      ];
      dropTarget.onDragDone!(
        DropDoneDetails(
          files: [
            DropItemDirectory.fromData(
              Uint8List(0),
              folderChildren,
              name: 'all_receipts',
            ),
          ],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pumpAndSettle();

      // Авто-разбиение 52 файлов на 2 пачки: 50 + 2
      expect(service.scanChunkFilenames.length, 2);
      expect(service.scanChunkFilenames[0].length, 50);
      expect(service.scanChunkFilenames[1].length, 2);

      // Уведомление о пропущенном .txt отображено
      expect(find.byKey(const Key('reconcile_batch_drop_notice')), findsOneWidget);
      expect(find.textContaining('readme.txt'), findsOneWidget);

      // Кнопка «Применить все готовые (52)» применяет ОБА пакета за 1 клик
      final applyAllBtn = find.byKey(const Key('reconcile_batch_apply_all_btn'));
      expect(applyAllBtn, findsOneWidget);
      expect(find.textContaining('Применить все готовые (52)'), findsOneWidget);

      await tester.ensureVisible(applyAllBtn);
      await tester.tap(applyAllBtn);
      await tester.pumpAndSettle();

      expect(service.appliedBatchIds, [101, 102]);
      expect(find.textContaining('Пакетов: 2: применено 52'), findsOneWidget);
    });

    testWidgets('отключает DropTarget при переходе на вкладку «История сверок»', (tester) async {
      final service = _FakeReconcileDropService();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_fullReconcilePermissions()),
            ),
            receiptReconcileServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(
            home: ReceiptReconcileScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('reconcile_tab_history')));
      await tester.pumpAndSettle();

      // После перехода на вкладку 1 DropTarget либо размонтирован, либо отключён
      final targets = find.byKey(const Key('reconcile_batch_drop_target'));
      if (targets.evaluate().isNotEmpty) {
        expect(tester.widget<DropTarget>(targets).enable, isFalse);
      }
    });
  });

  group('ReceiptReconcileSheet Drag & Drop (widget)', () {
    testWidgets('принимает перетащенный чек и открывает Шаг 2', (tester) async {
      final service = _FakeReconcileDropService();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_fullReconcilePermissions()),
            ),
            receiptReconcileServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: ReceiptReconcileSheet(accountId: 71),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final targetFinder = find.byKey(const Key('receipt_drop_target'));
      expect(targetFinder, findsOneWidget);
      final dropTarget = tester.widget<DropTarget>(targetFinder);

      dropTarget.onDragDone!(
        DropDoneDetails(
          files: [_memDropFile('kv71.jpg')],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pumpAndSettle();

      expect(service.scanChunkFilenames, [
        ['kv71.jpg'],
      ]);
      expect(find.byKey(const Key('receipt_reconcile_step2_card')), findsOneWidget);
    });

    testWidgets('показывает ошибку при перетаскивании только неподдерживаемого файла', (tester) async {
      final service = _FakeReconcileDropService();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_fullReconcilePermissions()),
            ),
            receiptReconcileServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: ReceiptReconcileSheet(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dropTarget =
          tester.widget<DropTarget>(find.byKey(const Key('receipt_drop_target')));
      dropTarget.onDragDone!(
        DropDoneDetails(
          files: [_memDropFile('archive.zip')],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pumpAndSettle();

      expect(service.scanChunkFilenames, isEmpty);
      expect(find.byKey(const Key('receipt_reconcile_error_banner')), findsOneWidget);
      expect(find.textContaining('archive.zip'), findsOneWidget);
    });
  });
}
