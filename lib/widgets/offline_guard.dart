import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/connectivity_provider.dart';

/// OFFLINE (фаза 6.5): заглушка для разделов, которым нужен сервер
/// (отчёты, ГИС ЖКХ, импорт, резервные копии, монитор активности).
///
/// Без сети показывает понятное «недоступно без интернета» вместо ошибки
/// запроса. Связь вернулась — раздел сам показывает содержимое: [child]
/// строится только онлайн, поэтому его запросы уходят уже при связи.
class OfflineGuard extends ConsumerWidget {
  final Widget child;

  /// Название раздела для текста заглушки.
  final String? feature;

  const OfflineGuard({super.key, required this.child, this.feature});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOffline = ref.watch(isOfflineProvider);
    if (!isOffline) return child;

    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Scaffold(
      appBar: AppBar(title: feature != null ? Text(feature!) : null),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off, size: 64, color: onSurface.withAlpha(110)),
              const SizedBox(height: 16),
              Text(
                'Недоступно без интернета',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: onSurface),
              ),
              const SizedBox(height: 8),
              Text(
                'Этот раздел работает с сервером напрямую. '
                'Откроется автоматически, когда связь восстановится.',
                textAlign: TextAlign.center,
                style: TextStyle(color: onSurface.withAlpha(150)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
