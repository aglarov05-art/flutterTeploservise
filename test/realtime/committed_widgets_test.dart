import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/operation_jobs_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/widgets/live_billing_form.dart';
import 'package:teploservice_flutter/widgets/live_conflict_guard.dart';

RealtimeDomainEvent _update(
  String type, {
  Map<String, dynamic>? data,
  bool deleted = false,
}) => RealtimeDomainEvent(
  entityType: type,
  entityId: '42',
  entityIdInt: 42,
  action: deleted
      ? RealtimeAction.delete
      : data == null
      ? RealtimeAction.reload
      : RealtimeAction.update,
  rawAction: deleted
      ? 'delete'
      : data == null
      ? 'reload'
      : 'update',
  entityData: data,
  receivedAt: DateTime.now(),
);

void main() {
  testWidgets(
    'Открытая форма принимает чистые поля, сохраняет черновик и блокирует удалённую запись',
    (tester) async {
      final rate = TextEditingController(text: '10');
      final note = TextEditingController(text: 'вчера');
      final bus = RealtimeEventBus();
      late LiveConflictController controller;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [realtimeEventBusProvider.overrideWithValue(bus)],
          child: MaterialApp(
            home: Scaffold(
              body: LiveBillingForm(
                entity: 'tariff',
                path: 'tariffs',
                record: const {
                  'id': 42,
                  'rate': 10,
                  'note': 'вчера',
                  'updated_at': '2026-12-14T00:00:01Z',
                },
                fields: {'rate': rate, 'note': note},
                selection: () => {},
                applySelection: (_) {},
                builder: (context, setter, guard) {
                  controller = guard;
                  return Column(
                    children: [
                      TextField(controller: rate),
                      TextField(controller: note),
                      if (guard.hasWarning)
                        LiveConflictBanner(controller: guard),
                      FilledButton(
                        onPressed: guard.canSave && !guard.hasConflict
                            ? () {}
                            : null,
                        child: const Text('Сохранить'),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField).first, '14');
      bus.publish(
        _update(
          'tariff',
          data: {
            'rate': 10,
            'note': 'сегодня',
            'updated_at': '2026-12-14T00:00:02Z',
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(rate.text, '14');
      expect(note.text, 'сегодня');
      expect(controller.hasConflict, isFalse);
      bus.publish(
        _update(
          'tariff',
          data: {
            'rate': 15,
            'note': 'сегодня',
            'updated_at': '2026-12-14T00:00:03Z',
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(rate.text, '14');
      expect(controller.conflictingFields, {'rate': 15});
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Сохранить'),
            )
            .onPressed,
        isNull,
      );
      controller.keepMyInput();
      await tester.pumpAndSettle();
      expect(controller.baseVersion, '2026-12-14T00:00:03Z');
      expect(rate.text, '14');
      bus.publish(_update('tariff', deleted: true));
      await tester.pumpAndSettle();
      expect(controller.canSave, isFalse);
      expect(rate.text, '14');
      await tester.pumpWidget(const SizedBox.shrink());
      bus.dispose();
      rate.dispose();
      note.dispose();
    },
  );

  testWidgets('История задания обновляет итог без повторного запуска импорта', (
    tester,
  ) async {
    final bus = RealtimeEventBus();
    final dio = Dio();
    var reads = 0;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          expect(options.method, 'GET');
          expect(options.path, '/operation-jobs/');
          final running = reads++ == 0;
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'total': 1,
                'items': [
                  {
                    'id': 'job',
                    'kind': 'xls_import',
                    'status': running ? 'running' : 'completed',
                    'progress_current': running ? 1 : 10,
                    'progress_total': 10,
                    'result': {if (!running) 'updated': 8},
                  },
                ],
              },
            ),
          );
        },
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          realtimeEventBusProvider.overrideWithValue(bus),
          dioProvider.overrideWithValue(dio),
        ],
        child: const MaterialApp(home: OperationJobsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Выполняется'), findsOneWidget);
    bus.publish(_update('operation_job'));
    bus.publish(_update('operation_job'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    await tester.pumpAndSettle();
    expect(find.text('Обновлено 8'), findsOneWidget);
    expect(find.textContaining('Завершено'), findsOneWidget);
    expect(reads, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    bus.dispose();
    dio.close();
  });
}
