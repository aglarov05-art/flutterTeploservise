import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/billing_screen.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/screens/import_xls_screen.dart';
import 'package:teploservice_flutter/screens/permission_editor_screen.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/screens/subsidies_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/house_document_upload_dialog.dart';

import 'offline/fake_adapter.dart';

class _FixedPermissionNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snapshot;
  _FixedPermissionNotifier(this._snapshot);

  @override
  PermissionSnapshot build() => _snapshot;
}

void main() {
  group('UserService.changeMyPassword', () {
    test('отправляет POST /users/me/change-password с old_password и new_password', () async {
      final adapter = FakeAdapter();
      Map<String, dynamic>? captured;
      adapter.on('POST', '/api/v1/users/me/change-password', (req) {
        captured = Map<String, dynamic>.from(req.data as Map);
        return const FakeReply(200, {'status': 'ok'});
      });

      final service = UserService(fakeDio(adapter));
      await service.changeMyPassword(oldPassword: 'old123', newPassword: 'newPassword456');

      expect(adapter.calls, ['POST /api/v1/users/me/change-password']);
      expect(captured, {'old_password': 'old123', 'new_password': 'newPassword456'});
    });
  });

  group('BoilerHouseService photos API', () {
    late AppDatabase db;
    late SyncRepository syncRepo;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      syncRepo = SyncRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('getBoilerHousePhotos нормализует относительные /uploads URL и сохраняет абсолютные', () async {
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/boiler-houses/42/photos/', (_) {
        return const FakeReply(200, [
          {
            'id': 1,
            'url': '/uploads/photos/boiler_house/42/a.jpg',
            'thumbnail_url': '/uploads/photos/boiler_house/42/thumb_a.jpg',
          },
          {
            'id': 2,
            'url': 'https://cdn.example.com/b.jpg',
            'thumbnail_url': null,
          },
        ]);
      });

      final service = BoilerHouseService(fakeDio(adapter), syncRepo);
      final photos = await service.getBoilerHousePhotos(42);

      expect(photos, hasLength(2));
      expect(photos[0].url, 'https://test.local/uploads/photos/boiler_house/42/a.jpg');
      expect(photos[0].thumbnailUrl, 'https://test.local/uploads/photos/boiler_house/42/thumb_a.jpg');
      expect(photos[1].url, 'https://cdn.example.com/b.jpg');
      expect(photos[1].thumbnailUrl, isNull);
    });

    test('uploadBoilerHousePhoto отправляет multipart с file и device_id', () async {
      final tmpDir = await Directory.systemTemp.createTemp('bh_photo_test_');
      final file = File('${tmpDir.path}/boiler.jpg');
      await file.writeAsBytes([0xFF, 0xD8, 0xFF, 0xD9]);
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });

      final adapter = FakeAdapter();
      String? sentDeviceId;
      int sentFilesCount = 0;
      adapter.on('POST', '/api/v1/boiler-houses/42/photos/', (req) {
        final fd = req.data as FormData;
        for (final entry in fd.fields) {
          if (entry.key == 'device_id') sentDeviceId = entry.value;
        }
        sentFilesCount = fd.files.length;
        return const FakeReply(201, {
          'id': 99,
          'url': '/uploads/photos/boiler_house/42/uploaded.jpg',
          'thumbnail_url': '/uploads/photos/boiler_house/42/thumb_uploaded.jpg',
        });
      });

      final service = BoilerHouseService(fakeDio(adapter), syncRepo);
      final photo = await service.uploadBoilerHousePhoto(42, file.path, deviceId: 'dev-xyz');

      expect(sentDeviceId, 'dev-xyz');
      expect(sentFilesCount, 1);
      expect(photo.id, 99);
      expect(photo.url, 'https://test.local/uploads/photos/boiler_house/42/uploaded.jpg');
    });

    test('deleteBoilerHousePhoto передаёт device_id в query и игнорирует 404', () async {
      final adapter = FakeAdapter();
      String? sentDeviceId;
      var callCount = 0;
      adapter.on('DELETE', '/api/v1/boiler-houses/42/photos/7', (req) {
        callCount++;
        sentDeviceId = req.queryParameters['device_id']?.toString();
        return callCount == 1 ? const FakeReply(204, null) : const FakeReply(404, {'detail': 'Not found'});
      });

      final service = BoilerHouseService(fakeDio(adapter), syncRepo);
      await service.deleteBoilerHousePhoto(42, 7, deviceId: 'dev-del');
      expect(sentDeviceId, 'dev-del');

      // Повторное удаление при 404 не падает
      await service.deleteBoilerHousePhoto(42, 7, deviceId: 'dev-del');
      expect(callCount, 2);
    });
  });

  group('UI интеграция новых эндпоинтов', () {
    Widget wrapWithDio(FakeAdapter adapter, Widget child) {
      return ProviderScope(
        overrides: [dioProvider.overrideWithValue(fakeDio(adapter))],
        child: MaterialApp(home: child),
      );
    }

    testWidgets('BillingScreen: кнопка закрытия периода видна и вызывает POST /period/close', (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/tariffs/billing-periods', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/payment-documents/periods', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/payment-documents/stats', (_) => const FakeReply(200, {'periods': []}));
      adapter.on('POST', '/api/v1/payment-documents/period/close', (_) {
        return const FakeReply(200, {
          'created': 10,
          'skipped': 2,
          'total_debt_carried': 12500.5,
        });
      });

      try {
        await tester.pumpWidget(ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            dioProvider.overrideWithValue(fakeDio(adapter)),
          ],
          child: const MaterialApp(home: BillingScreen()),
        ));
        await tester.pumpAndSettle();

        final closeBtn = find.textContaining('Закрыть период (');
        await tester.scrollUntilVisible(closeBtn, 200);
        expect(closeBtn, findsOneWidget);

        await tester.tap(closeBtn);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);

        await tester.tap(find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byIcon(Icons.lock_clock),
        ));
        await tester.pumpAndSettle();

        expect(adapter.calls, contains('POST /api/v1/payment-documents/period/close'));
        expect(find.text('Период закрыт'), findsOneWidget);
      } finally {
        await tester.runAsync(() => db.close());
      }
    });

    testWidgets('SubsidiesScreen: загружает словари /sources и /statuses и показывает кнопку массового назначения',
        (tester) async {
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/subsidies/sources', (_) {
        return const FakeReply(200, {
          'sources': {'budget': 'Бюджетный фонд'}
        });
      });
      adapter.on('GET', '/api/v1/subsidies/statuses', (_) {
        return const FakeReply(200, {
          'statuses': {'assigned': 'Назначена'}
        });
      });
      adapter.on('GET', '/api/v1/subsidies/', (_) => const FakeReply(200, {'items': []}));
      adapter.on('GET', '/api/v1/subsidies/stats', (_) => const FakeReply(200, {'total_count': 0}));

      await tester.pumpWidget(wrapWithDio(adapter, const SubsidiesScreen()));
      await tester.pumpAndSettle();

      expect(adapter.calls, containsAll(['GET /api/v1/subsidies/sources', 'GET /api/v1/subsidies/statuses']));
      expect(find.byIcon(Icons.group_add_rounded), findsOneWidget);
    });

    testWidgets('ReceiptGenerationScreen: загружает /receipts/templates и показывает выбор шаблона', (tester) async {
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/locations/', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/payment-documents/periods', (_) => const FakeReply(200, ['2026-03-01']));
      adapter.on('GET', '/api/v1/organizations/', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/receipts/templates', (_) {
        return const FakeReply(200, [
          {'key': 'standard', 'label': 'Стандартная квитанция', 'description': 'Полная квитанция ЖКУ с QR-кодом'},
          {'key': 'compact', 'label': 'Компактная квитанция', 'description': 'Уменьшенный формат'},
        ]);
      });

      await tester.pumpWidget(wrapWithDio(adapter, const ReceiptGenerationScreen()));
      await tester.pumpAndSettle();

      expect(adapter.calls, contains('GET /api/v1/receipts/templates'));
      expect(find.text('Стандартная квитанция — Полная квитанция ЖКУ с QR-кодом'), findsOneWidget);
    });

    testWidgets('ImportXlsScreen: кнопка истории открывает лист с GET /import/history', (tester) async {
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/boiler-houses/', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/import/history', (_) {
        return const FakeReply(200, [
          {
            'period_date': '2026-03-01',
            'import_source': 'march_billing.xls',
            'documents_count': 48,
            'last_updated': '2026-03-15T10:20:00',
          }
        ]);
      });

      await tester.pumpWidget(wrapWithDio(adapter, const ImportXlsScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.history_rounded));
      await tester.pumpAndSettle();

      expect(adapter.calls, contains('GET /api/v1/import/history'));
      expect(find.text('march_billing.xls'), findsOneWidget);
      expect(find.text('48 док.'), findsOneWidget);
    });

    test('UserService: активные геолокации, latest-location, ping-location и activity', () async {
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/users/active', (_) {
        return const FakeReply(200, [
          {'user_id': '5', 'latitude': 42.98, 'longitude': 47.50, 'timestamp': '2026-03-15T10:00:00'},
        ]);
      });
      adapter.on('GET', '/api/v1/users/5/latest-location', (_) {
        return const FakeReply(200, {'user_id': '5', 'latitude': 42.99, 'longitude': 47.51});
      });
      adapter.on('POST', '/api/v1/users/5/ping-location', (_) {
        return const FakeReply(200, {'status': 'success', 'method': 'websocket', 'message': 'Ping sent'});
      });
      adapter.on('GET', '/api/v1/users/5/activity', (_) {
        return const FakeReply(200, [
          {'id': 1, 'action_type': 'update', 'timestamp': '2026-03-15T12:00:00', 'changes': {'role': 'ADMIN'}},
        ]);
      });

      final service = UserService(fakeDio(adapter));
      final active = await service.getActiveUserLocations();
      final latest = await service.getLatestUserLocation(5);
      final ping = await service.pingUserLocation(5);
      final activity = await service.getUserActivity(5);

      expect(active, hasLength(1));
      expect(latest['latitude'], 42.99);
      expect(ping['method'], 'websocket');
      expect(activity.first['action_type'], 'update');
    });

    test('fetchHouseDocumentTypes загружает /house-documents/types и откатывается к fallback', () async {
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/house-documents/types', (_) {
        return const FakeReply(200, [
          {'code': 'tech_passport', 'label': 'Технический паспорт'},
          {'code': 'act', 'label': 'Акт'},
        ]);
      });
      final types = await fetchHouseDocumentTypes(fakeDio(adapter));
      expect(types, hasLength(2));
      expect(types.first['code'], 'tech_passport');

      // Ошибка сервера → локальный fallback из 7 типов
      final errAdapter = FakeAdapter();
      errAdapter.on('GET', '/api/v1/house-documents/types', (_) => const FakeReply(500, {'detail': 'err'}));
      final fallback = await fetchHouseDocumentTypes(fakeDio(errAdapter));
      expect(fallback.length, kDefaultHouseDocumentTypes.length);
    });

    testWidgets('PermissionEditorScreen: применяет пресет роли из GET /permissions/presets', (tester) async {
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/permissions/registry', (_) {
        return const FakeReply(200, {
          'items': [
            {'key': 'account.read', 'description': 'Чтение ЛС', 'category': 'account'},
            {'key': 'account.create', 'description': 'Создание ЛС', 'category': 'account'},
          ],
        });
      });
      adapter.on('GET', '/api/v1/permissions/7', (_) {
        return const FakeReply(200, {
          'role': 'OPERATOR',
          'is_admin': false,
          'permissions': {'account.read': true, 'account.create': false},
        });
      });
      adapter.on('GET', '/api/v1/permissions/presets', (_) {
        return const FakeReply(200, [
          {
            'role_key': 'MANAGER',
            'display_name': 'Начальник участка',
            'description': 'Расширенный доступ',
            'permissions': {'account.read': true, 'account.create': true},
          },
        ]);
      });

      await tester.pumpWidget(ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(adapter)),
          currentUserIdProvider.overrideWithValue(1),
        ],
        child: const MaterialApp(
          home: PermissionEditorScreen(userId: 7, userName: 'Иванов'),
        ),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.layers_outlined));
      await tester.pumpAndSettle();

      expect(adapter.calls, contains('GET /api/v1/permissions/presets'));
      expect(find.text('Начальник участка'), findsOneWidget);

      await tester.tap(find.text('Начальник участка'));
      await tester.pumpAndSettle();

      // После применения пресета появились несохранённые изменения → кнопка «Сохранить»
      expect(find.text('Сохранить'), findsOneWidget);
    });

    testWidgets('CashierDetailScreen: кнопка удаления вызывает DELETE /payment-documents/{id}', (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/payment-documents/55/details', (_) {
        return const FakeReply(200, {
          'id': 55,
          'account_id': 10,
          'account_number': '100-01',
          'fio': 'Тестов Тест',
          'address': 'ул. Тестовая, 1',
          'period_date': '2026-03-01',
          'services': [],
          'totals': {'debt_start': 0, 'charged': 100, 'paid': 0, 'recalc': 0, 'debt_end': 100},
          'period_history': [],
          'ledger': [],
        });
      });
      adapter.on('DELETE', '/api/v1/payment-documents/55', (_) {
        return const FakeReply(200, {'status': 'deleted', 'id': 55});
      });

      await tester.pumpWidget(ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(fakeDio(adapter)),
          permissionStateProvider.overrideWith(
            () => _FixedPermissionNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {PermissionKey.accountDelete: true},
            )),
          ),
        ],
        child: const MaterialApp(home: CashierDetailScreen(docId: 55)),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.delete_outline_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Удалить платёжный документ?'), findsOneWidget);

      await tester.tap(find.text('Удалить'));
      await tester.pumpAndSettle();

      expect(adapter.calls, contains('DELETE /api/v1/payment-documents/55'));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    });

    testWidgets('ReportsScreen: оборотная ведомость использует серверный GET /reports/turnover', (tester) async {
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/payment-documents/periods', (_) => const FakeReply(200, ['2026-03-01']));
      adapter.on('GET', '/api/v1/payment-documents/statistics', (_) => const FakeReply(200, {}));
      adapter.on('GET', '/api/v1/payment-documents/', (_) => const FakeReply(200, {'items': []}));
      adapter.on('GET', '/api/v1/payment-documents/reports/turnover', (_) {
        return const FakeReply(200, {
          'period': '2026-03-01',
          'total': {
            'debt_start': 0,
            'charged': 5000,
            'paid': 4500,
            'recalc': 0,
            'debt_end': 500,
            'docs_count': 12,
            'debtors_count': 2,
            'collection_rate': 90.0,
          },
          'by_service': {
            'parking': {
              'label': 'Автостоянка',
              'debt_start': 0,
              'charged': 1000,
              'paid': 800,
              'recalc': 0,
              'debt_end': 200,
            },
          },
        });
      });

      await tester.pumpWidget(wrapWithDio(adapter, const ReportsScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Оборотная ведомость'));
      await tester.pumpAndSettle();

      expect(adapter.calls, contains('GET /api/v1/payment-documents/reports/turnover'));
      expect(find.text('Автостоянка'), findsOneWidget);
      expect(find.textContaining('Собираемость: 90.0%'), findsOneWidget);
    });
  });
}
