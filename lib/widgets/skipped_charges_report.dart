import 'package:flutter/material.dart';

import '../services/resource_billing_service.dart';

/// Показывает исключённые ЛС именно из расчётного снимка. Повторный запрос
/// после проведения мог бы дать новый набор ошибок и другую сумму.
Future<void> showSkippedCharges(BuildContext context, BillingRow snapshot) {
  final skipped = billingRows(snapshot['skipped']);
  final count = snapshot['skipped_count'] ?? skipped.length;
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
      title: Text('Пропущено ЛС · $count'),
      content: SizedBox(
        width: 540,
        height: 420,
        child: ListView.separated(
          itemCount: skipped.length,
          separatorBuilder: (_, _) => const Divider(),
          itemBuilder: (_, index) {
            final row = skipped[index];
            final account = row['account_number'] ?? row['account_id'];
            final house = row['location_name'] ?? 'Дом №${row['location_id']}';
            return ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('$house · ЛС $account'),
              subtitle: SelectableText(
                row['message']?.toString() ?? 'Требуется проверка',
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Закрыть'),
        ),
      ],
    ),
  );
}

class SkippedChargesReport extends StatelessWidget {
  final BillingRow snapshot;
  const SkippedChargesReport(this.snapshot, {super.key});

  @override
  Widget build(BuildContext context) {
    final count = snapshot['skipped_count'];
    if (count is! int || count == 0) return const SizedBox.shrink();
    return TextButton.icon(
      onPressed: () => showSkippedCharges(context, snapshot),
      icon: const Icon(Icons.assignment_late_outlined),
      label: Text('Отчёт о пропусках ($count)'),
    );
  }
}
