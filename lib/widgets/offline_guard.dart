import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/connectivity_provider.dart';
import '../services/server_reachability_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// OFFLINE (фаза 6.5 + защита от мигания и сброса работы):
/// обёртка для разделов, которым нужен сервер (сравнение адресов, отчёты,
/// ГИС ЖКХ, импорт, архивы и др.).
///
/// Ключевое правило безопасности состояния:
///   - Если пользователь открыл раздел уже БЕЗ сети — показываем заглушку
///     «Недоступно без интернета» и открываем [child], как только связь появится.
///   - Как только [child] однажды открылся онлайн, он НИКОГДА не размонтируется
///     при кратковременных обрывах связи: вся текущая работа (шаг, загруженные
///     файлы, фильтры, выбор столбцов) сохраняется на 100%.
///   - Мелкие сбои интернета короче [offlineBannerDelay] (по умолчанию 3 сек)
///     проходят вообще без мигания экрана. При более длительном обрыве сверху
///     появляется ненавязчивый баннер «Нет связи с сервером · работа сохранена».
class OfflineGuard extends ConsumerStatefulWidget {
  final Widget child;

  /// Название раздела для текста начальной заглушки.
  final String? feature;

  /// Задержка перед показом неблокирующего баннера обрыва связи,
  /// чтобы микрообрывы (1–2 сек) не вызывали мигание интерфейса.
  final Duration offlineBannerDelay;

  const OfflineGuard({
    super.key,
    required this.child,
    this.feature,
    this.offlineBannerDelay = const Duration(seconds: 3),
  });

  @override
  ConsumerState<OfflineGuard> createState() => _OfflineGuardState();
}

class _OfflineGuardState extends ConsumerState<OfflineGuard> {
  bool _hasMountedOnline = false;
  bool _showOfflineBanner = false;
  bool _probing = false;
  Timer? _bannerDelayTimer;

  @override
  void dispose() {
    _bannerDelayTimer?.cancel();
    super.dispose();
  }

  void _syncOfflineState(bool isOffline) {
    if (!isOffline) {
      _hasMountedOnline = true;
      _bannerDelayTimer?.cancel();
      _bannerDelayTimer = null;
      if (_showOfflineBanner) {
        _showOfflineBanner = false;
      }
      return;
    }

    if (!_hasMountedOnline) {
      // Экран ещё не открывался онлайн — покажем начальную заглушку.
      return;
    }

    // Экран уже в работе: даём микрообрыву grace period перед показом баннера.
    if (!_showOfflineBanner && _bannerDelayTimer == null) {
      if (widget.offlineBannerDelay <= Duration.zero) {
        _showOfflineBanner = true;
      } else {
        _bannerDelayTimer = Timer(widget.offlineBannerDelay, () {
          _bannerDelayTimer = null;
          if (!mounted) return;
          if (ref.read(isOfflineProvider)) {
            setState(() => _showOfflineBanner = true);
          }
        });
      }
    }
  }

  Future<void> _probeConnection() async {
    if (_probing) return;
    setState(() => _probing = true);
    try {
      await ref.read(serverReachabilityProvider.notifier).probeNow(force: true);
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isOffline = ref.watch(isOfflineProvider);
    _syncOfflineState(isOffline);

    // Если экран открыли, когда интернета уже не было с самого начала —
    // показываем понятную заглушку до первого появления связи.
    if (!_hasMountedOnline && isOffline) {
      return Scaffold(
        appBar: AppBar(title: widget.feature != null ? Text(widget.feature!) : null),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IosEmptyState(
                icon: Icons.cloud_off_rounded,
                iconColor: AppTheme.orange(context),
                title: 'Недоступно без интернета',
                subtitle: 'Этот раздел работает с сервером напрямую. '
                    'Откроется автоматически, когда связь восстановится.',
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                key: const ValueKey('offline_guard_retry_btn'),
                onPressed: _probing ? null : _probeConnection,
                icon: _probing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Проверить связь'),
              ),
            ],
          ),
        ),
      );
    }

    // Экран уже был открыт онлайн: НИКОГДА не размонтируем widget.child!
    final topOffset = MediaQuery.paddingOf(context).top + kToolbarHeight + 8;
    final orange = AppTheme.orange(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Stack(
      children: [
        widget.child,
        if (_showOfflineBanner && isOffline)
          Positioned(
            top: topOffset,
            left: 16,
            right: 16,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Material(
                  key: const ValueKey('offline_guard_banner'),
                  elevation: 4,
                  borderRadius: BorderRadius.circular(12),
                  color: isDark
                      ? const Color(0xFF3B2412)
                      : const Color(0xFFFFF4E5),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: orange.withAlpha(140)),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.wifi_off_rounded,
                          size: 18,
                          color: orange,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Нет связи с сервером · текущая работа сохранена, ждём восстановление связи',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: isDark
                                  ? const Color(0xFFFDE68A)
                                  : const Color(0xFF7C2D12),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          key: const ValueKey('offline_guard_banner_retry'),
                          onPressed: _probing ? null : _probeConnection,
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                          ),
                          child: _probing
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('Проверить'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
