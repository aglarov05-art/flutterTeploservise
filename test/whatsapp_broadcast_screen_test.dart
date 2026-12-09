import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/whatsapp_broadcast_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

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

void main() {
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
            'total': filtered.length,
            'with_phone_count': filtered.length,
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
      expect(find.byKey(const Key('wa_send_mass_btn')), findsOneWidget);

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
      expect(find.byKey(const Key('wa_send_selected_btn')), findsOneWidget);
      expect(find.text('Отправить в WhatsApp (1)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wa_send_selected_btn')));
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
      expect(
        lastCreatedCampaignPayload!['message_template'].toString(),
        contains('СУДЕБНОГО ПРИКАЗА'),
      );

      // 7. Кнопка «Подтянуть телефоны жильцов» вызывает sync-resident-phones
      await tester.tap(find.byKey(const Key('wa_sync_residents_btn')));
      await tester.pumpAndSettle();
      expect(syncResidentPhonesCalled, isTrue);

      // 8. Настройка прокси прямо из приложения (формат ip:port:login:pass)
      await tester.tap(find.byKey(const Key('wa_proxy_settings_btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('wa_proxy_input')),
        '170.246.55.161:9084:qk3K3Q:p0SwN9',
      );
      await tester.tap(find.byKey(const Key('wa_proxy_test_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('240 мс'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wa_proxy_save_btn')));
      await tester.pumpAndSettle();
      expect(savedProxyStr, '170.246.55.161:9084:qk3K3Q:p0SwN9');
    },
  );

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
}
