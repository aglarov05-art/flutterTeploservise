/// Карточка узла тепловой сети / Тепловой камеры (ТК):
/// - маркировка (`ТК-14`, `УП-3`, `Стык-7`), тип узла и состояние строительной части;
/// - интерактивный список запорной арматуры (тип, Ду, состояние, Открыта/Закрыта);
/// - оснащение (спускники, воздушники, манометры), фото камеры и кнопка
///   `+ Продолжить / ответвить трассу от узла`.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../../models/heating_network_models.dart';
import '../../providers/connectivity_provider.dart';
import '../../repositories/sync_repository.dart';
import '../../services/heating_network_service.dart';
import '../../services/realtime_event_bus.dart';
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
  final VoidCallback? onDelete;
  final VoidCallback? onCreateIncidentHere;

  const NetworkNodeSheet({
    super.key,
    required this.node,
    required this.canWrite,
    this.onDelete,
    this.onCreateIncidentHere,
  });

  @override
  ConsumerState<NetworkNodeSheet> createState() => _NetworkNodeSheetState();
}

class _NetworkNodeSheetState extends ConsumerState<NetworkNodeSheet> {
  static const _uuid = Uuid();

  late TextEditingController _nameCtrl;
  late TextEditingController _notesCtrl;
  late NetworkNodeType _nodeType;
  NetworkNodeCondition? _condition;
  late List<ValveItem> _valves;
  late NodeEquipment _equipment;

  bool _loadingPhotos = false;
  bool _uploadingPhoto = false;
  List<HeatingNetworkPhotoModel> _photos = const [];
  LiveConflictController? _conflictCtrl;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.node.name ?? '');
    _notesCtrl = TextEditingController(text: widget.node.notes ?? '');
    _applyModelFields(widget.node);

    if (widget.canWrite && widget.node.backendId != null && widget.node.backendId! > 0) {
      _conflictCtrl = LiveConflictController(
        entityType: 'network_node',
        entityId: widget.node.backendId!,
        initialVersion: widget.node.updatedAt,
        onAcceptServerData: (data) {
          if (!mounted) return;
          setState(() => _applyModelFields(NetworkNodeModel.fromJson(data)));
        },
      )..attach(ref.read(realtimeEventBusProvider));
    }

    if (widget.node.backendId != null && widget.node.backendId! > 0) {
      _loadPhotos();
    }
  }

  void _applyModelFields(NetworkNodeModel n) {
    _nameCtrl.text = n.name ?? '';
    _notesCtrl.text = n.notes ?? '';
    _nodeType = n.nodeType;
    _condition = n.condition;
    _valves = List<ValveItem>.from(n.valves);
    _equipment = n.equipment;
  }

  @override
  void dispose() {
    _conflictCtrl?.dispose();
    _nameCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPhotos() async {
    final nid = widget.node.backendId;
    if (nid == null || nid <= 0) return;
    setState(() => _loadingPhotos = true);
    try {
      final list = await ref.read(heatingNetworkServiceProvider).listNodePhotos(nid);
      if (mounted) setState(() => _photos = list);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingPhotos = false);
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

  Future<void> _showAddValveDialog() async {
    ValveType type = ValveType.gateValve;
    int dnMm = 150;
    ValveState valveState = ValveState.holds;
    bool isOpen = true;
    final labelCtrl = TextEditingController();

    final created = await showDialog<ValveItem>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDlgState) {
            return AlertDialog(
              title: const Text('Добавить запорную арматуру'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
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
                    Navigator.pop(
                      ctx,
                      ValveItem(
                        id: _uuid.v4(),
                        type: type,
                        dnMm: dnMm,
                        state: valveState,
                        isOpen: isOpen,
                        label: labelCtrl.text.trim().isEmpty ? null : labelCtrl.text.trim(),
                      ),
                    );
                  },
                  child: const Text('Добавить'),
                ),
              ],
            );
          },
        );
      },
    );
    labelCtrl.dispose();
    if (created != null && mounted) {
      setState(() => _valves.add(created));
    }
  }

  NetworkNodeModel _buildResultModel() {
    return widget.node.copyWith(
      nodeType: _nodeType,
      name: _nameCtrl.text.trim().isEmpty ? widget.node.name : _nameCtrl.text.trim(),
      condition: _condition,
      valves: _valves,
      equipment: _equipment,
      notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
    );
  }

  void _submit({required bool continueFromHere}) {
    if (_conflictCtrl != null && !_conflictCtrl!.canSave) return;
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
                      _nodeType == NetworkNodeType.heatChamber
                          ? Icons.crop_square_rounded
                          : Icons.change_history_rounded,
                      color: HeatingNetworkPalette.steelPpuPe,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.node.displayName,
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          Text(
                            '${_nodeType.title} • ${widget.node.latitude.toStringAsFixed(5)}, ${widget.node.longitude.toStringAsFixed(5)}',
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
                          label: Text(t.shortTitle),
                          selected: _nodeType == t,
                          visualDensity: VisualDensity.compact,
                          onSelected: readOnly ? null : (_) => setState(() => _nodeType = t),
                        );
                      }).toList(),
                    ),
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
                            onPressed: _showAddValveDialog,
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
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            dense: true,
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
                            subtitle: Text(
                              '${v.isOpen ? 'Открыта' : 'Закрыта'} • Состояние: ${v.state.title}',
                              style: const TextStyle(fontSize: 12),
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
                    const SizedBox(height: 12),

                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Фото камеры / узла (${_photos.length})',
                          style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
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
