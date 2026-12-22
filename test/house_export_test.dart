import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/settings/house_export_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_transport.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

class _Fixture {
  final requests = <RequestOptions>[];
  final files = <String>[];
  bool hold = false;
  int? error;
  VoidCallback? complete;

  Future<void> open(
    WidgetTester tester, {
    bool offline = false,
    bool allowed = true,
  }) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    await TenantService.setOrganization(1);
    addTearDown(TenantService.clear);
    const bytes = [80, 75, 3, 4, 1, 2, 3];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('miguelruivo.flutter.plugins.filepicker'),
      (call) async {
        expect(call.method, 'save');
        expect(call.arguments['bytes'], bytes);
        files.add(call.arguments['fileName']);
        return '/saved.xlsx';
      },
    );
    final dio = Dio();
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          requests.add(request);
          if (error != null) {
            handler.reject(
              DioException.badResponse(
                statusCode: error!,
                requestOptions: request,
                response: Response(requestOptions: request, statusCode: error),
              ),
            );
            return;
          }
          void respond() => handler.resolve(
            Response(requestOptions: request, statusCode: 200, data: bytes),
          );
          if (hold) {
            request.onReceiveProgress?.call(10, 20);
            complete = respond;
          } else {
            respond();
          }
        },
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(offline),
          permissionStateProvider.overrideWithBuild(
            (_, _) => PermissionSnapshot(
              isLoaded: true,
              permissions: {
                'data.export': true,
                'saved_location.read': allowed,
              },
            ),
          ),
        ],
        child: const MaterialApp(home: HouseExportScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  final finder = find.text(label);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Выгрузка домов на экране 320×568 — все, одна и несколько категорий',
    (tester) async {
      final app = _Fixture();
      await app.open(tester);
      await _tap(tester, 'Сохранить Excel');
      final first = app.requests.single;
      expect(first.path, '/ai-reports/houses/export');
      expect(first.method, 'POST');
      expect(first.data, {
        'kinds': ['mkd', 'izhs', 'blocked', 'unknown'],
      });
      expect(first.responseType, ResponseType.bytes);
      expect(first.extra[offlineBypassExtraKey], true);
      expect(first.extra[offlineNoStoreExtraKey], true);
      expect(first.extra[offlineSkipFallbackExtraKey], true);
      expect(first.extra[retrySkipExtraKey], true);
      expect(first.extra[httpOnlyExtraKey], true);
      expect(first.receiveTimeout, const Duration(minutes: 5));
      expect(app.files.single, endsWith('.xlsx'));
      await _tap(tester, 'Все категории');
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).enabled,
        false,
      );
      await _tap(tester, 'Без типа');
      await _tap(tester, 'Сохранить Excel');
      expect(app.requests.last.data, {
        'kinds': ['unknown'],
      });
      await _tap(tester, 'ИЖС');
      await _tap(tester, 'Дома блокированной застройки');
      await _tap(tester, 'Сохранить Excel');
      expect(app.requests.last.data, {
        'kinds': ['izhs', 'blocked', 'unknown'],
      });
      expect(app.files, hasLength(3));
      expect(tester.takeException(), isNull);
    },
  );

  for (final leave in ['отмена', 'повторный вход']) {
    testWidgets('Поздний ответ по домам не сохраняется — $leave', (
      tester,
    ) async {
      final app = _Fixture()..hold = true;
      await app.open(tester);
      await tester.tap(find.text('Сохранить Excel'));
      await tester.pumpAndSettle();
      expect(find.text('Загружено 50 %'), findsOneWidget);
      if (leave == 'отмена') {
        await _tap(tester, 'Отменить');
      } else {
        await TenantService.setOrganization(1);
        await tester.pumpAndSettle();
        expect(find.textContaining('Доступ изменился'), findsOneWidget);
      }
      expect(app.requests.single.cancelToken?.isCancelled, true);
      app.complete!();
      await tester.pumpAndSettle();
      expect(app.files, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Сервер отклонил выгрузку домов или не нашёл записей', (
    tester,
  ) async {
    final app = _Fixture()..error = 422;
    await app.open(tester);
    await _tap(tester, 'Сохранить Excel');
    expect(find.textContaining('Нет доступных домов'), findsOneWidget);
    app.error = 403;
    await _tap(tester, 'Сохранить Excel');
    expect(find.textContaining('Доступ изменился'), findsOneWidget);
    expect(app.files, isEmpty);
  });

  testWidgets('Без сети выгрузка домов недоступна', (tester) async {
    final app = _Fixture();
    await app.open(tester, offline: true);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).enabled,
      false,
    );
    expect(app.requests, isEmpty);
  });

  testWidgets('Без чтения домов права на экспорт недостаточно', (tester) async {
    final app = _Fixture();
    await app.open(tester, allowed: false);
    expect(find.text('Сохранить Excel'), findsNothing);
    expect(app.requests, isEmpty);
  });
}
