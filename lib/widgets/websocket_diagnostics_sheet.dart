import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/api_models.dart';
import '../providers/user_presence_provider.dart';
import '../providers/connectivity_provider.dart';
import '../utils/network_errors.dart';
import '../repositories/sync_repository.dart';
import '../services/base_api_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/realtime_service.dart';
import '../services/realtime_transport.dart';
import '../services/sync_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'user_avatar_widget.dart';

/// Открывает модальную панель диагностики WebSocket-соединений.
Future<void> showWebSocketDiagnosticsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const WebSocketDiagnosticsSheet(),
  );
}

/// Человекочитаемое описание причины разрыва WebSocket.
class WsReasonInfo {
  final String label;
  final String hint;
  final bool isNormal;

  const WsReasonInfo({
    required this.label,
    required this.hint,
    this.isNormal = false,
  });
}

/// Переводит технический код разрыва WebSocket в понятное русское описание.
WsReasonInfo describeDisconnectReason(String rawReason) {
  final r = rawReason.trim().isEmpty ? 'unknown' : rawReason.trim();
  switch (r) {
    case 'client_disconnect_1000':
      return const WsReasonInfo(
        label: 'Штатное закрытие',
        hint: 'Приложение корректно закрыло соединение (код 1000)',
        isNormal: true,
      );
    case 'client_disconnect_1001':
      return const WsReasonInfo(
        label: 'Выход или сворачивание',
        hint: 'Пользователь вышел или переключил приложение (код 1001)',
        isNormal: true,
      );
    case 'client_disconnect_1005':
      return const WsReasonInfo(
        label: 'Закрыто без кода',
        hint:
            'Клиент закрыл соединение без статуса (код 1005). Если обновления не приходят, нажмите «Переподключиться».',
      );
    case 'client_disconnect_1006':
      return const WsReasonInfo(
        label: 'Обрыв сети / фон',
        hint:
            'Потеря интернета или ОС усыпила приложение в фоне (код 1006). Проверьте сеть и нажмите «Переподключиться».',
      );
    case 'client_disconnect_1008':
      return const WsReasonInfo(
        label: 'Отклонено политикой',
        hint:
            'Сервер разорвал соединение из-за прав или токена (код 1008). Выйдите из аккаунта и войдите повторно.',
      );
    case 'client_disconnect_1011':
      return const WsReasonInfo(
        label: 'Внутренняя ошибка сокета',
        hint:
            'Сбой обработки соединения на сервере (код 1011). Повторите попытку через минуту или обратитесь в поддержку.',
      );
    case 'keepalive_timeout':
      return const WsReasonInfo(
        label: 'Таймаут связи (нет ping)',
        hint:
            'Устройство перестало отвечать — вероятно, пропала сеть. Проверьте подключение и нажмите «Переподключиться».',
      );
    case 'unknown':
      return const WsReasonInfo(
        label: 'Причина не указана',
        hint: 'Соединение закрылось без детализации',
      );
  }
  if (r.startsWith('client_disconnect_')) {
    final code = r.substring('client_disconnect_'.length);
    return WsReasonInfo(
      label: 'Отключение клиента (код $code)',
      hint: 'Соединение закрыто со стороны устройства',
    );
  }
  if (r.startsWith('error_')) {
    return WsReasonInfo(
      label: 'Ошибка соединения',
      hint: r.substring('error_'.length),
    );
  }
  return WsReasonInfo(
    label: r,
    hint: 'Техническое событие WebSocket',
  );
}

/// Сокращает длинный UUID устройства до 8 символов для аккуратного отображения.
String shortDeviceId(String? deviceId) {
  final raw = (deviceId ?? '').trim();
  if (raw.isEmpty) return '—';
  if (raw.length <= 8) return raw;
  return raw.substring(0, 8);
}

/// Формирует понятную подпись устройства (модель + ОС) вместо сырого UUID.
String formatWsDeviceLabel({
  String? model,
  String? os,
  String? type,
}) {
  final parts = <String>[];
  final m = (model ?? '').trim();
  final o = (os ?? '').trim();
  final t = (type ?? '').trim();

  if (m.isNotEmpty) parts.add(m);
  if (o.isNotEmpty) parts.add(o);
  if (parts.isNotEmpty) return parts.join(' · ');

  final isIosClient = defaultTargetPlatform == TargetPlatform.iOS;
  switch (t.toLowerCase()) {
    case 'ios':
      return 'iPhone / iPad';
    case 'android':
      return isIosClient ? 'Мобильное устройство' : 'Android-устройство';
    case 'windows':
      return isIosClient ? 'Настольный клиент' : 'Windows ПК';
    case 'macos':
      return isIosClient ? 'Настольный клиент' : 'macOS';
    case 'phone':
      return 'Смартфон';
    case 'tablet':
      return 'Планшет';
    case 'desktop':
      return 'Компьютер';
    default:
      return t.isNotEmpty ? t : 'Устройство';
  }
}

/// Форматирует ISO-метку времени в локальный формат `dd.MM HH:mm:ss`.
String formatWsTimestamp(String? raw) {
  final s = (raw ?? '').trim();
  if (s.isEmpty) return '—';
  try {
    // Сервер сохраняет UTC без суффикса Z — считаем naive-даты UTC.
    final normalized =
        (s.endsWith('Z') || RegExp(r'[+-]\d{2}:\d{2}$').hasMatch(s))
            ? s
            : '${s}Z';
    final dt = DateTime.parse(normalized).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.day)}.${two(dt.month)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  } catch (_) {
    return s.length >= 19 ? s.substring(0, 19).replaceFirst('T', ' ') : s;
  }
}

String _replayStatus(ReplayDiagnostics replay) => switch (replay.phase) {
  ReplayPhase.waiting => 'Ждём подключения к журналу изменений v3',
  ReplayPhase.disabled => 'Сервер не включил журнал изменений v3',
  ReplayPhase.wrongOrganization => 'Подключение относится к другой организации',
  ReplayPhase.subscribed => replay.applied == 0
      ? 'Подписка v3 запрошена, ждём изменений'
      : 'Последние полученные изменения v3 применены',
  ReplayPhase.applying => 'Применяем изменения v3 на устройстве',
  ReplayPhase.catchingUp => 'Ждём следующую часть изменений v3',
  ReplayPhase.invalidPage => 'Некорректный пакет v3, ждём повторной доставки',
  ReplayPhase.retrying => 'Повторяем синхронизацию v3. ${switch (replay.issue) {
    ReplayIssue.readCursor => 'Не удалось прочитать позицию в журнале',
    ReplayIssue.request => 'Не удалось запросить изменения',
    ReplayIssue.gap => 'Пропущена часть изменений',
    ReplayIssue.decode => 'Не удалось разобрать пакет',
    ReplayIssue.apply => 'Не удалось применить изменения на устройстве',
    ReplayIssue.access => 'Сервер отказал в доступе',
    ReplayIssue.network => 'Нет ответа от сервера',
    ReplayIssue.server => 'Сервер вернул ошибку',
    ReplayIssue.saveCursor => 'Не удалось сохранить позицию в журнале',
    ReplayIssue.acknowledge => 'Не удалось отправить подтверждение',
    null => 'Ждём ответа сервера',
  }}',
};

/// Информативная панель диагностики WebSocket-соединений организации.
class WebSocketDiagnosticsSheet extends ConsumerStatefulWidget {
  /// Опциональный загрузчик для unit/widget-тестов.
  final Future<Map<String, dynamic>> Function()? statsLoader;

  /// Опциональный список пользователей для legacy fallback в тестах.
  final List<APIUserResponse>? fallbackUsers;

  /// Опциональный загрузчик `global_sync_cursor` для unit/widget-тестов.
  final Future<int?> Function()? cursorLoader;

  const WebSocketDiagnosticsSheet({
    super.key,
    this.statsLoader,
    this.fallbackUsers,
    this.cursorLoader,
  });

  @override
  ConsumerState<WebSocketDiagnosticsSheet> createState() =>
      _WebSocketDiagnosticsSheetState();
}

class _WebSocketDiagnosticsSheetState
    extends ConsumerState<WebSocketDiagnosticsSheet> {
  late Future<Map<String, dynamic>> _future;
  bool _isRefreshing = false;
  int? _syncCursor;
  StreamSubscription<bool>? _wsConnSub;
  StreamSubscription<void>? _wsDiagSub;
  StreamSubscription<List<RealtimeDomainEvent>>? _rtPresenceSub;

  @override
  void initState() {
    super.initState();
    _future = _fetchStats();
    _loadLocalCursor();

    final ws = ref.read(realtimeServiceProvider);
    _wsConnSub = ws.connectionState.listen((_) {
      if (mounted) {
        setState(() {});
        _loadLocalCursor();
      }
    });
    _wsDiagSub = ws.onDiagnosticsChanged.listen((_) {
      if (mounted) {
        setState(() {});
        _loadLocalCursor();
      }
    });
    _rtPresenceSub = ref
        .read(realtimeEventBusProvider)
        .onEntitiesCoalesced(
          const {'presence', 'user'},
        )
        .listen((_) {
      if (!mounted || widget.statsLoader != null) return;
      _refresh();
    });
  }

  @override
  void dispose() {
    _wsConnSub?.cancel();
    _wsDiagSub?.cancel();
    _rtPresenceSub?.cancel();
    super.dispose();
  }

  Future<void> _loadLocalCursor() async {
    try {
      final cursor = widget.cursorLoader != null
          ? await widget.cursorLoader!()
          : await ref
              .read(syncRepositoryProvider)
              .getSyncCursor(SyncService.cursorKey);
      if (mounted && cursor != _syncCursor) {
        setState(() => _syncCursor = cursor);
      }
    } catch (_) {
      // В изолированных widget-тестах SQLite может быть не инициализирован.
    }
  }

  Future<Map<String, dynamic>> _fetchStats() async {
    if (widget.statsLoader != null) {
      return widget.statsLoader!();
    }
    if (ref.read(isOfflineProvider)) return const {'local_only': true};
    final resp = await ref.read(dioProvider).get('/admin/websocket/stats');
    if (resp.data is Map) {
      return Map<String, dynamic>.from(resp.data as Map);
    }
    return <String, dynamic>{};
  }

  Future<void> _refresh() async {
    if (_isRefreshing) return;
    _loadLocalCursor();
    setState(() {
      _isRefreshing = true;
      _future = _fetchStats();
    });
    try {
      await _future;
    } catch (_) {
      // Ошибка отобразится через FutureBuilder
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      }
    }
  }

  void _copyDeviceId(String deviceId) {
    if (deviceId.isEmpty) return;
    Clipboard.setData(ClipboardData(text: deviceId));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('ID устройства скопирован: ${shortDeviceId(deviceId)}…'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sheetBg = Theme.of(context).scaffoldBackgroundColor;
    final cardBg = theme.colorScheme.surface;
    final borderColor = AppTheme.glassBorder(context);
    final subtleText = theme.colorScheme.onSurface.withAlpha(145);

    return Container(
      height: MediaQuery.of(context).size.height * 0.84,
      decoration: BoxDecoration(
        color: sheetBg,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurface.withAlpha(55),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Expanded(
            child: FutureBuilder<Map<String, dynamic>>(
              future: _future,
              builder: (ctx, snap) {
                final data = snap.hasData ? snap.data! : null;
                final summary = (data?['summary'] as Map?)
                    ?.cast<String, dynamic>();
                final redisConnected = summary?['redis_connected'] as bool?;
                final workerId = summary?['worker_id']?.toString();

                return Column(
                  children: [
                    _buildHeader(
                      context,
                      redisConnected: redisConnected,
                      workerId: workerId,
                      subtleText: subtleText,
                    ),
                    Divider(height: 0.75, thickness: 0.75, color: borderColor),
                    Expanded(
                      child: _buildBody(
                        context,
                        snap: snap,
                        cardBg: cardBg,
                        borderColor: borderColor,
                        subtleText: subtleText,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context, {
    required bool? redisConnected,
    required String? workerId,
    required Color subtleText,
  }) {
    final fullWorker =
        (workerId != null && workerId.trim().isNotEmpty) ? workerId.trim() : null;
    final compact = MediaQuery.sizeOf(context).width < 440;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IosSquircleIcon(
                icon: Icons.hub_outlined,
                color: Colors.teal,
                size: 36,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  compact ? 'Связь с сервером' : 'Диагностика WebSocket',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.25,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _isRefreshing
                  ? const SizedBox(
                      width: 34,
                      height: 34,
                      child: Padding(
                        padding: EdgeInsets.all(8),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : IosCircleIconButton(
                      icon: Icons.refresh_rounded,
                      tooltip: 'Обновить',
                      size: 32,
                      iconSize: 18,
                      onPressed: _refresh,
                    ),
              const SizedBox(width: 6),
              IosCircleIconButton(
                icon: Icons.close_rounded,
                tooltip: 'Закрыть',
                size: 32,
                iconSize: 18,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (redisConnected != null)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: fullWorker == null
                  ? null
                  : () => _copyDeviceId(fullWorker),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: redisConnected
                              ? AppTheme.green(context)
                              : AppTheme.orange(context),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        redisConnected
                            ? 'Redis активен${fullWorker != null ? ' · узел $fullWorker' : ''}'
                            : 'Локальный режим (без Redis)${fullWorker != null ? ' · узел $fullWorker' : ''}',
                        style: TextStyle(
                          fontSize: 12,
                          color: subtleText,
                          height: 1.35,
                        ),
                      ),
                    ),
                    if (fullWorker != null) ...[
                      const SizedBox(width: 4),
                      Icon(Icons.copy_rounded, size: 13, color: subtleText),
                    ],
                  ],
                ),
              ),
            )
          else
            Text(
              'Состояние соединений вашей организации',
              style: TextStyle(fontSize: 12, color: subtleText),
            ),
        ],
      ),
    );
  }

  Widget _buildLocalClientCard(
    BuildContext context, {
    required Color cardBg,
    required Color borderColor,
    required Color subtleText,
  }) {
    final ws = ref.read(realtimeServiceProvider);
    final connected = ws.isConnected;
    final replay = ref.read(realtimeTransportProvider).diagnostics;
    final statusColor = !connected
        ? AppTheme.orange(context)
        : switch (replay.phase) {
            ReplayPhase.subscribed when replay.applied > 0 => AppTheme.green(context),
            ReplayPhase.subscribed || ReplayPhase.applying || ReplayPhase.catchingUp =>
              AppTheme.accent(context),
            _ => AppTheme.orange(context),
          };
    final cursorText = _syncCursor != null ? '#$_syncCursor' : '—';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor, width: 0.75),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Локальный клиент WebSocket',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
              ),
              IosStatusPill(
                label: connected ? 'Подключён' : 'Отключён',
                color: statusColor,
              ),
            ],
          ),
          if (connected) ...[
            const SizedBox(height: 10),
            Text(_replayStatus(replay), style: TextStyle(color: statusColor)),
            if (replay.received > 0 || replay.retries > 0)
              Text(
                'Пакеты v3 за это соединение · получено ${replay.received} · '
                'применено ${replay.applied} · повторных запросов ${replay.retries}',
                style: TextStyle(color: subtleText, fontSize: 12),
              ),
            if (replay.lastReceived != null)
              Text(
                'Получен пакет ${formatWsTimestamp(replay.lastReceived?.toIso8601String())}'
                '\nПоследнее применение ${formatWsTimestamp(replay.lastApplied?.toIso8601String())}'
                '${replay.lastApplyTime == null ? '' : ' · ${replay.lastApplyTime!.inMilliseconds} мс'}',
                style: TextStyle(color: subtleText, fontSize: 12),
              ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            children: [
              _LocalMetricItem(
                label: 'Входящих событий',
                value: '${ws.incomingEventsCount}',
                subtleText: subtleText,
              ),
              _LocalMetricItem(
                label: 'Подтверждено ACK',
                value: '${ws.ackedMessagesCount}',
                subtleText: subtleText,
              ),
              _LocalMetricItem(
                label: 'Курсор синхронизации',
                value: cursorText,
                subtleText: subtleText,
              ),
            ],
          ),
          if (!connected) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    key: const Key('ws_reconnect_now_btn'),
                    onPressed: () {
                      ws.reconnectNow();
                      _refresh();
                    },
                    icon: const Icon(Icons.sync_rounded, size: 17),
                    label: const Text('Переподключиться'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required AsyncSnapshot<Map<String, dynamic>> snap,
    required Color cardBg,
    required Color borderColor,
    required Color subtleText,
  }) {
    if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
      return const Center(child: CircularProgressIndicator());
    }

    if (snap.data?['local_only'] == true ||
        (snap.hasError && widget.statsLoader == null && isNetworkError(snap.error!))) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _buildLocalClientCard(context, cardBg: cardBg, borderColor: borderColor, subtleText: subtleText),
          const SizedBox(height: 12),
          const Text('Без сети показано состояние этого устройства. Проверьте подключение и обновите диагностику.'),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const Key('ws_offline_retry_btn'),
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Повторить проверку'),
            ),
          ),
        ],
      );
    }
    if (snap.hasError) {
      final err = snap.error;
      final msg = err is DioException && err.response?.data is Map
          ? (err.response?.data['detail'] ?? err.message)
          : '$err';
      return IosEmptyState(
        icon: Icons.cloud_off_rounded,
        iconColor: AppTheme.red(context),
        title: 'Не удалось загрузить диагностику',
        subtitle: '$msg',
        action: FilledButton.icon(
          onPressed: _refresh,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Повторить'),
        ),
      );
    }

    final data = snap.data ?? <String, dynamic>{};
    final parsed = _parsePayload(data);
    final journal = (data['summary'] as Map?)?['journal'] as Map?;

    return RefreshIndicator(
      onRefresh: _refresh,
      child: IosAdaptiveBody(
        addDesktopPadding: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
            children: [
              _kpiRow(
                _KpiCard(
                  label: 'Сотрудников онлайн',
                  value: parsed.onlineUsers,
                  icon: Icons.people_alt_outlined,
                  accent: AppTheme.green(context),
                ),
                _KpiCard(
                  label: 'Устройств в сети',
                  value: parsed.onlineDevices,
                  icon: Icons.devices_outlined,
                  accent: AppTheme.accent(context),
                ),
              ),
              const SizedBox(height: 10),
              _kpiRow(
                _KpiCard(
                  label: 'В очереди доставки',
                  value: parsed.pendingMessages,
                  icon: Icons.mark_chat_unread_outlined,
                  accent: AppTheme.orange(context),
                ),
                _KpiCard(
                  label: 'Разрывов связи',
                  value: parsed.totalDisconnects,
                  icon: Icons.link_off_rounded,
                  accent: AppTheme.red(context),
                ),
              ),

              if (journal != null) ...[
                const SizedBox(height: 12),
                ListTile(
                  leading: Icon(journal['active'] == true
                      ? Icons.sync_rounded : Icons.sync_disabled_rounded),
                  title: Text(journal['active'] == true
                      ? 'Журнал изменений · текущий процесс'
                      : 'Восстановление из журнала отключено'),
                  subtitle: Text(
                    'Подключено ${journal['connected']} · ждут подтверждения ${journal['awaiting_ack']}'
                    '\nСамое долгое ожидание ${journal['oldest_ack_ms']} мс',
                  ),
                ),
              ],
              // ── Раздел 1: Сейчас онлайн ──
              const SizedBox(height: 22),
              _SectionTitle(
                title: 'Сейчас онлайн',
                count: parsed.connections.length,
              ),
              const SizedBox(height: 8),
              if (parsed.connections.isEmpty)
                _EmptyBanner(
                  icon: Icons.wifi_tethering_off_rounded,
                  color: subtleText,
                  title: 'Нет активных подключений',
                  subtitle:
                      'Ни одно устройство вашей организации сейчас не держит WebSocket-канал.',
                )
              else
                ...parsed.connections.map(
                  (conn) => _OnlineUserCard(
                    conn: conn,
                    cardBg: cardBg,
                    subtleText: subtleText,
                    onCopyDeviceId: _copyDeviceId,
                  ),
                ),

              // ── Раздел 2: Причины отключений ──
              const SizedBox(height: 20),
              _SectionTitle(
                title: 'Причины отключений',
                count: parsed.reasons.length,
              ),
              const SizedBox(height: 8),
              if (parsed.reasons.isEmpty)
                _EmptyBanner(
                  icon: Icons.verified_outlined,
                  color: AppTheme.green(context),
                  title: 'Разрывов не зафиксировано',
                  subtitle:
                      'Соединения работают стабильно с момента последнего запуска сервера.',
                )
              else
                ...parsed.reasons.map(
                  (r) => _ReasonCard(
                    item: r,
                    subtleText: subtleText,
                  ),
                ),

              // ── Раздел 3: Локальная диагностика клиента (живые счётчики и курсор) ──
              const SizedBox(height: 20),
              _buildLocalClientCard(
                context,
                cardBg: cardBg,
                borderColor: borderColor,
                subtleText: subtleText,
              ),

              // ── Раздел 4: Последние отключения ──
              if (parsed.recentDisconnects.isNotEmpty) ...[
                const SizedBox(height: 20),
                _SectionTitle(
                  title: 'Последние отключения',
                  count: parsed.recentDisconnects.length,
                ),
                const SizedBox(height: 8),
                ...parsed.recentDisconnects.map(
                  (ev) => _DisconnectEventCard(
                    event: ev,
                    subtleText: subtleText,
                    onCopyDeviceId: _copyDeviceId,
                  ),
                ),
              ],

              // ── Подсказка ──
              const SizedBox(height: 20),
              IosGlassCard(
                tintColor: AppTheme.accent(context),
                padding: const EdgeInsets.all(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: AppTheme.accent(context),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Отображаются только сотрудники вашей организации. '
                        'Код 1006 обычно появляется при сворачивании приложения на телефоне '
                        'или переключении между Wi-Fi и мобильной сетью — переподключение '
                        'происходит автоматически.',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: subtleText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
  }

  /// Разбирает как новый расширенный ответ сервера, так и legacy-формат.
  _ParsedWsDiagnostics _parsePayload(Map<String, dynamic> data) {
    final summary = (data['summary'] as Map?)?.cast<String, dynamic>();
    final activeLegacy =
        (data['active_connections'] as Map?)?.cast<String, dynamic>() ?? {};
    final disconnectLegacy =
        (data['disconnect_stats'] as Map?)?.cast<String, dynamic>() ?? {};
    final pendingLegacy =
        (data['pending_messages'] as Map?)?.cast<String, dynamic>() ?? {};

    // Обогащение из локального списка сотрудников (только если пришёл legacy-ответ)
    Map<int, APIUserResponse> localUsers = {};
    final hasRichConnections = data['connections'] is List;
    final hasRichRecent = data['recent_disconnects'] is List;
    if (!hasRichConnections || !hasRichRecent) {
      final list = widget.fallbackUsers ??
          (widget.statsLoader == null
              ? ref.read(usersWithPresenceProvider).users
              : const <APIUserResponse>[]);
      localUsers = {for (final u in list) u.id: u};
    }

    // 1. Активные подключения
    final connections = <_WsUserConnection>[];
    if (hasRichConnections) {
      for (final item in (data['connections'] as List).whereType<Map>()) {
        final m = item.cast<String, dynamic>();
        final devs = (m['devices'] as List? ?? [])
            .whereType<Map>()
            .map((d) {
              final dm = d.cast<String, dynamic>();
              return _WsDevice(
                deviceId: dm['device_id']?.toString() ?? '',
                model: dm['device_model']?.toString(),
                os: dm['device_os']?.toString(),
                type: dm['device_type']?.toString(),
                pendingCount: (dm['pending_count'] as num?)?.toInt() ?? 0,
              );
            })
            .toList();
        connections.add(
          _WsUserConnection(
            userId: (m['user_id'] as num?)?.toInt() ?? 0,
            fullName: (m['full_name']?.toString().trim().isNotEmpty == true)
                ? m['full_name'].toString().trim()
                : 'Пользователь #${m['user_id']}',
            username: m['username']?.toString(),
            role: m['role']?.toString() ?? 'GUEST',
            roleLabel: m['role_label']?.toString() ?? '',
            position: m['position']?.toString(),
            avatarUrl: m['avatar_url']?.toString(),
            devices: devs,
          ),
        );
      }
    } else {
      final usersMap =
          (activeLegacy['users'] as Map?)?.cast<String, dynamic>() ?? {};
      for (final entry in usersMap.entries) {
        final uid = int.tryParse(entry.key) ?? 0;
        final cached = localUsers[uid];
        final devs = (entry.value as List? ?? [])
            .map((d) => d.toString())
            .map(
              (did) => _WsDevice(
                deviceId: did,
                pendingCount: (pendingLegacy[did] as num?)?.toInt() ?? 0,
              ),
            )
            .toList();
        connections.add(
          _WsUserConnection(
            userId: uid,
            fullName: _nameFromCachedUser(cached, uid),
            username: cached?.username,
            role: cached?.role.toJson() ?? 'GUEST',
            roleLabel: cached?.role.title ?? '',
            position: cached?.position,
            avatarUrl: cached?.avatarUrl,
            devices: devs,
          ),
        );
      }
    }

    // 2. Сводка причин отключений
    final reasons = <_WsReasonSummary>[];
    if (data['reasons_summary'] is List) {
      for (final item in (data['reasons_summary'] as List).whereType<Map>()) {
        final m = item.cast<String, dynamic>();
        final code = m['code']?.toString() ?? 'unknown';
        final fallback = describeDisconnectReason(code);
        reasons.add(
          _WsReasonSummary(
            code: code,
            label: m['label']?.toString().isNotEmpty == true
                ? m['label'].toString()
                : fallback.label,
            hint: m['hint']?.toString().isNotEmpty == true
                ? m['hint'].toString()
                : fallback.hint,
            count: (m['count'] as num?)?.toInt() ?? 0,
            isNormal: fallback.isNormal,
          ),
        );
      }
    } else {
      final byReason = (disconnectLegacy['stats_by_reason'] as Map?)
              ?.cast<String, dynamic>() ??
          {};
      for (final entry in byReason.entries) {
        final info = describeDisconnectReason(entry.key);
        reasons.add(
          _WsReasonSummary(
            code: entry.key,
            label: info.label,
            hint: info.hint,
            count: (entry.value as num?)?.toInt() ?? 0,
            isNormal: info.isNormal,
          ),
        );
      }
      reasons.sort((a, b) => b.count.compareTo(a.count));
    }

    // 3. Последние отключения
    final recent = <_WsDisconnectEvent>[];
    if (hasRichRecent) {
      for (final item
          in (data['recent_disconnects'] as List).whereType<Map>()) {
        final m = item.cast<String, dynamic>();
        final code = m['reason']?.toString() ?? 'unknown';
        final fallback = describeDisconnectReason(code);
        recent.add(
          _WsDisconnectEvent(
            userId: (m['user_id'] as num?)?.toInt(),
            fullName: (m['full_name']?.toString().trim().isNotEmpty == true)
                ? m['full_name'].toString().trim()
                : 'Пользователь #${m['user_id'] ?? '?'}',
            username: m['username']?.toString(),
            deviceId: m['device_id']?.toString() ?? '',
            deviceModel: m['device_model']?.toString(),
            deviceOs: m['device_os']?.toString(),
            deviceType: m['device_type']?.toString(),
            reasonCode: code,
            reasonLabel: m['reason_label']?.toString().isNotEmpty == true
                ? m['reason_label'].toString()
                : fallback.label,
            reasonHint: m['reason_hint']?.toString().isNotEmpty == true
                ? m['reason_hint'].toString()
                : fallback.hint,
            isNormal: fallback.isNormal,
            timestamp: m['timestamp']?.toString(),
          ),
        );
      }
    } else {
      final legacyList = (disconnectLegacy['recent_disconnects'] as List? ?? [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList()
          .reversed
          .take(20);
      for (final m in legacyList) {
        final uid = (m['user_id'] as num?)?.toInt();
        final cached = uid != null ? localUsers[uid] : null;
        final code = m['reason']?.toString() ?? 'unknown';
        final info = describeDisconnectReason(code);
        recent.add(
          _WsDisconnectEvent(
            userId: uid,
            fullName: _nameFromCachedUser(cached, uid ?? 0),
            username: cached?.username,
            deviceId: m['device_id']?.toString() ?? '',
            reasonCode: code,
            reasonLabel: info.label,
            reasonHint: info.hint,
            isNormal: info.isNormal,
            timestamp: m['timestamp']?.toString(),
          ),
        );
      }
    }

    final onlineUsers = (summary?['online_users'] as num?)?.toInt() ??
        (activeLegacy['total_users'] as num?)?.toInt() ??
        connections.length;
    final onlineDevices = (summary?['online_devices'] as num?)?.toInt() ??
        (activeLegacy['total_devices'] as num?)?.toInt() ??
        connections.fold<int>(0, (acc, c) => acc + c.devices.length);
    final pendingMessages = (summary?['pending_messages'] as num?)?.toInt() ??
        (disconnectLegacy['pending_messages_count'] as num?)?.toInt() ??
        0;
    final totalDisconnects = (summary?['total_disconnects'] as num?)?.toInt() ??
        (disconnectLegacy['total_disconnects'] as num?)?.toInt() ??
        recent.length;

    return _ParsedWsDiagnostics(
      onlineUsers: onlineUsers,
      onlineDevices: onlineDevices,
      pendingMessages: pendingMessages,
      totalDisconnects: totalDisconnects,
      connections: connections,
      reasons: reasons,
      recentDisconnects: recent,
    );
  }

  String _nameFromCachedUser(APIUserResponse? u, int uid) {
    if (u == null) return 'Пользователь #$uid';
    final parts = [u.lastName?.trim() ?? '', u.firstName?.trim() ?? '']
        .where((s) => s.isNotEmpty)
        .toList();
    if (parts.isNotEmpty) return parts.join(' ');
    if (u.fullName?.trim().isNotEmpty == true) return u.fullName!.trim();
    return u.username;
  }
}

// ═══════════════════════════════════════════════════
// Внутренние модели и подвиджеты
// ═══════════════════════════════════════════════════

class _ParsedWsDiagnostics {
  final int onlineUsers;
  final int onlineDevices;
  final int pendingMessages;
  final int totalDisconnects;
  final List<_WsUserConnection> connections;
  final List<_WsReasonSummary> reasons;
  final List<_WsDisconnectEvent> recentDisconnects;

  const _ParsedWsDiagnostics({
    required this.onlineUsers,
    required this.onlineDevices,
    required this.pendingMessages,
    required this.totalDisconnects,
    required this.connections,
    required this.reasons,
    required this.recentDisconnects,
  });
}

class _WsUserConnection {
  final int userId;
  final String fullName;
  final String? username;
  final String role;
  final String roleLabel;
  final String? position;
  final String? avatarUrl;
  final List<_WsDevice> devices;

  const _WsUserConnection({
    required this.userId,
    required this.fullName,
    this.username,
    required this.role,
    required this.roleLabel,
    this.position,
    this.avatarUrl,
    required this.devices,
  });
}

class _WsDevice {
  final String deviceId;
  final String? model;
  final String? os;
  final String? type;
  final int pendingCount;

  const _WsDevice({
    required this.deviceId,
    this.model,
    this.os,
    this.type,
    this.pendingCount = 0,
  });
}

class _WsReasonSummary {
  final String code;
  final String label;
  final String hint;
  final int count;
  final bool isNormal;

  const _WsReasonSummary({
    required this.code,
    required this.label,
    required this.hint,
    required this.count,
    required this.isNormal,
  });
}

class _WsDisconnectEvent {
  final int? userId;
  final String fullName;
  final String? username;
  final String deviceId;
  final String? deviceModel;
  final String? deviceOs;
  final String? deviceType;
  final String reasonCode;
  final String reasonLabel;
  final String reasonHint;
  final bool isNormal;
  final String? timestamp;

  const _WsDisconnectEvent({
    this.userId,
    required this.fullName,
    this.username,
    required this.deviceId,
    this.deviceModel,
    this.deviceOs,
    this.deviceType,
    required this.reasonCode,
    required this.reasonLabel,
    required this.reasonHint,
    required this.isNormal,
    this.timestamp,
  });
}

// Высота пары определяется более длинной подписью.
Widget _kpiRow(_KpiCard left, _KpiCard right) => IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: left),
          const SizedBox(width: 10),
          Expanded(child: right),
        ],
      ),
    );

class _KpiCard extends StatelessWidget {
  final String label;
  final int value;
  final IconData icon;
  final Color accent;

  const _KpiCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final subtle = Theme.of(context).colorScheme.onSurface.withAlpha(155);
    return IosGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: icon,
                color: accent,
                size: 32,
                iconSize: 17,
              ),
              const Spacer(),
              Text(
                '$value',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: accent,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: subtle,
            ),
            softWrap: true,
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;
  final int count;

  const _SectionTitle({required this.title, required this.count});

  @override
  Widget build(BuildContext context) {
    final subtle = Theme.of(context).colorScheme.onSurface.withAlpha(140);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Flexible(
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
              ),
            ),
          ),
          const SizedBox(width: 8),
          IosStatusPill(label: '$count', color: subtle),
        ],
      ),
    );
  }
}

class _EmptyBanner extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;

  const _EmptyBanner({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final subtle = Theme.of(context).colorScheme.onSurface.withAlpha(140);
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: color, size: 36, iconSize: 19),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 12, color: subtle),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OnlineUserCard extends StatelessWidget {
  final _WsUserConnection conn;
  final Color cardBg;
  final Color subtleText;
  final ValueChanged<String> onCopyDeviceId;

  const _OnlineUserCard({
    required this.conn,
    required this.cardBg,
    required this.subtleText,
    required this.onCopyDeviceId,
  });

  Color _roleColor(BuildContext context, String role) {
    switch (role.toUpperCase()) {
      case 'ADMIN':
        return AppTheme.red(context);
      case 'SITE_MANAGER':
        return AppTheme.orange(context);
      case 'DISPATCHER':
        return Colors.teal;
      case 'OFFICE_WORKER':
        return Colors.indigoAccent;
      case 'OPERATOR':
        return AppTheme.accent(context);
      default:
        return Colors.grey;
    }
  }

  IconData _deviceIcon(_WsDevice dev) {
    final hay =
        '${dev.type ?? ''} ${dev.os ?? ''} ${dev.model ?? ''}'.toLowerCase();
    if (hay.contains('ipad') || hay.contains('tablet')) {
      return Icons.tablet_mac_rounded;
    }
    if (hay.contains('windows') ||
        hay.contains('macos') ||
        hay.contains('desktop') ||
        hay.contains('pc') ||
        hay.contains('macbook')) {
      return Icons.computer_rounded;
    }
    if (hay.contains('iphone') ||
        hay.contains('ios') ||
        hay.contains('android') ||
        hay.contains('phone')) {
      return Icons.smartphone_rounded;
    }
    return Icons.devices_other_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final roleColor = _roleColor(context, conn.role);
    final subtitleParts = <String>[];
    if (conn.username != null && conn.username!.isNotEmpty) {
      subtitleParts.add('@${conn.username}');
    }
    if (conn.position != null && conn.position!.trim().isNotEmpty) {
      subtitleParts.add(conn.position!.trim());
    }

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  UserAvatarWidget(
                    avatarUrl: conn.avatarUrl,
                    displayName: conn.fullName,
                    userId: conn.userId,
                    radius: 20,
                  ),
                  Positioned(
                    right: -1,
                    bottom: -1,
                    child: Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: AppTheme.green(context),
                        shape: BoxShape.circle,
                        border: Border.all(color: cardBg, width: 2),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      conn.fullName,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitleParts.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitleParts.join(' · '),
                        style: TextStyle(fontSize: 12, color: subtleText),
                      ),
                    ],
                    if (conn.roleLabel.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      IosStatusPill(
                        label: conn.roleLabel,
                        color: roleColor,
                        maxLines: null,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (conn.devices.isNotEmpty) ...[
            const SizedBox(height: 10),
            ...conn.devices.map((dev) {
              final label = formatWsDeviceLabel(
                model: dev.model,
                os: dev.os,
                type: dev.type,
              );
              final fullDeviceId = dev.deviceId.trim();
              return Padding(
                padding: const EdgeInsets.only(top: 6),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => onCopyDeviceId(dev.deviceId),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.subtleFill(context),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Icon(
                                _deviceIcon(dev),
                                size: 16,
                                color: AppTheme.accent(context),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                label,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    'ID ${fullDeviceId.isEmpty ? '—' : fullDeviceId}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontFamily: 'monospace',
                                      color: subtleText,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.copy_rounded,
                                  size: 12,
                                  color: subtleText,
                                ),
                              ],
                            ),
                            if (dev.pendingCount > 0)
                              IosStatusPill(
                                label: 'Очередь: ${dev.pendingCount}',
                                color: AppTheme.orange(context),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ],
        ],
      ),
    );
  }
}

class _ReasonCard extends StatelessWidget {
  final _WsReasonSummary item;
  final Color subtleText;

  const _ReasonCard({
    required this.item,
    required this.subtleText,
  });

  @override
  Widget build(BuildContext context) {
    final badgeColor =
        item.isNormal ? AppTheme.accent(context) : AppTheme.orange(context);
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(
            icon: item.isNormal
                ? Icons.logout_rounded
                : Icons.wifi_off_rounded,
            color: badgeColor,
            size: 34,
            iconSize: 17,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.label,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.hint,
                  style: TextStyle(fontSize: 12, color: subtleText),
                ),
                const SizedBox(height: 4),
                Text(
                  item.code,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontFamily: 'monospace',
                    color: subtleText.withAlpha(165),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          IosStatusPill(label: '${item.count}', color: badgeColor),
        ],
      ),
    );
  }
}

class _DisconnectEventCard extends StatelessWidget {
  final _WsDisconnectEvent event;
  final Color subtleText;
  final ValueChanged<String> onCopyDeviceId;

  const _DisconnectEventCard({
    required this.event,
    required this.subtleText,
    required this.onCopyDeviceId,
  });

  @override
  Widget build(BuildContext context) {
    final color =
        event.isNormal ? AppTheme.accent(context) : AppTheme.red(context);
    final devLabel = formatWsDeviceLabel(
      model: event.deviceModel,
      os: event.deviceOs,
      type: event.deviceType,
    );

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                event.isNormal
                    ? Icons.logout_rounded
                    : Icons.link_off_rounded,
                size: 16,
                color: color,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  event.fullName,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formatWsTimestamp(event.timestamp),
                style: TextStyle(fontSize: 11.5, color: subtleText),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              IosStatusPill(label: event.reasonLabel, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: GestureDetector(
                  onTap: () => onCopyDeviceId(event.deviceId),
                  child: Text(
                    '$devLabel · ID ${shortDeviceId(event.deviceId)}',
                    style: TextStyle(fontSize: 11.5, color: subtleText),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            event.reasonHint,
            style: TextStyle(fontSize: 11.5, color: subtleText),
          ),
        ],
      ),
    );
  }
}

class _LocalMetricItem extends StatelessWidget {
  final String label;
  final String value;
  final Color subtleText;

  const _LocalMetricItem({
    required this.label,
    required this.value,
    required this.subtleText,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: subtleText)),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
        ),
      ],
    );
  }
}
