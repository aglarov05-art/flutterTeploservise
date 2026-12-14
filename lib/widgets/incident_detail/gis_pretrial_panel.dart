import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/offline_identity.dart';
import '../../models/gis_pretrial_models.dart';
import '../../models/incident_models.dart';
import '../../models/permission_key.dart';
import '../../providers/connectivity_provider.dart';
import '../../screens/payment_documents_screen.dart';
import '../../services/incident_service.dart';
import '../../services/permission_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../utils/app_theme.dart';
import '../../utils/money_format.dart';
import '../ios_ui.dart';
import '../private_document_viewer.dart';

typedef _PreviewKey = ({
  int id,
  int? accountId,
  String? version,
  String? deadline,
  bool breakdown,
});

final _previewProvider = FutureProvider.autoDispose
    .family<GisPretrialPreview, _PreviewKey>((ref, key) {
      ref.watch(offlineIdentityProvider);
      // Платёж мог поступить, пока оператор писал ответ.
      final events = ref
          .watch(realtimeEventBusProvider)
          .onEntitiesCoalesced(
            const {
              'payment_document',
              'cashier_operation',
              'account_legal_case',
            },
            readsFromServer: true,
            window: const Duration(milliseconds: 300),
            where: (e) {
              final account = e.entityData?['account_id'];
              return key.accountId != null &&
                  (account == null || account == key.accountId);
            },
          )
          .listen((_) => ref.invalidateSelf());
      ref.onDispose(events.cancel);
      return ref
          .watch(incidentServiceProvider)
          .getGisPretrialPreview(
            key.id,
            deadline: DateTime.tryParse(key.deadline ?? ''),
            includeBreakdown: key.breakdown,
          );
    }, retry: (_, _) => null);

/// Поля редактируются локально. Текст, сумму и PDF создаёт только сервер.
class GisPretrialDraft {
  final bool enabled;
  final String? deadline;
  final bool breakdown;
  final String? approvedText;
  bool get regenerate => approvedText != null;
  final String? confirmedRecipient;

  const GisPretrialDraft({
    this.enabled = false,
    this.deadline,
    this.breakdown = true,
    this.approvedText,
    this.confirmedRecipient,
  });

  factory GisPretrialDraft.fromIncident(IncidentResponse inc) =>
      GisPretrialDraft(
        enabled: inc.gisAnswerPretrialEnabled,
        deadline: inc.gisAnswerPretrialDeadline,
        breakdown: inc.gisAnswerPretrialIncludeBreakdown,
      );

  Map<String, dynamic> get fields => {
    'gis_answer_pretrial_enabled': enabled,
    'gis_answer_pretrial_deadline': deadline,
    'gis_answer_pretrial_include_breakdown': breakdown,
  };

  GisPretrialDraft patch(Map<String, dynamic> changes, {bool remote = false}) =>
      GisPretrialDraft(
        enabled: changes['gis_answer_pretrial_enabled'] as bool? ?? enabled,
        deadline: changes.containsKey('gis_answer_pretrial_deadline')
            ? changes['gis_answer_pretrial_deadline'] as String?
            : deadline,
        breakdown:
            changes['gis_answer_pretrial_include_breakdown'] as bool? ??
            breakdown,
        approvedText: remote
            ? null
            : changes['approvedText'] as String? ?? approvedText,
        confirmedRecipient: remote
            ? null
            : changes.containsKey('confirmed')
            ? changes['confirmed'] as String?
            : confirmedRecipient,
      );
}

/// Единый расчёт для поля ответа, счётчика, копирования и кнопки сохранения.
class GisPretrialReview {
  final IncidentResponse incident;
  final GisPretrialDraft draft;
  final String operatorText;
  final bool offline;
  final AsyncValue<GisPretrialPreview>? result;

  const GisPretrialReview._(
    this.incident,
    this.draft,
    this.operatorText,
    this.offline,
    this.result,
  );

  static _PreviewKey _key(IncidentResponse inc, GisPretrialDraft draft) => (
    id: inc.id,
    accountId: inc.accountId,
    version: inc.updatedAt,
    // Сервер сам подставляет срок черновика либо новый срок, если старый истёк.
    deadline: draft.deadline == inc.gisAnswerPretrialDeadline
        ? null
        : draft.deadline,
    breakdown: draft.breakdown,
  );

  factory GisPretrialReview.watch(
    WidgetRef ref,
    IncidentResponse inc,
    GisPretrialDraft draft,
    String text,
  ) {
    final offline = ref.watch(isOfflineProvider);
    final result = offline
        ? null
        : ref.watch(_previewProvider(_key(inc, draft)));
    return GisPretrialReview._(inc, draft, text.trim(), offline, result);
  }

  void refresh(WidgetRef ref) =>
      ref.invalidate(_previewProvider(_key(incident, draft)));
  bool get loading => result?.isLoading == true;

  // При invalidate того же расчёта Riverpod сохраняет AsyncData для показа.
  // При смене пользователя (пересчёт зависимости) или ошибке asData == null.
  // До окончания проверки старый расчёт нельзя использовать для действий.
  GisPretrialPreview? get preview => result?.asData?.value;
  bool get locked =>
      const {'sent', 'delivered'}.contains(incident.gisAnswerPretrialStatus);
  bool get enabled => locked || draft.enabled;
  bool get stale =>
      !locked && incident.gisAnswerPretrialEnabled && preview?.stale == true;
  bool get eligible =>
      preview?.eligible == true &&
      preview?.accountSummary?.id == incident.accountId;
  String get recipient =>
      '${incident.id}/${incident.gisApplicantName}/${preview?.accountSummary?.id}/${preview?.accountSummary?.fio}';
  bool get checkRecipient =>
      preview?.warnings.any((w) => w.code == 'fio_mismatch') == true;
  bool get confirmed =>
      !checkRecipient || draft.confirmedRecipient == recipient;
  String? get deadline =>
      preview?.deadline ?? draft.deadline ?? preview?.defaultDeadline;
  DateTime? get today => DateTime.tryParse(preview?.noticeDate ?? '');
  bool get expired =>
      today != null &&
      !(DateTime.tryParse(deadline ?? '')?.isAfter(today!) ?? false);

  String? get noticeText {
    if (!enabled) return null;
    if (locked || offline) return incident.gisAnswerPretrialText;
    return eligible ? preview?.pretrialTextPreview : null;
  }

  String get answer => composeGisAnswer(
    operatorText,
    noticeText,
    separator: preview?.answerSeparator ?? gisAnswerSeparator,
  );
  String? get expectedSha256 {
    if (loading) return null;
    final text = preview?.pretrialTextPreview;
    return text == null ? null : sha256.convert(utf8.encode(text)).toString();
  }

  // Если за время редактирования поступит ещё одна оплата, требуется
  // подтвердить уже новый расчёт, а не прошлый вариант документа.
  bool get regenerate =>
      stale &&
      draft.regenerate &&
      draft.approvedText == preview?.pretrialTextPreview;

  int get limit => preview?.maxAnswerLen ?? 10000;
  // Совпадает с Python len(), в том числе для эмодзи вне BMP.
  int get length => answer.runes.length;
  bool get validNotice =>
      locked ||
      (!offline &&
          !loading &&
          eligible &&
          confirmed &&
          !expired &&
          (!stale || regenerate) &&
          (preview?.pretrialTextPreview ?? '').isNotEmpty);
  bool get canSave =>
      length <= limit &&
      (!enabled || (validNotice && operatorText.isNotEmpty)) &&
      !(offline && incident.gisAnswerPretrialEnabled && !locked);
  bool get canCopy =>
      canSave &&
      !offline &&
      !loading &&
      answer.isNotEmpty &&
      (!locked ||
          (eligible &&
              confirmed &&
              preview?.stale == false &&
              noticeText != null &&
              noticeText == preview?.pretrialTextPreview));
  bool get sendSettings =>
      !locked && (enabled || incident.gisAnswerPretrialEnabled);
}

class GisPretrialPanel extends ConsumerWidget {
  final GisPretrialReview review;
  final bool canEdit;
  final bool hasChanges;
  final VoidCallback? onConfirm;
  final ValueChanged<GisPretrialDraft> onChanged;
  final ValueChanged<int?> onLink;
  final ValueChanged<String> onCopy;

  const GisPretrialPanel({
    super.key,
    required this.review,
    required this.canEdit,
    required this.hasChanges,
    required this.onConfirm,
    required this.onChanged,
    required this.onLink,
    required this.onCopy,
  });

  Future<void> _pickAccount(BuildContext context) async {
    final inc = review.incident;
    final choice = await showDialog<({GisPretrialAccount? account})>(
      context: context,
      builder: (_) => _AccountDialog(
        incidentId: inc.id,
        currentId: inc.accountId,
        candidates: review.preview?.candidates ?? const [],
      ),
    );
    if (choice == null || !context.mounted) return;
    final account = choice.account;
    if (account?.id == inc.accountId) return;
    final ok = await showIosConfirmDialog(
      context,
      title: account == null
          ? 'Отвязать лицевой счёт?'
          : 'Привязать Л/С ${account.accountNumber}?',
      message: [
        if (account != null) ...[account.fio, account.address],
        'Привязка изменится сразу. Текст ответа останется в редакторе.',
        if (inc.gisAnswerPretrialEnabled || review.draft.enabled)
          'Черновик уведомления прежнего счёта и его PDF будут удалены.',
      ].where((line) => line.isNotEmpty).join('\n'),
      confirmLabel: account == null ? 'Отвязать' : 'Привязать',
      isDestructive: inc.gisAnswerPretrialEnabled,
    );
    if (ok && context.mounted) onLink(account?.id);
  }

  Future<void> _pickDate(BuildContext context) async {
    final today = review.today!;
    final first = DateTime(today.year, today.month, today.day + 1);
    final selected = DateTime.tryParse(review.deadline ?? '');
    final initial = selected != null && !selected.isBefore(first)
        ? selected
        : first;
    final date = await showDatePicker(
      context: context,
      firstDate: first,
      initialDate: initial,
      lastDate: DateTime(initial.year + 10),
      helpText: 'Срок добровольной оплаты',
    );
    if (date != null && context.mounted) _setDeadline(date);
  }

  void _setDeadline(DateTime date) => onChanged(
    review.draft.patch({
      'gis_answer_pretrial_deadline': date.toIso8601String().split('T').first,
    }),
  );

  void _openPdf(BuildContext context, WidgetRef ref) {
    final inc = review.incident;
    final id = inc.gisAnswerPretrialAttachmentId;
    final service = ref.read(incidentServiceProvider);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PrivateDocumentViewerScreen(
          title: review.locked
              ? 'Выгруженное уведомление'
              : 'Предпросмотр уведомления',
          filename: 'Досудебное_ГИС_${inc.gisAppealNumber ?? inc.id}.pdf',
          mimeType: 'application/pdf',
          loadBytes: () async {
            if (!review.locked) {
              return service.downloadGisPretrialPdfPreview(
                inc.id,
                deadline: DateTime.tryParse(review.deadline ?? ''),
                includeBreakdown: review.draft.breakdown,
              );
            }
            return service.downloadGisPretrialAttachment(
              inc.id,
              id!,
              inc.gisAnswerPretrialPdfSha256,
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = review.preview;
    final loading = review.loading;
    final failed = review.result?.hasError == true;
    final initialLoad = loading && data == null && !failed;
    final inc = review.incident;
    final account = data?.accountSummary;
    final linked =
        account != null && account.id > 0 && account.id == inc.accountId;
    final status = inc.gisAnswerPretrialStatus;
    final needsConfirmation =
        inc.gisAnswerPretrialEnabled &&
        const {'draft', 'exported', 'sent'}.contains(status);
    final canConfirm =
        !loading &&
        linked &&
        review.today != null &&
        !hasChanges &&
        !review.offline &&
        inc.gisAnswerPretrialDebtNoticeId != null &&
        (inc.gisAnswerPretrialPdfSha256 ?? '').isNotEmpty;
    final draft = review.draft;
    final showEdit = canEdit && !review.locked && !review.offline;
    final editable = showEdit && !loading;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final red = dark ? Colors.red.shade200 : Colors.red.shade900;
    final orange = dark ? Colors.orange.shade200 : Colors.brown.shade800;
    final green = dark ? Colors.green.shade200 : Colors.green.shade900;
    final zero =
        data?.reason == 'zero_debt' ||
        data?.warnings.any((w) => w.code == 'zero_debt') == true;
    final over = review.length - review.limit;
    final count = review.operatorText.runes.length;
    final today = review.today;
    final hasBlock = (review.noticeText ?? '').isNotEmpty;
    final longAnswer = review.length > (data?.reviewAnswerLen ?? 4000);
    final canPreview =
        !review.offline &&
        !loading &&
        (review.locked
            ? inc.gisAnswerPretrialAttachmentId != null
            : review.eligible && review.confirmed && !review.expired);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.glassBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.description_outlined,
                size: 19,
                color: AppTheme.accent(context),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Досудебное уведомление',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
              if (!review.offline)
                IconButton(
                  tooltip: 'Обновить данные о долге',
                  onPressed: loading ? null : () => review.refresh(ref),
                  icon: const Icon(Icons.refresh_rounded, size: 19),
                ),
            ],
          ),
          SizedBox(
            height: 2,
            child: loading ? const LinearProgressIndicator() : null,
          ),
          if (review.offline)
            _message(
              'Нет связи с сервером. Для проверки долга и формирования PDF нужен интернет.'
              '${hasBlock ? " Показан сохранённый текст." : ""}',
              orange,
            ),
          if (failed)
            _message(
              'Не удалось проверить долг. Обновите данные или сохраните ответ без уведомления.',
              red,
            ),
          if (data != null && account != null) ...[
            Text(
              [
                'Л/С ${account.accountNumber}',
                if (account.fio.isNotEmpty) account.fio,
              ].join(' · '),
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (account.address.isNotEmpty)
              Text(account.address, style: theme.textTheme.bodySmall),
            if (zero || data.periodDate != null)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 9),
                decoration: BoxDecoration(
                  color: (zero ? green : red).withAlpha(18),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  zero
                      ? data.debtAmount < 0
                            ? 'Задолженности нет · переплата ${formatRub(-data.debtAmount)}'
                            : 'Задолженности нет (0,00 ₽)'
                      : 'Долг ${formatRub(data.debtAmount)} · ${formatPeriodRu(data.periodDate).toLowerCase()}',
                  style: TextStyle(
                    color: zero ? green : red,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
          ],
          if (showEdit && data != null)
            TextButton.icon(
              onPressed: editable ? () => _pickAccount(context) : null,
              icon: const Icon(Icons.link, size: 18),
              label: Text(
                inc.accountId == null ? 'Привязать Л/С' : 'Сменить Л/С',
              ),
            ),
          if (data != null)
            for (final warning in data.warnings)
              if (warning.code != 'zero_debt' || account == null)
                _message(warning.message, switch (warning.severity) {
                  'blocking' || 'high' || 'error' => red,
                  'info' => theme.colorScheme.onSurfaceVariant,
                  _ => orange,
                }),
          if (inc.gisAnswerPretrialEnabled && !review.locked)
            _message(
              status == 'exported'
                  ? 'Уведомление выгружено. Проверьте отправку PDF в ГИС ЖКХ. Изменение черновика потребует новой выгрузки.'
                  : 'Сохранён черновик. Если отправили его через личный кабинет, укажите реквизиты отправки.',
              theme.colorScheme.onSurfaceVariant,
            ),
          if (review.locked)
            _message(
              status == 'delivered'
                  ? 'Вручение зафиксировано. Это не подтверждает прочтение.'
                  : 'Отправка зафиксирована. Вручение пока не подтверждено.',
              AppTheme.accent(context),
            )
          else ...[
            if (review.checkRecipient && review.eligible)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: review.confirmed,
                onChanged: !editable
                    ? null
                    : (v) => onChanged(
                        draft.patch({
                          'confirmed': v == true ? review.recipient : null,
                        }),
                      ),
                title: const Text(
                  'Я сверил заявителя с владельцем счёта и проверил право на получение сведений',
                ),
              ),
            SwitchListTile.adaptive(
              key: const ValueKey('gis_pretrial_switch'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: draft.enabled,
              onChanged:
                  !editable ||
                      (!draft.enabled &&
                          (!review.eligible || !review.confirmed))
                  ? null
                  : (v) => onChanged(
                      draft.patch({'gis_answer_pretrial_enabled': v}),
                    ),
              title: const Text('Приложить уведомление к ответу'),
              subtitle: const Text('PDF и полный текст с правовой оговоркой'),
            ),
            if (!draft.enabled && inc.gisAnswerPretrialEnabled)
              _message(
                'При сохранении будут удалены только черновик уведомления и его PDF.',
                orange,
              ),
            if (draft.enabled &&
                !review.offline &&
                (review.eligible || initialLoad)) ...[
              if (review.stale && review.eligible) ...[
                if (!review.regenerate)
                  OutlinedButton.icon(
                    onPressed: !editable
                        ? null
                        : () => onChanged(
                            draft.patch({
                              'approvedText': data?.pretrialTextPreview,
                            }),
                          ),
                    icon: const Icon(Icons.refresh, size: 17),
                    label: const Text('Обновить PDF и сумму'),
                  )
                else
                  _message(
                    'Новый текст и PDF заменят черновик при сохранении.',
                    orange,
                  ),
              ],
              TextButton.icon(
                onPressed: !editable || today == null
                    ? null
                    : () => _pickDate(context),
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text('Оплатить до ${formatDateRu(review.deadline)}'),
              ),
              if (today != null)
                Wrap(
                  spacing: 6,
                  children: [
                    for (final days in [15, 20, 30])
                      ChoiceChip(
                        selected: DateUtils.isSameDay(
                          DateTime.tryParse(review.deadline ?? ''),
                          DateTime(today.year, today.month, today.day + days),
                        ),
                        label: Text('+$days дн.'),
                        labelStyle: theme.textTheme.labelLarge?.copyWith(
                          color: theme.colorScheme.onSurface,
                        ),
                        showCheckmark: false,
                        onSelected: !editable
                            ? null
                            : (_) => _setDeadline(
                                DateTime(
                                  today.year,
                                  today.month,
                                  today.day + days,
                                ),
                              ),
                      ),
                  ],
                ),
              if (review.expired)
                _message('Выберите будущую дату оплаты.', red),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: draft.breakdown,
                onChanged: !editable
                    ? null
                    : (v) => onChanged(
                        draft.patch({
                          'gis_answer_pretrial_include_breakdown': v,
                        }),
                      ),
                title: const Text('Детализация долга по услугам'),
              ),
              if (review.operatorText.isEmpty)
                _message('Добавьте ответ по существу обращения.', orange),
            ],
          ],
          if (needsConfirmation &&
              (inc.gisAppealStatus ?? '').trim().toLowerCase() == 'исполнено')
            _message(
              'Статус «Исполнено» относится к обращению. Для вручения уведомления требуется отдельное подтверждение.',
              orange,
            ),
          if (needsConfirmation && onConfirm != null)
            TextButton.icon(
              key: const ValueKey('gis_pretrial_confirm'),
              onPressed: canConfirm ? onConfirm : null,
              icon: const Icon(Icons.fact_check_outlined, size: 18),
              label: Text(
                status == 'sent'
                    ? 'Подтвердить вручение'
                    : 'Подтвердить отправку',
              ),
            ),
          if (review.enabled && (hasBlock || initialLoad))
            ExpansionTile(
              key: ValueKey('gis-full-answer-${inc.id}'),
              tilePadding: EdgeInsets.zero,
              title: Text(
                review.locked || review.offline
                    ? 'Сохранённое уведомление'
                    : 'Показать полный ответ',
                style: theme.textTheme.bodyMedium,
              ),
              children: [
                if (hasBlock)
                  SelectableText(
                    review.locked || review.offline
                        ? review.noticeText!
                        : review.answer,
                    enableInteractiveSelection: !loading,
                    style: theme.textTheme.bodySmall,
                  )
                else
                  const Text('Обновляем текст уведомления…'),
              ],
            ),
          const SizedBox(height: 6),
          Text(
            'Ответ ($count)${hasBlock ? " + уведомление (${review.length - count})" : ""}'
            ' = ${review.length} / ${review.limit} симв.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: over > 0
                  ? red
                  : longAnswer
                  ? orange
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (over > 0)
            _message('Сократите ответ на $over симв.', red)
          else if (longAnswer)
            _message(
              'Больше ${formatMoneyNumber(data?.reviewAnswerLen ?? 4000, trimZeroCents: true)} символов. Проверьте текст перед выгрузкой.',
              orange,
            ),
          Wrap(
            spacing: 8,
            children: [
              if (review.enabled)
                TextButton.icon(
                  onPressed: canPreview ? () => _openPdf(context, ref) : null,
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: Text(
                    review.locked ? 'Открыть PDF' : 'Предпросмотр PDF',
                  ),
                ),
              TextButton.icon(
                onPressed: review.canCopy ? () => onCopy(review.answer) : null,
                icon: const Icon(Icons.copy_rounded, size: 17),
                label: const Text('Копировать полный ответ'),
              ),
            ],
          ),
          if (linked &&
              data!.debtAmount > 0 &&
              !review.offline &&
              ref
                  .watch(permissionStateProvider)
                  .hasPermission(PermissionKey.accountRead))
            TextButton.icon(
              key: const ValueKey('gis_pretrial_court_order'),
              onPressed: loading
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => PaymentDocumentsScreen(
                          accountId: account.id,
                          accountNumber: account.accountNumber,
                          fio: account.fio,
                          openCourtOrder: true,
                        ),
                      ),
                    ),
              icon: const Icon(Icons.balance_rounded, size: 18),
              label: const Text('Подготовить заявление на судебный приказ'),
            ),
        ],
      ),
    );
  }

  Widget _message(String text, Color color) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(top: 6, bottom: 2),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(9),
      color: color.withAlpha(15),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12.5,
        height: 1.35,
        fontWeight: FontWeight.w500,
        color: color,
      ),
    ),
  );
}

class _AccountDialog extends ConsumerStatefulWidget {
  final int incidentId;
  final int? currentId;
  final List<GisPretrialAccount> candidates;

  const _AccountDialog({
    required this.incidentId,
    required this.currentId,
    required this.candidates,
  });

  @override
  ConsumerState<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends ConsumerState<_AccountDialog> {
  Timer? _timer;
  String _query = '';
  bool _loading = false;
  bool _failed = false;
  List<GisPretrialAccount> _matches = const [];

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _search(String input) {
    _timer?.cancel();
    final query = input.trim();
    setState(() {
      _query = query;
      _failed = false;
      _loading = query.isNotEmpty;
      _matches = const [];
    });
    if (query.isEmpty) return;
    _timer = Timer(const Duration(milliseconds: 320), () async {
      try {
        final list = await ref
            .read(incidentServiceProvider)
            .searchGisPretrialAccounts(widget.incidentId, query);
        if (mounted && _query == query) setState(() => _matches = list);
      } catch (_) {
        if (mounted && _query == query) setState(() => _failed = true);
      } finally {
        if (mounted && _query == query) setState(() => _loading = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final accounts = _query.isEmpty ? widget.candidates : _matches;
    return AlertDialog(
      title: const Text('Лицевой счёт'),
      content: SizedBox(
        width: 460,
        height: 360,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                hintText: 'Номер Л/С, ФИО или адрес',
                prefixIcon: Icon(Icons.search_rounded),
              ),
              onChanged: _search,
            ),
            if (_loading) const LinearProgressIndicator(),
            Expanded(
              child: _failed
                  ? const Center(
                      child: Text(
                        'Не удалось выполнить поиск. Повторите запрос.',
                      ),
                    )
                  : accounts.isEmpty
                  ? Center(
                      child: Text(
                        _query.isEmpty
                            ? 'Найдите счёт по номеру, ФИО или адресу.'
                            : _loading
                            ? ''
                            : 'Счета не найдены',
                      ),
                    )
                  : ListView.builder(
                      itemCount: accounts.length,
                      itemBuilder: (_, i) {
                        final account = accounts[i];
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Л/С ${account.accountNumber} · ${account.fio}',
                          ),
                          subtitle: Text(account.address),
                          selected: widget.currentId == account.id,
                          onTap: () =>
                              Navigator.pop(context, (account: account)),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        if (widget.currentId != null)
          TextButton(
            onPressed: () => Navigator.pop(context, (account: null)),
            child: const Text('Отвязать счёт'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
      ],
    );
  }
}
