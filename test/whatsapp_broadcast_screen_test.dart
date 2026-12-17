import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/whatsapp_broadcast_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/whatsapp_broadcast_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/whatsapp_groups_widgets.dart';

class _StubAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  final dynamic Function(RequestOptions options) handler;

  _StubAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final payload = handler(options);
    if (payload is ResponseBody) return payload;
    return ResponseBody.fromString(
      jsonEncode(payload),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _AllowAllPermissionNotifier extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() {
    return const PermissionSnapshot(
      permissions: {
        PermissionKey.announcementRead: true,
        PermissionKey.announcementCreate: true,
        PermissionKey.accountUpdate: true,
      },
      isLoaded: true,
      isAdmin: true,
    );
  }
}

// In Chrome, Dio requests to the in-memory adapter can span browser event
// turns. Let callbacks run before checking for another scheduled frame.
// Keep the original Flutter clock, pumpAndSettle timeout and assertions.
class _WebApiTestBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  Future<void> pump([
    Duration? duration,
    EnginePhase phase = EnginePhase.sendSemanticsUpdate,
  ]) async {
    await super.pump(duration, phase);
    if (duration == null) return;
    for (var turn = 0; turn < 3; turn++) {
      await runAsync(() => Future<void>.delayed(Duration.zero));
      await super.pump(Duration.zero, phase);
    }
  }
}

void main() {
  if (kIsWeb) _WebApiTestBinding();
  testWidgets(
    'WhatsappBroadcastScreen: фильтры долга (5000..10000, от 10000), выборочная/массовая отправка, правка телефона и QR',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      String acc1Phone = '+79281112233';
      String sessionStatus = 'disconnected';
      Map<String, dynamic>? lastCreatedCampaignPayload;
      bool syncResidentPhonesCalled = false;
      var otherPages = 0;
      String? savedProxyStr;

      final allAccounts = [
        {
          'account_id': 1,
          'account_number': 'WA001',
          'fio': 'Иванов Иван',
          'address': 'ул. Ирчи Казака, д. 21, кв. 12',
          'apartment': '12',
          'location_id': 101,
          'location_name': 'ул. Ирчи Казака, д. 21',
          'boiler_house_id': 10,
          'boiler_house_name': 'Уч. 1 · Котельная Северная',
          'phone': '+79281112233',
          'phone_display': '+7 (928) 111-22-33',
          'raw_account_phone': '+79281112233',
          'phone_source': 'account',
          'has_phone': true,
          'period_label': 'Декабрь 2026',
          'debt_amount': 7500.0,
        },
        {
          'account_id': 2,
          'account_number': 'WA002',
          'fio': 'Магомедов Али',
          'address': 'ул. Ирчи Казака, д. 21, кв. 45',
          'apartment': '45',
          'location_id': 101,
          'location_name': 'ул. Ирчи Казака, д. 21',
          'boiler_house_id': 10,
          'boiler_house_name': 'Уч. 1 · Котельная Северная',
          'phone': '+79002223344',
          'phone_display': '+7 (900) 222-33-44',
          'raw_account_phone': '+79002223344',
          'phone_source': 'account',
          'has_phone': true,
          'period_label': 'Декабрь 2026',
          'debt_amount': 15000.0,
        },
      ];

      final adapter = _StubAdapter((opts) {
        if (opts.path.contains('/whatsapp/session/status')) {
          return {
            'org_id': '1',
            'status': sessionStatus,
            'qr': sessionStatus == 'qr' ? 'MOCK-QR-DATA-12345' : null,
            'phone_number': sessionStatus == 'ready' ? '+79000501111' : null,
            'pushname': sessionStatus == 'ready' ? 'УК Прогресс' : null,
            'has_saved_session': false,
          };
        }
        if (opts.path.contains('/whatsapp/session/connect')) {
          sessionStatus = 'qr';
          return {
            'org_id': '1',
            'status': 'qr',
            'qr': 'MOCK-QR-DATA-12345',
            'has_saved_session': false,
          };
        }
        if (opts.path.contains('/boiler-houses/')) {
          return [
            {'id': 10, 'address': 'Котельная Северная', 'site_number': '1'},
          ];
        }
        if (opts.path.contains('/locations/')) {
          return [
            {'id': 101, 'name': 'ул. Ирчи Казака, д. 21', 'boiler_house_id': 10},
          ];
        }
        if (opts.path.endsWith('/whatsapp/proxy') && opts.method == 'GET') {
          return {
            'configured': savedProxyStr != null,
            'scheme': 'http',
            'summary': savedProxyStr != null ? '170.246.55.161:9084' : null,
            'masked_url': savedProxyStr != null
                ? 'http://qk3K3Q:***@170.246.55.161:9084'
                : null,
            'source': savedProxyStr != null ? 'org' : 'none',
          };
        }
        if (opts.path.endsWith('/whatsapp/proxy/test') &&
            opts.method == 'POST') {
          return {'ok': true, 'scheme': 'http', 'latency_ms': 240};
        }
        if (opts.path.endsWith('/whatsapp/proxy') && opts.method == 'PUT') {
          savedProxyStr = (opts.data as Map)['proxy']?.toString();
          return {
            'ok': true,
            'proxy': {
              'configured': true,
              'scheme': 'http',
              'summary': '170.246.55.161:9084',
              'masked_url': 'http://qk3K3Q:***@170.246.55.161:9084',
              'source': 'org',
            },
          };
        }
        if (opts.path.contains('/whatsapp/sync-resident-phones') &&
            opts.method == 'POST') {
          syncResidentPhonesCalled = true;
          return {'checked_residents': 3, 'updated_accounts': 2};
        }
        if (opts.path.contains('/accounts/1/phone') && opts.method == 'PATCH') {
          acc1Phone = '+79990001122';
          return {
            'id': 1,
            'account_number': 'WA001',
            'phone': acc1Phone,
            'phone_display': '+7 (999) 000-11-22',
          };
        }
        if (opts.path.contains('/whatsapp/recipients')) {
          final dMin = (opts.queryParameters['debt_min'] as num?)?.toDouble();
          final dMax = (opts.queryParameters['debt_max'] as num?)?.toDouble();
          final filtered = allAccounts.where((a) {
            final d = (a['debt_amount'] as num).toDouble();
            if (dMin != null && d < dMin) return false;
            if (dMax != null && d > dMax) return false;
            return true;
          }).map((a) {
            if (a['account_id'] == 1) {
              return {
                ...a,
                'phone': acc1Phone,
                'phone_display': acc1Phone == '+79990001122'
                    ? '+7 (999) 000-11-22'
                    : '+7 (928) 111-22-33',
              };
            }
            return a;
          }).toList();

          return {
            'items': filtered,
            'total': filtered.length + otherPages,
            'with_phone_count': filtered.length + otherPages,
            'debtors_count': filtered.length,
            'total_debt': filtered.fold<double>(
              0.0,
              (acc, e) => acc + (e['debt_amount'] as num).toDouble(),
            ),
          };
        }
        if (opts.path.contains('/whatsapp/campaigns/preview')) {
          return {
            'total_recipients': 1,
            'debtors_count': 1,
            'total_debt': 15000.0,
            'samples': [
              {
                'account_id': 2,
                'account_number': 'WA002',
                'fio': 'Магомедов Али',
                'address': 'ул. Ирчи Казака, д. 21, кв. 45',
                'phone': '+79002223344',
                'phone_display': '+7 (900) 222-33-44',
                'debt_amount': 15000.0,
                'rendered_message': 'Здравствуйте, Магомедов Али! Долг 15 000,00 руб.',
              },
            ],
          };
        }
        if (opts.path.endsWith('/whatsapp/campaigns') && opts.method == 'POST') {
          lastCreatedCampaignPayload =
              Map<String, dynamic>.from(opts.data as Map);
          return {
            'id': 77,
            'title': lastCreatedCampaignPayload!['title'],
            'message_template': lastCreatedCampaignPayload!['message_template'],
            'status': 'completed',
            'filter_snapshot': {},
            'delay_min_sec': 5,
            'delay_max_sec': 12,
            'total_count': 1,
            'sent_count': 1,
            'failed_count': 0,
            'skipped_count': 0,
            'pending_count': 0,
          };
        }
        if (opts.path.endsWith('/whatsapp/campaigns') && opts.method == 'GET') {
          return {'items': [], 'total': 0};
        }
        return {};
      });

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(
              _AllowAllPermissionNotifier.new,
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Видим обоих абонентов с телефоном; по умолчанию тумблер «Выбрать всех» ВКЛ -> галочки у обоих
      expect(find.text('Иванов Иван'), findsOneWidget);
      expect(find.text('Магомедов Али'), findsOneWidget);
      expect(
        tester.widget<Checkbox>(find.byKey(const Key('wa_check_1'))).value,
        isTrue,
      );
      expect(
        tester.widget<Checkbox>(find.byKey(const Key('wa_check_2'))).value,
        isTrue,
      );
      expect(find.byKey(const Key('wa_send_safe_btn')), findsOneWidget);
      expect(find.byKey(const Key('wa_send_instant_btn')), findsOneWidget);

      otherPages = 250;
      await tester.tap(find.byKey(const Key('wa_refresh_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_check_1')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Останется 1 из 252'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(tester.widget<Checkbox>(find.byKey(const Key('wa_check_1'))).value, isTrue);
      otherPages = 0;
      await tester.tap(find.byKey(const Key('wa_refresh_btn')));
      await tester.pumpAndSettle();

      // 1б. Выключаем тумблер «Выбрать всех» -> галочки сняты со всех, отправка заблокирована
      await tester.tap(find.byKey(const Key('wa_select_all_switch')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Checkbox>(find.byKey(const Key('wa_check_1'))).value,
        isFalse,
      );
      expect(
        tester.widget<Checkbox>(find.byKey(const Key('wa_check_2'))).value,
        isFalse,
      );
      expect(find.byKey(const Key('wa_send_disabled_btn')), findsOneWidget);

      // 1в. Включаем тумблер обратно -> галочки снова у всех
      await tester.tap(find.byKey(const Key('wa_select_all_switch')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Checkbox>(find.byKey(const Key('wa_check_1'))).value,
        isTrue,
      );
      expect(
        tester.widget<Checkbox>(find.byKey(const Key('wa_check_2'))).value,
        isTrue,
      );

      // 2. Пресет «от 10 000 ₽ (∞)» -> остаётся только Магомедов Али (15 000 ₽)
      await tester.tap(find.byKey(const Key('wa_preset_10k_inf')));
      await tester.pumpAndSettle();
      expect(find.text('Иванов Иван'), findsNothing);
      expect(find.text('Магомедов Али'), findsOneWidget);

      // 3. Пресет «5 000 – 10 000 ₽» -> остаётся только Иванов Иван (7 500 ₽)
      await tester.tap(find.byKey(const Key('wa_preset_5k_10k')));
      await tester.pumpAndSettle();
      expect(find.text('Иванов Иван'), findsOneWidget);
      expect(find.text('Магомедов Али'), findsNothing);

      // 4. Инлайн-редактирование телефона прямо из списка получателей
      await tester.tap(find.byKey(const Key('wa_edit_phone_1')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('account_phone_input')),
        '+7 999 000-11-22',
      );
      await tester.tap(find.byKey(const Key('account_phone_save_btn')));
      await tester.pumpAndSettle();
      expect(find.text('+7 (999) 000-11-22'), findsOneWidget);

      // 5. Открываем QR-подключение -> видим QR-контейнер
      await tester.tap(find.byKey(const Key('wa_connect_qr_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('wa_qr_container')), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      // 6. Возвращаемся на «Все», снимаем галочки тумблером и выбираем ТОЛЬКО ОДНОГО (Иванова)
      sessionStatus = 'ready';
      await tester.tap(find.byKey(const Key('wa_preset_all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_select_all_switch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_check_1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_send_safe_btn')), findsOneWidget);
      expect(find.byKey(const Key('wa_send_instant_btn')), findsOneWidget);
      expect(find.text('Безопасная рассылка (1)'), findsOneWidget);
      expect(find.text('Мгновенно (1)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wa_preset_10k_inf')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Вне фильтра: 1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('wa_send_safe_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('ЛС WA001 · Иванов Иван'), findsOneWidget);
      expect(find.text('Снять скрытых'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(lastCreatedCampaignPayload, isNull);
      await tester.tap(find.byKey(const Key('wa_preset_all')));
      await tester.pumpAndSettle();

      // Кнопка «Безопасная рассылка (1)» работает даже для 1 выбранного абонента (send_mode = two_step)
      await tester.tap(find.byKey(const Key('wa_send_safe_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Напоминание о долге'), findsOneWidget);
      expect(find.text('Досудебное (личное)'), findsOneWidget);
      expect(find.text('Судебный приказ'), findsOneWidget);
      expect(find.text('Срочное объявление'), findsOneWidget);
      await tester.tap(find.text('Досудебное (личное)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Судебный приказ'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_launch_campaign_btn')));
      await tester.pumpAndSettle();

      expect(lastCreatedCampaignPayload, isNotNull);
      expect(lastCreatedCampaignPayload!['account_ids'], [1]);
      expect(lastCreatedCampaignPayload!['send_mode'], 'two_step');
      expect(lastCreatedCampaignPayload!['delay_min_sec'], 1500);
      expect(lastCreatedCampaignPayload!['delay_max_sec'], 3900);
      expect(
        lastCreatedCampaignPayload!['message_template'].toString(),
        contains('СУДЕБНОГО ПРИКАЗА'),
      );

      // 7. Кнопка «Подтянуть телефоны жильцов» вызывает sync-resident-phones
      await tester.tap(find.byKey(const Key('wa_sync_residents_btn')));
      await tester.pumpAndSettle();
      expect(syncResidentPhonesCalled, isFalse);
      expect(find.textContaining('Для всей организации'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(syncResidentPhonesCalled, isFalse);
      await tester.tap(find.byKey(const Key('wa_sync_residents_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_confirm_sync_residents_btn')));
      await tester.pumpAndSettle();
      expect(syncResidentPhonesCalled, isTrue);

      // 8. Настройка прокси прямо из приложения (MTproto защита + формат ip:port:login:pass + шпаргалка)
      await tester.tap(find.byKey(const Key('wa_proxy_settings_btn')));
      await tester.pumpAndSettle();

      // Раскрываем подсказку «какой прокси подходит»
      await tester.tap(find.byKey(const Key('wa_proxy_help_toggle')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Поддерживаемые форматы строки'), findsOneWidget);

      // Если вставить Telegram MTproto — сразу предупреждение до отправки на сервер
      await tester.enterText(
        find.byKey(const Key('wa_proxy_input')),
        'tg://proxy?server=192.166.81.160&port=443&secret=7vDWAHM9Ua0h3egv',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Telegram MTproto'), findsWidgets);

      // Вставляем корректный IPv4 прокси — живой разбор показывает сервер и логин
      await tester.enterText(
        find.byKey(const Key('wa_proxy_input')),
        '170.246.55.161:9084:qk3K3Q:p0SwN9',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Распознано:'), findsOneWidget);
      expect(find.textContaining('логин qk3K3Q'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wa_proxy_test_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('240 мс'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wa_proxy_save_btn')));
      await tester.pumpAndSettle();
      expect(savedProxyStr, '170.246.55.161:9084:qk3K3Q:p0SwN9');
      final saved = adapter.requests.singleWhere(
        (r) => r.path == '/whatsapp/proxy' && r.method == 'PUT',
      );
      expect(saved.headers.containsKey('If-Unmodified-Since'), isFalse);
    },
  );

  for (final clear in [false, true]) {
    testWidgets(
      'WhatsApp proxy: ${clear ? 'сброс' : 'сохранение'} при 409 требует проверки актуальной версии',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        const opened = '2026-12-14T09:08:07.123456+03:00';
        const current = '2026-12-14T09:08:08.654321+03:00';
        const input = '192.0.2.10:8080';
        var reads = 0;
        final writes = <RequestOptions>[];
        final adapter = _StubAdapter((opts) {
          if (opts.path == '/whatsapp/session/status') {
            return {
              'org_id': '1',
              'status': 'disconnected',
              'proxy': {'updated_at': '2026-12-14T06:00:00Z'},
            };
          }
          if (opts.path == '/whatsapp/proxy' && opts.method == 'GET') {
            return {
              'configured': true,
              'source': 'org',
              'updated_at': ++reads == 1 ? opened : current,
            };
          }
          if (opts.path == '/whatsapp/proxy' && opts.method == 'PUT') {
            writes.add(opts);
            if (writes.length == 1) {
              return ResponseBody.fromString(
                jsonEncode({'detail': {'message': 'raw server data'}}),
                409,
                headers: {
                  Headers.contentTypeHeader: ['application/json'],
                  'retry-after': ['1'],
                },
              );
            }
            return {'ok': true};
          }
          if (opts.path == '/locations/' || opts.path == '/boiler-houses/') {
            return [];
          }
          return {'items': [], 'total': 0};
        });
        final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
          ..httpClientAdapter = adapter;
        dio.interceptors.add(RetryInterceptor(dio: dio, delayFn: (_) async {}));
        addTearDown(dio.close);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              dioProvider.overrideWithValue(dio),
              permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
            ],
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              home: const WhatsappBroadcastScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('wa_proxy_settings_btn')));
        await tester.pumpAndSettle();
        final field = find.byKey(const Key('wa_proxy_input'));
        if (!clear) {
          await tester.enterText(field, input);
          await tester.pumpAndSettle();
        }
        final action = find.byKey(Key(clear ? 'wa_proxy_clear_btn' : 'wa_proxy_save_btn'));
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(writes.single.headers['If-Unmodified-Since'], opened);
        expect(writes.single.headers['Idempotency-Key'], isNotEmpty);
        expect(writes.single.data['proxy'], clear ? '' : input);
        expect(writes.single.data['test_before_save'], !clear);
        expect(find.textContaining('Ваши изменения не сохранены'), findsOneWidget);
        expect(find.textContaining('raw server data'), findsNothing);
        expect(action, findsNothing);
        expect(reads, 1);
        await tester.tap(find.byKey(const Key('wa_proxy_reload_btn')));
        await tester.pumpAndSettle();
        expect(reads, 2);
        expect(writes, hasLength(1));
        expect(tester.widget<TextField>(field).controller!.text, clear ? '' : input);
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(writes, hasLength(2));
        expect(writes.last.headers['If-Unmodified-Since'], current);
        expect(field, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'WhatsappQrSheet: обратный отсчёт TTL, плашка истечения срока и кнопка «Обновить QR» (force=true)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      int connectForceCount = 0;
      int qrRemaining = 12;
      bool qrExpired = false;
      int qrSeq = 1;
      String qrData = 'MOCK-QR-1';

      final adapter = _StubAdapter((opts) {
        if (opts.path.contains('/whatsapp/session/connect')) {
          final body = opts.data is Map ? opts.data as Map : const {};
          if (body['force'] == true) {
            connectForceCount++;
            qrSeq++;
            qrData = 'MOCK-QR-FRESH-$qrSeq';
            qrRemaining = 58;
            qrExpired = false;
          }
          return {
            'org_id': '1',
            'status': 'qr',
            'qr': qrData,
            'qr_seq': qrSeq,
            'qr_ttl_sec': 58,
            'qr_remaining_sec': qrRemaining,
            'qr_expired': qrExpired,
          };
        }
        if (opts.path.contains('/whatsapp/session/status')) {
          return {
            'org_id': '1',
            'status': 'qr',
            'qr': qrData,
            'qr_seq': qrSeq,
            'qr_ttl_sec': 58,
            'qr_remaining_sec': qrRemaining,
            'qr_expired': qrExpired,
          };
        }
        if (opts.path.contains('/whatsapp/recipients')) {
          return {
            'items': const [],
            'total': 0,
            'with_phone_count': 0,
            'debtors_count': 0,
            'total_debt': 0.0,
          };
        }
        if (opts.path.contains('/whatsapp/campaigns')) {
          return {'items': const []};
        }
        return const [];
      });

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Открываем QR-окно: видим таймер «Действителен ещё 12 сек»
      await tester.tap(find.byKey(const Key('wa_connect_qr_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('wa_qr_countdown_text')), findsOneWidget);
      expect(find.textContaining('12 сек'), findsOneWidget);

      // Имитируем истечение срока QR на сервере -> появляется оверлей и кнопка «Обновить QR»
      qrRemaining = 0;
      qrExpired = true;
      await tester.pump(const Duration(milliseconds: 1600));
      expect(find.byKey(const Key('wa_qr_expired_overlay')), findsOneWidget);
      expect(find.text('Срок QR-кода истёк'), findsOneWidget);

      // Нажимаем «Обновить QR» -> уходит force=true, оверлей пропадает, таймер сбрасывается на 58 сек
      await tester.tap(find.byKey(const Key('wa_qr_reload_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(connectForceCount, 1);
      expect(find.byKey(const Key('wa_qr_expired_overlay')), findsNothing);
      expect(find.textContaining('58 сек'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'WhatsappBroadcastScreen: отдельная кнопка «Мгновенно» для выделенных, бейджи контактов и Circuit Breaker пауза/продолжить',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      Map<String, dynamic>? createdPayload;
      bool resumedCalled = false;
      String campStatus = 'paused';

      final adapter = _StubAdapter((opts) {
        if (opts.path.contains('/whatsapp/session/status')) {
          return {'org_id': '1', 'status': 'ready', 'phone_number': '+79001112233'};
        }
        if (opts.path.contains('/boiler-houses/') || opts.path.contains('/locations/')) {
          return const [];
        }
        if (opts.path.contains('/whatsapp/recipients')) {
          return {
            'items': [
              {
                'account_id': 1,
                'account_number': 'A1',
                'fio': 'Тёплый Абонент',
                'address': 'д. 1, кв. 1',
                'phone': '+79281110001',
                'phone_display': '+7 (928) 111-00-01',
                'has_phone': true,
                'wa_opted_in': true,
                'wa_unsubscribed': false,
                'debt_amount': 3000.0,
              },
              {
                'account_id': 2,
                'account_number': 'A2',
                'fio': 'Новый Абонент',
                'address': 'д. 1, кв. 2',
                'phone': '+79281110002',
                'phone_display': '+7 (928) 111-00-02',
                'has_phone': true,
                'wa_opted_in': false,
                'wa_unsubscribed': false,
                'debt_amount': 4000.0,
              },
              {
                'account_id': 3,
                'account_number': 'A3',
                'fio': 'Отписанный Абонент',
                'address': 'д. 1, кв. 3',
                'phone': '+79281110003',
                'phone_display': '+7 (928) 111-00-03',
                'has_phone': true,
                'wa_opted_in': false,
                'wa_unsubscribed': true,
                'debt_amount': 5000.0,
              },
            ],
            'total': 3,
            'with_phone_count': 3,
            'debtors_count': 3,
            'total_debt': 12000.0,
            'opted_in_count': 1,
            'cold_count': 1,
            'unsubscribed_count': 1,
          };
        }
        if (opts.path.contains('/whatsapp/campaigns/preview')) {
          final body = opts.data as Map;
          return {
            'total_recipients': 2,
            'active_recipients': 2,
            'opted_in_count': 1,
            'cold_count': 1,
            'unsubscribed_count': 0,
            'debtors_count': 2,
            'total_debt': 7000.0,
            'effective_send_mode': body['send_mode'] ?? 'two_step',
            'greeting_warnings': const [],
            'schedule_estimate': {
              'recipients_count': 2,
              'estimated_days': 1,
              'estimated_duration_minutes': 0,
            },
            'samples': const [],
          };
        }
        if (opts.path.endsWith('/whatsapp/campaigns') && opts.method == 'POST') {
          createdPayload = Map<String, dynamic>.from(opts.data as Map);
          return {
            'id': 99,
            'title': createdPayload!['title'],
            'message_template': createdPayload!['message_template'],
            'status': 'completed',
            'send_mode': createdPayload!['send_mode'],
            'filter_snapshot': const {},
            'delay_min_sec': createdPayload!['delay_min_sec'],
            'delay_max_sec': createdPayload!['delay_max_sec'],
            'total_count': 2,
            'sent_count': 2,
            'failed_count': 0,
            'skipped_count': 0,
            'pending_count': 0,
          };
        }
        if (opts.path.endsWith('/whatsapp/campaigns/55/resume') &&
            opts.method == 'POST') {
          resumedCalled = true;
          campStatus = 'running';
          return {
            'id': 55,
            'title': 'Кампания CB',
            'message_template': 'Тест',
            'status': campStatus,
            'send_mode': 'two_step',
            'filter_snapshot': const {},
            'delay_min_sec': 1500,
            'delay_max_sec': 3900,
            'total_count': 10,
            'queued_count': 7,
            'sent_count': 0,
            'failed_count': 3,
            'skipped_count': 0,
            'pending_count': 7,
          };
        }
        if (opts.path.endsWith('/whatsapp/campaigns') && opts.method == 'GET') {
          return {
            'items': [
              {
                'id': 55,
                'title': 'Кампания CB',
                'message_template': 'Тест',
                'status': campStatus,
                'send_mode': 'two_step',
                'pause_reason': campStatus == 'paused'
                    ? 'Аварийная остановка (Circuit Breaker): 3 критических ошибок подряд'
                    : null,
                'filter_snapshot': const {},
                'delay_min_sec': 1500,
                'delay_max_sec': 3900,
                'total_count': 10,
                'queued_count': 7,
                'greeting_sent_count': 0,
                'opted_in_count': 0,
                'sent_count': 0,
                'unsubscribed_count': 0,
                'failed_count': 3,
                'skipped_count': 0,
                'pending_count': 7,
              },
            ],
            'total': 1,
          };
        }
        return const {};
      });

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Видим бейджи статусов; чекбокс отписанного контакта выключен и недоступен
      expect(find.text('Подтверждён'), findsOneWidget);
      expect(find.text('Новый · 2 шага'), findsOneWidget);
      expect(find.text('Отписан'), findsOneWidget);
      final unsubCb = tester.widget<Checkbox>(find.byKey(const Key('wa_check_3')));
      expect(unsubCb.value, isFalse);
      expect(unsubCb.onChanged, isNull);

      // 2. Снимаем «Выбрать всех», выделяем 2 абонентов (1 и 2) и жмём отдельную кнопку «Мгновенно (2)»
      await tester.tap(find.byKey(const Key('wa_select_all_switch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_check_1')));
      await tester.tap(find.byKey(const Key('wa_check_2')));
      await tester.pumpAndSettle();
      expect(find.text('Безопасная рассылка (2)'), findsOneWidget);
      expect(find.text('Мгновенно (2)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wa_send_instant_btn')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('wa_instant_mode_banner')),
        300,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.byKey(const Key('wa_instant_mode_banner')), findsOneWidget);

      await tester.tap(find.byKey(const Key('wa_launch_campaign_btn')));
      await tester.pumpAndSettle();

      expect(createdPayload, isNotNull);
      expect(createdPayload!['send_mode'], 'instant');
      expect(createdPayload!['delay_min_sec'], 0);
      expect(createdPayload!['delay_max_sec'], 0);
      expect((createdPayload!['account_ids'] as List).toSet(), {1, 2});

      // 3. После запуска открывается вкладка «Рассылки»: видим баннер Circuit Breaker и кнопку «Продолжить»
      expect(find.byKey(const Key('wa_campaign_pause_banner_55')), findsOneWidget);
      expect(find.byKey(const Key('wa_resume_campaign_55')), findsOneWidget);
      await tester.tap(find.byKey(const Key('wa_resume_campaign_55')));
      await tester.pumpAndSettle();
      expect(resumedCalled, isTrue);
    },
  );

  testWidgets(
    'WhatsappBroadcastScreen: бейдж «Получал в этом мес.», фильтр и вкладка «По месяцам»',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      bool onlyNotSentRequested = false;
      String? lastMonthlyRequestedMonth;

      final adapter = _StubAdapter((opts) {
        if (opts.path.contains('/whatsapp/session/status')) {
          return {'org_id': '1', 'status': 'ready', 'phone_number': '+79001112233'};
        }
        if (opts.path.contains('/boiler-houses/') || opts.path.contains('/locations/')) {
          return const [];
        }
        if (opts.path.contains('/whatsapp/recipients')) {
          final onlyNotSent = opts.queryParameters['only_not_sent_this_month'] == true ||
              opts.queryParameters['only_not_sent_this_month'] == 'true';
          if (onlyNotSent) onlyNotSentRequested = true;
          final items = [
            if (!onlyNotSent)
              {
                'account_id': 1,
                'account_number': 'M001',
                'fio': 'Уже Получал Иван',
                'address': 'д. 5, кв. 1',
                'phone': '+79281110001',
                'phone_display': '+7 (928) 111-00-01',
                'has_phone': true,
                'wa_opted_in': true,
                'wa_unsubscribed': false,
                'sent_this_month_count': 1,
                'last_sent_this_month_at': '2026-12-10T09:15:00+00:00',
                'last_sent_this_month_campaign': 'Декабрьская рассылка',
                'month_status': 'sent',
                'debt_amount': 5000.0,
              },
            {
              'account_id': 2,
              'account_number': 'M002',
              'fio': 'Не Получал Али',
              'address': 'д. 5, кв. 2',
              'phone': '+79281110002',
              'phone_display': '+7 (928) 111-00-02',
              'has_phone': true,
              'wa_opted_in': false,
              'wa_unsubscribed': false,
              'sent_this_month_count': 0,
              'month_status': 'not_sent',
              'debt_amount': 8000.0,
            },
          ];
          return {
            'items': items,
            'total': items.length,
            'with_phone_count': items.length,
            'debtors_count': items.length,
            'total_debt': 13000.0,
            'stats_month': '2026-12',
            'stats_month_label': 'Декабрь 2026',
            'sent_this_month_accounts_count': onlyNotSent ? 0 : 1,
            'not_sent_this_month_accounts_count': 1,
          };
        }
        if (opts.path.contains('/whatsapp/monthly-report')) {
          lastMonthlyRequestedMonth = opts.queryParameters['month']?.toString();
          final statusFilter = opts.queryParameters['delivery_status']?.toString();
          final allItems = [
            {
              'account_id': 1,
              'account_number': 'M001',
              'fio': 'Уже Получал Иван',
              'address': 'д. 5, кв. 1',
              'phone': '+79281110001',
              'phone_display': '+7 (928) 111-00-01',
              'debt_amount': 5000.0,
              'month_status': 'sent',
              'sent_count': 1,
              'last_sent_at': '2026-12-10T09:15:00+00:00',
              'last_campaign_title': 'Декабрьская рассылка',
              'deliveries': [
                {
                  'recipient_id': 100,
                  'campaign_id': 12,
                  'campaign_title': 'Декабрьская рассылка',
                  'status': 'sent',
                  'sent_at': '2026-12-10T09:15:00+00:00',
                  'event_at': '2026-12-10T09:15:00+00:00',
                },
              ],
            },
            {
              'account_id': 2,
              'account_number': 'M002',
              'fio': 'Не Получал Али',
              'address': 'д. 5, кв. 2',
              'phone': '+79281110002',
              'phone_display': '+7 (928) 111-00-02',
              'debt_amount': 8000.0,
              'month_status': 'not_sent',
              'sent_count': 0,
              'deliveries': const [],
            },
          ];
          final filteredItems = (statusFilter == null || statusFilter == 'all')
              ? allItems
              : allItems.where((it) => it['month_status'] == statusFilter).toList();
          return {
            'month': lastMonthlyRequestedMonth ?? '2026-12',
            'month_label': lastMonthlyRequestedMonth == '2026-11'
                ? 'Ноябрь 2026'
                : 'Декабрь 2026',
            'available_months': ['2026-12', '2026-11'],
            'summary': {
              'total_with_phone': 3,
              'sent_accounts_count': 1,
              'sent_messages_count': 1,
              'not_sent_count': 1,
              'skipped_count': 1,
              'failed_count': 0,
              'in_progress_count': 0,
              'unsubscribed_count': 0,
              'campaigns_count': 1,
            },
            'campaigns': [
              {
                'id': 12,
                'title': 'Декабрьская рассылка',
                'message_template': 'Тест',
                'status': 'completed',
                'send_mode': 'two_step',
                'filter_snapshot': const {},
                'delay_min_sec': 1500,
                'delay_max_sec': 3900,
                'total_count': 2,
                'sent_count': 1,
                'failed_count': 0,
                'skipped_count': 1,
                'pending_count': 0,
              },
            ],
            'items': filteredItems,
            'total': filteredItems.length,
            'not_sent_account_ids': [2],
          };
        }
        if (opts.path.contains('/whatsapp/campaigns')) {
          return {'items': const [], 'total': 0};
        }
        return const {};
      });

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. В списке получателей видим бейдж «Получал в этом мес.» на карточке M001
      expect(find.byKey(const Key('wa_sent_month_badge_1')), findsOneWidget);
      expect(find.textContaining('Получал в этом мес.'), findsOneWidget);

      // 2. Включаем фильтр «Не получали в этом мес.» -> M001 скрывается, остаётся M002
      await tester.tap(find.byKey(const Key('wa_only_not_sent_month_chip')));
      await tester.pumpAndSettle();
      expect(onlyNotSentRequested, isTrue);
      expect(find.text('Уже Получал Иван'), findsNothing);
      expect(find.text('Не Получал Али'), findsOneWidget);

      // 3. Переходим на вкладку «По месяцам» -> видим KPI, предложный падеж, строки отчёта и кнопку «Отправить им»
      await tester.tap(find.text('По месяцам'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_kpi_sent')), findsOneWidget);
      expect(find.byKey(const Key('wa_kpi_not_sent')), findsOneWidget);
      expect(find.byKey(const Key('wa_kpi_skipped_failed')), findsOneWidget);
      expect(find.text('Не получали в декабре 2026: 1 абон.'), findsOneWidget);
      expect(find.byKey(const Key('wa_monthly_send_missing_btn')), findsOneWidget);
      expect(find.byKey(const Key('wa_monthly_row_1')), findsOneWidget);
      expect(find.byKey(const Key('wa_monthly_row_2')), findsOneWidget);

      // Клик по KPI «Не отправляли» включает активный фильтр-чип
      await tester.tap(find.byKey(const Key('wa_kpi_not_sent')));
      await tester.pumpAndSettle();
      expect(find.text('Фильтр: Не отправляли'), findsOneWidget);
      expect(find.byKey(const Key('wa_monthly_row_1')), findsNothing);
      expect(find.byKey(const Key('wa_monthly_row_2')), findsOneWidget);

      // 4. Переключаем месяц назад (<) -> уходит запрос за предыдущий месяц
      final prevBefore = lastMonthlyRequestedMonth;
      await tester.tap(find.byKey(const Key('wa_month_prev_btn')));
      await tester.pumpAndSettle();
      expect(lastMonthlyRequestedMonth, isNot(equals(prevBefore)));
    },
  );

  testWidgets(
    'WhatsappBroadcastScreen: тёмная тема и узкий экран (390px) — 3 вкладки без overflow и фильтр статусов кампаний',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final adapter = _StubAdapter((opts) {
        if (opts.path.contains('/whatsapp/session/status')) {
          return {
            'org_id': '1',
            'status': 'ready',
            'phone_number': '+79001112233',
          };
        }
        if (opts.path.contains('/boiler-houses/')) {
          return [
            {'id': 1, 'name': 'Котельная №1'},
          ];
        }
        if (opts.path.contains('/locations/')) {
          return [
            {'id': 10, 'address': 'ул. Красноярская, д. 31', 'boiler_house_id': 1},
          ];
        }
        if (opts.path.contains('/whatsapp/recipients')) {
          return {
            'items': [
              {
                'account_id': 1,
                'account_number': '00103100070',
                'fio': 'Амирбеков Гапиз Г',
                'address': 'ул. КРАСНОЯРСКАЯ, д. 31, кв. 7',
                'phone': '+79896584059',
                'phone_display': '+7 (989) 658-40-59',
                'has_phone': true,
                'wa_opted_in': true,
                'wa_unsubscribed': false,
                'sent_this_month_count': 5,
                'last_sent_this_month_at': '2026-12-10T11:24:00+00:00',
                'month_status': 'sent',
                'debt_amount': 116798.81,
                'period': 'Декабрь 2026',
              },
            ],
            'total': 314,
            'with_phone_count': 314,
            'debtors_count': 1,
            'total_debt': 116798.81,
            'stats_month': '2026-12',
            'stats_month_label': 'Декабрь 2026',
          };
        }
        if (opts.path.contains('/whatsapp/campaigns')) {
          return {
            'items': [
              {
                'id': 101,
                'title': 'Должники от 2000 ₽',
                'message_template':
                    'Хотели сообщить, что у вас долг за *{{service_name}}*, всего *{{sum}} рублей*.',
                'status': 'queued',
                'send_mode': 'two_step',
                'filter_snapshot': const {},
                'delay_min_sec': 1500,
                'delay_max_sec': 3900,
                'daily_limit': 20,
                'work_start_hour': 9,
                'work_end_hour': 19,
                'total_count': 58,
                'sent_count': 0,
                'failed_count': 0,
                'skipped_count': 0,
                'pending_count': 58,
                'next_send_at': '2026-12-10T12:24:00+00:00',
                'created_at': '2026-12-10T11:42:00+00:00',
              },
              {
                'id': 102,
                'title': 'Завершённая рассылка',
                'message_template': 'Оплатите долг *{{sum}} ₽*',
                'status': 'completed',
                'send_mode': 'two_step',
                'filter_snapshot': const {},
                'delay_min_sec': 1500,
                'delay_max_sec': 3900,
                'daily_limit': 20,
                'work_start_hour': 9,
                'work_end_hour': 19,
                'total_count': 1,
                'sent_count': 1,
                'failed_count': 0,
                'skipped_count': 0,
                'pending_count': 0,
                'created_at': '2026-12-09T10:00:00+00:00',
              },
            ],
            'total': 2,
          };
        }
        if (opts.path.contains('/whatsapp/monthly-report')) {
          return {
            'month': '2026-12',
            'month_label': 'Декабрь 2026',
            'available_months': ['2026-12'],
            'summary': {
              'total_with_phone': 83,
              'sent_accounts_count': 1,
              'sent_messages_count': 5,
              'not_sent_count': 17,
              'skipped_count': 0,
              'failed_count': 0,
              'in_progress_count': 65,
              'unsubscribed_count': 0,
              'campaigns_count': 7,
            },
            'campaigns': const [],
            'items': [
              {
                'account_id': 1,
                'account_number': '00103100070',
                'fio': 'Амирбеков Гапиз Г',
                'address': 'ул. КРАСНОЯРСКАЯ, д. 31, кв. 7',
                'phone': '+79896584059',
                'phone_display': '+7 (989) 658-40-59',
                'debt_amount': 116798.81,
                'month_status': 'sent',
                'sent_count': 5,
                'last_sent_at': '2026-12-10T11:24:00+00:00',
                'last_campaign_title': 'Безопасная рассылка (1 абон.)',
                'deliveries': const [],
              },
            ],
            'total': 1,
            'not_sent_account_ids': [2, 3],
          };
        }
        return const {};
      });

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final size in const [Size(320, 568), Size(360, 740), Size(568, 300), Size(390, 844)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(find.text('Получателей: 314'), findsOneWidget);
        expect(find.text('Безопасно').hitTestable(), findsOneWidget);
        expect(find.text('Мгновенно').hitTestable(), findsOneWidget);
        expect(find.text('По месяцам').hitTestable(), findsOneWidget);
        expect(tester.getSize(find.byType(CustomScrollView).first).height, greaterThan(70));
        expect(tester.takeException(), isNull);
      }

      // 1. Вкладка «Получатели» отрендерилась без overflow на 390px (скроллим до карточки)
      await tester.scrollUntilVisible(
        find.text('Амирбеков Гапиз Г'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Амирбеков Гапиз Г'), findsOneWidget);

      // 2. Переход во вкладку «Рассылки»: чистый превью шаблона + фильтр по статусам
      await tester.tap(find.textContaining('Рассылки'));
      await tester.pumpAndSettle();
      expect(find.textContaining('[услуга]'), findsOneWidget);
      expect(find.text('Все (2)'), findsOneWidget);
      expect(find.text('Активные (1)'), findsOneWidget);
      expect(find.text('Завершённые (1)'), findsOneWidget);

      await tester.tap(find.text('Завершённые (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Завершённая рассылка'), findsOneWidget);
      expect(find.text('Должники от 2000 ₽'), findsNothing);

      // 3. Переход во вкладку «По месяцам» на узком экране (390px)
      await tester.tap(find.text('По месяцам'));
      await tester.pumpAndSettle();
      expect(find.text('Не получали в декабре 2026: 2 абон.'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const Key('wa_monthly_row_1')),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('wa_monthly_row_1')), findsOneWidget);
    },
  );

  testWidgets(
    'WhatsappBroadcastScreen: вкладка «Диалоги», переключатель бота, чат и подстановка номера собственника',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      bool botEnabled = true;
      bool ownerApplied = false;
      String? lastReplyText;

      final adapter = _StubAdapter((opts) {
        if (opts.path.contains('/whatsapp/session/status')) {
          return {'org_id': '1', 'status': 'ready', 'phone_number': '+79001112233'};
        }
        if (opts.path.contains('/boiler-houses/') || opts.path.contains('/locations/')) {
          return const [];
        }
        if (opts.path.contains('/whatsapp/recipients')) {
          return {'items': const [], 'total': 0};
        }
        if (opts.path.contains('/whatsapp/campaigns')) {
          return {'items': const [], 'total': 0};
        }
        if (opts.path.contains('/whatsapp/bot/settings')) {
          if (opts.method == 'PATCH' && opts.data is Map) {
            botEnabled = (opts.data as Map)['bot_enabled'] == true;
          }
          return {
            'bot_enabled': botEnabled,
            'total_dialogs': 1,
            'needs_operator_count': ownerApplied ? 0 : 1,
            'owner_phones_pending_count': ownerApplied ? 0 : 1,
            'bot_active_count': 0,
            'total_unread_count': ownerApplied ? 0 : 1,
          };
        }
        if (opts.path.endsWith('/apply-owner-phone')) {
          ownerApplied = true;
          return {
            'applied': true,
            'account_id': 77,
            'new_phone': '+79887776655',
            'new_phone_display': '+7 (988) 777-66-55',
            'conversation': {
              'id': 501,
              'account_id': 77,
              'phone': '+79281000001',
              'phone_display': '+7 (928) 100-00-01',
              'canonical_phone': '79281000001',
              'contact_name': 'Иванов Иван',
              'address': 'ул. Гамидова, д. 10, кв. 1',
              'account_number': 'S001',
              'state': 'closed',
              'bot_paused': true,
              'needs_operator': false,
              'extracted_owner_phone': '+79887776655',
              'extracted_owner_phone_display': '+7 (988) 777-66-55',
              'owner_phone_applied': true,
              'messages': const [],
            },
          };
        }
        if (opts.path.endsWith('/reply')) {
          lastReplyText = (opts.data as Map)['text']?.toString();
          return {
            'id': 501,
            'account_id': 77,
            'phone': '+79281000001',
            'phone_display': '+7 (928) 100-00-01',
            'canonical_phone': '79281000001',
            'contact_name': 'Иванов Иван',
            'address': 'ул. Гамидова, д. 10, кв. 1',
            'account_number': 'S001',
            'state': 'owner_phone_received',
            'bot_paused': true,
            'needs_operator': false,
            'extracted_owner_phone': '+79887776655',
            'extracted_owner_phone_display': '+7 (988) 777-66-55',
            'owner_phone_applied': ownerApplied,
            'messages': [
              {
                'id': 1,
                'direction': 'in',
                'sender_type': 'resident',
                'text': 'Вот номер хозяина: +7 988 777-66-55',
                'delivery_status': 'received',
                'created_at': '2026-12-10T10:00:00+00:00',
              },
              {
                'id': 2,
                'direction': 'out',
                'sender_type': 'operator',
                'text': lastReplyText ?? '',
                'delivery_status': 'sent',
                'created_at': '2026-12-10T10:02:00+00:00',
              },
            ],
          };
        }
        if (opts.path.contains('/whatsapp/dialogs/501')) {
          return {
            'id': 501,
            'account_id': 77,
            'phone': '+79281000001',
            'phone_display': '+7 (928) 100-00-01',
            'canonical_phone': '79281000001',
            'contact_name': 'Иванов Иван',
            'address': 'ул. Гамидова, д. 10, кв. 1',
            'account_number': 'S001',
            'state': ownerApplied ? 'closed' : 'owner_phone_received',
            'bot_paused': true,
            'needs_operator': !ownerApplied,
            'operator_reason': 'Квартирант прислал номер собственника: +7 (988) 777-66-55',
            'extracted_owner_phone': '+79887776655',
            'extracted_owner_phone_display': '+7 (988) 777-66-55',
            'extracted_owner_note': 'Вот номер хозяина: +7 988 777-66-55',
            'owner_phone_applied': ownerApplied,
            'messages': [
              {
                'id': 1,
                'direction': 'in',
                'sender_type': 'resident',
                'text': 'Вот номер хозяина: +7 988 777-66-55',
                'delivery_status': 'received',
                'created_at': '2026-12-10T10:00:00+00:00',
              },
            ],
          };
        }
        if (opts.path.contains('/whatsapp/dialogs')) {
          return {
            'items': [
              {
                'id': 501,
                'account_id': 77,
                'phone': '+79281000001',
                'phone_display': '+7 (928) 100-00-01',
                'canonical_phone': '79281000001',
                'contact_name': 'Иванов Иван',
                'address': 'ул. Гамидова, д. 10, кв. 1',
                'account_number': 'S001',
                'state': ownerApplied ? 'closed' : 'owner_phone_received',
                'bot_paused': true,
                'needs_operator': !ownerApplied,
                'operator_reason': 'Квартирант прислал номер собственника: +7 (988) 777-66-55',
                'extracted_owner_phone': '+79887776655',
                'extracted_owner_phone_display': '+7 (988) 777-66-55',
                'owner_phone_applied': ownerApplied,
                'unread_count': ownerApplied ? 0 : 1,
                'last_message_text': 'Вот номер хозяина: +7 988 777-66-55',
                'last_message_direction': 'in',
                'last_message_at': '2026-12-10T10:00:00+00:00',
              },
            ],
            'total': 1,
            'summary': {
              'bot_enabled': botEnabled,
              'total_dialogs': 1,
              'needs_operator_count': ownerApplied ? 0 : 1,
              'owner_phones_pending_count': ownerApplied ? 0 : 1,
              'bot_active_count': 0,
              'total_unread_count': ownerApplied ? 0 : 1,
            },
          };
        }
        return const {};
      });

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      final releaseReply = Completer<void>();
      dio.interceptors.add(InterceptorsWrapper(onResponse: (response, handler) async {
        if (response.requestOptions.path.endsWith('/reply')) await releaseReply.future;
        handler.next(response);
      }));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Видим бейдж «Диалоги · 1» и переходим во вкладку
      expect(find.text('Диалоги · 1'), findsOneWidget);
      await tester.tap(find.text('Диалоги · 1'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('wa_bot_toggle_card')), findsOneWidget);
      expect(find.byKey(const Key('wa_pulse_dm_switch')), findsNothing);
      expect(find.byKey(const Key('wa_dialog_501')), findsOneWidget);
      expect(find.byKey(const Key('wa_quick_apply_owner_501')), findsOneWidget);

      // 2. Переключаем бота на паузу
      await tester.tap(find.byKey(const Key('wa_bot_enabled_switch')));
      await tester.pumpAndSettle();
      expect(botEnabled, isFalse);
      expect(adapter.requests.singleWhere((r) =>
          r.method == 'PATCH' && r.path.endsWith('/bot/settings')).data,
          {'bot_enabled': false});

      // 3. Открываем чат диалога, отправляем ручной ответ и подставляем номер собственника в Л/С
      await tester.tap(find.byKey(const Key('wa_dialog_501')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('wa_apply_owner_phone_btn')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('wa_dialog_reply_input')),
        'Спасибо, свяжемся с собственником!',
      );
      await tester.tap(find.byKey(const Key('wa_dialog_reply_send_btn')));
      await tester.pump();
      await tester.enterText(find.byKey(const Key('wa_dialog_reply_input')), 'Следующий ответ');
      releaseReply.complete();
      await tester.pumpAndSettle();
      expect(lastReplyText, 'Спасибо, свяжемся с собственником!');
      expect(find.text('Следующий ответ'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wa_apply_owner_phone_btn')));
      await tester.pumpAndSettle();
      expect(ownerApplied, isTrue);
    },
  );

  for (final offline in [false, true]) {
    testWidgets('WhatsApp Pulse AI — личные автоответы, офлайн $offline', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final writes = <RequestOptions>[];
      var enabled = false;
      var statusText = 'Готов к новым обращениям';
      Map<String, dynamic> summary() => {
        'updated_at': '2026-12-10T12:05:0${writes.length}Z',
        'bot_enabled': true,
        'pulse_dm_enabled': enabled,
        'pulse_dm_automatic': false,
        'pulse_dm_status_text': enabled ? statusText : 'Автоответы отключены',
      };
      final adapter = _StubAdapter((options) {
        if (options.path.endsWith('/bot/settings')) {
          if (options.method == 'PATCH') {
            writes.add(options);
            enabled = options.data['pulse_dm_enabled'] == true;
          }
          return summary();
        }
        if (options.path.endsWith('/dialogs')) {
          return {'items': [], 'summary': summary()};
        }
        if (options.path.endsWith('/session/status')) return {'status': 'ready'};
        if (options.path.endsWith('/')) return const [];
        return {'items': []};
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = adapter;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          isOfflineProvider.overrideWithValue(offline),
        ],
        child: const MaterialApp(home: WhatsappBroadcastScreen()),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Диалоги'));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const Key('wa_pulse_dm_switch'));
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(find.text('Автоответы отключены'), findsOneWidget);
      expect(find.textContaining('Автоматически не включится'), findsOneWidget);
      expect(writes, isEmpty);
      if (offline) {
        expect(tester.widget<SwitchListTile>(toggle).onChanged, isNull);
        return;
      }
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.textContaining('для всей организации'), findsOneWidget);
      expect(find.textContaining('Только на новые сообщения'), findsOneWidget);
      expect(find.textContaining('Pulse AI отправляет два запроса во внешний сервис'), findsOneWidget);
      expect(find.textContaining(RegExp('Google|Chromium')), findsNothing);
      expect(find.textContaining('Маскировка может пропустить'), findsOneWidget);
      expect(find.textContaining('суммы, номера счетов или личные данные'), findsOneWidget);
      expect(find.textContaining('без проверки оператором'), findsOneWidget);
      expect(find.textContaining('При сбое ответит встроенный бот'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_pulse_dm_confirm')));
      await tester.pumpAndSettle();
      expect(writes.single.path, '/whatsapp/bot/settings');
      expect(writes.single.data, {'pulse_dm_enabled': true});
      expect(writes.single.headers['If-Unmodified-Since'], '2026-12-10T12:05:00Z');
      expect(writes.single.headers['Idempotency-Key'], isNotEmpty);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      expect(find.text('Pulse AI в личных чатах'), findsOneWidget);
      expect(find.textContaining('включены по умолчанию'), findsOneWidget);
      expect(find.text('Готов к новым обращениям'), findsOneWidget);
      for (final name in ['Браузер', 'Chromium']) {
        statusText = '$name недоступен. Отвечает встроенный бот.';
        await tester.tap(find.text('Диалоги'));
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
        expect(find.text('Pulse AI недоступен. Отвечает встроенный бот.'), findsOneWidget);
        expect(find.textContaining(RegExp('Google|Chromium')), findsNothing);
        expect(find.text('Готов к новым обращениям'), findsNothing);
      }
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(writes, hasLength(2));
      expect(writes.last.data, {'pulse_dm_enabled': false});
      expect(writes.last.headers['If-Unmodified-Since'], '2026-12-10T12:05:01Z');
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'WhatsApp показывает согласованный номер ГИС как дополнительный и не подставляет его в основной',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const extra = {
        'id': 4,
        'phone': '+79990000001',
        'relation_type': 'gis_owner_match',
        'wa_opted_in': true,
        'wa_unsubscribed': false,
      };
      final adapter = _StubAdapter((opts) {
        if (opts.path.endsWith('/whatsapp/session/status')) {
          return {'org_id': '1', 'status': 'ready'};
        }
        if (opts.path.contains('/boiler-houses/') || opts.path.contains('/locations/')) {
          return const [];
        }
        if (opts.path.endsWith('/whatsapp/recipients')) {
          return {
            'items': [
              {
                'account_id': 1,
                'account_number': '001',
                'has_phone': true,
                'phone_source': 'extra_phone',
                'phone': extra['phone'],
                'raw_account_phone': null,
                'wa_opted_in': true,
                'wa_unsubscribed': false,
                'phones_count': 1,
                'extra_phones': [extra],
              },
            ],
            'total': 1,
            'with_phone_count': 1,
            'opted_in_count': 1,
          };
        }
        if (opts.path.endsWith('/accounts/1/phones')) {
          return {'primary_phone': null, 'items': [extra]};
        }
        return const {};
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://example.invalid/api/v1'))
        ..httpClientAdapter = adapter;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('доп. номер из ГИС ЖКХ'), findsOneWidget);
      expect(find.text('Есть согласие'), findsOneWidget);
      expect(find.text('+1 ном.'), findsNothing);
      await tester.tap(find.byKey(const Key('wa_edit_phone_1')));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byKey(const Key('account_phone_input')));
      expect(field.controller!.text, isEmpty);
      expect(find.text('WhatsApp · есть согласие'), findsOneWidget);
      expect(find.textContaining('«Стоп» имеет приоритет'), findsOneWidget);
      expect(adapter.requests.where((request) => request.method != 'GET'), isEmpty);
    },
  );

  testWidgets(
    'WhatsappBroadcastScreen: фильтр «Нет данных для суда», доп. номера (мать/брат), миссия «Сбор данных (досье)» и баннер автозаполнения',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      bool lastOnlyMissingDossier = false;
      Map<String, dynamic>? lastCreatedCampaign;
      final extraPhones = <Map<String, dynamic>>[
        {
          'id': 11,
          'account_id': 1,
          'phone': '+79280001122',
          'phone_display': '+7 (928) 000-11-22',
          'canonical_phone': '79280001122',
          'relation_type': 'brother',
          'relation_label': 'Брат',
          'label': 'Брат Руслан',
          'is_primary': false,
          'wa_opted_in': false,
          'wa_unsubscribed': false,
        },
      ];

      final adapter = _StubAdapter((opts) {
        if (opts.path.contains('/whatsapp/session/status')) {
          return {'org_id': '1', 'status': 'ready', 'phone_number': '+79001112233'};
        }
        if (opts.path.contains('/boiler-houses/') ||
            opts.path.contains('/locations/')) {
          return const [];
        }
        if (opts.path.endsWith('/accounts/1/phones') && opts.method == 'GET') {
          return {
            'account_id': 1,
            'primary_phone': '+79281112233',
            'items': extraPhones,
          };
        }
        if (opts.path.endsWith('/accounts/1/phones') && opts.method == 'POST') {
          final body = opts.data as Map;
          final created = {
            'id': 12,
            'account_id': 1,
            'phone': '+79287770011',
            'phone_display': '+7 (928) 777-00-11',
            'canonical_phone': '79287770011',
            'relation_type': body['relation_type'] ?? 'mother',
            'relation_label': 'Мать',
            'label': body['label'] ?? 'Мама',
            'is_primary': false,
            'wa_opted_in': false,
            'wa_unsubscribed': false,
          };
          extraPhones.add(created);
          return created;
        }
        if (opts.path.contains('/whatsapp/recipients')) {
          lastOnlyMissingDossier =
              opts.queryParameters['only_missing_dossier'] == true ||
                  opts.queryParameters['only_missing_dossier']?.toString() ==
                      'true';
          return {
            'items': [
              {
                'account_id': 1,
                'account_number': 'D001',
                'fio': 'Гаджиев Марат',
                'address': 'ул. Ленина, д. 5, кв. 10',
                'phone': '+79281112233',
                'phone_display': '+7 (928) 111-22-33',
                'raw_account_phone': '+79281112233',
                'has_phone': true,
                'debt_amount': 8000.0,
                'extra_phones': extraPhones,
                'phones_count': 1 + extraPhones.length,
                'missing_dossier_fields': ['birth_date', 'passport', 'snils'],
                'missing_dossier_labels': ['Дата рождения', 'Паспорт', 'СНИЛС'],
                'dossier_ready': false,
              },
            ],
            'total': 1,
            'with_phone_count': 1,
            'debtors_count': 1,
            'total_debt': 8000.0,
          };
        }
        if (opts.path.contains('/whatsapp/campaigns/preview')) {
          final body = opts.data as Map;
          return {
            'total_recipients': body['include_extra_phones'] == true ? 4 : 1,
            'active_recipients': body['include_extra_phones'] == true ? 3 : 1,
            'opted_in_count': 0,
            'cold_count': body['include_extra_phones'] == true ? 3 : 1,
            'unsubscribed_count': body['include_extra_phones'] == true ? 1 : 0,
            'debtors_count': 1,
            'total_debt': 8000.0,
            'effective_send_mode': 'two_step',
            'campaign_purpose': body['campaign_purpose'] ?? 'debt',
            'collect_warnings': const [],
            'greeting_warnings': const [],
            'samples': const [],
          };
        }
        if (opts.path.endsWith('/whatsapp/campaigns') && opts.method == 'POST') {
          lastCreatedCampaign = Map<String, dynamic>.from(opts.data as Map);
          return {
            'id': 108,
            'title': lastCreatedCampaign!['title'],
            'message_template': lastCreatedCampaign!['message_template'],
            'campaign_purpose': lastCreatedCampaign!['campaign_purpose'],
            'collect_fields': lastCreatedCampaign!['collect_fields'],
            'status': 'queued',
            'send_mode': 'two_step',
            'filter_snapshot': {},
            'delay_min_sec': 1500,
            'delay_max_sec': 3900,
            'total_count': 3,
            'sent_count': 0,
            'failed_count': 0,
            'skipped_count': 0,
            'pending_count': 3,
          };
        }
        if (opts.path.endsWith('/whatsapp/campaigns') && opts.method == 'GET') {
          return {'items': const [], 'total': 0};
        }
        if (opts.path.contains('/whatsapp/dialogs/601')) {
          return {
            'id': 601,
            'account_id': 1,
            'phone': '+79281112233',
            'phone_display': '+7 (928) 111-22-33',
            'canonical_phone': '79281112233',
            'contact_name': 'Гаджиев Марат',
            'address': 'ул. Ленина, д. 5, кв. 10',
            'account_number': 'D001',
            'state': 'collecting_dossier',
            'mission_type': 'collect_dossier',
            'collect_fields': ['birth_date', 'snils'],
            'collected_fields': {
              'birth_date': '1985-05-15',
              'snils': '112-233-445 95',
            },
            'bot_paused': false,
            'needs_operator': false,
            'messages': [
              {
                'id': 1,
                'direction': 'in',
                'sender_type': 'resident',
                'text': '15.05.1985 СНИЛС 112-233-445 95',
                'delivery_status': 'received',
                'created_at': '2026-12-12T10:00:00+00:00',
              },
            ],
          };
        }
        if (opts.path.contains('/whatsapp/dialogs')) {
          return {
            'items': [
              {
                'id': 601,
                'account_id': 1,
                'phone': '+79281112233',
                'phone_display': '+7 (928) 111-22-33',
                'canonical_phone': '79281112233',
                'contact_name': 'Гаджиев Марат',
                'address': 'ул. Ленина, д. 5, кв. 10',
                'account_number': 'D001',
                'state': 'collecting_dossier',
                'mission_type': 'collect_dossier',
                'collected_fields': {
                  'birth_date': '1985-05-15',
                  'snils': '112-233-445 95',
                },
                'bot_paused': false,
                'needs_operator': false,
                'unread_count': 1,
                'last_message_text': '15.05.1985 СНИЛС 112-233-445 95',
                'last_message_direction': 'in',
                'last_message_at': '2026-12-12T10:00:00+00:00',
              },
            ],
            'total': 1,
            'summary': {
              'bot_enabled': true,
              'total_dialogs': 1,
              'needs_operator_count': 0,
              'owner_phones_pending_count': 0,
              'bot_active_count': 1,
              'total_unread_count': 1,
            },
          };
        }
        return const {};
      });

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Видим чип «Нет данных для суда» и бейдж «+1 ном.»
      expect(find.byKey(const Key('wa_only_missing_dossier_chip')), findsOneWidget);
      expect(find.text('+1 ном.'), findsOneWidget);
      await tester.tap(find.byKey(const Key('wa_only_missing_dossier_chip')));
      await tester.pumpAndSettle();
      expect(lastOnlyMissingDossier, isTrue);

      // 2. Открываем диалог телефонов и добавляем номер матери
      await tester.tap(find.byKey(const Key('wa_edit_phone_1')));
      await tester.pumpAndSettle();
      expect(find.text('Брат · Брат Руслан'), findsOneWidget);
      await tester.tap(find.byKey(const Key('account_add_extra_phone_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('extra_phone_rel_mother')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('extra_phone_number_input')),
        '+7 928 777-00-11',
      );
      await tester.enterText(
        find.byKey(const Key('extra_phone_label_input')),
        'Мама Аминат',
      );
      await tester.tap(find.byKey(const Key('extra_phone_save_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Мать · Мама Аминат'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(find.text('+2 ном.'), findsOneWidget);

      // 3. Открываем конструктор рассылки -> миссия «Сбор данных (досье)» -> защита от слова «суд» -> запуск с доп. номерами
      await tester.tap(find.byKey(const Key('wa_send_safe_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_purpose_collect_dossier')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_collect_field_snils')), findsOneWidget);

      // Вводим запрещённое слово «для суда» -> красный баннер и кнопка запуска заблокирована
      await tester.enterText(
        find.byKey(const Key('wa_campaign_message_input')),
        'Пришлите паспорт для суда по вашему долгу',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_collect_court_warning_banner')), findsOneWidget);
      final blockedBtn = tester.widget<FilledButton>(
        find.byKey(const Key('wa_launch_campaign_btn')),
      );
      expect(blockedBtn.onPressed, isNull);

      // Заменяем на чистый нейтральный текст -> предупреждение исчезает, включаем доп. номера и запускаем
      await tester.enterText(
        find.byKey(const Key('wa_campaign_message_input')),
        'Проводим сверку карточки Л/С в ГИС ЖКХ. Подскажите:\n{{missing_dossier_fields}}',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_collect_court_warning_banner')), findsNothing);

      final composerList = find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byType(ListView),
      );
      await tester.dragUntilVisible(
        find.byKey(const Key('wa_include_extra_phones_switch')),
        composerList,
        const Offset(0, -350),
      );
      await tester.pumpAndSettle();
      // Дополнительные номера включены по умолчанию. Число получателей
      // берём из серверного предпросмотра уже за вычетом отписавшихся.
      final extraSwitch = tester.widget<SwitchListTile>(
        find.byKey(const Key('wa_include_extra_phones_switch')),
      );
      expect(extraSwitch.value, isTrue);
      expect(find.textContaining('из ГИС ЖКХ при совпадении адреса и ФИО'), findsOneWidget);
      expect(find.textContaining('согласие на конкретный номер в этой организации'), findsOneWidget);
      expect(find.textContaining('при выключенной опции'), findsOneWidget);
      expect(find.text('Запустить безопасную рассылку (3 адр.)'), findsOneWidget);
      final toggle = find.byKey(const Key('wa_include_extra_phones_switch'));
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect((adapter.requests.last.data as Map)['include_extra_phones'], isFalse);
      expect(find.text('Запустить безопасную рассылку (1 адр.)'), findsOneWidget);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect((adapter.requests.last.data as Map)['include_extra_phones'], isTrue);
      expect(find.text('Запустить безопасную рассылку (3 адр.)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wa_launch_campaign_btn')));
      await tester.pumpAndSettle();

      expect(lastCreatedCampaign, isNotNull);
      expect(lastCreatedCampaign!['campaign_purpose'], 'collect_dossier');
      expect(lastCreatedCampaign!['include_extra_phones'], isTrue);
      expect((lastCreatedCampaign!['collect_fields'] as List), isNotEmpty);

      // 4. Переходим во вкладку «Диалоги» -> открываем диалог сбора досье -> видим зелёный баннер «Автозаполнено ботом в досье»
      await tester.tap(find.text('Диалоги'));
      await tester.pumpAndSettle();
      expect(find.text('Собирает досье'), findsOneWidget);
      await tester.tap(find.byKey(const Key('wa_dialog_601')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_collected_dossier_banner')), findsOneWidget);
      expect(find.byKey(const Key('wa_open_dossier_btn')), findsOneWidget);
    },
  );

  testWidgets(
    'WhatsappBroadcastScreen: групповые чаты 24/7 (синхронизация, мониторинг, правила и журнал инцидентов)',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      bool monitoringEnabled = false;
      bool pulseHourlyEnabled = false;
      String rulesText = 'Уважаемые участники! Только вопросы ЖКХ.';
      bool synced = false;
      Map<String, dynamic>? lastPatchedGroup;

      Map<String, dynamic> buildGroupJson() => {
            'id': 10,
            'group_jid': '120363000111222@g.us',
            'subject': 'Чат дома ул. Ленина 15',
            'participants_count': 84,
            'monitoring_enabled': monitoringEnabled,
            'pulse_hourly_enabled': pulseHourlyEnabled,
            'pulse_hourly_status': !monitoringEnabled
                ? 'monitoring_off'
                : pulseHourlyEnabled ? 'collecting' : 'off',
            'pulse_hourly_pending_count': pulseHourlyEnabled ? 2 : 0,
            if (pulseHourlyEnabled) 'pulse_hourly_next_at': '2026-12-10T12:05:00Z',
            if (pulseHourlyEnabled) 'pulse_recent_decisions': [
              for (final (minute, outcome, reason) in [
                (1, 'replied', 'Устаревшее решение'),
                (3, 'skipped', 'Оператор уже ответил'),
                (2, 'pending', 'Вопрос в очереди'),
                (4, 'failed', 'Очередь Chromium занята'),
                (5, 'replied', 'Отправлена справка'),
                (6, 'replied', 'Прямой ответ на упоминание'),
              ])
                {
                  'at': '2026-12-10T12:0$minute:00Z',
                  'outcome': outcome,
                  'reason': reason,
                },
            ],
            'auto_create_incidents': true,
            'spam_moderation_enabled': true,
            'group_rules_text': rulesText,
            'has_custom_rules': true,
            'spam_cooldown_minutes': 10,
            'auto_create_timeout_minutes': 15,
            'saved_location_id': 5,
            'saved_location_name': 'ул. Ленина, 15',
            'messages_count': 12,
            'incidents_created_count': 1,
            'spam_warnings_count': 2,
            'active_sessions_count': 0,
          };

      final adapter = _StubAdapter((opts) {
        if (opts.path.contains('/whatsapp/session/status')) {
          return {'org_id': '1', 'status': 'ready', 'phone_number': '+79001112233'};
        }
        if (opts.path.contains('/boiler-houses/')) return const [];
        if (opts.path.contains('/locations/')) {
          return [
            {'id': 5, 'name': 'ул. Ленина, 15'},
          ];
        }
        if (opts.path.contains('/whatsapp/recipients')) {
          return {'items': const [], 'total': 0};
        }
        if (opts.path.contains('/whatsapp/campaigns')) {
          return {'items': const [], 'total': 0};
        }
        if (opts.path.contains('/whatsapp/bot/settings')) {
          return {
            'bot_enabled': true,
            'total_dialogs': 0,
            'needs_operator_count': 0,
            'owner_phones_pending_count': 0,
            'bot_active_count': 0,
            'total_unread_count': 0,
            'total_groups_count': synced ? 1 : 0,
            'monitored_groups_count': (synced && monitoringEnabled) ? 1 : 0,
            'group_incidents_count': synced ? 1 : 0,
            'group_spam_warnings_count': synced ? 2 : 0,
          };
        }
        if (opts.path.contains('/whatsapp/dialogs')) {
          return {
            'items': const [],
            'total': 0,
            'summary': {'bot_enabled': true},
          };
        }
        if (opts.path.endsWith('/whatsapp/groups/sync')) {
          synced = true;
          return {
            'items': [buildGroupJson()],
            'total': 1,
            'monitored_count': monitoringEnabled ? 1 : 0,
            'total_incidents_created': 1,
            'total_spam_warnings': 2,
            'synced_count': 1,
            'created_count': 1,
            'default_rules_text': rulesText,
          };
        }
        if (opts.path.endsWith('/whatsapp/groups/10/messages')) {
          return {
            'group': buildGroupJson(),
            'sessions': [
              {
                'id': 1,
                'group_chat_id': 10,
                'sender_name': 'Магомед',
                'sender_phone_display': '+7 (928) 123-45-67',
                'status': 'created',
                'category': 'heating',
                'category_label': 'Отопление',
                'severity': 'high',
                'severity_label': 'Высокий',
                'extracted_summary': 'Нет отопления — ул. Ленина, 15 (подъезд 2, кв. 45)',
                'incident_id': 42,
              },
            ],
            'messages': [
              {
                'id': 101,
                'group_chat_id': 10,
                'direction': 'in',
                'sender_type': 'resident',
                'sender_name': 'Магомед',
                'text': 'Нет отопления во 2 подъезде!',
                'classification': 'jkh_complaint',
                'delivery_status': 'received',
              },
              {
                'id': 102,
                'group_chat_id': 10,
                'direction': 'out',
                'sender_type': 'bot',
                'text': 'Инцидент №42 зарегистрирован',
                'classification': 'incident_created',
                'incident_id': 42,
                'delivery_status': 'sent',
              },
              for (final (id, classification) in [
                (103, 'pulse_pending'),
                (104, 'pulse_included'),
                (105, 'pulse_skipped'),
                (106, 'pulse_hourly'),
              ])
                {
                  'id': id,
                  'group_chat_id': 10,
                  'direction': id == 106 ? 'out' : 'in',
                  'sender_type': id == 106 ? 'bot' : 'resident',
                  'text': 'Сообщение $id',
                  'classification': classification,
                  'created_at': '2026-12-10T12:05:00Z',
                },
            ],
          };
        }
        if (opts.path.endsWith('/whatsapp/groups/10') && opts.method == 'PATCH') {
          final body = Map<String, dynamic>.from(opts.data as Map);
          lastPatchedGroup = body;
          if (body.containsKey('monitoring_enabled')) {
            monitoringEnabled = body['monitoring_enabled'] == true;
          }
          if (body.containsKey('pulse_hourly_enabled')) {
            pulseHourlyEnabled = body['pulse_hourly_enabled'] == true;
          }
          if (body.containsKey('group_rules_text')) {
            rulesText = (body['group_rules_text'] ?? '').toString();
          }
          return buildGroupJson();
        }
        if (opts.path.endsWith('/whatsapp/groups')) {
          return {
            'items': synced ? [buildGroupJson()] : const [],
            'total': synced ? 1 : 0,
            'monitored_count': (synced && monitoringEnabled) ? 1 : 0,
            'total_incidents_created': synced ? 1 : 0,
            'total_spam_warnings': synced ? 2 : 0,
            'default_rules_text': rulesText,
          };
        }
        return const {};
      });

      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Переходим во вкладку «Диалоги» -> видим карточку групп 24/7 без overflow на 390px
      await tester.tap(find.text('Диалоги'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_groups_card')), findsOneWidget);

      // 2. Нажимаем «Найти группы в WA» -> появляется группа «Чат дома ул. Ленина 15»
      await tester.ensureVisible(find.byKey(const Key('wa_groups_sync_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_groups_sync_btn')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('wa_group_row_10')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_group_row_10')), findsOneWidget);
      expect(find.text('Чат дома ул. Ленина 15'), findsOneWidget);
      expect(find.text('Pulse AI · Мониторинг выключен'), findsOneWidget);
      expect(find.textContaining('Настройте каждую группу отдельно'), findsOneWidget);
      final pulseSwitch = find.byKey(const Key('wa_group_pulse_switch_10'));
      expect(tester.widget<SwitchListTile>(pulseSwitch).onChanged, isNull);

      // 3. Включаем тумблер мониторинга 24/7
      await tester.ensureVisible(find.byKey(const Key('wa_group_monitor_switch_10')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_group_monitor_switch_10')));
      await tester.pumpAndSettle();
      expect(monitoringEnabled, isTrue);
      expect(lastPatchedGroup, isNot(contains('pulse_hourly_enabled')));
      expect(find.text('Pulse AI · Выключен'), findsOneWidget);

      // 4. Открываем «Настройки» группы, обновляем текст правил и сохраняем
      await tester.ensureVisible(find.byKey(const Key('wa_group_settings_btn_10')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_group_settings_btn_10')));
      await tester.pumpAndSettle();
      expect(find.descendant(
        of: find.byType(WhatsappGroupSettingsSheet),
        matching: find.text('Pulse AI · Выключен'),
      ), findsOneWidget);
      expect(find.textContaining('сразу ответит встроенный бот'), findsOneWidget);
      await tester.tap(find.byKey(const Key('wa_group_sheet_pulse_switch')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Группа «Чат дома ул. Ленина 15»'), findsOneWidget);
      expect(find.textContaining('Pulse AI передаёт во внешний сервис сообщения с условными номерами'), findsOneWidget);
      expect(find.textContaining(RegExp('Google|Chromium')), findsNothing);
      expect(find.textContaining('без имён и телефонов'), findsOneWidget);
      expect(find.textContaining('Маскировка может пропустить'), findsOneWidget);
      expect(find.textContaining('заменяет номера на @упоминания в WhatsApp'), findsOneWidget);
      expect(find.textContaining('могут увидеть телефоны друг друга'), findsOneWidget);
      expect(find.textContaining('неподтверждённым адресатом'), findsOneWidget);
      expect(find.textContaining('пропускаются'), findsOneWidget);
      expect(find.textContaining('автоматически публикует один общий ответ'), findsOneWidget);
      expect(find.textContaining('Нужно разрешение на передачу переписки'), findsOneWidget);
      expect(find.textContaining('Модерация, инциденты и срочные'), findsOneWidget);
      await tester.tap(find.byKey(const Key('wa_group_pulse_confirm')));
      await tester.pumpAndSettle();
      expect(pulseHourlyEnabled, isFalse);
      expect(find.textContaining('напишите «Пульс, …»'), findsOneWidget);
      expect(find.textContaining('На прямые вопросы бот отвечает сразу'), findsOneWidget);
      expect(find.textContaining('один ответ с @упоминаниями'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('wa_group_sheet_rules_input')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('wa_group_sheet_rules_input')),
        'В чате строго без продаж и спама.',
      );
      await tester.ensureVisible(find.byKey(const Key('wa_group_save_settings_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_group_save_settings_btn')));
      await tester.pumpAndSettle();
      expect(lastPatchedGroup?['group_rules_text'], 'В чате строго без продаж и спама.');
      expect(lastPatchedGroup?['pulse_hourly_enabled'], isTrue);
      expect(find.text('Pulse AI · Работает · сбор сообщений за час'), findsOneWidget);
      expect(find.text('Последние решения бота'), findsOneWidget);
      expect(find.textContaining('Устаревшее решение'), findsNothing);
      expect(find.textContaining('Ответил — Прямой ответ на упоминание'), findsOneWidget);
      expect(find.textContaining('Пропустил — Оператор уже ответил'), findsOneWidget);
      expect(find.textContaining('В работе — Вопрос в очереди'), findsOneWidget);
      expect(find.textContaining('Ошибка — Очередь Pulse AI занята'), findsOneWidget);
      expect(find.text('Ожидают обработки: 2'), findsOneWidget);
      expect(find.textContaining('Следующая проверка:'), findsOneWidget);
      expect(lastPatchedGroup!.keys.where((k) => k.startsWith('pulse_')),
          ['pulse_hourly_enabled']);

      // 5. Открываем «Журнал 24/7» и проверяем отображение созданного инцидента #42 и ленты
      await tester.ensureVisible(find.byKey(const Key('wa_group_log_btn_10')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_group_log_btn_10')));
      await tester.pumpAndSettle();
      expect(find.descendant(
        of: find.byType(WhatsappGroupActivitySheet),
        matching: find.text('Ожидают обработки: 2'),
      ), findsOneWidget);
      expect(find.text('Инцидент #42'), findsWidgets);
      expect(find.text('Нет отопления во 2 подъезде!'), findsOneWidget);
      await tester.drag(find.text('Нет отопления во 2 подъезде!'), const Offset(0, -340));
      await tester.pumpAndSettle();
      expect(find.text('Ожидает ответа за час'), findsOneWidget);
      expect(find.text('Учтено в ответе за час'), findsOneWidget);
      expect(find.text('Пропущено Pulse AI'), findsOneWidget);
      expect(find.text('Pulse AI за час'), findsOneWidget);

      // 6. Быстрое отключение мониторинга сбрасывает согласие для этой группы.
      await tester.tap(find.byIcon(Icons.close_rounded).hitTestable().last);
      await tester.pumpAndSettle();
      final monitor = find.byKey(const Key('wa_group_monitor_switch_10'));
      await tester.ensureVisible(monitor);
      await tester.pumpAndSettle();
      await tester.tap(monitor);
      await tester.pumpAndSettle();
      expect(lastPatchedGroup?['monitoring_enabled'], isFalse);
      expect(lastPatchedGroup?['pulse_hourly_enabled'], isFalse);
      await tester.tap(monitor);
      await tester.pumpAndSettle();
      expect(monitoringEnabled, isTrue);
      expect(pulseHourlyEnabled, isFalse);
      expect(lastPatchedGroup, isNot(contains('pulse_hourly_enabled')));

      // Управление с карточки меняет только Pulse AI конкретной группы.
      await tester.ensureVisible(pulseSwitch);
      await tester.pumpAndSettle();
      await tester.tap(pulseSwitch);
      await tester.pumpAndSettle();
      expect(pulseHourlyEnabled, isFalse);
      await tester.tap(find.byKey(const Key('wa_group_pulse_confirm')));
      await tester.pumpAndSettle();
      expect(lastPatchedGroup, {'pulse_hourly_enabled': true});
      expect(monitoringEnabled, isTrue);
    },
  );

  testWidgets('WhatsApp Pulse AI — причины паузы и этапы почасового ответа', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final (code, label) in [
      ('worker_off', 'Служба ответов остановлена'),
      ('dry_run', 'Тестовый режим без отправки'),
      ('bot_paused', 'Бот на паузе'),
      ('no_access', 'Нет прав'),
      ('browser_off', 'Недоступен'),
      ('due', 'Час завершён, ожидается обработка'),
      ('processing', 'Подготовка ответа'),
      ('queued', 'Ответ в очереди на отправку'),
      ('sending', 'Отправка ответа'),
      ('failed', 'Последняя ошибка'),
      ('sent', 'Ответ отправлен в группу'),
      ('empty', 'Работает · за час нет новых вопросов'),
      ('future_code', 'Статус неизвестен'),
    ]) {
      final group = WhatsappGroupChatItem.fromJson({
        'id': 42,
        'monitoring_enabled': true,
        'pulse_hourly_enabled': true,
        'pulse_hourly_status': code,
        'pulse_hourly_status_text': 'Пояснение сервера для этой группы',
        'pulse_hourly_error': 'Пояснение сервера для этой группы',
        'pulse_hourly_next_at': 'invalid',
        'pulse_hourly_last_at': DateTime(2026, 12, 31, 23, 55).toUtc().toIso8601String(),
      });
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: WhatsappGroupPulseStatus(group: group)),
      ));
      expect(find.text('Pulse AI · $label'), findsOneWidget);
      expect(find.text('Пояснение сервера для этой группы'), findsOneWidget);
      expect(find.text('Последний ответ подготовлен 31.12 23:55'), findsOneWidget);
      expect(find.textContaining('Следующая проверка:'), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('WhatsApp отображает старые статусы поиска как Pulse AI', (tester) async {
    final group = WhatsappGroupChatItem.fromJson({
      'id': 42,
      'monitoring_enabled': true,
      'pulse_hourly_enabled': false,
      'pulse_hourly_automatic': true,
      'pulse_hourly_status': 'browser_off',
      'pulse_hourly_status_text': 'Chromium недоступен. На вопросы отвечает бот.',
      'pulse_hourly_error': 'Браузер Google не настроен.',
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: WhatsappGroupPulseStatus(group: group)),
    ));
    expect(find.text('Авто · ожидает Pulse AI'), findsOneWidget);
    expect(find.text('Pulse AI недоступен. На вопросы отвечает бот.'), findsOneWidget);
    expect(find.text('Pulse AI не настроен.'), findsOneWidget);
    expect(find.textContaining(RegExp('Google|Chromium')), findsNothing);
  });

  testWidgets('WhatsApp Pulse AI — журнал и @номера на экране 320 px', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const group = {'id': 42, 'subject': 'Длинное название тестовой группы дома'};
    const resident = '@12025550101 — Как открыть карту Google?';
    const reply = '@12025550101 — Где именно возникла проблема?\n'
        '@12025550102 — Уточните, когда это произошло.';
    var status = 'queued';
    final adapter = _StubAdapter((options) => {
      'group': group,
      'messages': [
        {
          'id': 1,
          'group_chat_id': 42,
          'direction': 'in',
          'sender_type': 'resident',
          'sender_name': 'Участник с длинным именем для проверки переноса',
          'text': resident,
          'classification': 'pulse_included',
          'created_at': '2026-12-10T12:05:00Z',
        },
        {
          'id': 2,
          'group_chat_id': 42,
          'direction': 'out',
          'sender_type': 'bot',
          'text': reply,
          'classification': 'pulse_hourly',
          'delivery_status': status,
          'created_at': '2026-12-10T13:00:00Z',
          if (status == 'failed') 'error_message': 'Проверьте адресатов',
          if (status == 'superseded') 'error_message': 'Бот поставлен на паузу',
        },
      ],
    });
    final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
      ..httpClientAdapter = adapter;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: MaterialApp(
          home: Scaffold(
            body: WhatsappGroupActivitySheet(
              group: WhatsappGroupChatItem.fromJson(group),
              canSend: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(resident)).textSpan, isNull);
    final text = tester.widget<Text>(find.text(reply)).textSpan! as TextSpan;
    final mentions = text.children!.whereType<TextSpan>().where(
      (span) => span.style?.fontWeight == FontWeight.w700,
    );
    expect(mentions.map((span) => span.text), ['@12025550101', '@12025550102']);
    for (final (value, label) in [
      ('queued', 'В очереди на отправку'),
      ('sending', 'Отправляется…'),
      ('sent', 'Отправлено в группу'),
      ('failed', 'Не отправлено: Проверьте адресатов'),
      ('superseded', 'Отправка отменена'),
      ('unknown', 'Отправка не подтверждена'),
    ]) {
      if (value != status) {
        status = value;
        await tester.tap(find.byTooltip('Обновить'));
        await tester.pumpAndSettle();
      }
      expect(find.text(label), findsOneWidget);
      if (status == 'superseded') {
        expect(find.text('Бот поставлен на паузу'), findsOneWidget);
      }
      if (status != 'sent') expect(find.text('Отправлено в группу'), findsNothing);
      expect(tester.takeException(), isNull);
    }
    expect(adapter.requests, hasLength(6));
    for (final request in adapter.requests) {
      expect(request.method, 'GET');
      expect(request.path, '/whatsapp/groups/42/messages');
    }
  });

  for (final (label, enabled, automatic) in [
    ('старый сервер', null, false),
    ('отмена согласия', false, false),
    ('сброс при остановке мониторинга', true, false),
    ('автоматический режим сохраняется при включении мониторинга', false, true),
  ]) {
    testWidgets('WhatsApp Pulse AI — $label', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final json = {
        'id': 42,
        'subject': 'Чат дома 42',
        'monitoring_enabled': !automatic,
        'pulse_hourly_enabled': ?enabled,
        if (automatic) 'pulse_hourly_automatic': true,
        if (enabled == true) 'pulse_hourly_error': 'Ответ не подготовлен',
        'updated_at': '2026-12-10T12:05:00Z',
      };
      final adapter = _StubAdapter((options) => json);
      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = adapter;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: WhatsappGroupSettingsSheet(
                group: WhatsappGroupChatItem.fromJson(json),
                locations: const [],
                defaultRulesText: '',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final pulse = find.byKey(const Key('wa_group_sheet_pulse_switch'));
      final monitor = find.byKey(const Key('wa_group_sheet_monitoring_switch'));
      if (enabled == null) {
        expect(pulse, findsNothing);
      } else if (automatic) {
        expect(tester.widget<SwitchListTile>(pulse).onChanged, isNull);
        await tester.tap(monitor);
        await tester.pumpAndSettle();
        expect(find.textContaining('когда бот включён и доступен Pulse AI'), findsOneWidget);
        expect(find.byKey(const Key('wa_group_monitor_only')), findsOneWidget);
        await tester.tap(find.byKey(const Key('wa_group_pulse_confirm')));
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(pulse).value, isFalse);
      } else {
        expect(tester.widget<SwitchListTile>(pulse).value, enabled);
        if (enabled) {
          expect(find.text('Ответ не подготовлен'), findsOneWidget);
          await tester.tap(monitor);
          await tester.pumpAndSettle();
          expect(tester.widget<SwitchListTile>(pulse).onChanged, isNull);
          expect(tester.widget<SwitchListTile>(pulse).value, isFalse);
          await tester.tap(monitor);
        } else {
          await tester.tap(pulse);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Отмена'));
        }
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(pulse).value, isFalse);
      }
      expect(adapter.requests, isEmpty);
      final save = find.byKey(const Key('wa_group_save_settings_btn'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      final request = adapter.requests.single;
      expect(request.method, 'PATCH');
      expect(request.path, '/whatsapp/groups/42');
      expect(request.headers['If-Unmodified-Since'], json['updated_at']);
      final data = request.data as Map;
      expect(data['monitoring_enabled'], isTrue);
      expect(data.containsKey('pulse_hourly_error'), isFalse);
      expect(data.containsKey('pulse_hourly_automatic'), isFalse);
      if (enabled == true) {
        expect(data['pulse_hourly_enabled'], isFalse);
      } else {
        expect(data.containsKey('pulse_hourly_enabled'), isFalse);
      }
    });
  }

  testWidgets(
    'WhatsappGroup UI: предупреждение announceOnly, дубликаты домов, ошибка доставки в журнале и кнопка повтора при waiting_replies',
    (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      bool retryCalled = false;

      final adapter = _StubAdapter((opts) {
        if (opts.path.contains('/whatsapp/session/status')) {
          return {'org_id': '1', 'status': 'ready', 'phone_number': '+79001112233'};
        }
        if (opts.path.contains('/boiler-houses/')) return const [];
        if (opts.path.contains('/locations/')) {
          // Намеренные дубликаты id=7 для проверки защиты DropdownButtonFormField
          return [
            {'id': 7, 'name': 'ул. Красноярская, д. 27'},
            {'id': 7, 'name': 'ул. Красноярская, д. 27'},
          ];
        }
        if (opts.path.contains('/whatsapp/recipients')) {
          return {
            'items': const [],
            'total': 0,
            'with_phone_count': 0,
            'debtors_count': 0,
            'total_debt': 0.0,
          };
        }
        if (opts.path.contains('/whatsapp/campaigns/77/retry-failed')) {
          retryCalled = true;
          return {
            'id': 77,
            'title': 'Осенняя рассылка',
            'message_template': 'Тест',
            'status': 'queued',
            'send_mode': 'two_step',
            'total_count': 5,
            'sent_count': 3,
            'failed_count': 0,
            'skipped_count': 0,
            'pending_count': 2,
          };
        }
        if (opts.path.contains('/whatsapp/campaigns')) {
          return {
            'items': [
              {
                'id': 77,
                'title': 'Осенняя рассылка',
                'message_template': 'Тест',
                'status': 'waiting_replies',
                'send_mode': 'two_step',
                'total_count': 5,
                'sent_count': 3,
                'failed_count': 1,
                'skipped_count': 0,
                'pending_count': 1,
              },
            ],
            'total': 1,
          };
        }
        if (opts.path.contains('/whatsapp/bot/settings')) {
          return {'bot_enabled': true, 'bot_auto_replies_today': 0};
        }
        if (opts.path.contains('/whatsapp/dialogs')) {
          return {
            'items': const [],
            'total': 0,
            'summary': {
              'bot_enabled': true,
              'monitored_groups_count': 1,
              'group_incidents_count': 0,
              'group_spam_warnings_count': 0,
            },
          };
        }
        if (opts.path.endsWith('/whatsapp/groups/20/messages')) {
          return {
            'group': {
              'id': 20,
              'group_jid': '79281112233-1700@g.us',
              'subject': 'Чат Красноярская (только админы)',
              'participants_count': 50,
              'announce_only': true,
              'monitoring_enabled': true,
              'active_sessions_count': 1,
              'saved_location_id': 7,
              'saved_location_name': 'ул. Красноярская, д. 27',
            },
            'sessions': const [],
            'messages': [
              {
                'id': 501,
                'group_chat_id': 20,
                'direction': 'out',
                'sender_type': 'bot',
                'text': 'Уточните номер подъезда, пожалуйста.',
                'classification': 'clarification_ask',
                'delivery_status': 'failed',
                'error_message': 'Писать в группу могут только администраторы.',
                'created_at': '2026-12-12T12:00:00+00:00',
              },
            ],
          };
        }
        if (opts.path.endsWith('/whatsapp/groups')) {
          return {
            'items': [
              {
                'id': 20,
                'group_jid': '79281112233-1700@g.us',
                'subject': 'Чат Красноярская (только админы)',
                'participants_count': 50,
                'announce_only': true,
                'monitoring_enabled': true,
                'active_sessions_count': 1,
                'saved_location_id': 7,
                'saved_location_name': 'ул. Красноярская, д. 27',
              },
            ],
            'total': 1,
            'monitored_count': 1,
            'total_incidents_created': 0,
            'total_spam_warnings': 0,
            'default_rules_text': 'Без спама',
          };
        }
        return const {};
      });

      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Вкладка «Рассылки»: кнопка «Повторить ошибки» доступна даже при status=waiting_replies!
      await tester.tap(find.textContaining('Рассылки'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_retry_campaign_77')), findsOneWidget);
      await tester.tap(find.byKey(const Key('wa_retry_campaign_77')));
      await tester.pumpAndSettle();
      expect(retryCalled, isTrue);

      // 2. Вкладка «Диалоги»: раскрываем группы -> видим бейджи «Только админы» и «Уточнений: 1»
      await tester.tap(find.text('Диалоги'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('wa_groups_card')));
      await tester.pumpAndSettle();
      if (find.byIcon(Icons.expand_more_rounded).evaluate().isNotEmpty) {
        await tester.tap(find.byIcon(Icons.expand_more_rounded).first);
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(find.byKey(const Key('wa_group_row_20')));
      await tester.pumpAndSettle();
      expect(find.text('Только админы'), findsOneWidget);
      expect(find.text('Уточнений: 1'), findsOneWidget);

      // 3. Настройки группы не падают на дубликатах домов и показывают оранжевое предупреждение announceOnly
      await tester.ensureVisible(find.byKey(const Key('wa_group_settings_btn_20')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_group_settings_btn_20')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_group_sheet_announce_warning')), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      // 4. Журнал 24/7 показывает красный блок ошибки доставки с текстом error_message
      await tester.ensureVisible(find.byKey(const Key('wa_group_log_btn_20')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_group_log_btn_20')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_group_msg_failed_501')), findsOneWidget);
      expect(
        find.textContaining('Писать в группу могут только администраторы'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Диалоги: группы свёрнуты по умолчанию, тумблер «Только жильцы» включён по умолчанию, сортировка WhatsApp и вкладка «Закрытые»',
    (tester) async {
      tester.view.physicalSize = const Size(430, 1280);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final recordedDialogQueries = <Map<String, dynamic>>[];

      final adapter = _StubAdapter((opts) {
        if (opts.path.contains('/whatsapp/session/status')) {
          return {'org_id': '1', 'status': 'ready', 'phone_number': '+79001112233'};
        }
        if (opts.path.contains('/boiler-houses/')) return const [];
        if (opts.path.contains('/locations/')) return const [];
        if (opts.path.contains('/whatsapp/recipients')) {
          return {
            'items': const [],
            'total': 0,
            'with_phone_count': 0,
            'debtors_count': 0,
            'total_debt': 0.0,
          };
        }
        if (opts.path.contains('/whatsapp/campaigns')) {
          return {'items': const [], 'total': 0};
        }
        if (opts.path.contains('/whatsapp/bot/settings')) {
          return {
            'bot_enabled': true,
            'total_dialogs': 3,
            'active_dialogs_count': 2,
            'closed_dialogs_count': 1,
            'non_residents_count': 1,
            'needs_operator_count': 1,
            'owner_phones_pending_count': 0,
            'bot_active_count': 1,
            'total_unread_count': 1,
            'total_groups_count': 1,
            'monitored_groups_count': 1,
          };
        }
        if (opts.path.contains('/whatsapp/dialogs')) {
          final qp = Map<String, dynamic>.from(opts.queryParameters);
          recordedDialogQueries.add(qp);
          final filter = qp['filter']?.toString() ?? 'active';
          final residentsOnly = qp['residents_only'] == true ||
              qp['residents_only']?.toString() == 'true';

          final allDialogs = <Map<String, dynamic>>[
            // Старый needs_operator — намеренно стоит первым в ответе, чтобы проверить WhatsApp-сортировку
            {
              'id': 901,
              'account_id': 11,
              'phone': '+79281110001',
              'phone_display': '+7 (928) 111-00-01',
              'canonical_phone': '79281110001',
              'contact_name': 'Старый Диалог',
              'account_number': 'A001',
              'state': 'needs_operator',
              'needs_operator': true,
              'bot_paused': true,
              'unread_count': 1,
              'last_message_text': 'Вопрос 2 часа назад',
              'last_message_direction': 'in',
              'last_message_at': '2026-12-13T10:00:00+00:00',
            },
            // Свежий диалог жильца — обязан подняться на самый верх!
            {
              'id': 902,
              'account_id': 12,
              'phone': '+79281110002',
              'phone_display': '+7 (928) 111-00-02',
              'canonical_phone': '79281110002',
              'contact_name': 'Свежий Жилец',
              'account_number': 'A002',
              'state': 'bot_active',
              'needs_operator': false,
              'bot_paused': false,
              'unread_count': 0,
              'last_message_text': 'Только что ответил',
              'last_message_direction': 'in',
              'last_message_at': '2026-12-13T13:55:00+00:00',
            },
            // Уведомлённый и автоматически закрытый жилец — во вкладке «Закрытые»
            {
              'id': 903,
              'account_id': 13,
              'phone': '+79281110003',
              'phone_display': '+7 (928) 111-00-03',
              'canonical_phone': '79281110003',
              'contact_name': 'Уведомлённый Жилец',
              'account_number': 'A003',
              'state': 'closed',
              'needs_operator': false,
              'bot_paused': false,
              'unread_count': 0,
              'last_message_text': 'Хотели сообщить вам о задолженности',
              'last_message_direction': 'out',
              'last_message_at': '2026-12-13T12:30:00+00:00',
            },
            // Посторонний личный контакт (не жилец)
            {
              'id': 904,
              'account_id': null,
              'phone': '+79257650240',
              'phone_display': '+7 (925) 765-02-40',
              'canonical_phone': '79257650240',
              'contact_name': 'Посторонний Контакт',
              'state': 'bot_active',
              'needs_operator': false,
              'bot_paused': true,
              'unread_count': 0,
              'last_message_text': 'Личная переписка',
              'last_message_direction': 'out',
              'last_message_at': '2026-12-13T14:00:00+00:00',
            },
          ];

          final filtered = allDialogs.where((m) {
            if (residentsOnly && m['account_id'] == null) return false;
            if (filter == 'active') return m['state'] != 'closed';
            if (filter == 'closed') return m['state'] == 'closed';
            return true;
          }).toList();

          return {
            'items': filtered,
            'total': filtered.length,
            'summary': {
              'bot_enabled': true,
              'total_dialogs': residentsOnly ? 3 : 4,
              'active_dialogs_count': residentsOnly ? 2 : 3,
              'closed_dialogs_count': 1,
              'non_residents_count': 1,
              'needs_operator_count': 1,
              'owner_phones_pending_count': 0,
              'bot_active_count': 1,
              'total_unread_count': 1,
              'total_groups_count': 1,
              'monitored_groups_count': 1,
            },
          };
        }
        if (opts.path.endsWith('/whatsapp/groups')) {
          return {
            'items': [
              {
                'id': 30,
                'group_jid': '79281110000-1700@g.us',
                'subject': 'Красноярская 27',
                'participants_count': 42,
                'monitoring_enabled': true,
              },
            ],
            'total': 1,
            'monitored_count': 1,
            'total_incidents_created': 0,
            'total_spam_warnings': 0,
          };
        }
        return const {};
      });

      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissionNotifier.new),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Переходим во вкладку «Диалоги»
      await tester.tap(find.textContaining('Диалоги').first);
      await tester.pumpAndSettle();

      // 2. Карточка групповых чатов СВЕРНУТА по умолчанию (строка группы не видна)
      expect(find.byKey(const Key('wa_groups_card')), findsOneWidget);
      expect(find.byKey(const Key('wa_group_row_30')), findsNothing);

      // Разворачиваем группы по клику на шапку -> строка группы появляется
      await tester.tap(find.byKey(const Key('wa_groups_toggle_header')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_group_row_30')), findsOneWidget);

      // Сворачиваем обратно
      await tester.tap(find.byKey(const Key('wa_groups_toggle_header')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_group_row_30')), findsNothing);

      // 3. По умолчанию: filter=active + residents_only=true (посторонний скрыт, закрытый во вкладке «Закрытые»)
      expect(recordedDialogQueries.last['filter'], 'active');
      expect(recordedDialogQueries.last['residents_only'], true);
      await tester.drag(find.byType(ListView).first, const Offset(0, -420));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_dialog_902')), findsOneWidget);
      expect(find.byKey(const Key('wa_dialog_901')), findsOneWidget);
      expect(find.byKey(const Key('wa_dialog_903')), findsNothing);
      expect(find.byKey(const Key('wa_dialog_904')), findsNothing);

      // 4. Сортировка как в WhatsApp: «Свежий Жилец» (902) строго ВЫШЕ «Старый Диалог» (901)
      final yFresh = tester.getTopLeft(find.byKey(const Key('wa_dialog_902'))).dy;
      final yOld = tester.getTopLeft(find.byKey(const Key('wa_dialog_901'))).dy;
      expect(yFresh, lessThan(yOld));

      // 5. Выключаем тумблер «Скрыть всех, кроме жильцов дома» -> появляется посторонний (904) сверху
      await tester.drag(find.byType(ListView).first, const Offset(0, 420));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('wa_dialogs_residents_only_switch')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_dialogs_residents_only_switch')));
      await tester.pumpAndSettle();
      expect(recordedDialogQueries.last['residents_only'], false);
      await tester.drag(find.byType(ListView).first, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_dialog_904')), findsOneWidget);
      expect(find.textContaining('Не жилец'), findsOneWidget);

      // Включаем обратно
      await tester.drag(find.byType(ListView).first, const Offset(0, 300));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_dialogs_residents_only_switch')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_dialog_904')), findsNothing);

      // 6. Переключаемся на вкладку «Закрытые» -> видим уведомлённого жильца (903)
      await tester.ensureVisible(find.byKey(const Key('wa_dialog_filter_closed')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_dialog_filter_closed')));
      await tester.pumpAndSettle();
      expect(recordedDialogQueries.last['filter'], 'closed');
      await tester.drag(find.byType(ListView).first, const Offset(0, -250));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wa_dialog_903')), findsOneWidget);
    },
  );
}
