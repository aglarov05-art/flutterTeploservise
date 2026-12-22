import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/screens/billing_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/widgets/controlled_dialog.dart';
import 'package:teploservice_flutter/widgets/house_selection_dialog.dart';

import 'offline/fake_adapter.dart';

class _TrackingController extends TextEditingController {
  int disposals = 0;

  @override
  void dispose() {
    disposals++;
    super.dispose();
  }
}

class _DelayedLocationService extends Fake implements LocationService {
  final requests = <Completer<List<SavedLocationResponse>>>[];

  @override
  Future<List<SavedLocationResponse>> searchHouses({
    HouseBuildingKind? houseKind,
    int skip = 0,
    int limit = 20,
    String? q,
    bool unassignedOnly = false,
    HouseDirectorySort? sort,
  }) {
    final response = Completer<List<SavedLocationResponse>>();
    requests.add(response);
    return response.future;
  }
}

Widget _picker(LocationService service) => ProviderScope(
  overrides: [locationServiceProvider.overrideWithValue(service)],
  child: const MaterialApp(home: Scaffold(body: HouseSelectionDialog())),
);

SavedLocationResponse _house(int id, String name) => SavedLocationResponse(
  id: id,
  name: name,
  latitude: 42.9,
  longitude: 47.5,
  createdAt: '2026-01-01T00:00:00Z',
);

void main() {
  for (final submit in [true, false]) {
    testWidgets(
      'dialog disposes both controllers after exit animation (submit=$submit)',
      (tester) async {
        final first = _TrackingController();
        final second = _TrackingController();
        String? result = 'pending';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await showControlledDialog<String>(
                      context: context,
                      controllers: [first, second],
                      builder: (ctx) => AlertDialog(
                        content: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextField(controller: first),
                            TextField(controller: second),
                          ],
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, first.text),
                            child: const Text('Save'),
                          ),
                        ],
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).first, '42');
        if (submit) {
          await tester.tap(find.text('Save'));
        } else {
          await tester.binding.handlePopRoute();
        }
        await tester.pump();
        expect(result, submit ? '42' : null);
        expect([first.disposals, second.disposals], [0, 0]);
        await tester.pumpAndSettle();
        expect([first.disposals, second.disposals], [1, 1]);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('house picker ignores a stale response after a new search', (
    tester,
  ) async {
    final service = _DelayedLocationService();
    await tester.pumpWidget(_picker(service));
    await tester.enterText(find.byType(EditableText), 'Новый');
    await tester.pump(const Duration(milliseconds: 460));
    expect(service.requests, hasLength(2));
    service.requests.last.complete([_house(2, 'Новый дом')]);
    await tester.pumpAndSettle();
    expect(find.text('Новый дом'), findsOneWidget);
    service.requests.first.complete([_house(1, 'Старый дом')]);
    await tester.pumpAndSettle();
    expect(find.text('Новый дом'), findsOneWidget);
    expect(find.text('Старый дом'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('closing the house picker cancels pending offline fallback', (
    tester,
  ) async {
    final service = _DelayedLocationService();
    await tester.pumpWidget(_picker(service));
    await tester.pumpWidget(const SizedBox.shrink());
    service.requests.single.completeError(
      DioException(
        requestOptions: RequestOptions(path: '/locations/'),
        type: DioExceptionType.connectionError,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Массовые начисления запрашивают только активные дома с котельной, включая вторую страницу',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final adapter = FakeAdapter();
      adapter.on(
        'GET',
        '/api/v1/tariffs/billing-periods',
        (_) => const FakeReply(200, []),
      );
      adapter.on('GET', '/api/v1/locations/', (req) {
        final after = req.queryParameters['after_id'] as int;
        return FakeReply(
          200,
          List.generate(
            after == 0 ? 500 : 1,
            (i) => {
              'id': after + i + 1,
              'name': 'Дом ${after + i + 1}',
              'boiler_house_id': 10,
            },
          ),
        );
      });
      final dio = fakeDio(adapter);
      addTearDown(dio.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [dioProvider.overrideWithValue(dio)],
          child: const MaterialApp(home: BillingScreen()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Все дома'));
      await tester.pumpAndSettle();
      final pages = adapter.requests.where((r) => r.path == '/locations/');
      expect(pages.map((r) => r.queryParameters['after_id']), [0, 500]);
      for (final page in pages) {
        expect(page.queryParameters['assigned_only'], true);
        expect(page.queryParameters['off_balance'], 'exclude');
      }
      await tester.enterText(find.byType(EditableText), 'Дом 501');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Дом 501'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Дом 501'), findsOneWidget);
      expect(adapter.requests.last.queryParameters['location_id'], 501);
      expect(tester.takeException(), isNull);
    },
  );
}
