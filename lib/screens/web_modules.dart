/// Web-only route factories. Native entry points keep importing the original
/// screens directly. Never evaluate a deferred constructor before loadLibrary.
library;

import 'package:flutter/material.dart';
import 'address_compare_screen.dart' deferred as addresses;
import 'reports_screen.dart' deferred as reports;
import 'whatsapp_broadcast_screen.dart' deferred as broadcast;
import '../widgets/deferred_page.dart';

class ReportsScreen extends StatelessWidget {
  const ReportsScreen({super.key, this.initialReportType});
  final String? initialReportType;

  @override
  Widget build(BuildContext context) => DeferredPage(
    title: 'Отчёты',
    load: reports.loadLibrary,
    builder: (_) => reports.ReportsScreen(initialReportType: initialReportType),
  );
}

class AddressCompareScreen extends StatelessWidget {
  const AddressCompareScreen({super.key, this.initialSessionId});
  final String? initialSessionId;

  @override
  Widget build(BuildContext context) => DeferredPage(
    title: 'Сравнение адресов',
    load: addresses.loadLibrary,
    builder: (_) =>
        addresses.AddressCompareScreen(initialSessionId: initialSessionId),
  );
}

class WhatsappBroadcastScreen extends StatelessWidget {
  const WhatsappBroadcastScreen({
    super.key,
    this.initialTitle,
    this.initialMessage,
    this.initialLocationId,
    this.initialAccountIds,
  });
  final String? initialTitle;
  final String? initialMessage;
  final int? initialLocationId;
  final List<int>? initialAccountIds;

  @override
  Widget build(BuildContext context) => DeferredPage(
    title: 'Рассылки WhatsApp',
    load: broadcast.loadLibrary,
    builder: (_) => broadcast.WhatsappBroadcastScreen(
      initialTitle: initialTitle,
      initialMessage: initialMessage,
      initialLocationId: initialLocationId,
      initialAccountIds: initialAccountIds,
    ),
  );
}
