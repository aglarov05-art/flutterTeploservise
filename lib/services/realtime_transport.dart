import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../utils/platform_info.dart';
import '../utils/network_errors.dart';
import 'realtime_cursor.dart'
    if (dart.library.js_interop) 'realtime_cursor_web.dart';
import 'tenant_service.dart';

typedef Frame = Map<String, dynamic>;

/// Keep long-running operations on the normal HTTP connection, even if the
/// socket negotiated RPC. All of Dio's interceptors still apply.
const httpOnlyExtraKey = 'http_only';

typedef ApplyChanges =
    Future<void> Function(
      Set<String> scopes, {
      required bool recovery,
      required Map<String, Set<String>> entityIds,
      required int? actionHead,
    });

final realtimeTransportProvider = Provider<RealtimeTransport>((ref) {
  final transport = RealtimeTransport(
    () => TenantService.currentOrganizationId,
  );
  ref.onDispose(transport.detach);
  return transport;
});

/// One negotiated socket shared with Dio. A session owns its requests and cursor.
/// Legacy servers ignore hello and continue to use the original HTTP adapter.
class RealtimeTransport {
  RealtimeTransport(this._currentOrg);
  final int? Function() _currentOrg;
  final _pending = <String, Completer<Frame>>{};
  void Function(Frame)? _send;
  ApplyChanges? _apply;
  int _generation = 0;
  String? _origin;
  int? _org;
  int? _uid;
  String _device = '';
  bool _rpc = false;
  bool _replay = false;
  bool _resumed = false;
  bool _busy = false;
  bool _replayFailed = false;
  Timer? _retry;
  int _retryStep = 0;
  String _epoch = '';
  int _after = 0;

  bool get _current => _org != null && _org == _currentOrg();
  bool get replayActive => _resumed && _current && !_replayFailed;
  bool canRoute(Uri uri) =>
      _rpc && _current && _origin == uri.origin && _pending.length < 16;

  void bind(ApplyChanges apply) {
    _apply = apply;
    resume();
  }

  void open(String url, void Function(Frame) send) {
    detach();
    _origin = Uri.parse(url).origin;
    _send = send;
    send({
      'type': 'hello',
      'v': 3,
      'platform': AppPlatform.isWeb ? 'web' : AppPlatform.operatingSystem,
    });
  }

  void switchOrganization() {
    final send = _send;
    final origin = _origin;
    if (origin != null && send != null) open(origin, send);
  }

  void detach() {
    ++_generation;
    _cancelRetry();
    _send = null;
    _origin = null;
    _rpc = _replay = _resumed = _busy = _replayFailed = false;
    _epoch = '';
    _after = 0;
    _org = _uid = null;
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('WebSocket disconnected'));
      }
    }
    _pending.clear();
  }

  bool handle(Frame frame) {
    if (frame['v'] != 3) return false;
    if (_send == null) return true;
    switch (frame['type']) {
      case 'ready':
        final org = frame['organization_id'];
        final user = frame['user_id'];
        if (org is int && user is int && user > 0 && _uid == null) {
          _org = org;
          _uid = user;
          _device = AppPlatform.isWeb
              ? 'tab'
              : frame['device_id']?.toString() ?? 'local';
          _rpc = frame['rpc'] == true;
          _replay = frame['replay'] == true;
          resume();
        }
      case 'result':
        final pending = _pending.remove(frame['request_id']);
        if (pending != null && !pending.isCompleted) {
          if (_current) {
            pending.complete(frame);
          } else {
            pending.completeError(StateError('Organization changed'));
          }
        }
      case 'changes':
        if (_resumed &&
            _current &&
            !_busy &&
            frame['organization_id'] == _org) {
          unawaited(_consume(frame, _generation));
        }
    }
    return true;
  }

  String get _key => 'committed.v3.$_origin.$_org.$_uid.$_device';

  void _cancelRetry() {
    _retry?.cancel();
    _retry = null;
    _retryStep = 0;
  }

  void _retryReplay() {
    _replayFailed = true;
    if (_retry != null || !_current || !_replay) return;
    final generation = _generation;
    final delay = Duration(milliseconds: 80 << _retryStep);
    if (_retryStep < 7) _retryStep++;
    _retry = Timer(delay, () {
      _retry = null;
      // Resume from the last durable position. Do not acknowledge a
      // partially applied page or wait for the server's lost-ACK timeout.
      if (generation == _generation && _current && _replayFailed) {
        unawaited(resume());
      }
    });
  }

  Future<void> resume() async {
    if (!_current || !_replay || _busy || _apply == null) return;
    final generation = _generation;
    _busy = true;
    try {
      if (!_resumed) {
        final stored = await readCursor(_key);
        if (generation != _generation || !_current) return;
        if (stored != null) {
          try {
            final cursor = jsonDecode(stored);
            if (cursor is Map &&
                cursor['epoch'] is String &&
                cursor['after'] is int &&
                cursor['after'] >= 0 &&
                cursor['epoch'].length <= 32) {
              _epoch = cursor['epoch'];
              _after = cursor['after'];
            }
          } on FormatException {
            // Missing or corrupt cursor is equivalent to a fresh installation.
          }
        }
      }
      _resumed = true;
      _sendResume();
    } catch (_) {
      if (generation == _generation) {
        _resumed = false;
        _retryReplay();
      }
    } finally {
      if (generation == _generation) _busy = false;
    }
  }

  void _sendResume() {
    _send!({
      'type': 'resume',
      'v': 3,
      'epoch': _epoch,
      'after': _after,
      'include_cursor': true,
    });
  }

  void _ack() {
    _send!({
      'type': 'applied',
      'v': 3,
      'epoch': _epoch,
      'applied_through': _after,
    });
  }

  Future<void> _consume(Frame frame, int generation) async {
    final epoch = frame['epoch'];
    final through = frame['through'];
    final head = frame['head'];
    final reset = frame['reset'] == true;
    final effects = frame['effects'];
    if (epoch is! String ||
        epoch.length > 32 ||
        through is! int ||
        head is! int ||
        through < 0 ||
        through > head ||
        effects is! Map) {
      return;
    }
    _busy = true;
    try {
      if (_epoch == epoch && through == _after && frame['after'] != _after) {
        _ack(); // ACK may have been lost after local commit.
        return;
      }
      if (frame['after'] != _after ||
          (!reset &&
              ((_epoch.isNotEmpty && epoch != _epoch) || through <= _after))) {
        _sendResume();
        return;
      }
      final ids = <String, Set<String>>{};
      for (final entry in effects.entries) {
        if (entry.value != null) {
          ids[entry.key as String] = (entry.value as List)
              .cast<String>()
              .toSet();
        }
      }
      final cursor = frame['last_action_id'];
      await _apply!(
        reset ? {'system'} : effects.keys.cast<String>().toSet(),
        recovery: reset || frame['recovery'] == true,
        entityIds: ids,
        actionHead:
            frame['bootstrap_ids'] == true && cursor is int && cursor >= 0
            ? cursor
            : null,
      );
      if (generation != _generation || !_current) return;
      final stored = await saveCursor(
        _key,
        jsonEncode({'epoch': epoch, 'after': through}),
      );
      if (generation != _generation || !_current) return;
      if (!stored) {
        _retryReplay();
        return;
      }
      _cancelRetry();
      _replayFailed = false;
      _epoch = epoch;
      _after = through;
      _ack();
    } catch (_) {
      if (generation == _generation) _retryReplay();
    } finally {
      if (generation == _generation) _busy = false;
    }
  }

  Future<Frame> request(
    Frame frame,
    Duration timeout,
    Future<void>? cancel,
  ) async {
    final id = const Uuid().v4();
    final completer = Completer<Frame>();
    _pending[id] = completer;
    try {
      cancel?.then((_) {
        if (_pending.remove(id) != null) {
          completer.completeError(StateError('Cancelled'));
        }
      });
      _send!({...frame, 'request_id': id, 'v': 3});
      return await completer.future.timeout(timeout);
    } finally {
      _pending.remove(id);
    }
  }
}

/// Uses Dio's already transformed bytes. This keeps authentication, retry,
/// offline cache, JSON decoding and optimistic concurrency in the same pipeline.
class RealtimeAdapter implements HttpClientAdapter {
  RealtimeAdapter(this._http, this._socket);
  final HttpClientAdapter _http;
  final RealtimeTransport _socket;
  static const _limit = 1024 * 1024;
  static const _headers = {
    'authorization',
    'x-device-id',
    'x-request-id',
    'content-type',
    'content-length',
    'accept',
    'idempotency-key',
    'x-offline-write',
    'if-match',
    'if-unmodified-since',
  };

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    final query = options.method == 'GET';
    final headers = options.headers.map((k, v) => MapEntry(k.toLowerCase(), v));
    final auth = headers['authorization'];
    final length = int.tryParse('${headers['content-length']}');
    Future<ResponseBody> http() =>
        _http.fetch(options, requestStream, cancelFuture);
    if (options.extra[httpOnlyExtraKey] == true ||
        !_socket.canRoute(uri) ||
        !uri.path.startsWith('/api/v1/') ||
        uri.path.startsWith('/api/v1/auth/') ||
        uri.path.contains('/password') ||
        options.responseType != ResponseType.json ||
        auth is! String ||
        !auth.startsWith('Bearer ') ||
        headers.keys.any((k) => !_headers.contains(k)) ||
        !const {
          'GET',
          'POST',
          'PUT',
          'PATCH',
          'DELETE',
        }.contains(options.method) ||
        (requestStream != null &&
            (query ||
                length == null ||
                length > _limit ||
                options.contentType?.split(';').first != 'application/json'))) {
      return http();
    }
    final session = _socket._generation;
    String body = '';
    if (requestStream != null) {
      final buffer = BytesBuilder(copy: false);
      await for (final bytes in requestStream) {
        buffer.add(bytes);
      }
      final bytes = buffer.takeBytes();
      requestStream = Stream.value(bytes);
      if (bytes.length > _limit) return http();
      body = utf8.decode(bytes);
    }
    try {
      if (session != _socket._generation || !_socket._current) {
        throw StateError('Session changed');
      }
      if (options.cancelToken?.isCancelled == true) {
        throw options.cancelToken!.cancelError!;
      }
      if (!query) options.extra[wsCommandSentKey] = true;
      final frame = await _socket.request(
        {
          'type': query ? 'query' : 'command',
          'method': options.method,
          'path': uri.path,
          'query': uri.query,
          'body': body,
          'authorization': auth,
          if (!query)
            'command_id':
                headers['idempotency-key'] ??
                options.extra.putIfAbsent(
                  'wsCommandId',
                  () => const Uuid().v4(),
                ),
          if (!query && headers['x-offline-write'] == '1')
            'x-offline-write': '1',
          for (final k in ['if-match', 'if-unmodified-since', 'x-request-id'])
            if (headers[k] != null) k: headers[k],
        },
        options.receiveTimeout ?? const Duration(seconds: 30),
        cancelFuture,
      );
      if (session != _socket._generation || !_socket._current) {
        throw StateError('Session changed');
      }
      // Only a pre-dispatch refusal permits falling back to HTTP for a write.
      if (frame['unsupported'] == true) {
        options.extra.remove(wsCommandSentKey);
        return http();
      }
      final responseHeaders = (frame['headers'] as Map? ?? {})
          .map<String, List<String>>(
            (key, value) =>
                MapEntry(key.toString().toLowerCase(), [value.toString()]),
          );
      return ResponseBody.fromString(
        frame['body'] as String? ?? '',
        frame['status'] as int,
        headers: responseHeaders,
      );
    } on DioException {
      rethrow;
    } on TimeoutException {
      throw DioException.receiveTimeout(
        timeout: options.receiveTimeout ?? const Duration(seconds: 30),
        requestOptions: options,
      );
    } catch (error) {
      if (options.cancelToken?.isCancelled == true) {
        throw options.cancelToken!.cancelError!;
      }
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'WebSocket interrupted',
        error: error,
      );
    }
  }

  @override
  void close({bool force = false}) => _http.close(force: force);
}
