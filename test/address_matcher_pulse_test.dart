import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/address_matcher_models.dart';
import 'package:teploservice_flutter/services/address_matcher_service.dart';
import 'package:teploservice_flutter/widgets/address_matcher_pulse.dart';
import 'package:teploservice_flutter/widgets/address_matcher_widgets.dart';

EnrichmentEstimate estimate(
  int count, {
  int limit = 200,
  int threshold = 100,
  int? requests,
  int cached = 0,
  int minutesMin = 0,
  int minutesMax = 0,
}) => EnrichmentEstimate.fromJson({
  'provider': 'pulse',
  'scope': 'below_100',
  'pulse_threshold': threshold,
  'gray_zone_total': count,
  'already_checked': 6,
  'local_only_count': count > 0 ? 1 : 0,
  'estimated_requests': requests ?? count,
  'estimated_minutes_min': minutesMin,
  'estimated_minutes_max': minutesMax,
  'cached_count': cached,
  'max_api_calls': limit,
  'exceeds_limit': (requests ?? count) > limit,
});

Future<void> openDialog(
  WidgetTester tester,
  Future<EnrichmentEstimate> Function(int) load, {
  ValueChanged<PulseAddressLaunch?>? onResult,
  List<int> selected = const [],
  List<int>? visible,
  Future<EnrichmentEstimate> Function(List<int>)? loadSelected,
  Future<EnrichmentEstimate> Function()? loadUnresolved,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final launch = await showDialog<PulseAddressLaunch>(
                context: context,
                builder: (_) => PulseAddressDialog(
                  initialThreshold: 100,
                  selectedRowIds: selected,
                  visibleSelectedRowIds: visible ?? selected,
                  estimate: (scope, n, ids) => switch (scope) {
                    'unresolved' => loadUnresolved!(),
                    'selected' => loadSelected!(ids!),
                    _ => load(n),
                  },
                  errorText: (e) => e.toString(),
                ),
              );
              onResult?.call(launch);
            },
            child: const Text('Проверить'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Проверить'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Обе выгрузки Excel работают на чистой установке без папки кэша',
    () async {
      final root = await Directory.systemTemp.createTemp('address-export-');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await root.delete(recursive: true);
      });
      final dio = Dio();
      const bytes = [80, 75, 3, 4];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) {
            handler.resolve(
              Response<List<int>>(requestOptions: req, data: bytes),
            );
          },
        ),
      );
      final service = AddressMatcherService(dio);
      for (final custom in [false, true]) {
        final cache = Directory('${root.path}/Caches/$custom');
        expect(cache.existsSync(), isFalse);
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'getTemporaryDirectory');
          return cache.path;
        });
        final file = custom
            ? await service.exportXlsxWithConfig(
                sessionId: 'demo',
                config: const ExportConfigPayload(
                  sourceColumns: ['Адрес'],
                  resultColumns: ['status', 'pulse_comment'],
                  referenceColumns: [],
                ),
              )
            : await service.exportXlsx(
                sessionId: 'demo',
                colorHighlight: true,
                includeSummary: true,
              );
        expect(file.parent.path, cache.path);
        expect(await file.readAsBytes(), bytes);
      }
    },
  );

  test(
    'Одинаковые пороги сметы и запуска без ключей других сервисов',
    () async {
      final dio = Dio();
      final requests = <RequestOptions>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) {
            requests.add(req);
            handler.resolve(
              Response(
                requestOptions: req,
                data: {'provider': 'pulse', 'local_only_count': 2},
              ),
            );
          },
        ),
      );
      final service = AddressMatcherService(dio);
      for (final n in [1, 96, 100]) {
        final result = await service.estimateEnrichment(
          sessionId: 's1',
          provider: 'pulse',
          pulseThreshold: n,
          llmBaseUrl: 'https://other.invalid',
          llmModel: 'old',
          maxApiCalls: 200,
        );
        expect(result.localOnlyCount, 2);
        await service.startEnrichment(
          sessionId: 's1',
          provider: 'pulse',
          pulseThreshold: n,
          maxApiCalls: 200,
          dadataApiKey: 'secret',
          llmApiKey: 'secret',
          llmBaseUrl: 'https://other.invalid',
        );
        final expected = {
          'provider': 'pulse',
          'scope': 'below_100',
          'pulse_threshold': n,
          'max_api_calls': 200,
        };
        expect(requests[0].method, 'GET');
        expect(
          requests[0].path,
          '/address-matcher/sessions/s1/enrichment-estimate',
        );
        expect(requests[0].queryParameters, expected);
        expect(requests[1].method, 'POST');
        expect(requests[1].path, '/address-matcher/sessions/s1/enrich');
        expect(requests[1].data, {...expected, 'confirmed': true});
        requests.clear();
      }
      await service.startEnrichment(
        sessionId: 's1',
        provider: 'llm',
        llmApiKey: 'external-key',
      );
      expect(requests.single.data['llm_api_key'], 'external-key');
      expect(requests.single.data.containsKey('pulse_threshold'), isFalse);
      requests.clear();
      await service.getItems(sessionId: 's1', status: 'PULSE_SUGGESTIONS');
      expect(requests.single.method, 'GET');
      expect(requests.single.path, '/address-matcher/sessions/s1/rows');
      expect(requests.single.queryParameters['status'], 'PULSE_SUGGESTIONS');
      requests.clear();
      await service.patchRow(
        sessionId: 's1',
        rowIndex: 5,
        ifUnmodifiedSince: '2026-12-01T10:00:00Z',
        action: 'PICK_REFERENCE',
        refIndex: 0,
        pulseConfirmation: true,
      );
      expect(requests.single.method, 'PATCH');
      expect(requests.single.path, '/address-matcher/sessions/s1/rows/5');
      expect(
        requests.single.headers['If-Unmodified-Since'],
        '2026-12-01T10:00:00Z',
      );
      expect(requests.single.data, {
        'action': 'PICK_REFERENCE',
        'ref_index': 0,
        'apply_to_street': false,
        'pulse_confirmation': true,
      });
      requests.clear();
      await service.patchRow(
        sessionId: 's1',
        rowIndex: 5,
        action: 'PICK_REFERENCE',
        refIndex: 0,
      );
      expect(requests.single.data.containsKey('pulse_confirmation'), isFalse);
    },
  );

  test('Видимый процент не округляется до порога', () {
    expect(AddressMatcherLabels.score(99.99), '99,99%');
    expect(AddressMatcherLabels.score(92.7), '92,7%');
    expect(AddressMatcherLabels.score(100), '100%');
    expect(AddressMatcherLabels.stageLabel('pulse'), contains('Pulse AI'));
    expect(MatcherSessionInfo.fromJson({}).pulseThreshold, 100);
  });

  testWidgets(
    'Показываем совет с идентификатором 0 отдельно от выбора оператора',
    (tester) async {
      const pulse = {
        'provider': 'pulse',
        'checked': true,
        'best_candidate_id': 0,
        'reason_ru': 'Проверьте корпус по документам.',
      };
      for (final key in ['llm_result', 'pulse_result']) {
        final item = MatcherRowItem.fromJson({
          'effective_status': 'DISPUTED',
          'top_candidates': [
            {'ref_index': 9},
            {'ref_index': 0, 'ref_raw': 'ул. Гоголя, 15'},
          ],
          key: pulse,
          if (key == 'pulse_result') 'llm_result': {'provider': 'llm'},
          'llm_relation': 'different_address',
        });
        expect(
          item.llmRelation,
          key == 'llm_result' ? null : 'different_address',
        );
        expect(item.effectiveRefIndex, isNull);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PulseAddressAdvice(item: item)),
          ),
        );
        expect(find.text('Pulse AI предлагает вариант № 2'), findsOneWidget);
        expect(find.text(pulse['reason_ru'] as String), findsOneWidget);
      }
      expect(
        MatcherRowItem.fromJson({
          'llm_result': {...pulse, 'provider': 'llm'},
        }).pulseResult,
        isNull,
      );
      expect(
        MatcherRowItem.fromJson({
          'pulse_result': null,
          'llm_result': pulse,
        }).pulseResult,
        isNull,
      );
    },
  );

  test(
    'Pulse AI передаёт одинаковые номера в URL и JSON только для выборки',
    () async {
      final requests = <RequestOptions>[];
      final dio = Dio(BaseOptions(listFormat: ListFormat.csv));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, next) {
            requests.add(req);
            next.resolve(
              Response(
                requestOptions: req,
                data: {
                  'provider': 'pulse',
                  'scope': 'selected',
                  'selected_count': 2,
                  'row_ids': [0, 1],
                },
              ),
            );
          },
        ),
      );
      final service = AddressMatcherService(dio);
      final est = await service.estimateEnrichment(
        sessionId: 'sid',
        provider: 'pulse',
        rowIds: [0, 1, 1],
      );
      expect(est.selectedCount, 2);
      expect(est.rowIds, [0, 1]);
      await service.startEnrichment(
        sessionId: 'sid',
        provider: 'pulse',
        rowIds: [0, 1],
      );
      expect(requests.first.uri.queryParametersAll['row_ids'], ['0', '1']);
      expect(requests.first.uri.query, contains('row_ids=0&row_ids=1'));
      expect(requests.last.data, {
        'provider': 'pulse',
        'confirmed': true,
        'row_ids': [0, 1],
      });
      await service.estimateEnrichment(
        sessionId: 'sid',
        provider: 'pulse',
        rowIds: null,
      );
      expect(requests.last.uri.queryParameters.containsKey('row_ids'), isFalse);
      expect(requests.last.uri.queryParameters['scope'], 'below_100');
      await service.startEnrichment(
        sessionId: 'sid',
        provider: 'pulse',
        rowIds: null,
      );
      expect(requests.last.data.containsKey('row_ids'), isFalse);
      expect(requests.last.data['scope'], 'below_100');
      final maxIds = List.generate(300, (i) => i);
      await service.estimateEnrichment(
        sessionId: 'sid',
        provider: 'pulse',
        rowIds: maxIds,
      );
      expect(requests.last.uri.queryParametersAll['row_ids'], hasLength(300));
      final sent = requests.length;
      for (final ids in [
        <int>[],
        [...maxIds, 300],
        [-1],
        [2147483648],
      ]) {
        await expectLater(
          service.estimateEnrichment(
            sessionId: 'sid',
            provider: 'pulse',
            rowIds: ids,
          ),
          throwsArgumentError,
        );
        await expectLater(
          service.startEnrichment(
            sessionId: 'sid',
            provider: 'pulse',
            rowIds: ids,
          ),
          throwsArgumentError,
        );
      }
      expect(requests, hasLength(sent));
    },
  );

  test(
    'Проверка спорных и ненайденных не отправляет порог и номера строк',
    () async {
      final requests = <RequestOptions>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, next) {
            requests.add(req);
            next.resolve(
              Response(
                requestOptions: req,
                data: {
                  'provider': 'pulse',
                  'scope': 'unresolved',
                  'gray_zone_total': 524,
                },
              ),
            );
          },
        ),
      );
      final service = AddressMatcherService(dio);
      final estimate = await service.estimateEnrichment(
        sessionId: 'sid',
        provider: 'pulse',
        scope: 'unresolved',
        pulseThreshold: 42,
      );
      expect(estimate.scope, 'unresolved');
      expect(estimate.grayZoneTotal, 524);
      await service.startEnrichment(
        sessionId: 'sid',
        provider: 'pulse',
        scope: 'unresolved',
        pulseThreshold: 42,
        maxApiCalls: 90,
      );
      const expected = {'provider': 'pulse', 'scope': 'unresolved'};
      expect(requests.first.uri.queryParameters, expected);
      expect(requests.last.data, {
        ...expected,
        'confirmed': true,
        'max_api_calls': 90,
      });
      for (final ids in [
        <int>[],
        [0],
      ]) {
        await expectLater(
          service.estimateEnrichment(
            sessionId: 'sid',
            provider: 'pulse',
            scope: 'unresolved',
            rowIds: ids,
          ),
          throwsArgumentError,
        );
        await expectLater(
          service.startEnrichment(
            sessionId: 'sid',
            provider: 'pulse',
            scope: 'unresolved',
            rowIds: ids,
          ),
          throwsArgumentError,
        );
      }
      await expectLater(
        service.startEnrichment(
          sessionId: 'sid',
          provider: 'pulse',
          scope: 'selected',
        ),
        throwsArgumentError,
      );
      expect(requests, hasLength(2));
    },
  );

  test(
    'Pulse AI не принимает запуск в режиме, отличном от подтверждённого',
    () async {
      final dio = Dio();
      var sent = 0;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            sent++;
            handler.resolve(
              Response(
                requestOptions: request,
                data: {
                  'provider': 'pulse',
                  'scope': 'below_100',
                  'pulse_threshold': 100,
                },
              ),
            );
          },
        ),
      );
      await expectLater(
        AddressMatcherService(dio).startEnrichment(
          sessionId: 'sid',
          provider: 'pulse',
          scope: 'unresolved',
        ),
        throwsA(isA<PulseScopeNotConfirmed>()),
      );
      expect(sent, 1);
    },
  );

  final input = find.byKey(const ValueKey('pulse_threshold'));
  final start = find.byKey(const ValueKey('pulse_start'));
  final unresolved = find.byKey(const ValueKey('pulse_unresolved'));

  testWidgets(
    'Старое API и несовместимая смета блокируют проверку спорных и ненайденных',
    (tester) async {
      final replies = <Map<String, dynamic>>[
        {'scope': 'below_100', 'pulse_threshold': 100},
        {'scope': 'disputed'},
        {'provider': 'llm'},
        {
          'row_ids': [0, 7],
        },
        {'selected_count': 2},
        {'gray_zone_total': 0},
      ].iterator;
      await openDialog(
        tester,
        (n) async => estimate(5),
        loadUnresolved: () async {
          expect(replies.moveNext(), isTrue);
          return EnrichmentEstimate.fromJson({
            'provider': 'pulse',
            'scope': 'unresolved',
            'gray_zone_total': 2,
            ...replies.current,
          });
        },
      );
      await tester.pumpAndSettle();
      await tester.tap(unresolved);
      await tester.pumpAndSettle();
      expect(input, findsNothing);
      for (int i = 0; i < 5; i++) {
        expect(
          find.textContaining('не подтвердил проверку только спорных'),
          findsOneWidget,
        );
        expect(tester.widget<FilledButton>(start).onPressed, isNull);
        final retry = find.text('Повторить расчёт');
        await tester.ensureVisible(retry);
        await tester.pumpAndSettle();
        await tester.tap(retry);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
      }
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      expect(find.textContaining('Нет новых спорных'), findsOneWidget);
    },
  );

  testWidgets(
    'Спорные и ненайденные не зависят от ошибочного ввода порога и старого ответа',
    (tester) async {
      tester.view.physicalSize = const Size(350, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final delayed = Completer<EnrichmentEstimate>();
      PulseAddressLaunch? launch;
      await openDialog(
        tester,
        (_) => delayed.future,
        onResult: (result) => launch = result,
        loadUnresolved: () async => EnrichmentEstimate.fromJson({
          'provider': 'pulse',
          'scope': 'unresolved',
          'gray_zone_total': 581,
        }),
      );
      await tester.enterText(input, '101');
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      await tester.ensureVisible(unresolved);
      await tester.pumpAndSettle();
      await tester.tap(unresolved);
      await tester.pumpAndSettle();
      delayed.complete(estimate(5));
      await tester.pumpAndSettle();
      expect(find.text('К проверке по всему реестру — 581'), findsOneWidget);
      expect(find.textContaining('на всех страницах реестра'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(start);
      await tester.pumpAndSettle();
      expect(launch?.scope, 'unresolved');
      expect(launch?.rowIds, isNull);
    },
  );

  testWidgets('Отмеченные строки требуют подтверждения выборки сервером', (
    tester,
  ) async {
    final replies = <Map<String, dynamic>>[
      {'scope': 'below_100', 'pulse_threshold': 100},
      {'selected_count': null},
      {'selected_count': 1},
      {'row_ids': null},
      {
        'row_ids': [4, 8],
      },
      {'gray_zone_total': 3},
      {'provider': 'llm'},
      {'gray_zone_total': 0},
      {
        'row_ids': [7, 0],
      },
    ].iterator;
    await openDialog(
      tester,
      (n) async => estimate(5, threshold: n),
      selected: [0, 7],
      loadSelected: (ids) async {
        expect(ids, [0, 7]);
        expect(replies.moveNext(), isTrue);
        return EnrichmentEstimate.fromJson({
          'provider': 'pulse',
          'scope': 'selected',
          'selected_count': 2,
          'row_ids': [0, 7],
          'gray_zone_total': 1,
          ...replies.current,
        });
      },
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('совпадении 100%'), findsOneWidget);
    expect(input, findsNothing);
    for (int i = 0; i < 7; i++) {
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      expect(
        find.textContaining('не подтвердил выбор отмеченных строк'),
        findsOneWidget,
      );
      final retry = find.text('Повторить расчёт');
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
    }
    expect(find.text('К проверке — 0 из 2 отмеченных'), findsOneWidget);
    expect(tester.widget<FilledButton>(start).onPressed, isNull);
    final toggle = find.byKey(const ValueKey('pulse_by_threshold'));
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pulse_selected_only')));
    await tester.pumpAndSettle();
    expect(find.text('К проверке — 1 из 2 отмеченных'), findsOneWidget);
    expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
  });

  testWidgets('301 отметка блокирует смету и запуск без обрезки выборки', (
    tester,
  ) async {
    final calls = <List<int>>[];
    await openDialog(
      tester,
      (n) async => estimate(5),
      selected: List.generate(301, (i) => i),
      visible: [0],
      loadSelected: (ids) async {
        calls.add(ids);
        return estimate(1);
      },
    );
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(find.textContaining('до 300 отмеченных строк'), findsOneWidget);
    expect(tester.widget<FilledButton>(start).onPressed, isNull);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('Смена режима отбрасывает запоздавшую оценку по отметкам', (
    tester,
  ) async {
    final delayed = Completer<EnrichmentEstimate>();
    PulseAddressLaunch? launch;
    await openDialog(
      tester,
      (n) async => estimate(5),
      selected: [0],
      loadSelected: (_) => delayed.future,
      onResult: (value) => launch = value,
    );
    await tester.tap(find.byKey(const ValueKey('pulse_by_threshold')));
    await tester.pumpAndSettle();
    delayed.complete(estimate(40));
    await tester.pumpAndSettle();
    expect(find.textContaining('к проверке 5'), findsOneWidget);
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(launch, (
      scope: 'below_100',
      threshold: 100,
      maxApiCalls: 200,
      rowIds: null,
    ));
  });

  testWidgets('Проверка по порогу и локальный отбор не считаются ошибкой', (
    tester,
  ) async {
    for (final checked in [true, false]) {
      final status = checked ? 'Локально' : 'Не проверялось';
      final comment = checked
          ? 'У дома нет однозначного адреса для поиска.'
          : 'Сходство 80% достигло установленного порога 80%.';
      final item = MatcherRowItem.fromJson({
        'effective_status': 'DISPUTED',
        'pulse_result': {
          'provider': 'pulse',
          'status_ru': status,
          'checked': checked,
          'browser_checked': false,
          'ai_comment': comment,
          'comment_source': 'local',
          'unit_comment': 'Совпали номера 110-б и 110Б.',
          'reason_ru': comment,
          'best_candidate_id': 2,
          'best_candidate_raw': 'ул. Гоголя, 15, кв. 110Б',
        },
      });
      expect(item.pulseResult?.checked, checked);
      expect(item.pulseResult?.browserChecked, isFalse);
      expect(item.pulseResult?.hasError, isFalse);
      expect(item.pulseSuggestion, isNull);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PulseAddressAdvice(
              item: item,
              onAccept: () => fail('Локальный вывод'),
            ),
          ),
        ),
      );
      expect(find.text('Pulse AI · $status'), findsOneWidget);
      expect(find.textContaining(comment), findsOneWidget);
      expect(find.text('Дом (локально) · $comment'), findsOneWidget);
      expect(
        find.text('Помещение · Совпали номера 110-б и 110Б.'),
        findsOneWidget,
      );
      expect(find.textContaining('не завершил проверку'), findsNothing);
      expect(find.text('Принять подсказку'), findsNothing);
    }
  });

  testWidgets(
    'Статус дома и оба комментария сохраняются, занятый ЛС не предлагается',
    (tester) async {
      const house =
          'В названии улицы опечатка. Проезд и улица относятся к разным адресным объектам.';
      const unit = 'Помещение уже занято строкой № 29, проверьте лицевой счёт.';
      for (final verdict in ['ДА', 'НЕТ', 'НЕЯСНО']) {
        final status = {
          'ДА': 'Подтверждён',
          'НЕТ': 'Не подтверждён',
          'НЕЯСНО': 'Неясно',
        }[verdict];
        final item = MatcherRowItem.fromJson({
          'effective_status': 'DISPUTED',
          'top_candidates': [
            {'ref_index': 0, 'collision_count': verdict == 'ДА' ? 1 : 0},
          ],
          'pulse_result': {
            'provider': 'pulse',
            'checked': true,
            'browser_checked': true,
            'house_verdict': verdict,
            'ai_comment': house,
            'unit_comment': unit,
            'reason_ru': '$house $unit',
            'best_candidate_id': 0,
            'best_candidate_raw': 'проезд Юсупова, 3, кв. 29',
          },
        });
        expect(item.pulseResult?.houseVerdict, verdict);
        expect(item.pulseResult?.statusRu, status);
        expect(item.pulseSuggestion, isNull);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 212,
                child: PulseAddressAdvice(
                  item: item,
                  compact: true,
                  onAccept: () => fail('Занятый ЛС'),
                ),
              ),
            ),
          ),
        );
        expect(find.text('Pulse AI · $status'), findsOneWidget);
        expect(find.textContaining(house), findsOneWidget);
        expect(tester.widget<Text>(find.text('Дом · $house')).maxLines, isNull);
        expect(
          tester.widget<Text>(find.text('Помещение · $unit')).maxLines,
          isNull,
        );
        expect(find.textContaining('проезд Юсупова, 3, кв. 29'), findsNothing);
        expect(find.text('Принять подсказку'), findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('Порог меняет время, объём кэша и число запросов', (
    tester,
  ) async {
    await openDialog(
      tester,
      (n) async => switch (n) {
        100 => estimate(
          130,
          requests: 101,
          cached: 29,
          minutesMin: 30,
          minutesMax: 40,
        ),
        78 => estimate(
          4,
          threshold: n,
          requests: 2,
          cached: 2,
          minutesMin: 1,
          minutesMax: 1,
        ),
        _ => estimate(3, threshold: n, requests: 0, cached: 2),
      },
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('30–40 мин.'), findsOneWidget);
    expect(find.text('Из кэша — 29'), findsOneWidget);
    expect(find.textContaining('101 запросов'), findsOneWidget);
    await tester.enterText(input, '78');
    await tester.pump();
    expect(find.textContaining('30–40 мин.'), findsNothing);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.textContaining('примерно 1 мин.'), findsOneWidget);
    expect(find.text('Из кэша — 2'), findsOneWidget);
    await tester.enterText(input, '20');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.textContaining('запросы к Google не нужны'), findsOneWidget);
    expect(find.textContaining('мин.'), findsNothing);
    expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
  });

  testWidgets('Непроверенные, занятые и уже решённые строки не подтверждаем', (
    tester,
  ) async {
    const pulse = {
      'provider': 'pulse',
      'checked': true,
      'best_candidate_id': 3,
      'best_candidate_raw': 'ул. Ленина, 4',
      'reason_ru': 'Дом найден',
    };
    for (final fields in [
      {
        'pulse_result': {
          ...pulse,
          'checked': false,
          'error': 'timeout',
          'reason_ru': 'Истекло время ожидания',
        },
      },
      {
        'top_candidates': [
          {'ref_index': 3, 'collision_count': 1},
        ],
      },
      {'effective_ref_index': 4},
      {'effective_status': 'AUTO', 'effective_ref_index': 3},
      {'manual_action': 'MARK_NOT_FOUND'},
      for (final fields in [
        {'status_ru': 'Неясно'},
        {'verdict_conflict': true},
      ])
        {
          'pulse_result': {
            ...pulse,
            'browser_checked': true,
            'house_verdict': 'ДА',
            ...fields,
          },
        },
      {
        'pulse_result': {...pulse, 'best_candidate_id': null},
      },
    ]) {
      final item = MatcherRowItem.fromJson({
        'effective_status': 'NOT_FOUND',
        'pulse_result': pulse,
        ...fields,
      });
      expect(item.pulseSuggestion, isNull);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PulseAddressAdvice(
              item: item,
              onAccept: () => fail('Нельзя подтверждать'),
            ),
          ),
        ),
      );
      expect(find.text('Принять подсказку'), findsNothing);
      expect(find.text('ул. Ленина, 4'), findsNothing);
      if (item.pulseResult?.checked == false) {
        expect(find.text('Истекло время ожидания'), findsOneWidget);
        expect(find.textContaining('не завершил проверку'), findsOneWidget);
      }
    }
  });

  testWidgets('Проверка порога, устаревшие ответы и сбой сметы', (
    tester,
  ) async {
    final pending = Completer<EnrichmentEstimate>();
    final requested = <int>[];
    await openDialog(tester, (n) async {
      requested.add(n);
      if (n == 100) return pending.future;
      if (n == 85 && requested.where((value) => value == 85).length == 1) {
        throw 'Сервис временно недоступен';
      }
      return estimate(n == 1 ? 0 : 17, threshold: n);
    });
    bool canStart() => tester.widget<FilledButton>(start).onPressed != null;
    expect(canStart(), isFalse);
    for (final value in ['0', '101', '', '20.5']) {
      await tester.enterText(input, value);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.textContaining('целое число'), findsOneWidget);
      expect(canStart(), isFalse);
    }
    expect(requested, [100]);
    await tester.enterText(input, '99');
    await tester.enterText(input, '85');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(requested, [100, 85]);
    expect(find.textContaining('временно недоступен'), findsOneWidget);
    expect(canStart(), isFalse);
    pending.complete(estimate(1000));
    await tester.pump();
    expect(canStart(), isFalse);
    await tester.tap(find.text('Повторить расчёт'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ниже 85% · к проверке 17'), findsOneWidget);
    expect(canStart(), isTrue);
    await tester.enterText(input, '1');
    await tester.pump();
    expect(canStart(), isFalse);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.textContaining('Нет новых адресов'), findsOneWidget);
    expect(find.textContaining('Уже проверено ранее — 6'), findsOneWidget);
    expect(canStart(), isFalse);
  });

  testWidgets(
    'Изменение порога сбрасывает временное разрешение и отмена не запускает проверку',
    (tester) async {
      final pending = Completer<EnrichmentEstimate>();
      final launches = <PulseAddressLaunch?>[];
      await openDialog(
        tester,
        (n) => n == 70
            ? pending.future
            : Future.value(estimate(350, threshold: n)),
        onResult: launches.add,
      );
      await tester.pumpAndSettle();
      final more = find.byType(Checkbox);
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      await tester.tap(more);
      await tester.pumpAndSettle();
      final slider = find.byKey(const ValueKey('pulse_threshold_slider'));
      tester.widget<Slider>(slider).onChanged!(90);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, '90');
      expect(tester.widget<Checkbox>(more).value, isFalse);
      await tester.enterText(input, '70');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      pending.complete(estimate(100, threshold: 70));
      await tester.pump();
      expect(launches, [null]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Порог в ответе и минимальный лимит проверяются до запуска', (
    tester,
  ) async {
    await openDialog(tester, (_) async => estimate(5, limit: 1, threshold: 90));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('не подтвердил выбранный порог'),
      findsOneWidget,
    );
    expect(tester.widget<FilledButton>(start).onPressed, isNull);
    await tester.enterText(input, '90');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(start).onPressed, isNull);
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
  });

  testWidgets('Повышение лимита действует только на подтверждённый запуск', (
    tester,
  ) async {
    PulseAddressLaunch? launch;
    tester.view.physicalSize = const Size(350, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await openDialog(
      tester,
      (_) async => estimate(18000),
      onResult: (value) => launch = value,
    );
    await tester.pumpAndSettle();
    final more = find.byType(Checkbox);
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(more).value, isFalse);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(more).value, isTrue);
    expect(launch, isNull);
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(launch, (
      scope: 'below_100',
      threshold: 100,
      maxApiCalls: 10000,
      rowIds: null,
    ));
  });
}
