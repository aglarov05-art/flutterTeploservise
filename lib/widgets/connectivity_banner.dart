import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../providers/pending_count_provider.dart';
import '../screens/sync_queue_screen.dart';
import '../services/offline_cache_service.dart';
import '../services/sync_worker.dart';

/// Баннер статуса подключения, аналогичный iOS WriteAccessController.
///
/// Варианты:
/// - **Красный**: «Нет интернета — изменения временно недоступны»
///   (пользователь НЕ имеет права редактировать оффлайн)
/// - **Оранжевый**: «Нет интернета — изменения сохраняются локально»
///   (пользователь ИМЕЕТ право редактировать оффлайн)
/// - **Синий**: связь есть, очередь отправляется — «Синхронизация…»
/// - **Зелёный**: очередь только что ушла — «Синхронизировано», 3 с
/// - **Скрыт**: подключение есть и отправлять нечего.
///
/// OFFLINE (фаза 6.2): в offline-варианте — сколько изменений ждут и на
/// какой момент актуальны данные; по нажатию — экран очереди.
class ConnectivityBanner extends ConsumerStatefulWidget {
  /// Если true, добавляет отступ сверху равный SafeArea (statusBar).
  /// Используется когда баннер размещается в Stack поверх карты.
  final bool includeTopPadding;

  const ConnectivityBanner({super.key, this.includeTopPadding = false});

  @override
  ConsumerState<ConnectivityBanner> createState() => _ConnectivityBannerState();
}

class _ConnectivityBannerState extends ConsumerState<ConnectivityBanner> {
  bool _showSynced = false;
  Timer? _syncedTimer;

  @override
  void dispose() {
    _syncedTimer?.cancel();
    super.dispose();
  }

  void _flashSynced() {
    _syncedTimer?.cancel();
    setState(() => _showSynced = true);
    _syncedTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _showSynced = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    // Проход очереди закончился и что-то ушло — коротко сообщаем.
    ref.listen<AsyncValue<SyncActivity>>(syncActivityProvider, (prev, next) {
      final activity = next.value;
      if (activity != null && !activity.isSyncing && activity.lastSentCount > 0) {
        _flashSynced();
      }
    });

    final isOffline = ref.watch(isOfflineProvider);
    final counts = ref.watch(pendingCountsProvider).value ?? const PendingCounts();
    final activity = ref.watch(syncActivityProvider).value;

    final Color bannerColor;
    final String bannerText;
    final IconData bannerIcon;
    String? subtitle;

    if (isOffline) {
      final canEditOffline = ref.watch(canEditOfflineProvider);
      // Сеть есть, а сервер не отвечает — другая ситуация для
      // пользователя: «проверьте Wi-Fi» здесь не поможет.
      final noNetwork = ref.watch(noNetworkInterfaceProvider);
      final reason = noNetwork ? 'Нет интернета' : 'Нет связи с сервером';
      if (canEditOffline) {
        bannerColor = Colors.orange.shade700;
        bannerText = counts.unsynced > 0
            ? '$reason — ${pluralChanges(counts.unsynced)} ждут отправки'
            : '$reason — изменения сохраняются локально';
        bannerIcon = Icons.cloud_off_rounded;
        subtitle = _freshnessText(ref.watch(offlineCacheFreshnessProvider).value);
      } else {
        bannerColor = Colors.red.shade700;
        bannerText = '$reason — изменения временно недоступны';
        bannerIcon = Icons.signal_wifi_off_rounded;
      }
    } else if (activity?.isSyncing == true && counts.unsynced > 0) {
      bannerColor = Colors.blue.shade700;
      bannerText = 'Синхронизация… осталось ${pluralChanges(counts.pending + counts.syncing)}';
      bannerIcon = Icons.sync_rounded;
    } else if (_showSynced) {
      bannerColor = Colors.green.shade700;
      bannerText = 'Синхронизировано';
      bannerIcon = Icons.cloud_done_rounded;
    } else if (counts.problems > 0) {
      bannerColor = Colors.red.shade700;
      bannerText = 'Не отправлено: ${pluralChanges(counts.problems)} — нажмите, чтобы разобрать';
      bannerIcon = Icons.sync_problem_rounded;
    } else {
      return const SizedBox.shrink();
    }

    final topPadding = widget.includeTopPadding ? MediaQuery.of(context).padding.top : 0.0;
    final canOpenQueue = counts.unsynced > 0;

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      child: GestureDetector(
        key: ValueKey('$bannerText|$subtitle'),
        onTap: canOpenQueue
            ? () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const SyncQueueScreen()),
                )
            : null,
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.only(
            top: topPadding + 7,
            bottom: 7,
            left: 16,
            right: 16,
          ),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color.lerp(bannerColor, Colors.white, 0.08) ?? bannerColor,
                bannerColor,
              ],
            ),
            border: Border(
              bottom: BorderSide(color: Colors.white.withAlpha(35), width: 0.5),
            ),
            boxShadow: [
              BoxShadow(
                color: bannerColor.withValues(alpha: 0.32),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(bannerIcon, color: Colors.white, size: 14),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      bannerText,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.1,
                      ),
                    ),
                  ),
                ],
              ),
              if (subtitle != null)
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 11),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// «Данные на 14:30» / «Данные на 12.10 09:15 — устарели».
  static String? _freshnessText(DateTime? warmedAt) {
    if (warmedAt == null) return 'Данные для работы без сети ещё не загружались';
    final local = warmedAt.toLocal();
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final time = '${two(local.hour)}:${two(local.minute)}';
    final sameDay = local.year == now.year && local.month == now.month && local.day == now.day;
    final when = sameDay ? time : '${two(local.day)}.${two(local.month)} $time';
    final stale = now.difference(local) > OfflineCacheService.staleAfter;
    return stale ? 'Данные на $when — могли устареть' : 'Данные на $when';
  }
}
