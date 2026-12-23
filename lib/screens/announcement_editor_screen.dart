import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/announcement_models.dart';
import '../services/announcement_service.dart';
import '../services/base_api_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/compact_house_address.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_conflict_guard.dart';
import 'whatsapp_broadcast_screen.dart' if (dart.library.js_interop) 'web_modules.dart' show WhatsappBroadcastScreen;
import '../widgets/paged_house_list.dart';
import '../widgets/house_kind_filter.dart';
import '../models/location_models.dart';

/// Редактор срочного таргетированного объявления жильцам с живым превью телефона.
class AnnouncementEditorScreen extends ConsumerStatefulWidget {
  final StaffAnnouncementItem? existing;
  final String? initialTargetType; // all | location | account
  final int? initialLocationId;
  final String? initialLocationName;
  final int? initialAccountId;
  final String? initialAccountLabel;

  const AnnouncementEditorScreen({
    super.key,
    this.existing,
    this.initialTargetType,
    this.initialLocationId,
    this.initialLocationName,
    this.initialAccountId,
    this.initialAccountLabel,
  });

  @override
  ConsumerState<AnnouncementEditorScreen> createState() =>
      _AnnouncementEditorScreenState();
}

class _AnnouncementEditorScreenState
    extends ConsumerState<AnnouncementEditorScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleCtrl = TextEditingController();
  final _bodyCtrl = TextEditingController();

  String _priority = 'urgent';
  String _targetType = 'all';
  List<int> _selectedLocationIds = [];
  Map<int, String> _locationNames = {};
  int? _selectedAccountId;
  String? _selectedAccountLabel;

  DateTime _startsAt = DateTime.now();
  DateTime _expiresAt = DateTime.now().add(const Duration(hours: 24));
  int? _selectedPresetHours = 24;

  bool _showOnEveryLaunch = true;
  bool _forceFullscreen = true;
  bool _saving = false;
  LiveConflictController? _conflictCtrl;
  bool _suppressDirty = false;

  bool get _isEditing => widget.existing != null;

  static const _durationPresets = <(int, String)>[
    (2, '2 ч'),
    (6, '6 ч'),
    (12, '12 ч'),
    (24, '24 ч'),
    (72, '3 дня'),
    (168, '7 дней'),
  ];

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e != null) {
      _titleCtrl.text = e.title;
      _bodyCtrl.text = e.body;
      _priority = e.priority;
      _targetType = e.targetType;
      _selectedLocationIds = List<int>.from(e.targetLocationIds);
      for (var i = 0; i < e.targetLocationIds.length; i++) {
        _locationNames[e.targetLocationIds[i]] =
            i < e.targetLocationNames.length
                ? e.targetLocationNames[i]
                : 'Дом #${e.targetLocationIds[i]}';
      }
      _selectedAccountId = e.targetAccountId;
      _selectedAccountLabel = e.targetSummary;
      _startsAt = e.startsAt;
      _expiresAt = e.expiresAt;
      _selectedPresetHours = null;
      _showOnEveryLaunch = e.showOnEveryLaunch;
      _forceFullscreen = e.forceFullscreen;
      _conflictCtrl = LiveConflictController(
        entityType: 'resident_announcement',
        detectChanges: true,
        reloadSnapshot: () async {
          final result = await ref.read(dioProvider).get('/announcements',
              queryParameters: const {'tab': 'all'});
          final rows = (result.data as Map)['items'] as List;
          final item = rows.whereType<Map>().where((r) => r['id'] == e.id).firstOrNull;
          return item == null ? null : Map<String, dynamic>.from(item);
        },
        entityId: e.id,
        initialVersion: e.updatedAt ?? e.createdAt.toUtc().toIso8601String(),
        readCurrentValues: () => {
          'title': _titleCtrl.text.trim(),
          'body': _bodyCtrl.text.trim(),
          'priority': _priority,
          'target_type': _targetType,
          'target_account_id': _selectedAccountId,
          'target_location_ids': List<int>.of(_selectedLocationIds),
          'starts_at': _startsAt.toUtc().toIso8601String(),
          'expires_at': _expiresAt.toUtc().toIso8601String(),
          'show_on_every_launch': _showOnEveryLaunch,
          'force_fullscreen': _forceFullscreen,
        },
        onSilentPatchCleanField: (field, val) {
          if (!mounted) return;
          _suppressDirty = true;
          try {
            switch (field) {
              case 'title':
                _titleCtrl.text = (val ?? '').toString();
                break;
              case 'body':
                _bodyCtrl.text = (val ?? '').toString();
                break;
              case 'priority':
                if (val != null) setState(() => _priority = val.toString());
                break;
              case 'target_type':
                if (val is String) setState(() => _targetType = val);
                break;
              case 'target_location_ids':
                setState(() {
                  _selectedLocationIds =
                      (val as List? ?? const []).whereType<int>().toList();
                  for (final id in _selectedLocationIds) {
                    _locationNames.putIfAbsent(id, () => 'Дом #$id');
                  }
                });
                break;
              case 'target_account_id':
                setState(() {
                  _selectedAccountId = (val as num?)?.toInt();
                  _selectedAccountLabel = val == null ? null : 'ЛС #$val';
                });
                break;
              case 'starts_at':
              case 'expires_at':
                final date = DateTime.tryParse('$val')?.toLocal();
                if (date == null) break;
                setState(() {
                  if (field == 'starts_at') {
                    _startsAt = date;
                  } else {
                    _expiresAt = date;
                  }
                  _selectedPresetHours = null;
                });
                break;
              case 'show_on_every_launch':
                if (val is bool) setState(() => _showOnEveryLaunch = val);
                break;
              case 'force_fullscreen':
                if (val is bool) setState(() => _forceFullscreen = val);
                break;
            }
          } finally {
            _suppressDirty = false;
          }
        },
        onAcceptServerData: (data) {
          if (!mounted) return;
          _suppressDirty = true;
          try {
            if (data.containsKey('title')) {
              _titleCtrl.text = (data['title'] ?? '').toString();
            }
            if (data.containsKey('body')) {
              _bodyCtrl.text = (data['body'] ?? '').toString();
            }
            setState(() {
              if (data['priority'] != null) {
                _priority = data['priority'].toString();
              }
              if (data['show_on_every_launch'] is bool) {
                _showOnEveryLaunch = data['show_on_every_launch'] as bool;
              }
              if (data['force_fullscreen'] is bool) {
                _forceFullscreen = data['force_fullscreen'] as bool;
              }
            });
          } finally {
            _suppressDirty = false;
          }
        },
      )..attach(ref.read(realtimeEventBusProvider), ref: ref);
    } else {
      _targetType = widget.initialTargetType ?? 'all';
      if (widget.initialLocationId != null) {
        _targetType = 'location';
        _selectedLocationIds = [widget.initialLocationId!];
        _locationNames[widget.initialLocationId!] =
            widget.initialLocationName ?? 'Дом #${widget.initialLocationId}';
      }
      if (widget.initialAccountId != null) {
        _targetType = 'account';
        _selectedAccountId = widget.initialAccountId;
        _selectedAccountLabel =
            widget.initialAccountLabel ?? 'ЛС #${widget.initialAccountId}';
      }
    }
    _titleCtrl.addListener(() {
      if (!_suppressDirty) _conflictCtrl?.markDirty('title');
      if (mounted) setState(() {});
    });
    _bodyCtrl.addListener(() {
      if (!_suppressDirty) _conflictCtrl?.markDirty('body');
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _conflictCtrl?.dispose();
    _titleCtrl.dispose();
    _bodyCtrl.dispose();
    super.dispose();
  }

  void _applyPresetHours(int hours) {
    setState(() {
      _selectedPresetHours = hours;
      _expiresAt = _startsAt.add(Duration(hours: hours));
    });
  }

  Future<void> _pickDateTime({required bool isStart}) async {
    final current = isStart ? _startsAt : _expiresAt;
    final date = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime.now().subtract(const Duration(days: 1)),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current),
    );
    if (time == null || !mounted) return;
    final dt = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    setState(() {
      if (isStart) {
        _startsAt = dt;
        if (_selectedPresetHours != null) {
          _expiresAt = _startsAt.add(Duration(hours: _selectedPresetHours!));
        } else if (!_expiresAt.isAfter(_startsAt)) {
          _expiresAt = _startsAt.add(const Duration(hours: 6));
        }
      } else {
        _selectedPresetHours = null;
        _expiresAt = dt;
      }
    });
  }

  Future<void> _pickLocations() async {
    try {
      final names = Map<int, String>.of(_locationNames);
      final selected = Set<int>.from(_selectedLocationIds);
      HouseBuildingKind? kind;
      var query = '';

      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setSt) {
            final compact = MediaQuery.sizeOf(ctx).height - MediaQuery.viewInsetsOf(ctx).bottom < 420;
            return AlertDialog(
              insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              title: compact ? null : const Text('Выберите дома'),
              contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              actionsPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              content: SizedBox(
                width: 460,
                height: 420,
                child: Column(
                  children: [
                    TextField(
                      decoration: const InputDecoration(
                        hintText: 'Поиск по адресу дома...',
                        hintMaxLines: 1,
                        prefixIcon: Icon(Icons.search_rounded),
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) => setSt(() => query = v.trim()),
                    ),
                    HouseKindFilter(
                      value: kind,
                      padding: const EdgeInsets.only(top: 8),
                      onChanged: (value) => setSt(() => kind = value),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: CustomScrollView(
                        key: ValueKey((query, kind)),
                        slivers: [
                          PagedHouseList(
                            boilerHouseId: null,
                            houseKind: kind,
                            query: query,
                            itemBuilder: (_, loc) => CheckboxListTile(
                              value: selected.contains(loc.id),
                              dense: true,
                              title: Text(
                                compactHouseAddress(loc.name, query: query).label,
                                semanticsLabel: loc.name,
                              ),
                              subtitle: Text(houseRegistryLabel(loc)),
                              onChanged: (v) => setSt(() {
                                if (v == true) {
                                  selected.add(loc.id);
                                  names[loc.id] = loc.name;
                                } else {
                                  selected.remove(loc.id);
                                  names.remove(loc.id);
                                }
                              }),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                if (compact)
                  IconButton(
                    tooltip: 'Отмена',
                    onPressed: () => Navigator.pop(ctx, false),
                    icon: const Icon(Icons.close),
                  )
                else
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Отмена'),
                  ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text('Выбрать (${selected.length})'),
                ),
              ],
            );
          },
        ),
      );
      if (ok == true && mounted) {
        setState(() {
          _selectedLocationIds = selected.toList();
          _locationNames = names;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Не удалось загрузить список домов: ${ErrorMessageMapper.map(e)}'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Future<void> _pickAccount() async {
    final searchCtrl = TextEditingController();
    List<Map<String, dynamic>> results = [];
    bool loading = false;
    var generation = 0;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) {
          Future<void> runSearch() async {
            final request = ++generation;
            setSt(() => loading = true);
            try {
              final r = await ref
                  .read(announcementServiceProvider)
                  .searchAccounts(searchCtrl.text.trim());
              if (!ctx.mounted || request != generation) return;
              setSt(() {
                results = r;
                loading = false;
              });
            } catch (_) {
              if (ctx.mounted && request == generation) setSt(() => loading = false);
            }
          }

          return AlertDialog(
            title: const Text('Выберите лицевой счёт'),
            content: SizedBox(
              width: 480,
              height: 420,
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: searchCtrl,
                          autofocus: true,
                          onSubmitted: (_) => runSearch(),
                          onChanged: (_) => setSt(() {
                            ++generation;
                            loading = false;
                            results = [];
                          }),
                          decoration: const InputDecoration(
                            hintText: 'Номер ЛС, ФИО или адрес...',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: loading ? null : runSearch,
                        child: const Text('Найти'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: loading
                        ? const Center(child: CircularProgressIndicator())
                        : results.isEmpty
                            ? const Center(
                                child: Text(
                                  'Введите номер ЛС, ФИО или адрес и нажмите «Найти»',
                                  textAlign: TextAlign.center,
                                ),
                              )
                            : ListView.separated(
                                itemCount: results.length,
                                separatorBuilder: (_, _) =>
                                    const Divider(height: 1),
                                itemBuilder: (_, i) {
                                  final a = results[i];
                                  final id = (a['id'] as num).toInt();
                                  final numStr = '${a['account_number'] ?? ''}';
                                  final fio = '${a['fio'] ?? ''}'.trim();
                                  final addr = '${a['address'] ?? ''}'.trim();
                                  return ListTile(
                                    dense: true,
                                    title: Text(
                                      'ЛС $numStr${fio.isNotEmpty ? ' · $fio' : ''}',
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w600),
                                    ),
                                    subtitle:
                                        addr.isNotEmpty ? Text(addr) : null,
                                    onTap: () {
                                      setState(() {
                                        _selectedAccountId = id;
                                        _selectedAccountLabel =
                                            'ЛС $numStr${fio.isNotEmpty ? ' · $fio' : ''}';
                                      });
                                      Navigator.pop(ctx);
                                    },
                                  );
                                },
                              ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Закрыть'),
              ),
            ],
          );
        },
      ),
    );
    searchCtrl.dispose();
  }

  Future<void> _submit() async {
    if (_conflictCtrl?.hasWarning ?? false) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_targetType == 'location' && _selectedLocationIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Выберите хотя бы один дом'),
        backgroundColor: AppTheme.orange(context),
      ));
      return;
    }
    if (_targetType == 'account' && _selectedAccountId == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Выберите лицевой счёт жильца'),
        backgroundColor: AppTheme.orange(context),
      ));
      return;
    }
    if (!_expiresAt.isAfter(_startsAt)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Время окончания должно быть позже времени начала'),
        backgroundColor: AppTheme.orange(context),
      ));
      return;
    }

    setState(() => _saving = true);
    try {
      final payload = <String, dynamic>{
        'title': _titleCtrl.text.trim(),
        'body': _bodyCtrl.text.trim(),
        'priority': _priority,
        'target_type': _targetType,
        'target_location_ids':
            _targetType == 'location' ? _selectedLocationIds : null,
        'target_account_id':
            _targetType == 'account' ? _selectedAccountId : null,
        'starts_at': _startsAt.toUtc().toIso8601String(),
        'expires_at': _expiresAt.toUtc().toIso8601String(),
        'show_on_every_launch': _showOnEveryLaunch,
        'force_fullscreen': _forceFullscreen,
        'is_active': true,
      };
      final svc = ref.read(announcementServiceProvider);
      if (_isEditing) {
        await svc.updateAnnouncement(
          widget.existing!.id,
          payload,
          ifUnmodifiedSince: _conflictCtrl?.baseVersion,
        );
      } else {
        await svc.createAnnouncement(payload);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_isEditing
            ? 'Объявление обновлено'
            : 'Объявление опубликовано для жильцов'),
        backgroundColor: AppTheme.green(context),
      ));
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      if (_conflictCtrl?.handleHttpConflict(e) == true) {
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ErrorMessageMapper.map(e)),
          backgroundColor: AppTheme.red(context),
        ));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _fmtDt(DateTime dt) {
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mi = dt.minute.toString().padLeft(2, '0');
    return '$dd.$mm.${dt.year} $hh:$mi';
  }

  void _openInWhatsapp() {
    final title = _titleCtrl.text.trim();
    final body = _bodyCtrl.text.trim();
    final composed = [
      if (title.isNotEmpty) '*$title*',
      if (body.isNotEmpty) body,
    ].join('\n\n');
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => WhatsappBroadcastScreen(
          initialTitle: title.isNotEmpty ? title : 'Объявление в WhatsApp',
          initialMessage: composed.isNotEmpty ? composed : null,
          initialLocationId: _targetType == 'location' &&
                  _selectedLocationIds.length == 1
              ? _selectedLocationIds.first
              : null,
          initialAccountIds:
              _targetType == 'account' && _selectedAccountId != null
                  ? [_selectedAccountId!]
                  : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 940;
    final compactActions = width < 500 * MediaQuery.textScalerOf(context).scale(14) / 14;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _isEditing ? 'Редактировать объявление' : 'Новое объявление жильцам',
        ),
        actions: compactActions ? [
          IconButton(
            key: const Key('announcement_editor_whatsapp_btn'),
            tooltip: 'WhatsApp',
            onPressed: _openInWhatsapp,
            icon: const Icon(Icons.chat_rounded, color: Color(0xFF128C7E)),
          ),
          IconButton.filled(
            tooltip: _isEditing ? 'Сохранить' : 'Опубликовать',
            onPressed: _saving ? null : _submit,
            icon: _saving
                ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(_isEditing ? Icons.save_rounded : Icons.publish_rounded),
          ),
        ] : [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: OutlinedButton.icon(
              key: const Key('announcement_editor_whatsapp_btn'),
              onPressed: _openInWhatsapp,
              icon: const Icon(
                Icons.chat_rounded,
                size: 16,
                color: Color(0xFF128C7E),
              ),
              label: const Text(
                'WhatsApp',
                style: TextStyle(color: Color(0xFF128C7E)),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Color(0xFF25D366)),
                visualDensity: VisualDensity.compact,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed: _saving ? null : _submit,
              child: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : Text(_isEditing ? 'Сохранить' : 'Опубликовать'),
            ),
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: isWide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 3,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: _buildFormBody(),
                    ),
                  ),
                  SizedBox(
                    width: 390,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(0, 20, 20, 20),
                      child: _buildPhonePreview(),
                    ),
                  ),
                ],
              )
            : SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
                child: Column(
                  children: [
                    _buildFormBody(),
                    const SizedBox(height: 18),
                    _buildPhonePreview(),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildFormBody() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_conflictCtrl != null)
          LiveConflictBanner(
            controller: _conflictCtrl!,
            entityLabel: 'Объявление',
            onCloseDeleted: () => Navigator.of(context).pop(),
          ),
        const IosSectionHeader('Аудитория'),
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(
                    value: 'all',
                    label: Text('Все дома'),
                    icon: Icon(Icons.apartment_rounded, size: 18),
                  ),
                  ButtonSegment(
                    value: 'location',
                    label: Text('Дом(а)'),
                    icon: Icon(Icons.home_work_rounded, size: 18),
                  ),
                  ButtonSegment(
                    value: 'account',
                    label: Text('Жилец (ЛС)'),
                    icon: Icon(Icons.person_rounded, size: 18),
                  ),
                ],
                selected: {_targetType},
                onSelectionChanged: (s) =>
                    setState(() => _targetType = s.first),
              ),
              if (_targetType == 'location') ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _pickLocations,
                  icon: const Icon(Icons.search_rounded, size: 18),
                  label: Text(
                    _selectedLocationIds.isEmpty
                        ? 'Выбрать дома...'
                        : 'Выбрано домов: ${_selectedLocationIds.length} (изменить)',
                  ),
                ),
                if (_selectedLocationIds.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final id in _selectedLocationIds)
                        Chip(
                          label: Text(_locationNames[id] ?? 'Дом #$id'),
                          onDeleted: () =>
                              setState(() => _selectedLocationIds.remove(id)),
                        ),
                    ],
                  ),
                ],
              ],
              if (_targetType == 'account') ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _pickAccount,
                  icon: const Icon(Icons.person_search_rounded, size: 18),
                  label: Text(
                    _selectedAccountLabel ?? 'Найти лицевой счёт / жильца...',
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        const IosSectionHeader('Содержание и срочность'),
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'info', label: Text('Обычное')),
                  ButtonSegment(value: 'warning', label: Text('Важное')),
                  ButtonSegment(value: 'urgent', label: Text('Срочное')),
                ],
                selected: {_priority},
                onSelectionChanged: (s) => setState(() => _priority = s.first),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _titleCtrl,
                maxLength: 200,
                decoration: const InputDecoration(
                  labelText: 'Заголовок объявления',
                  hintText: 'Например: Аварийное отключение воды',
                  border: OutlineInputBorder(),
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Введите заголовок'
                    : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _bodyCtrl,
                maxLines: 5,
                maxLength: 5000,
                decoration: const InputDecoration(
                  labelText: 'Текст объявления',
                  hintText:
                      'Опишите детали крупно и понятно для жильцов...',
                  border: OutlineInputBorder(),
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Введите текст' : null,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const IosSectionHeader('Срок действия и режим показа'),
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Быстрый выбор длительности:',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (hours, label) in _durationPresets)
                    ChoiceChip(
                      label: Text(label),
                      selected: _selectedPresetHours == hours,
                      onSelected: (_) => _applyPresetHours(hours),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.play_arrow_rounded),
                title: const Text('Начало показа'),
                subtitle: Text(_fmtDt(_startsAt)),
                trailing: TextButton(
                  onPressed: () => _pickDateTime(isStart: true),
                  child: const Text('Изменить'),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.stop_rounded),
                title: const Text('Окончание показа'),
                subtitle: Text(_fmtDt(_expiresAt)),
                trailing: TextButton(
                  onPressed: () => _pickDateTime(isStart: false),
                  child: const Text('Изменить'),
                ),
              ),
              const Divider(height: 1),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Показывать при каждом входе пока действует срок'),
                subtitle: const Text(
                  'Если выключить — покажется на весь экран только 1 раз до «Ознакомлен», но останется в Колокольчике',
                ),
                value: _showOnEveryLaunch,
                onChanged: (v) => setState(() => _showOnEveryLaunch = v),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Поднимать на весь экран поверх приложения'),
                value: _forceFullscreen,
                onChanged: (v) => setState(() => _forceFullscreen = v),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          height: 52,
          child: FilledButton.icon(
            onPressed: _saving ? null : _submit,
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Icon(
                    _isEditing ? Icons.save_rounded : Icons.campaign_rounded,
                  ),
            label: Text(
              _isEditing ? 'Сохранить изменения' : 'Опубликовать объявление',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPhonePreview() {
    final accent = announcementPriorityColor(_priority);
    final icon = announcementPriorityIcon(_priority);
    final title = _titleCtrl.text.trim().isEmpty
        ? 'Заголовок объявления'
        : _titleCtrl.text.trim();
    final body = _bodyCtrl.text.trim().isEmpty
        ? 'Так объявление загорится на весь экран телефона жильца при входе в приложение.'
        : _bodyCtrl.text.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const IosSectionHeader('Предпросмотр экрана жильца (макет)'),
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            'Только макет — так объявление откроется у жильца. Чтобы отправить, нажмите «Опубликовать».',
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(150),
            ),
          ),
        ),
        IgnorePointer(
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF111318),
              borderRadius: BorderRadius.circular(32),
              border: Border.all(color: accent, width: 3),
              boxShadow: [
                BoxShadow(
                  color: accent.withAlpha(70),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            padding: const EdgeInsets.fromLTRB(18, 22, 18, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: 6,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: accent.withAlpha(45),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        announcementPriorityLabel(_priority).toUpperCase(),
                        style: TextStyle(
                          color: accent,
                          fontWeight: FontWeight.w800,
                          fontSize: 11,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                    const Text(
                      'Макет · 1 из 1',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Center(
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: accent.withAlpha(40),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(icon, color: accent, size: 34),
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'СООБЩЕНИЕ ОТ УПРАВЛЯЮЩЕЙ КОМПАНИИ',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white60,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white.withAlpha(14),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    body,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      height: 1.4,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
                  decoration: BoxDecoration(
                    color: accent.withAlpha(210),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Column(
                    children: [
                      Text(
                        'Ознакомлен / Понятно',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Кнопка в приложении жильца (макет)',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
