import 'dart:async';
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
    final payload = await handler(options);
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

void main() {
  testWidgets(
    'Прямая отправка по совпадению ГИС (адрес + ФИО) без согласия и ответа: '
    'тумблер на экране, бейдж и передача флага в предпросмотр и запуск кампании',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      bool orgDirectEnabled = false;
      Map<String, dynamic>? lastPatchBody;
      Map<String, dynamic>? lastPreviewBody;
      Map<String, dynamic>? lastCreateBody;

      const gisPhone = {
        'id': 77,
        'phone': '+79280001001',
        'phone_display': '+7 (928) 000-10-01',
        'canonical_phone': '79280001001',
        'relation_type': 'gis_owner_match',
        'relation_label': 'ГИС ЖКХ · подтверждено по адресу и ФИО',
        'wa_opted_in': false,
        'wa_unsubscribed': false,
        'gis_owner_match_direct': true,
      };

      final adapter = _StubAdapter((opts) {
        if (opts.path.endsWith('/whatsapp/session/status')) {
          return {'org_id': '1', 'status': 'ready', 'phone_number': '+79280000000'};
        }
        if (opts.path.contains('/boiler-houses/') ||
            opts.path.contains('/locations/')) {
          return const [];
        }
        if (opts.path.endsWith('/whatsapp/campaigns') && opts.method == 'GET') {
          return {'items': const [], 'total': 0};
        }
        if (opts.path.endsWith('/whatsapp/bot/settings') &&
            opts.method == 'GET') {
          return {
            'bot_enabled': true,
            'allow_gis_owner_match_without_consent': orgDirectEnabled,
            'gis_policy_version': orgDirectEnabled ? 1 : 0,
            'updated_at': '2026-12-14T10:00:00Z',
          };
        }
        if (opts.path.endsWith('/whatsapp/bot/settings') &&
            opts.method == 'PATCH') {
          lastPatchBody = Map<String, dynamic>.from(opts.data as Map);
          if (lastPatchBody!['allow_gis_owner_match_without_consent'] is bool) {
            orgDirectEnabled =
                lastPatchBody!['allow_gis_owner_match_without_consent'] as bool;
          }
          return {
            'bot_enabled': true,
            'allow_gis_owner_match_without_consent': orgDirectEnabled,
            'gis_policy_version': orgDirectEnabled ? 1 : 0,
            'updated_at': '2026-12-14T10:01:00Z',
          };
        }
        if (opts.path.endsWith('/whatsapp/recipients')) {
          if (!orgDirectEnabled) {
            return {
              'items': const [],
              'total': 0,
              'with_phone_count': 0,
              'debtors_count': 0,
              'total_debt': 0.0,
              'opted_in_count': 0,
              'gis_owner_match_count': 0,
              'allow_gis_owner_match_without_consent': false,
              'cold_count': 0,
              'unsubscribed_count': 0,
            };
          }
          return {
            'items': [
              {
                'account_id': 10,
                'account_number': '000010',
                'fio': 'Иванов Иван Иванович',
                'address': 'ул. Ленина, д. 12/2, кв. 1',
                'address_with_apt': 'ул. Ленина, д. 12/2, кв. 1',
                'apartment': '1',
                'phone': '+79280001001',
                'phone_display': '+7 (928) 000-10-01',
                'raw_account_phone': null,
                'phone_source': 'extra_phone',
                'has_phone': true,
                'wa_opted_in': false,
                'wa_unsubscribed': false,
                'gis_owner_match_direct': true,
                'phones_count': 1,
                'extra_phones': [gisPhone],
                'debt_amount': 8500.0,
              },
            ],
            'total': 1,
            'with_phone_count': 1,
            'debtors_count': 1,
            'total_debt': 8500.0,
            'opted_in_count': 0,
            'gis_owner_match_count': 1,
            'allow_gis_owner_match_without_consent': true,
            'cold_count': 0,
            'unsubscribed_count': 0,
          };
        }
        if (opts.path.endsWith('/whatsapp/campaigns/preview')) {
          lastPreviewBody = Map<String, dynamic>.from(opts.data as Map);
          final allowDirect =
              lastPreviewBody!['allow_gis_owner_match_without_consent'] as bool? ??
                  orgDirectEnabled;
          return {
            'gis_policy_version': orgDirectEnabled ? 1 : 0,
            'preview_token': 'test-preview',
            'total_recipients': allowDirect ? 1 : 0,
            'active_recipients': allowDirect ? 1 : 0,
            'opted_in_count': 0,
            'gis_owner_match_count': allowDirect ? 1 : 0,
            'allow_gis_owner_match_without_consent': allowDirect,
            'cold_count': 0,
            'unsubscribed_count': 0,
            'debtors_count': allowDirect ? 1 : 0,
            'total_debt': allowDirect ? 8500.0 : 0.0,
            'effective_send_mode': lastPreviewBody!['send_mode'] ?? 'two_step',
            'schedule_estimate': {
              'recipients_count': allowDirect ? 1 : 0,
              'estimated_days': 1,
              'estimated_duration_minutes': 5,
            },
            'samples': allowDirect
                ? [
                    {
                      'account_id': 10,
                      'account_number': '000010',
                      'fio': 'Иванов Иван Иванович',
                      'address': 'ул. Ленина, д. 12/2, кв. 1',
                      'phone': '+79280001001',
                      'phone_display': '+7 (928) 000-10-01',
                      'debt_amount': 8500.0,
                      'wa_opted_in': false,
                      'wa_unsubscribed': false,
                      'gis_owner_match_direct': true,
                      'greeting_message': null,
                      'rendered_message': 'Здравствуйте! Долг 8500 руб.',
                    },
                  ]
                : const [],
          };
        }
        if (opts.path.endsWith('/whatsapp/campaigns') &&
            opts.method == 'POST') {
          lastCreateBody = Map<String, dynamic>.from(opts.data as Map);
          return {
            'id': 99,
            'title': lastCreateBody!['title'],
            'status': 'queued',
            'send_mode': lastCreateBody!['send_mode'] ?? 'two_step',
            'total_count': 1,
          };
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

      // По умолчанию тумблер выключен, список пустой
      final mainSwitch = find.byKey(const Key('wa_gis_owner_match_direct_switch'));
      expect(mainSwitch, findsOneWidget);
      expect(find.text('ГИС · адрес и ФИО'), findsNothing);

      // Включаем тумблер прямой отправки по совпадению ГИС
      await tester.tap(mainSwitch);
      await tester.pumpAndSettle();
      expect(lastPatchBody, isNull);
      expect(find.textContaining('для всей организации?'), findsOneWidget);
      expect(find.textContaining('даже если позже её снова включить'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(lastPatchBody, isNull);
      await tester.tap(mainSwitch);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_confirm_gis_policy')));
      await tester.pumpAndSettle();

      expect(lastPatchBody?['expected_gis_policy_version'], 0);
      final patch = adapter.requests.singleWhere((r) => r.method == 'PATCH');
      expect(patch.headers.containsKey('If-Unmodified-Since'), isFalse);
      expect(
        lastPatchBody?['allow_gis_owner_match_without_consent'],
        isTrue,
      );
      expect(find.text('ГИС · адрес и ФИО'), findsOneWidget);
      expect(find.text('доп. номер из ГИС ЖКХ'), findsOneWidget);

      // Открываем композер рассылки
      final launchMassBtn = find.byKey(const Key('wa_send_safe_btn'));
      expect(launchMassBtn, findsOneWidget);
      await tester.tap(launchMassBtn);
      await tester.pumpAndSettle();

      // В композере тумблер унаследован (true), предпросмотр показывает счётчик ГИС
      final composerList = find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byType(ListView),
      );
      final composerSwitch = find.byKey(const Key('wa_allow_gis_direct_switch'));
      await tester.dragUntilVisible(
        composerSwitch,
        composerList,
        const Offset(0, -350),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(composerSwitch).value,
        isTrue,
      );
      expect(lastPreviewBody?['expected_gis_policy_version'], 1);
      expect(lastPreviewBody?['allow_gis_owner_match_without_consent'], isNull);
      await tester.ensureVisible(composerSwitch);
      await tester.pumpAndSettle();
      await tester.tap(composerSwitch);
      await tester.pumpAndSettle();
      expect(lastPreviewBody?['allow_gis_owner_match_without_consent'], isFalse);
      expect(find.text('Нет получателей для отправки'), findsOneWidget);
      await tester.tap(composerSwitch);
      await tester.pumpAndSettle();
      expect(
        lastPreviewBody?['allow_gis_owner_match_without_consent'],
        isTrue,
      );
      await tester.dragUntilVisible(
        find.textContaining('По ГИС (адрес+ФИО): 1'),
        composerList,
        const Offset(0, -350),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('По ГИС (адрес+ФИО): 1'), findsOneWidget);
      await tester.dragUntilVisible(
        find.textContaining(
          'Совпадение ГИС (адрес + ФИО) — уйдёт сразу основное сообщение без согласия и ответа:',
        ),
        composerList,
        const Offset(0, -350),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Совпадение ГИС (адрес + ФИО) — уйдёт сразу основное сообщение без согласия и ответа:',
        ),
        findsOneWidget,
      );

      // Запускаем кампанию и проверяем передачу флага на backend
      final submitBtn = find.byKey(const Key('wa_launch_campaign_btn'));
      expect(submitBtn, findsOneWidget);
      await tester.tap(submitBtn);
      await tester.pumpAndSettle();

      expect(lastCreateBody?['expected_gis_policy_version'], 1);
      expect(lastCreateBody?['preview_token'], 'test-preview');
      for (final entry in lastPreviewBody!.entries) {
        if (entry.key == 'sample_limit') continue;
        expect(lastCreateBody?[entry.key], entry.value, reason: entry.key);
      }
      expect(
        lastCreateBody?['allow_gis_owner_match_without_consent'],
        isTrue,
      );
    },
  );
}
