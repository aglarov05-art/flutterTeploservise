import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/whatsapp_broadcast_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

import 'offline/fake_adapter.dart';

class _Permissions extends PermissionStateNotifier {
  final bool read;
  _Permissions(this.read);

  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.announcementRead: read,
      PermissionKey.announcementCreate: true,
    },
  );

  void revokeCreate() => state = state.copyWith(
    permissions: {PermissionKey.announcementRead: read},
  );
}

const _wa = '/api/v1/whatsapp';
const _sync = '$_wa/sync-resident-phones';
const _list = '$_wa/recipients';
void main() {
  late FakeAdapter api;
  late _Permissions rights;
  Future<void> open(
    WidgetTester tester, {
    bool read = true,
    bool denied = false,
    bool unsubscribed = false,
    bool extra = false,
    bool unsubscribedExtra = false,
    int total = 1,
    double width = 1280,
  }) async {
    tester.view.physicalSize = Size(width, 1050);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    api = FakeAdapter();
    rights = _Permissions(read);
    void get(String path, Object body) =>
        api.on('GET', path, (_) => FakeReply(200, body));
    get('/api/v1/locations/', []);
    get('/api/v1/boiler-houses/', []);
    get('$_wa/session/status', {'status': 'ready', 'org_id': '1'});
    get('$_wa/bot/settings', {});
    get('$_wa/campaigns', {'items': [], 'total': 0});
    api.on(
      'GET',
      _list,
      (_) => denied
          ? const FakeReply(403, {'detail': 'Техническое описание'})
          : FakeReply(200, {
              'total': total,
              'with_phone_count': total,
              'unsubscribed_count': unsubscribed ? total : 0,
              'items': [
                {
                  'account_id': 1,
                  'account_number': '1001',
                  'fio': 'Тестовый абонент',
                  'phone': '+79000000011',
                  'has_phone': true,
                  'wa_unsubscribed': unsubscribed,
                  'extra_phones': [
                    if (extra)
                      {
                        'id': 2,
                        'phone': '+79000000022',
                        'wa_opted_in': !unsubscribedExtra,
                        'wa_unsubscribed': unsubscribedExtra,
                      },
                  ],
                },
              ],
            }),
    );
    api.on(
      'POST',
      '$_wa/campaigns/preview',
      (_) => const FakeReply(200, {
        'active_recipients': 1,
        'total_recipients': 1,
        'samples': [],
      }),
    );
    api.on(
      'POST',
      _sync,
      (_) => const FakeReply(200, {'updated_accounts': 42}),
    );
    final dio = fakeDio(api);
    addTearDown(dio.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          permissionStateProvider.overrideWith(() => rights),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const WhatsappBroadcastScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder key(String key) => find.byKey(Key(key));
  Future<void> press(WidgetTester tester, String id) async {
    await tester.tap(key(id));
    await tester.pumpAndSettle();
  }

  for (final extraOnly in [false, true]) {
    testWidgets(
      'Проверка получателей на 360 px. Доступен ${extraOnly ? "дополнительный" : "основной"} номер',
      (tester) async {
        await open(
          tester,
          unsubscribed: extraOnly,
          extra: extraOnly,
          width: 360,
        );
        expect(
          find.text(
            extraOnly ? '1 ЛС · получатели в предпросмотре' : 'Получателей: 1',
          ),
          findsOneWidget,
        );
        expect(tester.widget<Checkbox>(key('wa_check_1')).value, isTrue);
        if (extraOnly) {
          expect(
            find.textContaining('Доступен дополнительный номер'),
            findsOneWidget,
          );
          await press(tester, 'wa_select_all_switch');
          await press(tester, 'wa_check_1');
          expect(find.text('Проверить выбранных (1)'), findsOneWidget);
        }
        expect(key('wa_send_instant_btn'), findsOneWidget);
        await press(tester, 'wa_send_safe_btn');
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        final preview = api.requests.singleWhere(
          (r) => r.path.endsWith('/campaigns/preview'),
        );
        expect(preview.data['include_extra_phones'], true);
        if (extraOnly) expect(preview.data['account_ids'], [1]);
        expect(api.calls, isNot(contains('POST $_wa/campaigns')));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('При отписке обоих номеров отправка недоступна', (tester) async {
    await open(
      tester,
      unsubscribed: true,
      extra: true,
      unsubscribedExtra: true,
    );
    expect(tester.widget<Checkbox>(key('wa_check_1')).onChanged, isNull);
    expect(key('wa_send_disabled_btn'), findsOneWidget);
  });

  testWidgets('Дополнительные номера за страницей уточняются в предпросмотре', (
    tester,
  ) async {
    await open(tester, unsubscribed: true, total: 2);
    expect(find.text('Безопасная рассылка (до 1 ЛС)'), findsOneWidget);
    expect(find.textContaining('Точное число получателей'), findsOneWidget);
  });

  for (final read in [false, true]) {
    testWidgets(
      'Привязка с правом create и ${read ? "ответом 403" : "без read"} требует подтверждения',
      (tester) async {
        await open(tester, read: read, denied: read, width: 360);
        expect(find.text('Тестовый абонент'), findsNothing);
        await press(tester, 'wa_sync_residents_btn');
        expect(
          find.textContaining('Предварительная оценка недоступна'),
          findsOneWidget,
        );
        expect(find.textContaining('Для всей организации'), findsOneWidget);
        await tester.tap(find.text('Отмена'));
        await tester.pumpAndSettle();
        expect(api.calls, isNot(contains('POST $_sync')));
        await press(tester, 'wa_sync_residents_btn');
        await press(tester, 'wa_confirm_sync_residents_btn');
        expect(api.calls.where((c) => c == 'POST $_sync'), hasLength(1));
        if (!read) {
          expect(api.calls, isNot(contains('GET $_list')));
          expect(find.textContaining('42'), findsNothing);
        }
      },
    );
  }

  testWidgets('Отзыв права при открытом диалоге останавливает привязку', (
    tester,
  ) async {
    await open(tester, read: false);
    await press(tester, 'wa_sync_residents_btn');
    rights.revokeCreate();
    await tester.pumpAndSettle();
    await press(tester, 'wa_confirm_sync_residents_btn');
    expect(api.calls, isNot(contains('POST $_sync')));
    expect(key('wa_sync_residents_btn'), findsNothing);
  });
}
