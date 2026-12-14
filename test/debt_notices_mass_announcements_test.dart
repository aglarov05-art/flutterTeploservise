import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/debt_notices_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';

class _StaticPermissionNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snap;
  _StaticPermissionNotifier(this._snap);

  @override
  PermissionSnapshot build() => _snap;
}

class _FnAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) _handler;
  _FnAdapter(this._handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      _handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object? data, {int status = 200}) => ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );

List<Map<String, dynamic>> _sampleNotices() => [
      {
        'id': 101,
        'account_id': 501,
        'account_number': '100501',
        'fio': 'Иванов Иван Иванович',
        'address': 'ул. Ленина, д. 10, кв. 5',
        'phone': '+79990001122',
        'period_to': '2026-10-01',
        'debt_amount': 4500.0,
        'notice_type': 'pretrial',
        'notice_type_label': 'Досудебная претензия',
        'status': 'draft',
        'status_label': 'Черновик',
        'issued_date': '2026-11-01',
        'text_content': 'ДОСУДЕБНАЯ ПРЕТЕНЗИЯ',
        'debt_breakdown': {'heating': 4500.0},
        'active_announcement': null,
      },
      {
        'id': 102,
        'account_id': 502,
        'account_number': '100502',
        'fio': 'Петрова Анна Сергеевна',
        'address': 'ул. Мира, д. 20, кв. 12',
        'phone': '+79990003344',
        'period_to': '2026-10-01',
        'debt_amount': 3200.0,
        'notice_type': 'pretrial',
        'notice_type_label': 'Досудебная претензия',
        'status': 'sent',
        'status_label': 'Отправлено',
        'issued_date': '2026-11-01',
        'sent_date': '2026-11-02',
        'text_content': 'ДОСУДЕБНАЯ ПРЕТЕНЗИЯ',
        'debt_breakdown': {'maintenance': 3200.0},
        'active_announcement': {
          'id': 77,
          'title': 'Досудебное уведомление о задолженности',
          'priority': 'urgent',
          'seen': true,
          'views_count': 2,
        },
      },
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('В PDF длинное уведомление продолжается на следующей странице', () async {
    final notices = _sampleNotices();
    notices.first['text_content'] = [
      'ДОСУДЕБНАЯ ПРЕТЕНЗИЯ',
      for (var i = 0; i < 115; i++) 'Расчёт за месяц номер $i',
      'Последний срок оплаты 25.11.2026',
    ].join('\n');
    notices.first['debt_breakdown'] = {
      'heating': 4400,
      'extra': 150,
      'maintenance': -50,
    };

    final result = await generateDebtNoticesPdf(notices);
    final bytes = latin1.decode(result.bytes);
    expect(bytes, startsWith('%PDF-'));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(bytes).length, greaterThan(2));
  });

  testWidgets('При смене ЛС обновляются сумма с допуслугами и период ПД',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final bus = RealtimeEventBus();
    addTearDown(bus.dispose);
    Map<String, dynamic>? created;
    final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
    dio.httpClientAdapter = _FnAdapter((options) async {
      if (options.path == '/accounts/') {
        return _json([
          {'id': 1, 'account_number': '101', 'fio': 'Иванов'},
          {'id': 2, 'account_number': '102', 'fio': 'Петров'},
        ]);
      }
      if (options.path == '/payment-documents/') {
        return _json({
          'items': [
            if (options.queryParameters['account_id'] == 1)
              {'period_date': '2026-01-01', 'total_debt_end': 900}
            else
              {
                'period_date': '2026-02-01',
                'debt_heating_end': 85,
                'debt_maintenance_end': -20,
                'debt_extra_end': 10.75,
              }
          ]
        });
      }
      if (options.path == '/debt-notices/mass-create') {
        created = (options.data as Map).cast<String, dynamic>();
        return _json({'created': 0});
      }
      if (options.method == 'POST' && options.path == '/debt-notices/') {
        created = (options.data as Map).cast<String, dynamic>();
        return _json({'id': 1}, status: 201);
      }
      return _json([]);
    });

    await tester.pumpWidget(ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        realtimeEventBusProvider.overrideWithValue(bus),
        permissionStateProvider.overrideWith(
          () => _StaticPermissionNotifier(const PermissionSnapshot(
            isLoaded: true,
            permissions: {
              PermissionKey.accountRead: true,
              PermissionKey.accountCreate: true,
            },
          )),
        ),
      ],
      child: const MaterialApp(home: DebtNoticesScreen()),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Создать'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выберите ЛС'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Иванов (ЛС: 101)'));
    await tester.pumpAndSettle();
    final amount = find.byType(TextField).first;
    expect(tester.widget<TextField>(amount).controller?.text, '900.00');
    await tester.tap(find.text('Иванов (ЛС: 101)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Петров (ЛС: 102)'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(amount).controller?.text, '75.75');
    await tester.enterText(amount, '75,75');
    await tester.tap(find.text('Создать'));
    await tester.pumpAndSettle();
    expect(created?['account_id'], 2);
    expect(created?['period_to'], '2026-02-01');
    expect(created?['debt_amount'], 75.75);

    await tester.tap(find.byTooltip('Массовое формирование'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '-10');
    await tester.tap(find.text('Сформировать'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Введите сумму от 0'), findsOneWidget);
    expect(created?['min_debt'], isNull);
    await tester.enterText(find.byType(TextField).first, '1 000,75');
    await tester.tap(find.text('Сформировать'));
    await tester.pumpAndSettle();
    expect(created?['min_debt'], 1000.75);
  });

  testWidgets(
      'DebtNoticesScreen shows seen pill and sends mass pretrial announcements with default title',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final bus = RealtimeEventBus();
    addTearDown(bus.dispose);

    Map<String, dynamic>? capturedPostBody;
    final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
    dio.httpClientAdapter = _FnAdapter((options) async {
      if (options.method == 'GET' && options.path == '/debt-notices/') {
        return _json(_sampleNotices());
      }
      if (options.method == 'POST' &&
          options.path == '/debt-notices/mass-send-announcements') {
        capturedPostBody = (options.data as Map).cast<String, dynamic>();
        return _json({
          'status': 'ok',
          'sent_count': 1,
          'marked_sent_count': 1,
          'residents_notified': 1,
          'skipped_already_sent': 0,
          'skipped_duplicate': 0,
          'announcement_ids': [88],
        });
      }
      return _json([]);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          realtimeEventBusProvider.overrideWithValue(bus),
          permissionStateProvider.overrideWith(
            () => _StaticPermissionNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.accountRead: true,
                PermissionKey.accountCreate: true,
                PermissionKey.announcementRead: true,
                PermissionKey.announcementCreate: true,
              },
            )),
          ),
        ],
        child: const MaterialApp(home: DebtNoticesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // На карточке уже прочитанного уведомления показан бейдж «Прочитано жильцом»
    expect(find.text('Прочитано жильцом'), findsOneWidget);
    expect(find.byKey(const Key('debt_notices_mass_send_ann_btn')), findsOneWidget);

    // Открываем диалог массовой отправки жильцам
    await tester.tap(find.byKey(const Key('debt_notices_mass_send_ann_btn')));
    await tester.pumpAndSettle();

    final titleField = tester.widget<TextField>(
      find.byKey(const Key('mass_ann_title_field')),
    );
    expect(
      titleField.controller?.text,
      'Досудебное уведомление о задолженности',
    );

    // Нажимаем «Отправить»
    await tester.tap(find.byKey(const Key('mass_ann_submit_btn')));
    await tester.pumpAndSettle();

    expect(capturedPostBody, isNotNull);
    expect(capturedPostBody!['notice_ids'], [101]); // По умолчанию выбран охват «Черновики (1)»
    expect(capturedPostBody!['title'], 'Досудебное уведомление о задолженности');
    expect(capturedPostBody!['priority'], 'urgent');
    expect(capturedPostBody!['force_fullscreen'], isTrue);
    expect(capturedPostBody!['show_on_every_launch'], isTrue);
    expect(capturedPostBody!['mark_as_sent'], isTrue);
    expect(capturedPostBody!['duration_hours'], 168);

    expect(find.textContaining('Отправлено объявлений: 1'), findsOneWidget);
    expect(find.text('Объявления'), findsOneWidget);
  });

  testWidgets(
      'DebtNoticesScreen hides mass announcement send controls without announcement.create permission',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final bus = RealtimeEventBus();
    addTearDown(bus.dispose);

    final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
    dio.httpClientAdapter = _FnAdapter((options) async {
      if (options.method == 'GET' && options.path == '/debt-notices/') {
        return _json(_sampleNotices());
      }
      return _json([]);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          realtimeEventBusProvider.overrideWithValue(bus),
          permissionStateProvider.overrideWith(
            () => _StaticPermissionNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.accountRead: true,
                PermissionKey.announcementRead: true,
                PermissionKey.announcementCreate: false,
              },
            )),
          ),
        ],
        child: const MaterialApp(home: DebtNoticesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('debt_notices_mass_send_ann_btn')), findsNothing);
  });

  testWidgets(
      'DebtNoticesScreen selection mode allows selecting specific notice and sending announcement',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final bus = RealtimeEventBus();
    addTearDown(bus.dispose);

    Map<String, dynamic>? capturedPostBody;
    final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
    dio.httpClientAdapter = _FnAdapter((options) async {
      if (options.method == 'GET' && options.path == '/debt-notices/') {
        return _json(_sampleNotices());
      }
      if (options.method == 'POST' &&
          options.path == '/debt-notices/mass-send-announcements') {
        capturedPostBody = (options.data as Map).cast<String, dynamic>();
        return _json({
          'status': 'ok',
          'sent_count': 1,
          'marked_sent_count': 0,
          'residents_notified': 1,
          'skipped_already_sent': 0,
          'skipped_duplicate': 0,
          'announcement_ids': [99],
        });
      }
      return _json([]);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          realtimeEventBusProvider.overrideWithValue(bus),
          permissionStateProvider.overrideWith(
            () => _StaticPermissionNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.accountRead: true,
                PermissionKey.accountCreate: true,
                PermissionKey.announcementRead: true,
                PermissionKey.announcementCreate: true,
              },
            )),
          ),
        ],
        child: const MaterialApp(home: DebtNoticesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Входим в режим множественного выбора через кнопку в AppBar
    await tester.tap(find.byKey(const Key('debt_notices_select_mode_btn')));
    await tester.pumpAndSettle();

    // Выбираем конкретно уже отправленную карточку #102 (Петрова)
    await tester.tap(find.text('Петрова Анна Сергеевна'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('debt_notices_selected_send_ann_btn')));
    await tester.pumpAndSettle();

    // Так как выбрано только уже отправленное уведомление, skip_already_sent выключен по умолчанию
    await tester.tap(find.byKey(const Key('mass_ann_submit_btn')));
    await tester.pumpAndSettle();

    expect(capturedPostBody, isNotNull);
    expect(capturedPostBody!['notice_ids'], [102]);
    expect(capturedPostBody!['skip_already_sent'], isFalse);
  });

  testWidgets(
      'DebtNoticesScreen opens beginner debt recovery guide with interactive checklist',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final bus = RealtimeEventBus();
    addTearDown(bus.dispose);

    final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
    dio.httpClientAdapter = _FnAdapter((options) async {
      if (options.method == 'GET' && options.path == '/debt-notices/') {
        return _json(_sampleNotices());
      }
      return _json([]);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          realtimeEventBusProvider.overrideWithValue(bus),
          permissionStateProvider.overrideWith(
            () => _StaticPermissionNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.accountRead: true,
                PermissionKey.announcementRead: true,
                PermissionKey.announcementCreate: true,
                PermissionKey.residentDossierRead: true,
                PermissionKey.reportRead: true,
              },
            )),
          ),
        ],
        child: const MaterialApp(home: DebtNoticesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('debt_notices_guide_btn')), findsOneWidget);
    expect(find.byKey(const Key('debt_notices_guide_banner')), findsOneWidget);

    await tester.tap(find.byKey(const Key('debt_notices_guide_banner')));
    await tester.pumpAndSettle();

    expect(find.text('Как взыскать долг: инструкция'), findsOneWidget);
    expect(find.text('Шаг 1. Подготовка данных в приложении'), findsOneWidget);

    final listView = find.byType(Scrollable).last;
    final step5 = find.text('Шаг 5. Оплата государственной пошлины');
    await tester.scrollUntilVisible(step5, 250, scrollable: listView);
    expect(step5, findsOneWidget);

    // Прокручиваем и открываем интерактивный чек-лист документов
    final checklistHeader = find.text('Чек-лист документов в суд (0/9)');
    await tester.scrollUntilVisible(checklistHeader, 250, scrollable: listView);
    await tester.ensureVisible(checklistHeader);
    await tester.pumpAndSettle();
    await tester.tap(checklistHeader);
    await tester.pumpAndSettle();

    final firstItem = find.text(
      'Заявление о вынесении судебного приказа с подписью взыскателя или представителя',
    );
    await tester.scrollUntilVisible(firstItem, 200, scrollable: listView);
    await tester.ensureVisible(firstItem);
    await tester.pumpAndSettle();
    await tester.tap(firstItem);
    await tester.pumpAndSettle();

    expect(find.text('Чек-лист документов в суд (1/9)'), findsOneWidget);
  });
}
