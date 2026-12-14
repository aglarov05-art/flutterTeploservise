import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/account_dossier_360_models.dart';
import '../models/permission_key.dart';
import '../services/account_dossier_360_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/realtime_screen_mixin.dart';
import '../utils/app_theme.dart';
import '../widgets/account_phone_dialog.dart';
import '../widgets/ios_ui.dart';
import 'incident_detail_screen.dart';
import 'resident_dossier_screen.dart';

/// Полное 360° досье по лицевому счёту:
/// контакты (включая доп. номера и данные из обращений ГИС ЖКХ),
/// платёжная дисциплина («как платит за услуги»),
/// все обращения и жалобы ГИС ЖКХ с частотой и ПОЛНЫМ текстом каждой жалобы,
/// а также все действия в отношении организации (суд, обещания, WhatsApp, перерасчёты).
class AccountDossier360Screen extends ConsumerStatefulWidget {
  final int accountId;
  final String? accountTitle;
  final int initialTab;

  const AccountDossier360Screen({
    super.key,
    required this.accountId,
    this.accountTitle,
    this.initialTab = 0,
  });

  @override
  ConsumerState<AccountDossier360Screen> createState() =>
      _AccountDossier360ScreenState();
}

class _AccountDossier360ScreenState
    extends ConsumerState<AccountDossier360Screen>
    with RealtimeScreenMixin<AccountDossier360Screen> {
  int _request = 0;
  bool _deleted = false;
  AccountDossier360Response? _data;
  bool _loading = true;
  bool _enriching = false;
  bool _actingOtherResident = false;
  String? _error;
  late int _tabIndex;

  @override
  void initState() {
    super.initState();
    _tabIndex = widget.initialTab.clamp(0, 2);
    _load();
    subscribeRealtime(
      const {
        'account', 'resident', 'resident_profile', 'resident_document',
        'legal_case', 'incident', 'gis_appeal', 'payment_document',
        'cashier_operation', 'payment_promise', 'whatsapp_dialog',
        'whatsapp_campaign', 'debt_notice', 'receipt_reconcile',
      },
      where: (event) {
        if (event.isSystemReload) return true;
        if (event.entityType == 'account') return event.affectsId(widget.accountId);
        final owner = event.entityData?['account_id'] ?? event.changes?['account_id'] ??
            (event.parentType == 'account' ? event.parentId : null);
        return owner == null || owner.toString() == widget.accountId.toString();
      },
      readsFromServer: true,
      onEvents: (events) {
        if (events.any((event) => event.entityType == 'account' &&
            event.action == RealtimeAction.delete && event.affectsId(widget.accountId))) {
          _handleDeleted();
          return;
        }
        _load(silent: true);
      },
    );
  }

  void _handleDeleted() {
    if (_deleted || !mounted) return;
    _deleted = true;
    ++_request;
    setState(() {
      _data = null;
      _loading = false;
      _error = 'Лицевой счёт удалён на другом устройстве';
    });
    final route = ModalRoute.of(context);
    if (route != null && !route.isFirst && route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (_deleted) return;
    final request = ++_request;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final resp = await ref
          .read(accountDossier360ServiceProvider)
          .fetchDossier360(widget.accountId);
      if (!mounted || request != _request) return;
      setState(() {
        _data = resp;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      if (e is DioException && e.response?.statusCode == 404) {
        _handleDeleted();
        return;
      }
      setState(() {
        _loading = false;
        if (!silent || _data == null) _error = _errMsg(e);
      });
    }
  }

  Future<void> _enrichFromAppeals() async {
    setState(() => _enriching = true);
    try {
      final res = await ref
          .read(accountDossier360ServiceProvider)
          .enrichAccountsFromGisAppeals();
      if (!mounted) return;
      _toast(
        'Проверено обращений: ${res.scanned} · привязано к Л/С: ${res.accountsMatched} · обогащено Л/С: ${res.accountsEnriched}',
      );
      await _load(silent: true);
    } catch (e) {
      if (!mounted) return;
      _toast(_errMsg(e), error: true);
    } finally {
      if (mounted) setState(() => _enriching = false);
    }
  }

  Future<void> _handleOtherResidentAction(
    PossibleOtherResidentItem item,
    String action,
  ) async {
    if (_actingOtherResident) return;
    setState(() => _actingOtherResident = true);
    try {
      await ref
          .read(accountDossier360ServiceProvider)
          .handlePossibleOtherResidentAction(
            widget.accountId,
            action: action,
            fio: item.fio,
          );
      if (!mounted) return;
      _toast(
        action == 'apply_fio'
            ? 'ФИО лицевого счёта обновлено: ${item.fio}'
            : 'Пометка скрыта',
      );
      await _load(silent: true);
    } catch (e) {
      if (!mounted) return;
      _toast(_errMsg(e), error: true);
    } finally {
      if (mounted) setState(() => _actingOtherResident = false);
    }
  }

  Future<void> _openPhoneDialog() async {
    final acc = _data?.account;
    if (acc == null) return;
    final res = await showAccountPhoneDialog(
      context: context,
      ref: ref,
      accountId: acc.id,
      currentPhone: acc.phone,
      accountLabel: 'Л/С ${acc.accountNumber} · ${acc.fio ?? ''}',
    );
    if (res != null && mounted) {
      await _load(silent: true);
    }
  }

  String _errMsg(Object error) {
    if (error is DioException) {
      final d = error.response?.data;
      if (d is Map && d['detail'] != null) return d['detail'].toString();
      return error.message ?? 'Ошибка сети';
    }
    return error.toString();
  }

  void _toast(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? AppTheme.red(context) : AppTheme.green(context),
      ),
    );
  }

  String _fmtMoney(double v) {
    final absStr = v.abs().toStringAsFixed(2).replaceAll('.', ',');
    final parts = absStr.split(',');
    final whole = parts[0];
    final buf = StringBuffer();
    for (var i = 0; i < whole.length; i++) {
      if (i > 0 && (whole.length - i) % 3 == 0) buf.write(' ');
      buf.write(whole[i]);
    }
    final sign = v < -0.005 ? '−' : '';
    return '$sign$buf,${parts[1]} ₽';
  }

  String _fmtDate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '—';
    final dt = DateTime.tryParse(raw);
    if (dt == null) return raw;
    final l = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(l.day)}.${two(l.month)}.${l.year}';
  }

  Color _paymentStatusColor(BuildContext context, String code) {
    switch (code) {
      case 'good':
      case 'overpaid':
        return AppTheme.green(context);
      case 'chronic_debtor':
        return AppTheme.red(context);
      case 'irregular':
        return AppTheme.orange(context);
      default:
        return Theme.of(context).colorScheme.onSurface.withAlpha(140);
    }
  }

  Color _appealActivityColor(BuildContext context, String level) {
    switch (level) {
      case 'high':
        return AppTheme.red(context);
      case 'medium':
        return AppTheme.orange(context);
      case 'low':
        return AppTheme.accent(context);
      default:
        return AppTheme.green(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final perms = ref.watch(permissionStateProvider);
    final canUpdate = perms.hasPermission(PermissionKey.accountUpdate);
    final canDossier = perms.hasPermission(PermissionKey.residentDossierRead);
    final data = _data;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          children: [
            const Text('Досье жильца 360°'),
            Text(
              data != null
                  ? 'Л/С ${data.account.accountNumber}${data.account.fio != null ? ' · ${data.account.fio}' : ''}'
                  : (widget.accountTitle ?? 'Лицевой счёт #${widget.accountId}'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w400,
                color: cs.onSurface.withAlpha(145),
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        actions: [
          if (canUpdate)
            IconButton(
              key: const Key('dossier360_enrich_btn'),
              tooltip: 'Подтянуть данные из всех обращений ГИС ЖКХ',
              onPressed: _enriching ? null : _enrichFromAppeals,
              icon: _enriching
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync_rounded),
            ),
          IconButton(
            tooltip: 'Обновить',
            onPressed: _loading ? null : () => _load(),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: AppTheme.red(context),
                  title: 'Не удалось загрузить досье',
                  subtitle: _error!,
                  action: FilledButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Повторить'),
                  ),
                )
              : data == null
                  ? const SizedBox.shrink()
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: Center(
                        child: IosAdaptiveBody(
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(16, 10, 16, 48),
                            children: [
                              _buildHeroCard(context, data, canDossier),
                              if (data.account.possibleOtherResidents.isNotEmpty) ...[
                                const SizedBox(height: 10),
                                _buildPossibleOtherResidentsCard(
                                  context,
                                  data.account.possibleOtherResidents,
                                  canUpdate: canUpdate,
                                ),
                              ],
                              const SizedBox(height: 12),
                              IosSegmentedControl<int>(
                                key: const Key('dossier360_tabs'),
                                segments: {
                                  0: 'Обзор и оплаты',
                                  1: 'Жалобы ГИС (${data.appealsSummary.totalCount})',
                                  2: 'Действия (${data.orgActions.timeline.length})',
                                },
                                selected: _tabIndex,
                                onChanged: (v) =>
                                    setState(() => _tabIndex = v),
                              ),
                              const SizedBox(height: 14),
                              if (_tabIndex == 0)
                                ..._buildOverviewTab(
                                  context,
                                  data,
                                  canUpdate: canUpdate,
                                  canDossier: canDossier,
                                )
                              else if (_tabIndex == 1)
                                ..._buildAppealsTab(context, data)
                              else
                                ..._buildActionsTab(context, data),
                            ],
                          ),
                        ),
                      ),
                    ),
    );
  }

  Widget _buildHeroCard(
    BuildContext context,
    AccountDossier360Response data,
    bool canDossier,
  ) {
    final cs = Theme.of(context).colorScheme;
    final acc = data.account;
    final pay = data.paymentDiscipline;
    final ap = data.appealsSummary;
    final payColor = _paymentStatusColor(context, pay.statusCode);
    final apColor = _appealActivityColor(context, ap.activityLevel);

    return IosGlassCard(
      key: const Key('dossier360_hero_card'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IosSquircleIcon(
                icon: Icons.person_search_rounded,
                color: AppTheme.accent(context),
                size: 42,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      acc.fio?.isNotEmpty == true ? acc.fio! : 'ФИО не указано',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Л/С ${acc.accountNumber}${acc.address != null && acc.address!.isNotEmpty ? ' · ${acc.address}' : ''}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurface.withAlpha(165),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              IosStatusPill(
                key: const Key('dossier360_payment_status_pill'),
                label: pay.statusLabel,
                color: payColor,
                icon: Icons.payments_rounded,
              ),
              IosStatusPill(
                key: const Key('dossier360_appeals_activity_pill'),
                label: '${ap.activityLabel} (${ap.totalCount})',
                color: apColor,
                icon: Icons.forum_rounded,
              ),
              IosStatusPill(
                label: data.residentProfile.courtReady
                    ? 'Досье для суда готово'
                    : 'Нет данных для суда: ${data.residentProfile.missingCourtFields.length}',
                color: data.residentProfile.courtReady
                    ? AppTheme.green(context)
                    : AppTheme.orange(context),
                icon: Icons.badge_outlined,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _miniMetric(
                  context,
                  'Текущий долг',
                  _fmtMoney(pay.currentDebt),
                  pay.currentDebt > 100
                      ? AppTheme.red(context)
                      : AppTheme.green(context),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _miniMetric(
                  context,
                  'Оплата за 12 мес.',
                  '${pay.collectionRate12m.toStringAsFixed(0)}%',
                  payColor,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _miniMetric(
                  context,
                  'Жалоб ГИС',
                  '${ap.totalCount} (${ap.last12mCount}/год)',
                  apColor,
                ),
              ),
            ],
          ),
          if (canDossier) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const Key('dossier360_open_court_dossier_btn'),
                onPressed: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ResidentDossierScreen(
                        accountId: acc.id,
                        accountTitle: 'Л/С ${acc.accountNumber}',
                      ),
                    ),
                  );
                  if (mounted) _load(silent: true);
                },
                icon: const Icon(Icons.badge_rounded, size: 17),
                label: const Text('Анкета для суда, паспорт, СНИЛС и сканы'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPossibleOtherResidentsCard(
    BuildContext context,
    List<PossibleOtherResidentItem> items, {
    required bool canUpdate,
  }) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);

    return IosGlassCard(
      key: const Key('dossier360_possible_other_residents_card'),
      tintColor: orange,
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.person_add_alt_1_rounded, color: orange, size: 19),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Возможно проживает другой человек (${items.length})',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: orange,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'В обращениях ГИС ЖКХ по этому Л/С указано ФИО, отличное от ФИО в базе. Основное ФИО счёта не изменено автоматически.',
            style: TextStyle(
              fontSize: 11.5,
              color: cs.onSurface.withAlpha(170),
              height: 1.3,
            ),
          ),
          const SizedBox(height: 8),
          for (final item in items)
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: orange.withAlpha(16),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: orange.withAlpha(60), width: 0.7),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.fio,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      'Обращений: ${item.appealsCount}',
                      if (item.phone != null && item.phone!.isNotEmpty)
                        'Тел: ${formatRuPhoneDisplay(item.phone)}',
                      if (item.email != null && item.email!.isNotEmpty)
                        'Email: ${item.email}',
                    ].join(' · '),
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurface.withAlpha(175),
                    ),
                  ),
                  if (canUpdate) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        OutlinedButton.icon(
                          key: Key('dossier360_apply_other_fio_${item.fio}'),
                          onPressed: _actingOtherResident
                              ? null
                              : () => _handleOtherResidentAction(
                                    item,
                                    'apply_fio',
                                  ),
                          icon: const Icon(Icons.check_rounded, size: 15),
                          label: const Text(
                            'Сделать ФИО счёта',
                            style: TextStyle(fontSize: 11.5),
                          ),
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                        TextButton(
                          key: Key('dossier360_dismiss_other_fio_${item.fio}'),
                          onPressed: _actingOtherResident
                              ? null
                              : () => _handleOtherResidentAction(
                                    item,
                                    'dismiss',
                                  ),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          child: const Text(
                            'Скрыть',
                            style: TextStyle(fontSize: 11.5),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _miniMetric(
    BuildContext context,
    String title,
    String value,
    Color color,
  ) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withAlpha(20),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withAlpha(65), width: 0.7),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(155)),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: color,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  List<Widget> _buildOverviewTab(
    BuildContext context,
    AccountDossier360Response data, {
    required bool canUpdate,
    required bool canDossier,
  }) {
    final cs = Theme.of(context).colorScheme;
    final acc = data.account;
    final prof = data.residentProfile;
    final pay = data.paymentDiscipline;

    return [
      // 1. Контакты и доп. номера
      const IosSectionHeader('Контакты и телефоны (в т.ч. из ГИС ЖКХ)'),
      IosGlassCard(
        key: const Key('dossier360_contacts_card'),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _kvRow(
              context,
              'Основной телефон',
              acc.phone != null && acc.phone!.isNotEmpty
                  ? (acc.phoneDisplay ?? formatRuPhoneDisplay(acc.phone))
                  : 'Не указан',
            ),
            _kvRow(
              context,
              'Электронная почта',
              acc.email?.isNotEmpty == true
                  ? acc.email!
                  : (prof.email?.isNotEmpty == true ? prof.email! : 'Не указана'),
            ),
            if (acc.jkuIdentifier?.isNotEmpty == true)
              _kvRow(context, 'Идентификатор ЖКУ', acc.jkuIdentifier!),
            if (acc.gisEls?.isNotEmpty == true)
              _kvRow(context, 'ЕЛС (ГИС ЖКХ)', acc.gisEls!),
            if (acc.area != null)
              _kvRow(
                context,
                'Площадь / проживающих',
                '${acc.area!.toStringAsFixed(1)} м²${acc.residentsCount != null ? ' · ${acc.residentsCount} чел.' : ''}',
              ),
            if (acc.extraPhones.isNotEmpty) ...[
              const Divider(height: 16),
              Text(
                'Дополнительные номера (${acc.extraPhones.length}):',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface.withAlpha(170),
                ),
              ),
              if (acc.extraPhones.any((ep) => ep.isGisCandidate))
                Text(gisApplicantPhoneHint, style: Theme.of(context).textTheme.bodySmall),
              if (acc.extraPhones.any((ep) => ep.isGisOwnerMatch))
                Text(gisOwnerMatchHint, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 6),
              for (final ep in acc.extraPhones)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.phone_in_talk_rounded,
                        size: 15,
                        color: Color(0xFF25D366),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${ep.displayTitle}${ep.isGisImport ? '\n' : ' — '}'
                              '${ep.phoneDisplay ?? formatRuPhoneDisplay(ep.phone)}',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (ep.gisWhatsappStatus case final status?)
                              Text(status, style: Theme.of(context).textTheme.labelMedium),
                            if (ep.note != null && ep.note!.isNotEmpty)
                              Text(
                                ep.note!,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: cs.onSurface.withAlpha(140),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            if (canUpdate) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('dossier360_edit_phones_btn'),
                  onPressed: _openPhoneDialog,
                  icon: const Icon(Icons.add_call, size: 16),
                  label: const Text('Управлять телефонами Л/С'),
                ),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 14),

      // 2. Идентификационные сведения для суда
      const IosSectionHeader('Сведения собственника (досье для суда)'),
      IosGlassCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _kvRow(context, 'Дата рождения', _fmtDate(prof.birthDate)),
            if (prof.birthPlace?.isNotEmpty == true)
              _kvRow(context, 'Место рождения', prof.birthPlace!),
            _kvRow(
              context,
              'Паспорт',
              (prof.passportSeries?.isNotEmpty == true ||
                      prof.passportNumber?.isNotEmpty == true)
                  ? '${prof.passportSeries ?? ''} ${prof.passportNumber ?? ''}'.trim()
                  : 'Не указан',
            ),
            if (prof.passportIssuedBy?.isNotEmpty == true)
              _kvRow(context, 'Кем выдан', prof.passportIssuedBy!),
            if (prof.passportIssueDate?.isNotEmpty == true ||
                prof.passportDepartmentCode?.isNotEmpty == true)
              _kvRow(
                context,
                'Дата выдачи / код',
                [
                  if (prof.passportIssueDate?.isNotEmpty == true)
                    _fmtDate(prof.passportIssueDate),
                  if (prof.passportDepartmentCode?.isNotEmpty == true)
                    'код ${prof.passportDepartmentCode}',
                ].join(' · '),
              ),
            _kvRow(context, 'СНИЛС', prof.snils ?? 'Не указан'),
            _kvRow(context, 'ИНН', prof.inn ?? 'Не указан'),
            if (prof.registrationAddress?.isNotEmpty == true)
              _kvRow(context, 'Прописка', prof.registrationAddress!),
            if (prof.cadastralNumber?.isNotEmpty == true)
              _kvRow(context, 'Кадастровый №', prof.cadastralNumber!),
            if (prof.egrnNumber?.isNotEmpty == true)
              _kvRow(context, 'Номер ЕГРН', prof.egrnNumber!),
            if (prof.documentsCount > 0)
              _kvRow(context, 'Прикреплённых сканов', '${prof.documentsCount}'),
            if (prof.missingCourtLabels.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'Не хватает для судебного приказа: ${prof.missingCourtLabels.join(', ')}',
                style: TextStyle(
                  fontSize: 12,
                  color: AppTheme.orange(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 14),

      // 3. Платёжная дисциплина («Как платит за услуги»)
      const IosSectionHeader('Как платит за услуги (платёжная дисциплина)'),
      IosGlassCard(
        key: const Key('dossier360_payments_card'),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _kvRow(context, 'Оценка плательщика', pay.statusLabel),
            _kvRow(
              context,
              'Текущий долг${pay.latestPeriod != null ? ' (${pay.latestPeriod})' : ''}',
              _fmtMoney(pay.currentDebt),
            ),
            _kvRow(
              context,
              'Начислено / оплачено (12 мес.)',
              '${_fmtMoney(pay.totalCharged12m)} / ${_fmtMoney(pay.totalPaid12m)} (${pay.collectionRate12m.toStringAsFixed(1)}%)',
            ),
            _kvRow(
              context,
              'Месяцев с оплатой (из ${pay.monthsAnalyzed})',
              '${pay.monthsWithPayment12m} мес. · без оплаты подряд: ${pay.consecutiveUnpaidMonths} мес.',
            ),
            _kvRow(
              context,
              'Последняя оплата',
              pay.lastPaymentDate != null
                  ? '${_fmtDate(pay.lastPaymentDate)}${pay.lastPaymentAmount != null ? ' — ${_fmtMoney(pay.lastPaymentAmount!)}' : ''}'
                  : 'Оплат не найдено',
            ),
            if (pay.monthlyHistory.isNotEmpty) ...[
              const Divider(height: 18),
              Text(
                'Помесячная история (последние ${pay.monthlyHistory.length} мес.):',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface.withAlpha(170),
                ),
              ),
              const SizedBox(height: 8),
              for (final m in pay.monthlyHistory.take(12))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              m.periodLabel ?? m.periodDate ?? '—',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              'Нач: ${_fmtMoney(m.charged)} · Опл: ${_fmtMoney(m.paid)}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: m.paid > 0.01
                                    ? AppTheme.green(context)
                                    : cs.onSurface.withAlpha(155),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _fmtMoney(m.debtEnd),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: m.debtEnd > 100
                              ? AppTheme.red(context)
                              : AppTheme.green(context),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            if (pay.recentPayments.isNotEmpty) ...[
              const Divider(height: 18),
              Text(
                'Последние поступления (${pay.recentPayments.length}):',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface.withAlpha(170),
                ),
              ),
              const SizedBox(height: 6),
              for (final rp in pay.recentPayments.take(10))
                Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 82,
                        child: Text(
                          _fmtDate(rp.date),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurface.withAlpha(160),
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          '${rp.sourceLabel}${rp.service != null ? ' · ${rp.service}' : ''}',
                          style: const TextStyle(fontSize: 12),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        '+${_fmtMoney(rp.amount)}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.green(context),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildAppealsTab(
    BuildContext context,
    AccountDossier360Response data,
  ) {
    final cs = Theme.of(context).colorScheme;
    final ap = data.appealsSummary;
    final apColor = _appealActivityColor(context, ap.activityLevel);

    return [
      // Аналитика жалоб
      IosGlassCard(
        key: const Key('dossier360_appeals_summary_card'),
        tintColor: apColor,
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.analytics_rounded, color: apColor, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Активность жалоб: ${ap.activityLabel}',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: apColor,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _kvRow(
              context,
              'Всего обращений ГИС ЖКХ',
              '${ap.totalCount} (за год: ${ap.last12mCount}, за 90 дн.: ${ap.last90dCount})',
            ),
            _kvRow(
              context,
              'Частота обращений',
              ap.totalCount == 0
                  ? 'Не обращался'
                  : '${ap.avgPerMonth.toStringAsFixed(2)} / мес.${ap.avgDaysBetween != null ? ' (в среднем раз в ${ap.avgDaysBetween!.toStringAsFixed(0)} дн.)' : ''}',
            ),
            _kvRow(
              context,
              'Статусы',
              'Открытых: ${ap.openCount} · Исполнено: ${ap.resolvedCount} · С ответом: ${ap.answeredCount}${ap.collectiveCount > 0 ? ' · Коллективных: ${ap.collectiveCount}' : ''}',
            ),
            if (ap.lastAppealDate != null)
              _kvRow(
                context,
                'Первая / последняя жалоба',
                '${_fmtDate(ap.firstAppealDate)} — ${_fmtDate(ap.lastAppealDate)}',
              ),
            if (ap.topThemes.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final t in ap.topThemes)
                    IosStatusPill(
                      label: '${t.theme} (${t.count})',
                      color: AppTheme.accent(context),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 12),

      if (data.appeals.isEmpty)
        IosEmptyState(
          icon: Icons.mark_email_read_outlined,
          iconColor: AppTheme.green(context),
          title: 'Жалоб из ГИС ЖКХ не найдено',
          subtitle:
              'Когда вы загрузите выгрузку обращений с портала ГИС ЖКХ, жалобы этого жильца, его телефон, почта и полные тексты появятся здесь автоматически.',
        )
      else
        for (final item in data.appeals)
          _buildAppealCard(context, item, cs),
    ];
  }

  Widget _buildAppealCard(
    BuildContext context,
    Account360AppealItem item,
    ColorScheme cs,
  ) {
    final isResolved = item.status == 'resolved' ||
        item.status == 'closed' ||
        (item.gisAppealStatus ?? '').toLowerCase() == 'исполнено';
    final statusColor =
        isResolved ? AppTheme.green(context) : AppTheme.orange(context);

    return IosGlassCard(
      key: Key('dossier360_appeal_${item.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.theme,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_fmtDate(item.appealDate ?? item.createdAt)}'
                      '${item.gisAppealNumber != null ? ' · № ${item.gisAppealNumber}' : ''}'
                      '${item.dueDate != null ? ' · срок: ${item.dueDate}' : ''}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurface.withAlpha(155),
                      ),
                    ),
                  ],
                ),
              ),
              IosStatusPill(
                label: item.gisAppealStatus ?? (isResolved ? 'Исполнено' : 'В работе'),
                color: statusColor,
              ),
            ],
          ),
          if (item.collective || item.applicantOrg != null) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (item.collective)
                  IosStatusPill(
                    label: 'Коллективное обращение',
                    color: AppTheme.red(context),
                  ),
                if (item.applicantOrg != null && item.applicantOrg!.isNotEmpty)
                  IosStatusPill(
                    label: 'От организации: ${item.applicantOrg}',
                    color: AppTheme.systemPurple,
                  ),
              ],
            ),
          ],
          if (item.applicantFio != null ||
              item.applicantPhone != null ||
              item.applicantEmail != null ||
              item.applicantInn != null ||
              item.applicantAddress != null) ...[
            const SizedBox(height: 6),
            Text(
              [
                if (item.applicantFio != null) 'Заявитель: ${item.applicantFio}',
                if (item.applicantPhoneDisplay != null ||
                    item.applicantPhone != null)
                  'Тел: ${item.applicantPhoneDisplay ?? item.applicantPhone}',
                if (item.applicantEmail != null) 'Email: ${item.applicantEmail}',
                if (item.applicantInn != null) 'ИНН: ${item.applicantInn}',
                if (item.applicantAddress != null)
                  'Адрес заявителя: ${item.applicantAddress}',
              ].join(' · '),
              style: TextStyle(
                fontSize: 11.5,
                color: cs.onSurface.withAlpha(165),
              ),
            ),
          ],
          const Divider(height: 16),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Текст жалобы:',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface.withAlpha(175),
                  ),
                ),
              ),
              if (item.id > 0)
                TextButton.icon(
                  key: Key('dossier360_open_appeal_${item.id}'),
                  onPressed: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            IncidentDetailScreen(incidentId: item.id),
                      ),
                    );
                    if (mounted) _load(silent: true);
                  },
                  icon: const Icon(Icons.open_in_new_rounded, size: 15),
                  label: const Text('Открыть', style: TextStyle(fontSize: 12)),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                ),
              if (item.text.isNotEmpty)
                IconButton(
                  tooltip: 'Скопировать текст жалобы',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: item.text));
                    _toast('Текст жалобы скопирован');
                  },
                ),
            ],
          ),
          const SizedBox(height: 4),
          SelectableText(
            item.text.isNotEmpty ? item.text : '(Текст обращения пуст)',
            style: const TextStyle(fontSize: 13, height: 1.4),
          ),
          if (item.answerText != null && item.answerText!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.green(context).withAlpha(18),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppTheme.green(context).withAlpha(65),
                  width: 0.7,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Ответ организации${item.answerExecutorName != null ? ' (${item.answerExecutorName})' : ''}:',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.green(context),
                    ),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    item.answerText!,
                    style: const TextStyle(fontSize: 12.5, height: 1.35),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildActionsTab(
    BuildContext context,
    AccountDossier360Response data,
  ) {
    final cs = Theme.of(context).colorScheme;
    final act = data.orgActions;
    final legal = act.legalCase;
    final pSum = act.promisesSummary;

    return [
      if (legal != null) ...[
        const IosSectionHeader('Судебно-претензионная работа'),
        IosGlassCard(
          tintColor: legal['has_court_decision'] == true
              ? AppTheme.red(context)
              : AppTheme.systemPurple,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _kvRow(context, 'Этап', legal['stage_label']?.toString() ?? '—'),
              _kvRow(
                context,
                'Взыскание',
                legal['recovery_label']?.toString() ?? '—',
              ),
              if (legal['court_name'] != null)
                _kvRow(context, 'Суд', legal['court_name'].toString()),
              if (legal['case_number'] != null)
                _kvRow(context, '№ дела', legal['case_number'].toString()),
              if (legal['decision_date'] != null ||
                  legal['court_decision_number'] != null)
                _kvRow(
                  context,
                  'Решение суда',
                  [
                    if (legal['decision_date'] != null)
                      _fmtDate(legal['decision_date'].toString()),
                    if (legal['court_decision_number'] != null)
                      '№ ${legal['court_decision_number']}',
                  ].join(' · '),
                ),
              if (legal['claimed_principal'] != null)
                _kvRow(
                  context,
                  'Сумма иска',
                  _fmtMoney((legal['claimed_principal'] as num).toDouble()),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],

      if (act.promises.isNotEmpty) ...[
        IosSectionHeader(
          'Обещания оплаты (всего ${pSum['total'] ?? act.promises.length} · выполнено ${pSum['fulfilled'] ?? 0} · нарушено ${pSum['broken'] ?? 0})',
        ),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              for (final pr in act.promises.take(8))
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'До ${_fmtDate(pr['promised_date']?.toString())}'
                          '${pr['promised_amount'] != null ? ' · ${_fmtMoney((pr['promised_amount'] as num).toDouble())}' : ''}'
                          '${pr['note'] != null && pr['note'].toString().isNotEmpty ? ' — ${pr['note']}' : ''}',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                      IosStatusPill(
                        label: pr['status'] == 'fulfilled'
                            ? 'Выполнено'
                            : (pr['status'] == 'broken'
                                ? 'Нарушено'
                                : 'Ожидает'),
                        color: pr['status'] == 'fulfilled'
                            ? AppTheme.green(context)
                            : (pr['status'] == 'broken'
                                ? AppTheme.red(context)
                                : AppTheme.orange(context)),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],

      if (act.debtNotices.isNotEmpty) ...[
        IosSectionHeader(
          'Уведомления и претензии о долге (${act.debtNoticesCount})',
        ),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              for (final dn in act.debtNotices.take(8))
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${_fmtDate(dn['issued_date']?.toString())} · '
                          '${_fmtMoney(((dn['debt_amount'] as num?) ?? 0).toDouble())}'
                          '${dn['note'] != null && dn['note'].toString().isNotEmpty ? ' — ${dn['note']}' : ''}',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                      IosStatusPill(
                        label: dn['notice_type'] == 'court'
                            ? 'Судебное'
                            : (dn['notice_type'] == 'pretrial'
                                ? 'Досудебное'
                                : 'Предупреждение'),
                        color: dn['notice_type'] == 'court'
                            ? AppTheme.red(context)
                            : AppTheme.orange(context),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],

      if (act.recalcs.isNotEmpty) ...[
        IosSectionHeader('Перерасчёты (${act.recalcs.length})'),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              for (final rc in act.recalcs.take(8))
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${_fmtDate(rc['date']?.toString())} · ${rc['service'] ?? 'Услуга'}'
                          '${rc['note'] != null && rc['note'].toString().isNotEmpty ? ' — ${rc['note']}' : ''}',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                      Text(
                        _fmtMoney(((rc['amount'] as num?) ?? 0).toDouble()),
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.systemPurple,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],

      if (act.whatsappDialogs.isNotEmpty) ...[
        IosSectionHeader('Переписка в WhatsApp (${act.whatsappDialogs.length})'),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              for (final wc in act.whatsappDialogs)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.chat_rounded,
                        size: 16,
                        color: Color(0xFF25D366),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${wc['phone_display'] ?? wc['phone']} · сообщ.: ${wc['messages_count'] ?? 0}',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (wc['last_message_text'] != null)
                              Text(
                                wc['last_message_text'].toString(),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: cs.onSurface.withAlpha(165),
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],

      const IosSectionHeader('Хронология всех событий и действий'),
      if (act.timeline.isEmpty)
        IosEmptyState(
          icon: Icons.history_rounded,
          iconColor: cs.onSurface.withAlpha(120),
          title: 'Событий пока нет',
          subtitle:
              'Здесь собираются жалобы ГИС ЖКХ, оплаты, перерасчёты, обещания оплаты и WhatsApp-диалоги.',
        )
      else
        IosGlassCard(
          key: const Key('dossier360_timeline_card'),
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              for (var i = 0; i < act.timeline.length; i++) ...[
                if (i > 0) const Divider(height: 14),
                _buildTimelineRow(context, act.timeline[i], cs),
              ],
            ],
          ),
        ),
    ];
  }

  Widget _buildTimelineRow(
    BuildContext context,
    Account360TimelineItem item,
    ColorScheme cs,
  ) {
    IconData icon;
    Color color;
    switch (item.type) {
      case 'gis_appeal':
        icon = Icons.report_problem_rounded;
        color = AppTheme.orange(context);
      case 'payment':
        icon = Icons.payments_rounded;
        color = AppTheme.green(context);
      case 'promise':
        icon = Icons.handshake_rounded;
        color = AppTheme.accent(context);
      case 'debt_notice':
        icon = Icons.gavel_rounded;
        color = AppTheme.red(context);
      case 'whatsapp':
        icon = Icons.chat_rounded;
        color = const Color(0xFF25D366);
      default:
        icon = Icons.tune_rounded;
        color = AppTheme.systemPurple;
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 17, color: color),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (item.subtitle.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    item.subtitle,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurface.withAlpha(160),
                    ),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Text(
          _fmtDate(item.date),
          style: TextStyle(
            fontSize: 11,
            color: cs.onSurface.withAlpha(140),
          ),
        ),
      ],
    );
  }

  Widget _kvRow(BuildContext context, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 128,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: cs.onSurface.withAlpha(155),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
