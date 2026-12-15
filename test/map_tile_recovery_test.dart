import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_cache/flutter_map_cache.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/providers/cached_tile_provider.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/providers/map_tile_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/user_presence_provider.dart';
import 'package:teploservice_flutter/screens/map_screen.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/incident_schedule_manager.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:universal_io/io.dart';

class _EmptyMapData extends MapData {
  @override
  MapDataState build() => MapDataState();
}

class _NoopUnreadCounts extends UnreadCountsNotifier {
  @override
  Map<int, int> build() => const {};

  @override
  Future<void> fetchAll() async {}
}

class _NoopPermissionNotifier extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot();
}

class _NoopUsersPresence extends UsersNotifier {
  @override
  UsersState build() => UsersState();
}

class _NoopScheduleManager extends Fake implements IncidentScheduleManager {}

class _TileServer implements HttpClientAdapter {
  bool down = true;
  int fails = 0;
  int good = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.host != '127.0.0.1') {
      throw StateError('Неожиданный адрес тайла ${options.uri}');
    }
    if (options.uri.path == '/health') return ResponseBody.fromBytes([1], 200);
    if (down) {
      fails++;
      return ResponseBody.fromBytes([], 503);
    }
    good++;

    // Один непрозрачный пиксель PNG.
    return ResponseBody.fromBytes(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
      ),
      200,
      headers: {
        'content-type': ['image/png'],
        'cache-control': ['public,max-age=7200'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  testWidgets(
    'Карта восстанавливает тайлы после 503, изменения размеров и потери сети',
    (tester) async {
      if (!kIsWeb) {
        final dir = Directory.systemTemp.createTempSync('map_recovery_');
        const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pathChannel,
          (_) async => dir.path,
        );
        addTearDown(() => dir.deleteSync(recursive: true));
      }
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (_) async => null,
      );
      final source = _TileServer();
      final manager = CachedTileProviderManager.instance;
      await tester.runAsync(manager.init);
      final provider = manager.tileProvider as CachedTileProvider;
      provider.dio.httpClientAdapter = source;
      await tester.runAsync(() async {
        // Открываем Hive вне fakeAsync, не прогревая тайлы.
        await provider.dio
            .get(
              'http://127.0.0.1/health',
              options: Options(responseType: ResponseType.bytes),
            )
            .timeout(const Duration(seconds: 5));
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 740);
      addTearDown(tester.view.reset);
      // flutter_map пишет строку на каждый ожидаемый отказ в буфере карты.
      final previousPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message?.startsWith('DioException [bad response]') == true &&
            message!.contains('503')) {
          return;
        }
        previousPrint(message, wrapWidth: wrapWidth);
      };
      addTearDown(() => debugPrint = previousPrint);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            isOfflineProvider.overrideWithValue(false),
            mapDataProvider.overrideWith(_EmptyMapData.new),
            allIncidentsProvider.overrideWith(
              (ref) => Stream.value(const <IncidentResponse>[]),
            ),
            unreadCountsProvider.overrideWith(_NoopUnreadCounts.new),
            permissionStateProvider.overrideWith(_NoopPermissionNotifier.new),
            usersWithPresenceProvider.overrideWith(_NoopUsersPresence.new),
            pendingCountsProvider.overrideWith(
              (ref) => Stream.value(const PendingCounts()),
            ),
            syncActivityProvider.overrideWith(
              (ref) => Stream.value(const SyncActivity(isSyncing: false)),
            ),
            incidentScheduleManagerProvider.overrideWithValue(
              _NoopScheduleManager(),
            ),
            resolvedMapTileSourceProvider.overrideWithValue(
              const MapTileConfig(
                urlTemplate: 'http://127.0.0.1/v46/{z}/{x}/{y}.png',
              ),
            ),
          ],
          child: const MaterialApp(home: MapScreen()),
        ),
      );
      final tile = tester.widget<TileLayer>(find.byType(TileLayer));
      expect(identical(tile.tileProvider, provider), isTrue);
      final retry = find.text('Обновить карту');
      final images = find.descendant(
        of: find.byType(TileLayer),
        matching: find.byType(RawImage),
      );
      // Масштаб не меняется. Считаем только видимую часть загруженных тайлов.
      double coverage() {
        final area = Offset.zero & tester.view.physicalSize;
        var covered = 0.0;
        for (final elem in images.evaluate()) {
          final widget = elem.widget as RawImage;
          if (widget.image == null || widget.opacity?.value == 0) continue;
          final box = elem.renderObject as RenderBox;
          final r = (box.localToGlobal(Offset.zero) & box.size).intersect(area);
          if (!r.isEmpty) covered += r.width * r.height;
        }
        return covered / (area.width * area.height);
      }

      Future<void> wait(String phase, bool Function() done) async {
        for (var i = 0; i < 400; i++) {
          await tester.pump(const Duration(milliseconds: 2));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          if (i > 10 && done()) break;
        }
        if (!done()) {
          for (final elem in images.evaluate()) {
            final image = elem.widget as RawImage;
            final box = elem.renderObject as RenderBox;
            debugPrint(
              'tile ${box.localToGlobal(Offset.zero) & box.size} has image=${image.image != null} opacity=${image.opacity?.value}',
            );
          }
        }
        expect(
          done(),
          isTrue,
          reason:
              '$phase, отказов ${source.fails}, загружено ${source.good}, покрытие ${coverage()}',
        );
      }

      await wait(
        'cold503',
        () => source.fails >= 3 && retry.evaluate().isNotEmpty,
      );
      expect(coverage(), 0);
      final beforeRetry = tester.widget<TileLayer>(find.byType(TileLayer)).key;
      source.down = false;
      debugPrint = previousPrint;
      expect(retry.hitTestable(), findsOneWidget);
      await tester.tap(retry);
      await wait(
        'manual',
        () => retry.evaluate().isEmpty && coverage() > .9999,
      );
      expect(
        tester.widget<TileLayer>(find.byType(TileLayer)).key,
        isNot(beforeRetry),
      );
      Future<void> resize(Size size, String phase) async {
        final previous = tester.widget<TileLayer>(find.byType(TileLayer)).key;
        tester.view.physicalSize = size;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        await wait(phase, () => coverage() > .9999);
        expect(
          tester.widget<TileLayer>(find.byType(TileLayer)).key,
          isNot(previous),
          reason: phase,
        );
      }

      await resize(const Size(1366, 768), 'large');
      await resize(const Size(320, 568), 'narrow');
      // Оставляем только Hive и проверяем прежнюю ширину без новых запросов.
      final successes = source.good, fails = source.fails;
      source.down = true;
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await resize(const Size(1366, 768), 'warm503');
      expect(source.good, successes);
      expect(source.fails, fails);
      expect(retry, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
    },
  );
}
