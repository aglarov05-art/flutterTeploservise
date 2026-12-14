import 'package:flutter/material.dart';

import '../../models/gis_pretrial_models.dart';
import '../../models/incident_models.dart';
import '../../utils/money_format.dart';

typedef GisPretrialConfirmation = ({DateTime date, String evidence});

/// Регистрируем уже состоявшееся событие, не отправляем ответ на портал.
Future<GisPretrialConfirmation?> showGisPretrialConfirmation(
  BuildContext context, {
  required bool delivered,
  required DateTime today,
  required IncidentResponse incident,
  required GisPretrialAccount account,
}) {
  DateTime? eventDate;
  var evidence = '';
  final label = delivered ? 'вручения' : 'отправки';
  final hash = incident.gisAnswerPretrialPdfSha256!;
  final shortHash = hash.length > 16
      ? '${hash.substring(0, 8)}…${hash.substring(hash.length - 8)}'
      : hash;
  return showDialog<GisPretrialConfirmation>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (context, rebuild) => AlertDialog(
        title: Text('Подтверждение $label'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              [
                'Л/С ${account.accountNumber}',
                if (incident.gisAnswerPretrialAmount != null)
                  formatRub(incident.gisAnswerPretrialAmount!),
                if (incident.gisAppealNumber != null)
                  'Обращение № ${incident.gisAppealNumber}',
              ].join(' · '),
            ),
            Text(
              'PDF · SHA-256 $shortHash',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Text(
              delivered
                  ? 'Укажите дату и документ, подтверждающий доставку именно этого уведомления адресату. Одного статуса «Исполнено» недостаточно.'
                  : 'Подтверждайте только фактическую отправку этого PDF адресату через ГИС ЖКХ. Выгрузка ZIP сама по себе отправку не подтверждает.',
            ),
            Wrap(
              children: [
                TextButton.icon(
                  key: const ValueKey('gis_confirmation_date'),
                  icon: const Icon(Icons.event_outlined),
                  label: Text(
                    eventDate == null
                        ? 'Дата $label'
                        : formatDateRu(eventDate!.toIso8601String()),
                  ),
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      helpText: 'Дата $label',
                      firstDate: DateTime(2014),
                      initialDate: eventDate ?? today,
                      lastDate: today,
                    );
                    if (picked != null && context.mounted) {
                      rebuild(() => eventDate = picked);
                    }
                  },
                ),
                TextButton(
                  onPressed: () => rebuild(() => eventDate = today),
                  child: const Text('Сегодня'),
                ),
              ],
            ),
            TextField(
              key: const ValueKey('gis_confirmation_evidence'),
              minLines: 2,
              maxLines: 4,
              maxLength: 1000,
              decoration: const InputDecoration(
                labelText: 'Основание',
                hintText: 'Номер квитанции или реквизиты записи ГИС ЖКХ',
                helperText: 'От 5 символов',
                border: OutlineInputBorder(),
              ),
              onChanged: (text) => rebuild(() => evidence = text.trim()),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const ValueKey('gis_confirmation_commit'),
            onPressed:
                eventDate == null ||
                    evidence.runes.length < 5 ||
                    evidence.runes.length > 1000
                ? null
                : () => Navigator.pop(context, (
                    date: eventDate!,
                    evidence: evidence,
                  )),
            child: const Text('Зафиксировать'),
          ),
        ],
      ),
    ),
  );
}
