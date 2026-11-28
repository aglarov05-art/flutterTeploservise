import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/connectivity_provider.dart';
import '../providers/pending_count_provider.dart';
import '../repositories/offline_outbox_repository.dart';
import '../services/outbox_sync_service.dart';
import '../services/server_reachability_service.dart';
import '../services/sync_worker.dart';
import 'sync_center_sheet.dart';

/// Глобальная полупрозрачная панель статуса связи поверх карты/экрана
/// (паритет с iOS Pulse `ConnectivityBannerView`).
///
/// Состояния:
/// - Стабильная связь и пустые очереди → скрыта (`SizedBox.shrink()`).
/// - Нестабильная связь (`reconnecting`) → полупрозрачная с тёплым жёлтым оттенком:
///   `Плохая связь · переподключаемся...`
/// - Без интернета (`offline`) → полупрозрачная с тёплым жёлто-янтарным оттенком:
///   `Нет интернета · работаем автономно` + подзаголовок «Сервер недоступен: правки
///   сохраняются в очередь» + кликабельный чип `В очереди: N` / кнопка `Повторить`.
/// - Восстановление связи → короткое полупрозрачное зелёное уведомление на 3с.
class ConnectivityBanner extends ConsumerStatefulWidget {
  final bool includeTopPadding;

  /// Сообщает родителю фактическую высоту баннера (0, когда скрыт), чтобы
  /// верхний `SafeArea` контента под полупрозрачным баннером сдвигался вниз
  /// без перекрытия кнопок и без отрезания карты.
  final ValueChanged<double>? onHeightChanged;

  const ConnectivityBanner({
    super.key,
    this.includeTopPadding = false,
    this.onHeightChanged,
  });

  @override
  ConsumerState<ConnectivityBanner> createState() => _ConnectivityBannerState();
}

class _ConnectivityBannerState extends ConsumerState<ConnectivityBanner> {
  final GlobalKey _bannerKey = GlobalKey();
  bool _showRecovered = false;
  int _recoveredPaymentsCount = 0;
  Timer? _recoveredTimer;
  double _lastReportedHeight = 0;

  @override
  void dispose() {
    _recoveredTimer?.cancel();
    super.dispose();
  }

  void _reportHeight(double height) {
    if ((height - _lastReportedHeight).abs() < 0.5) return;
    _lastReportedHeight = height;
    widget.onHeightChanged?.call(height);
  }

  void _scheduleMeasure({required bool visible}) {
    if (widget.onHeightChanged == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!visible) {
        _reportHeight(0);
        return;
      }
      final box = _bannerKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        _reportHeight(box.size.height);
      }
    });
  }

  void _flashRecovered({int sentCount = 0}) {
    _recoveredTimer?.cancel();
    setState(() {
      _showRecovered = true;
      _recoveredPaymentsCount = _showRecovered
          ? _recoveredPaymentsCount + sentCount
          : sentCount;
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

  /// Единая точка входа — «Центр синхронизации» показывает ВСЕ очереди
  /// (кассу, чаты инцидентов и «догоняющее сохранение»).
  void _openQueue(BuildContext context) {
    showSyncCenterSheet(context);
  }

  @override
  Widget build(BuildContext context) {
    // Отправка операций из offline_outbox завершилась → зелёная плашка на 3 сек.
    ref.listen<AsyncValue<OutboxSyncActivity>>(outboxSyncActivityProvider,
        (prev, next) {
      final act = next.value;
      if (act != null && !act.isSyncing && act.lastSyncedCount > 0) {
        _flashRecovered(sentCount: act.lastSyncedCount);
      }
    });

    // Отправка общей offline-очереди завершилась → зелёная плашка на 3 сек.
    ref.listen<AsyncValue<SyncActivity>>(syncActivityProvider, (prev, next) {
      final act = next.value;
      if (act != null && !act.isSyncing && act.lastSentCount > 0) {
        _flashRecovered(sentCount: act.lastSentCount);
      }
    });

    // Переход offline → online → зелёная плашка на 3 сек.
    ref.listen<ConnectionStatus>(effectiveConnectionStatusProvider, (prev, next) {
      if (prev == ConnectionStatus.offline && next == ConnectionStatus.online) {
        _flashRecovered();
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

    final Color accentColor;
    final Color tintColor;
    final IconData icon;
    final String title;
    final String? subtitle;

    if (status == ConnectionStatus.offline) {
      accentColor = const Color(0xFFFF9800);
      tintColor = const Color(0xFFFFB300);
      icon = Icons.wifi_off_rounded;
      title = 'Нет интернета · работаем автономно';
      subtitle = totalPending > 0
          ? 'В очереди $totalPending опер. — отправятся при появлении сети'
          : 'Сервер недоступен: правки сохраняются в очередь';
    } else if (status == ConnectionStatus.reconnecting) {
      accentColor = const Color(0xFFFFB300);
      tintColor = const Color(0xFFFFC107);
      icon = Icons.wifi_tethering_error_rounded;
      title = 'Плохая связь · переподключаемся...';
      subtitle = 'Проверяем соединение с сервером';
    } else if (_showRecovered) {
      accentColor = const Color(0xFF4CAF50);
      tintColor = const Color(0xFF2E7D32);
      icon = Icons.cloud_done_rounded;
      title = _recoveredPaymentsCount > 0
          ? 'Связь восстановлена · отправлено операций: $_recoveredPaymentsCount'
          : 'Связь восстановлена';
      subtitle = null;
    } else if (outboxSyncing || (genericSyncing && totalPending > 0)) {
      accentColor = const Color(0xFF42A5F5);
      tintColor = const Color(0xFF1565C0);
      icon = Icons.sync_rounded;
      title = 'Синхронизация очереди...';
      subtitle = totalPending > 0 ? 'Осталось операций: $totalPending' : null;
    } else if (totalFailed > 0) {
      accentColor = const Color(0xFFEF5350);
      tintColor = const Color(0xFFC62828);
      icon = Icons.warning_amber_rounded;
      title = 'Ошибка отправки: $totalFailed';
      subtitle = 'Откройте центр синхронизации для проверки';
    } else if (totalPending > 0) {
      accentColor = const Color(0xFFFFB300);
      tintColor = const Color(0xFFFFB300);
      icon = Icons.cloud_upload_outlined;
      title = 'Ожидают отправки: $totalPending';
      subtitle = 'Отправятся автоматически при стабильной связи';
    } else {
      _scheduleMeasure(visible: false);
      return const SizedBox.shrink();
    }

    _scheduleMeasure(visible: true);

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final topPadding =
        widget.includeTopPadding ? MediaQuery.of(context).padding.top : 0.0;
    final titleColor = isDark ? Colors.white : const Color(0xFF1C1917);
    final subtitleColor = isDark
        ? Colors.white.withValues(alpha: 0.80)
        : const Color(0xFF1C1917).withValues(alpha: 0.74);
    final textShadows = isDark
        ? const [
            Shadow(
              color: Color(0x8A000000),
              blurRadius: 6,
              offset: Offset(0, 1),
            ),
          ]
        : null;

    return KeyedSubtree(
      key: _bannerKey,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        child: Material(
          key: ValueKey('$title|$totalPending|$totalFailed'),
          type: MaterialType.transparency,
          child: Container(
            width: double.infinity,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                tintColor.withValues(alpha: isDark ? 0.24 : 0.20),
                tintColor.withValues(alpha: isDark ? 0.16 : 0.13),
              ],
            ),
            border: Border(
              bottom: BorderSide(
                color: accentColor.withValues(alpha: isDark ? 0.35 : 0.28),
                width: 0.6,
              ),
            ),
          ),
          padding: EdgeInsets.only(
            top: topPadding + 8,
            bottom: 9,
            left: 14,
            right: 14,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(icon, color: accentColor, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: titleColor,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                        shadows: textShadows,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: subtitleColor,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w400,
                          height: 1.25,
                          shadows: textShadows,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  if (totalPending > 0 && status != ConnectionStatus.online)
                    _StatusChip(
                      key: const Key('banner_queue_chip'),
                      label: 'В очереди: $totalPending',
                      accentColor: accentColor,
                      isDark: isDark,
                      onTap: () => _openQueue(context),
                    ),
                  if (totalFailed > 0 && status != ConnectionStatus.online ||
                      (totalFailed > 0 &&
                          totalQueued > 0 &&
                          status == ConnectionStatus.online))
                    _StatusChip(
                      key: const Key('banner_failed_chip'),
                      label: 'Ошибка отправки: $totalFailed',
                      accentColor: const Color(0xFFEF5350),
                      isDark: isDark,
                      onTap: () => _openQueue(context),
                    )
                  else if (totalPending > 0 &&
                      status == ConnectionStatus.online &&
                      !_showRecovered)
                    _StatusChip(
                      key: const Key('banner_queue_chip'),
                      label: 'Открыть',
                      accentColor: accentColor,
                      isDark: isDark,
                      onTap: () => _openQueue(context),
                    )
                  else if (status == ConnectionStatus.offline &&
                      totalPending == 0 &&
                      totalFailed == 0)
                    _StatusChip(
                      key: const Key('banner_retry_chip'),
                      label: 'Повторить',
                      accentColor: accentColor,
                      isDark: isDark,
                      onTap: () => ref
                          .read(serverReachabilityProvider.notifier)
                          .probeNow(force: true),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  final String label;
  final Color accentColor;
  final bool isDark;
  final VoidCallback onTap;

  const _StatusChip({
    super.key,
    required this.label,
    required this.accentColor,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: isDark
              ? Colors.black.withValues(alpha: 0.28)
              : Colors.white.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: accentColor.withValues(alpha: isDark ? 0.55 : 0.45),
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isDark ? Colors.white : const Color(0xFF1C1917),
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
