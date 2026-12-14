import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/widgets/incident_card.dart';

class _TestIdentity extends OfflineIdentityNotifier {
  void selectOrg(int org) {
    state = (org: org, user: 7, suffix: '_u7', folder: 'org_$org');
  }
}

class _FakeChatReadService extends ChatReadService {
  int markReadCalls = 0;
  final List<int> markedIncidentIds = [];
  List<UnreadCountItem> stubItems;

  _FakeChatReadService({this.stubItems = const []}) : super(Dio());

  @override
  Future<List<UnreadCountItem>> getUnreadCounts() async => stubItems;

  @override
  Future<void> markAsRead(int incidentId) async {
    markReadCalls++;
    markedIncidentIds.add(incidentId);
  }
}

void main() {
  group('IncidentCard unread shake/blink & badge', () {
    testWidgets(
      'показывает цифру непрочитанных, запускает мигание/дёрганье всей карточки и останавливает после прочтения',
      (tester) async {
        final unreadCount = ValueNotifier<int>(2);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<int>(
                valueListenable: unreadCount,
                builder: (_, count, _) => IncidentCard(
                  incidentId: 42,
                  title: 'Авария котла',
                  location: 'Котельная №1',
                  timestamp: '26.11.2026 11:00',
                  statusText: 'Активен',
                  isStatusActive: true,
                  affectedPopulationCount: 120,
                  unreadChatCount: count,
                ),
              ),
            ),
          ),
        );

        // Бейдж с цифрой "2" отображается
        final badgeFinder = find.byKey(const ValueKey('incident_unread_badge_42'));
        expect(badgeFinder, findsOneWidget);
        expect(find.descendant(of: badgeFinder, matching: find.text('2')), findsOneWidget);

        // Вся карточка обёрнута в Transform.translate (подёргивание) и AnimatedBuilder (мигание)
        await tester.pump(const Duration(milliseconds: 120));
        final transformsBefore = tester.widgetList<Transform>(
          find.descendant(of: find.byType(IncidentCard), matching: find.byType(Transform)),
        );
        final hasNonZeroShake = transformsBefore.any(
          (t) => t.transform.getTranslation().x.abs() > 0.01,
        );
        expect(hasNonZeroShake, isTrue, reason: 'карточка должна подёргиваться при unreadChatCount > 0');

        // Через 1.8 с (второй цикл repeat) подёргивание не прекращается до открытия инцидента!
        await tester.pump(const Duration(milliseconds: 1800));
        final transformsCycle2 = tester.widgetList<Transform>(
          find.descendant(of: find.byType(IncidentCard), matching: find.byType(Transform)),
        );
        expect(
          transformsCycle2.any((t) => t.transform.getTranslation().x.abs() > 0.01),
          isTrue,
          reason: 'подёргивание не должно прекращаться до прочтения (второй цикл)',
        );

        // После входа в карточку unreadChatCount -> 0: бейдж и анимация исчезают
        unreadCount.value = 0;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        expect(badgeFinder, findsNothing);
        final transformsAfter = tester.widgetList<Transform>(
          find.descendant(of: find.byType(IncidentCard), matching: find.byType(Transform)),
        );
        final stillShaking = transformsAfter.any(
          (t) => t.transform.getTranslation().x.abs() > 0.01,
        );
        expect(stillShaking, isFalse, reason: 'после прочтения карточка перестаёт дёргаться');
      },
    );
  });

  group('UnreadCountsNotifier open-incident lifecycle & race protection', () {
    test('При смене организации старые счётчики и открытые чаты сбрасываются', () async {
      final fake = _FakeChatReadService();
      final container = ProviderContainer(overrides: [
        offlineIdentityProvider.overrideWith(_TestIdentity.new),
        chatReadServiceProvider.overrideWithValue(fake),
      ]);
      addTearDown(container.dispose);
      final identity = container.read(offlineIdentityProvider.notifier) as _TestIdentity;
      identity.selectOrg(1);
      final notifier = container.read(unreadCountsProvider.notifier);
      await notifier.enterIncident(42);
      notifier.incrementUnread(11);
      identity.selectOrg(2);
      expect(container.read(unreadCountsProvider), isEmpty);
      final current = container.read(unreadCountsProvider.notifier);
      expect(current.isIncidentOpen(42), isFalse);
      current.handleIncomingComment(42);
      expect(container.read(unreadCountsProvider), {42: 1});
    });

    test('Опоздавший ответ со счётчиками из прежней организации игнорируется', () async {
      final fake = _FakeChatReadService(stubItems: [
        UnreadCountItem(
          incidentId: 11, unreadCount: 3, totalComments: 3,
          maxCommentId: 4, lastReadCommentId: 1,
        ),
      ]);
      final container = ProviderContainer(overrides: [
        offlineIdentityProvider.overrideWith(_TestIdentity.new),
        chatReadServiceProvider.overrideWithValue(fake),
      ]);
      addTearDown(container.dispose);
      final identity = container.read(offlineIdentityProvider.notifier) as _TestIdentity;
      identity.selectOrg(1);
      final previous = container.read(unreadCountsProvider.notifier).fetchAll();
      identity.selectOrg(2);
      container.read(unreadCountsProvider.notifier).incrementUnread(22);
      await previous;
      expect(container.read(unreadCountsProvider), {22: 1});
    });

    test('Прочтение в прежней организации не скрывает новый счётчик', () async {
      final fake = _FakeChatReadService(stubItems: [
        UnreadCountItem(
          incidentId: 11, unreadCount: 1, totalComments: 3,
          maxCommentId: 4, lastReadCommentId: 3,
        ),
      ]);
      final container = ProviderContainer(overrides: [
        offlineIdentityProvider.overrideWith(_TestIdentity.new),
        chatReadServiceProvider.overrideWithValue(fake),
      ]);
      addTearDown(container.dispose);
      final identity = container.read(offlineIdentityProvider.notifier) as _TestIdentity;
      identity.selectOrg(1);
      final pending = container.read(unreadCountsProvider.notifier).markAsRead(11);
      identity.selectOrg(2);
      await pending;
      await container.read(unreadCountsProvider.notifier).fetchAll();
      expect(container.read(unreadCountsProvider), {11: 1});
    });

    test('инкрементирует счётчик закрытого инцидента, очищает при входе и не мигает для открытого', () async {
      final fakeService = _FakeChatReadService(
        stubItems: [
          UnreadCountItem(
            incidentId: 10,
            unreadCount: 2,
            totalComments: 5,
            maxCommentId: 50,
            lastReadCommentId: 48,
          ),
        ],
      );

      final container = ProviderContainer(
        overrides: [
          chatReadServiceProvider.overrideWithValue(fakeService),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(unreadCountsProvider.notifier);

      await notifier.fetchAll();
      expect(container.read(unreadCountsProvider)[10], 2);

      // Новое сообщение в закрытый инцидент 10 -> 3
      notifier.handleIncomingComment(10);
      expect(container.read(unreadCountsProvider)[10], 3);

      // Пользователь зашёл в карточку 10 -> прочитано, счётчик убран
      await notifier.enterIncident(10);
      expect(container.read(unreadCountsProvider).containsKey(10), isFalse);
      expect(fakeService.markedIncidentIds, [10]);

      // Новое сообщение прилетает, пока пользователь внутри карточки 10 -> сразу markAsRead, не 1
      notifier.handleIncomingComment(10);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(unreadCountsProvider).containsKey(10), isFalse);
      expect(fakeService.markReadCalls, 2);

      // Пользователь вышел из карточки 10 -> следующее сообщение снова даёт 1
      notifier.leaveIncident(10);
      notifier.handleIncomingComment(10);
      expect(container.read(unreadCountsProvider)[10], 1);

      // Очистка при завершении инцидента мгновенно снимает мигание
      notifier.clearIncident(10);
      expect(container.read(unreadCountsProvider).containsKey(10), isFalse);
    });

    test('устаревший fetchAll() не стирает свежее WS-сообщение и не воскрешает прочитанный инцидент', () async {
      final staleService = _FakeChatReadService(
        stubItems: [
          UnreadCountItem(
            incidentId: 20,
            unreadCount: 1,
            totalComments: 3,
            maxCommentId: 30,
            lastReadCommentId: 29,
          ),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          chatReadServiceProvider.overrideWithValue(staleService),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(unreadCountsProvider.notifier);

      // 1) Пришло свежее WS-сообщение по инциденту 99 во время полёта fetchAll (где 99 ещё нет)
      final fetchFuture = notifier.fetchAll();
      notifier.handleIncomingComment(99);
      await fetchFuture;
      expect(container.read(unreadCountsProvider)[99], 1);

      // 2) Пользователь прочитал инцидент 20 — повторный устаревший fetchAll() не должен его воскресить
      await notifier.enterIncident(20);
      notifier.leaveIncident(20);
      await notifier.fetchAll();
      expect(container.read(unreadCountsProvider).containsKey(20), isFalse);
    });
  });
}
