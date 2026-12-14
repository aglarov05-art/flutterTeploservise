import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/whatsapp_broadcast_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/widgets/whatsapp_subscription_link.dart';

const _session = WhatsappSessionStatus(
  orgId: '17',
  status: 'ready',
  phoneNumber: '+7 (900) 123-45-67',
  qr: 'AUTH_SHOULD_NOT_BE_SHARED',
);

class _Admin extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    permissions: {
      PermissionKey.announcementRead: true,
      PermissionKey.announcementCreate: true,
    },
    isAdmin: true,
    isLoaded: true,
  );
}

void main() {
  test('У ссылки только адрес активной сессии и текст согласия', () {
    final url = whatsappSubscriptionUrl(_session, 17)!;
    expect(url, startsWith('https://wa.me/79001234567?text='));
    expect(url, contains('%20'));
    expect(Uri.parse(url).queryParameters, {'text': 'Согласен на рассылку'});
    expect(whatsappSubscriptionUrl(_session, null), isNull);
    expect(whatsappSubscriptionUrl(_session, 18), isNull);
    for (final session in const [
      WhatsappSessionStatus(orgId: '17', status: 'ready'),
      WhatsappSessionStatus(orgId: '17', status: 'ready', phoneNumber: '123'),
      WhatsappSessionStatus(
        orgId: '17',
        status: 'qr',
        phoneNumber: '79001234567',
      ),
      WhatsappSessionStatus(
        orgId: '17',
        status: 'ready',
        phoneNumber: '79001234567?text=extra',
      ),
    ]) {
      expect(whatsappSubscriptionUrl(session, 17), isNull);
    }
  });

  testWidgets(
    'Проверяет номер, показывает QR, копирует только по нажатию и скрывает при смене УК',
    (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer(
        overrides: [
          permissionStateProvider.overrideWith(_Admin.new),
          isOfflineProvider.overrideWithValue(false),
        ],
      );
      addTearDown(container.dispose);
      final organization = container.read(currentOrganizationProvider.notifier);
      organization.set(17);
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      var checks = 0;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: WhatsappSubscriptionLink(
                session: _session,
                refresh: () async {
                  checks++;
                  if (checks == 1) {
                    return const WhatsappSessionStatus(
                      orgId: '17',
                      status: 'ready',
                      phoneNumber: '+79001110000',
                    );
                  }
                  return _session;
                },
              ),
            ),
          ),
        ),
      );
      expect(checks, 0);
      await tester.tap(find.text('Ссылка для подписки'));
      await tester.pumpAndSettle();
      expect(checks, 1);
      expect(find.byType(QrImageView), findsNothing);
      expect(copied, isNull);
      await tester.tap(find.text('Ссылка для подписки'));
      await tester.pumpAndSettle();
      expect(checks, 2);
      expect(find.byType(QrImageView), findsOneWidget);
      expect(
        find.textContaining('Прежняя отписка сохраняется'),
        findsOneWidget,
      );
      expect(copied, isNull);
      await tester.tap(find.text('Скопировать ссылку'));
      await tester.pumpAndSettle();
      expect(copied, whatsappSubscriptionUrl(_session, 17));
      await tester.tap(find.text('Ссылка для подписки'));
      await tester.pumpAndSettle();
      organization.set(18);
      await tester.pumpAndSettle();
      expect(find.byType(QrImageView), findsNothing);
      expect(find.text('Скопировать ссылку'), findsNothing);
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();
      expect(find.text('Ссылка для подписки'), findsNothing);
    },
  );
}
