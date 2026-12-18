/// Шторка свойств и расширенного паспорта участка теплотрассы (СП 124.13330.2012, ГОСТ 30732-2020).
///
/// Двухуровневый UX:
/// 1. Базовые поля (5–6 кликов чипами при прокладке в поле) + переключатель
///    «Заполнить как предыдущий участок» + главная кнопка `+ Продолжить трассу отсюда`.
/// 2. Раскрываемый «Расширенный паспорт» (ОДК, толщина стенки, давление, график,
///    раскопки, баланс, фото шурфов/вскрытий и история порывов за 3 года).
library;

import 'package:flutter/gestures.dart';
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
import '../../utils/realtime_screen_mixin.dart';
import '../../utils/heating_network_styles.dart';
import '../live_conflict_guard.dart';
import 'network_editor_overlay.dart';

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

class _PipeSegmentSheetState extends ConsumerState<PipeSegmentSheet>
    with RealtimeScreenMixin<PipeSegmentSheet> {
  late PipeSegmentModel _source;
  int _photosRequest = 0;
  int _inspectionsRequest = 0;
  int _heatRequest = 0;
  int _incidentRequest = 0;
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
  bool _photosFailed = false;
  bool _historyFailed = false;
  bool _inspectionsFailed = false;
  bool _localInspections = false;
  String? _heatLoadNotice;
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
    _source = widget.segment;
    _initFromModel(widget.segment);
    if (widget.initialInspections != null) {
      _inspections = List<PipeInspectionModel>.from(widget.initialInspections!);
    }
    _heatLoad = widget.initialHeatLoad;

    if (!widget.isNewSegment &&
        widget.segment.backendId != null &&
        widget.segment.backendId! > 0) {
      _conflictCtrl = LiveConflictController(
        entityType: 'pipe_segment',
        entityId: widget.segment.backendId!,
        initialVersion: widget.segment.updatedAt,
        detectChanges: true,
        readCurrentValues: _currentValues,
        onCleanPatch: _applyPatch,
        reloadSnapshot: () async {
          final records = await ref.read(syncRepositoryProvider).getActivePipeSegments();
          final item = records.where((record) => record.backendId == _source.backendId).firstOrNull;
          return item == null ? null : _snapshot(item);
        },
      )..attach(ref.read(realtimeEventBusProvider), ref: ref);
    }

    if (widget.segment.backendId != null && widget.segment.backendId! > 0) {
      subscribeRealtime(
        const {'heating_network_photo', 'pipe_inspection', 'incident', 'pipe_segment', 'saved_location'},
        where: (e) {
          if (e.isBulkReload) return true;
          if (e.entityType == 'pipe_segment') return e.affectsId(_source.backendId!);
          final id = e.entityData?['pipe_segment_id'] ?? e.changes?['pipe_segment_id'] ??
              (e.parentType == 'pipe_segment' ? e.parentId : null);
          return id == null ? e.parentType != 'network_node' : id.toString() == _source.backendId.toString();
        },
        onEvents: (events) {
          bool affects(String type) => events.any((event) => event.matchesEntity(type));
          if (affects('heating_network_photo')) _loadPhotos();
          if (affects('pipe_inspection') && widget.initialInspections == null) _loadInspections();
          if (affects('incident') && _incidentRequest > 0) _loadIncidentsHistory();
          if ((affects('pipe_segment') || affects('saved_location')) && widget.initialHeatLoad == null) {
            _loadSegmentHeatLoad();
          }
        },
      );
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
      text: s.manualLengthM != null ? PipeSegmentModel.formatLengthMeters(s.manualLengthM!) : '',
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

  Map<String, dynamic> _snapshot(PipeSegmentModel value) => {
      ...value.toBatchJson(),
      'id': value.backendId,
      'updated_at': value.updatedAt,
      'photos_count': value.photosCount,
      'calculated_length_m': value.calculatedLengthM,
      'incidents_count_3y': value.incidentsCount3y,
      'inspections_count': value.inspectionsCount,
  };

  Map<String, dynamic> _currentValues() => {
    ..._buildResultModel().toBatchJson(),
    'name': _nameCtrl.text.trim(),
    'manual_length_m': _manualLenCtrl.text.trim(),
    'install_year': _installYearCtrl.text.trim(),
    'overhaul_year': _overhaulYearCtrl.text.trim(),
    'wall_thickness_mm': _wallCtrl.text.trim(),
    'depth_m': _depthCtrl.text.trim(),
    'casing_length_m': _casingLenCtrl.text.trim(),
    'casing_diameter_mm': _casingDnCtrl.text.trim(),
    'notes': _notesCtrl.text.trim(),
  };

  void _applyPatch(Map<String, dynamic> fields) {
    if (!mounted || fields.isEmpty) return;
    setState(() {
      _source = PipeSegmentModel.fromJson({..._snapshot(_source), ...fields});
      _applyModelFields(_source, changed: fields.keys.toSet());
    });
  }

  void _applyModelFields(PipeSegmentModel s, {Set<String>? changed}) {
    if (changed == null || changed.contains('name')) {
      _nameCtrl.text = s.name ?? '';
    }
    if (changed == null || changed.contains('manual_length_m')) {
      _manualLenCtrl.text =
        s.manualLengthM != null ? PipeSegmentModel.formatLengthMeters(s.manualLengthM!) : '';
    }
    if (changed == null || changed.contains('install_year')) {
      _installYearCtrl.text = s.installYear?.toString() ?? '';
    }
    if (changed == null || changed.contains('overhaul_year')) {
      _overhaulYearCtrl.text = s.overhaulYear?.toString() ?? '';
    }
    if (changed == null || changed.contains('wall_thickness_mm')) {
      _wallCtrl.text = s.wallThicknessMm != null ? s.wallThicknessMm!.toString() : '';
    }
    if (changed == null || changed.contains('depth_m')) {
      _depthCtrl.text = s.depthM != null ? s.depthM!.toString() : '';
    }
    if (changed == null || changed.contains('casing_length_m')) {
      _casingLenCtrl.text = s.casingLengthM != null ? s.casingLengthM!.toStringAsFixed(1) : '';
    }
    if (changed == null || changed.contains('casing_diameter_mm')) {
      _casingDnCtrl.text = s.casingDiameterMm?.toString() ?? '';
    }
    if (changed == null || changed.contains('notes')) {
      _notesCtrl.text = s.notes ?? '';
    }
    if (changed == null || changed.contains('network_role')) {
      _role = s.networkRole;
    }
    if (changed == null || changed.contains('contour')) {
      _contour = s.contour;
    }
    if (changed == null || changed.contains('pipe_count')) {
      _pipeCount = s.pipeCount;
    }
    if (changed == null || changed.contains('dn_supply_mm')) {
      _dnSupply = s.dnSupplyMm;
    }
    if (changed == null || changed.contains('dn_return_mm')) {
      _dnReturn = s.dnReturnMm;
    }
    if (changed == null || changed.contains('dn_return_mm') || changed.contains('dn_supply_mm')) {
      _separateReturnDn = s.dnReturnMm != null && s.dnReturnMm != s.dnSupplyMm;
    }
    if (changed == null || changed.contains('dhw_dn_supply_mm')) {
      _dhwDnSupply = s.dhwDnSupplyMm;
    }
    if (changed == null || changed.contains('dhw_dn_return_mm')) {
      _dhwDnReturn = s.dhwDnReturnMm;
    }
    if (changed == null || changed.contains('dhw_material')) {
      _dhwMaterial = s.dhwMaterial;
    }
    if (changed == null || changed.contains('dhw_insulation_type')) {
      _dhwInsulation = s.dhwInsulationType;
    }
    if (changed == null || changed.contains('material')) {
      _material = s.material;
    }
    if (changed == null || changed.contains('insulation_type')) {
      _insulation = s.insulationType;
    }
    if (changed == null || changed.contains('laying_method')) {
      _layingMethod = s.layingMethod;
    }
    if (changed == null || changed.contains('has_odk')) {
      _hasOdk = s.hasOdk;
    }
    if (changed == null || changed.contains('surface_type')) {
      _surfaceType = s.surfaceType;
    }
    if (changed == null || changed.contains('condition_status')) {
      _condition = s.conditionStatus;
    }
    if (changed == null || changed.contains('wear_percent')) {
      _hasWear = s.wearPercent != null;
    }
    if (changed == null || changed.contains('wear_percent')) {
      _wearPercent = s.wearPercent ?? 0;
    }
    if (changed == null || changed.contains('pressure_class')) {
      _pressureClass = s.pressureClass;
    }
    if (changed == null || changed.contains('temp_schedule')) {
      _tempSchedule = s.tempSchedule;
    }
    if (changed == null || changed.contains('owner_balance')) {
      _ownerBalance = s.ownerBalance;
    }
    if (changed == null || changed.contains('has_casing')) {
      _hasCasing = s.hasCasing;
    }
    if (changed == null || changed.contains('casing_material')) {
      _casingMaterial = s.casingMaterial;
    }
    if (changed == null || changed.contains('crossings_data')) {
      _crossings = List<CrossingItem>.from(s.crossings);
    }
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
    final request = ++_inspectionsRequest;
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
        if (mounted && request == _inspectionsRequest) {
          setState(() {
            _inspections = list;
            _inspectionsFailed = false;
            _localInspections = false;
            _loadingInspections = false;
          });
        }
        return;
      }
    } catch (_) {
      // fallback на Drift
    }
    if (!mounted || request != _inspectionsRequest) return;
    try {
      final cached = await ref.read(syncRepositoryProvider).getPipeInspectionsLocal(
            pipeSegmentId: segId,
            pipeSegmentLocalUuid: widget.segment.localUuid,
          );
      if (mounted && request == _inspectionsRequest) {
        setState(() {
          _inspections = cached;
          _localInspections = true;
          _inspectionsFailed = false;
        });
      }
    } catch (_) {
      if (mounted && request == _inspectionsRequest) {
        setState(() => _inspectionsFailed = true);
      }
    } finally {
      if (mounted && request == _inspectionsRequest) setState(() => _loadingInspections = false);
    }
  }

  Future<void> _loadSegmentHeatLoad() async {
    final request = ++_heatRequest;
    final segId = widget.segment.backendId;
    if (segId == null || segId <= 0) return;
    try {
      if (ref.read(isOfflineProvider)) {
        if (_heatLoad != null) {
          setState(() {
            _heatLoad = null;
            _heatLoadNotice = 'Нет связи для обновления нагрузки.';
          });
        }
        return;
      }
      final res = await ref.read(heatingNetworkServiceProvider).getNetworkHeatLoads(
            boilerHouseId: widget.segment.boilerHouseId,
          );
      if (!mounted || request != _heatRequest) return;
      final current = res.segments.where((item) => item.segmentId == segId).firstOrNull;
      setState(() {
        _heatLoad = current;
        _heatLoadNotice = current == null ? 'Для этого участка нет данных о нагрузке.' : null;
      });
    } catch (_) {
      if (!mounted || request != _heatRequest) return;
      setState(() {
        _heatLoad = null;
        _heatLoadNotice = 'Не удалось загрузить тепловую нагрузку.';
      });
    }
  }

  Widget _retryButton(String key, String message, VoidCallback retry) {
    return TextButton.icon(
      key: ValueKey(key),
      onPressed: retry,
      icon: const Icon(Icons.refresh_rounded, size: 18),
      label: Text('$message Повторить'),
    );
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
    final request = ++_photosRequest;
    final segId = widget.segment.backendId;
    if (segId == null || segId <= 0) return;
    setState(() => _loadingPhotos = true);
    try {
      final list = await ref.read(heatingNetworkServiceProvider).listSegmentPhotos(segId);
      if (mounted && request == _photosRequest) {
        setState(() {
          _photos = list;
          _photosFailed = false;
        });
      }
    } catch (_) {
      if (mounted && request == _photosRequest) setState(() => _photosFailed = true);
    } finally {
      if (mounted && request == _photosRequest) setState(() => _loadingPhotos = false);
    }
  }

  Future<void> _loadIncidentsHistory() async {
    final request = ++_incidentRequest;
    final segId = widget.segment.backendId;
    if (segId == null || segId <= 0) return;
    setState(() => _loadingIncidents = true);
    try {
      final res = await ref.read(heatingNetworkServiceProvider).getSegmentIncidentsHistory(segId);
      if (mounted && request == _incidentRequest) {
        setState(() {
          _incidentsHistory = res.items;
          _historyFailed = false;
        });
      }
    } catch (_) {
      if (mounted && request == _incidentRequest) setState(() => _historyFailed = true);
    } finally {
      if (mounted && request == _incidentRequest) setState(() => _loadingIncidents = false);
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

  String? _manualLengthError() {
    final raw = _manualLenCtrl.text.trim();
    if (raw.isEmpty) return null;
    final parsed = double.tryParse(raw.replaceAll(',', '.'));
    if (parsed == null || parsed <= 0 || parsed > 100000) {
      return 'Введите длину больше 0 (до 100 000 м)';
    }
    return null;
  }

  double? _parseManualLength() {
    final raw = _manualLenCtrl.text.trim();
    if (raw.isEmpty) return null;
    final parsed = double.tryParse(raw.replaceAll(',', '.'));
    if (parsed == null || parsed <= 0 || parsed > 100000) return null;
    return double.parse(parsed.toStringAsFixed(2));
  }

  void _nudgeManualLength(double deltaMeters) {
    HapticFeedback.selectionClick();
    final base = _parseManualLength() ?? _source.calculatedLengthM;
    final next = (base + deltaMeters).clamp(0.5, 100000.0);
    setState(() {
      _manualLenCtrl.text = PipeSegmentModel.formatLengthMeters(next);
    });
  }

  void _applyQuickPreset({
    required NetworkRole role,
    required PipeContour contour,
    required int dn,
    required PipeMaterial material,
    required InsulationType insulation,
    required LayingMethod laying,
  }) {
    HapticFeedback.selectionClick();
    setState(() {
      _copiedFromPrevious = false;
      _role = role;
      _contour = contour;
      _pipeCount = contour == PipeContour.combined ? 4 : 2;
      _dnSupply = dn;
      if (!_separateReturnDn) _dnReturn = dn;
      _material = material;
      _insulation = insulation;
      _layingMethod = laying;
    });
  }

  String _extendedPassportSummary() {
    final parts = <String>[];
    if (_condition != null) parts.add(_condition!.title);
    if (_hasWear) parts.add('Износ $_wearPercent%');
    final depth = _depthCtrl.text.trim();
    if (depth.isNotEmpty) parts.add('Глубина $depth м');
    final wall = _wallCtrl.text.trim();
    if (wall.isNotEmpty) parts.add('Стенка $wall мм');
    if (_photos.isNotEmpty) parts.add('Фото: ${_photos.length}');
    if (parts.isEmpty) {
      return 'Необязательно — состояние, износ %, глубина, стенка, давление, фото';
    }
    return parts.join(' • ');
  }

  PipeSegmentModel _buildResultModel() {
    final manualLen = _parseManualLength();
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

    return _source.copyWith(
      updatedAt: _conflictCtrl?.baseVersion,
      name: _nameCtrl.text.trim().isEmpty ? _source.name : _nameCtrl.text.trim(),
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
    if (_conflictCtrl?.hasWarning == true) return;
    if (_manualLengthError() != null) {
      setState(() {});
      HapticFeedback.heavyImpact();
      return;
    }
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
      initialChildSize: 0.78,
      minChildSize: 0.42,
      maxChildSize: 0.94,
      expand: false,
      builder: (context, scrollController) {
        final missingRequired = <String>[
          if (_dnSupply == null) 'Диаметр (Ду)',
          if (_material == null) 'Материал',
          if (_insulation == null) 'Изоляцию',
        ];
        final isReady = missingRequired.isEmpty;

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

              // Заголовок + живой визуальный образец линии трубы + длина
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Container(
                      key: const ValueKey('pipe_sheet_visual_preview'),
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
                      decoration: BoxDecoration(
                        color: previewColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: previewColor.withValues(alpha: 0.4)),
                      ),
                      child: PipeLineSampleSwatch(
                        color: previewColor,
                        layingMethod: _layingMethod,
                        strokeWidth: strokeWidthForDn(_dnSupply),
                        width: 32,
                        isDraft: previewModel.isDraft,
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
                            'Трасса: ${PipeSegmentModel.formatLengthMeters(effLen)} м'
                            '${previewModel.isManualLength ? ' (вруч.)' : ''}'
                            ' • $_pipeCount-тр: ${PipeSegmentModel.formatLengthMeters(singlePipeLen)} м'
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

              // Понятная строка готовности: что уже выбрано или что осталось нажать
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                child: Container(
                  key: const ValueKey('pipe_sheet_readiness_banner'),
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: isReady
                        ? HeatingNetworkPalette.ageNew.withValues(alpha: 0.12)
                        : HeatingNetworkPalette.steelPpuPe.withValues(alpha: 0.09),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isReady
                          ? HeatingNetworkPalette.ageNew.withValues(alpha: 0.45)
                          : HeatingNetworkPalette.steelPpuPe.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        isReady ? Icons.check_circle_rounded : Icons.touch_app_rounded,
                        size: 15,
                        color: isReady
                            ? HeatingNetworkPalette.ageNew
                            : HeatingNetworkPalette.steelPpuPe,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          isReady
                              ? 'Готово: ${previewModel.shortMapLabel} • ${_layingMethod.title}'
                              : 'Укажите ниже: ${missingRequired.join(', ')} (или нажмите готовый шаблон)',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: isReady
                                ? HeatingNetworkPalette.ageNew
                                : theme.colorScheme.onSurface.withValues(alpha: 0.86),
                          ),
                        ),
                      ),
                    ],
                  ),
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
                        _source.incidentsCount3y > 0 ||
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
                          if (_source.incidentsCount3y > 0)
                            ActionChip(
                              avatar: Icon(
                                Icons.warning_amber_rounded,
                                size: 16,
                                color: _source.incidentsCount3y >= 2
                                    ? HeatingNetworkPalette.ageDilapidated
                                    : HeatingNetworkPalette.ageOld,
                              ),
                              backgroundColor: _source.incidentsCount3y >= 2
                                  ? HeatingNetworkPalette.ageDilapidated.withValues(alpha: 0.14)
                                  : HeatingNetworkPalette.ageOld.withValues(alpha: 0.12),
                              side: BorderSide(
                                color: _source.incidentsCount3y >= 2
                                    ? HeatingNetworkPalette.ageDilapidated.withValues(alpha: 0.55)
                                    : HeatingNetworkPalette.ageOld.withValues(alpha: 0.45),
                              ),
                              label: Text(
                                _source.incidentsCount3y >= 2
                                    ? 'Порывов за 3 года: ${_source.incidentsCount3y} • Кандидат на перекладку'
                                    : 'Порывов за 3 года: ${_source.incidentsCount3y}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  color: _source.incidentsCount3y >= 2
                                      ? HeatingNetworkPalette.ageDilapidated
                                      : HeatingNetworkPalette.ageOld,
                                ),
                              ),
                              onPressed: _loadingIncidents ? null : _loadIncidentsHistory,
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
                      if (_loadingIncidents)
                        const LinearProgressIndicator()
                      else if (_historyFailed)
                        _retryButton(
                          'segment_history_retry',
                          _incidentsHistory.isEmpty
                              ? 'Не удалось загрузить историю порывов.'
                              : 'История порывов не обновилась. Показаны прежние данные.',
                          _loadIncidentsHistory,
                        )
                      else if (_incidentRequest > 0 && _incidentsHistory.isEmpty)
                        const Text('В истории порывов нет записей.'),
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
                    if (_heatLoadNotice != null)
                      _retryButton('segment_load_retry', _heatLoadNotice!, _loadSegmentHeatLoad),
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
                      const Divider(height: 12),
                    ],

                    // Готовые типовые шаблоны труб РСО (заполнение в 1 нажатие без ручного перебора!)
                    if (widget.canWrite) ...[
                      const _SectionTitle('Быстрый выбор типовой трубы (1 нажатие)'),
                      _HorizontalMouseScroll(
                        builder: (context, scrollController) => SingleChildScrollView(
                          key: const ValueKey('pipe_sheet_quick_presets'),
                          controller: scrollController,
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                            _QuickSegmentPresetChip(
                              key: const ValueKey('preset_trunk_200'),
                              label: 'Магистраль Ду200 ППУ-ПЭ',
                              color: HeatingNetworkPalette.steelPpuPe,
                              selected: _role == NetworkRole.trunk &&
                                  _dnSupply == 200 &&
                                  _material == PipeMaterial.steelWelded &&
                                  _insulation == InsulationType.ppuPe,
                              onTap: () => _applyQuickPreset(
                                role: NetworkRole.trunk,
                                contour: PipeContour.heating,
                                dn: 200,
                                material: PipeMaterial.steelWelded,
                                insulation: InsulationType.ppuPe,
                                laying: LayingMethod.channelless,
                              ),
                            ),
                            const SizedBox(width: 6),
                            _QuickSegmentPresetChip(
                              key: const ValueKey('preset_dist_100'),
                              label: 'Квартальная Ду100 ППУ-ПЭ',
                              color: HeatingNetworkPalette.steelPpuPe,
                              selected: _role == NetworkRole.distribution &&
                                  _dnSupply == 100 &&
                                  _material == PipeMaterial.steelWelded &&
                                  _insulation == InsulationType.ppuPe,
                              onTap: () => _applyQuickPreset(
                                role: NetworkRole.distribution,
                                contour: PipeContour.heating,
                                dn: 100,
                                material: PipeMaterial.steelWelded,
                                insulation: InsulationType.ppuPe,
                                laying: LayingMethod.channelless,
                              ),
                            ),
                            const SizedBox(width: 6),
                            _QuickSegmentPresetChip(
                              key: const ValueKey('preset_channel_150'),
                              label: 'В канале Ду150 Минвата',
                              color: HeatingNetworkPalette.steelMineralWool,
                              selected: _dnSupply == 150 &&
                                  _insulation == InsulationType.mineralWool &&
                                  _layingMethod == LayingMethod.channel,
                              onTap: () => _applyQuickPreset(
                                role: NetworkRole.distribution,
                                contour: PipeContour.heating,
                                dn: 150,
                                material: PipeMaterial.steelWelded,
                                insulation: InsulationType.mineralWool,
                                laying: LayingMethod.channel,
                              ),
                            ),
                            const SizedBox(width: 6),
                            _QuickSegmentPresetChip(
                              key: const ValueKey('preset_branch_65_pex'),
                              label: 'Ввод в дом Ду65 PEX',
                              color: HeatingNetworkPalette.pexFlex,
                              selected: _role == NetworkRole.branch &&
                                  _dnSupply == 65 &&
                                  _material == PipeMaterial.pexFlex,
                              onTap: () => _applyQuickPreset(
                                role: NetworkRole.branch,
                                contour: PipeContour.heating,
                                dn: 65,
                                material: PipeMaterial.pexFlex,
                                insulation: InsulationType.ppuPe,
                                laying: LayingMethod.channelless,
                              ),
                            ),
                            const SizedBox(width: 6),
                            _QuickSegmentPresetChip(
                              key: const ValueKey('preset_dhw_80'),
                              label: 'ГВС Ду80 ППУ-ОЦ',
                              color: HeatingNetworkPalette.steelPpuOc,
                              selected: _contour == PipeContour.dhw &&
                                  _dnSupply == 80 &&
                                  _insulation == InsulationType.ppuOc,
                              onTap: () => _applyQuickPreset(
                                role: NetworkRole.distribution,
                                contour: PipeContour.dhw,
                                dn: 80,
                                material: PipeMaterial.steelSeamless,
                                insulation: InsulationType.ppuOc,
                                laying: LayingMethod.channelless,
                              ),
                            ),
                          ],
                        ),
                      ),
                      ),
                      const SizedBox(height: 10),
                    ],

                    // Название участка
                    TextField(
                      controller: _nameCtrl,
                      readOnly: readOnly,
                      decoration: const InputDecoration(
                        labelText: 'Обозначение участка (напр. ТК-1 → ТК-2)',
                        hintText: 'Оставьте пустым — назовётся автоматически',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),

                    // ─── ДЛИНА УЧАСТКА (АВТО ПО КАРТЕ + РУЧНАЯ КОРРЕКЦИЯ + КНОПКИ ±М) ───
                    Builder(
                      builder: (context) {
                        final calcLen = _source.calculatedLengthM;
                        final calcStr = PipeSegmentModel.formatLengthMeters(calcLen);
                        final manualVal = _parseManualLength();
                        final manualErr = _manualLengthError();
                        final hasText = _manualLenCtrl.text.trim().isNotEmpty;
                        final singleStr = PipeSegmentModel.formatLengthMeters(singlePipeLen);
                        final diff = manualVal != null ? manualVal - calcLen : null;
                        final diffPrefix = diff != null && diff > 0 ? '+' : '';
                        final diffStr = diff != null
                            ? '$diffPrefix${PipeSegmentModel.formatLengthMeters(diff)}'
                            : null;
                        final isManual = manualVal != null;
                        final badgeColor = isManual
                            ? HeatingNetworkPalette.steelPpuPe
                            : theme.colorScheme.onSurface.withValues(alpha: 0.6);

                        return Container(
                          key: const ValueKey('segment_length_section'),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: isManual
                                ? HeatingNetworkPalette.steelPpuPe.withValues(alpha: 0.07)
                                : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: manualErr != null
                                  ? HeatingNetworkPalette.emergencyFull.withValues(alpha: 0.7)
                                  : isManual
                                      ? HeatingNetworkPalette.steelPpuPe.withValues(alpha: 0.45)
                                      : theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Expanded(
                                    child: Text(
                                      'Длина участка',
                                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                                    ),
                                  ),
                                  Container(
                                    key: const ValueKey('segment_length_mode_badge'),
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: badgeColor.withValues(alpha: 0.13),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      isManual ? 'Уточнена вручную' : 'Авто по карте',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: badgeColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 7),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: TextField(
                                      key: const ValueKey('segment_manual_length_field'),
                                      controller: _manualLenCtrl,
                                      readOnly: readOnly,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(decimal: true),
                                      decoration: InputDecoration(
                                        labelText: 'Фактическая длина (м)',
                                        hintText: '$calcStr (авто по карте)',
                                        suffixText: 'м',
                                        errorText: manualErr,
                                        isDense: true,
                                        border: const OutlineInputBorder(),
                                        suffixIcon: !readOnly && hasText
                                            ? IconButton(
                                                key: const ValueKey(
                                                  'segment_reset_manual_length_btn',
                                                ),
                                                tooltip: 'Вернуть авто по карте ($calcStr м)',
                                                icon:
                                                    const Icon(Icons.restart_alt_rounded, size: 19),
                                                onPressed: () =>
                                                    setState(() => _manualLenCtrl.clear()),
                                              )
                                            : null,
                                      ),
                                      onChanged: (_) => setState(() {}),
                                    ),
                                  ),
                                  if (!readOnly) ...[
                                    const SizedBox(width: 6),
                                    _LengthNudgeButton(
                                      key: const ValueKey('segment_len_minus_1_btn'),
                                      label: '−1 м',
                                      onTap: () => _nudgeManualLength(-1),
                                    ),
                                    const SizedBox(width: 4),
                                    _LengthNudgeButton(
                                      key: const ValueKey('segment_len_plus_1_btn'),
                                      label: '+1 м',
                                      onTap: () => _nudgeManualLength(1),
                                    ),
                                    const SizedBox(width: 4),
                                    _LengthNudgeButton(
                                      key: const ValueKey('segment_len_plus_5_btn'),
                                      label: '+5 м',
                                      onTap: () => _nudgeManualLength(5),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                isManual
                                    ? 'По карте: $calcStr м • Поправка: $diffStr м • $_pipeCount-тр: $singleStr м'
                                    : 'По карте: $calcStr м • $_pipeCount-тр: $singleStr м — введите вручную или нажмите ±м',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: 11.5,
                                  color: theme.colorScheme.onSurface.withValues(alpha: 0.72),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 12),

                    // ─── ГЛАВНЫЕ СВОЙСТВА ТРУБЫ (1 → 2 → 3 → 4) ───
                    const _SectionTitle('Диаметр условный — Ду подачи (мм)'),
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
                      const _SectionTitle('Ду обратки (мм)'),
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

                    const _SectionTitle('Материал трубы'),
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

                    const _SectionTitle(
                      'Тип изоляции (цвет на карте)',
                      subtitle: 'По цвету изоляции на карте сразу видно, где какая труба проложена',
                    ),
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
                            width: 11,
                            height: 11,
                            decoration: BoxDecoration(color: swatch, shape: BoxShape.circle),
                          ),
                          label: Text(ins.shortTitle),
                          selected: _insulation == ins,
                          onSelected: readOnly ? null : (_) => setState(() => _insulation = ins),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),

                    const _SectionTitle(
                      'Способ прокладки (паттерн линии)',
                      subtitle: 'Сплошная — в земле • Двойная — в ж/б канале • Пунктир — над землёй / подвал',
                    ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: LayingMethod.values.map((m) {
                        return ChoiceChip(
                          avatar: PipeLineSampleSwatch(
                            color: previewColor,
                            layingMethod: m,
                            strokeWidth: 3.4,
                            width: 18,
                          ),
                          label: Text(m.shortTitle),
                          selected: _layingMethod == m,
                          onSelected: readOnly ? null : (_) => setState(() => _layingMethod = m),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),

                    const _SectionTitle('Категория (роль сети)'),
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
                    const SizedBox(height: 10),

                    const _SectionTitle('Контур теплосети'),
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
                    const SizedBox(height: 10),

                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const _SectionTitle('Трубность'),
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
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TextField(
                                controller: _installYearCtrl,
                                readOnly: readOnly,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Год прокладки',
                                  hintText: 'Напр. 2020',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                              if (!readOnly) ...[
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 4,
                                  runSpacing: 4,
                                  children: [DateTime.now().year, 2020, 2010, 1995].map((yr) {
                                    final isCur = _installYearCtrl.text.trim() == '$yr';
                                    return InkWell(
                                      borderRadius: BorderRadius.circular(6),
                                      onTap: () => setState(() => _installYearCtrl.text = '$yr'),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isCur
                                              ? HeatingNetworkPalette.steelPpuPe
                                                  .withValues(alpha: 0.16)
                                              : theme.colorScheme.surfaceContainerHighest
                                                  .withValues(alpha: 0.5),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          '$yr',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: isCur
                                                ? HeatingNetworkPalette.steelPpuPe
                                                : theme.colorScheme.onSurface
                                                    .withValues(alpha: 0.72),
                                          ),
                                        ),
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ],
                            ],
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

                    // ─── РАСШИРЕННЫЙ ПАСПОРТ (раскрываемый, с краткой сводкой) ───
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      initiallyExpanded: _expandedPassport,
                      onExpansionChanged: (v) => setState(() => _expandedPassport = v),
                      title: const Text(
                        'Расширенный паспорт, раскопки, баланс и фото',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                      ),
                      subtitle: Text(
                        _extendedPassportSummary(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                      children: [
                        TextField(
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
                            Expanded(
                              child: _SectionTitle(_loadingPhotos || _photosFailed
                                  ? 'Фото шурфов и вскрытий'
                                  : 'Фото шурфов и вскрытий (${_photos.length})'),
                            ),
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
                        if (_photosFailed && !_loadingPhotos)
                          _retryButton(
                            'segment_photos_retry',
                            _photos.isEmpty
                                ? 'Не удалось загрузить фото.'
                                : 'Фото не обновились. Показаны прежние данные.',
                            _loadPhotos,
                          ),
                        if (_loadingPhotos)
                          const Padding(
                            padding: EdgeInsets.all(8),
                            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                          )
                        else if (_photos.isNotEmpty)
                          SizedBox(
                            height: 86,
                            child: _HorizontalMouseScroll(
                              builder: (context, scrollController) => ListView.separated(
                                controller: scrollController,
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
                                  _inspectionsFailed || _localInspections || _loadingInspections
                                      ? 'Опрессовки и шурфовки'
                                      : 'Опрессовки и шурфовки (${_inspections.length})',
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
                          else if (_inspectionsFailed)
                            _retryButton(
                              'segment_inspections_retry',
                              _inspections.isEmpty
                                  ? 'Не удалось загрузить журнал проверок.'
                                  : 'Журнал проверок не обновился. Показаны прежние данные.',
                              _loadInspections,
                            )
                          else if (_localInspections)
                            _retryButton(
                              'segment_inspections_retry',
                              _inspections.isEmpty
                                  ? 'На устройстве нет сохранённых проверок. Сводка недоступна.'
                                  : 'Показаны сохранённые проверки (${_inspections.length}).',
                              _loadInspections,
                            )
                          else if (_inspections.isEmpty)
                            Text(
                              'Записей опрессовок и шурфовок пока нет',
                              style: theme.textTheme.bodySmall,
                            ),
                          if (!_loadingInspections)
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

              // Нижняя панель кнопок: Сохранить + «+ Продолжить с другой трубой»
              if (widget.canWrite)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            'Дальше меняется диаметр или материал? Нажмите «+ Продолжить с другой трубой»',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11.2,
                              color: theme.colorScheme.onSurface.withValues(alpha: 0.68),
                            ),
                          ),
                        ),
                        Row(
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
  final String? subtitle;
  const _SectionTitle(this.text, {this.subtitle});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            text,
            style: TextStyle(
              fontSize: 12.2,
              fontWeight: FontWeight.w700,
              color: onSurface.withValues(alpha: 0.8),
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 1.5),
            Text(
              subtitle!,
              style: TextStyle(
                fontSize: 11,
                color: onSurface.withValues(alpha: 0.6),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _HorizontalMouseScroll extends StatefulWidget {
  final Widget Function(BuildContext context, ScrollController controller) builder;

  const _HorizontalMouseScroll({required this.builder});

  @override
  State<_HorizontalMouseScroll> createState() => _HorizontalMouseScrollState();
}

class _HorizontalMouseScrollState extends State<_HorizontalMouseScroll> {
  static const _dragDevices = <PointerDeviceKind>{
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };

  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_controller.hasClients) return;
    // Горизонтальный свайп трекпадом / Shift+колесо (dx != 0) уже обрабатывает
    // внутренний горизонтальный Scrollable.
    if (event.scrollDelta.dx != 0) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    final pos = _controller.position;
    if (pos.maxScrollExtent <= pos.minScrollExtent) return;
    final preview = (pos.pixels + dy).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if ((preview - pos.pixels).abs() < 0.5) return;

    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!mounted || !_controller.hasClients) return;
      final current = _controller.position;
      final next = (current.pixels + dy).clamp(current.minScrollExtent, current.maxScrollExtent);
      if ((next - current.pixels).abs() >= 0.5) {
        _controller.jumpTo(next);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerSignal: _onPointerSignal,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(dragDevices: _dragDevices),
        child: widget.builder(context, _controller),
      ),
    );
  }
}

class _QuickSegmentPresetChip extends StatelessWidget {
  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  const _QuickSegmentPresetChip({
    super.key,
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.18) : color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? color : color.withValues(alpha: 0.35),
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected ? color : onSurface.withValues(alpha: 0.88),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LengthNudgeButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _LengthNudgeButton({
    super.key,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: cs.outlineVariant),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
          ),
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
