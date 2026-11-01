import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/services/offline_tile_warmer.dart';
import 'package:teploservice_flutter/services/user_cache_service.dart';

APIUserResponse user({
  UserRole role = UserRole.dispatcher,
  bool canEditOffline = false,
  bool? isBlocked,
  bool isActive = true,
}) =>
    APIUserResponse(
      id: 1,
      username: 'u',
      email: 'u@x',
      role: role,
      createdAt: '2026-01-01T00:00:00',
      canEditOffline: canEditOffline,
      isBlocked: isBlocked,
      isActive: isActive,
    );

void main() {
  group('UserCacheService', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('сохранение, чтение, очистка', () async {
      expect(await UserCacheService.getCachedUser(), isNull);
      await UserCacheService.saveUser(user(canEditOffline: true));
      final cached = await UserCacheService.getCachedUser();
      expect(cached?.username, 'u');
      expect(cached?.canEditOffline, isTrue);
      expect(await UserCacheService.getSavedAt(), isNotNull);
      await UserCacheService.clear();
      expect(await UserCacheService.getCachedUser(), isNull);
    });

    test('право работы без сети', () {
      expect(UserCacheService.hasOfflineAccess(null), isFalse);
      expect(UserCacheService.hasOfflineAccess(user()), isFalse);
      expect(UserCacheService.hasOfflineAccess(user(canEditOffline: true)), isTrue);
      expect(UserCacheService.hasOfflineAccess(user(role: UserRole.admin)), isTrue);
      expect(UserCacheService.hasOfflineAccess(user(role: UserRole.admin, isBlocked: true)), isFalse);
      expect(UserCacheService.hasOfflineAccess(user(canEditOffline: true, isActive: false)), isFalse);
    });
  });

  group('writeAccessProvider', () {
    bool writeAccess({required bool offline, required bool canEdit}) {
      final c = ProviderContainer(overrides: [
        isOfflineProvider.overrideWithValue(offline),
        canEditOfflineProvider.overrideWithValue(canEdit),
      ]);
      addTearDown(c.dispose);
      return c.read(writeAccessProvider);
    }

    test('онлайн — всегда можно', () {
      expect(writeAccess(offline: false, canEdit: false), isTrue);
    });
    test('без сети — только с правом', () {
      expect(writeAccess(offline: true, canEdit: true), isTrue);
      expect(writeAccess(offline: true, canEdit: false), isFalse);
    });
  });

  test('склонение «изменений»', () {
    expect(pluralChanges(1), '1 изменение');
    expect(pluralChanges(3), '3 изменения');
    expect(pluralChanges(5), '5 изменений');
    expect(pluralChanges(11), '11 изменений');
    expect(pluralChanges(22), '22 изменения');
  });

  group('Тайлы карты', () {
    test('координаты тайла: Москва на z10', () {
      expect(OfflineTileWarmer.lonToX(37.6173, 10), 619);
      expect(OfflineTileWarmer.latToY(55.7558, 10), 320);
    });

    test('без дублей, лимит соблюдается, обзор раньше деталей', () {
      final points = [
        (42.98, 47.50, true),
        (42.981, 47.501, false),
        (42.99, 47.52, false),
      ];
      final tiles = OfflineTileWarmer.tilesFor(points);
      expect(tiles.toSet(), hasLength(tiles.length));
      expect(tiles.first.z, 10);
      final limited = OfflineTileWarmer.tilesFor(points, maxTiles: 5);
      // Лимит отсекает хвост — крупные масштабы, а не обзор.
      expect(limited, tiles.take(5).toList());
      final zooms = tiles.map((t) => t.z).toList();
      expect(zooms, List.of(zooms)..sort());
    });
  });
}
