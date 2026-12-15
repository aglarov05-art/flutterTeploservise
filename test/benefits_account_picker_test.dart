import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/screens/benefits_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/widgets/ios_ui.dart';

import 'offline/fake_adapter.dart';

Map<String, dynamic> _account(int id) => {
  'id': id,
  'account_number': id.toString().padLeft(5, '0'),
  'fio': 'Иван Иванов',
  'address': 'Лесная, 1',
};

void main() {
  late FakeAdapter api;
  late Dio dio;
  final search = find.descendant(
    of: find.byType(IosSearchBar),
    matching: find.byType(TextField),
  );
  final initial = find.textContaining('ЛС: 00001');
  final target = find.textContaining('ЛС: 00501');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = FakeAdapter();
    dio = fakeDio(api);
    addTearDown(dio.close);
    api.on('GET', '/api/v1/benefits/', (_) => const FakeReply(200, []));
    api.on(
      'GET',
      '/api/v1/benefits/categories',
      (_) => const FakeReply(200, [
        {'code': 'veteran', 'label': 'Ветеран'},
      ]),
    );
    api.on('POST', '/api/v1/benefits/', (_) => const FakeReply(201, {}));
  });

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> openPicker(
    WidgetTester tester,
    FakeReply Function(RequestOptions) accounts,
  ) async {
    api.on('GET', '/api/v1/accounts/', accounts);
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: const MaterialApp(home: BenefitsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('Добавить льготу'));
    await tap(tester, find.text('Выберите ЛС'));
  }

  Future<void> typeQuery(WidgetTester tester, String query) async {
    await tester.enterText(search, query);
    await tester.pump(const Duration(milliseconds: 310));
    await tester.pump();
  }

  testWidgets('Поиск по полям вне ответа сохраняет выбранный счёт в льготе', (
    tester,
  ) async {
    await openPicker(
      tester,
      (r) => FakeReply(200, [
        _account(r.queryParameters['search'] == null ? 1 : 501),
      ]),
    );
    for (final query in ['Корпус Северный', 'ЖКУ-567', 'Помещение Б']) {
      await typeQuery(tester, query);
      await tester.pumpAndSettle();
      expect(api.requests.last.queryParameters, {
        'skip': 0,
        'limit': 200,
        'search': query,
      });
      expect(target, findsOneWidget);
    }
    await tap(tester, target);
    expect(target, findsOneWidget);
    await tap(tester, find.text('Создать'));
    final saved = api.requests.singleWhere((r) => r.method == 'POST');
    expect(saved.data['account_id'], 501);
  });

  testWidgets('Предыдущие ЛС недоступны сразу при изменении строки', (
    tester,
  ) async {
    await openPicker(
      tester,
      (r) => FakeReply(200, [
        _account(r.queryParameters['search'] == null ? 1 : 501),
      ]),
    );
    expect(initial, findsOneWidget);
    await tester.enterText(search, 'Иван');
    await tester.pump();
    expect(initial, findsNothing);
    expect(find.text('Лицевые счета не найдены'), findsNothing);
    await tester.pumpAndSettle();
    expect(target, findsOneWidget);
  });

  testWidgets('Ответ предыдущего поиска не появляется до отправки нового', (
    tester,
  ) async {
    final gate = Completer<void>();
    dio.interceptors.add(
      InterceptorsWrapper(
        onResponse: (response, handler) async {
          if (response.requestOptions.queryParameters['search'] == 'Ива') {
            await gate.future;
          }
          handler.next(response);
        },
      ),
    );
    await openPicker(
      tester,
      (r) => FakeReply(200, [
        _account(r.queryParameters['search'] == 'Иван' ? 501 : 1),
      ]),
    );
    await typeQuery(tester, 'Ива');
    expect(api.requests.last.queryParameters['search'], 'Ива');
    await tester.enterText(search, 'Иван');
    gate.complete();
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pump();
    expect(initial, findsNothing);
    expect(api.requests.last.queryParameters['search'], 'Ива');
    await tester.pumpAndSettle();
    expect(target, findsOneWidget);
  });

  testWidgets(
    'Повтор поиска после ошибки сохраняет запрос и даёт выбрать 501-й ЛС',
    (tester) async {
      var failed = false;
      final offsets = <int>[];
      await openPicker(tester, (r) {
        final q = r.queryParameters;
        if (q['search'] != 'Иван') return const FakeReply(200, []);
        final skip = q['skip'] as int;
        offsets.add(skip);
        if (!failed) {
          failed = true;
          return const FakeReply(503);
        }
        return FakeReply(
          200,
          List.generate(skip < 400 ? 200 : 101, (i) => _account(skip + i + 1)),
        );
      });
      await typeQuery(tester, 'Иван');
      await tester.pumpAndSettle();
      await tap(tester, find.text('Повторить'));
      for (final button in [
        find.text('Загрузить ещё'),
        find.text('Загрузить ещё'),
        target,
      ]) {
        final list = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .last;
        final position = tester.state<ScrollableState>(list).position;
        for (var i = 0; i < 3 && button.evaluate().isEmpty; ++i) {
          position.jumpTo(position.maxScrollExtent);
          await tester.pumpAndSettle();
        }
        await tap(tester, button);
      }
      expect(offsets, [0, 0, 200, 400]);
      expect(target, findsOneWidget);
    },
  );
}
