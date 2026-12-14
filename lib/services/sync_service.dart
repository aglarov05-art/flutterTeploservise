import 'dart:async';
import 'dart:developer' as dev;
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../repositories/sync_repository.dart';
import 'base_api_service.dart';
import 'data_sync_service.dart';
import 'device_id_service.dart';
import 'offline_cache_interceptor.dart';
import 'realtime_service.dart';

final syncServiceProvider = Provider<SyncService>((ref) {
  final dio = ref.watch(dioProvider);
  final syncRepo = ref.watch(syncRepositoryProvider);
  final dataSyncService = ref.watch(dataSyncServiceProvider);
  final deviceService = ref.watch(deviceIdServiceProvider);
  final realtimeService = ref.watch(realtimeServiceProvider);
  final service = SyncService(dio, syncRepo, dataSyncService, deviceService, realtimeService);

  service.start();
  ref.onDispose(() => service.dispose());
  return service;
});

/// HTTP-based incremental sync using the `GET /sync/incremental` endpoint.
/// Fetches action_log entries since the last known cursor and processes them
/// through DataSyncService.
class SyncService {
  final Dio _dio;
  final SyncRepository _syncRepo;
  final DataSyncService _dataSyncService;
  final DeviceIdService _deviceService;
  final RealtimeService _realtimeService;

  Future<void>? _running;
  bool _runAgain = false;
  bool _disposed = false;

  /// Maximum observed position for diagnostics. Only replayKey is a contiguous
  /// server-scanned checkpoint, irrespective of live arrival order.
  static const String replayKey = 'scanned_action_cursor';
  static const String cursorKey = 'global_sync_cursor';
  static const String _cursorKey = cursorKey;

  StreamSubscription<bool>? _connectionSub;
  StreamSubscription<void>? _recoverySub;

  SyncService(this._dio, this._syncRepo, this._dataSyncService, this._deviceService, this._realtimeService);

  void start() {
    if (_disposed || _connectionSub != null) return;
    _connectionSub = _realtimeService.connectionState.listen((connected) {
      if (connected) unawaited(incrementalSync());
    });
    _recoverySub = _dataSyncService.recoveryRequests.listen((_) {
      unawaited(incrementalSync());
    });
  }

  void dispose() {
    _disposed = true;
    _connectionSub?.cancel();
    _recoverySub?.cancel();
    _connectionSub = null;
    _recoverySub = null;
  }

  /// Reconnect, foreground and a delivery failure can overlap. All callers
  /// await one run, plus a final pass for requests received mid-page.
  Future<void> incrementalSync() {
    if (_disposed) return Future.value();
    final running = _running;
    if (running != null) {
      _runAgain = true;
      return running;
    }
    return _running = _drain();
  }

  Future<void> _drain() async {
    try {
      do {
        _runAgain = false;
        await _runPages();
      } while (_runAgain && !_disposed);
    } finally {
      _running = null;
    }
  }

  Future<int?> _checkpoint() => _syncRepo.transaction(
    () async => await _syncRepo.getSyncCursor(replayKey) ?? await _syncRepo.getSyncCursor(_cursorKey),
  );

  Future<void> _runPages() async {
    try {
      final deviceId = await _deviceService.getDeviceId();
      if (_disposed) return;
      final generation = _syncRepo.replayGeneration;
      bool stale() {
        if (generation != _syncRepo.replayGeneration) _runAgain = true;
        return _disposed || generation != _syncRepo.replayGeneration;
      }

      var cursor = await _checkpoint();
      dev.log('📥 [SyncService] Starting incremental sync from cursor=$cursor', name: 'SYNC');

      bool hasMore = true;
      int totalProcessed = 0;

      while (hasMore && !_disposed) {
        final queryParams = <String, dynamic>{'device_id': deviceId, 'include_origin': true};
        if (cursor != null && cursor > 0) {
          queryParams['last_sync_action_id'] = cursor;
        }

        final response = await _dio.get(
          '/sync/incremental',
          queryParameters: queryParams,
          options: Options(extra: const {offlineBypassExtraKey: true}),
        );
        if (stale() || response.data is! Map) {
          break;
        }
        final data = Map<String, dynamic>.from(response.data as Map);

        final actions = data['actions'];
        if (actions is! List) return;
        hasMore = data['has_more'] as bool? ?? false;
        final nextSyncId = data['next_sync_id'];

        dev.log(
          '[SyncService] Received ${actions.length} actions, hasMore=$hasMore, nextSyncId=$nextSyncId',
          name: 'SYNC',
        );

        // BATCH MODE: suppress per-action UI refreshes, fire once after all actions
        _dataSyncService.enterBatchMode();
        try {
          for (final action in actions) {
            if (stale() || action is! Map) return;
            final applied = await _dataSyncService.processAction(Map<String, dynamic>.from(action));
            if (!applied) {
              // Do not checkpoint the page over a failed write. Retry from
              // the last successfully persisted action on the next sync.
              dev.log('[SyncService] Action failed, stopping page', name: 'SYNC');
              return;
            }
            totalProcessed++;
          }
        } finally {
          _dataSyncService.exitBatchMode();
        }

        // Update cursor & guard against infinite loop if cursor fails to advance
        if (stale()) return;
        final newCursor = _parseInt(nextSyncId);
        if (newCursor != null && newCursor > 0) {
          if (cursor != null && newCursor <= cursor) {
            dev.log(
              '[SyncService] next_sync_id=$newCursor did not advance past cursor=$cursor',
              name: 'SYNC',
            );
            break;
          }
          cursor = newCursor;
          await _syncRepo.transaction(() async {
            if (stale()) return;
            await _syncRepo.updateSyncCursor(_cursorKey, newCursor);
            await _syncRepo.updateSyncCursor(replayKey, newCursor);
          });
          if (stale()) return;
          _dataSyncService.syncCursorFromHttp(newCursor);
        } else if (hasMore) {
          dev.log('⚠️ [SyncService] Missing next_sync_id while hasMore=true; stopping loop', name: 'SYNC');
          break;
        }
      }

      dev.log(
        '✅ [SyncService] Incremental sync complete: processed $totalProcessed actions, cursor=$cursor',
        name: 'SYNC',
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        dev.log('🔒 [SyncService] Incremental sync unauthorized (401). Stopping.', name: 'SYNC');
        // The AuthInterceptor will handle logout if a token was actually sent.
        return;
      }
      dev.log(
        '❌ [SyncService] Incremental sync HTTP error: ${e.response?.statusCode} ${e.message}',
        name: 'SYNC',
      );
    } catch (e) {
      dev.log('❌ [SyncService] Incremental sync failed: $e', name: 'SYNC');
    }
  }

  /// Check if there's a gap between what WS reported and our local cursor.
  /// If yes, trigger an incremental sync to fill the gap and return `true`.
  Future<bool> checkAndFillGap(int? lastWSActionLogId) async {
    if (_disposed || lastWSActionLogId == null) return false;

    final localCursor = await _checkpoint();
    if (localCursor == null || lastWSActionLogId > localCursor) {
      final gap = (localCursor ?? 0) > 0 ? lastWSActionLogId - localCursor! : lastWSActionLogId;
      dev.log(
        '⚠️ [SyncService] Gap detected! Local cursor=$localCursor, WS last=$lastWSActionLogId (gap=$gap actions)',
        name: 'SYNC',
      );
      await incrementalSync();
      return true;
    }
    return false;
  }

  int? _parseInt(dynamic value) {
    if (value is int) return value;
    if (value is String) return int.tryParse(value);
    return null;
  }
}
