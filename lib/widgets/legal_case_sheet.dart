import 'dart:async';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/legal_case_models.dart';
import '../models/permission_key.dart';
import '../services/file_export_helper.dart';
import '../services/legal_case_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'legal_case_badge.dart';
import 'live_conflict_guard.dart';
import 'private_document_viewer.dart';

/// Выбранный файл в памяти (строго `Uint8List`, 100% Web-safe).
class PickedLegalFile {
  final Uint8List bytes;
  final String filename;

  const PickedLegalFile({required this.bytes, required this.filename});
}

/// Открывает интерактивный лист судебно-претензионной работы по лицевому счёту.
/// Возвращает актуальный [LegalCaseDetail], если карточка была загружена/изменена.
Future<LegalCaseDetail?> showLegalCaseSheet(
  BuildContext context, {
  required int accountId,
  String? accountNumber,
  String? fio,
  String? address,
  LegalCaseSummary? initialSummary,
}) {
  return showModalBottomSheet<LegalCaseDetail?>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740),
        child: DraggableScrollableSheet(
          initialChildSize: 0.86,
          minChildSize: 0.45,
          maxChildSize: 0.96,
          expand: false,
          builder: (_, scrollController) => LegalCaseSheet(
            accountId: accountId,
            accountNumber: accountNumber,
            fio: fio,
            address: address,
            initialSummary: initialSummary,
            scrollController: scrollController,
          ),
        ),
      ),
    ),
  );
}

/// Карточка судебно-претензионной воронки (Этапы 1 → 5 + файл решения суда + история + WS).
class LegalCaseSheet extends ConsumerStatefulWidget {
  final int accountId;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final LegalCaseSummary? initialSummary;
  final LegalCaseDetail? initialDetail;
  final ScrollController? scrollController;

  /// Опциональный override пикера файлов для автотестов без нативного плагина.
  final Future<PickedLegalFile?> Function()? filePickerOverride;

  const LegalCaseSheet({
    super.key,
    required this.accountId,
    this.accountNumber,
    this.fio,
    this.address,
    this.initialSummary,
    this.initialDetail,
    this.scrollController,
    this.filePickerOverride,
  });

  @override
  ConsumerState<LegalCaseSheet> createState() => _LegalCaseSheetState();
}

class _LegalCaseSheetState extends ConsumerState<LegalCaseSheet> {
  LegalCaseDetail? _detail;
  bool _loading = true;
  bool _saving = false;
  bool _uploading = false;
  double? _uploadProgress;
  String? _error;

  /// Разрешить ретроспективный ввод (переход через этапы при вводе архивных дел).
  bool _allowRetroactive = false;

  // Контроллеры полей Этапа 1
  String? _pretrialSentDate;
  final _pretrialSentNoteCtrl = TextEditingController();

  // Контроллеры полей Этапа 2
  String? _pretrialDeliveredDate;
  LegalDeliveryMethod? _deliveryMethod;
  final _pretrialDeliveredNoteCtrl = TextEditingController();

  // Контроллеры полей Этапа 3
  String? _courtFiledDate;
  final _courtNameCtrl = TextEditingController();
  final _caseNumberCtrl = TextEditingController();
  final _claimedPrincipalCtrl = TextEditingController();
  final _claimedPenaltyCtrl = TextEditingController();
  final _claimedStateDutyCtrl = TextEditingController();
  final _courtFiledNoteCtrl = TextEditingController();

  // Контроллеры полей Этапа 4
  bool _hasCourtDecision = false;
  String? _courtDecisionDate;
  final _courtDecisionNumberCtrl = TextEditingController();
  final _courtDecisionNoteCtrl = TextEditingController();

  // Контроллеры полей Этапа 5
  LegalRecoveryStatus _recoveryStatus = LegalRecoveryStatus.unrecovered;
  LegalRecoveryMethod? _recoveryMethod;
  final _recoveryNoteCtrl = TextEditingController();

  late final LiveConflictController _conflictController;
  StreamSubscription<RealtimeDomainEvent>? _wsSub;
  bool _isHydrating = false;
  int _detailRequest = 0;

  LegalCaseSummary get _summary =>
      _detail?.summary ??
      widget.initialSummary ??
      LegalCaseSummary(accountId: widget.accountId);

  @override
  void initState() {
    super.initState();
    _conflictController = LiveConflictController(
      entityType: 'legal_case',
      entityId: widget.accountId,
      initialVersion: widget.initialDetail?.updatedAt ?? widget.initialSummary?.updatedAt,
      onSilentPatchCleanField: _onSilentPatchField,
      onAcceptServerData: _onAcceptServerData,
      readCurrentValues: _readCurrentFormValues,
    );

    if (widget.initialDetail != null) {
      _detail = widget.initialDetail;
      _loading = false;
      _hydrateFormFromSummary(widget.initialDetail!.summary);
    } else if (widget.initialSummary != null) {
      _hydrateFormFromSummary(widget.initialSummary!);
    }

    _conflictController.resetDirty();
    _attachRealtime();
    if (widget.initialDetail == null) {
      _loadDetail();
    }
  }

  @override
  void dispose() {
    _wsSub?.cancel();
    _conflictController.dispose();
    _pretrialSentNoteCtrl.dispose();
    _pretrialDeliveredNoteCtrl.dispose();
    _courtNameCtrl.dispose();
    _caseNumberCtrl.dispose();
    _claimedPrincipalCtrl.dispose();
    _claimedPenaltyCtrl.dispose();
    _claimedStateDutyCtrl.dispose();
    _courtFiledNoteCtrl.dispose();
    _courtDecisionNumberCtrl.dispose();
    _courtDecisionNoteCtrl.dispose();
    _recoveryNoteCtrl.dispose();
    super.dispose();
  }

  void _attachRealtime() {
    final bus = ref.read(realtimeEventBusProvider);
    _wsSub = bus.onEntity('legal_case').listen((event) {
      if (!mounted) return;
      final evAccId = _extractEventAccountId(event);
      final matchesThis = event.isBulkReload ||
          evAccId == widget.accountId ||
          (evAccId == null && (event.entityIdInt == widget.accountId ||
              (_detail?.id != null && event.entityIdInt == _detail!.id)));
      if (!matchesThis) return;

      if (event.isBulkReload || event.entityData == null) {
        _loadDetail(silent: true);
        return;
      }

      // Нормализуем entityId к accountId, чтобы LiveConflictController корректно
      // сопоставил событие и с бэкенда (entity_id=legal_case_id, parent_id=account_id),
      // и из тестов (entity_id=account_id).
      final normalized = RealtimeDomainEvent(
        entityType: 'legal_case',
        action: event.action,
        rawAction: event.rawAction,
        entityId: widget.accountId.toString(),
        entityIdInt: widget.accountId,
        entityData: event.entityData,
        changes: event.changes,
        parentType: 'account',
        parentId: widget.accountId,
        locationId: event.locationId,
        affectedIds: event.affectedIds,
        affectedScopes: event.affectedScopes,
        organizationId: event.organizationId,
        userId: event.userId,
        actorName: event.actorName,
        updatedAt: event.updatedAt,
        deviceId: event.deviceId,
        actionLogId: event.actionLogId,
        receivedAt: event.receivedAt,
      );

      _conflictController.handleRemoteEvent(normalized);

      final incomingSummary = LegalCaseSummary.fromJson({
        ..._summary.toJson(),
        ...event.entityData!,
      });
      if (!_conflictController.hasConflict) {
        setState(() {
          if (_detail != null) {
            _detail = _detail!.copyWith(summary: incomingSummary);
          } else {
            _detail = LegalCaseDetail(
              summary: incomingSummary,
              accountNumber: widget.accountNumber,
              fio: widget.fio,
              address: widget.address,
            );
          }
        });
      }
      // История и долг меняются независимо от введённых сведений дела.
      _loadDetail(silent: true);
    });
  }

  static int? _extractEventAccountId(RealtimeDomainEvent event) {
    if (event.parentId != null) return event.parentId;
    final raw = event.entityData?['account_id'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw != null) return int.tryParse(raw.toString());
    return null;
  }

  Map<String, dynamic> _readCurrentFormValues() => {
        'pretrial_sent_date': _pretrialSentDate,
        'pretrial_sent_note': _pretrialSentNoteCtrl.text.trim(),
        'pretrial_delivered_date': _pretrialDeliveredDate,
        'pretrial_delivery_method': _deliveryMethod?.apiValue,
        'pretrial_delivered_note': _pretrialDeliveredNoteCtrl.text.trim(),
        'court_filed_date': _courtFiledDate,
        'court_name': _courtNameCtrl.text.trim(),
        'case_number': _caseNumberCtrl.text.trim(),
        'claimed_principal': _claimedPrincipalCtrl.text.trim(),
        'claimed_penalty': _claimedPenaltyCtrl.text.trim(),
        'claimed_state_duty': _claimedStateDutyCtrl.text.trim(),
        'court_filed_note': _courtFiledNoteCtrl.text.trim(),
        'has_court_decision': _hasCourtDecision,
        'court_decision_date': _courtDecisionDate,
        'court_decision_number': _courtDecisionNumberCtrl.text.trim(),
        'court_decision_note': _courtDecisionNoteCtrl.text.trim(),
        'recovery_status': _recoveryStatus.apiValue,
        'recovery_method': _recoveryMethod?.apiValue,
        'recovery_note': _recoveryNoteCtrl.text.trim(),
      };

  void _onSilentPatchField(String field, dynamic value) {
    if (!mounted) return;
    _isHydrating = true;
    try {
      setState(() {
        switch (field) {
          case 'pretrial_sent_date':
            _pretrialSentDate = value?.toString();
            break;
          case 'pretrial_sent_note':
            _pretrialSentNoteCtrl.text = value?.toString() ?? '';
            break;
          case 'pretrial_delivered_date':
            _pretrialDeliveredDate = value?.toString();
            break;
          case 'pretrial_delivery_method':
            _deliveryMethod = LegalDeliveryMethod.fromApi(value?.toString());
            break;
          case 'pretrial_delivered_note':
            _pretrialDeliveredNoteCtrl.text = value?.toString() ?? '';
            break;
          case 'court_filed_date':
            _courtFiledDate = value?.toString();
            break;
          case 'court_name':
            _courtNameCtrl.text = value?.toString() ?? '';
            break;
          case 'case_number':
            _caseNumberCtrl.text = value?.toString() ?? '';
            break;
          case 'claimed_principal':
            _claimedPrincipalCtrl.text = _fmtNumInput(value);
            break;
          case 'claimed_penalty':
            _claimedPenaltyCtrl.text = _fmtNumInput(value);
            break;
          case 'claimed_state_duty':
            _claimedStateDutyCtrl.text = _fmtNumInput(value);
            break;
          case 'court_filed_note':
            _courtFiledNoteCtrl.text = value?.toString() ?? '';
            break;
          case 'has_court_decision':
            _hasCourtDecision = value == true;
            break;
          case 'court_decision_date':
            _courtDecisionDate = value?.toString();
            break;
          case 'court_decision_number':
            _courtDecisionNumberCtrl.text = value?.toString() ?? '';
            break;
          case 'court_decision_note':
            _courtDecisionNoteCtrl.text = value?.toString() ?? '';
            break;
          case 'recovery_status':
            _recoveryStatus = LegalRecoveryStatus.fromApi(value?.toString());
            break;
          case 'recovery_method':
            _recoveryMethod = LegalRecoveryMethod.fromApi(value?.toString());
            break;
          case 'recovery_note':
            _recoveryNoteCtrl.text = value?.toString() ?? '';
            break;
        }
      });
    } finally {
      _isHydrating = false;
    }
  }

  void _onAcceptServerData(Map<String, dynamic> serverData) {
    if (!mounted) return;
    final incoming = LegalCaseSummary.fromJson(serverData);
    setState(() {
      if (_detail != null) {
        _detail = _detail!.copyWith(summary: incoming);
      } else {
        _detail = LegalCaseDetail(
          summary: incoming,
          accountNumber: widget.accountNumber,
          fio: widget.fio,
          address: widget.address,
        );
      }
      _hydrateFormFromSummary(incoming);
    });
    _loadDetail(silent: true);
  }

  void _hydrateFormFromSummary(LegalCaseSummary s) {
    _isHydrating = true;
    try {
      _pretrialSentDate = s.pretrialSentDate;
      _pretrialSentNoteCtrl.text = s.pretrialSentNote ?? '';
      _pretrialDeliveredDate = s.pretrialDeliveredDate;
      _deliveryMethod = LegalDeliveryMethod.fromApi(s.pretrialDeliveryMethod);
      _pretrialDeliveredNoteCtrl.text = s.pretrialDeliveredNote ?? '';
      _courtFiledDate = s.courtFiledDate;
      _courtNameCtrl.text = s.courtName ?? '';
      _caseNumberCtrl.text = s.caseNumber ?? '';
      _claimedPrincipalCtrl.text = _fmtNumInput(s.claimedPrincipal);
      _claimedPenaltyCtrl.text = _fmtNumInput(s.claimedPenalty);
      _claimedStateDutyCtrl.text = _fmtNumInput(s.claimedStateDuty);
      _courtFiledNoteCtrl.text = s.courtFiledNote ?? '';
      _hasCourtDecision = s.hasCourtDecision;
      _courtDecisionDate = s.courtDecisionDate;
      _courtDecisionNumberCtrl.text = s.courtDecisionNumber ?? '';
      _courtDecisionNoteCtrl.text = s.courtDecisionNote ?? '';
      _recoveryStatus = s.recoveryStatus;
      _recoveryMethod = LegalRecoveryMethod.fromApi(s.recoveryMethod);
      _recoveryNoteCtrl.text = s.recoveryNote ?? '';
      _conflictController.setBaseVersion(s.updatedAt);
    } finally {
      _isHydrating = false;
    }
  }

  String _fmtNumInput(dynamic v) {
    if (v == null) return '';
    if (v is num) return v.toStringAsFixed(2);
    return v.toString();
  }

  void _markFieldDirty(String field) {
    if (!_isHydrating) {
      _conflictController.markDirty(field);
    }
  }

  Future<void> _loadDetail({bool silent = false}) async {
    final request = ++_detailRequest;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final service = ref.read(legalCaseServiceProvider);
      final detail = await service.getAccountLegalCase(widget.accountId);
      if (!mounted || request != _detailRequest) return;
      setState(() {
        _detail = detail;
        _loading = false;
        _error = null;
        if (silent || _conflictController.isDirty) {
          _conflictController.applySnapshot(detail.summary.toJson(), version: detail.updatedAt);
        } else {
          _hydrateFormFromSummary(detail.summary);
          _conflictController.resetDirty(newBaseVersion: detail.updatedAt);
        }
      });
    } catch (e) {
      if (!mounted || request != _detailRequest) return;
      if (!silent || _detail == null) {
        setState(() {
          _error = _extractErrorMessage(e);
          _loading = false;
        });
      }
    }
  }

  String _extractErrorMessage(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map) {
        final detail = data['detail'];
        if (detail is String && detail.isNotEmpty) return detail;
        if (detail is Map && detail['message'] != null) {
          return detail['message'].toString();
        }
      }
      return error.message ?? 'Ошибка сети (${error.response?.statusCode ?? '—'})';
    }
    return '$error';
  }

  void _showToast(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor:
            isError ? AppTheme.red(context) : AppTheme.green(context),
      ),
    );
  }

  String _todayIso() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  String _formatDateRu(String? iso) {
    if (iso == null || iso.trim().isEmpty) return 'Не указана';
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) return iso;
    return '${parsed.day.toString().padLeft(2, '0')}.${parsed.month.toString().padLeft(2, '0')}.${parsed.year}';
  }

  String _formatDateTimeRu(String? iso) {
    if (iso == null || iso.trim().isEmpty) return '';
    final parsed = DateTime.tryParse(iso)?.toLocal();
    if (parsed == null) return iso;
    return '${parsed.day.toString().padLeft(2, '0')}.${parsed.month.toString().padLeft(2, '0')}.${parsed.year} '
        '${parsed.hour.toString().padLeft(2, '0')}:${parsed.minute.toString().padLeft(2, '0')}';
  }

  String _formatFileSize(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} МБ';
  }

  Future<void> _pickDate(
    String? currentIso,
    String dirtyKey,
    ValueChanged<String> onPicked,
  ) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final initial = DateTime.tryParse(currentIso ?? '') ?? today;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(today) ? today : initial,
      firstDate: DateTime(initial.year < 2015 ? initial.year : 2015),
      lastDate: today,
    );
    if (picked == null || !mounted) return;
    final iso =
        '${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    setState(() {
      _markFieldDirty(dirtyKey);
      onPicked(iso);
    });
  }

  Future<void> _submitUpdate(
    Map<String, dynamic> payload, {
    required String successMessage,
  }) async {
    if (_saving || _conflictController.hasWarning) return;
    setState(() => _saving = true);
    try {
      final service = ref.read(legalCaseServiceProvider);
      final headers = _conflictController.buildConcurrencyHeaders();
      final updated = await service.updateAccountLegalCase(
        widget.accountId,
        payload,
        ifUnmodifiedSince: headers['If-Unmodified-Since'],
      );
      if (!mounted) return;
      setState(() {
        _detail = updated;
        _hydrateFormFromSummary(updated.summary);
      });
      ++_detailRequest;
      _conflictController.resetDirty(newBaseVersion: updated.updatedAt);
      _showToast(successMessage);
    } catch (e) {
      if (!mounted) return;
      if (_conflictController.handleHttpConflict(e)) {
        _showToast(
          'Обнаружен конфликт версий — проверьте баннер сверху',
          isError: true,
        );
      } else {
        _showToast(_extractErrorMessage(e), isError: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // Уточнение реквизитов раннего этапа не должно закрывать дату подачи
  // или снимать уже вынесенное решение. Откат решения — отдельная кнопка.
  String _stageForEdit(LegalCaseStage requested) =>
      _summary.stage.order > requested.order
          ? _summary.stage.apiValue
          : requested.apiValue;

  bool _requireHistoricalDate(LegalCaseStage stage, String? date) {
    if (date != null || (!_allowRetroactive && _summary.stage.order <= stage.order)) {
      return false;
    }
    _showToast('Укажите фактическую дату этапа', isError: true);
    return true;
  }

  Future<void> _saveStage1() async {
    if (_requireHistoricalDate(LegalCaseStage.pretrialSent, _pretrialSentDate)) return;
    final sentDate = _pretrialSentDate ?? _todayIso();
    return _submitUpdate(
      {
        'stage': _stageForEdit(LegalCaseStage.pretrialSent),
        'allow_retroactive': _allowRetroactive,
        'pretrial_sent_date': sentDate,
        'pretrial_sent_note': _pretrialSentNoteCtrl.text.trim(),
      },
      successMessage: 'Этап 1 сохранён: досудебное отправлено',
    );
  }

  Future<void> _saveStage2() async {
    if (_requireHistoricalDate(LegalCaseStage.pretrialDelivered, _pretrialDeliveredDate)) return;
    final deliveredDate = _pretrialDeliveredDate ?? _todayIso();
    return _submitUpdate(
      {
        'stage': _stageForEdit(LegalCaseStage.pretrialDelivered),
        'allow_retroactive': _allowRetroactive,
        if (_pretrialSentDate != null) 'pretrial_sent_date': _pretrialSentDate,
        'pretrial_delivered_date': deliveredDate,
        if (_deliveryMethod != null)
          'pretrial_delivery_method': _deliveryMethod!.apiValue,
        'pretrial_delivered_note': _pretrialDeliveredNoteCtrl.text.trim(),
      },
      successMessage: 'Этап 2 сохранён: досудебное получено',
    );
  }

  Future<void> _saveStage3() async {
    if (_requireHistoricalDate(LegalCaseStage.courtFiled, _courtFiledDate)) return;
    final filedDate = _courtFiledDate ?? _todayIso();
    final principal = _parseDoubleInput(_claimedPrincipalCtrl.text);
    final penalty = _parseDoubleInput(_claimedPenaltyCtrl.text);
    final duty = _parseDoubleInput(_claimedStateDutyCtrl.text);
    return _submitUpdate(
      {
        'stage': _stageForEdit(LegalCaseStage.courtFiled),
        'allow_retroactive': _allowRetroactive,
        'court_filed_date': filedDate,
        'court_name': _courtNameCtrl.text.trim(),
        'case_number': _caseNumberCtrl.text.trim(),
        'claimed_principal': ?principal,
        'claimed_penalty': ?penalty,
        'claimed_state_duty': ?duty,
        'court_filed_note': _courtFiledNoteCtrl.text.trim(),
      },
      successMessage: 'Этап 3 сохранён: материал направлен в суд',
    );
  }

  Future<void> _saveStage4({bool? overrideHasDecision}) async {
    final hasDec = overrideHasDecision ?? _hasCourtDecision;
    if (hasDec && _requireHistoricalDate(LegalCaseStage.courtDecision, _courtDecisionDate)) return;
    final decDate = _courtDecisionDate ?? _todayIso();
    if (!hasDec) {
      return _submitUpdate(
        {
          'stage': LegalCaseStage.courtFiled.apiValue,
          'has_court_decision': false,
          'allow_retroactive': true,
        },
        successMessage: 'Отметка о судебном решении снята',
      );
    }
    return _submitUpdate(
      {
        'stage': LegalCaseStage.courtDecision.apiValue,
        'allow_retroactive': _allowRetroactive,
        'has_court_decision': true,
        'court_decision_date': decDate,
        'court_decision_number': _courtDecisionNumberCtrl.text.trim(),
        'court_decision_note': _courtDecisionNoteCtrl.text.trim(),
        'recovery_status': LegalRecoveryStatus.unrecovered.apiValue,
      },
      successMessage: 'Этап 4 сохранён: есть судебное решение (Не взыскано)',
    );
  }

  Future<void> _saveStage5Recovery(LegalRecoveryStatus status) {
    return _submitUpdate(
      {
        'recovery_status': status.apiValue,
        if (status == LegalRecoveryStatus.recoveredManual &&
            _recoveryMethod != null)
          'recovery_method': _recoveryMethod!.apiValue,
        'recovery_note': _recoveryNoteCtrl.text.trim(),
      },
      successMessage: status == LegalRecoveryStatus.recoveredManual
          ? 'Статус обновлён: Взыскано'
          : 'Статус обновлён: Не взыскано',
    );
  }

  Future<void> _confirmStartNewCycle() async {
    final nextCycle = _summary.cycleNumber + 1;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Начать цикл №$nextCycle?'),
        content: const Text(
          'Текущее взысканное дело и прикреплённый файл решения суда '
          'сохранятся в истории (таймлайне). Дело перейдёт на Этап 1 '
          '(«Отправлено досудебное») нового цикла.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Начать новый цикл'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _saving = true);
    try {
      final service = ref.read(legalCaseServiceProvider);
      final headers = _conflictController.buildConcurrencyHeaders();
      final updated = await service.startNewCycle(
        widget.accountId,
        payload: {'pretrial_sent_date': _todayIso()},
        ifUnmodifiedSince: headers['If-Unmodified-Since'],
      );
      if (!mounted) return;
      setState(() {
        _detail = updated;
        _hydrateFormFromSummary(updated.summary);
      });
      ++_detailRequest;
      _conflictController.resetDirty(newBaseVersion: updated.updatedAt);
      _showToast('Начат новый цикл взыскания №${updated.cycleNumber}');
    } catch (e) {
      if (!mounted) return;
      if (_conflictController.handleHttpConflict(e)) {
        _showToast('Конфликт версий — обновите данные из баннера', isError: true);
      } else {
        _showToast(_extractErrorMessage(e), isError: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickAndUploadDecisionFile() async {
    if (_uploading) return;
    PickedLegalFile? picked;
    if (widget.filePickerOverride != null) {
      picked = await widget.filePickerOverride!();
    } else {
      final res = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: kLegalDecisionAllowedExtensions,
        withData: true,
      );
      if (res == null || res.files.isEmpty) return;
      final pf = res.files.first;
      final bytes = pf.bytes;
      if (bytes == null || bytes.isEmpty) {
        _showToast('Не удалось прочитать байты файла', isError: true);
        return;
      }
      picked = PickedLegalFile(bytes: bytes, filename: pf.name);
    }
    if (picked == null || !mounted) return;

    if (picked.bytes.length > kLegalDecisionMaxFileBytes) {
      _showToast('Файл превышает максимальный размер 25 МБ', isError: true);
      return;
    }

    setState(() {
      _uploading = true;
      _uploadProgress = 0.0;
    });
    try {
      final service = ref.read(legalCaseServiceProvider);
      final headers = _conflictController.buildConcurrencyHeaders();
      final updated = await service.uploadDecisionFile(
        widget.accountId,
        bytes: picked.bytes,
        filename: picked.filename,
        ifUnmodifiedSince: headers['If-Unmodified-Since'],
        onSendProgress: (sent, total) {
          if (!mounted || total <= 0) return;
          setState(() => _uploadProgress = (sent / total).clamp(0.0, 1.0));
        },
      );
      if (!mounted) return;
      setState(() {
        _detail = updated;
        _hydrateFormFromSummary(updated.summary);
      });
      ++_detailRequest;
      _conflictController.resetDirty(newBaseVersion: updated.updatedAt);
      _showToast('Файл «${picked.filename}» загружен');
    } catch (e) {
      if (!mounted) return;
      if (_conflictController.handleHttpConflict(e)) {
        _showToast('Конфликт версий при загрузке файла', isError: true);
      } else {
        _showToast(_extractErrorMessage(e), isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _uploading = false;
          _uploadProgress = null;
        });
      }
    }
  }

  Future<void> _openOrDownloadCurrentFile({required bool preferPreview}) async {
    final s = _summary;
    final filename = s.decisionFileOriginalName ?? 'court_decision.pdf';
    final mime = s.decisionFileMimeType ?? 'application/octet-stream';
    final service = ref.read(legalCaseServiceProvider);

    if (preferPreview && s.canPreviewDecisionFile) {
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
        fallbackFilename: filename,
        fallbackMimeType: mime,
      );
      await FileExportHelper.exportBytes(
        bytes: dl.bytes,
        fileName: dl.filename,
        mimeType: dl.mimeType,
        subject: 'Решение суда (${dl.filename})',
      );
      _showToast('Файл «${dl.filename}» сохранён');
    } catch (e) {
      _showToast(_extractErrorMessage(e), isError: true);
    }
  }

  Future<void> _openArchivedEventFile(LegalCaseEventItem ev) async {
    final filename =
        ev.archivedFileOriginalName ?? 'court_decision_cycle_${ev.cycleNumber}.pdf';
    final mime = ev.archivedFileMimeType ?? 'application/octet-stream';
    final service = ref.read(legalCaseServiceProvider);

    if (ev.canPreviewArchivedFile) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PrivateDocumentViewerScreen(
            title: 'Архив решения (цикл №${ev.cycleNumber})',
            filename: filename,
            mimeType: mime,
            loadBytes: () async {
              final dl = await service.downloadEventArchivedDecisionFile(
                ev.id,
                accountId: widget.accountId,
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
      final dl = await service.downloadEventArchivedDecisionFile(
        ev.id,
        accountId: widget.accountId,
        fallbackFilename: filename,
        fallbackMimeType: mime,
      );
      await FileExportHelper.exportBytes(
        bytes: dl.bytes,
        fileName: dl.filename,
        mimeType: dl.mimeType,
        subject: 'Архив решения суда (${dl.filename})',
      );
      _showToast('Архивный файл «${dl.filename}» сохранён');
    } catch (e) {
      _showToast(_extractErrorMessage(e), isError: true);
    }
  }

  Future<void> _confirmDeleteDecisionFile() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить файл решения суда?'),
        content: Text(
          'Файл «${_summary.decisionFileOriginalName ?? 'документ'}» будет удалён из активного цикла.',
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
    if (confirmed != true || !mounted) return;

    setState(() => _saving = true);
    try {
      final service = ref.read(legalCaseServiceProvider);
      final headers = _conflictController.buildConcurrencyHeaders();
      final updated = await service.deleteDecisionFile(
        widget.accountId,
        ifUnmodifiedSince: headers['If-Unmodified-Since'],
      );
      if (!mounted) return;
      setState(() {
        _detail = updated;
        _hydrateFormFromSummary(updated.summary);
      });
      ++_detailRequest;
      _conflictController.resetDirty(newBaseVersion: updated.updatedAt);
      _showToast('Файл решения суда удалён');
    } catch (e) {
      if (!mounted) return;
      if (_conflictController.handleHttpConflict(e)) {
        _showToast('Конфликт версий при удалении файла', isError: true);
      } else {
        _showToast(_extractErrorMessage(e), isError: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  double? _parseDoubleInput(String raw) {
    final cleaned = raw.trim().replaceAll(' ', '').replaceAll(',', '.');
    if (cleaned.isEmpty) return null;
    return double.tryParse(cleaned);
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canRead = perms.hasPermission(PermissionKey.legalCaseRead);
    final canUpdate = perms.hasPermission(PermissionKey.legalCaseUpdate);
    final canUpload = perms.hasPermission(PermissionKey.legalCaseUploadDecision);

    final cs = Theme.of(context).colorScheme;
    final s = _summary;
    final fio = _detail?.fio ?? widget.fio ?? 'Лицевой счёт №${widget.accountId}';
    final accNum = _detail?.accountNumber ?? widget.accountNumber ?? '${widget.accountId}';
    final addr = _detail?.address ?? widget.address ?? '';
    final debt = _detail?.currentDebt ?? 0.0;

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      child: Column(
        children: [
          IosSheetHeader(
            title: 'Судебно-претензионная работа',
            subtitle: '$fio · Л/С $accNum${addr.isNotEmpty ? ' · $addr' : ''}',
            icon: Icons.gavel_rounded,
            iconColor: s.isActiveCourtDecision
                ? AppTheme.red(context)
                : AppTheme.accent(context),
            onClose: () => Navigator.of(context).pop(_detail),
          ),
          Expanded(
            child: !canRead
                ? IosEmptyState(
                    icon: Icons.lock_outline_rounded,
                    iconColor: AppTheme.orange(context),
                    title: 'Недостаточно прав',
                    subtitle: 'Для просмотра воронки требуется право «legal_case.read».',
                  )
                : _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? IosEmptyState(
                            icon: Icons.error_outline_rounded,
                            iconColor: AppTheme.red(context),
                            title: 'Ошибка загрузки дела',
                            subtitle: _error!,
                            action: FilledButton.icon(
                              onPressed: _loadDetail,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Повторить'),
                            ),
                          )
                        : SingleChildScrollView(
                            controller: widget.scrollController,
                            padding: EdgeInsets.fromLTRB(
                              16,
                              12,
                              16,
                              MediaQuery.of(context).viewInsets.bottom + 28,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                LiveConflictBanner(
                                  controller: _conflictController,
                                  entityLabel: 'Судебное дело',
                                  onCloseDeleted: () => Navigator.of(context).pop(_detail),
                                ),
                                _buildStatusHeaderCard(context, s, debt, canUpdate),
                                const SizedBox(height: 12),

                                if (s.recoveryStatus == LegalRecoveryStatus.recoveredAuto)
                                  _buildAutoRecoveredBanner(context, s),

                                if (s.isRecovered && canUpdate) ...[
                                  const SizedBox(height: 10),
                                  SizedBox(
                                    width: double.infinity,
                                    child: FilledButton.icon(
                                      key: const Key('legal_case_new_cycle_btn'),
                                      onPressed: _saving ? null : _confirmStartNewCycle,
                                      icon: const Icon(Icons.restart_alt_rounded, size: 18),
                                      label: Text('Начать новый цикл (№${s.cycleNumber + 1})'),
                                    ),
                                  ),
                                ],

                                if (canUpdate && !s.isRecovered) ...[
                                  const SizedBox(height: 8),
                                  SwitchListTile.adaptive(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    title: const Text(
                                      'Ретроспективный ввод этапов',
                                      style: TextStyle(fontSize: 13),
                                    ),
                                    subtitle: Text(
                                      'Укажите фактические даты. Пропущенные этапы останутся без дат.',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: cs.onSurface.withAlpha(140),
                                      ),
                                    ),
                                    value: _allowRetroactive,
                                    onChanged: (v) => setState(() => _allowRetroactive = v),
                                  ),
                                ],

                                const SizedBox(height: 6),
                                const IosSectionHeader('Этапы воронки (1 → 5)'),
                                _buildStage1Card(context, s, canUpdate),
                                const SizedBox(height: 10),
                                _buildStage2Card(context, s, canUpdate),
                                const SizedBox(height: 10),
                                _buildStage3Card(context, s, canUpdate),
                                const SizedBox(height: 10),
                                _buildStage4And5Card(context, s, canUpdate, canUpload),

                                const SizedBox(height: 18),
                                const IosSectionHeader('История изменений'),
                                _buildTimeline(context, _detail?.events ?? const []),
                              ],
                            ),
                          ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusHeaderCard(
    BuildContext context,
    LegalCaseSummary s,
    double debt,
    bool canUpdate,
  ) {
    final cs = Theme.of(context).colorScheme;
    final debtColor = debt > 0.01 ? AppTheme.red(context) : AppTheme.green(context);
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      tintColor: s.isActiveCourtDecision ? AppTheme.red(context) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              LegalCaseStatusBadge(
                legalCase: s,
                showRecovered: true,
              ),
              if (s.stage == LegalCaseStage.none)
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: const Text('Не в работе', style: TextStyle(fontSize: 11.5)),
                ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: cs.onSurface.withAlpha(14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  'Цикл №${s.cycleNumber}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface.withAlpha(170),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Текущий долг по ПД',
                  style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(155)),
                ),
              ),
              Text(
                '${debt.toStringAsFixed(2).replaceAll('.', ',')} ₽',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: debtColor,
                ),
              ),
            ],
          ),
          if (!canUpdate) ...[
            const SizedBox(height: 6),
            Text(
              'Режим только чтения (нет права «legal_case.update»)',
              style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(135)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAutoRecoveredBanner(BuildContext context, LegalCaseSummary s) {
    final green = AppTheme.green(context);
    return IosGlassCard(
      tintColor: green,
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.verified_rounded, color: green, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Взыскано полностью автоматически по оплате в ПД',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: green,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Активный бейдж «Есть судебное решение» снят.'
                  '${s.autoRecoveredPeriodDate != null ? ' Период погашения: ${_formatDateRu(s.autoRecoveredPeriodDate)}.' : ''}',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(180),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStageHeader(
    BuildContext context, {
    required int stepNumber,
    required String title,
    required bool completed,
    required bool unlocked,
    required Color color,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        CircleAvatar(
          radius: 13,
          backgroundColor: completed
              ? AppTheme.green(context)
              : unlocked
                  ? color.withAlpha(36)
                  : cs.onSurface.withAlpha(18),
          child: completed
              ? const Icon(Icons.check_rounded, size: 15, color: Colors.white)
              : Text(
                  '$stepNumber',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: unlocked ? color : cs.onSurface.withAlpha(110),
                  ),
                ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: unlocked ? cs.onSurface : cs.onSurface.withAlpha(120),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDateSelectorTile(
    BuildContext context, {
    required String label,
    required String? isoValue,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: cs.onSurface.withAlpha(35)),
        ),
        child: Row(
          children: [
            Icon(Icons.calendar_today_rounded, size: 16, color: AppTheme.accent(context)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '$label: ${_formatDateRu(isoValue)}',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
              ),
            ),
            if (enabled)
              Icon(Icons.edit_calendar_rounded, size: 17, color: cs.onSurface.withAlpha(130)),
          ],
        ),
      ),
    );
  }

  Widget _buildStage1Card(
    BuildContext context,
    LegalCaseSummary s,
    bool canUpdate,
  ) {
    final completed = s.pretrialSentDate != null;
    final editable = canUpdate && !s.isRecovered;
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStageHeader(
            context,
            stepNumber: 1,
            title: 'Отправлено досудебное уведомление',
            completed: completed,
            unlocked: true,
            color: LegalCaseStage.pretrialSent.color(context),
          ),
          const SizedBox(height: 10),
          _buildDateSelectorTile(
            context,
            label: 'Дата отправки',
            isoValue: _pretrialSentDate,
            enabled: editable,
            onTap: () => _pickDate(
              _pretrialSentDate,
              'pretrial_sent_date',
              (v) => _pretrialSentDate = v,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _pretrialSentNoteCtrl,
            enabled: editable,
            maxLines: 2,
            onChanged: (_) => _markFieldDirty('pretrial_sent_note'),
            decoration: const InputDecoration(
              labelText: 'Примечание (Этап 1)',
              isDense: true,
            ),
          ),
          if (editable) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(
                key: const Key('legal_case_stage1_save'),
                onPressed: _saving ? null : _saveStage1,
                icon: const Icon(Icons.outgoing_mail, size: 17),
                label: Text(
                  completed ? 'Обновить Этап 1' : 'Отметить: досудебное отправлено',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStage2Card(
    BuildContext context,
    LegalCaseSummary s,
    bool canUpdate,
  ) {
    final completed = s.pretrialDeliveredDate != null;
    final unlocked = s.stage.order >= LegalCaseStage.pretrialSent.order || _allowRetroactive;
    final editable = canUpdate && unlocked && !s.isRecovered;
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStageHeader(
            context,
            stepNumber: 2,
            title: 'Получено досудебное уведомление',
            completed: completed,
            unlocked: unlocked,
            color: LegalCaseStage.pretrialDelivered.color(context),
          ),
          if (!unlocked) ...[
            const SizedBox(height: 6),
            Text(
              'Откроется после Этапа 1 («Отправлено досудебное»).',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurface.withAlpha(135),
              ),
            ),
          ] else ...[
            const SizedBox(height: 10),
            _buildDateSelectorTile(
              context,
              label: 'Дата получения',
              isoValue: _pretrialDeliveredDate,
              enabled: editable,
              onTap: () => _pickDate(
                _pretrialDeliveredDate,
                'pretrial_delivered_date',
                (v) => _pretrialDeliveredDate = v,
              ),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<LegalDeliveryMethod>(
              initialValue: _deliveryMethod,
              decoration: const InputDecoration(
                labelText: 'Способ вручения',
                isDense: true,
              ),
              items: LegalDeliveryMethod.values
                  .map(
                    (m) => DropdownMenuItem(
                      value: m,
                      child: Text(m.label),
                    ),
                  )
                  .toList(),
              onChanged: editable
                  ? (v) => setState(() {
                        _markFieldDirty('pretrial_delivery_method');
                        _deliveryMethod = v;
                      })
                  : null,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _pretrialDeliveredNoteCtrl,
              enabled: editable,
              maxLines: 2,
              onChanged: (_) => _markFieldDirty('pretrial_delivered_note'),
              decoration: const InputDecoration(
                labelText: 'Примечание (Этап 2)',
                isDense: true,
              ),
            ),
            if (editable) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonalIcon(
                  key: const Key('legal_case_stage2_save'),
                  onPressed: _saving ? null : _saveStage2,
                  icon: const Icon(Icons.mark_email_read_rounded, size: 17),
                  label: Text(
                    completed ? 'Обновить Этап 2' : 'Отметить: досудебное получено',
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildStage3Card(
    BuildContext context,
    LegalCaseSummary s,
    bool canUpdate,
  ) {
    final completed = s.courtFiledDate != null;
    final unlocked =
        s.stage.order >= LegalCaseStage.pretrialDelivered.order || _allowRetroactive;
    final editable = canUpdate && unlocked && !s.isRecovered;
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStageHeader(
            context,
            stepNumber: 3,
            title: 'В суд направлен материал',
            completed: completed,
            unlocked: unlocked,
            color: LegalCaseStage.courtFiled.color(context),
          ),
          if (!unlocked) ...[
            const SizedBox(height: 6),
            Text(
              'Отметьте фактическую подачу после Этапа 2. Если более ранние этапы неизвестны, включите ретроспективный ввод.',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurface.withAlpha(135),
              ),
            ),
          ] else ...[
            const SizedBox(height: 10),
            const Text(
              'Отметьте только состоявшуюся подачу. Копии заявления и приложений направьте должнику отдельно.',
              style: TextStyle(fontSize: 12),
            ),
            _buildDateSelectorTile(
              context,
              label: 'Дата направления в суд',
              isoValue: _courtFiledDate,
              enabled: editable,
              onTap: () => _pickDate(
                _courtFiledDate,
                'court_filed_date',
                (v) => _courtFiledDate = v,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _courtNameCtrl,
              enabled: editable,
              onChanged: (_) => _markFieldDirty('court_name'),
              decoration: const InputDecoration(
                labelText: 'Судебный участок / суд',
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _caseNumberCtrl,
              enabled: editable,
              onChanged: (_) => _markFieldDirty('case_number'),
              decoration: const InputDecoration(
                labelText: 'Номер дела',
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _claimedPrincipalCtrl,
                    enabled: editable,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => _markFieldDirty('claimed_principal'),
                    decoration: const InputDecoration(
                      labelText: 'Долг (справ.)',
                      suffixText: '₽',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _claimedPenaltyCtrl,
                    enabled: editable,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => _markFieldDirty('claimed_penalty'),
                    decoration: const InputDecoration(
                      labelText: 'Пени',
                      suffixText: '₽',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _claimedStateDutyCtrl,
                    enabled: editable,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => _markFieldDirty('claimed_state_duty'),
                    decoration: const InputDecoration(
                      labelText: 'Пошлина',
                      suffixText: '₽',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _courtFiledNoteCtrl,
              enabled: editable,
              maxLines: 2,
              onChanged: (_) => _markFieldDirty('court_filed_note'),
              decoration: const InputDecoration(
                labelText: 'Примечание (Этап 3)',
                isDense: true,
              ),
            ),
            if (editable) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonalIcon(
                  key: const Key('legal_case_stage3_save'),
                  onPressed: _saving ? null : _saveStage3,
                  icon: const Icon(Icons.account_balance_rounded, size: 17),
                  label: Text(
                    completed ? 'Обновить Этап 3' : 'Отметить: передано в суд',
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildStage4And5Card(
    BuildContext context,
    LegalCaseSummary s,
    bool canUpdate,
    bool canUpload,
  ) {
    final completed = s.stage == LegalCaseStage.courtDecision && s.hasCourtDecision;
    final unlocked =
        s.stage.order >= LegalCaseStage.courtFiled.order || _allowRetroactive;
    final editable = canUpdate && unlocked && !s.isRecovered;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      tintColor: s.isActiveCourtDecision ? red : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStageHeader(
            context,
            stepNumber: 4,
            title: 'Решение суда и статус взыскания (Этап 5)',
            completed: completed,
            unlocked: unlocked,
            color: red,
          ),
          if (!unlocked) ...[
            const SizedBox(height: 6),
            Text(
              'Откроется после Этапа 3 («В суд направлен материал»).',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurface.withAlpha(135),
              ),
            ),
          ] else ...[
            const SizedBox(height: 8),
            SwitchListTile.adaptive(
              key: const Key('legal_case_has_decision_switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Есть решение суда',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'Включает красный бейдж «Есть судебное решение» и загрузку документа',
                style: TextStyle(fontSize: 11.5),
              ),
              value: _hasCourtDecision,
              onChanged: editable
                  ? (v) => setState(() {
                        _markFieldDirty('has_court_decision');
                        _hasCourtDecision = v;
                      })
                  : null,
            ),
            if (_hasCourtDecision || completed) ...[
              const SizedBox(height: 6),
              _buildDateSelectorTile(
                context,
                label: 'Дата решения суда',
                isoValue: _courtDecisionDate,
                enabled: editable,
                onTap: () => _pickDate(
                  _courtDecisionDate,
                  'court_decision_date',
                  (v) => _courtDecisionDate = v,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _courtDecisionNumberCtrl,
                enabled: editable,
                onChanged: (_) => _markFieldDirty('court_decision_number'),
                decoration: const InputDecoration(
                  labelText: 'Номер судебного приказа / решения',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _courtDecisionNoteCtrl,
                enabled: editable,
                maxLines: 2,
                onChanged: (_) => _markFieldDirty('court_decision_note'),
                decoration: const InputDecoration(
                  labelText: 'Примечание к решению суда',
                  isDense: true,
                ),
              ),
              if (editable) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    key: const Key('legal_case_stage4_save'),
                    onPressed: _saving ? null : () => _saveStage4(),
                    icon: const Icon(Icons.gavel_rounded, size: 17),
                    label: Text(
                      completed ? 'Обновить решение суда' : 'Сохранить решение суда',
                    ),
                  ),
                ),
              ],
              const Divider(height: 24),

              // ── Блок файла решения суда ──
              const Text(
                'Файл решения суда',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              if (_uploading) ...[
                LinearProgressIndicator(value: _uploadProgress),
                const SizedBox(height: 8),
              ],
              if (s.hasDecisionFile) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.subtleFill(context),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            s.canPreviewDecisionFile
                                ? Icons.picture_as_pdf_rounded
                                : Icons.description_rounded,
                            color: AppTheme.accent(context),
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s.decisionFileOriginalName ?? 'Документ решения суда',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  [
                                    _formatFileSize(s.decisionFileSizeBytes),
                                    if (s.decisionFileUploadedAt != null)
                                      _formatDateTimeRu(s.decisionFileUploadedAt),
                                  ].where((e) => e.isNotEmpty).join(' · '),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurface
                                        .withAlpha(140),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          if (s.canPreviewDecisionFile)
                            FilledButton.tonalIcon(
                              onPressed: () =>
                                  _openOrDownloadCurrentFile(preferPreview: true),
                              icon: const Icon(Icons.visibility_rounded, size: 16),
                              label: const Text('Открыть'),
                            ),
                          OutlinedButton.icon(
                            onPressed: () =>
                                _openOrDownloadCurrentFile(preferPreview: false),
                            icon: const Icon(Icons.download_rounded, size: 16),
                            label: const Text('Скачать'),
                          ),
                          if (canUpload && !s.isRecovered) ...[
                            OutlinedButton.icon(
                              onPressed: _uploading ? null : _pickAndUploadDecisionFile,
                              icon: const Icon(Icons.upload_file_rounded, size: 16),
                              label: const Text('Заменить'),
                            ),
                            TextButton.icon(
                              style: TextButton.styleFrom(foregroundColor: red),
                              onPressed: _saving ? null : _confirmDeleteDecisionFile,
                              icon: const Icon(Icons.delete_outline_rounded, size: 16),
                              label: const Text('Удалить'),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ] else if (canUpload && !s.isRecovered) ...[
                OutlinedButton.icon(
                  key: const Key('legal_case_upload_file_btn'),
                  onPressed: (_uploading || !completed)
                      ? null
                      : _pickAndUploadDecisionFile,
                  icon: const Icon(Icons.upload_file_rounded, size: 18),
                  label: Text(
                    completed
                        ? 'Загрузить файл решения суда (PDF/фото/DOCX, до 25 МБ)'
                        : 'Сначала сохраните Этап 4, чтобы прикрепить файл',
                  ),
                ),
              ] else ...[
                Text(
                  'Файл решения суда не прикреплён',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
                  ),
                ),
              ],

              // ── Этап 5: Статус взыскания ──
              const Divider(height: 24),
              const Text(
                'Этап 5: Статус взыскания',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              if (s.recoveryStatus == LegalRecoveryStatus.recoveredAuto) ...[
                Row(
                  children: [
                    Icon(Icons.verified_rounded, color: green, size: 18),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        LegalRecoveryStatus.recoveredAuto.label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: green,
                        ),
                      ),
                    ),
                  ],
                ),
              ] else ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      key: const Key('legal_case_recovery_unrecovered'),
                      label: const Text('Не взыскано'),
                      selected: _recoveryStatus == LegalRecoveryStatus.unrecovered,
                      onSelected: (canUpdate && completed)
                          ? (sel) {
                              if (!sel) return;
                              setState(() {
                                _markFieldDirty('recovery_status');
                                _recoveryStatus = LegalRecoveryStatus.unrecovered;
                              });
                            }
                          : null,
                    ),
                    ChoiceChip(
                      key: const Key('legal_case_recovery_manual'),
                      label: const Text('Взыскано'),
                      selected: _recoveryStatus == LegalRecoveryStatus.recoveredManual,
                      selectedColor: green.withAlpha(45),
                      onSelected: (canUpdate && completed)
                          ? (sel) {
                              if (!sel) return;
                              setState(() {
                                _markFieldDirty('recovery_status');
                                _recoveryStatus = LegalRecoveryStatus.recoveredManual;
                              });
                            }
                          : null,
                    ),
                  ],
                ),
                if (_recoveryStatus == LegalRecoveryStatus.recoveredManual) ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<LegalRecoveryMethod>(
                    initialValue: _recoveryMethod,
                    decoration: const InputDecoration(
                      labelText: 'Способ взыскания',
                      isDense: true,
                    ),
                    items: LegalRecoveryMethod.values
                        .map(
                          (m) => DropdownMenuItem(
                            value: m,
                            child: Text(m.label),
                          ),
                        )
                        .toList(),
                    onChanged: (canUpdate && completed)
                        ? (v) => setState(() {
                              _markFieldDirty('recovery_method');
                              _recoveryMethod = v;
                            })
                        : null,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _recoveryNoteCtrl,
                    enabled: canUpdate && completed,
                    maxLines: 2,
                    onChanged: (_) => _markFieldDirty('recovery_note'),
                    decoration: const InputDecoration(
                      labelText: 'Примечание по взысканию',
                      isDense: true,
                    ),
                  ),
                ],
                if (canUpdate && completed) ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.tonalIcon(
                      key: const Key('legal_case_stage5_save'),
                      onPressed: _saving
                          ? null
                          : () => _saveStage5Recovery(_recoveryStatus),
                      icon: Icon(
                        _recoveryStatus == LegalRecoveryStatus.recoveredManual
                            ? Icons.verified_rounded
                            : Icons.undo_rounded,
                        size: 17,
                      ),
                      label: Text(
                        _recoveryStatus == LegalRecoveryStatus.recoveredManual
                            ? 'Сохранить: Взыскано'
                            : 'Сохранить: Не взыскано',
                      ),
                    ),
                  ),
                ],
              ],
            ] else if (completed && editable) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton(
                  onPressed: _saving ? null : () => _saveStage4(overrideHasDecision: false),
                  child: const Text('Снять отметку решения суда'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildTimeline(BuildContext context, List<LegalCaseEventItem> events) {
    final cs = Theme.of(context).colorScheme;
    if (events.isEmpty) {
      return IosGlassCard(
        padding: const EdgeInsets.all(14),
        child: Text(
          'Событий по делу пока нет.',
          style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(140)),
        ),
      );
    }

    return IosGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        children: [
          for (var i = 0; i < events.length; i++) ...[
            if (i > 0) const Divider(height: 16),
            _buildEventRow(context, events[i]),
          ],
        ],
      ),
    );
  }

  Widget _buildEventRow(BuildContext context, LegalCaseEventItem ev) {
    final cs = Theme.of(context).colorScheme;
    final Color iconColor;
    final IconData icon;
    switch (ev.eventType) {
      case 'auto_recovered':
        iconColor = AppTheme.green(context);
        icon = Icons.verified_rounded;
        break;
      case 'auto_reopened':
        iconColor = AppTheme.orange(context);
        icon = Icons.replay_rounded;
        break;
      case 'new_cycle_started':
        iconColor = AppTheme.systemIndigo;
        icon = Icons.restart_alt_rounded;
        break;
      case 'file_uploaded':
      case 'file_replaced':
        iconColor = AppTheme.accent(context);
        icon = Icons.attach_file_rounded;
        break;
      case 'file_deleted':
        iconColor = AppTheme.red(context);
        icon = Icons.delete_outline_rounded;
        break;
      default:
        iconColor = AppTheme.accent(context);
        icon = Icons.history_rounded;
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: iconColor),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      ev.eventTitle,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    'Цикл №${ev.cycleNumber}',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: cs.onSurface.withAlpha(130),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                [
                  if (ev.createdAt != null) _formatDateTimeRu(ev.createdAt),
                  if (ev.actorName != null && ev.actorName!.isNotEmpty)
                    ev.actorName!,
                  if (ev.debtSnapshot != null)
                    'долг: ${ev.debtSnapshot!.toStringAsFixed(2).replaceAll('.', ',')} ₽',
                ].join(' · '),
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.onSurface.withAlpha(140),
                ),
              ),
              if (ev.comment != null && ev.comment!.trim().isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  ev.comment!,
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onSurface.withAlpha(190),
                  ),
                ),
              ],
              if (ev.hasArchivedFile) ...[
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  onPressed: () => _openArchivedEventFile(ev),
                  icon: Icon(
                    ev.canPreviewArchivedFile
                        ? Icons.visibility_rounded
                        : Icons.download_rounded,
                    size: 15,
                  ),
                  label: Text(
                    'Архив файла: ${ev.archivedFileOriginalName ?? 'документ'}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
