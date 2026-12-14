import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/permission_key.dart';
import '../models/resident_dossier_models.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/resident_dossier_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/dossier_validators.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_conflict_guard.dart';
import '../widgets/private_document_viewer.dart';
import 'account_dossier_360_screen.dart';
import 'announcement_editor_screen.dart';

/// Полное досье жильца и управление приватными документами (для админа/УК).
class ResidentDossierScreen extends ConsumerStatefulWidget {
  final int accountId;
  final String? accountTitle;

  const ResidentDossierScreen({
    super.key,
    required this.accountId,
    this.accountTitle,
  });

  @override
  ConsumerState<ResidentDossierScreen> createState() =>
      _ResidentDossierScreenState();
}

class _ResidentDossierScreenState extends ConsumerState<ResidentDossierScreen>
    with RealtimeScreenMixin<ResidentDossierScreen> {
  final _formKey = GlobalKey<FormState>();
  late final LiveConflictController _conflictCtrl;
  Map<String, dynamic> _baselineValues = const {};

  ResidentDossierBundle? _bundle;
  bool _loading = true;
  bool _saving = false;
  bool _uploading = false;
  String? _error;

  final _lastName = TextEditingController();
  final _firstName = TextEditingController();
  final _middleName = TextEditingController();
  final _birthDate = TextEditingController();
  final _birthPlace = TextEditingController();
  final _regAddress = TextEditingController();
  final _actualAddress = TextEditingController();
  bool _actualSameAsReg = true;

  final _passportSeries = TextEditingController();
  final _passportNumber = TextEditingController();
  final _passportIssuedBy = TextEditingController();
  final _passportIssueDate = TextEditingController();
  final _passportDeptCode = TextEditingController();

  final _snils = TextEditingController();
  final _inn = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();

  String? _ownershipType;
  final _ownershipShare = TextEditingController();
  final _ownershipStartDate = TextEditingController();
  final _egrnNumber = TextEditingController();
  final _cadastralNumber = TextEditingController();
  final _registeredCount = TextEditingController();
  final _residingCount = TextEditingController();

  @override
  void initState() {
    super.initState();
    _conflictCtrl = LiveConflictController(
      entityType: 'resident_profile',
      entityId: widget.accountId,
      readCurrentValues: _readCurrentAndSyncDirty,
      onSilentPatchCleanField: _applySilentPatchField,
      onAcceptServerData: _applyFullServerData,
    )..attach(ref.read(realtimeEventBusProvider), ref: ref, initialValues: _baselineValues);
    _load();
    subscribeRealtime(
      {'resident_document', 'resident_profile'},
      readsFromServer: true,
      onEvents: (_) => _refreshRemoteBundle(),
      where: (e) =>
          e.action == RealtimeAction.reload ||
          e.affectsId(widget.accountId) ||
          e.parentId == widget.accountId ||
          e.entityData?['account_id'] == widget.accountId,
    );
  }

  Map<String, dynamic> _readCurrentValuesRaw() {
    String? opt(TextEditingController c) {
      final s = c.text.trim();
      return s.isEmpty ? null : s;
    }

    return {
      'last_name': opt(_lastName),
      'first_name': opt(_firstName),
      'middle_name': opt(_middleName),
      'birth_date': opt(_birthDate),
      'birth_place': opt(_birthPlace),
      'registration_address': opt(_regAddress),
      'actual_address': opt(_actualAddress),
      'actual_same_as_registration': _actualSameAsReg,
      'passport_series': opt(_passportSeries),
      'passport_number': opt(_passportNumber),
      'passport_issued_by': opt(_passportIssuedBy),
      'passport_issue_date': opt(_passportIssueDate),
      'passport_department_code': opt(_passportDeptCode),
      'snils': opt(_snils),
      'inn': opt(_inn),
      'phone': opt(_phone),
      'email': opt(_email),
      'ownership_type': _ownershipType,
      'ownership_share_text': opt(_ownershipShare),
      'ownership_start_date': opt(_ownershipStartDate),
      'egrn_number': opt(_egrnNumber),
      'cadastral_number': opt(_cadastralNumber),
      'registered_count': int.tryParse(_registeredCount.text.trim()),
      'residing_count': int.tryParse(_residingCount.text.trim()),
    };
  }

  static bool _valsEq(dynamic a, dynamic b) {
    if (a == b) return true;
    if (a == null || b == null) return false;
    return a.toString().trim() == b.toString().trim();
  }

  bool get _hasLocalProfileEdits {
    if (_baselineValues.isEmpty) return false;
    final current = _readCurrentValuesRaw();
    for (final entry in current.entries) {
      if (!_valsEq(entry.value, _baselineValues[entry.key])) return true;
    }
    return false;
  }

  Map<String, dynamic> _readCurrentAndSyncDirty() {
    final current = _readCurrentValuesRaw();
    for (final entry in current.entries) {
      if (!_valsEq(entry.value, _baselineValues[entry.key])) {
        _conflictCtrl.markDirty(entry.key);
      }
    }
    return current;
  }

  void _applySilentPatchField(String key, dynamic val) {
    if (!mounted) return;
    void setText(TextEditingController c, dynamic v) {
      c.text = v == null ? '' : v.toString();
    }

    setState(() {
      switch (key) {
        case 'last_name':
          setText(_lastName, val);
          break;
        case 'first_name':
          setText(_firstName, val);
          break;
        case 'middle_name':
          setText(_middleName, val);
          break;
        case 'birth_date':
          setText(_birthDate, val);
          break;
        case 'birth_place':
          setText(_birthPlace, val);
          break;
        case 'registration_address':
          setText(_regAddress, val);
          break;
        case 'actual_address':
          setText(_actualAddress, val);
          break;
        case 'actual_same_as_registration':
          if (val is bool) _actualSameAsReg = val;
          break;
        case 'passport_series':
          setText(_passportSeries, val);
          break;
        case 'passport_number':
          setText(_passportNumber, val);
          break;
        case 'passport_issued_by':
          setText(_passportIssuedBy, val);
          break;
        case 'passport_issue_date':
          setText(_passportIssueDate, val);
          break;
        case 'passport_department_code':
          setText(_passportDeptCode, val);
          break;
        case 'snils':
          setText(_snils, val);
          break;
        case 'inn':
          setText(_inn, val);
          break;
        case 'phone':
          setText(_phone, val);
          break;
        case 'email':
          setText(_email, val);
          break;
        case 'ownership_type':
          _ownershipType = val?.toString();
          break;
        case 'ownership_share_text':
          setText(_ownershipShare, val);
          break;
        case 'ownership_start_date':
          setText(_ownershipStartDate, val);
          break;
        case 'egrn_number':
          setText(_egrnNumber, val);
          break;
        case 'cadastral_number':
          setText(_cadastralNumber, val);
          break;
        case 'registered_count':
          setText(_registeredCount, val);
          break;
        case 'residing_count':
          setText(_residingCount, val);
          break;
      }
      _baselineValues[key] = _readCurrentValuesRaw()[key];
    });
  }

  void _applyFullServerData(Map<String, dynamic> data) {
    for (final entry in data.entries) {
      _applySilentPatchField(entry.key, entry.value);
    }
    _baselineValues = _readCurrentValuesRaw();
  }

  /// Тихо обновляет документы, статус и неизменённые поля досье без сброса ввода.
  Future<void> _refreshRemoteBundle() async {
    try {
      final b = await ref
          .read(residentDossierServiceProvider)
          .getDossier(widget.accountId);
      if (!mounted) return;
      final isClean = !_hasLocalProfileEdits;
      if (isClean) {
        _applyProfileToControllers(b.profile);
        _baselineValues = _readCurrentValuesRaw();
        _conflictCtrl.resetDirty(newBaseVersion: b.profile.updatedAt);
      }
      setState(() {
        _bundle = b;
        _error = null;
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _conflictCtrl.dispose();
    for (final c in [
      _lastName,
      _firstName,
      _middleName,
      _birthDate,
      _birthPlace,
      _regAddress,
      _actualAddress,
      _passportSeries,
      _passportNumber,
      _passportIssuedBy,
      _passportIssueDate,
      _passportDeptCode,
      _snils,
      _inn,
      _phone,
      _email,
      _ownershipShare,
      _ownershipStartDate,
      _egrnNumber,
      _cadastralNumber,
      _registeredCount,
      _residingCount,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? AppTheme.red(context) : AppTheme.green(context),
    ));
  }

  void _applyProfileToControllers(ResidentDossierProfile p) {
    _lastName.text = p.lastName ?? '';
    _firstName.text = p.firstName ?? '';
    _middleName.text = p.middleName ?? '';
    _birthDate.text = p.birthDate ?? '';
    _birthPlace.text = p.birthPlace ?? '';
    _regAddress.text = p.registrationAddress ?? '';
    _actualAddress.text = p.actualAddress ?? '';
    _actualSameAsReg = p.actualSameAsRegistration;
    _passportSeries.text = p.passportSeries ?? '';
    _passportNumber.text = p.passportNumber ?? '';
    _passportIssuedBy.text = p.passportIssuedBy ?? '';
    _passportIssueDate.text = p.passportIssueDate ?? '';
    _passportDeptCode.text = p.passportDepartmentCode ?? '';
    _snils.text = p.snils ?? '';
    _inn.text = p.inn ?? '';
    _phone.text = p.phone ?? '';
    _email.text = p.email ?? '';
    _ownershipType = p.ownershipType;
    _ownershipShare.text = p.ownershipShareText ?? '';
    _ownershipStartDate.text = p.ownershipStartDate ?? '';
    _egrnNumber.text = p.egrnNumber ?? '';
    _cadastralNumber.text = p.cadastralNumber ?? '';
    _registeredCount.text = p.registeredCount?.toString() ?? '';
    _residingCount.text = p.residingCount?.toString() ?? '';
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final b = await ref
          .read(residentDossierServiceProvider)
          .getDossier(widget.accountId);
      if (!mounted) return;
      _applyProfileToControllers(b.profile);
      _baselineValues = _readCurrentValuesRaw();
      _conflictCtrl.resetDirty(newBaseVersion: b.profile.updatedAt);
      setState(() {
        _bundle = b;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorMessageMapper.map(e);
        _loading = false;
      });
    }
  }

  Future<void> _pickDate(TextEditingController ctrl) async {
    final initial = DateTime.tryParse(ctrl.text.trim()) ?? DateTime(1985, 1, 1);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(DateTime.now()) ? DateTime.now() : initial,
      firstDate: DateTime(1910),
      lastDate: DateTime.now(),
    );
    if (picked != null && mounted) {
      final m = picked.month.toString().padLeft(2, '0');
      final d = picked.day.toString().padLeft(2, '0');
      setState(() => ctrl.text = '${picked.year}-$m-$d');
    }
  }

  Future<void> _save({bool markVerified = false}) async {
    if (!(_formKey.currentState?.validate() ?? true)) return;
    setState(() => _saving = true);
    try {
      String? opt(TextEditingController c) {
        final s = c.text.trim();
        return s.isEmpty ? null : s;
      }

      final payload = <String, dynamic>{
        'last_name': opt(_lastName),
        'first_name': opt(_firstName),
        'middle_name': opt(_middleName),
        'birth_date': opt(_birthDate),
        'birth_place': opt(_birthPlace),
        'registration_address': opt(_regAddress),
        'actual_address': _actualSameAsReg ? opt(_regAddress) : opt(_actualAddress),
        'actual_same_as_registration': _actualSameAsReg,
        'passport_series': opt(_passportSeries),
        'passport_number': opt(_passportNumber),
        'passport_issued_by': opt(_passportIssuedBy),
        'passport_issue_date': opt(_passportIssueDate),
        'passport_department_code': opt(_passportDeptCode),
        'snils': opt(_snils),
        'inn': opt(_inn),
        'phone': opt(_phone),
        'email': opt(_email),
        'ownership_type': _ownershipType,
        'ownership_share_text': opt(_ownershipShare),
        'ownership_start_date': opt(_ownershipStartDate),
        'egrn_number': opt(_egrnNumber),
        'cadastral_number': opt(_cadastralNumber),
        'registered_count': int.tryParse(_registeredCount.text.trim()),
        'residing_count': int.tryParse(_residingCount.text.trim()),
        if (markVerified) 'mark_verified': true,
      };
      await ref.read(residentDossierServiceProvider).saveDossier(
            widget.accountId,
            payload,
            ifUnmodifiedSince: _conflictCtrl.baseVersion,
          );
      _toast(markVerified
          ? 'Досье сохранено, подтверждено и синхронизировано с ЛС'
          : 'Досье сохранено и синхронизировано с ЛС');
      await _load();
    } catch (e) {
      if (!mounted) return;
      if (_conflictCtrl.handleHttpConflict(e)) {
        return;
      }
      _toast(ErrorMessageMapper.map(e), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _reviewProfile(String status) async {
    String? comment;
    if (status == 'needs_correction') {
      comment = await _askCommentDialog(
        title: 'Вернуть анкету на доработку',
        hint: 'Укажите, что именно нужно уточнить (текст увидит жилец)',
        required: true,
      );
      if (comment == null) return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(residentDossierServiceProvider).reviewDossier(
            widget.accountId,
            status: status,
            adminComment: comment,
          );
      _toast(status == 'verified'
          ? 'Анкета подтверждена и синхронизирована с ЛС'
          : 'Анкета отправлена жильцу на доработку');
      await _load();
    } catch (e) {
      _toast(ErrorMessageMapper.map(e), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _clearDossier() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Очистить данные досье?'),
        content: const Text(
          'Все персональные данные анкеты этого ЛС будут удалены '
          '(сам лицевой счёт и начисления сохранятся). Действие записывается в журнал аудита.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Очистить'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _saving = true);
    try {
      await ref.read(residentDossierServiceProvider).clearDossier(widget.accountId);
      _toast('Персональные данные досье очищены');
      await _load();
    } catch (e) {
      _toast(ErrorMessageMapper.map(e), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _uploadDocument() async {
    final docTypes = _bundle?.docTypes ?? kDefaultDocTypes;
    var selectedType = docTypes.first.code;

    final confirmedType = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) => AlertDialog(
          title: const Text('Загрузить документ жильца'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Разрешены файлы PDF, PNG, JPEG до 15 МБ.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: selectedType,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Категория документа',
                  border: OutlineInputBorder(),
                ),
                items: docTypes
                    .map((t) => DropdownMenuItem(value: t.code, child: Text(t.label)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setSt(() => selectedType = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, selectedType),
              icon: const Icon(Icons.upload_file_rounded, size: 18),
              label: const Text('Выбрать файл'),
            ),
          ],
        ),
      ),
    );
    if (confirmedType == null) return;

    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'png', 'jpg', 'jpeg'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    final pf = picked.files.first;
    final Uint8List? bytes = pf.bytes;
    if (bytes == null || bytes.isEmpty) {
      _toast('Не удалось прочитать выбранный файл', error: true);
      return;
    }
    final maxBytes = _bundle?.maxFileSizeBytes ?? 15 * 1024 * 1024;
    if (bytes.length > maxBytes) {
      _toast('Файл превышает 15 МБ', error: true);
      return;
    }

    setState(() => _uploading = true);
    try {
      await ref.read(residentDossierServiceProvider).uploadDocument(
            widget.accountId,
            docType: confirmedType,
            bytes: bytes,
            filename: pf.name,
          );
      _toast('Документ загружен в приватное хранилище');
      await _load();
    } catch (e) {
      _toast(ErrorMessageMapper.map(e), error: true);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _reviewDoc(ResidentDocumentItem doc, String status) async {
    String? comment;
    if (status == 'rejected') {
      comment = await _askCommentDialog(
        title: 'Отклонить документ',
        hint: 'Например: размытое фото, переснимите разворот паспорта',
        required: true,
      );
      if (comment == null) return;
    }
    try {
      await ref.read(residentDossierServiceProvider).reviewDocument(
            widget.accountId,
            doc.id,
            status: status,
            adminComment: comment,
          );
      _toast(status == 'verified' ? 'Документ принят' : 'Документ отклонён');
      await _load();
    } catch (e) {
      _toast(ErrorMessageMapper.map(e), error: true);
    }
  }

  Future<void> _deleteDoc(ResidentDocumentItem doc) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить документ?'),
        content: Text(
          'Файл «${doc.originalFilename}» (${doc.docTypeLabel}) будет безвозвратно удалён с сервера.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref
          .read(residentDossierServiceProvider)
          .deleteDocument(widget.accountId, doc.id);
      _toast('Документ удалён');
      await _load();
    } catch (e) {
      _toast(ErrorMessageMapper.map(e), error: true);
    }
  }

  Future<String?> _askCommentDialog({
    required String title,
    required String hint,
    bool required = false,
  }) async {
    final ctrl = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          autofocus: true,
          decoration: InputDecoration(
            hintText: hint,
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () {
              final v = ctrl.text.trim();
              if (required && v.isEmpty) return;
              Navigator.pop(ctx, v);
            },
            child: const Text('Отправить'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return res;
  }

  void _openDocViewer(ResidentDocumentItem doc) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PrivateDocumentViewerScreen(
          title: doc.docTypeLabel,
          filename: doc.originalFilename,
          mimeType: doc.mimeType,
          loadBytes: () => ref
              .read(residentDossierServiceProvider)
              .downloadDocumentBytes(widget.accountId, doc.id),
        ),
      ),
    );
  }

  void _sendPersonalAnnouncement() {
    final acc = _bundle?.account;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AnnouncementEditorScreen(
          initialTargetType: 'account',
          initialAccountId: widget.accountId,
          initialAccountLabel: acc != null
              ? 'ЛС ${acc.accountNumber}${acc.fio != null ? ' · ${acc.fio}' : ''}'
              : widget.accountTitle,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canUpdate = perms.hasPermission(PermissionKey.residentDossierUpdate);
    final canVerify = perms.hasPermission(PermissionKey.residentDossierVerify);
    final canDelete = perms.hasPermission(PermissionKey.residentDossierDelete);
    final canAnnounce = perms.hasPermission(PermissionKey.announcementCreate);
    final cs = Theme.of(context).colorScheme;
    final b = _bundle;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Досье жильца и документы'),
            Text(
              b != null
                  ? 'ЛС ${b.account.accountNumber}${b.account.fio != null ? ' · ${b.account.fio}' : ''}'
                  : (widget.accountTitle ?? 'ЛС #${widget.accountId}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w400,
                color: cs.onSurface.withAlpha(150),
              ),
            ),
          ],
        ),
        actions: [
          IosCircleIconButton(
            icon: Icons.person_search_rounded,
            iconColor: AppTheme.systemPurple,
            tooltip: 'Полное досье 360° (жалобы ГИС и оплаты)',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => AccountDossier360Screen(
                  accountId: widget.accountId,
                  accountTitle: widget.accountTitle,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          if (canAnnounce && b != null) ...[
            IosCircleIconButton(
              icon: Icons.campaign_rounded,
              iconColor: AppTheme.orange(context),
              tooltip: 'Отправить объявление жильцу',
              onPressed: _sendPersonalAnnouncement,
            ),
            const SizedBox(width: 6),
          ],
          if (canUpdate && b != null)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: _saving ? null : () => _save(),
                child: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Сохранить'),
              ),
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
              : RefreshIndicator(
                  onRefresh: _load,
                  child: Center(
                    child: IosAdaptiveBody(
                      maxWidth: 860,
                      child: Form(
                        key: _formKey,
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 48),
                          children: [
                            LiveConflictBanner(
                              controller: _conflictCtrl,
                              entityLabel: 'Досье жильца',
                              onCloseDeleted: () => Navigator.of(context).pop(),
                            ),
                            _buildStatusAndCompletenessCard(
                              b!,
                              canUpdate: canUpdate,
                              canVerify: canVerify,
                              canDelete: canDelete,
                            ),
                            const SizedBox(height: 16),
                            _buildDocumentsSection(
                              b,
                              canUpdate: canUpdate,
                              canVerify: canVerify,
                              canDelete: canDelete,
                            ),
                            const SizedBox(height: 16),
                            _buildFormSections(b, enabled: canUpdate),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
    );
  }

  Widget _buildStatusAndCompletenessCard(
    ResidentDossierBundle b, {
    required bool canUpdate,
    required bool canVerify,
    required bool canDelete,
  }) {
    final prof = b.profile;
    final comp = b.completeness;
    final stColor = dossierReviewStatusColor(prof.reviewStatus);
    final cs = Theme.of(context).colorScheme;

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosStatusPill(
                label: dossierReviewStatusLabel(prof.reviewStatus),
                color: stColor,
                showDot: true,
              ),
              const SizedBox(width: 8),
              IosStatusPill(
                label: prof.pdConsentAccepted
                    ? 'Согласие 152-ФЗ: да'
                    : 'Согласие 152-ФЗ: нет',
                color: prof.pdConsentAccepted
                    ? AppTheme.green(context)
                    : AppTheme.red(context),
              ),
              const Spacer(),
              Text(
                'Полнота: ${comp.percent}%',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: comp.percent >= 80
                      ? AppTheme.green(context)
                      : AppTheme.orange(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: comp.percent / 100.0,
              minHeight: 7,
              backgroundColor: cs.onSurface.withAlpha(20),
              color: comp.percent >= 80
                  ? AppTheme.green(context)
                  : AppTheme.orange(context),
            ),
          ),
          if (b.unverifiedWarning) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.orange(context).withAlpha(28),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.orange(context).withAlpha(110)),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline_rounded, color: AppTheme.orange(context)),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Анкета заполнена жильцом и ещё не проверена сотрудником. '
                      'В судебные приказы данные подставляются автоматически с этой пометкой; '
                      'в карточку ЛС попадут после нажатия «Подтвердить».',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (prof.pdConsentAccepted && prof.pdConsentAt != null) ...[
            const SizedBox(height: 8),
            Text(
              'Согласие ПДн (${prof.pdConsentVersion ?? '1.0'}): ${_fmtDt(prof.pdConsentAt)}',
              style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(150)),
            ),
          ],
          if (prof.adminComment != null && prof.adminComment!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Комментарий УК: ${prof.adminComment}',
              style: TextStyle(
                fontSize: 13,
                color: AppTheme.orange(context),
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          if (comp.missingFields.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Не хватает для полноты досье:',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: cs.onSurface.withAlpha(160),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final m in comp.missingFields)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppTheme.orange(context).withAlpha(24),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      m,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.orange(context),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (canVerify || canDelete) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (canVerify && prof.exists)
                  FilledButton.icon(
                    onPressed: _saving ? null : () => _reviewProfile('verified'),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.green(context),
                    ),
                    icon: const Icon(Icons.verified_rounded, size: 18),
                    label: const Text('Подтвердить анкету'),
                  ),
                if (canVerify && prof.exists)
                  OutlinedButton.icon(
                    onPressed:
                        _saving ? null : () => _reviewProfile('needs_correction'),
                    icon: const Icon(Icons.edit_note_rounded, size: 18),
                    label: const Text('На доработку'),
                  ),
                if (canDelete && prof.exists)
                  OutlinedButton.icon(
                    onPressed: _saving ? null : _clearDossier,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.red(context),
                    ),
                    icon: const Icon(Icons.delete_sweep_rounded, size: 18),
                    label: const Text('Очистить данные'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDocumentsSection(
    ResidentDossierBundle b, {
    required bool canUpdate,
    required bool canVerify,
    required bool canDelete,
  }) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.folder_shared_rounded,
                color: AppTheme.accent(context),
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Документы жильца (${b.documents.length}/${b.maxDocsPerAccount})',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                    Text(
                      'Приватное хранилище 152-ФЗ (PDF, PNG, JPEG до 15 МБ)',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurface.withAlpha(140),
                      ),
                    ),
                  ],
                ),
              ),
              if (canUpdate)
                FilledButton.tonalIcon(
                  onPressed: _uploading ? null : _uploadDocument,
                  icon: _uploading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.upload_file_rounded, size: 18),
                  label: const Text('Загрузить'),
                ),
            ],
          ),
          if (b.completeness.missingDocs.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Нет сканов: ${b.completeness.missingDocs.join(', ')}',
              style: TextStyle(fontSize: 12, color: AppTheme.orange(context)),
            ),
          ],
          const SizedBox(height: 12),
          if (b.documents.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'Документы пока не загружены.',
                style: TextStyle(color: cs.onSurface.withAlpha(140)),
              ),
            )
          else
            for (var i = 0; i < b.documents.length; i++) ...[
              if (i > 0) const Divider(height: 16),
              _buildDocumentRow(
                b.documents[i],
                canVerify: canVerify,
                canDelete: canDelete,
              ),
            ],
        ],
      ),
    );
  }

  Widget _buildDocumentRow(
    ResidentDocumentItem doc, {
    required bool canVerify,
    required bool canDelete,
  }) {
    final cs = Theme.of(context).colorScheme;
    final statusColor = docStatusColor(doc.status);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IosSquircleIcon(
              icon: doc.isPdf
                  ? Icons.picture_as_pdf_rounded
                  : Icons.image_rounded,
              color: doc.isPdf ? AppTheme.red(context) : AppTheme.accent(context),
              size: 36,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    doc.docTypeLabel,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${doc.originalFilename} · ${doc.humanSize} · ${doc.uploadedByRole == 'staff' ? 'УК' : 'Жилец'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurface.withAlpha(145),
                    ),
                  ),
                ],
              ),
            ),
            IosStatusPill(
              label: docStatusLabel(doc.status),
              color: statusColor,
            ),
          ],
        ),
        if (doc.adminComment != null && doc.adminComment!.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            'Комментарий: ${doc.adminComment}',
            style: TextStyle(fontSize: 12, color: AppTheme.red(context)),
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            OutlinedButton.icon(
              onPressed: () => _openDocViewer(doc),
              icon: const Icon(Icons.visibility_rounded, size: 16),
              label: const Text('Просмотр / Печать'),
            ),
            if (canVerify && doc.status != 'verified')
              FilledButton.tonalIcon(
                onPressed: () => _reviewDoc(doc, 'verified'),
                icon: Icon(Icons.check_rounded,
                    size: 16, color: AppTheme.green(context)),
                label: const Text('Принять'),
              ),
            if (canVerify && doc.status != 'rejected')
              OutlinedButton.icon(
                onPressed: () => _reviewDoc(doc, 'rejected'),
                icon: Icon(Icons.close_rounded,
                    size: 16, color: AppTheme.orange(context)),
                label: const Text('Отклонить'),
              ),
            if (canDelete)
              IconButton(
                tooltip: 'Удалить документ',
                icon: Icon(Icons.delete_outline_rounded,
                    color: AppTheme.red(context)),
                onPressed: () => _deleteDoc(doc),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildFormSections(ResidentDossierBundle b, {required bool enabled}) {
    final ownershipOptions = b.ownershipTypes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const IosSectionHeader('Личные данные и адреса'),
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            children: [
              _tf(_lastName, 'Фамилия', enabled: enabled),
              _tf(_firstName, 'Имя', enabled: enabled),
              _tf(_middleName, 'Отчество', enabled: enabled),
              _dateTf(_birthDate, 'Дата рождения (ГГГГ-ММ-ДД)', enabled: enabled),
              _tf(_birthPlace, 'Место рождения', enabled: enabled),
              _tf(_regAddress, 'Адрес регистрации (прописки)',
                  enabled: enabled, maxLines: 2),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Фактический адрес совпадает с регистрацией'),
                value: _actualSameAsReg,
                onChanged: enabled
                    ? (v) => setState(() => _actualSameAsReg = v)
                    : null,
              ),
              if (!_actualSameAsReg)
                _tf(_actualAddress, 'Адрес фактического проживания',
                    enabled: enabled, maxLines: 2),
            ],
          ),
        ),
        const SizedBox(height: 14),
        const IosSectionHeader('Паспорт и идентификаторы'),
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _tf(
                      _passportSeries,
                      'Серия (4 цифры)',
                      enabled: enabled,
                      keyboardType: TextInputType.number,
                      validator: DossierValidators.validatePassportSeries,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: _tf(
                      _passportNumber,
                      'Номер (6 цифр)',
                      enabled: enabled,
                      keyboardType: TextInputType.number,
                      validator: DossierValidators.validatePassportNumber,
                    ),
                  ),
                ],
              ),
              _tf(_passportIssuedBy, 'Кем выдан паспорт',
                  enabled: enabled, maxLines: 2),
              Row(
                children: [
                  Expanded(
                    child: _dateTf(_passportIssueDate, 'Дата выдачи',
                        enabled: enabled),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _tf(
                      _passportDeptCode,
                      'Код подразделения',
                      hint: '052-001',
                      enabled: enabled,
                      validator: DossierValidators.validateDeptCode,
                    ),
                  ),
                ],
              ),
              _tf(
                _snils,
                'СНИЛС',
                hint: 'XXX-XXX-XXX XX',
                enabled: enabled,
                validator: DossierValidators.validateSnils,
              ),
              _tf(
                _inn,
                'ИНН (12 цифр)',
                enabled: enabled,
                keyboardType: TextInputType.number,
                validator: DossierValidators.validateInn,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        const IosSectionHeader('Сведения о собственности и контакты'),
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            children: [
              DropdownButtonFormField<String?>(
                initialValue: ownershipOptions.any((o) => o.code == _ownershipType)
                    ? _ownershipType
                    : null,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Вид права',
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('— Не указано —'),
                  ),
                  for (final o in ownershipOptions)
                    DropdownMenuItem<String?>(
                      value: o.code,
                      child: Text(o.label),
                    ),
                ],
                onChanged: enabled
                    ? (v) => setState(() => _ownershipType = v)
                    : null,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _tf(
                      _ownershipShare,
                      'Размер доли',
                      hint: '1/1 или 1/2',
                      enabled: enabled,
                      validator: DossierValidators.validateShare,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _dateTf(_ownershipStartDate, 'Дата возникновения права',
                        enabled: enabled),
                  ),
                ],
              ),
              _tf(_egrnNumber, 'Номер записи ЕГРН', enabled: enabled),
              _tf(_cadastralNumber, 'Кадастровый номер', enabled: enabled),
              Row(
                children: [
                  Expanded(
                    child: _tf(
                      _registeredCount,
                      'Зарегистрировано',
                      enabled: enabled,
                      keyboardType: TextInputType.number,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _tf(
                      _residingCount,
                      'Проживает',
                      enabled: enabled,
                      keyboardType: TextInputType.number,
                    ),
                  ),
                ],
              ),
              _tf(_phone, 'Телефон',
                  enabled: enabled, keyboardType: TextInputType.phone),
              _tf(
                _email,
                'Email',
                enabled: enabled,
                keyboardType: TextInputType.emailAddress,
                validator: DossierValidators.validateEmail,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _tf(
    TextEditingController ctrl,
    String label, {
    String? hint,
    bool enabled = true,
    int maxLines = 1,
    TextInputType? keyboardType,
    String? Function(String?)? validator,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        controller: ctrl,
        enabled: enabled,
        maxLines: maxLines,
        keyboardType: keyboardType,
        validator: validator,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Widget _dateTf(
    TextEditingController ctrl,
    String label, {
    bool enabled = true,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        controller: ctrl,
        enabled: enabled,
        readOnly: true,
        onTap: enabled ? () => _pickDate(ctrl) : null,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
          suffixIcon: enabled
              ? IconButton(
                  icon: const Icon(Icons.calendar_today_rounded, size: 18),
                  onPressed: () => _pickDate(ctrl),
                )
              : null,
        ),
      ),
    );
  }

  String _fmtDt(String? iso) {
    if (iso == null) return '—';
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mi = dt.minute.toString().padLeft(2, '0');
    return '$dd.$mm.${dt.year} $hh:$mi';
  }
}
