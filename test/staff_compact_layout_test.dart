import 'dart:ui' show Tristate;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/activity_monitor_screen.dart';
import 'package:teploservice_flutter/screens/backups_screen.dart';
import 'package:teploservice_flutter/screens/organizations_screen.dart';
import 'package:teploservice_flutter/screens/reports/payments_register_screen.dart';
import 'package:teploservice_flutter/screens/whatsapp_broadcast_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/full_dump_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/legal_case_sheet.dart';
import 'package:teploservice_flutter/widgets/websocket_diagnostics_sheet.dart';

import 'offline/fake_adapter.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.announcementRead: true,
      PermissionKey.announcementCreate: true,
      PermissionKey.accountUpdate: true,
      PermissionKey.legalCaseRead: true,
    },
  );
}

class _Socket extends Fake implements RealtimeService {
  @override
  bool isConnected = false;
  @override
  Stream<bool> get connectionState => const Stream.empty();
  @override
  Stream<void> get onDiagnosticsChanged => const Stream.empty();
  @override
  int get incomingEventsCount => 0;
  @override
  int get ackedMessagesCount => 0;
  @override
  Future<void> reconnectNow() async {
    isConnected = true;
  }
}

const _wa = '/api/v1/whatsapp';
const _portrait = Size(320, 568);
Finder _key(String name) => find.byKey(Key(name));
String _phone(int id, {bool extra = false}) =>
    '+7000${extra ? 1 : 0}000${id.toString().padLeft(3, '0')}';

Future<void> _settle(WidgetTester t) async {
  if (kIsWeb) {
    // Браузер обрабатывает часть цепочки Dio за пределами fakeAsync.
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  }
  await t.pumpAndSettle();
}

Future<void> _press(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  expect(f.hitTestable(), findsOneWidget);
  await t.tap(f);
  await _settle(t);
}

void _readable(WidgetTester t, Finder f) {
  final p = t.renderObject<RenderParagraph>(f);
  expect(p.didExceedMaxLines, isFalse, reason: p.text.toPlainText());
  expect(p.size.width, greaterThan(0));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb) {
    setUpAll(() async {
      final loader = FontLoader('Roboto')
        ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
    });
  }
  late FakeAdapter api;
  late _Socket socket;
  setUp(() {
    api = FakeAdapter();
    socket = _Socket();
  });
  Future<void> open(WidgetTester t, Size size, Widget screen) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    final dio = fakeDio(api)..transformer = SyncTransformer();
    addTearDown(dio.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          realtimeServiceProvider.overrideWithValue(socket),
          permissionStateProvider.overrideWith(_Permissions.new),
          fullDumpManifestPreviewProvider.overrideWith(
            (ref) async => FullDumpManifestPreview.fromJson({}),
          ),
        ],
        child: MaterialApp(theme: AppTheme.lightTheme, home: screen),
      ),
    );
    await _settle(t);
    expect(t.takeException(), isNull);
  }

  testWidgets('Монитор — свайп, поиск, экспорт и открытие взыскания без дела', (
    t,
  ) async {
    api.on(
      'GET',
      '/api/v1/activity-monitor/',
      (_) => const FakeReply(200, {
        'summary': {'total_accounts': 1, 'irregular_count': 1},
        'categories': {
          'irregular': [
            {
              'account_id': 7,
              'fio': 'Абонент 7',
              'current_debt': 1200,
              'total_periods': 5,
              'paid_periods': 2,
              'pay_ratio': 40,
            },
          ],
        },
      }),
    );
    api.on(
      'GET',
      '/api/v1/activity-monitor/export/pdf',
      (_) => const FakeReply(204),
    );
    api.on(
      'GET',
      '/api/v1/legal-cases/account/7',
      (_) => const FakeReply(200, {'account_id': 7, 'stage': 'none'}),
    );
    await open(t, const Size(390, 844), const ActivityMonitorScreen());
    await t.drag(find.text('Нет записей'), const Offset(-320, 0));
    await _settle(t);
    expect(
      t.widget<Semantics>(_key('kpi_irregular')).properties.selected,
      isTrue,
    );
    await t.enterText(find.byType(TextField), 'Абонент');
    await t.pump(const Duration(milliseconds: 450));
    await _settle(t);
    expect(find.text('С оплатой 2 из 5 мес.'), findsOneWidget);
    expect(find.text('Есть судебное решение'), findsNothing);
    await _press(t, find.byTooltip('Экспорт PDF'));
    expect(api.requests.last.path, '/activity-monitor/export/pdf');
    expect(api.requests.last.queryParameters, {
      'category': 'irregular',
      'search': 'Абонент',
    });
    await _press(t, _key('legal_case_btn_7'));
    expect(t.widget<LegalCaseSheet>(find.byType(LegalCaseSheet)).accountId, 7);
    expect(find.text('Текущая задолженность'), findsNothing);
    expect(t.takeException(), isNull);
  });

  for (final width in [320.0, 360.0]) {
    testWidgets(
      'Монитор: крупные показатели, аванс, обещание, суд и просрочка при $width',
      (t) async {
        api.on(
          'GET',
          '/api/v1/activity-monitor/',
          (_) => const FakeReply(200, {
            'summary': {
              'total_accounts': 1234567,
              'stable_count': 567890,
              'irregular_count': 432110,
              'chronic_count': 234567,
              'promised_count': 112345,
              'legal_in_work_count': 123456,
              'court_decision_count': 112233,
            },
            'categories': {
              'chronic': [
                {
                  'account_id': 1,
                  'account_number': '1001',
                  'fio': 'Абонент 1',
                  'current_debt': -123456789.91,
                  'total_periods': 240,
                  'paid_periods': 104,
                  'pay_ratio': 43.3,
                  'unpaid_streak': 136,
                  'has_court_decision': true,
                  'has_active_promise': true,
                  'promises': [
                    {
                      'id': 1,
                      'promised_date': '2027-01-15',
                      'note': 'Тестовое обещание',
                    },
                  ],
                },
              ],
            },
          }),
        );
        await open(t, Size(width, 568), const ActivityMonitorScreen());
        for (final s in [
          'Всего ЛС',
          'Стабильные',
          'Нерегулярные',
          'Злостные',
          'Обещали',
          'Досудебка / Суд',
          'Суд. решения',
          '1234567',
          '567890',
          '432110',
          '234567',
          '112345',
          '123456',
          '112233',
        ]) {
          final label = find.text(s);
          expect(label, findsOneWidget);
          _readable(t, label);
          final p = t.renderObject<RenderParagraph>(label);
          expect(p.size.height, lessThan(30), reason: s);
        }
        await t.ensureVisible(find.text('без опл. 136 мес.'));
        await t.pumpAndSettle();
        for (final s in [
          'Аванс 123 456 789,91 ₽',
          'С оплатой 104 из 240 мес.',
          'без опл. 136 мес.',
        ]) {
          _readable(t, find.text(s));
        }
        expect(find.byIcon(Icons.handshake_rounded), findsWidgets);
        final action = _key('legal_case_btn_1');
        final chevron = find.byIcon(Icons.chevron_right_rounded);
        expect(action.hitTestable(), findsOneWidget);
        expect(t.getSize(action).shortestSide, greaterThanOrEqualTo(44));
        expect(
          t.getRect(chevron).left - t.getRect(action).right,
          greaterThanOrEqualTo(12),
        );
        await _press(t, chevron);
        expect(find.text('−123 456 789,91 ₽'), findsOneWidget);
        for (final s in ['Тестовое обещание', 'Обещание', 'Документы']) {
          await t.ensureVisible(find.text(s).last);
          await t.pumpAndSettle();
          expect(find.text(s).last.hitTestable(), findsOneWidget);
        }
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'WebSocket: без сети, повтор, длинные ФИО, роль и устройство при $width',
      (t) async {
        const name =
            'Александрова-Константинопольская Александра Владиславовна';
        const role =
            'Заместитель руководителя службы технического сопровождения и автоматизации';
        const model = 'Учебная рабочая станция диспетчерской службы № 15';
        const id = '77777777-8888-4999-aaaa-bbbbbbbbbbbb';
        const worker =
            'worker-server-west-15-12345678-9abc-4def-8123-456789abcdef';
        var loads = 0;
        await open(
          t,
          Size(width, 568),
          Scaffold(
            body: WebSocketDiagnosticsSheet(
              cursorLoader: () async => null,
              statsLoader: () async {
                loads++;
                if (!socket.isConnected) return {'local_only': true};
                return {
                  'summary': {'redis_connected': false, 'worker_id': worker},
                  'connections': [
                    {
                      'user_id': 1,
                      'full_name': 'Первый сотрудник',
                      'devices': [
                        {'device_id': 'd1'},
                      ],
                    },
                    {
                      'user_id': 2,
                      'full_name': name,
                      'role_label': role,
                      'devices': [
                        {
                          'device_id': id,
                          'device_model': model,
                          'device_os': 'Windows 11 Pro',
                        },
                      ],
                    },
                  ],
                };
              },
            ),
          ),
        );
        _readable(t, find.text('Связь с сервером'));
        await _press(t, _key('ws_offline_retry_btn'));
        expect(loads, 2);
        await _press(t, _key('ws_reconnect_now_btn'));
        expect(loads, 3);
        _readable(t, find.textContaining(worker));
        for (final s in [name, role, '$model · Windows 11 Pro', 'ID $id']) {
          await t.scrollUntilVisible(
            find.text(s),
            120,
            scrollable: find.byType(Scrollable).first,
          );
          await t.pumpAndSettle();
          _readable(t, find.text(s));
        }
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final size in [_portrait, const Size(568, 320)]) {
    testWidgets(
      'Откат: 300 символов, предупреждение и доступная отмена при $size',
      (t) async {
        final note = 'Учебная копия. ' * 20;
        expect(note.length, 300);
        api.on(
          'GET',
          '/api/v1/backups/1',
          (_) => FakeReply(200, {
            'backups': [
              {
                'backup_id': 'test',
                'created_at': '2026-12-01T10:00:00Z',
                'note': note,
                'total_rows': 56789,
              },
            ],
          }),
        );
        await open(
          t,
          size,
          const BackupsScreen(
            organization: OrganizationResponse(
              id: 1,
              name: 'Учебная',
              isActive: true,
              usersCount: 2,
            ),
          ),
        );
        final restore = find.byIcon(Icons.restore_rounded);
        await t.scrollUntilVisible(
          restore,
          140,
          scrollable: find.byType(Scrollable).first,
        );
        await _press(t, restore);
        final dialog = find.byType(AlertDialog);
        _readable(t, find.descendant(of: dialog, matching: find.text(note)));
        final end = find.text('Другие организации не затрагиваются.');
        await t.ensureVisible(end);
        await t.pumpAndSettle();
        for (final f in [end, find.text('Отмена'), find.text('Откатить')]) {
          expect(f.hitTestable(), findsOneWidget);
        }
        expect(
          find.textContaining('Перед откатом автоматически'),
          findsOneWidget,
        );
        await _press(t, find.text('Отмена'));
        expect(dialog, findsNothing);
        expect(api.calls, everyElement(startsWith('GET ')));
        expect(t.takeException(), isNull);
      },
    );
  }

  Future<void> recipients(WidgetTester t, Size size, int count) async {
    void get(String path, Object body) =>
        api.on('GET', path, (_) => FakeReply(200, body));
    get('/api/v1/locations/', []);
    get('/api/v1/boiler-houses/', []);
    get('$_wa/session/status', {
      'status': 'ready',
      'org_id': '1',
      'phone_number': '+70000000000',
      'pushname': 'Учебная организация',
    });
    get('$_wa/bot/settings', {});
    get('$_wa/campaigns', {'items': [], 'total': 0});
    api.on(
      'GET',
      '$_wa/recipients',
      (o) => FakeReply(200, {
        'total': count,
        'with_phone_count': count,
        'items': [
          for (
            var i = 1;
            i <= count && i <= (o.queryParameters['limit'] as int);
            i++
          )
            {
              'account_id': i,
              'account_number': 'ЛС$i',
              'fio': 'Абонент $i',
              'phone': _phone(i),
              'has_phone': true,
              'phone_source': i % 5 == 0 ? 'resident' : 'account',
              'extra_phones': [
                if (count != 3 || i < 3)
                  {
                    'id': i,
                    'phone': _phone(i, extra: true),
                    'wa_opted_in': true,
                  },
              ],
            },
        ],
      }),
    );
    await open(t, size, const WhatsappBroadcastScreen());
  }

  for (final size in [_portrait, const Size(568, 300)]) {
    testWidgets(
      'WhatsApp: статус, открытие фильтров и обе границы долга при $size',
      (t) async {
        await recipients(t, size, 500);
        _readable(t, find.text('WhatsApp подключён'));
        _readable(t, find.textContaining('Учебная организация'));
        await _press(t, find.text('Поиск и фильтры'));
        for (final s in ['Долг от, ₽', 'Долг до, ₽']) {
          _readable(t, find.text(s));
        }
        for (final field in {
          'wa_debt_min_input': '100',
          'wa_debt_max_input': '900',
        }.entries) {
          final f = _key(field.key);
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          expect(f.hitTestable(), findsOneWidget);
          await t.showKeyboard(f);
          final input = find.descendant(
            of: f,
            matching: find.byType(EditableText),
          );
          final focus = t.widget<EditableText>(input).focusNode;
          for (var length = 1; length <= field.value.length; length++) {
            final text = field.value.substring(0, length);
            t.testTextInput.enterText(text);
            await t.pump(const Duration(milliseconds: 35));
            if (size.width == 568 && text == '9') {
              await t.pump(const Duration(milliseconds: 400));
              expect(
                find.text('Проверьте фильтры и обновите список'),
                findsOneWidget,
              );
            }
            expect(
              focus.hasFocus,
              isTrue,
              reason: 'Ввод ${field.key} до $text',
            );
            expect(t.widget<TextField>(f).controller!.text, text);
          }
          await t.pump(const Duration(seconds: 1));
          await _settle(t);
        }
        final params = api.requests
            .lastWhere((o) => o.path.endsWith('/recipients'))
            .queryParameters;
        expect(params['debt_min'], 100);
        expect(params['debt_max'], 900);
        await _press(t, find.text('Фильтры применены'));
        expect(_key('wa_debt_min_input'), findsNothing);
        await _press(t, find.text('Фильтры применены'));
        expect(
          t.widget<TextField>(_key('wa_debt_max_input')).controller!.text,
          '900',
        );
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets('WhatsApp: привязка оценивает 500 из 640 ЛС, отмена не пишет', (
    t,
  ) async {
    await recipients(t, _portrait, 640);
    await _press(t, _key('wa_sync_residents_btn'));
    expect(find.textContaining('Проверено 500 из 640 ЛС'), findsOneWidget);
    expect(find.textContaining('Возможных привязок: 100'), findsOneWidget);
    await _press(t, find.text('Отмена'));
    expect(api.calls, everyElement(startsWith('GET ')));
  });
  for (final count in [3, 500]) {
    testWidgets('WhatsApp: предпросмотр с дополнительными номерами, $count ЛС', (
      t,
    ) async {
      await recipients(t, _portrait, count);
      if (count == 500) {
        final first = _key('wa_check_1');
        await t.scrollUntilVisible(
          first,
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await _press(t, first);
        expect(find.textContaining('Останется 249 из 500 ЛС'), findsOneWidget);
        await _press(t, find.text('Отмена'));
        expect(t.widget<Checkbox>(first).value, isTrue);
        await _press(t, first);
        await _press(t, find.text('Оставить 249'));
        expect(
          find.text('249 ЛС · получатели в предпросмотре'),
          findsOneWidget,
        );
      }
      final targets = count == 500 ? 498 : 5;
      final firstId = count == 500 ? 2 : 1;
      api.on(
        'POST',
        '$_wa/campaigns/preview',
        (o) => FakeReply(200, {
          'active_recipients': targets,
          'total_recipients': targets,
          'samples': [
            for (var i = 0; i < 5; i++)
              {
                'account_id': firstId + i ~/ 2,
                'fio': 'Абонент ${firstId + i ~/ 2}',
                'phone': _phone(firstId + i ~/ 2, extra: i.isOdd),
                'wa_opted_in': true,
                'rendered_message': 'Пример $i',
              },
          ],
        }),
      );
      await _press(t, _key('wa_send_safe_btn'));
      await t.pump(const Duration(seconds: 1));
      await _settle(t);
      final payload = api.requests.singleWhere((o) => o.method == 'POST').data;
      expect(payload['sample_limit'], greaterThanOrEqualTo(5));
      expect(payload['include_extra_phones'], true);
      if (count == 500) {
        expect(payload['account_ids'], [for (var i = 2; i <= 250; i++) i]);
      }
      expect(find.textContaining('Получателей: $targets'), findsOneWidget);
      expect(
        find.text('Запустить безопасную рассылку ($targets адр.)'),
        findsOneWidget,
      );
      final list = find
          .descendant(
            of: find.byType(DraggableScrollableSheet),
            matching: find.byType(Scrollable),
          )
          .first;
      final expected = [
        'Основное сообщение',
        '*жирный*, {Вариант 1|Вариант 2}',
        'Шаг 1. Приветствие',
        'Для новых контактов. Не добавляйте ссылки.',
        if (count == 500) 'Показано 5 из 498 получателей',
        for (var i = 0; i < 5; i++)
          'Абонент ${firstId + i ~/ 2} · ${_phone(firstId + i ~/ 2, extra: i.isOdd)}',
      ];
      for (final label in expected) {
        final f = find.text(label);
        // В центре формы находятся многострочные поля со своей прокруткой.
        // Двигаем список в его боковом отступе.
        for (var i = 0; i < 50 && f.evaluate().isEmpty; i++) {
          final rect = t.getRect(list);
          await t.dragFrom(
            rect.centerLeft + const Offset(6, 0),
            const Offset(0, -180),
          );
          await t.pump();
        }
        expect(f, findsOneWidget);
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        _readable(t, f);
        expect(t.getRect(f).overlaps(t.getRect(list)), isTrue, reason: label);
      }
      await _press(t, find.byIcon(Icons.close_rounded).last);
      expect(api.requests.where((o) => o.method != 'GET').map((o) => o.path), [
        '/whatsapp/campaigns/preview',
      ]);
      expect(t.takeException(), isNull);
    });
  }

  Future<void> checkGroup(
    WidgetTester t,
    List<String> labels, {
    bool grid = false,
  }) async {
    Finder tab(int i) => find.text(labels[i]).first;
    bool focused(int i) =>
        t.getSemantics(tab(i)).flagsCollection.isFocused == Tristate.isTrue;
    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await _settle(t);
    }

    void check(int target) {
      final current = t.getSemantics(tab(target));
      expect(
        current.flagsCollection.isSelected,
        Tristate.isTrue,
        reason: labels[target],
      );
      expect(focused(target), isTrue, reason: 'Фокус на ${labels[target]}');
      expect(current.label, labels[target]);
      for (var i = 0; i < labels.length; i++) {
        if (i != target) {
          expect(
            t.getSemantics(tab(i)).flagsCollection.isSelected,
            Tristate.isFalse,
            reason: labels[i],
          );
        }
      }
    }

    await t.ensureVisible(tab(0));
    await t.pumpAndSettle();
    for (var i = 0; i < 15 && !focused(0); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
    }
    expect(focused(0), isTrue, reason: 'Tab на ${labels.first}');
    await key(LogicalKeyboardKey.arrowRight);
    check(1);
    if (grid) {
      await key(LogicalKeyboardKey.arrowDown);
      check(3);
      await key(LogicalKeyboardKey.arrowLeft);
      check(2);
      await key(LogicalKeyboardKey.arrowUp);
    } else {
      for (var i = 2; i < labels.length; i++) {
        await key(LogicalKeyboardKey.arrowRight);
        check(i);
      }
      for (var i = labels.length - 2; i >= 0; i--) {
        await key(LogicalKeyboardKey.arrowLeft);
        check(i);
      }
    }
    check(0);
  }

  for (final size in [_portrait, const Size(1050, 900)]) {
    testWidgets(
      'S22 WhatsApp: Tab, стрелки, фокус и выбранная вкладка при $size',
      (t) async {
        await recipients(t, size, 3);
        api.on(
          'GET',
          '$_wa/dialogs',
          (_) => const FakeReply(200, {'items': [], 'total': 0}),
        );
        api.on(
          'GET',
          '$_wa/monthly-report',
          (_) => const FakeReply(200, {'items': [], 'total': 0}),
        );
        api.on(
          'GET',
          '$_wa/groups',
          (_) => const FakeReply(200, {'items': [], 'total': 0}),
        );
        await checkGroup(t, [
          'Получатели (3)',
          'Рассылки (0)',
          'Диалоги',
          'По месяцам',
        ], grid: size.width < 520);
        expect(find.byKey(const Key('wa_send_safe_btn')), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
    testWidgets('S22 Организации: фокус и выбор фильтра при $size', (t) async {
      api.on(
        'GET',
        '/api/v1/organizations/',
        (_) => const FakeReply(200, [
          {'id': 1, 'name': 'Первая УК', 'is_active': true},
          {'id': 2, 'name': 'Вторая УК', 'is_active': false},
        ]),
      );
      await open(t, size, const OrganizationsScreen());
      await checkGroup(t, ['Все', 'Активные', 'Отключённые']);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('S22 Реестр оплат: перемещение внутри каждой из трёх групп', (
    t,
  ) async {
    const path = '/api/v1/payment-documents/reports';
    api.on(
      'GET',
      '$path/filters',
      (_) => const FakeReply(200, {'boiler_houses': [], 'locations': []}),
    );
    api.on(
      'GET',
      '$path/payments-register',
      (_) => const FakeReply(200, {'rows': [], 'total': 0, 'count': 0}),
    );
    await open(
      t,
      const Size(1050, 1000),
      const PaymentsRegisterScreen(initialPeriod: '2026-12-01'),
    );
    await checkGroup(t, ['Месяц', 'Период (от — до)']);
    await checkGroup(t, ['Дата оплаты', 'Расч. месяц']);
    await checkGroup(t, ['Все способы', 'Касса', 'Банк']);
    expect(t.takeException(), isNull);
  });
}
