import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:teploservice_flutter/utils/network_errors.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/services/account_dossier_360_service.dart';
import 'package:teploservice_flutter/services/gis_service.dart';
import 'package:teploservice_flutter/services/realtime_transport.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';

const _ready = {
  'v': 3,
  'type': 'ready',
  'rpc': true,
  'replay': true,
  'organization_id': 11,
  'user_id': 20,
};

Frame _changes({int after = 0, int through = 1}) => {
  'v': 3,
  'type': 'changes',
  'organization_id': 11,
  'epoch': 'stream',
  'after': after,
  'through': through,
  'head': through,
  'effects': {
    'account': ['42'],
    'payment_document': null,
  },
};

class _Http implements HttpClientAdapter {
  final requests = <String>[];
  Map<String, dynamic> Function(RequestOptions)? onRequest;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final bytes = await requestStream?.expand((chunk) => chunk).toList();
    requests.add(utf8.decode(bytes ?? []));
    return ResponseBody.fromString(
      jsonEncode(onRequest?.call(options) ?? {'http': true}),
      200,
      headers: {
        'content-type': ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _tick() => Future<void>.delayed(Duration.zero);

void main() {
  late String url;
  var run = 0;
  late RealtimeTransport socket;
  late List<Frame> frames;
  late int organization;
  late Dio dio;
  late _Http http;
  Future<void> requests(int count) async {
    for (int i = 0; i < 200 && frames.length < count + 1; ++i) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(
      frames.length,
      count + 1,
      reason: 'unexpected HTTP requests: ${http.requests.length}',
    );
  }

  setUp(() {
    // Browser sessionStorage outlives a test. Use distinct origins while
    // preserving cursor reuse for reconnects inside the same test.
    url = 'https://run-${++run}.local.test/api/v1';
    SharedPreferences.setMockInitialValues({});
    frames = [];
    organization = 11;
    socket = RealtimeTransport(() => organization);
    http = _Http();
    dio = Dio(
      BaseOptions(baseUrl: url, headers: {'Authorization': 'Bearer test'}),
    );
    dio.httpClientAdapter = RealtimeAdapter(http, socket);
    socket.open(url, frames.add);
  });
  tearDown(() {
    socket.detach();
    dio.close();
  });

  test('diagnostics distinguish disabled replay, waiting and catch-up', () async {
    socket.handle({..._ready, 'replay': false});
    expect(socket.diagnostics.phase, ReplayPhase.disabled);
    socket.open(url, frames.add);
    socket.handle({..._ready, 'organization_id': 12});
    expect(socket.diagnostics.phase, ReplayPhase.wrongOrganization);
    socket.open(url, frames.add);
    socket.handle(_ready);
    expect(socket.diagnostics.phase, ReplayPhase.waiting);
    socket.bind((
      _, {
      required recovery,
      required entityIds,
      required actionHead,
    }) async {});
    await _tick();
    socket.handle({..._changes(), 'head': 0});
    expect(socket.diagnostics.phase, ReplayPhase.invalidPage);
    expect(socket.diagnostics.received, 0);
    socket.handle({..._changes(), 'head': 2});
    await _tick();
    expect(socket.diagnostics.phase, ReplayPhase.catchingUp);
    socket.handle(_changes(after: 1, through: 2));
    await _tick();
    expect(socket.diagnostics.phase, ReplayPhase.subscribed);
    expect(socket.diagnostics.applied, 2);
  });

  test(
    'cursor persists after local work, duplicate delivery and reconnect do not reapply',
    () async {
      final applying = Completer<void>();
      int applied = 0;
      socket.bind((
        scopes, {
        required recovery,
        required entityIds,
        required actionHead,
      }) async {
        applied++;
        expect(actionHead, 101);
        expect(scopes, {'account', 'payment_document'});
        expect(entityIds, {
          'account': {'42'},
        });
        await applying.future;
      });
      socket.handle(_ready);
      await _tick();
      expect(socket.diagnostics.phase, ReplayPhase.subscribed);
      expect(socket.diagnostics.received, 0);
      expect(frames.last['after'], 0);
      expect(frames.last['include_cursor'], isTrue);
      socket.handle({
        ..._changes(),
        'bootstrap_ids': true,
        'last_action_id': 101,
      });
      socket.handle(_changes());
      expect(frames.last['type'], 'resume');
      expect(socket.diagnostics.phase, ReplayPhase.applying);
      expect(socket.diagnostics.lastReceived, isNotNull);
      expect(socket.diagnostics.lastApplied, isNull);
      expect(socket.diagnostics.received, 1);
      expect(socket.diagnostics.applied, 0);
      applying.complete();
      await _tick();
      expect(frames.last['applied_through'], 1);
      socket.handle(_changes());
      expect(applied, 1);
      expect(socket.diagnostics.received, 2);
      expect(socket.diagnostics.applied, 1);
      expect(socket.diagnostics.acknowledged, 2);
      expect(socket.diagnostics.lastApplied, isNotNull);
      expect(socket.diagnostics.lastApplyTime, isNotNull);
      expect(frames.where((f) => f['type'] == 'applied').length, 2);
      socket.open(url, frames.add);
      expect(socket.diagnostics.phase, ReplayPhase.waiting);
      expect(socket.diagnostics.lastReceived, isNull);
      expect(socket.diagnostics.lastApplied, isNull);
      expect(socket.diagnostics.received, 0);
      expect(socket.diagnostics.applied, 0);
      socket.handle(_ready);
      await _tick();
      expect(frames.last['after'], 1);
      expect(frames.last['epoch'], 'stream');
      socket.open(url, frames.add);
      socket.handle({..._ready, 'device_id': 'second-tablet'});
      await _tick();
      // A web tab owns its cursor across server device-id rotations.
      expect(frames.last['after'], kIsWeb ? 1 : 0);
      socket.open(url, frames.add);
      socket.handle({..._ready, 'user_id': 30});
      await _tick();
      expect(frames.last['after'], 0);
    },
  );

  test(
    'lost local transaction, cursor gap and stale tenant cannot be confirmed',
    () async {
      var calls = 0;
      socket.bind((
        scopes, {
        required recovery,
        required entityIds,
        required actionHead,
      }) async {
        expect(actionHead, isNull);
        if (++calls == 1) throw StateError('write failed');
      });
      socket.handle(_ready);
      await _tick();
      socket.handle(_changes(after: 4, through: 5));
      expect(frames.last['after'], 0);
      expect(socket.diagnostics.issue, ReplayIssue.gap);
      expect(socket.replayActive, isFalse);
      expect(socket.diagnostics.retries, 1);
      socket.handle(_changes());
      await _tick();
      expect(calls, 1);
      expect(frames.last['type'], 'resume');
      organization = 12;
      socket.handle(_changes());
      expect(calls, 1);
      organization = 11;
      socket.handle(_changes());
      await _tick();
      expect(frames.last['applied_through'], 1);
    },
  );

  test(
    'failed page requests replay without advancing the durable cursor',
    () async {
      final resumed = Completer<Frame>();
      socket.open(url, (frame) {
        frames.add(frame);
        if (frame['type'] == 'resume' &&
            frames.where((f) => f['type'] == 'resume').length == 2) {
          resumed.complete(frame);
        }
      });
      var attempts = 0;
      socket.bind((
        scopes, {
        required recovery,
        required entityIds,
        required actionHead,
      }) async {
        if (++attempts == 1) throw StateError('busy cache');
      });
      socket.handle(_ready);
      await _tick();
      socket.handle(_changes());
      final retry = await resumed.future.timeout(const Duration(seconds: 5));
      expect(retry['after'], 0);
      expect(frames.where((f) => f['type'] == 'applied'), isEmpty);
      expect(socket.replayActive, isFalse);
      expect(socket.diagnostics.phase, ReplayPhase.retrying);
      expect(socket.diagnostics.issue, ReplayIssue.apply);
      expect(socket.diagnostics.applied, 0);
      expect(socket.diagnostics.retries, 1);
      socket.handle(_changes());
      await _tick();
      expect(attempts, 2);
      expect(frames.last['applied_through'], 1);
      expect(socket.replayActive, isTrue);
      expect(socket.diagnostics.issue, isNull);
      expect(socket.diagnostics.applied, 1);
    },
  );

  test('reset recovers all scopes and cannot ack after disconnect', () async {
    final wait = Completer<void>();
    Set<String>? touched;
    socket.bind((
      scopes, {
      required recovery,
      required entityIds,
      required actionHead,
    }) async {
      touched = scopes;
      await wait.future;
    });
    socket.handle(_ready);
    await _tick();
    socket.handle({..._changes(), 'reset': true});
    expect(touched, {'system'});
    socket.detach();
    wait.complete();
    await _tick();
    expect(frames.last['type'], 'resume');
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  test(
    'Dio carries JSON, query, command key, conflict and retry headers over WS',
    () async {
      socket.handle(_ready);
      final op = dio.post(
        '/accounts/',
        data: {'name': 'Дом'},
        queryParameters: {'device_id': 'tablet'},
        options: Options(
          headers: {'Idempotency-Key': 'same-command', 'If-Match': 'v2', 'X-Request-ID': 'support-001'},
        ),
      );
      await requests(1);
      final command = frames.last;
      expect(command['type'], 'command');
      expect(command['command_id'], 'same-command');
      expect(command['x-request-id'], 'support-001');
      expect(command['if-match'], 'v2');
      expect(command['path'], '/api/v1/accounts/');
      expect(command['query'], 'device_id=tablet');
      expect(jsonDecode(command['body']), {'name': 'Дом'});
      socket.handle({
        'v': 3,
        'type': 'result',
        'request_id': command['request_id'],
        'status': 409,
        'body': '{"detail":"stale"}',
        'headers': {'content-type': 'application/json', 'retry-after': '2'},
      });
      await expectLater(
        op,
        throwsA(
          isA<DioException>()
              .having((e) => e.response?.data['detail'], 'detail', 'stale')
              .having(
                (e) => e.response?.headers.value('retry-after'),
                'delay',
                '2',
              ),
        ),
      );
      expect(http.requests, isEmpty);
    },
  );

  test('GIS journal scan stays on HTTP across socket disconnects', () async {
    socket.handle(_ready);
    expect(socket.canRoute(Uri.parse(url)), isTrue);
    final service = AccountDossier360Service(dio);
    http.onRequest = (options) {
      expect(options.path, '/gis/appeals/enrich-accounts');
      expect(options.method, 'POST');
      expect(options.data, isNull);
      expect(options.receiveTimeout, const Duration(minutes: 10));
      expect(RetryInterceptor.canRetryRequest(options), isFalse);
      socket.detach();
      return {'scanned': 5, 'accounts_matched': 4, 'accounts_enriched': 3};
    };
    final first = service.enrichAccountsFromGisAppeals();
    final second = service.enrichAccountsFromGisAppeals();
    expect((await first).accountsMatched, 4);
    expect((await second).accountsEnriched, 3);
    expect(http.requests, ['']);
    expect(frames.where((f) => f['type'] == 'command'), isEmpty);
  });

  test('A lost GIS scan result is never replayed or shown as zero', () async {
    socket.handle(_ready);
    dio.interceptors.add(RetryInterceptor(dio: dio, delayFn: (_) async {}));
    dio.options.headers['Idempotency-Key'] = 'client-key';
    final service = AccountDossier360Service(dio);
    http.onRequest = (options) => throw DioException.connectionError(
      requestOptions: options,
      reason: 'Connection closed',
    );
    await expectLater(
      service.enrichAccountsFromGisAppeals(),
      throwsA(isA<DioException>()),
    );
    expect(http.requests.length, 1);
    http.onRequest = (_) => {};
    await expectLater(
      service.enrichAccountsFromGisAppeals(),
      throwsFormatException,
    );
    expect(http.requests.length, 2);
  });

  test('GIS appeals ZIP uses multipart HTTP with import timeouts', () async {
    socket.handle(_ready);
    http.onRequest = (options) {
      expect(options.path, '/gis/import/appeals');
      expect(options.contentType, startsWith('multipart/form-data'));
      expect(options.sendTimeout, const Duration(minutes: 5));
      expect(options.receiveTimeout, const Duration(minutes: 10));
      return {'created': 2};
    };
    final result = await GisService(dio).importUploadRaw(
      'appeals',
      UploadFile(name: 'gis.zip', bytes: Uint8List.fromList([80, 75])),
      boilerHouseId: 7,
    );
    expect(result['created'], 2);
    expect(http.requests.single, contains('gis.zip'));
    expect(frames.where((f) => f['type'] == 'command'), isEmpty);
  });

  test('HTTP fallback preserves exact bytes only before dispatch', () async {
    expect((await dio.get('/accounts/')).data['http'], true);
    socket.handle(_ready);
    final result = dio.put('/accounts/4', data: {'v': 2});
    await requests(1);
    socket.handle({
      'v': 3,
      'type': 'result',
      'request_id': frames.last['request_id'],
      'unsupported': true,
    });
    expect((await result).data['http'], true);
    expect(http.requests, ['', '{"v":2}']);
    final interrupted = dio.put('/accounts/4', data: {'v': 3});
    await requests(2);
    socket.detach();
    await expectLater(
      interrupted,
      throwsA(
        isA<DioException>().having(
          wasNotDelivered,
          'can enqueue another command',
          isFalse,
        ),
      ),
    );
    expect(http.requests.length, 2);
  });

  test(
    'same socket concurrent reads correlate responses in reverse order',
    () async {
      socket.handle(_ready);
      final first = dio.get('/accounts/1');
      final second = dio.get('/accounts/2');
      await requests(2);
      for (final query
          in frames.where((f) => f['type'] == 'query').toList().reversed) {
        socket.handle({
          'type': 'result',
          'v': 3,
          'request_id': query['request_id'],
          'status': 200,
          'headers': {'content-type': 'application/json'},
          'body': jsonEncode({'path': query['path']}),
        });
      }
      expect((await first).data['path'], '/api/v1/accounts/1');
      expect((await second).data['path'], '/api/v1/accounts/2');
      expect(http.requests, isEmpty);
    },
  );
}
