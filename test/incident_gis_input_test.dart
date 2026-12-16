import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/providers/incident_form_controller.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/screens/gis_executors_screen.dart';
import 'package:teploservice_flutter/screens/incident_form_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/gis_executor_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'offline/fake_adapter.dart';

class _EmptyMap extends MapData {
  @override
  MapDataState build() => MapDataState();
}

void main() {
  testWidgets(
    'M04 Время и ответственный защищены до возврата исходных значений',
    (tester) async {
      final incident = IncidentResponse(
        id: 1,
        title: 'Порыв',
        status: IncidentStatus.open,
        severity: '1',
        startedAt: '2026-01-03T11:00:00',
      );
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mapDataProvider.overrideWith(_EmptyMap.new),
            usersProvider.overrideWithValue(const AsyncData([])),
          ],
          child: MaterialApp(navigatorKey: nav, home: const Scaffold()),
        ),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => IncidentFormScreen(initialIncident: incident),
        ),
      );
      await tester.pumpAndSettle();
      final form = find.byType(IncidentFormScreen);
      final ctrl = ProviderScope.containerOf(
        tester.element(form),
        listen: false,
      ).read(incidentFormControllerProvider(incident).notifier);
      Future<void> verify() async {
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Выйти без сохранения?'), findsOneWidget);
        await tester.tap(find.text('Продолжить правку'));
        await tester.pumpAndSettle();
        expect(form, findsOneWidget);
      }

      ctrl.updateStartedAt(DateTime(2026, 1, 3, 12));
      await verify();
      ctrl.updateStartedAt(DateTime(2026, 1, 3, 11));
      ctrl.updateFinishedAt(DateTime(2026, 1, 3, 14));
      await verify();
      ctrl.updateFinishedAt(null);
      ctrl.updateAssignedTo(37);
      await verify();
      ctrl.updateAssignedTo(null);
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(form, findsNothing);
      expect(find.text('Выйти без сохранения?'), findsNothing);
    },
  );
  for (final edit in [false, true]) {
    testWidgets(
      'M08 ${edit ? "Изменение" : "Создание"} исполнителя с повтором после ошибки',
      (tester) async {
        const guid = '6309ddc8-558c-42f7-ae66-bd62aa47a321';
        const original = GisExecutor(id: 7, gisGuid: guid, fullName: 'Иванов');
        final method = edit ? 'PUT' : 'POST';
        final path = '/api/v1/gis/executors${edit ? "/7" : ""}';
        final adapter = FakeAdapter()
          ..on(method, path, (_) => const FakeReply.offline());
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              dioProvider.overrideWithValue(fakeDio(adapter)),
              gisExecutorsProvider.overrideWith(
                (_) async => edit ? [original] : [],
              ),
            ],
            child: const MaterialApp(home: GisExecutorsScreen()),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(edit ? 'Иванов' : 'Добавить'));
        await tester.pumpAndSettle();
        final fields = find.byType(TextFormField);
        final save = find.text('Сохранить');
        await tester.enterText(fields.at(0), '   ');
        await tester.enterText(fields.at(1), 'invalid');
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(find.text('Укажите ФИО'), findsOneWidget);
        expect(find.textContaining('Укажите GUID'), findsOneWidget);
        expect(adapter.calls, isEmpty);
        await tester.enterText(fields.at(0), 'Петров');
        await tester.enterText(fields.at(1), guid);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(adapter.calls, ['$method $path']);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('Петров'), findsOneWidget);
        expect(
          tester.widget<TextFormField>(fields.at(1)).controller!.text,
          guid,
        );
        adapter.on(
          method,
          path,
          (req) => FakeReply(200, {'id': 7, ...(req.data as Map)}),
        );
        await tester.tap(save);
        if (kIsWeb) {
          // Dio завершает чтение ответа в очереди браузера, которую
          // pumpAndSettle на виртуальных часах сам не обрабатывает.
          for (var frame = 0; frame < 8; frame++) {
            await tester.pump(const Duration(milliseconds: 100));
            if (find.byType(AlertDialog).evaluate().isEmpty) break;
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          }
        }
        await tester.pumpAndSettle();
        expect(adapter.calls, ['$method $path', '$method $path']);
        expect(adapter.requests.last.data['full_name'], 'Петров');
        expect(find.byType(AlertDialog), findsNothing);
      },
    );
  }
}
