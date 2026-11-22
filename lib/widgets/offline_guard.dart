import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/connectivity_provider.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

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

    return Scaffold(
      appBar: AppBar(title: feature != null ? Text(feature!) : null),
      body: IosEmptyState(
        icon: Icons.cloud_off_rounded,
        iconColor: AppTheme.orange(context),
        title: 'Недоступно без интернета',
        subtitle: 'Этот раздел работает с сервером напрямую. '
            'Откроется автоматически, когда связь восстановится.',
      ),
    );
  }
}
