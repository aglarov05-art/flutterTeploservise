import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/connectivity_provider.dart';
import '../utils/app_theme.dart';

/// Never unmount a screen on a network transition, including a cold offline start.
class OfflineGuard extends ConsumerStatefulWidget {
  final Widget child;

  /// Название раздела для индикатора связи.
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
  bool _showOfflineBanner = false;
  Timer? _bannerDelayTimer;

  @override
  void dispose() {
    _bannerDelayTimer?.cancel();
    super.dispose();
  }

  void _syncOfflineState(bool isOffline) {
    if (!isOffline) {
      _bannerDelayTimer?.cancel();
      _bannerDelayTimer = null;
      if (_showOfflineBanner) {
        _showOfflineBanner = false;
      }
      return;
    }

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

  @override
  Widget build(BuildContext context) {
    final isOffline = ref.watch(isOfflineProvider);
    _syncOfflineState(isOffline);

    final topOffset = MediaQuery.paddingOf(context).top + 4;
    final orange = AppTheme.orange(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Stack(
      children: [
        widget.child,
        if (_showOfflineBanner && isOffline)
          Positioned(
            top: topOffset,
            left: 60,
            right: 60,
            child: IgnorePointer(
              child: Center(
                child: Material(
                  key: const ValueKey('offline_guard_banner'),
                  borderRadius: BorderRadius.circular(16),
                  color: isDark
                      ? const Color(0xFF3B2412)
                      : const Color(0xFFFFF4E5),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    child: Text(
                      'Автономный режим',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: orange),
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
