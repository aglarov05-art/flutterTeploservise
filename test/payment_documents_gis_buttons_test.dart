import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';

class _FixedPermissionNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snapshot;
  _FixedPermissionNotifier(this._snapshot);

  @override
  PermissionSnapshot build() => _snapshot;
}

Dio _stubDio([List<RequestOptions>? requests]) {
  final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'));
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        final path = options.path;
        if (path.startsWith('/gis/')) {
          requests?.add(options);
          if (path != '/gis/preflight') {
            return handler.reject(DioException(requestOptions: options));
          }
          return handler.resolve(Response(
            requestOptions: options,
            statusCode: 200,
            data: const <String, dynamic>{
              'requisites': {'valid': true, 'errors': [], 'warnings': []},
              'houses': {'total': 1, 'missing_fias': 0, 'missing_oktmo': 0},
              'accounts': {'total': 3, 'missing_fias': 0, 'missing_premise': 0,
                'missing_jku': 1, 'missing_gis_number': 0},
              'documents': {'total': 3, 'ready': 2, 'problems': 1,
                'with_advance': 0, 'with_recalculation': 0},
            },
          ));
        }
        if (path == '/payment-documents/periods') {
          return handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: ['2026-03-01', '2026-02-01'],
            ),
          );
        }
        if (path == '/payment-documents/locations') {
          return handler.resolve(
            Response(requestOptions: options, statusCode: 200, data: const [{'id': 7, 'name': 'Дом 7'}]),
          );
        }
        if (path == '/payment-documents/statistics') {
          return handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'debtors_count': 2,
                'total_debt': 15000.0,
                'total_charged': 40000.0,
                'total_paid': 25000.0,
              },
            ),
          );
        }
        if (path == '/payment-documents/') {
          return handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {'items': const [], 'total': 0},
            ),
          );
        }
        return handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: const {}),
        );
      },
    ),
  );
  return dio;
}

List<dynamic> _overridesFor({
  List<RequestOptions>? requests,
  required bool canDataImport,
  required bool canAccountImport,
  required bool canDataExport,
}) {
  return [
    dioProvider.overrideWithValue(_stubDio(requests)),
    permissionStateProvider.overrideWith(
      () => _FixedPermissionNotifier(
        PermissionSnapshot(
          isLoaded: true,
          permissions: {
            PermissionKey.dataImport: canDataImport,
            PermissionKey.accountImport: canAccountImport,
            PermissionKey.dataExport: canDataExport,
            PermissionKey.accountCreate: true,
          },
        ),
      ),
    ),
    outboxSummaryProvider.overrideWith((_) => Stream.value(const OutboxSummary())),
    outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
    outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
    serverReachabilityProvider.overrideWith(() => ServerReachabilityNotifier(() async => true)),
  ];
}

void main() {
  for (final (problems, confirmed) in [
    (false, false), (true, false), (false, true), (true, true),
  ]) {
    testWidgets('Проверка и выгрузка ПД сохраняют дом и месяц, отчёт = $problems, итог по услуге = $confirmed', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final requests = <RequestOptions>[];
      await tester.pumpWidget(ProviderScope(
        overrides: _overridesFor(canDataImport: true, canAccountImport: false,
            canDataExport: true, requests: requests).cast(),
        child: const MaterialApp(home: PaymentDocumentsScreen()),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Дом').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Дом 7').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('payment_docs_gis_export_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('За месяц'));
      await tester.pumpAndSettle();
      final check = find.byKey(const ValueKey('gis_component_totals'));
      expect(tester.widget<CheckboxListTile>(check).value, isFalse);
      if (confirmed) {
        await tester.tap(check);
        await tester.pumpAndSettle();
        expect(tester.widget<CheckboxListTile>(check).value, isTrue);
      }
      await tester.tap(find.byKey(const ValueKey('gis_pd_export_confirm_btn')));
      // Пока открыт диалог проверки, под ним работает индикатор экспорта.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.textContaining('Готово 2 из 3.'), findsOneWidget);
      expect(find.textContaining('Дом 7\nМарт 2026'), findsOneWidget);
      expect(requests.single.path, '/gis/preflight');
      await tester.tap(find.text(problems ? 'Скачать файл проблем' : 'Выгрузить 2'));
      await tester.pumpAndSettle();
      expect(requests, hasLength(2));
      expect(requests.last.path, problems
          ? '/gis/export/payment-documents/problems' : '/gis/export/payment-documents');
      for (final request in requests) {
        expect(request.queryParameters['period'], '2026-03-01');
        expect(request.queryParameters['location_id'], 7);
        expect(request.queryParameters['component_totals_confirmed'], confirmed ? true : null);
      }
    });
  }

  testWidgets(
    'desktop (1200x800) shows Загрузить/Выгрузить and opens GIS PD export sheet',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: _overridesFor(
            canDataImport: true,
            canAccountImport: false,
            canDataExport: true,
          ).cast(),
          child: const MaterialApp(home: PaymentDocumentsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('payment_docs_gis_import_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('payment_docs_gis_export_btn')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('payment_docs_gis_export_btn')));
      await tester.pumpAndSettle();

      expect(find.text('Платёжные документы'), findsOneWidget);
      expect(find.text('Выгрузка в шаблон ГИС ЖКХ'), findsOneWidget);
      expect(find.text('За всё время'), findsOneWidget);
      expect(find.text('За месяц'), findsOneWidget);
      expect(find.text('Выгрузить файл ГИС ЖКХ'), findsOneWidget);

      await tester.tap(find.text('За месяц'));
      await tester.pumpAndSettle();
      expect(find.text('Расчётный месяц'), findsOneWidget);
      expect(find.text('Март 2026'), findsWidgets);

      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pumpAndSettle();
      expect(find.text('Выгрузка в шаблон ГИС ЖКХ'), findsNothing);
    },
  );

  testWidgets(
    'mobile (320, 360, 390) and wide (900) render cleanly with one pair and zero overflow',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final size in const [
        Size(320, 667),
        Size(360, 800),
        Size(390, 844),
        Size(900, 800),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          ProviderScope(
            overrides: _overridesFor(
              canDataImport: true,
              canAccountImport: false,
              canDataExport: true,
            ).cast(),
            child: const MaterialApp(home: PaymentDocumentsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final importBtn = find.byKey(const ValueKey('payment_docs_gis_import_btn'));
        final exportBtn = find.byKey(const ValueKey('payment_docs_gis_export_btn'));
        expect(importBtn, findsOneWidget);
        expect(exportBtn, findsOneWidget);

        if (size.width < 900) {
          final countCenter = tester.getCenter(find.text('0 док.'));
          final importCenter = tester.getCenter(importBtn);
          expect((countCenter.dy - importCenter.dy).abs(), lessThan(8));
        }
      }
    },
  );

  testWidgets('respects accountImport / dataImport / dataExport permissions', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Ни одного права — скрыты обе кнопки
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('perm_none'),
        overrides: _overridesFor(
          canDataImport: false,
          canAccountImport: false,
          canDataExport: false,
        ).cast(),
        child: const MaterialApp(home: PaymentDocumentsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('payment_docs_gis_import_btn')), findsNothing);
    expect(find.byKey(const ValueKey('payment_docs_gis_export_btn')), findsNothing);

    // Только accountImport — видна только кнопка Загрузить (Импорт XLS)
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('perm_account_import'),
        overrides: _overridesFor(
          canDataImport: false,
          canAccountImport: true,
          canDataExport: false,
        ).cast(),
        child: const MaterialApp(home: PaymentDocumentsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('payment_docs_gis_import_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('payment_docs_gis_export_btn')), findsNothing);
  });
}
