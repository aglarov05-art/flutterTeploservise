import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/gis_details_models.dart';
import '../models/legal_case_models.dart';
import '../models/permission_key.dart';
import '../services/file_export_helper.dart';
import '../services/gis_details_service.dart';
import '../services/legal_case_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import '../utils/gis_validators.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/controlled_dialog.dart';
import '../widgets/ios_ui.dart';
import '../widgets/legal_case_badge.dart';
import '../widgets/legal_case_sheet.dart';
import '../widgets/private_document_viewer.dart';
import 'account_dossier_360_screen.dart';
import 'accountant_help_screen.dart';
import 'resource_rules_screen.dart';
import 'announcement_editor_screen.dart';
import 'gis_params_screen.dart';
import 'resident_dossier_screen.dart';

/// Комнаты и основания лицевого счёта — листы «Комнаты», «Информация о
/// комнатах» (шаблон МКД) и «Основания» (шаблон ЛС).
///
/// Раньше комнат в приложении не было, а основания (договоры соцнайма,
/// ресурсоснабжения, ТКО) не велись вовсе — эти листы выгружались
/// пустыми.
class AccountDetailsScreen extends ConsumerStatefulWidget {
  final int accountId;
  final String accountTitle;

  /// Тип помещения: от него зависит, какая группа расширенных
  /// параметров относится к счёту.
  final String? premisesType;

  const AccountDetailsScreen({
    super.key,
    required this.accountId,
    required this.accountTitle,
    this.premisesType,
  });

  @override
  ConsumerState<AccountDetailsScreen> createState() =>
      _AccountDetailsScreenState();
}

/// Типы оснований — строго из выпадающего списка шаблона ЛС.
const _basisTypes = <String>[
  'Договор ресурсоснабжения (ЛС РСО или ЛС РЦ)',
  'Договор социального найма жилого помещения (ЛС ОГВ/ОМС или ЛС РЦ)',
  'Договор по обращению с ТКО (ЛС ТКО или ЛС РЦ)',
];

/// В API хранятся коды из A. В форме и XLSX используются подписи из B.
const _socialTypes = <String, String>{
  'DWELLING_APARTMENT': 'Договор социального найма жилого помещения',
  'SOCIAL_FUND': 'Договор найма жилого помещения жилищного фонда социального использования',
  'STATE_MUNICIPAL_FUND': 'Договор найма жилого помещения государственного или муниципального жилищного фонда',
};

String? _editableBasis(String? raw) {
  if (raw == null) return _basisTypes.first;
  final name = raw.toLowerCase();
  if (name.contains('ресурсоснабжения')) return _basisTypes[0];
  if (name.contains('социального найма')) return _basisTypes[1];
  if (name.contains('тко') || name.contains('твердыми коммунальными')) return _basisTypes[2];
  return null;
}

class _AccountDetailsScreenState extends ConsumerState<AccountDetailsScreen>
    with RealtimeScreenMixin<AccountDetailsScreen> {
  List<GisRoom> _rooms = [];
  List<AccountBasis> _bases = [];
  LegalCaseSummary? _legalCase;
  bool _loading = true;
  String? _error;
  bool _closedOnDelete = false;
  int _request = 0;
  bool _refreshing = false;

  bool get _isNonLiving => widget.premisesType == 'Нежилое помещение';

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      const {
        'gis_room',
        'gis_account_basis',
        'gis_parameter',
        'account',
        'resident_profile',
        'legal_case',
      },
      where: (e) {
        if (e.isSystemReload) return true;
        if (e.entityType == 'account') return e.affectsId(widget.accountId);
        final owner = e.entityData?['account_id'] ?? e.changes?['account_id'] ??
            (e.parentType == 'account' ? e.parentId : null);
        if (owner != null) return owner.toString() == widget.accountId.toString();
        if (e.entityType == 'legal_case') return e.affectsId(widget.accountId);
        return e.parentId == null || e.parentId == widget.accountId;
      },
      readsFromServer: true,
      onEvents: (events) {
        final deleted = events.any(
          (e) =>
              e.entityType == 'account' &&
              e.action == RealtimeAction.delete &&
              e.affectsId(widget.accountId),
        );
        if (deleted) {
          if (_closedOnDelete || !mounted) return;
          _closedOnDelete = true;
          _toast('Лицевой счёт удалён на другом устройстве', error: true);
          ++_request;
          final route = ModalRoute.of(context);
          if (route != null && route.isActive && !route.isFirst) {
            Navigator.of(context).removeRoute(route);
          }
          return;
        }
        final legalEvents = events
            .where((e) => e.entityType == 'legal_case' && e.entityData != null)
            .toList();
        if (legalEvents.isNotEmpty && !_refreshing &&
            ref.read(permissionStateProvider).hasPermission(PermissionKey.legalCaseRead)) {
          final nextSummary = LegalCaseSummary.fromJson(
            legalEvents.last.entityData!,
          );
          if (mounted) {
            setState(() => _legalCase = nextSummary);
          }
          if (events.length == legalEvents.length && events.every((e) => !e.isBulkReload)) {
            return;
          }
        }
        _load(silent: true);
      },
    );
  }

  Future<void> _load({bool silent = false}) async {
    if (!mounted || _closedOnDelete) return;
    final request = ++_request;
    _refreshing = true;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final service = ref.read(gisDetailsServiceProvider);
      final canReadLegal = ref
          .read(permissionStateProvider)
          .hasPermission(PermissionKey.legalCaseRead);
      final legalFuture = canReadLegal
          ? ref
              .read(legalCaseServiceProvider)
              .getAccountLegalCase(widget.accountId)
              .then<LegalCaseSummary?>((d) => d.summary)
              .catchError((_) => _legalCase)
          : Future<LegalCaseSummary?>.value(null);
      final results = await Future.wait<Object?>([
        service.getRooms(widget.accountId),
        service.getBases(widget.accountId),
        legalFuture,
      ]);
      if (!mounted || request != _request) return;
      _error = null;
      _rooms = results[0] as List<GisRoom>;
      _bases = results[1] as List<AccountBasis>;
      _legalCase = results[2] as LegalCaseSummary?;
    } catch (e) {
      if (!mounted || request != _request) return;
      if (!silent || _loading) _error = _message(e);
    }
    _refreshing = false;
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _openLegalCaseSheet() async {
    final updated = await showLegalCaseSheet(
      context,
      accountId: widget.accountId,
      accountNumber: widget.accountTitle,
      initialSummary: _legalCase,
    );
    if (!mounted || updated == null) return;
    setState(() => _legalCase = updated.summary);
  }

  Future<void> _previewDecisionFile() async {
    final lc = _legalCase;
    if (lc == null || !lc.hasDecisionFile) return;
    final service = ref.read(legalCaseServiceProvider);
    final filename = lc.decisionFileOriginalName ?? 'court_decision.pdf';
    final mime = lc.decisionFileMimeType ?? 'application/pdf';
    if (lc.canPreviewDecisionFile) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PrivateDocumentViewerScreen(
            title: 'Решение суда',
            filename: filename,
            mimeType: mime,
            loadBytes: () async {
              final dl = await service.downloadDecisionFile(
                widget.accountId,
                inline: true,
                fallbackFilename: filename,
                fallbackMimeType: mime,
              );
              return dl.bytes;
            },
          ),
        ),
      );
      return;
    }
    try {
      final dl = await service.downloadDecisionFile(
        widget.accountId,
        inline: false,
        fallbackFilename: filename,
        fallbackMimeType: mime,
      );
      final saved = await FileExportHelper.exportBytes(
        bytes: dl.bytes,
        fileName: dl.filename,
        mimeType: dl.mimeType,
        subject: 'Решение суда · ${widget.accountTitle}',
      );
      _toast(saved != null ? 'Сохранено: $saved' : 'Файл готов: ${dl.filename}');
    } catch (e) {
      _toast(_message(e), error: true);
    }
  }

  String _message(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map && data['detail'] != null) return '${data['detail']}';
      return error.message ?? 'Ошибка сети';
    }
    return '$error';
  }

  void _toast(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? AppTheme.red(context) : AppTheme.green(context),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final perms = ref.watch(permissionStateProvider);
    final canDossier = perms.hasPermission(PermissionKey.residentDossierRead);
    final canLegal = perms.hasPermission(PermissionKey.legalCaseRead);
    final canAnnouncement = perms.hasPermission(PermissionKey.announcementCreate);
    final lc = _legalCase;
    final hasVisibleLegalBadge = lc != null &&
        (lc.isActiveCourtDecision || lc.isInWork || lc.isRecovered);

    return Scaffold(
      appBar: AppBar(
        title: Column(
          children: [
            const Text('Сведения ГИС по счёту', maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              widget.accountTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w400,
                color: cs.onSurface.withAlpha(140),
              ),
            ),
          ],
        ),
        actions: const [AccountantHelpButton(AccountantTopic.account)],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: AppTheme.red(context),
                  title: 'Ошибка загрузки',
                  subtitle: _error!,
                  action: FilledButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Повторить'),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: Center(
                    child: IosAdaptiveBody(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 80),
                        children: [
                          if (perms.hasPermission(PermissionKey.accountRead))
                            IosGlassCard(
                              margin: const EdgeInsets.only(bottom: 14),
                              child: IosNavTile(
                                icon: Icons.calculate_outlined,
                                iconColor: AppTheme.accent(context),
                                title: 'Режимы и расчёт начислений',
                                subtitle: 'Формулы последнего документа и правила по услугам',
                                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                                  builder: (_) => ResourceRulesScreen(
                                    accountId: widget.accountId, accountTitle: widget.accountTitle,
                                  ),
                                )),
                              ),
                            ),
                          if (canDossier || canLegal || canAnnouncement)
                            IosGlassCard(
                              margin: const EdgeInsets.only(bottom: 14),
                              child: Column(
                                children: [
                                  IosNavTile(
                                    key: const Key('account_details_dossier_360_tile'),
                                    icon: Icons.person_search_rounded,
                                    iconColor: AppTheme.systemPurple,
                                    title: 'Полное досье 360° (жалобы и оплаты)',
                                    subtitle:
                                        'Жалобы ГИС ЖКХ с текстами, как платит, действия с организацией',
                                    onTap: () => Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => AccountDossier360Screen(
                                          accountId: widget.accountId,
                                          accountTitle: widget.accountTitle,
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (canDossier || canLegal || canAnnouncement)
                                    const Divider(height: 1, indent: 56),
                                  if (canDossier)
                                    IosNavTile(
                                      icon: Icons.badge_rounded,
                                      iconColor: AppTheme.accent(context),
                                      title: 'Досье жильца и документы',
                                      subtitle:
                                          'Анкета, паспорт, СНИЛС, ИНН, ЕГРН и сканы',
                                      onTap: () => Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => ResidentDossierScreen(
                                            accountId: widget.accountId,
                                            accountTitle: widget.accountTitle,
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (canDossier && canLegal)
                                    const Divider(height: 1, indent: 56),
                                  if (canLegal) ...[
                                    IosNavTile(
                                      key: const Key('account_details_legal_case_tile'),
                                      icon: Icons.gavel_rounded,
                                      iconColor: lc?.isActiveCourtDecision == true
                                          ? AppTheme.red(context)
                                          : AppTheme.systemPurple,
                                      title: 'Судебно-претензионная работа',
                                      subtitle: lc == null ||
                                              lc.stage == LegalCaseStage.none
                                          ? 'Этапы 1–5, загрузка решения суда, статус взыскания'
                                          : (lc.isRecovered
                                              ? lc.recoveryStatus.label
                                              : lc.stage.label),
                                      trailing: hasVisibleLegalBadge
                                          ? LegalCaseStatusBadge(
                                              legalCase: lc,
                                              compact: true,
                                              showRecovered: true,
                                            )
                                          : null,
                                      onTap: _openLegalCaseSheet,
                                    ),
                                    if (lc?.hasDecisionFile == true)
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          56,
                                          0,
                                          14,
                                          10,
                                        ),
                                        child: Align(
                                          alignment: Alignment.centerLeft,
                                          child: OutlinedButton.icon(
                                            key: const Key(
                                              'account_details_preview_decision_file_btn',
                                            ),
                                            onPressed: _previewDecisionFile,
                                            icon: const Icon(
                                              Icons.description_rounded,
                                              size: 16,
                                            ),
                                            label: Text(
                                              lc!.decisionFileOriginalName ??
                                                  'Открыть файл решения суда',
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                  if ((canDossier || canLegal) && canAnnouncement)
                                    const Divider(height: 1, indent: 56),
                                  if (canAnnouncement)
                                    IosNavTile(
                                      icon: Icons.campaign_rounded,
                                      iconColor: AppTheme.orange(context),
                                      title: 'Отправить объявление этому жильцу',
                                      subtitle:
                                          'Срочное уведомление на экран телефона жильца',
                                      onTap: () => Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) =>
                                              AnnouncementEditorScreen(
                                            initialTargetType: 'account',
                                            initialAccountId: widget.accountId,
                                            initialAccountLabel:
                                                widget.accountTitle,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          IosGlassCard(
                            margin: const EdgeInsets.only(bottom: 20),
                            child: IosNavTile(
                              icon: Icons.list_alt_rounded,
                              iconColor: Colors.deepPurple,
                              title: 'Расширенные сведения',
                              subtitle: _isNonLiving
                                  ? 'Назначение нежилого помещения'
                                  : 'Комнаты, проживающие',
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => GisParamsScreen(
                                    groupKey: _isNonLiving
                                        ? 'nonliving_info'
                                        : 'living_info',
                                    ownerType: 'premises',
                                    ownerId: widget.accountId,
                                    ownerTitle: widget.accountTitle,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          _header('Комнаты', _rooms.length),
                          if (_rooms.isEmpty)
                            const IosSectionFooter(
                              'Комнаты нужны только для коммунальных '
                              'квартир — лист «Комнаты» шаблона.',
                              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                            ),
                          ..._rooms.map(_roomTile),
                          _addButton('Добавить комнату', _editRoom),
                          const SizedBox(height: 20),
                          _header('Основания', _bases.length),
                          if (_bases.isEmpty)
                            const IosSectionFooter(
                              'Договор, по которому ведётся счёт — лист '
                              '«Основания» шаблона лицевых счетов.',
                              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                            ),
                          ..._bases.map(_basisTile),
                          _addButton('Добавить основание', _editBasis),
                        ],
                      ),
                    ),
                  ),
                ),
    );
  }

  Widget _header(String title, int count) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Row(
          children: [
            Text(
              title.toUpperCase(),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.6,
                color: Theme.of(context).colorScheme.onSurface.withAlpha(135),
              ),
            ),
            const SizedBox(width: 8),
            IosStatusPill(label: '$count', color: AppTheme.accent(context)),
          ],
        ),
      );

  Widget _addButton(String label, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: OutlinedButton.icon(
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(label),
          onPressed: onTap,
        ),
      );

  Widget _roomTile(GisRoom item) {
    final details = [
      if (item.area != null) '${item.area} кв.м',
      if ((item.cadastralNumber ?? '').isNotEmpty) item.cadastralNumber!,
    ].join(' · ');
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: const IosSquircleIcon(
          icon: Icons.meeting_room_rounded,
          color: Colors.teal,
          size: 34,
        ),
        title: Text('Комната №${item.number}',
            style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: details.isEmpty ? null : Text(details),
        trailing: PopupMenuButton<String>(
          onSelected: (value) {
            if (value == 'edit') _editRoom(item);
            if (value == 'params') {
              Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => GisParamsScreen(
                  groupKey: 'room_info',
                  ownerType: 'room',
                  ownerId: item.id!,
                  ownerTitle: 'Комната №${item.number}',
                ),
              ));
            }
            if (value == 'delete') _deleteRoom(item);
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'edit', child: Text('Изменить')),
            PopupMenuItem(value: 'params', child: Text('Расширенные сведения')),
            PopupMenuItem(value: 'delete', child: Text('Удалить')),
          ],
        ),
        onTap: () => _editRoom(item),
      ),
    );
  }

  Widget _basisTile(AccountBasis item) {
    final number = item.socialNumber ?? item.supplyNumber ?? item.wasteNumber;
    final date = item.socialDate ?? item.supplyDate ?? item.wasteDate;
    final details = [
      if ((item.basisIdentifier ?? '').isNotEmpty)
        'ид. ${item.basisIdentifier}',
      if ((number ?? '').isNotEmpty) '№ $number',
      if (date != null)
        '${date.day.toString().padLeft(2, '0')}.'
            '${date.month.toString().padLeft(2, '0')}.${date.year}',
    ].join(' · ');
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: IosSquircleIcon(
          icon: Icons.description_rounded,
          color: AppTheme.orange(context),
          size: 34,
        ),
        title: Text(item.basisType,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        subtitle: Text(details.isEmpty ? 'нет номера договора' : details),
        trailing: PopupMenuButton<String>(
          onSelected: (value) {
            if (value == 'edit') _editBasis(item);
            if (value == 'delete') _deleteBasis(item);
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'edit', child: Text('Изменить')),
            PopupMenuItem(value: 'delete', child: Text('Удалить')),
          ],
        ),
        onTap: () => _editBasis(item),
      ),
    );
  }

  // ─────────────────────────── комнаты ───────────────────────────

  Future<void> _editRoom([GisRoom? item]) async {
    final number = TextEditingController(text: item?.number ?? '');
    final area = TextEditingController(text: item?.area?.toString() ?? '');
    final cadastral =
        TextEditingController(text: item?.cadastralNumber ?? '');
    // Привязка комнаты к ЕГРП — колонка D листа «Доп критерии поиска в
    // ЕГРП». Нужна, когда по кадастровому номеру комнату не нашли.
    final egrpConditional =
        TextEditingController(text: item?.gisEgrpConditionalNumber ?? '');
    final egrpRegNumber =
        TextEditingController(text: item?.gisEgrpRegistrationNumber ?? '');
    final egrpRegDate = TextEditingController(
      text: item?.gisEgrpRegistrationDate
              ?.toIso8601String()
              .split('T')
              .first ??
          '',
    );
    var confirmed = item?.confirmed ?? true;
    String? egrpError;

    final saved = await showControlledDialog<bool>(
      controllers: [number, area, cadastral, egrpConditional, egrpRegNumber, egrpRegDate],
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: Text(item == null ? 'Новая комната' : 'Комната'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: number,
                  decoration: const InputDecoration(
                    labelText: 'Номер комнаты *',
                    helperText: 'Обязательное поле портала',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: area,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration:
                      const InputDecoration(labelText: 'Площадь, кв.м'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: cadastral,
                  decoration: const InputDecoration(
                    labelText: 'Кадастровый номер',
                    helperText: 'Пусто — выгрузится «отсутствует»',
                  ),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Информация подтверждена'),
                  value: confirmed,
                  onChanged: (v) => setDialog(() => confirmed = v),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: egrpConditional,
                  decoration: const InputDecoration(
                    labelText: 'Условный номер ЕГРП',
                    helperText: 'лист «Доп критерии поиска в ЕГРП»',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: egrpRegNumber,
                  decoration: const InputDecoration(
                    labelText: 'Номер гос. регистрации права',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: egrpRegDate,
                  decoration: InputDecoration(
                    errorText: egrpError,
                    errorMaxLines: 3,
                    labelText: 'Дата гос. регистрации права',
                    hintText: 'ГГГГ-ММ-ДД',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Отмена')),
            FilledButton(
                onPressed: () {
                  final error = gisEgrpError(egrpConditional.text, egrpRegNumber.text, egrpRegDate.text);
                  if (error != null) {
                    setDialog(() => egrpError = error);
                    return;
                  }
                  Navigator.of(ctx).pop(true);
                },
                child: const Text('Сохранить')),
          ],
        ),
      ),
    );
    if (!mounted || saved != true) return;
    if (number.text.trim().isEmpty) {
      _toast('Укажите номер комнаты', error: true);
      return;
    }

    final body = GisRoom(
      accountId: widget.accountId,
      number: number.text.trim(),
      area: double.tryParse(area.text.replaceAll(',', '.')),
      cadastralNumber:
          cadastral.text.trim().isEmpty ? null : cadastral.text.trim(),
      confirmed: confirmed,
      gisEgrpConditionalNumber: egrpConditional.text.trim().isEmpty
          ? null
          : egrpConditional.text.trim(),
      gisEgrpRegistrationNumber: egrpRegNumber.text.trim().isEmpty
          ? null
          : egrpRegNumber.text.trim(),
      gisEgrpRegistrationDate: parseGisDate(egrpRegDate.text.trim()),
    );
    try {
      final service = ref.read(gisDetailsServiceProvider);
      if (item?.id == null) {
        await service.createRoom(body);
      } else {
        await service.updateRoom(item!.id!, body);
      }
      await _load();
      _toast('Сохранено');
    } catch (e) {
      _toast(_message(e), error: true);
    }
  }

  Future<void> _deleteRoom(GisRoom item) async {
    if (!await _confirm('Удалить комнату №${item.number}?') || !mounted) return;
    try {
      await ref.read(gisDetailsServiceProvider).deleteRoom(item.id!);
      await _load();
      _toast('Комната удалена');
    } catch (e) {
      _toast(_message(e), error: true);
    }
  }

  // ─────────────────────────── основания ───────────────────────────

  Future<void> _editBasis([AccountBasis? item]) async {
    final initial = _editableBasis(item?.basisType);
    if (initial == null) {
      _toast('Основание из реестра ГИС ЖКХ определяется автоматически и не входит в шаблон импорта.');
      return;
    }
    var basisType = initial;
    String? socialType = _socialTypes.containsKey(item?.socialType) ? item?.socialType : null;
    var supplyNotPublic = item?.supplyNotPublic ?? false;
    String? error;
    final identifier =
        TextEditingController(text: item?.basisIdentifier ?? '');
    final number = TextEditingController(
        text: item?.socialNumber ?? item?.supplyNumber ?? item?.wasteNumber ?? '');
    DateTime? signed = item?.socialDate ?? item?.supplyDate ?? item?.wasteDate;
    DateTime? effective = item?.wasteEffectiveDate;

    String fmt(DateTime? d) => d == null
        ? 'не указана'
        : '${d.day.toString().padLeft(2, '0')}.'
            '${d.month.toString().padLeft(2, '0')}.${d.year}';

    final saved = await showControlledDialog<bool>(
      controllers: [identifier, number],
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          final isSocial = basisType.contains('социального найма');
          final isSupply = basisType.contains('ресурсоснабжения');
          final isWaste = basisType.contains('ТКО');
          return AlertDialog(
            title: Text(item == null ? 'Новое основание' : 'Основание'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (error != null)
                    Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                  DropdownButtonFormField<String>(
                    initialValue: basisType,
                    isExpanded: true,
                    decoration:
                        const InputDecoration(labelText: 'Тип основания *'),
                    items: [
                      for (final t in _basisTypes)
                        DropdownMenuItem(
                          value: t,
                          child: Text(t, style: const TextStyle(fontSize: 13)),
                        ),
                    ],
                    onChanged: (v) => setDialog(() {
                      if (v == null || v == basisType) return;
                      basisType = v;
                      identifier.clear();
                      number.clear();
                      socialType = null;
                      supplyNotPublic = false;
                      signed = effective = null;
                      error = null;
                    }),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: identifier,
                    decoration: const InputDecoration(
                      labelText: 'Идентификатор основания',
                      helperText: 'Присваивает портал. Если он есть, '
                          'номер договора не обязателен',
                    ),
                  ),
                  if (isSocial) ...[
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: socialType,
                      isExpanded: true,
                      decoration:
                          const InputDecoration(labelText: 'Тип договора'),
                      items: [
                        for (final e in _socialTypes.entries)
                          DropdownMenuItem(
                            value: e.key,
                            child: Text(e.value,
                                style: const TextStyle(fontSize: 13)),
                          ),
                      ],
                      onChanged: (v) => setDialog(() => socialType = v),
                    ),
                  ],
                  if (isSupply) ...[
                    const SizedBox(height: 8),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Договор не публичный',
                          style: TextStyle(fontSize: 14)),
                      subtitle: const Text(
                          'заключён на бумаге или в электронной форме',
                          style: TextStyle(fontSize: 11)),
                      value: supplyNotPublic,
                      onChanged: (v) => setDialog(() => supplyNotPublic = v),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: number,
                    decoration: const InputDecoration(
                        labelText: 'Номер договора'),
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Дата заключения',
                        style: TextStyle(fontSize: 14)),
                    subtitle: Text(fmt(signed)),
                    trailing: const Icon(Icons.calendar_today, size: 18),
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: signed ?? DateTime.now(),
                        firstDate: DateTime(1990),
                        lastDate: DateTime(2100),
                      );
                      if (ctx.mounted && picked != null) setDialog(() => signed = picked);
                    },
                  ),
                  if (isWaste)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Дата вступления в силу',
                          style: TextStyle(fontSize: 14)),
                      subtitle: Text(fmt(effective)),
                      trailing: const Icon(Icons.calendar_today, size: 18),
                      onTap: () async {
                        final picked = await showDatePicker(
                          context: ctx,
                          initialDate: effective ?? signed ?? DateTime.now(),
                          firstDate: DateTime(1990),
                          lastDate: DateTime(2100),
                        );
                        if (ctx.mounted && picked != null) setDialog(() => effective = picked);
                      },
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: const Text('Отмена')),
              FilledButton(
                  onPressed: () {
                    final hasId = identifier.text.trim().isNotEmpty;
                    final hasNumber = number.text.trim().isNotEmpty;
                    String? issue;
                    if (!hasId && isSocial && (socialType == null || !hasNumber || signed == null)) {
                      issue = 'Укажите тип, номер и дату соцнайма либо идентификатор';
                    } else if (!hasId && isSupply && supplyNotPublic && (!hasNumber || signed == null)) {
                      issue = 'Укажите номер и дату непубличного договора либо идентификатор';
                    } else if (!hasId && isWaste && (!hasNumber || signed == null || effective == null)) {
                      issue = 'Укажите номер и обе даты договора ТКО либо идентификатор';
                    }
                    if (issue != null) {
                      setDialog(() => error = issue);
                      return;
                    }
                    Navigator.of(ctx).pop(true);
                  },
                  child: const Text('Сохранить')),
            ],
          );
        },
      ),
    );
    if (!mounted || saved != true) return;

    final isSocial = basisType.contains('социального найма');
    final isSupply = basisType.contains('ресурсоснабжения');
    final isWaste = basisType.contains('ТКО');
    final text = number.text.trim();
    final payload = AccountBasis(
      accountId: widget.accountId,
      basisType: basisType,
      basisIdentifier:
          identifier.text.trim().isEmpty ? null : identifier.text.trim(),
      socialType: isSocial ? socialType : null,
      socialNumber: isSocial && text.isNotEmpty ? text : null,
      socialDate: isSocial ? signed : null,
      supplyNotPublic: isSupply ? supplyNotPublic : null,
      supplyNumber: isSupply && text.isNotEmpty ? text : null,
      supplyDate: isSupply ? signed : null,
      wasteNumber: isWaste && text.isNotEmpty ? text : null,
      wasteDate: isWaste ? signed : null,
      wasteEffectiveDate: isWaste ? effective : null,
    );
    try {
      final service = ref.read(gisDetailsServiceProvider);
      if (item?.id == null) {
        await service.createBasis(payload);
      } else {
        await service.updateBasis(item!.id!, payload);
      }
      await _load();
      _toast('Сохранено');
    } catch (e) {
      _toast(_message(e), error: true);
    }
  }

  Future<void> _deleteBasis(AccountBasis item) async {
    if (!await _confirm('Удалить основание?') || !mounted) return;
    try {
      await ref.read(gisDetailsServiceProvider).deleteBasis(item.id!);
      await _load();
      _toast('Основание удалено');
    } catch (e) {
      _toast(_message(e), error: true);
    }
  }

  Future<bool> _confirm(String title) {
    return showIosConfirmDialog(
      context,
      title: title,
      message: 'Запись будет удалена без возможности восстановления.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
  }
}
