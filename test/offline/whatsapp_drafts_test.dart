import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/whatsapp_broadcast_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/whatsapp_drafts.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

import 'fake_adapter.dart';

class _Session extends OfflineIdentityNotifier {
  _Session(this.user);
  final int user;
  @override
  OfflineIdentity build() =>
      (org: 1, user: user, suffix: '_$user', folder: 'local_1_$user');
}

class _Rights extends PermissionStateNotifier {
  _Rights(this.write);
  final bool write;
  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.announcementRead: true,
      PermissionKey.announcementCreate: write,
    },
  );
}

void main() {
  test(
    'Черновики разделены по сотруднику и диалогу и не попадают в очередь',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final store = OfflineCacheStore(db, organizationId: 1);
      WhatsappDrafts? session(int id, {bool write = true}) {
        final container = ProviderContainer(
          overrides: [
            offlineCacheStoreProvider.overrideWithValue(store),
            permissionStateProvider.overrideWith(() => _Rights(write)),
            offlineIdentityProvider.overrideWith(() => _Session(id)),
          ],
        );
        addTearDown(container.dispose);
        return container.read(whatsappDraftsProvider);
      }

      final first = session(1)!;
      await first.save('Рассылка', title: 'Тема');
      await first.save('Ответ', dialogId: 7);
      expect(await session(1)!.read(), (title: 'Тема', message: 'Рассылка'));
      expect((await session(1)!.read(dialogId: 7))?.message, 'Ответ');
      expect(await first.read(dialogId: 8), isNull);
      expect(await session(2)!.read(), isNull);
      expect(session(1, write: false), isNull);
      await first.removeSent('Старая редакция', dialogId: 7);
      expect(await first.read(dialogId: 7), isNotNull);
      await first.removeSent('Ответ', dialogId: 7);
      expect(await first.read(dialogId: 7), isNull);
      expect(await db.select(db.offlineOutbox).get(), isEmpty);
    },
  );

  testWidgets(
    'После восстановления связи нужна ручная проверка получателей, без автоотправки',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final store = OfflineCacheStore(db, organizationId: 1);
      await tester.runAsync(() => store.markWarmed('whatsapp_campaigns'));
      var offline = true;
      final adapter = FakeAdapter()
        ..on(
          'GET',
          '/api/v1/whatsapp/recipients',
          (_) => const FakeReply(200, {
            'items': [],
            'total': 12,
            'with_phone_count': 12,
          }),
        );
      final dio = fakeDio(adapter)
        ..interceptors.add(OfflineCacheInterceptor(() => store, () => offline));
      addTearDown(() => dio.close(force: true));
      final container = ProviderContainer(
        overrides: [
          isOfflineProvider.overrideWith((_) => offline),
          offlineIdentityProvider.overrideWith(() => _Session(7)),
          permissionStateProvider.overrideWith(() => _Rights(true)),
          offlineCacheStoreProvider.overrideWithValue(store),
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
        ],
      );
      addTearDown(container.dispose);

      Future<void> frames() async {
        for (final ms in [0, 50, 500, 100, 400]) {
          await tester.pump(Duration(milliseconds: ms));
        }
      }

      Finder key(String id) => find.byKey(Key(id));
      Future<void> tap(String id) async {
        await tester.tap(key(id));
        await frames();
      }

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const WhatsappBroadcastScreen(),
          ),
        ),
      );
      await frames();
      await tap('wa_draft_offline');
      await tester.enterText(key('wa_draft_title'), 'Проверка');
      await tester.enterText(key('wa_draft_text'), 'Долг {{sum}}');
      expect(key('wa_draft_review'), findsNothing);
      await tap('wa_draft_save');
      await tap('wa_draft_offline');
      expect(
        tester.widget<TextField>(key('wa_draft_text')).controller!.text,
        'Долг {{sum}}',
      );
      expect(adapter.requests, isEmpty);
      offline = false;
      container.invalidate(isOfflineProvider);
      await frames();
      expect(adapter.requests, isEmpty);
      await tap('wa_draft_review');
      expect(adapter.calls, ['GET /api/v1/whatsapp/recipients']);
      expect(adapter.requests.single.extra[offlineBypassExtraKey], isTrue);
      expect(key('wa_send_disabled_btn'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    },
  );
}
