/// Расширенная карточка котла / общекотельной группы (4 вкладки):
/// 1) Паспорт и характеристики;
/// 2) Схема котла (PNG/JPG/WEBP/PDF, InteractiveViewer 5× + интерактивные пины 0..1);
/// 3) Узлы и запчасти (редактирование, замена «Было → Стало», счётчик отказов за год);
/// 4) История замен и модернизаций.
///
/// Кроссплатформенный (Web/Mobile, загрузка файлов строго через байты).
library;

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../models/equipment_models.dart';
import '../../models/permission_key.dart';
import '../../services/equipment_service.dart';
import '../../services/permission_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../utils/app_theme.dart';
import '../ios_ui.dart';
import 'component_replace_dialog.dart';

/// Открывает 4-вкладочную карточку котла / общекотельной группы.
Future<void> showEquipmentUnitDetailSheet(
  BuildContext context, {
  required int unitId,
  required int boilerHouseId,
  VoidCallback? onChanged,
  EquipmentUnitDetailModel? initialDetail,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 1080),
    builder: (_) => EquipmentUnitDetailSheet(
      unitId: unitId,
      boilerHouseId: boilerHouseId,
      onChanged: onChanged,
      initialDetail: initialDetail,
    ),
  );
}

/// Диалог создания нового котла или общекотельной группы.
Future<BoilerEquipmentUnitModel?> showCreateEquipmentUnitDialog(
  BuildContext context, {
  required int boilerHouseId,
}) {
  return showDialog<BoilerEquipmentUnitModel>(
    context: context,
    builder: (_) => _CreateEquipmentUnitDialog(boilerHouseId: boilerHouseId),
  );
}

class EquipmentUnitDetailSheet extends ConsumerStatefulWidget {
  final int unitId;
  final int boilerHouseId;
  final VoidCallback? onChanged;
  final EquipmentUnitDetailModel? initialDetail;

  const EquipmentUnitDetailSheet({
    super.key,
    required this.unitId,
    required this.boilerHouseId,
    this.onChanged,
    this.initialDetail,
  });

  @override
  ConsumerState<EquipmentUnitDetailSheet> createState() =>
      _EquipmentUnitDetailSheetState();
}

class _EquipmentUnitDetailSheetState
    extends ConsumerState<EquipmentUnitDetailSheet>
    with SingleTickerProviderStateMixin, RealtimeScreenMixin<EquipmentUnitDetailSheet> {
  int _request = 0;
  bool _closed = false;
  late final TabController _tabController;
  EquipmentUnitDetailModel? _detail;
  bool _loading = true;
  bool _includeArchived = false;
  bool _uploadingDoc = false;
  String? _error;

  // Режим расстановки пина на схеме
  EquipmentComponentModel? _pinPlacementComponent;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    if (widget.initialDetail != null) {
      _detail = widget.initialDetail;
      _loading = false;
    } else {
      _loadDetail();
      subscribeRealtime(
        const {...equipmentEvents, 'boiler_house'},
        where: (event) => affectsEquipmentUnit(event, widget.unitId, widget.boilerHouseId),
        onEvents: (events) {
          if (events.any((e) => e.action == RealtimeAction.delete &&
              ((e.entityType == 'boiler_equipment_unit' && e.affectsId(widget.unitId)) ||
               (e.entityType == 'boiler_house' && e.affectsId(widget.boilerHouseId))))) {
            _closeRemoved();
            return;
          }
          _loadDetail();
        },
      );
    }
  }

  void _closeRemoved() {
    if (!mounted || _closed) return;
    _closed = true;
    ++_request;
    final route = ModalRoute.of(context);
    if (route != null && !route.isFirst && route.isActive) {
      Navigator.of(context).removeRoute(route);
    } else {
      setState(() {
        _detail = null;
        _loading = false;
        _error = 'Карточка оборудования больше недоступна';
      });
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadDetail() async {
    if (!mounted || _closed) return;
    final request = ++_request;
    setState(() {
      _loading = _detail == null;
      _error = null;
    });
    try {
      final d = await ref.read(equipmentServiceProvider).getUnitDetail(
            widget.unitId,
            includeArchived: _includeArchived,
          );
      if (mounted && request == _request) {
        setState(() {
          // Keep the version the user selected even if realtime refreshes the sheet.
          if (_pinPlacementComponent != null &&
              !d.components.any((c) => c.id == _pinPlacementComponent?.id)) {
            _pinPlacementComponent = null;
          }
          _detail = d;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted && request == _request) {
        if (e is DioException && const [403, 404, 410].contains(e.response?.statusCode)) {
          _closeRemoved();
          return;
        }
        setState(() {
          _loading = false;
          _error = 'Не удалось загрузить карточку: $e';
        });
      }
    }
  }

  void _notifyChanged() {
    if (!mounted || _closed) return;
    ref.invalidate(boilerHouseEquipmentSummaryProvider(widget.boilerHouseId));
    widget.onChanged?.call();
  }

  Future<void> _uploadDocument() async {
    final picked = await FilePicker.pickFiles(
      withData: true,
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp', 'pdf'],
    );
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.first;
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) return;
    if (!mounted) return;

    final isPdf = file.name.toLowerCase().endsWith('.pdf');
    String selectedType = isPdf ? 'passport' : 'schematic';
    bool isPrimary = !isPdf && (_detail?.primarySchematic == null);
    String docTitle = file.name;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Загрузка схемы / документа'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: docTitle,
                decoration: const InputDecoration(
                  labelText: 'Название документа',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => docTitle = v,
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: selectedType,
                decoration: const InputDecoration(
                  labelText: 'Тип документа',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: EquipmentCatalogs.documentTypeLabels.entries
                    .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setDlg(() => selectedType = v);
                },
              ),
              if (!isPdf) ...[
                const SizedBox(height: 6),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: isPrimary,
                  title: const Text('Сделать основной интерактивной схемой'),
                  onChanged: (v) => setDlg(() => isPrimary = v ?? false),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Загрузить'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _uploadingDoc = true);
    try {
      await ref.read(equipmentServiceProvider).uploadUnitDocumentBytes(
            unitId: widget.unitId,
            bytes: bytes,
            filename: file.name,
            documentType: selectedType,
            title: docTitle.trim().isEmpty ? file.name : docTitle.trim(),
            isPrimarySchematic: isPrimary,
          );
      await _loadDetail();
      _notifyChanged();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Схема / документ загружен')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка загрузки: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _uploadingDoc = false);
    }
  }

  Future<void> _openComponentForm({EquipmentComponentModel? existing}) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _ComponentFormDialog(
        boilerHouseId: widget.boilerHouseId,
        unitId: widget.unitId,
        existing: existing,
      ),
    );
    if (saved == true) {
      await _loadDetail();
      _notifyChanged();
    }
  }

  Future<void> _openReplaceWizard(EquipmentComponentModel comp) async {
    final res = await showComponentReplaceDialog(context, component: comp);
    if (res != null) {
      await _loadDetail();
      _notifyChanged();
      if (mounted) {
        final impact = res.changeLog.powerImpactSummary;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              impact != null && impact.isNotEmpty
                  ? 'Запчасть заменена. $impact'
                  : 'Запчасть заменена и записана в журнал',
            ),
          ),
        );
      }
    }
  }

  Future<void> _editUnitPassport(BoilerEquipmentUnitModel unit) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _EditUnitPassportDialog(unit: unit),
    );
    if (saved == true) {
      await _loadDetail();
      _notifyChanged();
    }
  }

  Future<void> _deleteUnit(BoilerEquipmentUnitModel unit) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить агрегат?'),
        content: Text('«${unit.name}» будет переведён в архив (soft-delete).'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true || unit.id == null) return;
    await ref.read(equipmentServiceProvider).deleteUnit(unit.id!);
    _notifyChanged();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _saveSchematicChange(
    Future<Object> Function(EquipmentService) save, {
    String? confirmation,
  }) async {
    if (!mounted || _closed) return;
    try {
      await save(ref.read(equipmentServiceProvider));
    } catch (e) {
      if (!mounted || _closed) return;
      final conflict = e is DioException && e.response?.statusCode == 409;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(conflict
            ? 'Другой пользователь изменил данные. Проверьте схему и повторите действие.'
            : 'Не удалось сохранить изменения схемы. Повторите попытку.')),
      );
      if (conflict) {
        setState(() => _pinPlacementComponent = null);
        await _loadDetail();
      }
      return;
    }
    if (!mounted || _closed) return;
    setState(() => _pinPlacementComponent = null);
    await _loadDetail();
    _notifyChanged();
    if (mounted && !_closed && confirmation != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(confirmation)));
    }
  }

  Future<void> _placePinOnSchematic(
    EquipmentDocumentModel doc,
    double nx,
    double ny,
  ) async {
    final comp = _pinPlacementComponent;
    if (comp == null || comp.id == null) return;
    await _saveSchematicChange(
      (service) => service.updateSchematicPin(
        comp.id!,
        schematicDocumentId: doc.id,
        schematicX: nx.clamp(0.0, 1.0),
        schematicY: ny.clamp(0.0, 1.0),
        ifUnmodifiedSince: comp.updatedAt,
      ),
      confirmation: 'Пин «${comp.slotName}» сохранён на схеме',
    );
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canWrite = perms.hasPermission(PermissionKey.equipmentWrite);
    final canDelete = perms.hasPermission(PermissionKey.equipmentDelete);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return DraggableScrollableSheet(
      initialChildSize: 0.88,
      minChildSize: 0.55,
      maxChildSize: 0.96,
      expand: false,
      builder: (_, _) {
        final unit = _detail?.unit;
        final statusColor = unit != null
            ? EquipmentCatalogs.unitStatusColor(unit.status)
            : const Color(0xFF0D9488);

        return Container(
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 4),
                child: Container(
                  width: 38,
                  height: 4.5,
                  decoration: BoxDecoration(
                    color: cs.onSurface.withAlpha(55),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
                child: Row(
                  children: [
                    IosSquircleIcon(
                      icon: EquipmentCatalogs.unitTypeIcon(unit?.unitType ?? 'boiler'),
                      color: statusColor,
                      size: 38,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  unit?.name ?? 'Оборудование #${widget.unitId}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              if (unit != null) ...[
                                const SizedBox(width: 8),
                                IosStatusPill(
                                  label: EquipmentCatalogs.unitStatusLabels[unit.status] ??
                                      unit.status,
                                  color: statusColor,
                                ),
                              ],
                            ],
                          ),
                          if (unit != null)
                            Text(
                              [
                                if (unit.model != null && unit.model!.isNotEmpty)
                                  unit.model!,
                                if (unit.effectivePowerMw > 0)
                                  '${unit.effectivePowerMw.toStringAsFixed(2)} МВт (${unit.effectivePowerGcalH.toStringAsFixed(2)} Гкал/ч)',
                              ].join(' • '),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurface.withAlpha(170),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (canWrite && unit != null)
                      IosCircleIconButton(
                        icon: Icons.edit_rounded,
                        tooltip: 'Редактировать паспорт',
                        onPressed: () => _editUnitPassport(unit),
                      ),
                    const SizedBox(width: 6),
                    IosCircleIconButton(
                      icon: Icons.close_rounded,
                      tooltip: 'Закрыть',
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              TabBar(
                controller: _tabController,
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                tabs: [
                  const Tab(text: 'Паспорт'),
                  Tab(text: 'Схема (${_detail?.documents.length ?? 0})'),
                  Tab(text: 'Запчасти (${_detail?.components.length ?? 0})'),
                  Tab(text: 'История (${_detail?.changeLogs.length ?? 0})'),
                ],
              ),
              Divider(height: 1, color: AppTheme.glassBorder(context)),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error!, textAlign: TextAlign.center),
                                const SizedBox(height: 10),
                                OutlinedButton(
                                  onPressed: _loadDetail,
                                  child: const Text('Повторить'),
                                ),
                              ],
                            ),
                          )
                        : TabBarView(
                            controller: _tabController,
                            children: [
                              _buildPassportTab(context, _detail!.unit, canWrite, canDelete),
                              _buildSchematicTab(context, _detail!, canWrite, canDelete),
                              _buildComponentsTab(context, _detail!, canWrite, canDelete),
                              _buildHistoryTab(context, _detail!.changeLogs),
                            ],
                          ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPassportTab(
    BuildContext context,
    BoilerEquipmentUnitModel unit,
    bool canWrite,
    bool canDelete,
  ) {
    final rows = <(String, String)>[
      ('Тип агрегата', EquipmentCatalogs.unitTypeLabels[unit.unitType] ?? unit.unitType),
      if (unit.boilerNumber != null) ('Номер котла', '№${unit.boilerNumber}'),
      ('Статус', EquipmentCatalogs.unitStatusLabels[unit.status] ?? unit.status),
      ('Производитель', unit.manufacturer ?? '—'),
      ('Модель', unit.model ?? '—'),
      ('Серийный №', unit.serialNumber ?? '—'),
      if (unit.fuelType != null)
        ('Топливо', EquipmentCatalogs.fuelTypeLabels[unit.fuelType!] ?? unit.fuelType!),
      (
        'Паспортная мощность',
        unit.ratedThermalPowerMw != null
            ? '${unit.ratedThermalPowerMw!.toStringAsFixed(2)} МВт (${(unit.ratedThermalPowerGcalH ?? mwToGcalH(unit.ratedThermalPowerMw!)).toStringAsFixed(2)} Гкал/ч)'
            : '—',
      ),
      (
        'Фактическая мощность',
        unit.actualThermalPowerMw != null
            ? '${unit.actualThermalPowerMw!.toStringAsFixed(2)} МВт (${(unit.actualThermalPowerGcalH ?? mwToGcalH(unit.actualThermalPowerMw!)).toStringAsFixed(2)} Гкал/ч)'
            : '—',
      ),
      if (unit.actualElectricPowerKw != null)
        ('Эл. мощность агрегатов', '${unit.actualElectricPowerKw!.toStringAsFixed(1)} кВт'),
      if (unit.efficiencyPercent != null)
        ('КПД', '${unit.efficiencyPercent!.toStringAsFixed(1)} %'),
      if (unit.workingPressureMpa != null)
        ('Рабочее давление', '${unit.workingPressureMpa!.toStringAsFixed(2)} МПа'),
      if (unit.sectionsCount != null) ('Число секций', '${unit.sectionsCount} шт.'),
      if (unit.operatingHours != null) ('Наработка', '${unit.operatingHours} ч'),
      if (unit.notes != null && unit.notes!.isNotEmpty) ('Примечания', unit.notes!),
    ];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: AppTheme.glassBorder(context)),
          ),
          child: Column(
            children: [
              for (int i = 0; i < rows.length; i++) ...[
                ListTile(
                  dense: true,
                  title: Text(
                    rows[i].$1,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  subtitle: Text(
                    rows[i].$2,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
                if (i < rows.length - 1) const Divider(height: 1),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            if (canWrite)
              FilledButton.icon(
                onPressed: () => _editUnitPassport(unit),
                icon: const Icon(Icons.edit_rounded, size: 17),
                label: const Text('Редактировать паспорт'),
              ),
            if (canDelete)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFDC2626),
                  side: const BorderSide(color: Color(0xFFDC2626)),
                ),
                onPressed: () => _deleteUnit(unit),
                icon: const Icon(Icons.delete_outline_rounded, size: 17),
                label: const Text('Удалить агрегат'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildSchematicTab(
    BuildContext context,
    EquipmentUnitDetailModel detail,
    bool canWrite,
    bool canDelete,
  ) {
    final primary = detail.primarySchematic;
    final activeComps = detail.components.where((c) => !c.isArchived).toList();
    final pinnedComps = primary == null
        ? const <EquipmentComponentModel>[]
        : activeComps
            .where((c) =>
                c.schematicDocumentId == primary.id &&
                c.schematicX != null &&
                c.schematicY != null)
            .toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (canWrite)
              FilledButton.icon(
                key: const ValueKey('unit_upload_schematic_btn'),
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF0D9488)),
                onPressed: _uploadingDoc ? null : _uploadDocument,
                icon: _uploadingDoc
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.upload_file_rounded, size: 18),
                label: const Text('Загрузить схему / PDF'),
              ),
            if (canWrite && primary != null && activeComps.isNotEmpty)
              OutlinedButton.icon(
                onPressed: () async {
                  if (_pinPlacementComponent != null) {
                    setState(() => _pinPlacementComponent = null);
                    return;
                  }
                  final picked = await showDialog<EquipmentComponentModel>(
                    context: context,
                    builder: (ctx) => SimpleDialog(
                      title: const Text('Выберите запчасть для пина'),
                      children: activeComps
                          .map(
                            (c) => SimpleDialogOption(
                              onPressed: () => Navigator.of(ctx).pop(c),
                              child: Text(c.slotName),
                            ),
                          )
                          .toList(),
                    ),
                  );
                  if (picked != null && mounted) {
                    setState(() => _pinPlacementComponent = picked);
                  }
                },
                icon: Icon(
                  _pinPlacementComponent != null
                      ? Icons.close_rounded
                      : Icons.push_pin_outlined,
                  size: 17,
                ),
                label: Text(
                  _pinPlacementComponent != null
                      ? 'Отменить пин'
                      : 'Поставить пин запчасти',
                ),
              ),
          ],
        ),
        if (_pinPlacementComponent != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF0D9488).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF0D9488)),
            ),
            child: Text(
              'Кликните в нужную точку схемы, чтобы закрепить «${_pinPlacementComponent!.slotName}»',
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
        const SizedBox(height: 12),

        if (primary == null)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppTheme.glassBorder(context)),
            ),
            child: Column(
              children: [
                const Icon(Icons.schema_outlined, size: 42, color: Colors.grey),
                const SizedBox(height: 8),
                const Text(
                  'Схема котла пока не загружена',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  'Загрузите технологическую или электрическую схему (PNG/JPG/WEBP), чтобы расставлять кликабельные пины запчастей.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          )
        else
          Container(
            height: 340,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppTheme.glassBorder(context)),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: InteractiveViewer(
                minScale: 1.0,
                maxScale: 5.0,
                child: LayoutBuilder(
                  builder: (ctx, constraints) {
                    final w = constraints.maxWidth;
                    final h = constraints.maxHeight;
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: _pinPlacementComponent == null
                          ? null
                          : (details) {
                              if (w <= 0 || h <= 0) return;
                              final nx = details.localPosition.dx / w;
                              final ny = details.localPosition.dy / h;
                              _placePinOnSchematic(primary, nx, ny);
                            },
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.network(
                            primary.url,
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) => const Center(
                              child: Icon(Icons.broken_image_outlined, size: 40),
                            ),
                          ),
                          for (final comp in pinnedComps)
                            Positioned(
                              left: (comp.schematicX! * w - 16).clamp(0.0, w - 32),
                              top: (comp.schematicY! * h - 16).clamp(0.0, h - 32),
                              child: Tooltip(
                                message:
                                    '${comp.slotName}${comp.model != null ? ' (${comp.model})' : ''}',
                                child: GestureDetector(
                                  onTap: () => _showPinQuickSheet(comp, canWrite),
                                  child: Container(
                                    width: 32,
                                    height: 32,
                                    decoration: BoxDecoration(
                                      color: EquipmentCatalogs.componentStatusColor(
                                        comp.status,
                                      ),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 2.2,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.black.withValues(alpha: 0.35),
                                          blurRadius: 6,
                                        ),
                                      ],
                                    ),
                                    child: Icon(
                                      EquipmentCatalogs.componentCategoryIcon(
                                        comp.category,
                                      ),
                                      size: 16,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),

        if (detail.documents.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            'Все схемы и документы (${detail.documents.length})',
            style: Theme.of(context)
                .textTheme
                .titleSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          for (final doc in detail.documents)
            Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: doc.isPrimarySchematic
                      ? const Color(0xFF0D9488)
                      : AppTheme.glassBorder(context),
                ),
              ),
              child: ListTile(
                dense: true,
                leading: Icon(
                  doc.isPdf ? Icons.picture_as_pdf_rounded : Icons.image_rounded,
                  color: doc.isPdf
                      ? const Color(0xFF2563EB)
                      : const Color(0xFF0D9488),
                ),
                title: Text(
                  doc.title ?? doc.fileName ?? 'Документ #${doc.id}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '${EquipmentCatalogs.documentTypeLabels[doc.documentType] ?? doc.documentType}'
                  '${doc.isPrimarySchematic ? ' • Основная схема' : ''}',
                  style: const TextStyle(fontSize: 11.5),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (canWrite && doc.isImage && !doc.isPrimarySchematic)
                      IconButton(
                        tooltip: 'Сделать основной',
                        icon: const Icon(Icons.star_outline_rounded, size: 19),
                        onPressed: () => _saveSchematicChange(
                          (service) => service.setPrimarySchematic(
                            doc.id,
                            ifUnmodifiedSince: doc.equipmentUnitId == null
                                ? doc.updatedAt
                                : detail.unit.updatedAt,
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Открыть файл',
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      onPressed: () {
                        final uri = Uri.tryParse(doc.url);
                        if (uri != null) {
                          launchUrl(uri, mode: LaunchMode.externalApplication);
                        }
                      },
                    ),
                    if (canDelete)
                      IconButton(
                        tooltip: 'Удалить',
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: Color(0xFFDC2626),
                        ),
                        onPressed: () async {
                          await ref
                              .read(equipmentServiceProvider)
                              .deleteDocument(doc.id);
                          await _loadDetail();
                          _notifyChanged();
                        },
                      ),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }

  void _showPinQuickSheet(EquipmentComponentModel comp, bool canWrite) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                comp.slotName,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              if (comp.model != null || comp.articleSku != null)
                Text(
                  [
                    if (comp.manufacturer != null) comp.manufacturer!,
                    if (comp.model != null) comp.model!,
                    if (comp.articleSku != null) 'SKU: ${comp.articleSku}',
                  ].join(' • '),
                ),
              if (comp.specsSummaryLine.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(comp.specsSummaryLine),
              ],
              const SizedBox(height: 12),
              if (canWrite)
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        _openReplaceWizard(comp);
                      },
                      icon: const Icon(Icons.swap_horiz_rounded, size: 17),
                      label: const Text('Заменить / модернизировать'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        if (comp.id != null) {
                          await _saveSchematicChange(
                            (service) => service.updateSchematicPin(
                              comp.id!,
                              ifUnmodifiedSince: comp.updatedAt,
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.location_off_outlined, size: 17),
                      label: const Text('Снять пин'),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildComponentsTab(
    BuildContext context,
    EquipmentUnitDetailModel detail,
    bool canWrite,
    bool canDelete,
  ) {
    final comps = detail.components;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            if (canWrite)
              FilledButton.icon(
                key: const ValueKey('unit_add_component_btn'),
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF0D9488)),
                onPressed: () => _openComponentForm(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Добавить запчасть'),
              ),
            const Spacer(),
            FilterChip(
              label: const Text('Архив'),
              selected: _includeArchived,
              onSelected: (v) {
                setState(() => _includeArchived = v);
                _loadDetail();
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (comps.isEmpty)
          const Padding(
            padding: EdgeInsets.all(20),
            child: Center(child: Text('Узлы и запчасти ещё не добавлены.')),
          )
        else
          for (final c in comps) _buildComponentCard(context, c, canWrite, canDelete),
      ],
    );
  }

  Widget _buildComponentCard(
    BuildContext context,
    EquipmentComponentModel c,
    bool canWrite,
    bool canDelete,
  ) {
    final stColor = EquipmentCatalogs.componentStatusColor(c.status);
    final cs = Theme.of(context).colorScheme;

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: c.status == 'faulty'
              ? const Color(0xFFDC2626).withValues(alpha: 0.6)
              : AppTheme.glassBorder(context),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  EquipmentCatalogs.componentCategoryIcon(c.category),
                  size: 19,
                  color: stColor,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    c.slotName,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IosStatusPill(
                  label: EquipmentCatalogs.componentStatusLabels[c.status] ?? c.status,
                  color: stColor,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              [
                EquipmentCatalogs.componentCategoryLabels[c.category] ?? c.category,
                if (c.manufacturer != null && c.manufacturer!.isNotEmpty)
                  c.manufacturer!,
                if (c.model != null && c.model!.isNotEmpty) c.model!,
                if (c.articleSku != null && c.articleSku!.isNotEmpty)
                  'SKU: ${c.articleSku}',
              ].join(' • '),
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
            if (c.specsSummaryLine.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                c.specsSummaryLine,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            ],
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (c.failuresCount1y > 0)
                  _SmallTag(
                    label: 'Отказов за год: ${c.failuresCount1y}',
                    color: const Color(0xFFD97706),
                  ),
                if (c.isVerificationOverdue)
                  const _SmallTag(
                    label: 'Поверка просрочена',
                    color: Color(0xFFDC2626),
                  )
                else if (c.isVerificationDueSoon)
                  const _SmallTag(
                    label: 'Скоро поверка (≤30д)',
                    color: Color(0xFFD97706),
                  ),
                if (c.hasSchematicPin)
                  const _SmallTag(
                    label: 'Есть пин на схеме',
                    color: Color(0xFF0D9488),
                  ),
              ],
            ),
            if (canWrite && !c.isArchived) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.tonalIcon(
                    key: ValueKey('replace_comp_btn_${c.id ?? c.localUuid}'),
                    onPressed: () => _openReplaceWizard(c),
                    icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                    label: const Text('Заменить / модернизировать'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _openComponentForm(existing: c),
                    icon: const Icon(Icons.edit_outlined, size: 15),
                    label: const Text('Правка'),
                  ),
                  if (canDelete && c.id != null)
                    IconButton(
                      tooltip: 'Удалить',
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        size: 18,
                        color: Color(0xFFDC2626),
                      ),
                      onPressed: () async {
                        await ref
                            .read(equipmentServiceProvider)
                            .deleteComponent(c.id!);
                        await _loadDetail();
                        _notifyChanged();
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryTab(
    BuildContext context,
    List<EquipmentChangeLogModel> logs,
  ) {
    if (logs.isEmpty) {
      return const Center(child: Text('История замен и модернизаций пуста.'));
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: logs.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (ctx, i) {
        final l = logs[i];
        final col = EquipmentCatalogs.eventTypeColor(l.eventType);
        final dt = DateTime.tryParse(l.performedAt)?.toLocal();
        final dateStr = dt != null
            ? '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year} '
                '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}'
            : l.performedAt;

        return Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: AppTheme.glassBorder(context)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IosStatusPill(
                      label: EquipmentCatalogs.changeEventLabels[l.eventType] ??
                          l.eventType,
                      color: col,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l.componentSlotName ?? l.equipmentUnitName ?? 'Событие',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Text(
                      dateStr,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
                if (l.changesDiff.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: l.changesDiff
                        .map(
                          (d) => _SmallTag(
                            label: d.formatText(),
                            color: col,
                          ),
                        )
                        .toList(),
                  ),
                ],
                if (l.powerImpactSummary != null &&
                    l.powerImpactSummary!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    l.powerImpactSummary!,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: col,
                    ),
                  ),
                ],
                if (l.notes != null && l.notes!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(l.notes!, style: const TextStyle(fontSize: 12.5)),
                ],
                const SizedBox(height: 4),
                Text(
                  [
                    if (l.reason != null)
                      'Причина: ${EquipmentCatalogs.changeReasonLabels[l.reason!] ?? l.reason}',
                    if (l.oldPartDisposition != null)
                      'Старая: ${EquipmentCatalogs.dispositionLabels[l.oldPartDisposition!] ?? l.oldPartDisposition}',
                    if (l.incidentId != null) 'Инцидент #${l.incidentId}',
                    if (l.performedByName != null) l.performedByName!,
                  ].join(' • '),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SmallTag extends StatelessWidget {
  final String label;
  final Color color;

  const _SmallTag({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _CreateEquipmentUnitDialog extends ConsumerStatefulWidget {
  final int boilerHouseId;

  const _CreateEquipmentUnitDialog({required this.boilerHouseId});

  @override
  ConsumerState<_CreateEquipmentUnitDialog> createState() =>
      _CreateEquipmentUnitDialogState();
}

class _CreateEquipmentUnitDialogState
    extends ConsumerState<_CreateEquipmentUnitDialog> {
  final _nameCtrl = TextEditingController();
  final _modelCtrl = TextEditingController();
  final _ratedMwCtrl = TextEditingController();
  String _unitType = 'boiler';
  String _status = 'active';
  String _fuelType = 'natural_gas';
  bool _saving = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _modelCtrl.dispose();
    _ratedMwCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) return;
    setState(() => _saving = true);
    try {
      final mw = double.tryParse(_ratedMwCtrl.text.trim().replaceAll(',', '.'));
      final unit = BoilerEquipmentUnitModel(
        localUuid: const Uuid().v4(),
        boilerHouseId: widget.boilerHouseId,
        unitType: _unitType,
        name: name,
        model: _modelCtrl.text.trim().isEmpty ? null : _modelCtrl.text.trim(),
        status: _status,
        fuelType: _unitType == 'boiler' ? _fuelType : null,
        ratedThermalPowerMw: mw,
        actualThermalPowerMw: mw,
      );
      final created = await ref.read(equipmentServiceProvider).createUnit(unit);
      if (mounted) Navigator.of(context).pop(created);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка создания: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Новый котёл / группа оборудования'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _unitType,
              decoration: const InputDecoration(
                labelText: 'Тип агрегата',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: EquipmentCatalogs.unitTypeLabels.entries
                  .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _unitType = v);
              },
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _nameCtrl,
              decoration: InputDecoration(
                labelText: 'Название *',
                hintText: _unitType == 'boiler' ? 'Котёл №3' : 'Насосная группа',
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _modelCtrl,
              decoration: const InputDecoration(
                labelText: 'Марка / модель',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _status,
              decoration: const InputDecoration(
                labelText: 'Статус',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: EquipmentCatalogs.unitStatusLabels.entries
                  .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _status = v);
              },
            ),
            if (_unitType == 'boiler') ...[
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _fuelType,
                decoration: const InputDecoration(
                  labelText: 'Вид топлива',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: EquipmentCatalogs.fuelTypeLabels.entries
                    .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _fuelType = v);
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _ratedMwCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Тепловая мощность (МВт)',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('Создать'),
        ),
      ],
    );
  }
}

class _EditUnitPassportDialog extends ConsumerStatefulWidget {
  final BoilerEquipmentUnitModel unit;

  const _EditUnitPassportDialog({required this.unit});

  @override
  ConsumerState<_EditUnitPassportDialog> createState() =>
      _EditUnitPassportDialogState();
}

class _EditUnitPassportDialogState
    extends ConsumerState<_EditUnitPassportDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _manufacturerCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _serialCtrl;
  late final TextEditingController _ratedMwCtrl;
  late final TextEditingController _actualMwCtrl;
  late final TextEditingController _effCtrl;
  late final TextEditingController _pressCtrl;
  late final TextEditingController _notesCtrl;
  late String _status;
  String? _fuelType;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final u = widget.unit;
    _nameCtrl = TextEditingController(text: u.name);
    _manufacturerCtrl = TextEditingController(text: u.manufacturer ?? '');
    _modelCtrl = TextEditingController(text: u.model ?? '');
    _serialCtrl = TextEditingController(text: u.serialNumber ?? '');
    _ratedMwCtrl = TextEditingController(
      text: u.ratedThermalPowerMw?.toString() ?? '',
    );
    _actualMwCtrl = TextEditingController(
      text: u.actualThermalPowerMw?.toString() ?? '',
    );
    _effCtrl = TextEditingController(
      text: u.efficiencyPercent?.toString() ?? '',
    );
    _pressCtrl = TextEditingController(
      text: u.workingPressureMpa?.toString() ?? '',
    );
    _notesCtrl = TextEditingController(text: u.notes ?? '');
    _status = u.status;
    _fuelType = u.fuelType;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _manufacturerCtrl.dispose();
    _modelCtrl.dispose();
    _serialCtrl.dispose();
    _ratedMwCtrl.dispose();
    _actualMwCtrl.dispose();
    _effCtrl.dispose();
    _pressCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (widget.unit.id == null) return;
    setState(() => _saving = true);
    try {
      double? p(TextEditingController c) =>
          double.tryParse(c.text.trim().replaceAll(',', '.'));
      await ref.read(equipmentServiceProvider).updateUnit(
            widget.unit.id!,
            {
              'name': _nameCtrl.text.trim(),
              'manufacturer': _manufacturerCtrl.text.trim(),
              'model': _modelCtrl.text.trim(),
              'serial_number': _serialCtrl.text.trim(),
              'status': _status,
              if (_fuelType != null) 'fuel_type': _fuelType,
              if (p(_ratedMwCtrl) != null) 'rated_thermal_power_mw': p(_ratedMwCtrl),
              if (p(_actualMwCtrl) != null)
                'actual_thermal_power_mw': p(_actualMwCtrl),
              if (p(_effCtrl) != null) 'efficiency_percent': p(_effCtrl),
              if (p(_pressCtrl) != null) 'working_pressure_mpa': p(_pressCtrl),
              'notes': _notesCtrl.text.trim(),
            },
            ifUnmodifiedSince: widget.unit.updatedAt,
          );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка сохранения: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Редактировать паспорт агрегата'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Название',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _status,
                decoration: const InputDecoration(
                  labelText: 'Статус',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: EquipmentCatalogs.unitStatusLabels.entries
                    .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _status = v);
                },
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _manufacturerCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Производитель',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _modelCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Модель',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _serialCtrl,
                decoration: const InputDecoration(
                  labelText: 'Серийный №',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              if (widget.unit.isBoiler) ...[
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: _fuelType,
                  decoration: const InputDecoration(
                    labelText: 'Вид топлива',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: EquipmentCatalogs.fuelTypeLabels.entries
                      .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                      .toList(),
                  onChanged: (v) => setState(() => _fuelType = v),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _ratedMwCtrl,
                        keyboardType:
                            const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'Паспорт (МВт)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _actualMwCtrl,
                        keyboardType:
                            const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'Факт (МВт)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _effCtrl,
                        keyboardType:
                            const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'КПД (%)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _pressCtrl,
                        keyboardType:
                            const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'Давление (МПа)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              TextField(
                controller: _notesCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Примечания',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}

class _ComponentFormDialog extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final int unitId;
  final EquipmentComponentModel? existing;

  const _ComponentFormDialog({
    required this.boilerHouseId,
    required this.unitId,
    this.existing,
  });

  @override
  ConsumerState<_ComponentFormDialog> createState() =>
      _ComponentFormDialogState();
}

class _ComponentFormDialogState extends ConsumerState<_ComponentFormDialog> {
  late final TextEditingController _slotCtrl;
  late final TextEditingController _manufacturerCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _skuCtrl;
  late final TextEditingController _serialCtrl;
  late final TextEditingController _thermalKwCtrl;
  late final TextEditingController _electricKwCtrl;
  late final TextEditingController _flowCtrl;
  late final TextEditingController _headCtrl;
  late final TextEditingController _dnCtrl;
  late final TextEditingController _notesCtrl;
  late String _category;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _category = e?.category ?? 'burner';
    _slotCtrl = TextEditingController(text: e?.slotName ?? '');
    _manufacturerCtrl = TextEditingController(text: e?.manufacturer ?? '');
    _modelCtrl = TextEditingController(text: e?.model ?? '');
    _skuCtrl = TextEditingController(text: e?.articleSku ?? '');
    _serialCtrl = TextEditingController(text: e?.serialNumber ?? '');
    _thermalKwCtrl =
        TextEditingController(text: e?.thermalPowerKw?.toString() ?? '');
    _electricKwCtrl =
        TextEditingController(text: e?.electricPowerKw?.toString() ?? '');
    _flowCtrl = TextEditingController(text: e?.flowRateM3H?.toString() ?? '');
    _headCtrl = TextEditingController(text: e?.headM?.toString() ?? '');
    _dnCtrl = TextEditingController(text: e?.dnMm?.toString() ?? '');
    _notesCtrl = TextEditingController(text: e?.notes ?? '');
  }

  @override
  void dispose() {
    _slotCtrl.dispose();
    _manufacturerCtrl.dispose();
    _modelCtrl.dispose();
    _skuCtrl.dispose();
    _serialCtrl.dispose();
    _thermalKwCtrl.dispose();
    _electricKwCtrl.dispose();
    _flowCtrl.dispose();
    _headCtrl.dispose();
    _dnCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final slot = _slotCtrl.text.trim();
    if (slot.isEmpty) return;
    setState(() => _saving = true);
    double? pd(TextEditingController c) =>
        double.tryParse(c.text.trim().replaceAll(',', '.'));
    int? pi(TextEditingController c) => int.tryParse(c.text.trim());

    try {
      final svc = ref.read(equipmentServiceProvider);
      if (widget.existing != null && widget.existing!.id != null) {
        await svc.updateComponent(
          widget.existing!.id!,
          {
            'slot_name': slot,
            'category': _category,
            'manufacturer': _manufacturerCtrl.text.trim(),
            'model': _modelCtrl.text.trim(),
            'article_sku': _skuCtrl.text.trim(),
            'serial_number': _serialCtrl.text.trim(),
            if (pd(_thermalKwCtrl) != null) 'thermal_power_kw': pd(_thermalKwCtrl),
            if (pd(_electricKwCtrl) != null)
              'electric_power_kw': pd(_electricKwCtrl),
            if (pd(_flowCtrl) != null) 'flow_rate_m3_h': pd(_flowCtrl),
            if (pd(_headCtrl) != null) 'head_m': pd(_headCtrl),
            if (pi(_dnCtrl) != null) 'dn_mm': pi(_dnCtrl),
            'notes': _notesCtrl.text.trim(),
          },
          ifUnmodifiedSince: widget.existing!.updatedAt,
        );
      } else {
        await svc.createComponent(
          EquipmentComponentModel(
            localUuid: const Uuid().v4(),
            boilerHouseId: widget.boilerHouseId,
            equipmentUnitId: widget.unitId,
            slotName: slot,
            category: _category,
            manufacturer: _manufacturerCtrl.text.trim().isEmpty
                ? null
                : _manufacturerCtrl.text.trim(),
            model: _modelCtrl.text.trim().isEmpty ? null : _modelCtrl.text.trim(),
            articleSku:
                _skuCtrl.text.trim().isEmpty ? null : _skuCtrl.text.trim(),
            serialNumber: _serialCtrl.text.trim().isEmpty
                ? null
                : _serialCtrl.text.trim(),
            thermalPowerKw: pd(_thermalKwCtrl),
            electricPowerKw: pd(_electricKwCtrl),
            flowRateM3H: pd(_flowCtrl),
            headM: pd(_headCtrl),
            dnMm: pi(_dnCtrl),
            notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          ),
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка сохранения запчасти: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.existing != null;
    return AlertDialog(
      title: Text(isEdit ? 'Правка характеристик детали' : 'Новая запчасть / узел'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _slotCtrl,
                decoration: const InputDecoration(
                  labelText: 'Позиция / слот * (напр. Основная горелка)',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _category,
                decoration: const InputDecoration(
                  labelText: 'Категория',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: EquipmentCatalogs.componentCategoryLabels.entries
                    .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _category = v);
                },
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _manufacturerCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Производитель',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _modelCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Модель',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _skuCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Артикул (SKU)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _serialCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Серийный №',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _thermalKwCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Тепл. кВт',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _electricKwCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Эл. кВт',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _flowCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Подача м³/ч',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _headCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Напор м',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _dnCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Ду мм',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _notesCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Примечания',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
