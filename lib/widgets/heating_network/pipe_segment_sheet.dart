/// Шторка свойств и расширенного паспорта участка теплотрассы (СП 124.13330.2012, ГОСТ 30732-2020).
///
/// Двухуровневый UX:
/// 1. Базовые поля (5–6 кликов чипами при прокладке в поле) + переключатель
///    «Заполнить как предыдущий участок» + главная кнопка `+ Продолжить трассу отсюда`.
/// 2. Раскрываемый «Расширенный паспорт» (ОДК, толщина стенки, давление, график,
///    раскопки, баланс, фото шурфов/вскрытий и история порывов за 3 года).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../../models/heating_network_models.dart';
import '../../providers/connectivity_provider.dart';
import '../../repositories/sync_repository.dart';
import '../../services/file_export_helper.dart';
import '../../services/heating_network_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../utils/heating_network_styles.dart';
import '../live_conflict_guard.dart';

class PipeSegmentSheetResult {
  final PipeSegmentModel savedSegment;
  final bool continueFromEnd;

  const PipeSegmentSheetResult({
    required this.savedSegment,
    this.continueFromEnd = false,
  });
}

class PipeSegmentSheet extends ConsumerStatefulWidget {
  final PipeSegmentModel segment;
  final PipeSegmentModel? previousTemplate;
  final bool canWrite;
  final bool isNewSegment;
  final int activeTemporaryRepairsCount;
  final List<PipeInspectionModel>? initialInspections;
  final SegmentHeatLoadModel? initialHeatLoad;
  final VoidCallback? onEditVertices;
  final VoidCallback? onStartScissors;
  final VoidCallback? onDelete;
  final VoidCallback? onCreateIncidentHere;

  const PipeSegmentSheet({
    super.key,
    required this.segment,
    this.previousTemplate,
    required this.canWrite,
    this.isNewSegment = false,
    this.activeTemporaryRepairsCount = 0,
    this.initialInspections,
    this.initialHeatLoad,
    this.onEditVertices,
    this.onStartScissors,
    this.onDelete,
    this.onCreateIncidentHere,
  });

  @override
  ConsumerState<PipeSegmentSheet> createState() => _PipeSegmentSheetState();
}

class _PipeSegmentSheetState extends ConsumerState<PipeSegmentSheet> {
  static const _uuid = Uuid();

  late TextEditingController _nameCtrl;
  late TextEditingController _manualLenCtrl;
  late TextEditingController _installYearCtrl;
  late TextEditingController _overhaulYearCtrl;
  late TextEditingController _wallCtrl;
  late TextEditingController _depthCtrl;
  late TextEditingController _casingLenCtrl;
  late TextEditingController _casingDnCtrl;
  late TextEditingController _notesCtrl;

  late NetworkRole _role;
  late PipeContour _contour;
  late int _pipeCount;
  int? _dnSupply;
  int? _dnReturn;
  bool _separateReturnDn = false;
  int? _dhwDnSupply;
  int? _dhwDnReturn;
  PipeMaterial? _dhwMaterial;
  InsulationType? _dhwInsulation;
  PipeMaterial? _material;
  InsulationType? _insulation;
  late LayingMethod _layingMethod;
  late OdkStatus _hasOdk;
  SurfaceType? _surfaceType;
  SegmentCondition? _condition;
  int _wearPercent = 0;
  bool _hasWear = false;
  PressureClass? _pressureClass;
  TempSchedule? _tempSchedule;
  OwnerBalance? _ownerBalance;
  bool _hasCasing = false;
  CasingMaterial? _casingMaterial;
  List<CrossingItem> _crossings = const [];

  bool _expandedPassport = false;
  bool _copiedFromPrevious = false;
  bool _loadingPhotos = false;
  bool _uploadingPhoto = false;
  List<HeatingNetworkPhotoModel> _photos = const [];
  List<Map<String, dynamic>> _incidentsHistory = const [];
  bool _loadingIncidents = false;
  List<PipeInspectionModel> _inspections = const [];
  bool _loadingInspections = false;
  bool _savingInspection = false;
  SegmentHeatLoadModel? _heatLoad;
  bool _exportingWorkOrderPdf = false;

  LiveConflictController? _conflictCtrl;

  @override
  void initState() {
    super.initState();
    _initFromModel(widget.segment);
    if (widget.initialInspections != null) {
      _inspections = List<PipeInspectionModel>.from(widget.initialInspections!);
    }
    _heatLoad = widget.initialHeatLoad;

    if (widget.canWrite &&
        !widget.isNewSegment &&
        widget.segment.backendId != null &&
        widget.segment.backendId! > 0) {
      _conflictCtrl = LiveConflictController(
        entityType: 'pipe_segment',
        entityId: widget.segment.backendId!,
        initialVersion: widget.segment.updatedAt,
        onAcceptServerData: (serverData) {
          if (!mounted) return;
          final fresh = PipeSegmentModel.fromJson(serverData);
          setState(() => _applyModelFields(fresh));
        },
      )..attach(ref.read(realtimeEventBusProvider));
    }

    if (widget.segment.backendId != null && widget.segment.backendId! > 0) {
      _loadPhotos();
      if (widget.initialInspections == null) {
        _loadInspections();
      }
      if (widget.initialHeatLoad == null) {
        _loadSegmentHeatLoad();
      }
    }
  }

  void _initFromModel(PipeSegmentModel s) {
    _nameCtrl = TextEditingController(text: s.name ?? '');
    _manualLenCtrl = TextEditingController(
      text: s.manualLengthM != null ? s.manualLengthM!.toStringAsFixed(1) : '',
    );
    _installYearCtrl = TextEditingController(text: s.installYear?.toString() ?? '');
    _overhaulYearCtrl = TextEditingController(text: s.overhaulYear?.toString() ?? '');
    _wallCtrl = TextEditingController(
      text: s.wallThicknessMm != null ? s.wallThicknessMm!.toString() : '',
    );
    _depthCtrl = TextEditingController(text: s.depthM != null ? s.depthM!.toString() : '');
    _casingLenCtrl = TextEditingController(
      text: s.casingLengthM != null ? s.casingLengthM!.toStringAsFixed(1) : '',
    );
    _casingDnCtrl = TextEditingController(text: s.casingDiameterMm?.toString() ?? '');
    _notesCtrl = TextEditingController(text: s.notes ?? '');
    _applyModelFields(s);
  }

  void _applyModelFields(PipeSegmentModel s) {
    _nameCtrl.text = s.name ?? '';
    _manualLenCtrl.text = s.manualLengthM != null ? s.manualLengthM!.toStringAsFixed(1) : '';
    _installYearCtrl.text = s.installYear?.toString() ?? '';
    _overhaulYearCtrl.text = s.overhaulYear?.toString() ?? '';
    _wallCtrl.text = s.wallThicknessMm != null ? s.wallThicknessMm!.toString() : '';
    _depthCtrl.text = s.depthM != null ? s.depthM!.toString() : '';
    _casingLenCtrl.text = s.casingLengthM != null ? s.casingLengthM!.toStringAsFixed(1) : '';
    _casingDnCtrl.text = s.casingDiameterMm?.toString() ?? '';
    _notesCtrl.text = s.notes ?? '';

    _role = s.networkRole;
    _contour = s.contour;
    _pipeCount = s.pipeCount;
    _dnSupply = s.dnSupplyMm;
    _dnReturn = s.dnReturnMm;
    _separateReturnDn = s.dnReturnMm != null && s.dnReturnMm != s.dnSupplyMm;
    _dhwDnSupply = s.dhwDnSupplyMm;
    _dhwDnReturn = s.dhwDnReturnMm;
    _dhwMaterial = s.dhwMaterial;
    _dhwInsulation = s.dhwInsulationType;
    _material = s.material;
    _insulation = s.insulationType;
    _layingMethod = s.layingMethod;
    _hasOdk = s.hasOdk;
    _surfaceType = s.surfaceType;
    _condition = s.conditionStatus;
    _hasWear = s.wearPercent != null;
    _wearPercent = s.wearPercent ?? 0;
    _pressureClass = s.pressureClass;
    _tempSchedule = s.tempSchedule;
    _ownerBalance = s.ownerBalance;
    _hasCasing = s.hasCasing;
    _casingMaterial = s.casingMaterial;
    _crossings = List<CrossingItem>.from(s.crossings);
  }

  @override
  void dispose() {
    _conflictCtrl?.dispose();
    _nameCtrl.dispose();
    _manualLenCtrl.dispose();
    _installYearCtrl.dispose();
    _overhaulYearCtrl.dispose();
    _wallCtrl.dispose();
    _depthCtrl.dispose();
    _casingLenCtrl.dispose();
    _casingDnCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadInspections() async {
    final segId = widget.segment.backendId;
    if (segId == null || segId <= 0) return;
    setState(() => _loadingInspections = true);
    try {
      final isOffline = ref.read(isOfflineProvider);
      if (!isOffline) {
        final list = await ref.read(heatingNetworkServiceProvider).listSegmentInspections(
              segId,
              segmentLocalUuid: widget.segment.localUuid,
            );
        if (mounted) setState(() => _inspections = list);
        return;
      }
    } catch (_) {
      // fallback на Drift
    }
    try {
      final cached = await ref.read(syncRepositoryProvider).getPipeInspectionsLocal(
            pipeSegmentId: segId,
            pipeSegmentLocalUuid: widget.segment.localUuid,
          );
      if (mounted) setState(() => _inspections = cached);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingInspections = false);
    }
  }

  Future<void> _loadSegmentHeatLoad() async {
    final segId = widget.segment.backendId;
    if (segId == null || segId <= 0) return;
    try {
      final isOffline = ref.read(isOfflineProvider);
      if (isOffline) return;
      final res = await ref.read(heatingNetworkServiceProvider).getNetworkHeatLoads(
            boilerHouseId: widget.segment.boilerHouseId,
          );
      for (final item in res.segments) {
        if (item.segmentId == segId) {
          if (mounted) setState(() => _heatLoad = item);
          break;
        }
      }
    } catch (_) {}
  }

  Future<void> _exportWorkOrderPdf() async {
    final segId = widget.segment.backendId;
    if (segId == null || segId <= 0 || _exportingWorkOrderPdf) return;
    setState(() => _exportingWorkOrderPdf = true);
    try {
      final bytes = await ref
          .read(heatingNetworkServiceProvider)
          .downloadSegmentWorkOrderPdfBytes(segId);
      await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: 'work_order_segment_$segId.pdf',
        mimeType: 'application/pdf',
        subject: 'Наряд-допуск участка #$segId',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('PDF наряд-допуск готов')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка выгрузки PDF наряда: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingWorkOrderPdf = false);
    }
  }

  Future<void> _showCrossingDialog({CrossingItem? existing, int? editIndex}) async {
    CrossingUtilityType utilityType = existing?.utilityType ?? CrossingUtilityType.powerCable;
    String voltText = existing?.voltageOrDn ?? '';
    String noteText = existing?.note ?? '';

    final saved = await showDialog<CrossingItem>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDlgState) {
            return AlertDialog(
              title: Text(existing == null ? 'Добавить пересечение' : 'Редактировать пересечение'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Тип пересекаемой коммуникации',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: CrossingUtilityType.values.map((u) {
                        return ChoiceChip(
                          key: ValueKey('crossing_type_${u.wire}'),
                          label: Text(u.title, style: const TextStyle(fontSize: 12)),
                          selected: utilityType == u,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setDlgState(() => utilityType = u),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      key: const ValueKey('crossing_voltage_input'),
                      initialValue: voltText,
                      onChanged: (v) => voltText = v,
                      decoration: const InputDecoration(
                        labelText: 'Напряжение / давление / Ду',
                        hintText: 'Напр. 10 кВ, среднее давление, Ду200',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      key: const ValueKey('crossing_note_input'),
                      initialValue: noteText,
                      onChanged: (v) => noteText = v,
                      decoration: const InputDecoration(
                        labelText: 'Примечание для бригады раскопок',
                        hintText: 'Напр. вызов представителя энергосетей',
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  key: const ValueKey('crossing_save_btn'),
                  onPressed: () {
                    Navigator.pop(
                      ctx,
                      CrossingItem(
                        utilityType: utilityType,
                        voltageOrDn: voltText.trim().isEmpty ? null : voltText.trim(),
                        note: noteText.trim().isEmpty ? null : noteText.trim(),
                      ),
                    );
                  },
                  child: Text(existing == null ? 'Добавить' : 'Сохранить'),
                ),
              ],
            );
          },
        );
      },
    );

    if (saved != null && mounted) {
      setState(() {
        if (editIndex != null && editIndex >= 0 && editIndex < _crossings.length) {
          _crossings[editIndex] = saved;
        } else {
          _crossings.add(saved);
        }
      });
    }
  }

  Future<void> _showAddInspectionDialog() async {
    final nominalWall = double.tryParse(_wallCtrl.text.replaceAll(',', '.').trim());
    final createdDraft = await showDialog<PipeInspectionModel>(
      context: context,
      builder: (_) => _AddInspectionDialog(
        localUuid: _uuid.v4(),
        pipeSegmentId: widget.segment.backendId,
        pipeSegmentLocalUuid: widget.segment.localUuid,
        nominalWallMm: nominalWall,
      ),
    );

    if (createdDraft == null || !mounted) return;
    setState(() => _savingInspection = true);
    try {
      final segId = widget.segment.backendId;
      bool isOffline = false;
      try {
        isOffline = ref.read(isOfflineProvider);
      } catch (_) {
        isOffline = true;
      }

      if (!isOffline && segId != null && segId > 0) {
        try {
          final created = await ref.read(heatingNetworkServiceProvider).createSegmentInspection(
                segId,
                createdDraft,
                segmentLocalUuid: widget.segment.localUuid,
              );
          if (mounted) {
            setState(() => _inspections = [created, ..._inspections]);
          }
          return;
        } catch (_) {
          // Сетевой сбой в момент отправки — сохраняем офлайн в очередь синхронизации
        }
      }
      await ref.read(syncRepositoryProvider).savePipeInspectionOffline(createdDraft);
      if (mounted) {
        setState(() => _inspections = [createdDraft, ..._inspections]);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Проверка сохранена локально и добавлена в очередь синхронизации')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка сохранения проверки: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _savingInspection = false);
    }
  }

  Future<void> _deleteInspection(PipeInspectionModel item) async {
    final segId = widget.segment.backendId;
    try {
      if (segId != null && segId > 0 && item.backendId != null && item.backendId! > 0) {
        await ref
            .read(heatingNetworkServiceProvider)
            .deleteSegmentInspection(segId, item.backendId!);
      } else {
        await ref.read(syncRepositoryProvider).deletePipeInspectionByLocalUuid(item.localUuid);
      }
      if (mounted) {
        setState(() {
          _inspections = _inspections.where((e) => e.localUuid != item.localUuid).toList();
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить проверку: $e')),
        );
      }
    }
  }

  Future<void> _loadPhotos() async {
    final segId = widget.segment.backendId;
    if (segId == null || segId <= 0) return;
    setState(() => _loadingPhotos = true);
    try {
      final list = await ref.read(heatingNetworkServiceProvider).listSegmentPhotos(segId);
      if (mounted) setState(() => _photos = list);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingPhotos = false);
    }
  }

  Future<void> _loadIncidentsHistory() async {
    final segId = widget.segment.backendId;
    if (segId == null || segId <= 0 || _loadingIncidents) return;
    setState(() => _loadingIncidents = true);
    try {
      final res = await ref.read(heatingNetworkServiceProvider).getSegmentIncidentsHistory(segId);
      if (mounted) setState(() => _incidentsHistory = res.items);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingIncidents = false);
    }
  }

  Future<void> _pickAndUploadPhoto() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.gallery, imageQuality: 85);
    if (picked == null || !mounted) return;

    final bytes = await picked.readAsBytes();
    if (!mounted) return;
    setState(() => _uploadingPhoto = true);
    try {
      final isOffline = ref.read(isOfflineProvider);
      final segId = widget.segment.backendId;
      if (!isOffline && segId != null && segId > 0) {
        final uploaded = await ref.read(heatingNetworkServiceProvider).uploadSegmentPhotoBytes(
              segmentId: segId,
              bytes: bytes,
              filename: picked.name.isNotEmpty ? picked.name : 'shurf.jpg',
            );
        if (mounted) {
          setState(() => _photos = [uploaded, ..._photos]);
        }
      } else {
        await ref.read(syncRepositoryProvider).queueNetworkPhotoUpload(
              targetType: 'pipe_segment',
              targetLocalUuid: widget.segment.localUuid,
              targetBackendId: segId,
              bytes: bytes,
              fileName: picked.name.isNotEmpty ? picked.name : 'shurf.jpg',
            );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Фото добавлено в очередь синхронизации (загрузится после получения ID участка)'),
            ),
          );
        }
      }
    } finally {
      if (mounted) setState(() => _uploadingPhoto = false);
    }
  }

  void _applyPreviousTemplate(bool enabled) {
    final tpl = widget.previousTemplate;
    if (tpl == null) return;
    HapticFeedback.selectionClick();
    setState(() {
      _copiedFromPrevious = enabled;
      if (enabled) {
        _role = tpl.networkRole;
        _contour = tpl.contour;
        _pipeCount = tpl.pipeCount;
        _dnSupply = tpl.dnSupplyMm;
        _dnReturn = tpl.dnReturnMm;
        _separateReturnDn = tpl.dnReturnMm != null && tpl.dnReturnMm != tpl.dnSupplyMm;
        _dhwDnSupply = tpl.dhwDnSupplyMm;
        _dhwDnReturn = tpl.dhwDnReturnMm;
        _dhwMaterial = tpl.dhwMaterial;
        _dhwInsulation = tpl.dhwInsulationType;
        _material = tpl.material;
        _insulation = tpl.insulationType;
        _layingMethod = tpl.layingMethod;
        _hasOdk = tpl.hasOdk;
        _surfaceType = tpl.surfaceType;
        _pressureClass = tpl.pressureClass;
        _tempSchedule = tpl.tempSchedule;
        _ownerBalance = tpl.ownerBalance;
        if (tpl.installYear != null) _installYearCtrl.text = '${tpl.installYear}';
      }
    });
  }

  PipeSegmentModel _buildResultModel() {
    final manualLen = double.tryParse(_manualLenCtrl.text.replaceAll(',', '.').trim());
    final installY = int.tryParse(_installYearCtrl.text.trim());
    final overhaulY = int.tryParse(_overhaulYearCtrl.text.trim());
    final wallMm = double.tryParse(_wallCtrl.text.replaceAll(',', '.').trim());
    final depthM = double.tryParse(_depthCtrl.text.replaceAll(',', '.').trim());
    final casingLen = _hasCasing
        ? double.tryParse(_casingLenCtrl.text.replaceAll(',', '.').trim())
        : null;
    final casingDn = _hasCasing ? int.tryParse(_casingDnCtrl.text.trim()) : null;
    final dnRet = _separateReturnDn ? _dnReturn : _dnSupply;
    final isDraft = _dnSupply == null || _material == null || _insulation == null;

    return widget.segment.copyWith(
      name: _nameCtrl.text.trim().isEmpty ? widget.segment.name : _nameCtrl.text.trim(),
      manualLengthM: manualLen,
      clearManualLength: manualLen == null,
      networkRole: _role,
      contour: _contour,
      pipeCount: _pipeCount,
      dnSupplyMm: _dnSupply,
      dnReturnMm: dnRet,
      clearDnReturn: dnRet == null,
      dhwDnSupplyMm: _contour == PipeContour.combined ? _dhwDnSupply : null,
      dhwDnReturnMm: _contour == PipeContour.combined ? (_dhwDnReturn ?? _dhwDnSupply) : null,
      dhwMaterial: _contour == PipeContour.combined ? _dhwMaterial : null,
      dhwInsulationType: _contour == PipeContour.combined ? _dhwInsulation : null,
      clearDhwSpecs: _contour != PipeContour.combined,
      wallThicknessMm: wallMm,
      material: _material,
      insulationType: _insulation,
      layingMethod: _layingMethod,
      hasOdk: _hasOdk,
      depthM: depthM,
      surfaceType: _surfaceType,
      installYear: installY,
      overhaulYear: overhaulY,
      conditionStatus: _condition,
      wearPercent: _hasWear ? _wearPercent : null,
      pressureClass: _pressureClass,
      tempSchedule: _tempSchedule,
      ownerBalance: _ownerBalance,
      hasCasing: _hasCasing,
      casingLengthM: casingLen,
      casingDiameterMm: casingDn,
      casingMaterial: _hasCasing ? _casingMaterial : null,
      clearCasingSpecs: !_hasCasing,
      crossings: _crossings,
      isDraft: isDraft,
      notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
    );
  }

  void _submit({required bool continueFromEnd}) {
    if (_conflictCtrl != null && !_conflictCtrl!.canSave) return;
    HapticFeedback.selectionClick();
    Navigator.pop(
      context,
      PipeSegmentSheetResult(
        savedSegment: _buildResultModel(),
        continueFromEnd: continueFromEnd,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final previewModel = _buildResultModel();
    final previewColor = resolveNormalPipeColor(previewModel, NetworkColorMode.material);
    final effLen = previewModel.effectiveLengthM;
    final singlePipeLen = previewModel.singlePipeLengthM;
    final age = previewModel.ageYears();
    final readOnly = !widget.canWrite;

    return DraggableScrollableSheet(
      initialChildSize: 0.72,
      minChildSize: 0.42,
      maxChildSize: 0.94,
      expand: false,
      builder: (context, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          ),
          child: Column(
            children: [
              // Хендл шторки
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 6),
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // Заголовок + цветной превью-индикатор трубы + длина
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Container(
                      width: 26,
                      height: strokeWidthForDn(_dnSupply) + 2,
                      decoration: BoxDecoration(
                        color: previewColor,
                        borderRadius: BorderRadius.circular(4),
                        border: _layingMethod == LayingMethod.channel
                            ? Border.all(color: HeatingNetworkPalette.channelBorder, width: 1.5)
                            : null,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.isNewSegment
                                ? 'Новый участок теплотрассы'
                                : (widget.segment.name?.isNotEmpty == true
                                    ? widget.segment.name!
                                    : 'Участок теплотрассы'),
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            'Трасса: ${effLen.toStringAsFixed(1)} м • $_pipeCount-тр: ${singlePipeLen.toStringAsFixed(1)} м'
                            '${age != null ? ' • Возраст: $age л.' : ''}',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    if (widget.segment.isPendingSync)
                      const Chip(
                        label: Text('Офлайн', style: TextStyle(fontSize: 11)),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
              ),

              const SizedBox(height: 8),

              // Прокручиваемое тело карточки
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  children: [
                    if (_conflictCtrl != null)
                      LiveConflictBanner(
                        controller: _conflictCtrl!,
                        entityLabel: 'Участок теплотрассы',
                        onCloseDeleted: () => Navigator.pop(context),
                      ),

                    // Аварийность за 3 года + активные хомуты ОЗП + футляр + опасные пересечения + наряд PDF + кнопка создания инцидента
                    if (_hasCasing ||
                        _crossings.any((c) => c.utilityType.isHighRisk) ||
                        widget.segment.incidentsCount3y > 0 ||
                        widget.activeTemporaryRepairsCount > 0 ||
                        (!widget.isNewSegment &&
                            widget.segment.backendId != null &&
                            widget.segment.backendId! > 0) ||
                        widget.onCreateIncidentHere != null) ...[
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (_hasCasing)
                            Chip(
                              key: const ValueKey('segment_sheet_casing_badge'),
                              avatar: const Icon(
                                Icons.shield_outlined,
                                size: 15,
                                color: HeatingNetworkPalette.steelPpm,
                              ),
                              backgroundColor:
                                  HeatingNetworkPalette.steelPpm.withValues(alpha: 0.14),
                              side: BorderSide(
                                color: HeatingNetworkPalette.steelPpm.withValues(alpha: 0.55),
                              ),
                              label: Text(
                                _casingMaterial != null
                                    ? 'В футляре (${_casingMaterial!.title})'
                                    : 'В футляре',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  color: HeatingNetworkPalette.steelPpm,
                                ),
                              ),
                            ),
                          if (_crossings.any((c) => c.utilityType.isHighRisk))
                            Chip(
                              key: const ValueKey('segment_sheet_crossing_warning'),
                              avatar: const Icon(
                                Icons.electric_bolt_rounded,
                                size: 15,
                                color: HeatingNetworkPalette.temporaryRepairClamp,
                              ),
                              backgroundColor: HeatingNetworkPalette.temporaryRepairClamp
                                  .withValues(alpha: 0.15),
                              side: BorderSide(
                                color: HeatingNetworkPalette.temporaryRepairClamp
                                    .withValues(alpha: 0.58),
                              ),
                              label: Text(
                                'Опасные пересечения (${_crossings.where((c) => c.utilityType.isHighRisk).map((c) => c.utilityType.title).toSet().join(', ')})',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  color: Color(0xFFB45309),
                                ),
                              ),
                            ),
                          if (widget.activeTemporaryRepairsCount > 0)
                            Chip(
                              key: const ValueKey('segment_sheet_clamps_badge'),
                              avatar: const Icon(
                                Icons.build_rounded,
                                size: 15,
                                color: HeatingNetworkPalette.temporaryRepairClamp,
                              ),
                              backgroundColor: HeatingNetworkPalette.temporaryRepairClamp
                                  .withValues(alpha: 0.14),
                              side: BorderSide(
                                color: HeatingNetworkPalette.temporaryRepairClamp
                                    .withValues(alpha: 0.55),
                              ),
                              label: Text(
                                'Активных хомутов (ОЗП): ${widget.activeTemporaryRepairsCount}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  color: Color(0xFFB45309),
                                ),
                              ),
                            ),
                          if (widget.segment.incidentsCount3y > 0)
                            ActionChip(
                              avatar: Icon(
                                Icons.warning_amber_rounded,
                                size: 16,
                                color: widget.segment.incidentsCount3y >= 2
                                    ? HeatingNetworkPalette.ageDilapidated
                                    : HeatingNetworkPalette.ageOld,
                              ),
                              backgroundColor: widget.segment.incidentsCount3y >= 2
                                  ? HeatingNetworkPalette.ageDilapidated.withValues(alpha: 0.14)
                                  : HeatingNetworkPalette.ageOld.withValues(alpha: 0.12),
                              side: BorderSide(
                                color: widget.segment.incidentsCount3y >= 2
                                    ? HeatingNetworkPalette.ageDilapidated.withValues(alpha: 0.55)
                                    : HeatingNetworkPalette.ageOld.withValues(alpha: 0.45),
                              ),
                              label: Text(
                                widget.segment.incidentsCount3y >= 2
                                    ? 'Порывов за 3 года: ${widget.segment.incidentsCount3y} • Кандидат на перекладку'
                                    : 'Порывов за 3 года: ${widget.segment.incidentsCount3y}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  color: widget.segment.incidentsCount3y >= 2
                                      ? HeatingNetworkPalette.ageDilapidated
                                      : HeatingNetworkPalette.ageOld,
                                ),
                              ),
                              onPressed: _loadIncidentsHistory,
                            ),
                          if (!widget.isNewSegment &&
                              widget.segment.backendId != null &&
                              widget.segment.backendId! > 0)
                            ActionChip(
                              key: const ValueKey('segment_work_order_pdf_btn'),
                              avatar: _exportingWorkOrderPdf
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(
                                      Icons.picture_as_pdf_rounded,
                                      size: 16,
                                      color: HeatingNetworkPalette.steelPpm,
                                    ),
                              label: const Text(
                                'Наряд-допуск (PDF)',
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                              onPressed: _exportingWorkOrderPdf ? null : _exportWorkOrderPdf,
                            ),
                          if (widget.onCreateIncidentHere != null)
                            ActionChip(
                              avatar: const Icon(
                                Icons.bolt_rounded,
                                size: 16,
                                color: HeatingNetworkPalette.emergencyFull,
                              ),
                              label: const Text(
                                'Создать инцидент здесь',
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                              onPressed: () {
                                Navigator.pop(context);
                                widget.onCreateIncidentHere!();
                              },
                            ),
                        ],
                      ),
                      if (_incidentsHistory.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(top: 6),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: _incidentsHistory.take(5).map((inc) {
                              final isActiveClamp = inc['is_temporary_repair'] == true &&
                                  (inc['temporary_repair_resolved_at'] == null ||
                                      inc['temporary_repair_resolved_at'].toString().isEmpty);
                              final clampTag = isActiveClamp
                                  ? ' [Хомут: ${TemporaryRepairType.fromWire(inc['temporary_repair_type']?.toString()).title}]'
                                  : '';
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: Text(
                                  '• #${inc['id']} ${inc['title']} (${inc['status']})$clampTag',
                                  style: theme.textTheme.bodySmall,
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      const SizedBox(height: 8),
                    ],

                    // ─── ТЕПЛОВАЯ НАГРУЗКА И ПРОПУСКНАЯ СПОСОБНОСТЬ (Гкал/ч) ───
                    if (_heatLoad != null) ...[
                      Builder(
                        builder: (_) {
                          final hl = _heatLoad!;
                          final accent = hl.isBottleneck
                              ? HeatingNetworkPalette.ageDilapidated
                              : HeatingNetworkPalette.steelPpuPe;
                          return Container(
                            key: const ValueKey('segment_heat_load_card'),
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: accent.withValues(alpha: 0.45)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(Icons.whatshot_rounded, size: 16, color: accent),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Тепловая нагрузка участка: ${hl.totalLoadGcalH.toStringAsFixed(3)} Гкал/ч',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          color: accent,
                                        ),
                                      ),
                                    ),
                                    if (hl.loadRatioPercent != null)
                                      Text(
                                        '${hl.loadRatioPercent!.toStringAsFixed(0)}%',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w800,
                                          color: accent,
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Отопление: ${hl.heatingLoadGcalH.toStringAsFixed(3)} • ГВС: ${hl.dhwLoadGcalH.toStringAsFixed(3)} Гкал/ч'
                                  '${hl.maxCapacityGcalH != null ? ' • Макс. для Ду${hl.dnSupplyMm ?? '?'} (${hl.tempSchedule ?? '95/70'}): ${hl.maxCapacityGcalH!.toStringAsFixed(2)} Гкал/ч' : ''}'
                                  ' • Домов ниже: ${hl.downstreamHousesCount}',
                                  style: theme.textTheme.bodySmall,
                                ),
                                if (hl.isBottleneck) ...[
                                  const SizedBox(height: 4),
                                  Container(
                                    key: const ValueKey('segment_bottleneck_badge'),
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: accent.withValues(alpha: 0.18),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      'Гидравлическое узкое место: нагрузка превышает пропускную способность Ду${hl.dnSupplyMm ?? '?'}',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: accent,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
                    ],

                    // Инструменты геометрии существующего участка
                    if (widget.canWrite && !widget.isNewSegment) ...[
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          if (widget.onEditVertices != null)
                            OutlinedButton.icon(
                              onPressed: () {
                                Navigator.pop(context);
                                widget.onEditVertices!();
                              },
                              icon: const Icon(Icons.edit_location_alt_outlined, size: 16),
                              label: const Text('Правка углов'),
                            ),
                          if (widget.onStartScissors != null)
                            OutlinedButton.icon(
                              onPressed: () {
                                Navigator.pop(context);
                                widget.onStartScissors!();
                              },
                              icon: const Icon(Icons.content_cut_rounded, size: 16),
                              label: const Text('Ножницы (Разрез)'),
                            ),
                          if (widget.onDelete != null)
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: HeatingNetworkPalette.emergencyFull,
                              ),
                              onPressed: () {
                                Navigator.pop(context);
                                widget.onDelete!();
                              },
                              icon: const Icon(Icons.delete_outline_rounded, size: 16),
                              label: const Text('Удалить'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                    ],

                    // Переключатель «Заполнить как предыдущий участок» (ускорение рисования цепи!)
                    if (widget.canWrite && widget.previousTemplate != null) ...[
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: _copiedFromPrevious,
                        title: const Text(
                          'Заполнить как предыдущий участок',
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          widget.previousTemplate!.shortMapLabel,
                          style: theme.textTheme.bodySmall,
                        ),
                        onChanged: _applyPreviousTemplate,
                      ),
                      const Divider(height: 14),
                    ],

                    // Название участка
                    TextField(
                      controller: _nameCtrl,
                      readOnly: readOnly,
                      decoration: const InputDecoration(
                        labelText: 'Обозначение участка (напр. ТК-1 → ТК-2)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // ─── БАЗОВЫЕ СВОЙСТВА (5–6 кликов чипами) ───
                    _SectionTitle('Категория (роль сети)'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: NetworkRole.values.map((r) {
                        return ChoiceChip(
                          label: Text(r.title),
                          selected: _role == r,
                          onSelected: readOnly ? null : (_) => setState(() => _role = r),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),

                    _SectionTitle('Контур теплосети'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: PipeContour.values.map((c) {
                        return ChoiceChip(
                          key: ValueKey('segment_contour_${c.wire}'),
                          label: Text(c.title),
                          selected: _contour == c,
                          visualDensity: VisualDensity.compact,
                          onSelected: readOnly
                              ? null
                              : (_) => setState(() {
                                    _contour = c;
                                    if (c == PipeContour.combined && _pipeCount < 4) {
                                      _pipeCount = 4;
                                    } else if (c != PipeContour.combined && _pipeCount == 4) {
                                      _pipeCount = 2;
                                    }
                                  }),
                        );
                      }).toList(),
                    ),
                    if (_contour == PipeContour.combined) ...[
                      const SizedBox(height: 10),
                      Container(
                        key: const ValueKey('segment_dhw_specs_box'),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: HeatingNetworkPalette.steelPpuOc.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: HeatingNetworkPalette.steelPpuOc.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const _SectionTitle('Параметры труб ГВС (в 4-трубном коридоре)'),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: const [32, 40, 50, 65, 80, 100, 125, 150, 200].map((dn) {
                                return ChoiceChip(
                                  label: Text('ГВС Ду$dn'),
                                  selected: _dhwDnSupply == dn,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: readOnly
                                      ? null
                                      : (_) => setState(() {
                                            _dhwDnSupply = dn;
                                            _dhwDnReturn = dn;
                                          }),
                                );
                              }).toList(),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: PipeMaterial.values.map((m) {
                                return ChoiceChip(
                                  label: Text(m.shortTitle),
                                  selected: _dhwMaterial == m,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: readOnly
                                      ? null
                                      : (_) => setState(() => _dhwMaterial = m),
                                );
                              }).toList(),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: InsulationType.values.map((ins) {
                                return ChoiceChip(
                                  label: Text(ins.shortTitle),
                                  selected: _dhwInsulation == ins,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: readOnly
                                      ? null
                                      : (_) => setState(() => _dhwInsulation = ins),
                                );
                              }).toList(),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),

                    _SectionTitle('Диаметр условный — Ду подачи (мм)'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: kQuickDnMm.map((dn) {
                        return ChoiceChip(
                          label: Text('Ду$dn'),
                          selected: _dnSupply == dn,
                          visualDensity: VisualDensity.compact,
                          onSelected: readOnly
                              ? null
                              : (_) => setState(() {
                                    _dnSupply = dn;
                                    if (!_separateReturnDn) _dnReturn = dn;
                                  }),
                        );
                      }).toList(),
                    ),
                    if (!readOnly)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: _separateReturnDn,
                        title: const Text(
                          'Указать диаметр обратки отдельно',
                          style: TextStyle(fontSize: 12.5),
                        ),
                        onChanged: (v) => setState(() => _separateReturnDn = v ?? false),
                      ),
                    if (_separateReturnDn) ...[
                      _SectionTitle('Ду обратки (мм)'),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: kQuickDnMm.map((dn) {
                          return ChoiceChip(
                            label: Text('Ду$dn'),
                            selected: _dnReturn == dn,
                            visualDensity: VisualDensity.compact,
                            onSelected: readOnly ? null : (_) => setState(() => _dnReturn = dn),
                          );
                        }).toList(),
                      ),
                    ],
                    const SizedBox(height: 10),

                    _SectionTitle('Материал трубы'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: PipeMaterial.values.map((m) {
                        return ChoiceChip(
                          label: Text(m.shortTitle),
                          selected: _material == m,
                          onSelected: readOnly ? null : (_) => setState(() => _material = m),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),

                    _SectionTitle('Тип изоляции (цвет на карте)'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: InsulationType.values.map((ins) {
                        final swatch = resolveNormalPipeColor(
                          previewModel.copyWith(insulationType: ins, isDraft: false),
                          NetworkColorMode.material,
                        );
                        return ChoiceChip(
                          avatar: Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(color: swatch, shape: BoxShape.circle),
                          ),
                          label: Text(ins.shortTitle),
                          selected: _insulation == ins,
                          onSelected: readOnly ? null : (_) => setState(() => _insulation = ins),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),

                    _SectionTitle('Способ прокладки (паттерн линии)'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: LayingMethod.values.map((m) {
                        return ChoiceChip(
                          label: Text(m.shortTitle),
                          selected: _layingMethod == m,
                          onSelected: readOnly ? null : (_) => setState(() => _layingMethod = m),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),

                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _SectionTitle('Трубность'),
                              Wrap(
                                spacing: 6,
                                children: kAllowedPipeCounts.map((cnt) {
                                  return ChoiceChip(
                                    label: Text('$cnt-тр'),
                                    selected: _pipeCount == cnt,
                                    visualDensity: VisualDensity.compact,
                                    onSelected: readOnly
                                        ? null
                                        : (_) => setState(() => _pipeCount = cnt),
                                  );
                                }).toList(),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 120,
                          child: TextField(
                            controller: _installYearCtrl,
                            readOnly: readOnly,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Год прокладки',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 14),

                    // ─── ФУТЛЯР (ГИЛЬЗА) И ОПАСНЫЕ ПЕРЕСЕЧЕНИЯ (РАСКОПКИ) ───
                    Container(
                      key: const ValueKey('segment_crossings_section'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.28),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SwitchListTile(
                            key: const ValueKey('segment_casing_switch'),
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            value: _hasCasing,
                            title: const Text(
                              'Участок проложен в футляре (гильза под дорогой)',
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                            ),
                            onChanged: readOnly
                                ? null
                                : (v) => setState(() => _hasCasing = v),
                          ),
                          if (_hasCasing) ...[
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    key: const ValueKey('segment_casing_length_field'),
                                    controller: _casingLenCtrl,
                                    readOnly: readOnly,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(decimal: true),
                                    decoration: const InputDecoration(
                                      labelText: 'Длина футляра (м)',
                                      hintText: '12.0',
                                      isDense: true,
                                      border: OutlineInputBorder(),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    key: const ValueKey('segment_casing_dn_field'),
                                    controller: _casingDnCtrl,
                                    readOnly: readOnly,
                                    keyboardType: TextInputType.number,
                                    decoration: const InputDecoration(
                                      labelText: 'Ду футляра (мм)',
                                      hintText: '400',
                                      isDense: true,
                                      border: OutlineInputBorder(),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            const _SectionTitle('Материал футляра'),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: CasingMaterial.values.map((m) {
                                return ChoiceChip(
                                  key: ValueKey('casing_material_${m.wire}'),
                                  label: Text(m.title),
                                  selected: _casingMaterial == m,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: readOnly
                                      ? null
                                      : (_) => setState(() => _casingMaterial = m),
                                );
                              }).toList(),
                            ),
                          ],
                          const Divider(height: 18),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  'Пересечения коммуникаций (${_crossings.length})',
                                  style: theme.textTheme.labelLarge
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ),
                              if (widget.canWrite)
                                TextButton.icon(
                                  key: const ValueKey('add_crossing_btn'),
                                  onPressed: () => _showCrossingDialog(),
                                  icon: const Icon(Icons.add_rounded, size: 17),
                                  label: const Text('Пересечение'),
                                ),
                            ],
                          ),
                          if (_crossings.isEmpty)
                            Text(
                              'Опасные пересечения (газ, кабели, водопровод) не указаны',
                              style: theme.textTheme.bodySmall,
                            )
                          else
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: _crossings.asMap().entries.map((entry) {
                                final idx = entry.key;
                                final item = entry.value;
                                final isHigh = item.utilityType.isHighRisk;
                                final accent = isHigh
                                    ? HeatingNetworkPalette.temporaryRepairClamp
                                    : HeatingNetworkPalette.steelPpuPe;
                                final label = [
                                  item.utilityType.title,
                                  if (item.voltageOrDn != null && item.voltageOrDn!.isNotEmpty)
                                    item.voltageOrDn!,
                                  if (item.note != null && item.note!.isNotEmpty) item.note!,
                                ].join(' • ');
                                return InputChip(
                                  avatar: Icon(
                                    isHigh
                                        ? Icons.warning_amber_rounded
                                        : Icons.swap_horiz_rounded,
                                    size: 16,
                                    color: accent,
                                  ),
                                  backgroundColor: accent.withValues(alpha: 0.13),
                                  side: BorderSide(color: accent.withValues(alpha: 0.5)),
                                  label: Text(label, style: const TextStyle(fontSize: 12)),
                                  onPressed: widget.canWrite
                                      ? () => _showCrossingDialog(existing: item, editIndex: idx)
                                      : null,
                                  onDeleted: widget.canWrite
                                      ? () => setState(() => _crossings.removeAt(idx))
                                      : null,
                                );
                              }).toList(),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // ─── РАСШИРЕННЫЙ ПАСПОРТ (раскрываемый) ───
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      initiallyExpanded: _expandedPassport,
                      onExpansionChanged: (v) => setState(() => _expandedPassport = v),
                      title: const Text(
                        'Расширенный паспорт, раскопки, баланс и фото',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                      ),
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _manualLenCtrl,
                                readOnly: readOnly,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(
                                  labelText: 'Длина по паспорту (м)',
                                  hintText: widget.segment.calculatedLengthM.toStringAsFixed(1),
                                  isDense: true,
                                  border: const OutlineInputBorder(),
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _overhaulYearCtrl,
                                readOnly: readOnly,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Год капремонта',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),

                        _SectionTitle('Техническое состояние'),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: SegmentCondition.values.map((c) {
                            return ChoiceChip(
                              label: Text(c.title),
                              selected: _condition == c,
                              visualDensity: VisualDensity.compact,
                              onSelected: readOnly ? null : (_) => setState(() => _condition = c),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 8),

                        Row(
                          children: [
                            Text(
                              'Износ: ${_hasWear ? '$_wearPercent%' : 'не задан'}',
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                            ),
                            Expanded(
                              child: Slider(
                                value: _wearPercent.toDouble(),
                                min: 0,
                                max: 100,
                                divisions: 20,
                                onChanged: readOnly
                                    ? null
                                    : (v) => setState(() {
                                          _hasWear = true;
                                          _wearPercent = v.round();
                                        }),
                              ),
                            ),
                          ],
                        ),

                        _SectionTitle('Система ОДК (контроль увлажнения ППУ)'),
                        Wrap(
                          spacing: 6,
                          children: OdkStatus.values.map((o) {
                            return ChoiceChip(
                              label: Text(o.title),
                              selected: _hasOdk == o,
                              visualDensity: VisualDensity.compact,
                              onSelected: readOnly ? null : (_) => setState(() => _hasOdk = o),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 10),

                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _wallCtrl,
                                readOnly: readOnly,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(
                                  labelText: 'Толщина стенки (мм)',
                                  hintText: '4.5',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _depthCtrl,
                                readOnly: readOnly,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(
                                  labelText: 'Глубина залегания (м)',
                                  hintText: '1.8',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),

                        _SectionTitle('Класс давления (ГОСТ 30732-2020)'),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: PressureClass.values.map((p) {
                            return ChoiceChip(
                              label: Text(p.title),
                              selected: _pressureClass == p,
                              visualDensity: VisualDensity.compact,
                              onSelected:
                                  readOnly ? null : (_) => setState(() => _pressureClass = p),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 10),

                        _SectionTitle('Температурный график'),
                        Wrap(
                          spacing: 6,
                          children: TempSchedule.values.map((t) {
                            return ChoiceChip(
                              label: Text(t.title),
                              selected: _tempSchedule == t,
                              visualDensity: VisualDensity.compact,
                              onSelected:
                                  readOnly ? null : (_) => setState(() => _tempSchedule = t),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 10),

                        _SectionTitle('Покрытие (для ордера на раскопки)'),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: SurfaceType.values.map((s) {
                            return ChoiceChip(
                              label: Text(s.title),
                              selected: _surfaceType == s,
                              visualDensity: VisualDensity.compact,
                              onSelected: readOnly ? null : (_) => setState(() => _surfaceType = s),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 10),

                        _SectionTitle('Балансовая принадлежность'),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: OwnerBalance.values.map((b) {
                            return ChoiceChip(
                              label: Text(b.title),
                              selected: _ownerBalance == b,
                              visualDensity: VisualDensity.compact,
                              onSelected:
                                  readOnly ? null : (_) => setState(() => _ownerBalance = b),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 10),

                        TextField(
                          controller: _notesCtrl,
                          readOnly: readOnly,
                          maxLines: 3,
                          decoration: const InputDecoration(
                            labelText: 'Примечания / история вскрытий',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),

                        // Фото шурфов и маркировки
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _SectionTitle('Фото шурфов и вскрытий (${_photos.length})'),
                            if (widget.canWrite)
                              TextButton.icon(
                                onPressed: _uploadingPhoto ? null : _pickAndUploadPhoto,
                                icon: _uploadingPhoto
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.add_a_photo_outlined, size: 16),
                                label: const Text('Добавить фото'),
                              ),
                          ],
                        ),
                        if (_loadingPhotos)
                          const Padding(
                            padding: EdgeInsets.all(8),
                            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                          )
                        else if (_photos.isNotEmpty)
                          SizedBox(
                            height: 86,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: _photos.length,
                              separatorBuilder: (_, _) => const SizedBox(width: 8),
                              itemBuilder: (ctx, i) {
                                final ph = _photos[i];
                                return ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: Image.network(
                                    ph.thumbnailUrl ?? ph.url,
                                    width: 86,
                                    height: 86,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => Container(
                                      width: 86,
                                      height: 86,
                                      color: Colors.grey.shade300,
                                      child: const Icon(Icons.broken_image_outlined),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // ─── ОПРЕССОВКИ И ШУРФОВКИ (ЖУРНАЛ ПРОВЕРОК) ───
                    Container(
                      key: const ValueKey('segment_inspections_section'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.28),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  'Опрессовки и шурфовки (${_inspections.length})',
                                  style: theme.textTheme.labelLarge
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ),
                              if (widget.canWrite)
                                TextButton.icon(
                                  key: const ValueKey('add_inspection_btn'),
                                  onPressed: _savingInspection ? null : _showAddInspectionDialog,
                                  icon: _savingInspection
                                      ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        )
                                      : const Icon(Icons.add_task_rounded, size: 17),
                                  label: const Text('+ Добавить проверку'),
                                ),
                            ],
                          ),
                          if (_loadingInspections)
                            const Padding(
                              padding: EdgeInsets.all(8),
                              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                            )
                          else if (_inspections.isEmpty)
                            Text(
                              'Записей опрессовок и шурфовок пока нет',
                              style: theme.textTheme.bodySmall,
                            )
                          else
                            ..._inspections.map((insp) {
                              final nominalWall =
                                  double.tryParse(_wallCtrl.text.replaceAll(',', '.').trim());
                              final wallPct = insp.effectiveResidualWallPercent(nominalWall);
                              final resultColor = switch (insp.result) {
                                PipeInspectionResult.passed => HeatingNetworkPalette.ageNew,
                                PipeInspectionResult.leaks =>
                                  HeatingNetworkPalette.temporaryRepairClamp,
                                PipeInspectionResult.burst => HeatingNetworkPalette.ageDilapidated,
                              };
                              final detailParts = <String>[];
                              if (insp.testPressureMpa != null) {
                                detailParts.add(
                                  'Давление: ${insp.testPressureMpa!.toStringAsFixed(2)} МПа',
                                );
                              }
                              if (insp.residualWallMm != null) {
                                final wallStr = wallPct != null
                                    ? 'Стенка: ${insp.residualWallMm!.toStringAsFixed(1)} мм (${wallPct.toStringAsFixed(1)}%)'
                                    : 'Стенка: ${insp.residualWallMm!.toStringAsFixed(1)} мм';
                                detailParts.add(wallStr);
                              }
                              if (insp.corrosionState != null) {
                                detailParts.add('Коррозия: ${insp.corrosionState!.title}');
                              }
                              if (insp.insulationState != null &&
                                  insp.insulationState!.isNotEmpty) {
                                detailParts.add('Изоляция: ${insp.insulationState}');
                              }
                              if (insp.notes != null && insp.notes!.isNotEmpty) {
                                detailParts.add(insp.notes!);
                              }

                              return Card(
                                margin: const EdgeInsets.only(top: 6),
                                child: ListTile(
                                  dense: true,
                                  leading: Icon(
                                    insp.inspectionType == PipeInspectionType.pressureTest
                                        ? Icons.speed_rounded
                                        : Icons.construction_rounded,
                                    color: resultColor,
                                  ),
                                  title: Wrap(
                                    spacing: 6,
                                    runSpacing: 2,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        '${insp.inspectionType.title} • ${insp.inspectedAt}',
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: resultColor.withValues(alpha: 0.14),
                                          borderRadius: BorderRadius.circular(6),
                                          border: Border.all(
                                            color: resultColor.withValues(alpha: 0.55),
                                          ),
                                        ),
                                        child: Text(
                                          insp.result.title,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: resultColor,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  subtitle: detailParts.isNotEmpty
                                      ? Padding(
                                          padding: const EdgeInsets.only(top: 3),
                                          child: Text(
                                            detailParts.join(' • '),
                                            style: const TextStyle(fontSize: 11.5),
                                          ),
                                        )
                                      : null,
                                  trailing: widget.canWrite
                                      ? IconButton(
                                          tooltip: 'Удалить проверку',
                                          icon: const Icon(Icons.close_rounded, size: 18),
                                          onPressed: () => _deleteInspection(insp),
                                        )
                                      : null,
                                ),
                              );
                            }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Нижняя панель кнопок: Сохранить + «+ Продолжить трассу отсюда»
              if (widget.canWrite)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            key: const ValueKey('pipe_sheet_save_btn'),
                            onPressed: () => _submit(continueFromEnd: false),
                            child: const Text('Сохранить'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: FilledButton.icon(
                            key: const ValueKey('pipe_sheet_continue_btn'),
                            style: FilledButton.styleFrom(
                              backgroundColor: HeatingNetworkPalette.steelPpuPe,
                              foregroundColor: Colors.white,
                            ),
                            onPressed: () => _submit(continueFromEnd: true),
                            icon: const Icon(Icons.add_road_rounded, size: 18),
                            label: const Text('+ Продолжить с другой трубой'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.72),
        ),
      ),
    );
  }
}

class _AddInspectionDialog extends StatefulWidget {
  final String localUuid;
  final int? pipeSegmentId;
  final String pipeSegmentLocalUuid;
  final double? nominalWallMm;

  const _AddInspectionDialog({
    required this.localUuid,
    required this.pipeSegmentId,
    required this.pipeSegmentLocalUuid,
    required this.nominalWallMm,
  });

  @override
  State<_AddInspectionDialog> createState() => _AddInspectionDialogState();
}

class _AddInspectionDialogState extends State<_AddInspectionDialog> {
  PipeInspectionType _type = PipeInspectionType.pressureTest;
  PipeInspectionResult _result = PipeInspectionResult.passed;
  CorrosionState? _corrosion;
  String? _errorText;

  late final TextEditingController _dateCtrl;
  late final TextEditingController _pressureCtrl;
  late final TextEditingController _wallCtrl;
  late final TextEditingController _insulCtrl;
  late final TextEditingController _noteCtrl;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final todayStr =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    _dateCtrl = TextEditingController(text: todayStr);
    _pressureCtrl = TextEditingController(text: '1.6');
    _wallCtrl = TextEditingController();
    _insulCtrl = TextEditingController();
    _noteCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _dateCtrl.dispose();
    _pressureCtrl.dispose();
    _wallCtrl.dispose();
    _insulCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nominalWall = widget.nominalWallMm;
    final parsedResWall = double.tryParse(_wallCtrl.text.replaceAll(',', '.').trim());
    final previewPct = (parsedResWall != null && nominalWall != null && nominalWall > 0)
        ? ((parsedResWall / nominalWall) * 100.0).clamp(0.0, 200.0)
        : null;

    return AlertDialog(
      title: const Text('Добавить проверку (опрессовка / шурфовка)'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              children: PipeInspectionType.values.map((t) {
                return ChoiceChip(
                  key: ValueKey('insp_type_${t.wire}'),
                  label: Text(t.title),
                  selected: _type == t,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => _type = t),
                );
              }).toList(),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('insp_date_input'),
              controller: _dateCtrl,
              decoration: InputDecoration(
                labelText: 'Дата проверки (ГГГГ-ММ-ДД)',
                errorText: _errorText,
                suffixIcon: IconButton(
                  icon: const Icon(Icons.calendar_today_rounded, size: 18),
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: DateTime.now(),
                      firstDate: DateTime(1990),
                      lastDate: DateTime(2100),
                    );
                    if (picked != null && mounted) {
                      setState(() {
                        _dateCtrl.text =
                            '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
                      });
                    }
                  },
                ),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Результат',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: PipeInspectionResult.values.map((r) {
                return ChoiceChip(
                  key: ValueKey('insp_result_${r.wire}'),
                  label: Text(r.title, style: const TextStyle(fontSize: 12)),
                  selected: _result == r,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => _result = r),
                );
              }).toList(),
            ),
            const SizedBox(height: 10),
            if (_type == PipeInspectionType.pressureTest) ...[
              TextField(
                key: const ValueKey('insp_pressure_input'),
                controller: _pressureCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Пробное давление (МПа)',
                  hintText: '1.6',
                ),
              ),
            ] else ...[
              TextField(
                key: const ValueKey('insp_residual_wall_input'),
                controller: _wallCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Остаточная толщина стенки (мм)',
                  hintText: nominalWall != null ? 'Номинал: $nominalWall мм' : '3.5',
                  helperText: previewPct != null
                      ? 'Остаток: ${previewPct.toStringAsFixed(1)}% от номинала $nominalWall мм'
                      : null,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              const Text(
                'Коррозия металла',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: CorrosionState.values.map((c) {
                  return ChoiceChip(
                    key: ValueKey('insp_corrosion_${c.wire}'),
                    label: Text(c.title, style: const TextStyle(fontSize: 12)),
                    selected: _corrosion == c,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _corrosion = c),
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('insp_insulation_input'),
                controller: _insulCtrl,
                decoration: const InputDecoration(
                  labelText: 'Состояние изоляции при вскрытии',
                  hintText: 'Напр. намокла, разрушена, сухая',
                ),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('insp_notes_input'),
              controller: _noteCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Примечания / акт',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const ValueKey('insp_save_btn'),
          onPressed: () {
            final dateVal = _dateCtrl.text.trim();
            if (dateVal.isEmpty) {
              setState(() => _errorText = 'Укажите дату');
              return;
            }
            final pressVal = _type == PipeInspectionType.pressureTest
                ? double.tryParse(_pressureCtrl.text.replaceAll(',', '.').trim())
                : null;
            final resWall = _type == PipeInspectionType.excavation
                ? double.tryParse(_wallCtrl.text.replaceAll(',', '.').trim())
                : null;
            Navigator.pop(
              context,
              PipeInspectionModel(
                localUuid: widget.localUuid,
                pipeSegmentId: widget.pipeSegmentId,
                pipeSegmentLocalUuid: widget.pipeSegmentLocalUuid,
                inspectionType: _type,
                inspectedAt: dateVal,
                testPressureMpa: pressVal,
                result: _result,
                residualWallMm: resWall,
                residualWallPercent:
                    previewPct != null ? double.parse(previewPct.toStringAsFixed(1)) : null,
                corrosionState: _type == PipeInspectionType.excavation ? _corrosion : null,
                insulationState: _type == PipeInspectionType.excavation &&
                        _insulCtrl.text.trim().isNotEmpty
                    ? _insulCtrl.text.trim()
                    : null,
                notes: _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
                syncStatus: 'pending',
              ),
            );
          },
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
