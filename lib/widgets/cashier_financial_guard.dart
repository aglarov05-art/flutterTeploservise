import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../repositories/offline_outbox_repository.dart';
import '../services/outbox_sync_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'sync_center_sheet.dart';

/// Результат проверки возможности закрыть смену / период.
class ShiftCloseCheckResult {
  final bool allowed;
  final int unsyncedCount;
  final int failedCount;

  const ShiftCloseCheckResult({
    required this.allowed,
    this.unsyncedCount = 0,
    this.failedCount = 0,
  });

  String get blockMessage =>
      'Есть $unsyncedCount неотправленных платежей. '
      'Дождитесь сети и синхронизируйте очередь перед закрытием смены.';
}

/// Финансовые предохранители кассы (Шаг 4):
/// 1. Запрет закрытия смены/периода при непустом `offline_outbox`.
/// 2. Предупреждение перед сменой организации при непустой очереди.
class CashierFinancialGuard {
  CashierFinancialGuard._();

  /// Чистая проверка в БД (удобна для unit-тестов и UI).
  static Future<ShiftCloseCheckResult> evaluateShiftClose(
    OfflineOutboxRepository repository, {
    required int organizationId,
    int? userId,
  }) async {
    final unsynced = await repository.getUnsyncedForOrganization(
      organizationId,
      userId: userId,
      cashierOnly: true,
    );
    if (unsynced.isEmpty) {
      return const ShiftCloseCheckResult(allowed: true);
    }
    final failed = unsynced
        .where((e) => e.status == OutboxStatus.failedNeedsReview)
        .length;
    return ShiftCloseCheckResult(
      allowed: false,
      unsyncedCount: unsynced.length,
      failedCount: failed,
    );
  }

  /// Проверяет очередь кассы перед закрытием смены / расчётного периода.
  ///
  /// Возвращает `true`, если очередь пуста и закрытие разрешено;
  /// `false` — если закрытие заблокировано (показывает диалог с кнопкой
  /// «Проверить и отправить»).
  static Future<bool> checkBeforeShiftClose(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final scope = ref.read(outboxActorScopeProvider);
    final repo = ref.read(offlineOutboxRepositoryProvider);
    final ShiftCloseCheckResult check;
    try {
      check = await evaluateShiftClose(
        repo,
        organizationId: scope.organizationId,
      );
    } on MissingPluginException {
      return true;
    }
    if (check.allowed) return true;
    if (!context.mounted) return false;

    final warnColor = AppTheme.orange(context);
    final openSync = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            IosSquircleIcon(
              icon: Icons.lock_clock_rounded,
              color: warnColor,
              size: 36,
            ),
            const SizedBox(width: 12),
            const Expanded(child: Text('Закрытие смены заблокировано')),
          ],
        ),
        content: Text(
          check.blockMessage,
          style: const TextStyle(fontSize: 14, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Понятно'),
          ),
          FilledButton.icon(
            key: const Key('shift_close_check_and_send_btn'),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.sync_rounded, size: 18),
            label: const Text('Проверить и отправить'),
          ),
        ],
      ),
    );

    if (openSync == true && context.mounted) {
      ref.read(outboxSyncServiceProvider).syncNow().ignore();
      await showSyncCenterSheet(context);
    }
    return false;
  }

  /// Предупреждение перед сменой организации при непустой очереди кассы.
  static Future<bool> confirmOrganizationSwitch(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final scope = ref.read(outboxActorScopeProvider);
    final repo = ref.read(offlineOutboxRepositoryProvider);
    final ShiftCloseCheckResult check;
    try {
      check = await evaluateShiftClose(
        repo,
        organizationId: scope.organizationId,
        userId: scope.userId,
      );
    } on MissingPluginException {
      return true;
    }
    if (check.allowed) return true;
    if (!context.mounted) return false;

    final warnColor = AppTheme.orange(context);
    final proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            IosSquircleIcon(
              icon: Icons.swap_horiz_rounded,
              color: warnColor,
              size: 34,
            ),
            const SizedBox(width: 10),
            const Expanded(child: Text('Неотправленные платежи')),
          ],
        ),
        content: Text(
          'В текущей организации есть ${check.unsyncedCount} неотправленных '
          'платежей кассы. Они сохранятся на устройстве и отправятся, когда вы '
          'вернётесь в эту организацию, но сейчас на сервер не попадут.\n\n'
          'Рекомендуется сначала синхронизировать очередь.',
          style: const TextStyle(fontSize: 13.5, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton.tonal(
            onPressed: () {
              Navigator.pop(ctx, false);
              showSyncCenterSheet(context);
            },
            child: const Text('Открыть очередь'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Сменить организацию'),
          ),
        ],
      ),
    );
    return proceed == true;
  }
}
