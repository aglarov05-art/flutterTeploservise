import 'package:flutter/material.dart';
import '../utils/action_log_format.dart';
import '../utils/app_theme.dart';
import '../utils/finance_audit.dart';
import 'ios_ui.dart';
import 'journal_field_row.dart';

/// Одна расшифровка операции для журнала и финансового аудита.
class FinanceAuditCard extends StatelessWidget {
  const FinanceAuditCard({
    super.key,
    required this.audit,
    required this.onRoute,
    this.showSeconds = false,
  });

  final FinanceAudit audit;
  final ValueChanged<ModalRoute<dynamic>?> onRoute;
  final bool showSeconds;

  (String, Color) _categoryBadge(BuildContext context, String entityType) {
    return switch (entityType) {
      'payment_document' => ('Платёжный документ', AppTheme.systemPurple),
      'cashier_operation' => ('Кассовая операция', AppTheme.green(context)),
      'account' => ('Лицевой счёт', AppTheme.systemMint),
      'tariff' => ('Тариф', AppTheme.systemIndigo),
      'benefit' => ('Льгота', Colors.teal),
      'subsidy' => ('Субсидия', AppTheme.orange(context)),
      'extra_service' ||
      'extra_service_subscriber' ||
      'account_extra_service' => ('Доп. услуга', AppTheme.accent(context)),
      'gis_pd_penalty' ||
      'gis_pd_debt' ||
      'gis_pd_energy' ||
      'gis_pd_requisite' => ('ГИС ПД', Colors.deepOrange),
      'debt_notice' => ('Уведомление о долге', AppTheme.red(context)),
      'meter' => ('Прибор учёта', Colors.cyan),
      'meter_value' || 'meter_reading' => ('Показания ПУ', Colors.teal),
      'legal_case' => ('Судебная работа', AppTheme.red(context)),
      'receipt_reconcile' => ('Сверка по чекам', AppTheme.accent(context)),
      _ => (entityType, Colors.blueGrey),
    };
  }

  @override
  Widget build(BuildContext context) {
    final log = audit.log;
    final cs = Theme.of(context).colorScheme;
    final muted = cs.onSurface.withAlpha(175);
    final (label, color) = _categoryBadge(context, log.entityType);
    final preview = audit.preview;
    final reason = audit.explanations.firstOrNull;
    return IosGlassCard(
      onTap: () => _showLogDetails(context),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: IosStatusPill(label: label, color: color),
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: muted, size: 19),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            audit.title,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
          ),
          if (audit.subject.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              audit.subject,
              style: TextStyle(color: muted, fontSize: 14),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          if (preview != null) ...[
            const SizedBox(height: 7),
            Text(
              preview,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: cs.onSurface,
              ),
            ),
          ],
          if (reason != null) ...[
            const SizedBox(height: 4),
            Text(
              reason.summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: muted),
            ),
          ],
          const SizedBox(height: 9),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(
                showSeconds
                    ? log.formattedTime()
                    : log.formattedTime('dd.MM.yy HH:mm'),
                style: TextStyle(fontSize: 12, color: muted),
              ),
              Text(
                audit.author,
                style: TextStyle(
                  fontSize: 12,
                  color: muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _showLogDetails(BuildContext context) {
    final event = audit.event;
    final log = audit.log;
    final (label, color) = _categoryBadge(context, log.entityType);
    final id = event.objectId;
    final actor = log.userId > 0 && !audit.author.endsWith('#${log.userId}')
        ? '${audit.author} · ID ${log.userId}'
        : audit.author;
    final info = [
      ...event.context,
      if (id != null &&
          id != '${audit.data['payment_document_id']}' &&
          !audit.subject.contains('#$id'))
        JournalField(label, '№$id'),
    ];
    Widget section(String title, List<JournalField> fields) => Padding(
      padding: const EdgeInsets.only(top: 16),
      child: IosGroupedSection(
        header: title,
        dividerIndent: 16,
        children: [for (final field in fields) JournalFieldRow(field)],
      ),
    );

    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (ctx) {
        onRoute(ModalRoute.of(ctx));
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                IosSheetHeader(
                  title: 'Запись №${log.id}',
                  subtitle: log.formattedTime(),
                  subtitleMaxLines: 2,
                  icon: log.actionIcon,
                  iconColor: color,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        audit.title,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (audit.subject.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          audit.subject,
                          style: const TextStyle(fontSize: 15),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Text(
                        actor,
                        style: TextStyle(
                          fontWeight: FontWeight.w500,
                          color: AppTheme.accent(ctx),
                        ),
                      ),
                      if (audit.explanations.isNotEmpty)
                        section('Пояснения', audit.explanations),
                      if (audit.lacksReason)
                        const Padding(
                          padding: EdgeInsets.only(top: 10),
                          child: Text('Причина не указана'),
                        ),
                      if (event.differences.isNotEmpty)
                        section('Что изменилось', event.differences),
                      if (audit.lacksComparison)
                        const Padding(
                          padding: EdgeInsets.only(top: 12),
                          child: Text('Значения до и после не записаны'),
                        ),
                      if (audit.details.isNotEmpty)
                        section(switch (audit.action) {
                          'batch_upsert' => 'Показания по приборам',
                          'fix_declared_periods' => 'Периоды по операциям',
                          _ => 'По услугам',
                        }, audit.details),
                      if (info.isNotEmpty)
                        section(switch (audit.action) {
                          'create' => 'Данные при создании',
                          'delete' => 'Данные перед удалением',
                          _ => 'Сведения об операции',
                        }, info),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ).whenComplete(() => onRoute(null));
  }
}
