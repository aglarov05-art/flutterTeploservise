import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/connectivity_provider.dart';
import '../providers/pending_count_provider.dart';
import '../repositories/offline_outbox_repository.dart';
import '../screens/sync_queue_screen.dart';
import '../services/outbox_sync_service.dart';
import '../services/server_reachability_service.dart';
import '../services/sync_worker.dart';
import 'sync_center_sheet.dart';

/// Глобальная тонкая панель статуса связи (над контентом, не перекрывает кнопки).
///
/// Состояния (Шаг 5.2):
/// - Стабильная связь и пустые очереди → скрыта (`SizedBox.shrink()`).
/// - Нестабильная связь (`reconnecting`) → мягкий жёлтый баннер:
///   `Плохая связь · переподключаемся...`
/// - Без интернета (`offline`) → мягкий оранжевый баннер:
///   `Нет интернета · работаем автономно` + кликабельный чип `В очереди: N`
///   и/или красный `Ошибка отправки: M`.
/// - Восстановление связи / завершение отправки → короткое зелёное уведомление
///   на 3 секунды: `Связь восстановлена · отправлено платежей: N`.
class ConnectivityBanner extends ConsumerStatefulWidget {
  final bool includeTopPadding;

  const ConnectivityBanner({super.key, this.includeTopPadding = false});

  @override
  ConsumerState<ConnectivityBanner> createState() => _ConnectivityBannerState();
}

class _ConnectivityBannerState extends ConsumerState<ConnectivityBanner> {
  bool _showRecovered = false;
  int _recoveredPaymentsCount = 0;
  Timer? _recoveredTimer;

  @override
  void dispose() {
    _recoveredTimer?.cancel();
    super.dispose();
  }

  void _flashRecovered({int paymentsSent = 0}) {
    _recoveredTimer?.cancel();
    setState(() {
      _showRecovered = true;
      _recoveredPaymentsCount = paymentsSent;
    });
    _recoveredTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        setState(() {
          _showRecovered = false;
          _recoveredPaymentsCount = 0;
        });
      }
    });
  }

  void _openQueue(BuildContext context, OutboxSummary outbox) {
    if (outbox.unsynced > 0) {
      showSyncCenterSheet(context);
    } else {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const SyncQueueScreen()),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    // Отправка платежей из outbox завершилась → зелёная плашка на 3 сек.
    ref.listen<AsyncValue<OutboxSyncActivity>>(outboxSyncActivityProvider,
        (prev, next) {
      final act = next.value;
      if (act != null && !act.isSyncing && act.lastSyncedCount > 0) {
        _flashRecovered(paymentsSent: act.lastSyncedCount);
      }
    });

    // Отправка общей offline-очереди завершилась → зелёная плашка на 3 сек.
    ref.listen<AsyncValue<SyncActivity>>(syncActivityProvider, (prev, next) {
      final act = next.value;
      if (act != null && !act.isSyncing && act.lastSentCount > 0) {
        _flashRecovered(paymentsSent: _recoveredPaymentsCount);
      }
    });

    // Переход offline → online → зелёная плашка на 3 сек.
    ref.listen<ConnectionStatus>(effectiveConnectionStatusProvider, (prev, next) {
      if (prev == ConnectionStatus.offline && next == ConnectionStatus.online) {
        _flashRecovered(paymentsSent: _recoveredPaymentsCount);
      }
    });

    final status = ref.watch(effectiveConnectionStatusProvider);
    final outbox = ref.watch(outboxSummaryProvider).value ?? const OutboxSummary();
    final counts = ref.watch(pendingCountsProvider).value ?? const PendingCounts();
    final outboxSyncing =
        ref.watch(outboxSyncActivityProvider).value?.isSyncing == true;
    final genericSyncing =
        ref.watch(syncActivityProvider).value?.isSyncing == true;

    final totalPending = outbox.pending + outbox.syncing + counts.pending + counts.syncing;
    final totalFailed = outbox.failedNeedsReview + counts.problems;
    final totalQueued = outbox.unsynced + counts.unsynced;

    final Color bgColor;
    final Color fgColor;
    final IconData icon;
    final String text;

    if (status == ConnectionStatus.offline) {
      bgColor = const Color(0xFFEF6C00);
      fgColor = Colors.white;
      icon = Icons.cloud_off_rounded;
      text = 'Нет интернета · работаем автономно';
    } else if (status == ConnectionStatus.reconnecting) {
      bgColor = const Color(0xFFF9A825);
      fgColor = const Color(0xFF212121);
      icon = Icons.wifi_tethering_error_rounded;
      text = 'Плохая связь · переподключаемся...';
    } else if (_showRecovered) {
      bgColor = const Color(0xFF2E7D32);
      fgColor = Colors.white;
      icon = Icons.cloud_done_rounded;
      text = _recoveredPaymentsCount > 0
          ? 'Связь восстановлена · отправлено платежей: $_recoveredPaymentsCount'
          : 'Связь восстановлена';
    } else if (outboxSyncing || (genericSyncing && totalPending > 0)) {
      bgColor = const Color(0xFF1565C0);
      fgColor = Colors.white;
      icon = Icons.sync_rounded;
      text = 'Синхронизация очереди...';
    } else if (totalFailed > 0) {
      bgColor = const Color(0xFFC62828);
      fgColor = Colors.white;
      icon = Icons.sync_problem_rounded;
      text = 'Ошибка отправки: $totalFailed';
    } else if (totalPending > 0) {
      bgColor = const Color(0xFFEF6C00);
      fgColor = Colors.white;
      icon = Icons.schedule_rounded;
      text = 'Ожидают отправки: $totalPending';
    } else {
      return const SizedBox.shrink();
    }

    final topPadding =
        widget.includeTopPadding ? MediaQuery.of(context).padding.top : 0.0;

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: Material(
        key: ValueKey('$text|$totalPending|$totalFailed'),
        color: bgColor,
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.only(
            top: topPadding + 6,
            bottom: 6,
            left: 14,
            right: 14,
          ),
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, color: fgColor, size: 15),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      text,
                      style: TextStyle(
                        color: fgColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              if (totalPending > 0 && status == ConnectionStatus.offline)
                _StatusChip(
                  key: const Key('banner_queue_chip'),
                  label: 'В очереди: $totalPending',
                  bg: Colors.black.withAlpha(55),
                  fg: Colors.white,
                  onTap: () => _openQueue(context, outbox),
                ),
              if (totalFailed > 0 && status != ConnectionStatus.online ||
                  (totalFailed > 0 && totalQueued > 0 && status == ConnectionStatus.online))
                _StatusChip(
                  key: const Key('banner_failed_chip'),
                  label: 'Ошибка отправки: $totalFailed',
                  bg: const Color(0xFFB71C1C),
                  fg: Colors.white,
                  onTap: () => _openQueue(context, outbox),
                )
              else if (totalPending > 0 && status == ConnectionStatus.online && !_showRecovered)
                _StatusChip(
                  key: const Key('banner_queue_chip'),
                  label: 'Открыть',
                  bg: Colors.black.withAlpha(50),
                  fg: Colors.white,
                  onTap: () => _openQueue(context, outbox),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  final String label;
  final Color bg;
  final Color fg;
  final VoidCallback onTap;

  const _StatusChip({
    super.key,
    required this.label,
    required this.bg,
    required this.fg,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withAlpha(80), width: 0.7),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: fg,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
