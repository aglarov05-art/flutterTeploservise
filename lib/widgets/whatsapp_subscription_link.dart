import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/permission_key.dart';
import '../models/whatsapp_broadcast_models.dart';
import '../providers/connectivity_provider.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';

const _message = 'Согласен на рассылку';

/// В ссылке есть только номер организации и текст. QR авторизации сюда не попадает.
String? whatsappSubscriptionUrl(WhatsappSessionStatus? session, int? orgId) {
  if (orgId == null ||
      orgId <= 0 ||
      session == null ||
      !session.isReady ||
      session.orgId != '$orgId') {
    return null;
  }
  final raw = session.phoneNumber?.trim() ?? '';
  if (!RegExp(r'^\+?[0-9 ()-]+$').hasMatch(raw)) return null;
  var digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.length == 11 && raw.startsWith('8')) {
    digits = digits.replaceFirst('8', '7');
  } else if (digits.length == 10 && raw.startsWith('9')) {
    digits = '7$digits';
  }
  if (!RegExp(r'^[1-9][0-9]{9,14}$').hasMatch(digits) ||
      (digits.startsWith('7') && digits.length != 11)) {
    return null;
  }
  final text = Uri.encodeComponent(_message);
  return 'https://wa.me/$digits?text=$text';
}

final _sharingOrg = Provider.autoDispose<int?>((ref) {
  final permissions = ref.watch(permissionStateProvider);
  if (!permissions.isAdmin ||
      !permissions.hasPermission(PermissionKey.announcementRead) ||
      !permissions.hasPermission(PermissionKey.announcementCreate) ||
      ref.watch(isOfflineProvider)) {
    return null;
  }
  return ref.watch(currentOrganizationProvider);
});

class WhatsappSubscriptionLink extends ConsumerStatefulWidget {
  const WhatsappSubscriptionLink({
    super.key,
    required this.session,
    required this.refresh,
  });

  final WhatsappSessionStatus session;
  final Future<WhatsappSessionStatus?> Function() refresh;

  @override
  ConsumerState<WhatsappSubscriptionLink> createState() =>
      _WhatsappSubscriptionLinkState();
}

class _WhatsappSubscriptionLinkState
    extends ConsumerState<WhatsappSubscriptionLink> {
  bool _checking = false;

  Future<void> _open(String displayedUrl) async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final session = await widget.refresh();
      if (!mounted) return;
      final url = whatsappSubscriptionUrl(session, ref.read(_sharingOrg));
      if (url == null || url != displayedUrl || session == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Подключение WhatsApp изменилось. Проверьте номер.'),
          ),
        );
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (_) => _SubscriptionDialog(session: session),
      );
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = whatsappSubscriptionUrl(widget.session, ref.watch(_sharingOrg));
    if (url == null) return const SizedBox.shrink();
    return TextButton.icon(
      onPressed: _checking ? null : () => _open(url),
      style: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
      icon: const Icon(Icons.qr_code_rounded, size: 18),
      label: const Text('Ссылка для подписки'),
    );
  }
}

class _SubscriptionDialog extends ConsumerWidget {
  const _SubscriptionDialog({required this.session});
  final WhatsappSessionStatus session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final url = whatsappSubscriptionUrl(session, ref.watch(_sharingOrg));
    return AlertDialog(
      scrollable: true,
      title: const Text('Ссылка для подписки'),
      content: url == null
          ? const Text(
              'Ссылка недоступна. Проверьте организацию и подключение.',
            )
          : SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox.square(
                    dimension: 240,
                    child: QrImageView(
                      data: url,
                      padding: const EdgeInsets.all(20),
                      backgroundColor: Colors.white,
                    ),
                  ),
                  Text(
                    'WhatsApp  +${Uri.parse(url).pathSegments.single}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Разместите QR-код или ссылку в квитанции или объявлении. '
                    'Ссылка только открывает чат. Житель сам отправляет '
                    '«$_message» со своего номера. Прежняя отписка сохраняется.',
                  ),
                ],
              ),
            ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
        if (url != null)
          FilledButton.icon(
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Скопировать ссылку'),
            onPressed: () async {
              if (whatsappSubscriptionUrl(session, ref.read(_sharingOrg)) !=
                  url) {
                return;
              }
              try {
                await Clipboard.setData(ClipboardData(text: url));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Ссылка скопирована')),
                );
                Navigator.pop(context);
              } on PlatformException {
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Не удалось скопировать ссылку'),
                  ),
                );
              }
            },
          ),
      ],
    );
  }
}
