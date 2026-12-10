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

import '../../models/heating_network_models.dart';
import '../../providers/connectivity_provider.dart';
import '../../repositories/sync_repository.dart';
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
    this.onEditVertices,
    this.onStartScissors,
    this.onDelete,
    this.onCreateIncidentHere,
  });

  @override
  ConsumerState<PipeSegmentSheet> createState() => _PipeSegmentSheetState();
}

class _PipeSegmentSheetState extends ConsumerState<PipeSegmentSheet> {
  late TextEditingController _nameCtrl;
  late TextEditingController _manualLenCtrl;
  late TextEditingController _installYearCtrl;
  late TextEditingController _overhaulYearCtrl;
  late TextEditingController _wallCtrl;
  late TextEditingController _depthCtrl;
  late TextEditingController _notesCtrl;

  late NetworkRole _role;
  late int _pipeCount;
  int? _dnSupply;
  int? _dnReturn;
  bool _separateReturnDn = false;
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

  bool _expandedPassport = false;
  bool _copiedFromPrevious = false;
  bool _loadingPhotos = false;
  bool _uploadingPhoto = false;
  List<HeatingNetworkPhotoModel> _photos = const [];
  List<Map<String, dynamic>> _incidentsHistory = const [];
  bool _loadingIncidents = false;

  LiveConflictController? _conflictCtrl;

  @override
  void initState() {
    super.initState();
    _initFromModel(widget.segment);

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
    _notesCtrl.text = s.notes ?? '';

    _role = s.networkRole;
    _pipeCount = s.pipeCount;
    _dnSupply = s.dnSupplyMm;
    _dnReturn = s.dnReturnMm;
    _separateReturnDn = s.dnReturnMm != null && s.dnReturnMm != s.dnSupplyMm;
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
    _notesCtrl.dispose();
    super.dispose();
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
        _pipeCount = tpl.pipeCount;
        _dnSupply = tpl.dnSupplyMm;
        _dnReturn = tpl.dnReturnMm;
        _separateReturnDn = tpl.dnReturnMm != null && tpl.dnReturnMm != tpl.dnSupplyMm;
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
    final dnRet = _separateReturnDn ? _dnReturn : _dnSupply;
    final isDraft = _dnSupply == null || _material == null || _insulation == null;

    return widget.segment.copyWith(
      name: _nameCtrl.text.trim().isEmpty ? widget.segment.name : _nameCtrl.text.trim(),
      manualLengthM: manualLen,
      clearManualLength: manualLen == null,
      networkRole: _role,
      pipeCount: _pipeCount,
      dnSupplyMm: _dnSupply,
      dnReturnMm: dnRet,
      clearDnReturn: dnRet == null,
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

                    // Аварийность за 3 года + кнопка создания инцидента
                    if (widget.segment.incidentsCount3y > 0 || widget.onCreateIncidentHere != null) ...[
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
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
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: Text(
                                  '• #${inc['id']} ${inc['title']} (${inc['status']})',
                                  style: theme.textTheme.bodySmall,
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      const SizedBox(height: 8),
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
