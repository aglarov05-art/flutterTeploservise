import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/whatsapp_broadcast_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

import 'offline/fake_adapter.dart';

const _direct = 'allow_gis_owner_match_without_consent';
const _expected = 'expected_gis_policy_version';
const _policyVersion = 'gis_policy_version';
const _root = '/api/v1/whatsapp';
const _policy = Key('wa_gis_owner_match_direct_switch');
const _override = Key('wa_allow_gis_direct_switch');
const _launch = Key('wa_launch_campaign_btn');
const _refresh = Key('wa_refresh_preview');

class _Rights extends PermissionStateNotifier {
  final bool admin;
  final bool create;
  _Rights(this.admin, this.create);

  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isAdmin: admin,
    isLoaded: true,
    permissions: {
      PermissionKey.announcementRead: true,
      PermissionKey.announcementCreate: create,
    },
  );
}

// Только подставные ответы. Проверяются настоящие запросы сервиса и состояние UI.
class _Server {
  bool direct = true;
  int version = 4;
  bool missingToken = false;
  bool failPreview = false;
  bool rejectLaunch = false;
  Completer<void>? delayNextPreview;
  Completer<void>? delayNextSettings;
  final previews = <Map<String, dynamic>>[];
  final launches = <Map<String, dynamic>>[];
  final patches = <Map<String, dynamic>>[];
  final adapter = FakeAdapter();
  late final Dio dio;

  Map<String, dynamic> get settings => {
    _direct: direct,
    _policyVersion: version,
    'updated_at': '2026-01-01T10:00:0${version}Z',
  };
  static const conflict = FakeReply(409, {
    'detail': 'Изменилась настройка организации.',
  });

  _Server() {
    dio = fakeDio(adapter);
    dio.interceptors.add(
      InterceptorsWrapper(
        onResponse: (response, handler) async {
          if (response.requestOptions.method == 'GET' &&
              response.requestOptions.path.endsWith('/bot/settings')) {
            final waiting = delayNextSettings;
            delayNextSettings = null;
            if (waiting != null) await waiting.future;
          }
          if (response.requestOptions.path.endsWith('/preview')) {
            final waiting = delayNextPreview;
            delayNextPreview = null;
            if (waiting != null) await waiting.future;
          }
          handler.next(response);
        },
      ),
    );
    adapter.on(
      'GET',
      '$_root/session/status',
      (_) => const FakeReply(200, {'org_id': '1', 'status': 'ready'}),
    );
    adapter.on(
      'GET',
      '$_root/campaigns',
      (_) => const FakeReply(200, {'items': [], 'total': 0}),
    );
    adapter.on('GET', '$_root/bot/settings', (_) => FakeReply(200, settings));
    adapter.on('PATCH', '$_root/bot/settings', (req) {
      final body = Map<String, dynamic>.from(req.data as Map);
      patches.add(body);
      if (body[_expected] != version) return conflict;
      direct = body[_direct] as bool;
      version++;
      return FakeReply(200, settings);
    });
    adapter.on(
      'GET',
      '$_root/recipients',
      (_) => FakeReply(200, {
        ...settings,
        'total': 1,
        'with_phone_count': 1,
        'opted_in_count': 1,
        'gis_owner_match_count': direct ? 1 : 0,
        'items': const [
          {
            'account_id': 1,
            'has_phone': true,
            'phone': '+70000000001',
            'wa_opted_in': true,
          },
        ],
      }),
    );
    adapter.on(
      'GET',
      '$_root/monthly-report',
      (_) => const FakeReply(200, {
        'month': '2026-01',
        'month_label': 'Январь 2026',
        'summary': {'total_with_phone': 1, 'not_sent_count': 1},
        'not_sent_account_ids': [1],
        'items': [
          {'account_id': 1, 'month_status': 'not_sent'},
        ],
      }),
    );
    adapter.on('POST', '$_root/campaigns/preview', (req) {
      final body = Map<String, dynamic>.from(req.data as Map);
      previews.add(body);
      if (failPreview) {
        return const FakeReply(503, {'detail': 'Нет актуального списка'});
      }
      if (body[_expected] != version) return conflict;
      final enabled = body[_direct] as bool? ?? direct;
      final gis = enabled && body['include_extra_phones'] == true;
      return FakeReply(200, {
        _policyVersion: version,
        _direct: enabled,
        if (!missingToken) 'preview_token': 'preview-${previews.length}',
        'total_recipients': gis ? 3 : 2,
        'active_recipients': gis ? 2 : 1,
        'gis_owner_match_count': gis ? 1 : 0,
        'opted_in_count': 1,
        'unsubscribed_count': 1,
        'samples': [
          if (gis)
            {
              'account_id': 1,
              'phone': '+70000000002',
              'gis_owner_match_direct': true,
              'wa_opted_in': false,
              'rendered_message': 'Проверочный текст ГИС',
              if (body['force_greeting'] == true)
                'greeting_message': 'Проверочное приветствие',
            },
          // Для совместимости с версиями, где samples включали отписки.
          {
            'account_id': 1,
            'wa_unsubscribed': true,
            'gis_owner_match_direct': true,
            'rendered_message': 'Ложное обещание отправки',
          },
        ],
      });
    });
    adapter.on('POST', '$_root/campaigns', (req) {
      final body = Map<String, dynamic>.from(req.data as Map);
      launches.add(body);
      if (body[_expected] != version || rejectLaunch) return conflict;
      return const FakeReply(200, {
        'id': 1,
        'status': 'queued',
        'title': 'Тест',
      });
    });
  }

  Future<void> open(
    WidgetTester tester, {
    bool admin = true,
    bool create = true,
    double width = 1280,
  }) async {
    tester.view.physicalSize = Size(width, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => dio.close(force: true));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          permissionStateProvider.overrideWith(() => _Rights(admin, create)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const WhatsappBroadcastScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> compose(WidgetTester tester, {bool monthly = false}) async {
    if (monthly) {
      await tester.tap(find.text('По месяцам'));
      await tester.pumpAndSettle();
    }
    final start = find.byKey(
      Key(monthly ? 'wa_monthly_send_missing_btn' : 'wa_send_safe_btn'),
    );
    await tester.ensureVisible(start);
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(previews, isNotEmpty);
  }
}

Future<void> _show(WidgetTester tester, Finder field) async {
  final list = find.descendant(
    of: find.byType(DraggableScrollableSheet),
    matching: find.byType(ListView),
  );
  final controller = tester.widget<ListView>(list).controller!;
  for (var i = 0; field.evaluate().isEmpty && i < 30; i++) {
    controller.jumpTo(
      (controller.offset + 310).clamp(0.0, controller.position.maxScrollExtent),
    );
    await tester.pump();
  }
  expect(field, findsOneWidget);
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
}

bool _canLaunch(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(_launch)).onPressed != null;

void main() {
  for (final rights in [(false, true), (true, false)]) {
    testWidgets('Общая настройка недоступна без обоих прав $rights', (
      tester,
    ) async {
      final server = _Server();
      await server.open(tester, admin: rights.$1, create: rights.$2);
      final chip = find.byKey(_policy);
      if (chip.evaluate().isNotEmpty) {
        expect(tester.widget<FilterChip>(chip).onSelected, isNull);
      }
      if (rights.$2) {
        await server.compose(tester);
        await _show(tester, find.byKey(_override));
        await tester.tap(find.byKey(_override));
        await tester.pumpAndSettle();
        expect(server.previews.last[_direct], isFalse);
        expect(_canLaunch(tester), isTrue);
      }
      expect(server.patches, isEmpty);
    });
  }

  testWidgets('Конкурирующая настройка администратора не перезаписывается', (
    tester,
  ) async {
    final server = _Server();
    await server.open(tester);
    await tester.tap(find.byKey(_policy));
    await tester.pumpAndSettle();
    server.direct = false;
    server.version++;
    await tester.tap(find.byKey(const Key('wa_confirm_gis_policy')));
    await tester.pumpAndSettle();
    expect(server.patches.single[_expected], 4);
    expect(server.version, 5);
    expect(tester.widget<FilterChip>(find.byKey(_policy)).selected, isFalse);
    expect(server.launches, isEmpty);
  });

  testWidgets(
    'Месячная доотправка наследует версию и активные номера организации',
    (tester) async {
      final server = _Server();
      await server.open(tester);
      await server.compose(tester, monthly: true);
      expect(server.previews.single['account_ids'], [1]);
      expect(server.previews.single[_expected], 4);
      expect(server.previews.single.containsKey(_direct), isFalse);
      expect(find.text('Запустить рассылку (2 адр.)'), findsOneWidget);
      expect(
        find.textContaining('Номеров ГИС без согласия в рассылке — 1'),
        findsOneWidget,
      );
      await _show(tester, find.byKey(_override));
      expect(
        tester.widget<SwitchListTile>(find.byKey(_override)).value,
        isTrue,
      );
      await tester.tap(find.byKey(_launch));
      await tester.pumpAndSettle();
      expect(server.launches.single.containsKey(_direct), isFalse);
      expect(server.launches.single['preview_token'], 'preview-1');
    },
  );

  testWidgets(
    'При смене режима сбрасывается приветствие, отписки не показываются как активные',
    (tester) async {
      final server = _Server();
      await server.open(tester, width: 390);
      await server.compose(tester);
      final force = find.byKey(const Key('wa_force_greeting_switch'));
      final segment = find.text('Согласие или ГИС');
      await _show(tester, segment);
      await tester.ensureVisible(force);
      await tester.tap(force);
      await tester.pumpAndSettle();
      expect(server.previews.last['force_greeting'], isTrue);
      await tester.ensureVisible(segment);
      await tester.pumpAndSettle();
      await tester.tap(segment);
      await tester.pumpAndSettle();
      expect(server.previews.last['send_mode'], 'opted_in_only');
      expect(server.previews.last['force_greeting'], isFalse);
      expect(server.previews.last.containsKey('greeting_template'), isFalse);
      await _show(tester, find.textContaining('Отписка. Номер исключён'));
      expect(find.text('Ложное обещание отправки'), findsNothing);
      expect(
        find.textContaining(
          'уйдёт сразу основное сообщение без согласия и ответа',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(_launch));
      await tester.pumpAndSettle();
      expect(server.launches.single['force_greeting'], isFalse);
      expect(server.launches.single['preview_token'], 'preview-3');
    },
  );

  testWidgets(
    'После ошибки и при редактировании запуск ждёт новый ответ. Старый ответ отбрасывается',
    (tester) async {
      final server = _Server()..failPreview = true;
      await server.open(tester);
      await server.compose(tester);
      expect(_canLaunch(tester), isFalse);
      expect(server.launches, isEmpty);
      final message = find.byKey(const Key('wa_campaign_message_input'));
      await _show(tester, message);
      server.failPreview = false;
      final pending = Completer<void>();
      server.delayNextPreview = pending;
      await tester.enterText(message, 'Первый вариант');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(server.previews.length, 2);
      expect(_canLaunch(tester), isFalse);
      await tester.enterText(message, '');
      await tester.pump();
      expect(_canLaunch(tester), isFalse);
      await tester.enterText(message, 'Итоговый вариант');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(_canLaunch(tester), isTrue);
      pending.complete();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_launch));
      await tester.pumpAndSettle();
      expect(server.launches.single['message_template'], 'Итоговый вариант');
      expect(server.launches.single['preview_token'], 'preview-3');
    },
  );

  testWidgets(
    'Версионный сервер без токена и конфликт preview требуют новой проверки',
    (tester) async {
      final server = _Server()..missingToken = true;
      await server.open(tester);
      await server.compose(tester);
      expect(_canLaunch(tester), isFalse);
      await _show(tester, find.byKey(_refresh));
      server.missingToken = false;
      server.direct = false;
      server.version++;
      await tester.tap(find.byKey(_refresh));
      await tester.pumpAndSettle();
      expect(_canLaunch(tester), isFalse);
      await tester.tap(find.byKey(_refresh));
      await tester.pumpAndSettle();
      expect(server.previews.last[_expected], 5);
      expect(_canLaunch(tester), isTrue);
      expect(server.launches, isEmpty);
    },
  );

  testWidgets(
    'Изменение общей политики при открытой форме исключает старое true после 409',
    (tester) async {
      final server = _Server();
      await server.open(tester);
      await server.compose(tester);
      server.direct = false;
      server.version++;
      await tester.tap(find.byKey(_launch));
      await tester.pumpAndSettle();
      expect(server.launches.single[_expected], 4);
      expect(server.launches.single.containsKey(_direct), isFalse);
      expect(_canLaunch(tester), isFalse);
      await _show(tester, find.byKey(_override));
      expect(
        tester.widget<SwitchListTile>(find.byKey(_override)).value,
        isFalse,
      );
      await _show(tester, find.byKey(_refresh));
      await tester.tap(find.byKey(_refresh));
      await tester.pumpAndSettle();
      expect(server.previews.last[_expected], 5);
      expect(server.previews.last.containsKey(_direct), isFalse);
      expect(
        find.text('Запустить безопасную рассылку (1 адр.)'),
        findsOneWidget,
      );
      expect(server.launches.length, 1);
    },
  );

  testWidgets(
    'Задержавшийся GET не отменяет более свежую настройку администратора',
    (tester) async {
      final delayed = Completer<void>();
      final server = _Server()..delayNextSettings = delayed;
      await server.open(tester);
      await tester.tap(find.byKey(_policy));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wa_confirm_gis_policy')));
      await tester.pumpAndSettle();
      expect(server.patches.single[_direct], isFalse);
      delayed.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(find.byKey(_policy)).selected, isFalse);
      await server.compose(tester);
      expect(server.previews.single[_expected], 5);
      expect(server.previews.single.containsKey(_direct), isFalse);
    },
  );

  testWidgets(
    'Конфликт списка получателей не повторяет создание без свежего предпросмотра',
    (tester) async {
      final server = _Server()..rejectLaunch = true;
      await server.open(tester);
      await server.compose(tester);
      await tester.tap(find.byKey(_launch));
      await tester.pumpAndSettle();
      expect(_canLaunch(tester), isFalse);
      expect(server.launches.single['preview_token'], 'preview-1');
      server.rejectLaunch = false;
      await _show(tester, find.byKey(_refresh));
      await tester.tap(find.byKey(_refresh));
      await tester.pumpAndSettle();
      expect(_canLaunch(tester), isTrue);
      expect(server.launches.length, 1);
      await tester.tap(find.byKey(_launch));
      await tester.pumpAndSettle();
      expect(server.launches.last['preview_token'], 'preview-2');
    },
  );

  testWidgets('После смены организации старая форма не создаёт кампанию', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final sessionOrg = TenantService.currentOrganizationId;
    addTearDown(() => TenantService.setOrganization(sessionOrg));
    final server = _Server();
    await server.open(tester);
    await server.compose(tester);
    await TenantService.setOrganization(9001);
    await tester.tap(find.byKey(_launch));
    await tester.pumpAndSettle();
    expect(server.launches, isEmpty);
    expect(_canLaunch(tester), isFalse);
  });
}
