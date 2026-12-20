import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/pulse_review_queue_screen.dart';
import 'package:teploservice_flutter/screens/whatsapp_broadcast_screen.dart';
import 'package:teploservice_flutter/screens/whatsapp_dialog_chat_sheet.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/pulse_review_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_scopes.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

const _operatorPerms = PermissionSnapshot(
  isLoaded: true,
  isAdmin: false,
  permissions: {
    PermissionKey.announcementRead: true,
    PermissionKey.announcementCreate: true,
  },
);

const _adminPerms = PermissionSnapshot(
  isLoaded: true,
  isAdmin: true,
  permissions: {
    PermissionKey.announcementRead: true,
    PermissionKey.announcementCreate: true,
    PermissionKey.accountUpdate: true,
  },
);

class _FakeReviewApi implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  bool unavailable = false;
  bool conflictOnAction = false;
  bool botResumedOnComplete = true;
  bool draftFailed = false;
  int? queueFailure;
  Completer<void>? queueWait;
  Completer<void>? releaseStaleWait;
  List<Map<String, dynamic>> staleReleasedPayload = [
    {
      'id': 102,
      'organization_id': 7,
      'priority': 'P1',
      'previous_accepted_by': 5,
    },
  ];
  List<Map<String, dynamic>> tasks = [
    {
      'id': 101,
      'organization_id': 7,
      'channel': 'dm',
      'conversation_id': 55,
      'group_chat_id': null,
      'message_ids': [1001, 1002],
      'decision_id': 'a1b2c3d4e5f6a1b2c3d4e5f6',
      'status': 'REGISTERED_PENDING',
      'reason': 'early_urgent_signal',
      'technical_error': null,
      'priority': 'P0',
      'accepted_by': null,
      'required_at': '2026-12-19T10:00:00Z',
      'registered_at': '2026-12-19T10:00:00Z',
      'available_at': '2026-12-19T10:00:00Z',
      'accepted_at': null,
      'completed_at': null,
      'age_seconds': 420,
      'sla_limit_seconds': 300,
      'sla_breached': true,
      'is_mine': false,
      'milestones': [
        {'state': 'REGISTERED', 'at': '2026-12-19T10:00:00Z'},
      ],
    },
    {
      'id': 102,
      'organization_id': 7,
      'channel': 'direct',
      'conversation_id': null,
      'group_chat_id': 12,
      'message_ids': [2001],
      'status': 'ACCEPTED',
      'reason': 'unresolved_goal',
      'technical_error': 'AI_TIMEOUT',
      'priority': 'P1',
      'accepted_by': 5,
      'required_at': '2026-12-19T10:05:00Z',
      'registered_at': '2026-12-19T10:05:00Z',
      'available_at': '2026-12-19T10:05:00Z',
      'accepted_at': '2026-12-19T10:06:00Z',
      'completed_at': null,
      'age_seconds': 180,
      'sla_limit_seconds': 900,
      'sla_breached': false,
      'is_mine': true,
      'milestones': [
        {'state': 'REGISTERED', 'at': '2026-12-19T10:05:00Z'},
        {'state': 'ACCEPTED', 'at': '2026-12-19T10:06:00Z'},
      ],
    },
    {
      'id': 103,
      'organization_id': 7,
      'channel': 'digest',
      'conversation_id': null,
      'group_chat_id': 14,
      'message_ids': [3001],
      'status': 'COMPLETED',
      'reason': 'worker_error',
      'technical_error': null,
      'priority': 'P2',
      'accepted_by': 5,
      'required_at': '2026-12-19T09:00:00Z',
      'registered_at': '2026-12-19T09:00:00Z',
      'available_at': '2026-12-19T09:00:00Z',
      'accepted_at': '2026-12-19T09:05:00Z',
      'completed_at': '2026-12-19T09:10:00Z',
      'age_seconds': 600,
      'sla_limit_seconds': 3600,
      'sla_breached': false,
      'is_mine': true,
      'milestones': [],
    },
  ];

  Map<String, int> summaryPayload() {
    final open = tasks.where((t) => t['status'] != 'COMPLETED').toList();
    return {
      'open_count': open.length,
      'pending_count': open
          .where((t) => t['status'] == 'REGISTERED_PENDING')
          .length,
      'accepted_count': open.where((t) => t['status'] == 'ACCEPTED').length,
      'p0_count': open.where((t) => t['priority'] == 'P0').length,
      'p1_count': open.where((t) => t['priority'] == 'P1').length,
      'sla_breached_count': open.where((t) => t['sla_breached'] == true).length,
    };
  }

  void seedQueue({int accepted = 0, int pending = 0, int completed = 0}) {
    final examples = tasks;
    tasks = [
      for (var i = 0; i < accepted + pending + completed; i++)
        {
          ...examples[i < accepted ? 1 : (i < accepted + pending ? 0 : 2)],
          'id': i + 1,
          'priority': 'P0',
          'message_ids': [1000 + i],
        },
    ];
  }

  ResponseBody _json(Object body, [int status = 200]) => ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (options.path == '/whatsapp/pulse/reviews/summary') {
      if (unavailable) return _json({'detail': 'Очередь Pulse недоступна.'}, 404);
      return _json(summaryPayload());
    }
    if (options.path == '/whatsapp/pulse/reviews') {
      if (queueWait != null) await queueWait!.future;
      if (unavailable) return _json({'detail': 'Очередь Pulse недоступна.'}, 404);
      if (queueFailure != null) return _json({}, queueFailure!);
      final state = options.queryParameters['state'] ?? 'open';
      final filtered = tasks.where((t) {
        if (state == 'completed') return t['status'] == 'COMPLETED';
        if (state == 'accepted') return t['status'] == 'ACCEPTED';
        if (state == 'pending') return t['status'] == 'REGISTERED_PENDING';
        return t['status'] != 'COMPLETED';
      }).toList();
      final offset = options.queryParameters['offset'] as int;
      final limit = options.queryParameters['limit'] as int;
      return _json({
        'items': filtered.skip(offset).take(limit).toList(),
        'has_more': offset + limit < filtered.length,
      });
    }
    if (options.path == '/whatsapp/pulse/reviews/release-stale' &&
        options.method == 'POST') {
      if (releaseStaleWait != null) await releaseStaleWait!.future;
      if (unavailable) return _json({'detail': 'Очередь Pulse недоступна.'}, 404);
      final released = List<Map<String, dynamic>>.from(staleReleasedPayload);
      for (final item in released) {
        final id = item['id'];
        for (final task in tasks) {
          if (task['id'] == id) {
            task['status'] = 'REGISTERED_PENDING';
            task['accepted_by'] = null;
            task['accepted_at'] = null;
            task['is_mine'] = false;
          }
        }
      }
      return _json({'released_count': released.length, 'released': released});
    }
    if (options.path == '/whatsapp/pulse/reviews/101/draft' &&
        options.method == 'POST') {
      if (draftFailed) return _json({'status': 'provider_error', 'draft': null});
      return _json({
        'status': 'draft',
        'draft': 'Уточните, какой офис вас интересует?',
        'urgent': true,
        'issues': ['Режим работы'],
        'unknowns': ['Офис'],
      });
    }
    if (options.path == '/whatsapp/pulse/reviews/101/hazards/87/reopen' &&
        options.method == 'POST') {
      final next = <String, dynamic>{
        'id': 88, 'source_id': 1001, 'ordinal': 2, 'revision': 2,
        'previous_id': 87, 'state': 'suspected', 'mechanism': 'gas',
        'choices': ['inspection', 'repair'],
      };
      final hazards = tasks.first['hazards'] as List;
      hazards[0]['can_reopen'] = false;
      hazards.add(next);
      tasks.first
        ..['status'] = 'ACCEPTED'
        ..['is_mine'] = true
        ..['accepted_by'] = 5
        ..['completed_at'] = null;
      return _json(next);
    }
    if (options.path == '/whatsapp/pulse/reviews/101/hazards/87/confirm' &&
        options.method == 'POST') {
      final row = tasks.first['hazards'][0] as Map<String, dynamic>;
      row['state'] = options.data['outcome'];
      row['choices'] = <String>[];
      return _json(row);
    }
    final actionMatch = RegExp(
      r'^/whatsapp/pulse/reviews/(\d+)/(accept|release|complete)$',
    ).firstMatch(options.path);
    if (actionMatch != null && options.method == 'POST') {
      final id = int.parse(actionMatch.group(1)!);
      final action = actionMatch.group(2)!;
      if (conflictOnAction) {
        conflictOnAction = false;
        final existing = tasks.firstWhere((t) => t['id'] == id);
        existing['status'] = 'ACCEPTED';
        existing['accepted_by'] = 99;
        existing['is_mine'] = false;
        return _json({'detail': 'Задание недоступно для этого перехода.'}, 409);
      }
      final existing = tasks.firstWhere((t) => t['id'] == id);
      if (action == 'accept') {
        existing['status'] = 'ACCEPTED';
        existing['accepted_by'] = 5;
        existing['is_mine'] = true;
      } else if (action == 'release') {
        existing['status'] = 'REGISTERED_PENDING';
        existing['accepted_by'] = null;
        existing['is_mine'] = false;
      } else if (action == 'complete') {
        existing['status'] = 'COMPLETED';
        existing['completed_at'] = '2026-12-19T10:15:00Z';
        existing['sla_breached'] = false;
        final resumeRequested = options.queryParameters['resume_bot'] == true;
        final resumed =
            resumeRequested && existing['channel'] == 'dm' && botResumedOnComplete;
        return _json({...existing, 'bot_resumed': resumed});
      }
      return _json(existing);
    }

    // Minimal stubs for WhatsappBroadcastScreen entry button & 1-tap chat test.
    if (options.path == '/whatsapp/dialogs/55') {
      return _json({
        'id': 55,
        'contact_name': 'Жилец дома 5',
        'phone': '+79001112233',
        'state': 'needs_operator',
        'bot_paused': true,
        'needs_operator': true,
        'messages': const [],
      });
    }
    if (options.path.contains('/whatsapp/dialogs')) {
      return _json({
        'items': const [],
        'total': 0,
        'summary': {'bot_enabled': true},
      });
    }
    if (options.path.endsWith('/whatsapp/groups')) {
      return _json({'items': const [], 'total': 0});
    }
    if (options.path.contains('/whatsapp/session/status')) {
      return _json({
        'org_id': '7',
        'status': 'ready',
        'phone_number': '+79000001122',
      });
    }
    if (options.path.contains('/boiler-houses/') ||
        options.path.contains('/locations/')) {
      return _json(const []);
    }
    if (options.path.contains('/whatsapp/recipients')) {
      return _json({
        'items': const [],
        'total': 0,
        'with_phone_count': 0,
        'debtors_count': 0,
        'total_debt': 0.0,
      });
    }
    if (options.path.contains('/whatsapp/campaigns')) {
      return _json({'items': const [], 'total': 0});
    }
    if (options.path.contains('/whatsapp/bot/settings')) {
      return _json({'bot_enabled': true});
    }
    return _json({'detail': 'Not found'}, 404);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await TenantService.setOrganization(7);
  });

  tearDown(() async {
    await TenantService.clear();
  });

  Future<ProviderContainer> openQueue(
    WidgetTester tester,
    _FakeReviewApi api, {
    PermissionSnapshot perms = _operatorPerms,
    String initialState = 'open',
    ValueChanged<int>? onOpenConversation,
    ValueChanged<int>? onOpenGroupChat,
  }) async {
    final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
      ..httpClientAdapter = api;
    addTearDown(() => dio.close(force: true));
    tester.view.physicalSize = const Size(420, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer(
      overrides: [
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(false),
        currentOrganizationProvider.overrideWithBuild((_, _) => 7),
        permissionStateProvider.overrideWithBuild((_, _) => perms),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        key: UniqueKey(),
        container: container,
        child: MaterialApp(
          home: PulseReviewQueueScreen(
            initialState: initialState,
            onOpenConversation: onOpenConversation,
            onOpenGroupChat: onOpenGroupChat,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  const next = Key('pulse_review_next_page');
  const previous = Key('pulse_review_previous_page');
  Finder card(int id) => find.byKey(ValueKey('pulse_review_card_$id'));
  RequestOptions lastPage(_FakeReviewApi api) =>
      api.requests.lastWhere((r) => r.path == '/whatsapp/pulse/reviews');
  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  for (final failed in [false, true]) {
    testWidgets('Личный черновик не отправляет ответ и не закрывает задание, сбой $failed',
        (tester) async {
      final api = _FakeReviewApi()..draftFailed = failed;
      api.tasks.first
        ..['status'] = 'ACCEPTED'
        ..['accepted_by'] = 5
        ..['priority'] = 'P2'
        ..['can_draft'] = true
        ..['can_resume_bot'] = false
        ..['is_mine'] = true;
      await openQueue(tester, api);
      expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
      final button = find.byKey(const Key('pulse_review_draft_101'));
      await tester.ensureVisible(button);
      await tap(tester, button);
      expect(api.requests.singleWhere((r) => r.method == 'POST').path,
          '/whatsapp/pulse/reviews/101/draft');
      expect(find.text('Жильцу ничего не отправлено.'), findsOneWidget);
      expect(find.byKey(const Key('pulse_review_complete_resume_101')), findsNothing);
      if (failed) {
        expect(find.textContaining('Черновик недоступен'), findsOneWidget);
      } else {
        expect(find.text('Нужна срочная проверка сотрудником'), findsOneWidget);
        expect(find.text('Уточните, какой офис вас интересует?'), findsOneWidget);
      }
      final complete = find.byKey(const Key('pulse_review_complete_101'));
      await tester.ensureVisible(complete);
      await tap(tester, complete);
      expect(api.tasks.first['status'], 'COMPLETED');
    });
  }

  testWidgets('Переоткрытие требует подтверждения и сохраняет старую проверку',
      (tester) async {
    final api = _FakeReviewApi();
    api.tasks.first
      ..['status'] = 'COMPLETED'
      ..['accepted_by'] = 7
      ..['accepted_at'] = '2026-12-19T10:01:00Z'
      ..['completed_at'] = '2026-12-19T10:05:00Z'
      ..['hazards'] = [
        <String, dynamic>{
          'id': 87, 'source_id': 1001, 'ordinal': 1, 'revision': 1,
          'state': 'eliminated', 'mechanism': 'gas',
          'choices': <String>[], 'can_reopen': true,
        },
      ];
    await openQueue(tester, api, initialState: 'completed');
    final button = find.byKey(const Key('pulse_review_reopen_87'));
    await tester.ensureVisible(button);
    await tap(tester, button);
    await tap(tester, find.text('Отмена'));
    expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
    await tap(tester, button);
    await tap(tester, find.byKey(const Key('pulse_confirm_reopen')));
    final post = api.requests.singleWhere((r) => r.method == 'POST');
    expect(post.path, '/whatsapp/pulse/reviews/101/hazards/87/reopen');
    expect(post.data, {'revision': 1});
    expect(post.extra[retrySkipExtraKey], true);
    expect(lastPage(api).queryParameters['state'], 'accepted');
    expect(button, findsNothing);
    expect(find.byKey(const Key('pulse_review_hazard_88')), findsOneWidget);
    expect(find.byKey(const Key('pulse_review_complete_101')), findsNothing);
    expect(api.tasks.first['hazards'][0]['state'], 'eliminated');
  });

  testWidgets('Проверка одной угрозы не закрывает соседнюю', (tester) async {
    final api = _FakeReviewApi();
    api.tasks.first
      ..['status'] = 'ACCEPTED'
      ..['accepted_by'] = 5
      ..['is_mine'] = true
      ..['hazards'] = [
        for (final id in [87, 88])
          <String, dynamic>{
            'id': id, 'source_id': 1001, 'ordinal': id - 86,
            'revision': 2, 'state': 'reported',
            'mechanism': id == 87 ? 'gas' : 'fire',
            'choices': ['inspection', 'repair'],
          },
      ];
    await openQueue(tester, api);
    expect(lastPage(api).queryParameters['include_hazards'], true);
    final first = find.byKey(const Key('pulse_review_hazard_87'));
    final complete = find.byKey(const Key('pulse_review_complete_101'));
    expect(complete, findsNothing);
    await tester.ensureVisible(first);
    await tap(tester, first);
    final button = find.byKey(const Key('pulse_confirm_result'));
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tap(tester, find.byKey(const Key('pulse_result_repair')));
    await tap(tester, button);
    final check = api.requests.singleWhere((r) => r.path.endsWith('/confirm'));
    expect(check.data, {'revision': 2, 'action': 'repair', 'outcome': 'eliminated'});
    expect(check.extra[retrySkipExtraKey], true);
    expect(first, findsNothing);
    expect(find.byKey(const Key('pulse_review_hazard_88')), findsOneWidget);
    expect(complete, findsNothing);
  });

  testWidgets('Счётчик открывает ожидающее задание за 50 принятыми P0', (
    tester,
  ) async {
    final api = _FakeReviewApi()..seedQueue(accepted: 50, pending: 1);
    await openQueue(tester, api);
    expect(card(1), findsOneWidget);
    expect(card(51), findsNothing);
    await tap(tester, find.text('Ожидают: 1'));
    expect(lastPage(api).queryParameters['state'], 'pending');
    expect(card(51), findsOneWidget);
    expect(find.byKey(const Key('pulse_review_accept_51')), findsOneWidget);
    expect(find.byKey(next), findsNothing);
    await tap(tester, find.text('Открыто: 51'));
    expect(lastPage(api).queryParameters['state'], 'open');
    await tap(tester, find.byKey(next));
    expect(card(51), findsOneWidget);
    expect(lastPage(api).queryParameters['offset'], 50);
    await tap(tester, find.byKey(previous));
    expect(card(1), findsOneWidget);
    expect(lastPage(api).queryParameters['offset'], 0);
  });

  for (final state in ['open', 'pending', 'accepted', 'completed']) {
    testWidgets('Несколько страниц и смена фильтра — $state', (tester) async {
      final api = _FakeReviewApi()
        ..seedQueue(
          accepted: state == 'accepted' ? 101 : 0,
          pending: ['open', 'pending'].contains(state) ? 101 : 0,
          completed: state == 'completed' ? 101 : 0,
        );
      await openQueue(tester, api, initialState: state);
      expect(card(1), findsOneWidget);
      await tap(tester, find.byKey(next));
      expect(card(51), findsOneWidget);
      await tap(tester, find.byKey(next));
      expect(card(101), findsOneWidget);
      expect(lastPage(api).queryParameters, {
        'state': state,
        'offset': 100,
        'limit': 50,
        'include_hazards': true,
      });
      await tap(tester, find.byKey(previous));
      expect(card(51), findsOneWidget);
      await tap(
        tester,
        find.textContaining(state == 'pending' ? 'Открытые' : 'Ожидающие'),
      );
      expect(lastPage(api).queryParameters['offset'], 0);
      expect(
        lastPage(api).queryParameters['state'],
        state == 'pending' ? 'open' : 'pending',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Ошибка страницы сохраняет список, повтор загружает нужное смещение',
    (tester) async {
      final api = _FakeReviewApi()..seedQueue(pending: 61);
      await openQueue(tester, api, initialState: 'pending');
      api.queueFailure = 503;
      await tap(tester, find.byKey(next));
      expect(card(1), findsOneWidget);
      expect(
        find.text('Не удалось обновить очередь Pulse AI.'),
        findsOneWidget,
      );
      api.queueFailure = null;
      await tap(tester, find.text('Повторить'));
      expect(lastPage(api).queryParameters['offset'], 50);
      expect(card(51), findsOneWidget);
      api.queueFailure = 403;
      await tap(tester, find.byKey(previous));
      expect(card(51), findsNothing);
      expect(
        find.text('Недостаточно прав для просмотра очереди Pulse AI.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('После принятия последней задачи вкладка остаётся доступной', (
    tester,
  ) async {
    final api = _FakeReviewApi()..seedQueue(pending: 51);
    await openQueue(tester, api, initialState: 'pending');
    await tap(tester, find.byKey(next));
    await tap(tester, find.byKey(const Key('pulse_review_accept_51')));
    expect(lastPage(api).queryParameters['state'], 'pending');
    expect(lastPage(api).queryParameters['offset'], 0);
    expect(find.text('Ожидают: 50'), findsOneWidget);
    expect(card(1), findsOneWidget);
    expect(find.byKey(next), findsNothing);
  });

  testWidgets(
    'Обновление очереди сохраняет текущую страницу, если она существует',
    (tester) async {
      final api = _FakeReviewApi()..seedQueue(pending: 51);
      final container = await openQueue(tester, api, initialState: 'pending');
      await tap(tester, find.byKey(next));
      api.tasks.last['id'] = 999;
      container
          .read(realtimeEventBusProvider)
          .publish(
            RealtimeDomainEvent.fromActionMap({
              'entity_type': 'pulse_review',
              'action_type': 'create',
              'entity_id': '999',
              'organization_id': 7,
            }),
          );
      await tester.pumpAndSettle();
      expect(card(999), findsOneWidget);
      expect(card(51), findsNothing);
      expect(lastPage(api).queryParameters['offset'], 50);
      api.tasks.removeLast();
      await tap(tester, find.byKey(const Key('pulse_review_refresh_btn')));
      expect(card(1), findsOneWidget);
      expect(card(999), findsNothing);
      expect(lastPage(api).queryParameters['offset'], 0);
    },
  );

  testWidgets('Запоздалая страница не подменяет новый фильтр', (tester) async {
    final api = _FakeReviewApi()..seedQueue(accepted: 51, pending: 1);
    await openQueue(tester, api);
    final wait = Completer<void>();
    api.queueWait = wait;
    await tester.tap(find.byKey(next));
    // Let Dio's request interceptors run without waiting for the response.
    await tester.pump(const Duration(milliseconds: 1));
    expect(lastPage(api).queryParameters['offset'], 50);
    api.queueWait = null;
    await tap(tester, find.text('Ожидают: 1'));
    wait.complete();
    await tester.pumpAndSettle();
    expect(card(52), findsOneWidget);
    expect(card(51), findsNothing);
    expect(find.byKey(previous), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Просмотр следующей страницы сохраняет права и обрабатывает отключение v2',
    (tester) async {
      final api = _FakeReviewApi()..seedQueue(pending: 51);
      await openQueue(
        tester,
        api,
        perms: const PermissionSnapshot(
          isLoaded: true,
          isAdmin: false,
          permissions: {PermissionKey.announcementRead: true},
        ),
      );
      await tap(tester, find.byKey(next));
      expect(card(51), findsOneWidget);
      expect(find.byKey(const Key('pulse_review_accept_51')), findsNothing);
      expect(
        find.byKey(const Key('pulse_review_release_stale_btn')),
        findsNothing,
      );
      api.unavailable = true;
      await tap(tester, find.byKey(previous));
      expect(card(51), findsNothing);
      expect(find.byKey(next), findsNothing);
      expect(
        find.text('Очередь Pulse AI недоступна для этой организации.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('Неопределённая доставка с одним ID требует проверки чата', (
    tester,
  ) async {
    final api = _FakeReviewApi();
    api.tasks.first
      ..['reason'] = 'delivery_unknown'
      ..['message_ids'] = [5001];
    int? opened;
    await openQueue(tester, api, onOpenConversation: (id) => opened = id);
    expect(
      find.text('Доставка не подтверждена. Перед ответом проверьте чат.'),
      findsOneWidget,
    );
    await tap(tester, find.byKey(const Key('pulse_review_open_chat_101')));
    expect(opened, 55);
  });

  testWidgets(
    'Отображает приоритеты P0/P1, SLA-бейдж и выполняет accept, release, complete',
    (tester) async {
      final api = _FakeReviewApi();
      await openQueue(tester, api);

      expect(find.text('Очередь Pulse AI'), findsOneWidget);
      expect(find.text('P0 · Критический'), findsOneWidget);
      expect(find.text('P1 · Срочный'), findsOneWidget);
      expect(find.byKey(const ValueKey('pulse_review_sla_breach_101')), findsOneWidget);
      expect(find.textContaining('SLA нарушен · 7 мин'), findsOneWidget);
      expect(find.text('Открыто: 2'), findsOneWidget);
      expect(find.text('P0: 1'), findsOneWidget);
      expect(find.text('SLA нарушен: 1'), findsOneWidget);

      // Проверяем no-store, отсутствие ретраев и корректную работу офлайн-интерсептора.
      for (final req in api.requests) {
        expect(req.headers['Cache-Control'], 'no-store');
        expect(req.extra[offlineBypassExtraKey], isNot(isTrue));
        expect(req.extra[offlineNoStoreExtraKey], isTrue);
        expect(req.extra[offlineSkipFallbackExtraKey], isTrue);
        expect(req.extra[retrySkipExtraKey], isTrue);
      }

      // Принять задание #101.
      await tester.tap(find.byKey(const ValueKey('pulse_review_accept_101')));
      await tester.pumpAndSettle();
      expect(
        api.requests.any(
          (r) =>
              r.method == 'POST' &&
              r.path == '/whatsapp/pulse/reviews/101/accept',
        ),
        isTrue,
      );
      expect(find.byKey(const ValueKey('pulse_review_complete_101')), findsOneWidget);
      expect(find.byKey(const ValueKey('pulse_review_release_101')), findsOneWidget);

      // Вернуть задание #102 в очередь.
      final releaseBtn = find.byKey(const ValueKey('pulse_review_release_102'));
      await tester.ensureVisible(releaseBtn);
      await tester.tap(releaseBtn);
      await tester.pumpAndSettle();
      final releaseReq = api.requests.lastWhere(
        (r) =>
            r.method == 'POST' &&
            r.path == '/whatsapp/pulse/reviews/102/release',
      );
      expect(releaseReq.queryParameters, containsPair('force', false));
      expect(find.byKey(const ValueKey('pulse_review_accept_102')), findsOneWidget);

      // Завершить задание #101 (по умолчанию бот остаётся на паузе, без ?resume_bot=true).
      final completeBtn = find.byKey(const ValueKey('pulse_review_complete_101'));
      await tester.ensureVisible(completeBtn);
      await tester.tap(completeBtn);
      await tester.pumpAndSettle();
      final completeReq = api.requests.lastWhere(
        (r) =>
            r.method == 'POST' &&
            r.path == '/whatsapp/pulse/reviews/101/complete',
      );
      expect(completeReq.queryParameters, isNot(contains('resume_bot')));
      expect(
        find.text('Задание #101 завершено. Бот остаётся на паузе.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('pulse_review_card_101')), findsNothing);

      // Вкладка «Завершённые» запрашивает state=completed.
      await tester.tap(find.text('Завершённые'));
      await tester.pumpAndSettle();
      expect(
        api.requests.any(
          (r) =>
              r.path == '/whatsapp/pulse/reviews' &&
              r.queryParameters['state'] == 'completed',
        ),
        isTrue,
      );
      expect(find.byKey(const ValueKey('pulse_review_card_101')), findsOneWidget);
      expect(find.byKey(const ValueKey('pulse_review_card_103')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Конфликт 409 показывает сообщение и перезагружает очередь', (
    tester,
  ) async {
    final api = _FakeReviewApi()..conflictOnAction = true;
    await openQueue(tester, api);

    final beforeCount = api.requests
        .where((r) => r.path == '/whatsapp/pulse/reviews')
        .length;
    await tester.tap(find.byKey(const ValueKey('pulse_review_accept_101')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Очередь обновлена'), findsOneWidget);
    final afterCount = api.requests
        .where((r) => r.path == '/whatsapp/pulse/reviews')
        .length;
    expect(afterCount, greaterThan(beforeCount));
    // После обновления кнопка «Принять» у #101 исчезает (задание занято другим).
    expect(find.byKey(const ValueKey('pulse_review_accept_101')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('404 отображает штатное состояние недоступности без ошибки', (
    tester,
  ) async {
    final api = _FakeReviewApi()..unavailable = true;
    await openQueue(tester, api);

    expect(
      find.text('Очередь Pulse AI недоступна для этой организации.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Realtime-событие pulse_review обновляет очередь только для своей организации',
    (tester) async {
      final api = _FakeReviewApi();
      final container = await openQueue(tester, api);
      final bus = container.read(realtimeEventBusProvider);

      int queueCalls() =>
          api.requests.where((r) => r.path == '/whatsapp/pulse/reviews').length;
      final initialCalls = queueCalls();

      // Событие чужой организации (org 99) игнорируется.
      bus.publish(
        RealtimeDomainEvent.fromActionMap({
          'entity_type': 'pulse_review',
          'action_type': 'create',
          'entity_id': '500',
          'organization_id': 99,
        }),
      );
      await tester.pumpAndSettle();
      expect(queueCalls(), initialCalls);

      // Событие своей организации (org 7) обновляет очередь.
      bus.publish(
        RealtimeDomainEvent.fromActionMap({
          'entity_type': 'pulse_review',
          'action_type': 'create',
          'entity_id': '104',
          'organization_id': 7,
        }),
      );
      await tester.pumpAndSettle();
      expect(queueCalls(), greaterThan(initialCalls));
    },
  );

  test(
    'Смена организации (TenantService.sessionGeneration) сбрасывает кэш и отбрасывает запоздалый ответ',
    () async {
      final api = _FakeReviewApi();
      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = api;
      addTearDown(() => dio.close(force: true));

      final service = PulseReviewService(dio);
      await service.fetchSummary();
      await service.fetchQueue(state: 'open');
      expect(service.cachedSummary?.openCount, 2);
      expect(service.cachedQueue('open')?.items, hasLength(2));

      // Смена организации мгновенно инвалидирует кэш.
      await TenantService.setOrganization(8);
      expect(service.cachedSummary, isNull);
      expect(service.cachedQueue('open'), isNull);

      // Запоздалый ответ из прошлой сессии не попадает в кэш новой организации.
      final gate = Completer<void>();
      api.queueWait = gate;
      final staleFuture = service.fetchQueue(state: 'open');
      await Future<void>.delayed(Duration.zero);
      await TenantService.setOrganization(9);
      gate.complete();
      await expectLater(
        staleFuture,
        throwsA(isA<PulseReviewSessionChangedException>()),
      );
      expect(service.cachedQueue('open'), isNull);
    },
  );

  testWidgets(
    'WhatsappBroadcastScreen показывает кнопку очереди Pulse AI с бейджем и открывает экран',
    (tester) async {
      final api = _FakeReviewApi();
      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = api;
      addTearDown(() => dio.close(force: true));
      tester.view.physicalSize = const Size(390, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            isOfflineProvider.overrideWithValue(false),
            currentOrganizationProvider.overrideWithBuild((_, _) => 7),
            permissionStateProvider.overrideWithBuild((_, _) => _adminPerms),
          ],
          child: const MaterialApp(home: WhatsappBroadcastScreen()),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('wa_pulse_review_queue_btn'));
      expect(btn, findsOneWidget);
      expect(find.text('2'), findsWidgets);

      await tester.tap(btn);
      await tester.pumpAndSettle();

      expect(find.byType(PulseReviewQueueScreen), findsOneWidget);
      expect(find.text('Очередь Pulse AI'), findsOneWidget);
      expect(find.text('P0 · Критический'), findsOneWidget);

      // 1-клик «Открыть диалог» из экрана очереди открывает WhatsappDialogChatSheet.
      final openChatBtn = find.byKey(const ValueKey('pulse_review_open_chat_101'));
      expect(openChatBtn, findsOneWidget);
      expect(find.text('Открыть диалог'), findsOneWidget);
      await tester.ensureVisible(openChatBtn);
      await tester.tap(openChatBtn);
      await tester.pumpAndSettle();

      expect(find.byType(PulseReviewQueueScreen), findsNothing);
      expect(find.byType(WhatsappDialogChatSheet), findsOneWidget);
      expect(
        api.requests.any((r) => r.path == '/whatsapp/dialogs/55'),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Опция «Завершить и возобновить бота» шлёт resume_bot=true и честно отражает bot_resumed',
    (tester) async {
      // Случай 1: сервер подтверждает снятие паузы (bot_resumed: true).
      final apiResumed = _FakeReviewApi()..botResumedOnComplete = true;
      await openQueue(tester, apiResumed);

      await tester.tap(find.byKey(const ValueKey('pulse_review_accept_101')));
      await tester.pumpAndSettle();

      final resumeBtn = find.byKey(
        const ValueKey('pulse_review_complete_resume_101'),
      );
      expect(resumeBtn, findsOneWidget);
      // Для не-DM задания (#102, channel=direct) кнопка снятия паузы DM-бота не показывается.
      expect(
        find.byKey(const ValueKey('pulse_review_complete_resume_102')),
        findsNothing,
      );

      await tester.ensureVisible(resumeBtn);
      await tester.tap(resumeBtn);
      await tester.pumpAndSettle();

      final resumedReq = apiResumed.requests.lastWhere(
        (r) =>
            r.method == 'POST' &&
            r.path == '/whatsapp/pulse/reviews/101/complete',
      );
      expect(resumedReq.queryParameters, containsPair('resume_bot', true));
      expect(
        find.text('Задание #101 завершено, пауза бота снята.'),
        findsOneWidget,
      );

      // Случай 2: сервер оставляет бота на паузе (bot_resumed: false, есть другие открытые задания).
      final apiKeptPaused = _FakeReviewApi()..botResumedOnComplete = false;
      await openQueue(tester, apiKeptPaused);
      await tester.tap(find.byKey(const ValueKey('pulse_review_accept_101')));
      await tester.pumpAndSettle();

      final resumeBtn2 = find.byKey(
        const ValueKey('pulse_review_complete_resume_101'),
      );
      await tester.ensureVisible(resumeBtn2);
      await tester.tap(resumeBtn2);
      await tester.pumpAndSettle();

      final keptPausedReq = apiKeptPaused.requests.lastWhere(
        (r) =>
            r.method == 'POST' &&
            r.path == '/whatsapp/pulse/reviews/101/complete',
      );
      expect(keptPausedReq.queryParameters, containsPair('resume_bot', true));
      expect(
        find.text('Задание #101 завершено. Бот остаётся на паузе.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'PulseReviewService.complete по умолчанию не шлёт resume_bot и возвращает botResumed',
    () async {
      final api = _FakeReviewApi()..botResumedOnComplete = true;
      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = api;
      addTearDown(() => dio.close(force: true));
      final service = PulseReviewService(dio);

      final defaultRes = await service.complete(102);
      expect(defaultRes.task.id, 102);
      expect(defaultRes.botResumed, isFalse);
      expect(api.requests.last.queryParameters, isNot(contains('resume_bot')));

      final resumedRes = await service.complete(101, resumeBot: true);
      expect(resumedRes.task.id, 101);
      expect(resumedRes.botResumed, isTrue);
      expect(
        api.requests.last.queryParameters,
        containsPair('resume_bot', true),
      );

      api.botResumedOnComplete = false;
      final blockedRes = await service.complete(101, resumeBot: true);
      expect(blockedRes.botResumed, isFalse);
    },
  );

  testWidgets(
    'Кнопки «Открыть диалог» и «Открыть группу» передают точные ID в колбэки',
    (tester) async {
      final api = _FakeReviewApi();
      int? openedConversation;
      int? openedGroup;
      await openQueue(
        tester,
        api,
        onOpenConversation: (id) => openedConversation = id,
        onOpenGroupChat: (id) => openedGroup = id,
      );

      final dmBtn = find.byKey(const ValueKey('pulse_review_open_chat_101'));
      expect(dmBtn, findsOneWidget);
      expect(find.text('Открыть диалог'), findsOneWidget);
      await tester.tap(dmBtn);
      await tester.pumpAndSettle();
      expect(openedConversation, 55);
      expect(openedGroup, isNull);

      final groupBtn = find.byKey(const ValueKey('pulse_review_open_chat_102'));
      expect(groupBtn, findsOneWidget);
      expect(find.text('Открыть группу'), findsOneWidget);
      await tester.ensureVisible(groupBtn);
      await tester.tap(groupBtn);
      await tester.pumpAndSettle();
      expect(openedGroup, 12);
      expect(tester.takeException(), isNull);
    },
  );

  test('realtime_scopes регистрирует pulse_review и pulse_reviews', () {
    expect(
      realtimeHttpPrefixes('pulse_review'),
      const {'/whatsapp/pulse/reviews'},
    );
    expect(realtimePointScope('pulse_reviews'), 'pulse_review');
  });

  test(
    'PulseReviewService.releaseStale парсит released_count/released, чистит кэш и отбрасывает ответ при смене организации',
    () async {
      final api = _FakeReviewApi();
      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = api;
      addTearDown(() => dio.close(force: true));

      final service = PulseReviewService(dio);
      await service.fetchSummary();
      await service.fetchQueue(state: 'open');
      expect(service.cachedSummary, isNotNull);
      expect(service.cachedQueue('open'), isNotNull);

      final result = await service.releaseStale();
      expect(result.releasedCount, 1);
      expect(result.releasedIds, [102]);
      expect(service.cachedSummary, isNull);
      expect(service.cachedQueue('open'), isNull);
      expect(
        api.requests.last.path,
        '/whatsapp/pulse/reviews/release-stale',
      );
      expect(api.requests.last.method, 'POST');
      expect(api.requests.last.extra[offlineBypassExtraKey], isNot(isTrue));
      expect(api.requests.last.extra[offlineNoStoreExtraKey], isTrue);

      final gate = Completer<void>();
      api.releaseStaleWait = gate;
      final staleFuture = service.releaseStale();
      await Future<void>.delayed(Duration.zero);
      await TenantService.setOrganization(8);
      gate.complete();
      await expectLater(
        staleFuture,
        throwsA(isA<PulseReviewSessionChangedException>()),
      );
    },
  );

  testWidgets(
    'Кнопка «Освободить зависшие по SLA» скрыта для оператора, доступна админу и обновляет очередь',
    (tester) async {
      // Обычный оператор без isAdmin кнопку не видит.
      final operatorApi = _FakeReviewApi();
      await openQueue(tester, operatorApi, perms: _operatorPerms);
      expect(
        find.byKey(const Key('pulse_review_release_stale_btn')),
        findsNothing,
      );

      // Администратор видит кнопку, освобождает зависшие задания и получает обновлённую очередь.
      final adminApi = _FakeReviewApi();
      await openQueue(tester, adminApi, perms: _adminPerms);
      final btn = find.byKey(const Key('pulse_review_release_stale_btn'));
      expect(btn, findsOneWidget);

      final beforeQueueCalls = adminApi.requests
          .where((r) => r.path == '/whatsapp/pulse/reviews')
          .length;
      await tester.tap(btn);
      await tester.pumpAndSettle();

      expect(
        adminApi.requests.any(
          (r) =>
              r.method == 'POST' &&
              r.path == '/whatsapp/pulse/reviews/release-stale',
        ),
        isTrue,
      );
      expect(find.text('Возвращено в очередь: 1'), findsOneWidget);
      final afterQueueCalls = adminApi.requests
          .where((r) => r.path == '/whatsapp/pulse/reviews')
          .length;
      expect(afterQueueCalls, greaterThan(beforeQueueCalls));
      expect(find.byKey(const ValueKey('pulse_review_accept_102')), findsOneWidget);

      // Повторный запуск при 0 зависших заданий сообщает об отсутствии просроченных.
      adminApi.staleReleasedPayload = const [];
      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(find.text('Зависших заданий сверх SLA нет.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
