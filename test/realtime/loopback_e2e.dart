// Run via backend's isolated PostgreSQL test with TEPLO_FLUTTER_E2E=1.
// Business queries and commands travel through two loopback sockets.
// The explicitly no-cache location count uses the normal HTTP adapter.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/management_company_providers.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/management_company_list_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/realtime_transport.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';

import '../offline/fake_adapter.dart';

class _LoopbackBinding extends LiveTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

class _Rights extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.managementCompanyRead: true,
      PermissionKey.savedLocationRead: true,
      PermissionKey.boilerHouseRead: true,
      PermissionKey.accountRead: true,
    },
  );
}

final _ref = Provider<Ref>((ref) => ref);

class _Device {
  _Device(this.id, int org, String url, String token)
    : transport = RealtimeTransport(() => org),
      dio = Dio(
        BaseOptions(
          baseUrl: url,
          headers: {'Authorization': 'Bearer $token'},
          queryParameters: {'device_id': id},
        ),
      ) {
    dio.httpClientAdapter = RealtimeAdapter(http, transport);
  }
  final String id;
  final Dio dio;
  final RealtimeTransport transport;
  final FakeAdapter http = FakeAdapter();
  WebSocket? ws;
  bool applying = false;
  Map<String, int>? trace;
  String? _listQuery;
  Map<String, int>? sending;

  void _stamp(String stage) {
    trace?.putIfAbsent(stage, () => DateTime.now().microsecondsSinceEpoch);
  }

  Future<void> open(String url, String token) async {
    final socket = await WebSocket.connect('$url$id?token=$token');
    ws = socket;
    final attached = Completer<void>();
    socket.listen((data) {
      if (!identical(ws, socket)) return;
      final msg = jsonDecode(data as String);
      if (msg['type'] == 'ping') {
        socket.add(jsonEncode({'type': 'pong'}));
      } else {
        if (msg['type'] == 'changes') {
          applying = true;
          if (msg['effects']?['management_company'] != null ||
              (msg['effects'] as Map).containsKey('management_company')) {
            _stamp('change');
          }
        }
        if (msg['type'] == 'result' && msg['request_id'] == _listQuery) {
          _stamp('reply');
        }
        transport.handle(Map<String, dynamic>.from(msg));
      }
    });
    transport.open(dio.options.baseUrl, (frame) {
      if (frame['type'] == 'query' &&
          frame['path'] == '/api/v1/management-companies/' &&
          trace?.containsKey('query') == false) {
        _listQuery = frame['request_id'] as String;
        _stamp('query');
      }
      if (frame['type'] == 'command') {
        sending?['dispatch'] = DateTime.now().microsecondsSinceEpoch;
      }
      socket.add(jsonEncode(frame));
      if (frame['type'] == 'applied') applying = false;
      if (frame['type'] == 'resume' && !attached.isCompleted) {
        attached.complete();
      }
    });
    await attached.future.timeout(const Duration(seconds: 6));
  }

  Future<void> close() async {
    final current = ws;
    ws = null;
    applying = false;
    transport.detach();
    await current?.close();
  }
}

// An optional second VM isolate lets the sending event loop run while
// Flutter is rasterising a frame. Both modes retain the command start time
// on the calling side, including the cost of passing the message.
typedef _Connection = ({
  String url,
  String token,
  int org,
  String base,
  SendPort reply,
});

Future<void> _serveEdits(_Connection c) async {
  SharedPreferences.setMockInitialValues({});
  final commands = ReceivePort();
  final device = _Device('flutter-writer', c.org, c.base, c.token);
  device.transport.bind(
    (_, {required recovery, required entityIds, required actionHead}) async {},
  );
  try {
    await device.open(c.url, c.token);
    c.reply.send(commands.sendPort);
    await for (final command in commands) {
      if (command == null) break;
      final (path, name) = command as (String, String);
      final trace = <String, int>{};
      device.sending = trace;
      await device.dio.put(path, data: {'name': name});
      if (device.http.calls.isNotEmpty || !trace.containsKey('dispatch')) {
        throw StateError('Expected WebSocket for company edit');
      }
      c.reply.send(trace['dispatch']);
    }
  } catch (e) {
    c.reply.send('Independent command failed (${e.runtimeType})');
  } finally {
    commands.close();
    await device.close();
    device.dio.close(force: true);
  }
}

class _IndependentWriter {
  final _port = ReceivePort();
  late final _events = StreamIterator<dynamic>(_port);
  Isolate? _isolate;
  SendPort? _commands;

  Future<dynamic> _next() async {
    if (!await _events.moveNext().timeout(const Duration(seconds: 10))) {
      throw StateError('Writer disconnected');
    }
    final value = _events.current;
    if (value is String) throw StateError(value);
    return value;
  }

  Future<void> open(String url, String token, int org, String base) async {
    _isolate = await Isolate.spawn<_Connection>(
      _serveEdits,
      (url: url, token: token, org: org, base: base, reply: _port.sendPort),
      onExit: _port.sendPort,
      onError: _port.sendPort,
    );
    _commands = await _next() as SendPort;
  }

  Future<void> edit(String path, String label, Map<String, int> trace) async {
    _commands!.send((path, label));
    trace['dispatch'] = await _next() as int;
  }

  Future<void> close() async {
    try {
      if (_commands != null) {
        _commands!.send(null);
        expect(await _next(), isNull);
      }
    } finally {
      _isolate?.kill(priority: Isolate.immediate);
      await _events.cancel();
      _port.close();
    }
  }
}

void main() {
  final binding = _LoopbackBinding();
  testWidgets(
    'Две сессии WebSocket, открытый экран УК, перенос ЛС и последний ПД',
    (tester) async {
      final env = Platform.environment;
      final url = env['TEPLO_TEST_WS']!;
      final uri = Uri.parse(url);
      expect(uri.scheme, 'ws');
      expect(uri.host, '127.0.0.1');
      final token = env['TEPLO_TEST_ACCESS']!;
      final org = int.parse(env['TEPLO_TEST_ORG']!);
      final base = 'http://127.0.0.1:${uri.port}/api/v1';
      SharedPreferences.setMockInitialValues({});
      final writer = _Device('flutter-writer', org, base, token);
      final reader = _Device('flutter-reader', org, base, token);
      reader.http.on('GET', '/api/v1/locations/count', (request) {
        return const FakeReply(200, {'count': 1});
      });
      writer.transport.bind(
        (
          _, {
          required recovery,
          required entityIds,
          required actionHead,
        }) async {},
      );
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          dioProvider.overrideWithValue(reader.dio),
          databaseProvider.overrideWithValue(db),
          isOfflineProvider.overrideWithValue(false),
          realtimeTransportProvider.overrideWithValue(reader.transport),
          permissionStateProvider.overrideWith(_Rights.new),
        ],
      );
      final device = DeviceIdService(SecureStorageService());
      final service = RealtimeService(SecureStorageService(), device);
      final sync = DataSyncService(
        container.read(_ref),
        container.read(syncRepositoryProvider),
        service,
        device,
      );
      reader.transport.bind(sync.applyCommittedScopes);
      final cache = container.read(offlineCacheStoreProvider);
      final repo = container.read(syncRepositoryProvider);
      reader.dio.interceptors.add(
        OfflineCacheInterceptor(() => cache, () => reader.ws == null),
      );
      Future<void> until(String step, Future<bool> Function() ready) async {
        final timer = Stopwatch()..start();
        while (!await ready()) {
          if (timer.elapsed.inSeconds >= 12) {
            fail('Срок ожидания истёк — $step');
          }
          await tester.pump(const Duration(milliseconds: 30));
        }
      }

      final latency = Stopwatch();
      Future<void> waitFor(String label) async {
        final timer = Stopwatch()..start();
        while (find.text(label).evaluate().isEmpty &&
            timer.elapsed.inSeconds < 7) {
          await tester.pump(const Duration(milliseconds: 12));
        }
        expect(find.text(label), findsOneWidget);
        if (latency.isRunning) {
          latency.stop();
          debugPrint(
            'command -> widget ($label) ${latency.elapsedMilliseconds} ms',
          );
        }
      }

      try {
        await writer.open(url, token);
        await reader.open(url, token);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: ManagementCompanyListScreen()),
          ),
        );
        const collection = '/management-companies/';
        await waitFor('Нет управляющих компаний');
        latency.start();
        final result = await writer.dio.post(
          collection,
          data: {'name': 'Дом А'},
        );
        await waitFor('Дом А');
        final path = '$collection${result.data['id']}';
        latency
          ..reset()
          ..start();
        await writer.dio.put(path, data: {'name': 'Дом Б'});
        await waitFor('Дом Б');
        expect(find.text('Дом А'), findsNothing);
        if (env['TEPLO_FLUTTER_LATENCY'] == '1') {
          final samples = <int>[];
          final timings = <Map<String, int>>[];
          final independent = env['TEPLO_INDEPENDENT_WRITER'] == '1'
              ? _IndependentWriter()
              : null;
          final before = binding.framePolicy;
          binding.framePolicy =
              LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
          // Watch the first frame containing the remote edit. Pumping fixed
          // durations here would add an arbitrary polling delay to the result.
          Future<void> firstFrame(String label, Map<String, int> trace) {
            final frame = Completer<void>();
            var watching = true;
            void check(Duration _) {
              if (!watching) return;
              final stamp = DateTime.now().microsecondsSinceEpoch;
              if (find.text(label).evaluate().isNotEmpty) {
                trace['paint'] = stamp;
                frame.complete();
              } else {
                binding.addPostFrameCallback(check);
              }
            }

            binding.addPostFrameCallback(check);
            return frame.future
                .timeout(const Duration(seconds: 7))
                .whenComplete(() => watching = false);
          }

          try {
            if (independent != null) {
              await writer.close();
              await independent.open(url, token, org, base);
            }
            for (var i = 1; i <= 30; i++) {
              final label = 'Новая редакция $i';
              final trace = {'start': DateTime.now().microsecondsSinceEpoch};
              reader.trace = trace;
              writer.sending = trace;
              final painted = firstFrame(label, trace);
              final response = independent != null
                  ? independent.edit(path, label, trace)
                  : writer.dio
                        .put(path, data: {'name': label})
                        .then<void>((_) {});
              await Future.wait<void>([painted, response]);
              expect(find.text(label), findsOneWidget);
              reader.trace = null;
              writer.sending = null;
              timings.add(trace);
              samples.add((trace['paint']! - trace['start']!) ~/ 1000);
            }
          } finally {
            binding.framePolicy = before;
            await independent?.close();
          }
          if (independent != null) await writer.open(url, token);
          if (env['TEPLO_FRAME_TRACE'] != null) {
            await File(
              env['TEPLO_FRAME_TRACE']!,
            ).writeAsString(jsonEncode(timings));
          }
          samples.sort();
          debugPrint(
            'command -> widget, n=30, ms p50=${samples[14]} '
            'p95=${samples[28]} max=${samples.last}',
          );
        }
        await until(
          'подтверждение перед потерей связи',
          () async => !reader.applying,
        );
        await container.read(managementCompaniesProvider.future);
        await reader.close();
        await writer.dio.put(path, data: {'name': 'Изменено без сети'});
        await reader.open(url, token);
        await waitFor('Изменено без сети');
        latency
          ..reset()
          ..start();
        await writer.dio.delete(path);
        await waitFor('Нет управляющих компаний');
        expect(find.text('Изменено без сети'), findsNothing);

        await cache.markWarmed('accounts');
        await cache.markWarmed('payment_documents');
        final boiler = await writer.dio.post(
          '/boiler-houses/',
          data: {
            'address': 'Тестовая котельная',
            'latitude': 42.98,
            'longitude': 47.50,
          },
        );
        Future<int> house(int index) async {
          final response = await writer.dio.post(
            '/locations/',
            data: {
              'name': 'ул. Тестовая, $index',
              'boiler_house_id': boiler.data['id'],
              'latitude': 42.98 + index * .005,
              'longitude': 47.50,
            },
          );
          return response.data['id'] as int;
        }

        final source = await house(1);
        final target = await house(2);
        expect(source, isNot(target));
        final account = await writer.dio.post(
          '/accounts/',
          data: {'location_id': source, 'account_number': 'A-$org-42'},
        );
        final id = account.data['id'];
        await until(
          'добавление ЛС в первый дом',
          () async =>
              (await cache.getRecords(
                'account',
                parentId: source,
              )).singleOrNull?['id'] ==
              id,
        );
        final bill = await writer.dio.post(
          '/payment-documents/',
          data: {
            'account_id': id,
            'period_date': '2026-10-01',
            'charged_heating': 120.0,
          },
        );
        final billId = bill.data['id'];
        await until(
          'новый ПД',
          () async =>
              (await cache.getRecord(
                'payment_document',
                '$billId',
              ))?['account_id'] ==
              id,
        );
        final transfer = container
            .read(realtimeEventBusProvider)
            .onEntitiesCoalesced(const {'account'})
            .first
            .timeout(const Duration(seconds: 12));
        await writer.dio.post(
          '/locations/$target/transfer-accounts',
          data: {'from_location_id': source},
        );
        await until('перенос ЛС, ПД и счётчиков домов', () async {
          final houses = {
            for (final h in await repo.watchAllLocations().first)
              h.id: h.accountsCount,
          };
          return houses[source] == 0 &&
              houses[target] == 1 &&
              (await cache.getRecords('account', parentId: source)).isEmpty &&
              (await cache.getRecords(
                    'account',
                    parentId: target,
                  )).singleOrNull?['id'] ==
                  id &&
              (await cache.getRecord(
                    'payment_document',
                    '$billId',
                  ))?['location_id'] ==
                  target;
        });
        // Drift is updated before the coalesced UI callback. Let the
        // dependent open list finish its read before going offline.
        await transfer;
        await tester.pump(const Duration(milliseconds: 40));
        await until(
          'подтверждение переноса лицевого счёта перед отключением',
          () async => !reader.applying,
        );
        await container.read(managementCompaniesProvider.future);
        await reader.close();
        await writer.dio.delete('/payment-documents/$billId');
        expect(await cache.getRecord('payment_document', '$billId'), isNotNull);
        await reader.open(url, token);
        await until(
          'удаление последнего ПД без сети',
          () async => (await cache.getRecords('payment_document')).isEmpty,
        );
        expect(await cache.hasCollection('payment_document'), isTrue);
        await until(
          'подтверждение восстановления',
          () async => !reader.applying,
        );
        expect(writer.http.calls, isEmpty);
        expect(reader.http.calls, ['GET /api/v1/locations/count']);
        expect(reader.http.requests.single.headers.entries
            .where((e) => e.key.toLowerCase() == 'cache-control')
            .map((e) => e.value), ['no-store, no-cache']);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await reader.close();
        await writer.close();
        sync.dispose();
        service.dispose();
        container.dispose();
        reader.dio.close();
        writer.dio.close();
        await db.close();
      }
    },
  );
}
