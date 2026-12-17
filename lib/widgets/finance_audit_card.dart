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

  static (String, Color) _categoryBadge(
    BuildContext context,
    String entityType,
  ) {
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
      _ => ('Финансовая операция', Colors.blueGrey),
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
      onTap: () => showDetails(context, audit: audit, onRoute: onRoute),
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

  static Future<void> showDetails(
    BuildContext context, {
    required FinanceAudit audit,
    ValueChanged<ModalRoute<dynamic>?>? onRoute,
    bool fromCashier = false,
  }) {
    final event = audit.event;
    final log = audit.log;
    final (label, color) = _categoryBadge(context, log.entityType);
    final id = event.objectId;
    final address = audit.address;
    final payment = audit.isPaymentRecord;
    final record = fromCashier ? 'Операция №${log.id}' : 'Запись №${log.id}';
    final info = [
      ...event.context,
      if (!fromCashier &&
          id != null &&
          id != '${audit.data['payment_document_id']}' &&
          (payment || !audit.subject.contains('#$id')))
        JournalField(label, '№$id'),
    ];
    Widget section(
      String? title,
      List<JournalField> fields, {
      String? footer,
    }) => Padding(
      padding: const EdgeInsets.only(top: 16),
      child: IosGroupedSection(
        header: title,
        footer: footer,
        dividerIndent: 16,
        children: [
          for (final field in fields)
            if (payment && field.before == null)
              _PaymentFieldRow(field)
            else
              JournalFieldRow(field),
        ],
      ),
    );

    return showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (ctx) {
        onRoute?.call(ModalRoute.of(ctx));
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              IosSheetHeader(
                title: payment ? audit.title : record,
                titleMaxLines: 3,
                subtitle: payment ? record : log.formattedTime(),
                subtitleMaxLines: 2,
                icon: log.actionIcon,
                iconColor: color,
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(16, payment ? 0 : 12, 16, 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!payment)
                        Text(
                          audit.title,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (!payment && audit.subject.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          audit.subject,
                          style: const TextStyle(fontSize: 15),
                        ),
                      ],
                      if (payment) ...[
                        section(null, [
                          JournalField(switch (audit.action) {
                            'undo' => 'Кто отменил',
                            'redo' => 'Кто восстановил',
                            _ => 'Сотрудник',
                          }, audit.author),
                          ?audit.cashierTime,
                          JournalField(
                            'Записано в журнал',
                            log.formattedTime(),
                          ),
                        ]),
                        if (address != null)
                          section(
                            address.current
                                ? 'Текущие данные лицевого счёта'
                                : 'Лицевой счёт и адрес',
                            address.fields,
                            footer: address.current
                                ? 'В записи нет адреса. Данные из карточки счёта могли измениться.'
                                : address.summary == null && audit.isCash
                                ? 'Адрес в истории не записан.'
                                : null,
                          )
                        else if (audit.isCash)
                          const IosSectionFooter(
                            'Лицевой счёт и адрес в истории не записаны.',
                          ),
                        if (audit.distribution.isNotEmpty)
                          section('Суммы по услугам', audit.distribution),
                      ] else ...[
                        const SizedBox(height: 8),
                        Text(
                          audit.author,
                          style: TextStyle(
                            fontWeight: FontWeight.w500,
                            color: AppTheme.accent(ctx),
                          ),
                        ),
                      ],
                      if (audit.explanations.isNotEmpty)
                        section('Пояснения', audit.explanations),
                      if (audit.lacksReason)
                        const Padding(
                          padding: EdgeInsets.only(top: 10),
                          child: Text('Причина не указана'),
                        ),
                      if (payment && info.isNotEmpty)
                        section('Подробности', info),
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
                          _ => 'Изменения по услугам',
                        }, audit.details),
                      if (!payment && info.isNotEmpty)
                        section(switch (audit.action) {
                          'create' => 'Данные при создании',
                          'delete' => 'Данные перед удалением',
                          _ => 'Сведения об операции',
                        }, info),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ).whenComplete(() => onRoute?.call(null));
  }
}

class _PaymentFieldRow extends StatelessWidget {
  const _PaymentFieldRow(this.field);
  final JournalField field;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final label = Text(
            field.label,
            style: TextStyle(color: muted, fontSize: 14),
          );
          final stacked =
              constraints.maxWidth <
              MediaQuery.textScalerOf(context).scale(270);
          final value = Text(
            field.value,
            textAlign: stacked ? TextAlign.start : TextAlign.end,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
          );
          if (stacked) {
            return SizedBox(
              width: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [label, const SizedBox(height: 4), value],
              ),
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 4, child: label),
              const SizedBox(width: 12),
              Expanded(flex: 5, child: value),
            ],
          );
        },
      ),
    );
  }
}
