import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/widgets/connectivity_banner.dart';

void main() {
  testWidgets(
    'Доступ к записи, разрыв, обе очереди, повторное подключение и конфликт',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var connection = ConnectionStatus.offline;
      var edit = false;
      final changes = StreamController<PendingCounts>();
      final payments = StreamController<OutboxSummary>();
      final sync = StreamController<SyncActivity>();
      final outbox = StreamController<OutboxSyncActivity>();
      final container = ProviderContainer.test(
        overrides: [
          canEditOfflineProvider.overrideWith((ref) => edit),
          effectiveConnectionStatusProvider.overrideWith((ref) => connection),
          pendingCountsProvider.overrideWith((ref) => changes.stream),
          outboxSummaryProvider.overrideWith((ref) => payments.stream),
          syncActivityProvider.overrideWith((ref) => sync.stream),
          outboxSyncActivityProvider.overrideWith((ref) => outbox.stream),
        ],
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: ConnectivityBanner())),
        ),
      );
      expect(find.textContaining('только для чтения'), findsOneWidget);
      edit = true;
      container.invalidate(canEditOfflineProvider);
      await tester.pumpAndSettle();
      expect(find.textContaining('Правки сохраняются'), findsOneWidget);
      changes.add(const PendingCounts(pending: 2));
      payments.add(const OutboxSummary(pending: 1));
      await tester.pumpAndSettle();
      expect(find.text('В очереди: 3'), findsOneWidget);
      connection = ConnectionStatus.online;
      container.invalidate(effectiveConnectionStatusProvider);
      await tester.pumpAndSettle();
      expect(find.textContaining('Связь восстановлена'), findsNothing);
      expect(find.text('Ожидают отправки: 3'), findsOneWidget);
      sync.add(const SyncActivity(isSyncing: true));
      await tester.pumpAndSettle();
      expect(find.textContaining('Синхронизация очереди'), findsOneWidget);
      sync.add(const SyncActivity(lastSentCount: 1));
      changes.add(const PendingCounts(conflict: 1));
      outbox.add(const OutboxSyncActivity(isSyncing: true));
      await tester.pumpAndSettle();
      expect(find.textContaining('Синхронизация очереди'), findsOneWidget);
      payments.add(const OutboxSummary());
      outbox.add(const OutboxSyncActivity(lastSyncedCount: 1));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('banner_failed_chip')), findsOneWidget);
      expect(find.textContaining('Связь восстановлена'), findsNothing);
      connection = ConnectionStatus.offline;
      container.invalidate(effectiveConnectionStatusProvider);
      await tester.pumpAndSettle();
      changes.add(const PendingCounts(pending: 1));
      connection = ConnectionStatus.online;
      container.invalidate(effectiveConnectionStatusProvider);
      await tester.pumpAndSettle();
      sync.add(const SyncActivity(isSyncing: true));
      await tester.pumpAndSettle();
      changes.add(const PendingCounts());
      sync.add(const SyncActivity(lastSentCount: 1));
      await tester.pumpAndSettle();
      expect(find.textContaining('отправлено операций: 1'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(find.textContaining('Связь восстановлена'), findsNothing);
      await Future.wait([
        changes.close(),
        payments.close(),
        sync.close(),
        outbox.close(),
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
