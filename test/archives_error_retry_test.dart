import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/archives_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';

void main() {
  testWidgets('Сбой загрузки месяца отличается от пустого архива', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final dio = Dio();
    var loads = 0;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (req, handler) {
          if (req.path.endsWith('/by-period') && ++loads == 1) {
            handler.reject(
              DioException(
                requestOptions: req,
                type: DioExceptionType.connectionError,
              ),
            );
            return;
          }
          final data = switch (req.path) {
            '/archives/periods' => [
              {
                'period': '2026-12-01',
                'period_label': 'Декабрь 2026',
                'total_paid': 12345.0,
              },
            ],
            '/archives/summary' => {
              'earliest_period': '2026-12-01',
              'latest_period': '2026-12-01',
            },
            '/archives/by-period' => {'items': [], 'total': 0},
            _ => fail('Unexpected request ${req.path}'),
          };
          handler.resolve(Response(requestOptions: req, data: data));
        },
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: const MaterialApp(home: ArchivesScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('01.12.2026'), findsOneWidget);
    await tester.tap(find.text('Декабрь 2026'));
    await tester.pumpAndSettle();
    expect(find.text('Не удалось загрузить архив за месяц'), findsOneWidget);
    expect(find.text('Записей в архиве: 0'), findsNothing);
    await tester.ensureVisible(find.text('Повторить'));
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(find.text('Записей в архиве: 0'), findsOneWidget);
    expect(loads, 2);
    expect(tester.takeException(), isNull);
  });
}
