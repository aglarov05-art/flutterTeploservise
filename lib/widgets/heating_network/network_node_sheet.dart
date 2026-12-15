/// Карточка узла тепловой сети / Тепловой камеры (ТК):
/// - маркировка (`ТК-14`, `УП-3`, `Стык-7`), тип узла и состояние строительной части;
/// - интерактивный список запорной арматуры (тип, Ду, состояние, Открыта/Закрыта);
/// - оснащение (спускники, воздушники, манометры), фото камеры и кнопка
///   `+ Продолжить / ответвить трассу от узла`.
library;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../models/heating_network_models.dart';
import '../../providers/connectivity_provider.dart';
import '../../repositories/sync_repository.dart';
import '../../services/heating_network_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../utils/heating_network_styles.dart';
import '../live_conflict_guard.dart';

class NetworkNodeSheetResult {
  final NetworkNodeModel savedNode;
  final bool continueFromHere;

  const NetworkNodeSheetResult({
    required this.savedNode,
    this.continueFromHere = false,
  });
}

class NetworkNodeSheet extends ConsumerStatefulWidget {
  final NetworkNodeModel node;
  final bool canWrite;
  final List<PipeSegmentModel> adjacentSegments;
  final List<NetworkNodeModel> allNodes;
  final VoidCallback? onDelete;
  final VoidCallback? onCreateIncidentHere;

  const NetworkNodeSheet({
    super.key,
    required this.node,
    required this.canWrite,
    this.adjacentSegments = const [],
    this.allNodes = const [],
    this.onDelete,
    this.onCreateIncidentHere,
  });

  @override
  ConsumerState<NetworkNodeSheet> createState() => _NetworkNodeSheetState();
}

class _NetworkNodeSheetState extends ConsumerState<NetworkNodeSheet>
    with RealtimeScreenMixin<NetworkNodeSheet> {
  late NetworkNodeModel _source;
  int _photosRequest = 0;
  static const _uuid = Uuid();

  late TextEditingController _nameCtrl;
  late TextEditingController _notesCtrl;
  late TextEditingController _abrisNotesCtrl;
  late TextEditingController _balanceBoundaryCtrl;
  late TextEditingController _lastServiceDateCtrl;
  late NetworkNodeType _nodeType;
  NetworkNodeCondition? _condition;
  late List<ValveItem> _valves;
  late NodeEquipment _equipment;
  late List<AbrisItem> _abris;

  bool _loadingPhotos = false;
  bool _documentsFailed = false;
  bool _uploadingPhoto = false;
  bool _uploadingAct = false;
  List<HeatingNetworkPhotoModel> _photos = const [];
  List<HeatingNetworkPhotoModel> _balanceActs = const [];
  LiveConflictController? _conflictCtrl;

  @override
  void initState() {
    super.initState();
    _source = widget.node;
    _nameCtrl = TextEditingController(text: widget.node.name ?? '');
    _notesCtrl = TextEditingController(text: widget.node.notes ?? '');
    _abrisNotesCtrl = TextEditingController(text: widget.node.abrisNotes ?? '');
    _balanceBoundaryCtrl = TextEditingController(text: widget.node.balanceBoundaryPoint ?? '');
    _lastServiceDateCtrl = TextEditingController(text: widget.node.equipment.lastServiceDate ?? '');
    _applyModelFields(widget.node);

    if (widget.node.backendId != null && widget.node.backendId! > 0) {
      _conflictCtrl = LiveConflictController(
        entityType: 'network_node',
        entityId: widget.node.backendId!,
        initialVersion: widget.node.updatedAt,
        detectChanges: true,
        readCurrentValues: _currentValues,
        onCleanPatch: _applyPatch,
        reloadSnapshot: () async {
          final records = await ref.read(syncRepositoryProvider).getActiveNetworkNodes();
          final item = records.where((record) => record.backendId == _source.backendId).firstOrNull;
          return item == null ? null : _snapshot(item);
        },
      )..attach(ref.read(realtimeEventBusProvider), ref: ref);
    }

    if (widget.node.backendId != null && widget.node.backendId! > 0) {
      subscribeRealtime(
        const {'heating_network_photo'},
        where: (e) {
          final id = e.entityData?['network_node_id'] ?? e.changes?['network_node_id'] ??
              (e.parentType == 'network_node' ? e.parentId : null);
          return id == null ? e.parentType != 'pipe_segment' : id.toString() == _source.backendId.toString();
        },
        onEvents: (_) => _loadPhotos(),
      );
      _loadPhotos();
    }
  }

  Map<String, dynamic> _snapshot(NetworkNodeModel value) => {
      ...value.toBatchJson(),
      'id': value.backendId,
      'updated_at': value.updatedAt,
      'photos_count': value.photosCount,
      'balance_acts_count': value.balanceActsCount,
  };

  Map<String, dynamic> _currentValues() => {
    ..._buildResultModel().toBatchJson(),
    'name': _nameCtrl.text.trim(),
    'notes': _notesCtrl.text.trim(),
    'abris_notes': _abrisNotesCtrl.text.trim(),
    'balance_boundary_point': _balanceBoundaryCtrl.text.trim(),
  };

  void _applyPatch(Map<String, dynamic> fields) {
    if (!mounted || fields.isEmpty) return;
    setState(() {
      _source = NetworkNodeModel.fromJson({..._snapshot(_source), ...fields});
      _applyModelFields(_source, changed: fields.keys.toSet());
    });
  }

  void _applyModelFields(NetworkNodeModel n, {Set<String>? changed}) {
    if (changed == null || changed.contains('name')) {
      _nameCtrl.text = n.name ?? '';
    }
    if (changed == null || changed.contains('notes')) {
      _notesCtrl.text = n.notes ?? '';
    }
    if (changed == null || changed.contains('abris_notes')) {
      _abrisNotesCtrl.text = n.abrisNotes ?? '';
    }
    if (changed == null || changed.contains('balance_boundary_point')) {
      _balanceBoundaryCtrl.text = n.balanceBoundaryPoint ?? '';
    }
    if (changed == null || changed.contains('equipment_data')) {
      _lastServiceDateCtrl.text = n.equipment.lastServiceDate ?? '';
    }
    if (changed == null || changed.contains('node_type')) {
      _nodeType = n.nodeType;
    }
    if (changed == null || changed.contains('condition')) {
      _condition = n.condition;
    }
    if (changed == null || changed.contains('valves_data')) {
      _valves = List<ValveItem>.from(n.valves);
    }
    if (changed == null || changed.contains('equipment_data')) {
      _equipment = n.equipment;
    }
    if (changed == null || changed.contains('abris_data')) {
      _abris = List<AbrisItem>.from(n.abris);
    }
  }

  @override
  void dispose() {
    _conflictCtrl?.dispose();
    _nameCtrl.dispose();
    _notesCtrl.dispose();
    _abrisNotesCtrl.dispose();
    _balanceBoundaryCtrl.dispose();
    _lastServiceDateCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPhotos() async {
    final request = ++_photosRequest;
    final nid = widget.node.backendId;
    if (nid == null || nid <= 0) return;
    setState(() => _loadingPhotos = true);
    try {
      final list = await ref.read(heatingNetworkServiceProvider).listNodePhotos(nid);
      if (mounted && request == _photosRequest) {
        setState(() {
          _documentsFailed = false;
          _photos = list.where((p) => p.documentType != NetworkDocumentType.balanceAct).toList();
          _balanceActs = list.where((p) => p.documentType == NetworkDocumentType.balanceAct).toList();
        });
      }
    } catch (_) {
      if (mounted && request == _photosRequest) setState(() => _documentsFailed = true);
    } finally {
      if (mounted && request == _photosRequest) setState(() => _loadingPhotos = false);
    }
  }

  Future<void> _pickAndUploadBalanceAct() async {
    final result = await FilePicker.pickFiles(
      withData: true,
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp'],
    );
    if (result == null || result.files.isEmpty || !mounted) return;
    final picked = result.files.first;
    final bytes = picked.bytes;
    if (bytes == null || bytes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось прочитать содержимое файла')),
      );
      return;
    }

    final fileName = picked.name.isNotEmpty ? picked.name : 'balance_act.pdf';
    final isPdf = fileName.toLowerCase().endsWith('.pdf');
    final contentType = isPdf ? 'application/pdf' : 'image/jpeg';

    setState(() => _uploadingAct = true);
    try {
      final isOffline = ref.read(isOfflineProvider);
      final nid = widget.node.backendId;
      if (!isOffline && nid != null && nid > 0) {
        final uploaded = await ref.read(heatingNetworkServiceProvider).uploadNodePhotoBytes(
              nodeId: nid,
              bytes: bytes,
              filename: fileName,
              caption: 'Акт БП/ЭО: $fileName',
              documentType: NetworkDocumentType.balanceAct,
            );
        if (mounted) setState(() => _balanceActs = [uploaded, ..._balanceActs]);
      } else {
        await ref.read(syncRepositoryProvider).queueNetworkPhotoUpload(
              targetType: 'network_node',
              targetLocalUuid: widget.node.localUuid,
              targetBackendId: nid,
              bytes: bytes,
              fileName: fileName,
              caption: 'Акт БП/ЭО: $fileName',
              documentType: NetworkDocumentType.balanceAct,
              contentType: contentType,
            );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Акт БП/ЭО добавлен в очередь синхронизации')),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка загрузки Акта БП/ЭО: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _uploadingAct = false);
    }
  }

  Future<void> _deleteBalanceAct(HeatingNetworkPhotoModel doc) async {
    try {
      await ref.read(heatingNetworkServiceProvider).deletePhoto(doc.id);
      if (mounted) {
        setState(() => _balanceActs = _balanceActs.where((p) => p.id != doc.id).toList());
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить документ: $e')),
        );
      }
    }
  }

  Future<void> _openDocumentUrl(HeatingNetworkPhotoModel doc) async {
    final uri = Uri.tryParse(doc.url);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _showAbrisDialog({AbrisItem? existing, int? editIndex}) async {
    String refText = existing?.reference ?? '';
    String distText = existing != null ? existing.distanceM.toStringAsFixed(1) : '';
    String noteText = existing?.note ?? '';

    final saved = await showDialog<AbrisItem>(
      context: context,
      builder: (ctx) {
        String? errorText;
        return StatefulBuilder(
          builder: (ctx, setDlgState) {
            return AlertDialog(
              title: Text(existing == null ? 'Добавить ориентир (абрис)' : 'Редактировать ориентир'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      key: const ValueKey('abris_reference_input'),
                      initialValue: refText,
                      onChanged: (v) => refText = v,
                      decoration: const InputDecoration(
                        labelText: 'Ориентир (напр. Угол дома ул. Ленина, 12)',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      key: const ValueKey('abris_distance_input'),
                      initialValue: distText,
                      onChanged: (v) => distText = v,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        labelText: 'Расстояние (м)',
                        hintText: '4.5',
                        errorText: errorText,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      key: const ValueKey('abris_note_input'),
                      initialValue: noteText,
                      onChanged: (v) => noteText = v,
                      decoration: const InputDecoration(
                        labelText: 'Примечание (напр. от южного угла)',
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
                  key: const ValueKey('abris_save_btn'),
                  onPressed: () {
                    final cleanedRef = refText.trim();
                    final dist = double.tryParse(distText.replaceAll(',', '.').trim());
                    if (cleanedRef.isEmpty || dist == null || dist < 0) {
                      setDlgState(() => errorText = 'Укажите ориентир и расстояние ≥ 0 м');
                      return;
                    }
                    Navigator.pop(
                      ctx,
                      AbrisItem(
                        reference: cleanedRef,
                        distanceM: dist,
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
        if (editIndex != null && editIndex >= 0 && editIndex < _abris.length) {
          _abris[editIndex] = saved;
        } else {
          _abris.add(saved);
        }
      });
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
      final nid = widget.node.backendId;
      if (!isOffline && nid != null && nid > 0) {
        final uploaded = await ref.read(heatingNetworkServiceProvider).uploadNodePhotoBytes(
              nodeId: nid,
              bytes: bytes,
              filename: picked.name.isNotEmpty ? picked.name : 'tk_photo.jpg',
            );
        if (mounted) setState(() => _photos = [uploaded, ..._photos]);
      } else {
        await ref.read(syncRepositoryProvider).queueNetworkPhotoUpload(
              targetType: 'network_node',
              targetLocalUuid: widget.node.localUuid,
              targetBackendId: nid,
              bytes: bytes,
              fileName: picked.name.isNotEmpty ? picked.name : 'tk_photo.jpg',
            );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Фото ТК добавлено в очередь синхронизации')),
          );
        }
      }
    } finally {
      if (mounted) setState(() => _uploadingPhoto = false);
    }
  }

  String _adjacentBranchLabel(PipeSegmentModel seg) {
    final otherNodeUuid = seg.startNodeLocalUuid == widget.node.localUuid
        ? seg.endNodeLocalUuid
        : seg.startNodeLocalUuid;
    String? otherNodeName;
    for (final n in widget.allNodes) {
      if (n.localUuid == otherNodeUuid) {
        otherNodeName = n.displayName;
        break;
      }
    }
    final dn = seg.dnSupplyMm != null ? ', Ду${seg.dnSupplyMm}' : '';
    if (otherNodeName != null && otherNodeName.isNotEmpty) {
      return '→ в сторону $otherNodeName$dn';
    }
    final segName = (seg.name ?? '').trim();
    if (segName.isNotEmpty) {
      return '→ $segName$dn';
    }
    return '→ Участок${seg.backendId != null ? ' #${seg.backendId}' : ''}$dn';
  }

  String? _resolveValveBranchLabel(ValveItem v) {
    if (!v.hasSegmentBinding) return null;
    for (final s in widget.adjacentSegments) {
      if ((v.pipeSegmentLocalUuid != null && s.localUuid == v.pipeSegmentLocalUuid) ||
          (v.pipeSegmentId != null && s.backendId == v.pipeSegmentId)) {
        return _adjacentBranchLabel(s);
      }
    }
    if (v.pipeSegmentId != null) return '→ Участок #${v.pipeSegmentId}';
    return '→ Привязанная ветка';
  }

  Future<void> _showValveDialog({ValveItem? existing, int? editIndex}) async {
    ValveType type = existing?.type ?? ValveType.gateValve;
    int dnMm = existing?.dnMm ?? 150;
    ValveState valveState = existing?.state ?? ValveState.holds;
    bool isOpen = existing?.isOpen ?? true;
    ValveLineRole lineRole = existing?.lineRole ?? ValveLineRole.both;
    PipeContour? contour = existing?.contour;
    String? selectedSegUuid = existing?.pipeSegmentLocalUuid;
    if (selectedSegUuid == null && existing?.pipeSegmentId != null) {
      for (final s in widget.adjacentSegments) {
        if (s.backendId == existing!.pipeSegmentId) {
          selectedSegUuid = s.localUuid;
          break;
        }
      }
    }
    final validUuids = widget.adjacentSegments.map((s) => s.localUuid).toSet();
    if (selectedSegUuid != null && !validUuids.contains(selectedSegUuid)) {
      selectedSegUuid = null;
    }
    final labelCtrl = TextEditingController(text: existing?.label ?? '');

    final saved = await showDialog<ValveItem>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDlgState) {
            return AlertDialog(
              title: Text(existing == null ? 'Добавить запорную арматуру' : 'Редактировать задвижку'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.adjacentSegments.isNotEmpty) ...[
                      DropdownButtonFormField<String?>(
                        key: const ValueKey('valve_branch_dropdown'),
                        initialValue: selectedSegUuid,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Ветка (привязка к сегменту)',
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('Вся камера (без привязки к ветке)'),
                          ),
                          ...widget.adjacentSegments.map(
                            (seg) => DropdownMenuItem<String?>(
                              value: seg.localUuid,
                              child: Text(
                                _adjacentBranchLabel(seg),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                        onChanged: (v) {
                          setDlgState(() {
                            selectedSegUuid = v;
                            if (v != null) {
                              for (final s in widget.adjacentSegments) {
                                if (s.localUuid == v) {
                                  if (s.dnSupplyMm != null && kAllowedDnMm.contains(s.dnSupplyMm)) {
                                    dnMm = s.dnSupplyMm!;
                                  }
                                  if (contour == null && s.contour != PipeContour.combined) {
                                    contour = s.contour;
                                  }
                                  break;
                                }
                              }
                            }
                          });
                        },
                      ),
                      const SizedBox(height: 10),
                    ],
                    DropdownButtonFormField<ValveType>(
                      initialValue: type,
                      decoration: const InputDecoration(labelText: 'Тип арматуры'),
                      items: ValveType.values
                          .map((t) => DropdownMenuItem(value: t, child: Text(t.title)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDlgState(() => type = v);
                      },
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int>(
                      initialValue: dnMm,
                      decoration: const InputDecoration(labelText: 'Диаметр Ду (мм)'),
                      items: kAllowedDnMm
                          .map((d) => DropdownMenuItem(value: d, child: Text('Ду$d')))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDlgState(() => dnMm = v);
                      },
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Труба (подача / обратка)',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: ValveLineRole.values.map((role) {
                        return ChoiceChip(
                          label: Text(role.shortTitle, style: const TextStyle(fontSize: 12)),
                          selected: lineRole == role,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setDlgState(() => lineRole = role),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Контур (опционально)',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        ChoiceChip(
                          label: const Text('Любой', style: TextStyle(fontSize: 12)),
                          selected: contour == null,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setDlgState(() => contour = null),
                        ),
                        ...PipeContour.values.map((c) {
                          return ChoiceChip(
                            label: Text(c.shortTitle, style: const TextStyle(fontSize: 12)),
                            selected: contour == c,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => setDlgState(() => contour = c),
                          );
                        }),
                      ],
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<ValveState>(
                      initialValue: valveState,
                      decoration: const InputDecoration(labelText: 'Состояние'),
                      items: ValveState.values
                          .map((s) => DropdownMenuItem(value: s, child: Text(s.title)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDlgState(() => valveState = v);
                      },
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(isOpen ? 'Положение: Открыта' : 'Положение: Закрыта'),
                      value: isOpen,
                      onChanged: (v) => setDlgState(() => isOpen = v),
                    ),
                    TextField(
                      controller: labelCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Подпись (напр. Подача на ул. Ленина)',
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
                  onPressed: () {
                    int? matchedSegId;
                    if (selectedSegUuid != null) {
                      for (final s in widget.adjacentSegments) {
                        if (s.localUuid == selectedSegUuid) {
                          matchedSegId = s.backendId;
                          break;
                        }
                      }
                    }
                    Navigator.pop(
                      ctx,
                      ValveItem(
                        id: existing?.id ?? _uuid.v4(),
                        type: type,
                        dnMm: dnMm,
                        state: valveState,
                        isOpen: isOpen,
                        label: labelCtrl.text.trim().isEmpty ? null : labelCtrl.text.trim(),
                        pipeSegmentId: matchedSegId,
                        pipeSegmentLocalUuid: selectedSegUuid,
                        lineRole: lineRole,
                        contour: contour,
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
    labelCtrl.dispose();
    if (saved != null && mounted) {
      setState(() {
        if (editIndex != null && editIndex >= 0 && editIndex < _valves.length) {
          _valves[editIndex] = saved;
        } else {
          _valves.add(saved);
        }
      });
    }
  }

  NetworkNodeModel _buildResultModel() {
    final lastService = _lastServiceDateCtrl.text.trim();
    final equip = _equipment.copyWith(
      lastServiceDate: lastService.isEmpty ? null : lastService,
      clearLastServiceDate: lastService.isEmpty,
    );
    final abrisNotes = _abrisNotesCtrl.text.trim();
    final balanceBoundary = _balanceBoundaryCtrl.text.trim();

    return _source.copyWith(
      updatedAt: _conflictCtrl?.baseVersion,
      nodeType: _nodeType,
      name: _nameCtrl.text.trim().isEmpty ? _source.name : _nameCtrl.text.trim(),
      condition: _condition,
      valves: _valves,
      equipment: equip,
      abris: _abris,
      abrisNotes: abrisNotes.isEmpty ? null : abrisNotes,
      clearAbrisNotes: abrisNotes.isEmpty,
      balanceBoundaryPoint: balanceBoundary.isEmpty ? null : balanceBoundary,
      clearBalanceBoundaryPoint: balanceBoundary.isEmpty,
      notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
    );
  }

  void _submit({required bool continueFromHere}) {
    if (_conflictCtrl?.hasWarning == true) return;
    HapticFeedback.selectionClick();
    Navigator.pop(
      context,
      NetworkNodeSheetResult(
        savedNode: _buildResultModel(),
        continueFromHere: continueFromHere,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final readOnly = !widget.canWrite;

    return DraggableScrollableSheet(
      initialChildSize: 0.84,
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
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Icon(
                      _nodeHeaderIcon(_nodeType),
                      color: _nodeHeaderColor(_nodeType),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _source.displayName,
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          Text(
                            '${_nodeType.title} • ${_source.latitude.toStringAsFixed(5)}, ${_source.longitude.toStringAsFixed(5)}',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    if (widget.canWrite && widget.onDelete != null)
                      IconButton(
                        tooltip: 'Удалить узел',
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          color: HeatingNetworkPalette.emergencyFull,
                        ),
                        onPressed: () {
                          Navigator.pop(context);
                          widget.onDelete!();
                        },
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  children: [
                    if (_conflictCtrl != null)
                      LiveConflictBanner(
                        controller: _conflictCtrl!,
                        entityLabel: 'Узел теплосети',
                        onCloseDeleted: () => Navigator.pop(context),
                      ),
                    if (widget.onCreateIncidentHere != null) ...[
                      Align(
                        alignment: Alignment.centerLeft,
                        child: ActionChip(
                          avatar: const Icon(
                            Icons.bolt_rounded,
                            size: 16,
                            color: HeatingNetworkPalette.emergencyFull,
                          ),
                          label: const Text('Создать инцидент в этом узле'),
                          onPressed: () {
                            Navigator.pop(context);
                            widget.onCreateIncidentHere!();
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    TextField(
                      controller: _nameCtrl,
                      readOnly: readOnly,
                      decoration: const InputDecoration(
                        labelText: 'Номер / маркировка (напр. ТК-14, Стык-7)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),

                    Text(
                      'Тип узла',
                      style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: NetworkNodeType.values.map((t) {
                        return ChoiceChip(
                          key: ValueKey('node_type_chip_${t.wire}'),
                          label: Text(t.shortTitle),
                          selected: _nodeType == t,
                          visualDensity: VisualDensity.compact,
                          onSelected: readOnly ? null : (_) => setState(() => _nodeType = t),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _nodeTypePlainDescription(_nodeType),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 11.2,
                        color: theme.colorScheme.onSurface.withValues(alpha: 0.68),
                      ),
                    ),
                    if (_nodeType == NetworkNodeType.compensator) ...[
                      const SizedBox(height: 12),
                      Container(
                        key: const ValueKey('node_compensator_section'),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: HeatingNetworkPalette.steelPpuOc.withValues(alpha: 0.09),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: HeatingNetworkPalette.steelPpuOc.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Параметры компенсатора',
                              style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: CompensatorType.values.map((ct) {
                                return ChoiceChip(
                                  key: ValueKey('compensator_type_${ct.wire}'),
                                  label: Text(ct.title),
                                  selected: _equipment.compensatorType == ct,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: readOnly
                                      ? null
                                      : (_) => setState(
                                            () => _equipment = _equipment.copyWith(compensatorType: ct),
                                          ),
                                );
                              }).toList(),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              key: const ValueKey('compensator_last_service_field'),
                              controller: _lastServiceDateCtrl,
                              readOnly: readOnly,
                              decoration: InputDecoration(
                                labelText: 'Дата последней набивки / ревизии (ГГГГ-ММ-ДД)',
                                hintText: '2026-09-15',
                                isDense: true,
                                border: const OutlineInputBorder(),
                                suffixIcon: readOnly
                                    ? null
                                    : IconButton(
                                        tooltip: 'Выбрать дату',
                                        icon: const Icon(Icons.calendar_today_rounded, size: 18),
                                        onPressed: () async {
                                          final picked = await showDatePicker(
                                            context: context,
                                            initialDate: DateTime.now(),
                                            firstDate: DateTime(1970),
                                            lastDate: DateTime(2100),
                                          );
                                          if (picked != null && mounted) {
                                            final y = picked.year.toString().padLeft(4, '0');
                                            final m = picked.month.toString().padLeft(2, '0');
                                            final d = picked.day.toString().padLeft(2, '0');
                                            setState(() => _lastServiceDateCtrl.text = '$y-$m-$d');
                                          }
                                        },
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),

                    // ─── Запорная арматура (список задвижек) ───
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Запорная арматура (${_valves.length})',
                          style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        if (widget.canWrite)
                          TextButton.icon(
                            onPressed: () => _showValveDialog(),
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: const Text('Задвижка'),
                          ),
                      ],
                    ),
                    if (_valves.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          'Задвижки не указаны',
                          style: theme.textTheme.bodySmall,
                        ),
                      )
                    else
                      ..._valves.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final v = entry.value;
                        final branchLabel = _resolveValveBranchLabel(v);
                        final subParts = <String>[
                          v.isOpen ? 'Открыта' : 'Закрыта',
                          v.state.title,
                          v.lineRole.shortTitle,
                          if (v.contour != null) v.contour!.shortTitle,
                        ];
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            dense: true,
                            onTap: widget.canWrite
                                ? () => _showValveDialog(existing: v, editIndex: idx)
                                : null,
                            leading: Icon(
                              v.isOpen ? Icons.lock_open_rounded : Icons.lock_rounded,
                              color: v.isOpen
                                  ? HeatingNetworkPalette.ageNew
                                  : HeatingNetworkPalette.ageOld,
                            ),
                            title: Text(
                              '${v.type.title} Ду${v.dnMm}${v.label != null ? ' • ${v.label}' : ''}',
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (branchLabel != null)
                                  Text(
                                    branchLabel,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: HeatingNetworkPalette.steelPpuPe,
                                    ),
                                  ),
                                Text(
                                  subParts.join(' • '),
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ],
                            ),
                            trailing: widget.canWrite
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Switch(
                                        value: v.isOpen,
                                        onChanged: (open) => setState(() {
                                          _valves[idx] = v.copyWith(isOpen: open);
                                        }),
                                      ),
                                      IconButton(
                                        icon: const Icon(Icons.close_rounded, size: 18),
                                        onPressed: () => setState(() => _valves.removeAt(idx)),
                                      ),
                                    ],
                                  )
                                : null,
                          ),
                        );
                      }),

                    const SizedBox(height: 8),
                    Text(
                      'Оснащение и строительная часть',
                      style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        FilterChip(
                          label: const Text('Спускники'),
                          selected: _equipment.hasDrains,
                          onSelected: readOnly
                              ? null
                              : (v) => setState(() => _equipment = _equipment.copyWith(hasDrains: v)),
                        ),
                        FilterChip(
                          label: const Text('Воздушники'),
                          selected: _equipment.hasAirVents,
                          onSelected: readOnly
                              ? null
                              : (v) =>
                                  setState(() => _equipment = _equipment.copyWith(hasAirVents: v)),
                        ),
                        FilterChip(
                          label: const Text('Манометры / термометры'),
                          selected: _equipment.hasGauges,
                          onSelected: readOnly
                              ? null
                              : (v) => setState(() => _equipment = _equipment.copyWith(hasGauges: v)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: ChamberStructureState.values.map((st) {
                        return ChoiceChip(
                          label: Text(st.title),
                          selected: _equipment.structureState == st,
                          visualDensity: VisualDensity.compact,
                          onSelected: readOnly
                              ? null
                              : (_) => setState(
                                    () => _equipment = _equipment.copyWith(structureState: st),
                                  ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),

                    Text(
                      'Общее состояние узла',
                      style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      children: NetworkNodeCondition.values.map((c) {
                        return ChoiceChip(
                          label: Text(c.title),
                          selected: _condition == c,
                          visualDensity: VisualDensity.compact,
                          onSelected: readOnly ? null : (_) => setState(() => _condition = c),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),

                    TextField(
                      controller: _notesCtrl,
                      readOnly: readOnly,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Примечания',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // ─── Абрис (привязка к ориентирам для поиска люка зимой) ───
                    Container(
                      key: const ValueKey('node_abris_section'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.32),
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
                                  'Абрис — привязка к ориентирам (${_abris.length})',
                                  style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ),
                              if (widget.canWrite)
                                TextButton.icon(
                                  key: const ValueKey('add_abris_btn'),
                                  onPressed: () => _showAbrisDialog(),
                                  icon: const Icon(Icons.straighten_rounded, size: 17),
                                  label: const Text('+ Ориентир'),
                                ),
                            ],
                          ),
                          if (_abris.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                'Привязки к углам зданий не заданы',
                                style: theme.textTheme.bodySmall,
                              ),
                            )
                          else
                            ..._abris.asMap().entries.map((entry) {
                              final idx = entry.key;
                              final item = entry.value;
                              return Card(
                                margin: const EdgeInsets.only(bottom: 6),
                                child: ListTile(
                                  dense: true,
                                  onTap: widget.canWrite
                                      ? () => _showAbrisDialog(existing: item, editIndex: idx)
                                      : null,
                                  leading: Icon(
                                    Icons.straighten_rounded,
                                    size: 18,
                                    color: HeatingNetworkPalette.steelPpm,
                                  ),
                                  title: Text(
                                    '${item.reference} — ${item.distanceM.toStringAsFixed(1)} м',
                                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                  ),
                                  subtitle: item.note != null && item.note!.isNotEmpty
                                      ? Text(item.note!, style: const TextStyle(fontSize: 11.5))
                                      : null,
                                  trailing: widget.canWrite
                                      ? IconButton(
                                          icon: const Icon(Icons.close_rounded, size: 18),
                                          onPressed: () => setState(() => _abris.removeAt(idx)),
                                        )
                                      : null,
                                ),
                              );
                            }),
                          const SizedBox(height: 6),
                          TextField(
                            key: const ValueKey('node_abris_notes_field'),
                            controller: _abrisNotesCtrl,
                            readOnly: readOnly,
                            maxLines: 2,
                            decoration: const InputDecoration(
                              labelText: 'Примечания к поиску люка (зимой под снегом)',
                              hintText: 'Напр. люк под бордюром, 2 м от колодца Водоканала',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // ─── Граница балансовой принадлежности (БП/ЭО) и Акт разграничения ───
                    Container(
                      key: const ValueKey('node_balance_boundary_section'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: HeatingNetworkPalette.steelPpm.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: HeatingNetworkPalette.steelPpm.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.gavel_rounded,
                                size: 17,
                                color: HeatingNetworkPalette.steelPpm,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  _loadingPhotos || _documentsFailed
                                      ? 'Граница БП / ЭО и Акт разграничения'
                                      : 'Граница БП / ЭО и Акт разграничения (${_balanceActs.length})',
                                  style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            key: const ValueKey('node_balance_boundary_field'),
                            controller: _balanceBoundaryCtrl,
                            readOnly: readOnly,
                            decoration: const InputDecoration(
                              labelText: 'Точка разграничения БП / ЭО',
                              hintText: 'Напр. наружная стена МКД / фланец вводной задвижки',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (widget.canWrite)
                            OutlinedButton.icon(
                              key: const ValueKey('upload_balance_act_btn'),
                              onPressed: _uploadingAct ? null : _pickAndUploadBalanceAct,
                              icon: _uploadingAct
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(Icons.upload_file_rounded, size: 17),
                              label: const Text('Загрузить Акт БП/ЭО (PDF / фото)'),
                            ),
                          if (_documentsFailed && !_loadingPhotos)
                            TextButton.icon(
                              key: const ValueKey('node_documents_retry'),
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              onPressed: _loadPhotos,
                              label: Text(_photos.isEmpty && _balanceActs.isEmpty
                                  ? 'Не удалось загрузить акты и фото. Повторить'
                                  : 'Акты и фото не обновились. Показаны прежние данные. Повторить'),
                            ),
                          if (_balanceActs.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            ..._balanceActs.map((doc) {
                              final title = (doc.fileName != null && doc.fileName!.isNotEmpty)
                                  ? doc.fileName!
                                  : (doc.caption?.isNotEmpty == true ? doc.caption! : 'Акт БП/ЭО #${doc.id}');
                              return Card(
                                margin: const EdgeInsets.only(bottom: 6),
                                child: ListTile(
                                  dense: true,
                                  onTap: () => _openDocumentUrl(doc),
                                  leading: Icon(
                                    doc.isPdf ? Icons.picture_as_pdf_rounded : Icons.description_outlined,
                                    color: HeatingNetworkPalette.steelPpm,
                                  ),
                                  title: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                  ),
                                  subtitle: Text(
                                    doc.isPdf ? 'PDF-документ • Нажмите для открытия' : 'Скан / фото • Нажмите для открытия',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: 'Открыть',
                                        icon: const Icon(Icons.open_in_new_rounded, size: 18),
                                        onPressed: () => _openDocumentUrl(doc),
                                      ),
                                      if (widget.canWrite)
                                        IconButton(
                                          tooltip: 'Удалить акт',
                                          icon: const Icon(Icons.delete_outline_rounded, size: 18),
                                          onPressed: () => _deleteBalanceAct(doc),
                                        ),
                                    ],
                                  ),
                                ),
                              );
                            }),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            _loadingPhotos || _documentsFailed
                                ? 'Фото камеры / узла'
                                : 'Фото камеры / узла (${_photos.length})',
                            style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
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
              ),

              if (widget.canWrite)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => _submit(continueFromHere: false),
                            child: const Text('Сохранить'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: Tooltip(
                            message: 'Повести новую ветку или продолжить трассу от этого узла',
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: HeatingNetworkPalette.steelPpuPe,
                                foregroundColor: Colors.white,
                              ),
                              onPressed: () => _submit(continueFromHere: true),
                              icon: const Icon(Icons.add_road_rounded, size: 18),
                              label: const Text('+ Продолжить от узла'),
                            ),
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

String _nodeTypePlainDescription(NetworkNodeType type) {
  switch (type) {
    case NetworkNodeType.heatChamber:
      return 'Подземная тепловая камера (ТК) с задвижками, спускниками и возможностью ответвлений.';
    case NetworkNodeType.pavilion:
      return 'Наземный павильон тепловой сети с запорной арматурой.';
    case NetworkNodeType.junction:
      return 'Стык / переход — точка смены диаметра, материала или изоляции трубы без строительства камеры.';
    case NetworkNodeType.tee:
      return 'Бескамерный тройник — ответвление трубы к дому или кварталу прямо в грунте.';
    case NetworkNodeType.ctp:
      return 'Центральный тепловой пункт (ЦТП) — подготовка и распределение отопления/ГВС на квартал.';
    case NetworkNodeType.pns:
      return 'Перекачивающая насосная станция (ПНС) на магистральной сети.';
    case NetworkNodeType.fixedSupport:
      return 'Неподвижная опора (НО) для восприятия тепловых удлинений трубопровода.';
    case NetworkNodeType.compensator:
      return 'Компенсатор тепловых расширений (П-образный, сильфонный, сальниковый).';
    case NetworkNodeType.boilerHouse:
      return 'Выход теплотрассы непосредственно из источника тепла (котельной).';
    case NetworkNodeType.buildingEntry:
      return 'Ввод теплотрассы в фундамент/подвал здания потребителя.';
  }
}

IconData _nodeHeaderIcon(NetworkNodeType type) {
  switch (type) {
    case NetworkNodeType.ctp:
      return Icons.hub_rounded;
    case NetworkNodeType.pns:
      return Icons.settings_rounded;
    case NetworkNodeType.fixedSupport:
      return Icons.anchor_rounded;
    case NetworkNodeType.compensator:
      return Icons.u_turn_left_rounded;
    case NetworkNodeType.heatChamber:
    case NetworkNodeType.pavilion:
      return Icons.crop_square_rounded;
    case NetworkNodeType.boilerHouse:
      return Icons.local_fire_department_rounded;
    case NetworkNodeType.buildingEntry:
      return Icons.home_rounded;
    case NetworkNodeType.junction:
    case NetworkNodeType.tee:
      return Icons.change_history_rounded;
  }
}

Color _nodeHeaderColor(NetworkNodeType type) {
  switch (type) {
    case NetworkNodeType.ctp:
      return HeatingNetworkPalette.steelPpm;
    case NetworkNodeType.pns:
      return HeatingNetworkPalette.stainlessOrPp;
    case NetworkNodeType.fixedSupport:
      return HeatingNetworkPalette.steelBare;
    case NetworkNodeType.compensator:
      return HeatingNetworkPalette.steelPpuOc;
    default:
      return HeatingNetworkPalette.steelPpuPe;
  }
}
