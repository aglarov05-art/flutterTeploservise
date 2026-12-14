/// Карточка прибора учёта: паспорт, ресурсы, привязанные ЛС/комнаты/связи,
/// график расхода, история показаний, цепочка замен и операции жизненного цикла.
library;

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/action_log_models.dart';
import '../../models/meter_models.dart';
import '../../models/permission_key.dart';
import '../../providers/meter_providers.dart';
import '../../services/meter_service.dart';
import '../../services/permission_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../utils/app_theme.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/meters/meter_form_sheet.dart';
import '../../widgets/meters/meter_help_sheet.dart';
import '../../widgets/meters/meter_lifecycle_dialogs.dart';
import '../../widgets/meters/meter_reading_sheet.dart';
import '../../widgets/meters/meter_verification_badge.dart';

class MeterDetailScreen extends ConsumerStatefulWidget {
  final int meterId;

  const MeterDetailScreen({super.key, required this.meterId});

  @override
  ConsumerState<MeterDetailScreen> createState() => _MeterDetailScreenState();
}

class _MeterDetailScreenState extends ConsumerState<MeterDetailScreen>
    with RealtimeScreenMixin<MeterDetailScreen> {
  MeterModel? _meter;
  List<MeterValueModel> _values = const [];
  List<ActionLogEntry> _logs = const [];
  bool _loading = true;
  String? _error;
  bool _showInactiveValues = false;
  int? _selectedResourceId;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      const {'meter', 'meter_value'},
      readsFromServer: true,
      where: (e) => affectsMeter(e, widget.meterId),
      onEvents: (events) {
        // Изменения показаний могут прийти в одной пачке с удалением ПУ.
        final passport = events.where((e) => e.entityType == 'meter').lastOrNull;
        if (passport != null &&
            passport.action == RealtimeAction.delete &&
            passport.affectsId(widget.meterId)) {
          _markDeleted();
          return;
        }
        _load(silent: true);
      },
    );
  }

  @override
  void didUpdateWidget(covariant MeterDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.meterId == widget.meterId) return;
    _meter = null;
    _values = const [];
    _logs = const [];
    _selectedResourceId = null;
    _showInactiveValues = false;
    _load();
  }

  void _markDeleted() {
    ++_loadGeneration;
    setState(() {
      _loading = false;
      _meter = null;
      _values = const [];
      _logs = const [];
      _error = 'Прибор удалён на другом устройстве';
    });
    final route = ModalRoute.of(context);
    if (route != null && route.isCurrent && !route.isFirst) {
      _toast(_error!, isError: true);
      Navigator.of(context).pop();
    }
  }

  Future<void> _load({bool silent = false}) async {
    final generation = ++_loadGeneration;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final svc = ref.read(meterServiceProvider);
      final results = await Future.wait([
        svc.getMeter(widget.meterId),
        svc.listValues(
          widget.meterId,
          includeInactive: _showInactiveValues,
          limit: 200,
        ),
      ], eagerError: true);
      if (!mounted || generation != _loadGeneration) return;
      final meter = results[0] as MeterModel;
      final vals = results[1] as List<MeterValueModel>;
      setState(() {
        _meter = meter;
        _values = vals;
        if (!meter.resources.any((resource) => resource.id == _selectedResourceId)) {
          _selectedResourceId = meter.primaryResource?.id;
        }
        _loading = false;
        _error = null;
      });
      unawaited(_loadAudit(svc, generation));
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      if (e is DioException && e.response?.statusCode == 404 && _meter != null) {
        _markDeleted();
        return;
      }
      if (silent && _meter != null) return;
      setState(() {
        _loading = false;
        _error = extractMeterError(e).message;
      });
    }
  }

  // Журнал может быть недоступен по правам. Паспорт и показания
  // отображаются независимо от времени ответа журнала.
  Future<void> _loadAudit(MeterService service, int generation) async {
    List<ActionLogEntry> logs;
    try {
      logs = await service.listMeterAuditLogs(widget.meterId, limit: 20);
    } catch (_) {
      logs = const [];
    }
    if (!mounted || generation != _loadGeneration) return;
    if (_logs.isEmpty && logs.isEmpty) return;
    setState(() => _logs = logs);
  }

  void _toast(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor:
            isError ? AppTheme.red(context) : AppTheme.green(context),
      ),
    );
  }

  Future<void> _onAddReading() async {
    final m = _meter;
    if (m == null) return;
    final res = await showMeterReadingSheet(context, meter: m, source: 'api');
    if (res != null) {
      _toast('Показание сохранено');
      await _load(silent: true);
    }
  }

  Future<void> _onEdit() async {
    final m = _meter;
    if (m == null) return;
    final updated = await showMeterFormSheet(context, existing: m);
    if (updated != null) {
      _toast('Прибор учёта обновлён');
      await _load(silent: true);
    }
  }

  Future<void> _onVerify() async {
    final m = _meter;
    if (m == null) return;
    final res = await showVerifyMeterDialog(context, meter: m);
    if (res != null) {
      _toast('Поверка зафиксирована');
      await _load(silent: true);
    }
  }

  Future<void> _onReplace() async {
    final m = _meter;
    if (m == null) return;
    final res = await showReplaceMeterDialog(context, meter: m);
    if (res != null && mounted) {
      _toast('ПУ заменён на № ${res.newMeter.serialNumber}');
      await _load(silent: true);
    }
  }

  Future<void> _onArchive() async {
    final m = _meter;
    if (m == null) return;
    DateTime archiveDate = DateTime.now();
    String reason = 'dismantled';
    final noteCtrl = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (dlgCtx, ss) => AlertDialog(
          title: Row(
            children: [
              Expanded(child: Text('Архивировать ПУ № ${m.serialNumber}?')),
              const MeterHelpButton(
                initialSection: MeterHelpSection.meters,
                compact: true,
              ),
            ],
          ),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const MeterFieldHint(
                    'Используйте архив при демонтаже без установки нового прибора. Если счётчик меняют на новый — выберите «Заменить».',
                    padding: EdgeInsets.only(bottom: 10),
                  ),
                  if (m.hasGisNumber)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        'После локальной архивации прибор попадёт в очередь ручных действий — его нужно также архивировать в ЛК ГИС ЖКХ.',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.orange(dlgCtx),
                        ),
                      ),
                    ),
                  InkWell(
                    onTap: () async {
                      final d = await showDatePicker(
                        context: dlgCtx,
                        initialDate: archiveDate,
                        firstDate: DateTime(2000),
                        lastDate: DateTime.now().add(const Duration(days: 31)),
                      );
                      if (d != null) ss(() => archiveDate = d);
                    },
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Дата архивации',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      child: Text(
                        MeterUiHelper.formatIsoDateRu(
                          MeterUiHelper.toIsoDate(archiveDate),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: reason,
                    isDense: true,
                    decoration: const InputDecoration(
                      labelText: 'Причина',
                      helperText: 'Причина снятия прибора с учёта из акта',
                      helperMaxLines: 2,
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: [
                      for (final c in MeterUiHelper.archiveReasonCodes)
                        DropdownMenuItem(
                          value: c,
                          child: Text(MeterUiHelper.archiveReasonLabel(c)),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) ss(() => reason = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Примечание',
                      helperText: 'Номер акта демонтажа или комментарий для коллег',
                      helperMaxLines: 2,
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dlgCtx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dlgCtx, true),
              child: const Text('В архив'),
            ),
          ],
        ),
      ),
    );
    final note = noteCtrl.text;
    noteCtrl.dispose();
    if (confirmed != true) return;

    try {
      await ref.read(meterServiceProvider).archiveMeter(
            m.id,
            archiveDate: archiveDate,
            archiveReason: reason,
            note: note,
          );
      _toast('Прибор переведён в архив');
      await _load(silent: true);
    } catch (e) {
      _toast(extractMeterError(e).message, isError: true);
    }
  }

  Future<void> _onRestore() async {
    final m = _meter;
    if (m == null) return;
    try {
      await ref.read(meterServiceProvider).restoreMeter(m.id);
      _toast('Прибор восстановлен из архива');
      await _load(silent: true);
    } catch (e) {
      _toast(extractMeterError(e).message, isError: true);
    }
  }

  Future<void> _onDelete() async {
    final m = _meter;
    if (m == null) return;
    final ok = await showIosConfirmDialog(
      context,
      title: 'Удалить прибор № ${m.serialNumber}?',
      message:
          'Удаление доступно только для приборов без номера ГИС и без истории показаний.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!ok) return;
    try {
      await ref.read(meterServiceProvider).deleteMeter(m.id);
      if (mounted) {
        _toast('Прибор учёта удалён');
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      _toast(extractMeterError(e).message, isError: true);
    }
  }

  Future<void> _onCancelValue(MeterValueModel val) async {
    final ok = await showIosConfirmDialog(
      context,
      title: 'Отменить показание?',
      message:
          'Показание ${val.formatValuesSummary()} от ${MeterUiHelper.formatIsoDateRu(val.readingDate)} будет помечено как отменённое, а расход следующего периода пересчитается.',
      confirmLabel: 'Отменить показание',
      isDestructive: true,
      icon: Icons.cancel_outlined,
    );
    if (!ok) return;
    try {
      await ref.read(meterServiceProvider).cancelValue(val.id);
      _toast('Показание отменено');
      await _load(silent: true);
    } catch (e) {
      _toast(extractMeterError(e).message, isError: true);
    }
  }

  void _openOtherMeter(int otherId) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MeterDetailScreen(meterId: otherId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canWrite = perms.hasPermission(PermissionKey.meterWrite);
    final canReadings = perms.hasPermission(PermissionKey.meterReadings);
    final m = _meter;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          m != null ? 'ПУ № ${m.serialNumber}' : 'Прибор учёта #${widget.meterId}',
        ),
        actions: [
          const MeterHelpButton(initialSection: MeterHelpSection.meters),
          if (m != null && canWrite)
            IosCircleIconButton(
              key: const Key('meter_detail_edit_btn'),
              icon: Icons.edit_outlined,
              tooltip: 'Редактировать паспорт ПУ',
              onPressed: _onEdit,
            ),
          const SizedBox(width: 6),
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _load,
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: AppTheme.red(context),
                  title: 'Не удалось загрузить ПУ',
                  subtitle: _error!,
                  action: FilledButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Повторить'),
                  ),
                )
              : m == null
                  ? const SizedBox.shrink()
                  : Center(
                      child: IosAdaptiveBody(
                        child: RefreshIndicator(
                          onRefresh: _load,
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                            children: [
                              _buildPassportCard(m, canWrite, canReadings),
                              const SizedBox(height: 12),
                              _buildRelationsCard(m),
                              const SizedBox(height: 12),
                              _buildChartCard(m),
                              const SizedBox(height: 12),
                              _buildHistoryCard(m, canReadings),
                              if (_logs.isNotEmpty) ...[
                                const SizedBox(height: 12),
                                _buildAuditLogCard(),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
    );
  }

  Widget _buildPassportCard(
    MeterModel m,
    bool canWrite,
    bool canReadings,
  ) {
    final cs = Theme.of(context).colorScheme;
    final res = m.primaryResource;
    final resCode = res?.resource ?? 'cold_water';
    final resColor = MeterUiHelper.resourceColor(resCode);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: MeterUiHelper.resourceIcon(resCode),
                color: resColor,
                size: 42,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${m.brand} ${m.model} · № ${m.serialNumber}',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${MeterUiHelper.meterKindLabel(m.meterKind)}'
                      '${m.locationName != null ? ' · ${m.locationName}' : ''}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurface.withAlpha(160),
                      ),
                    ),
                  ],
                ),
              ),
              IosStatusPill(
                label: m.isActive ? 'Активен' : 'Архив',
                color: m.isActive ? AppTheme.green(context) : Colors.blueGrey,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              MeterVerificationBadge(
                status: m.verificationStatus,
                daysLeft: m.daysUntilVerification,
                nextVerificationDate: m.nextVerificationDate,
              ),
              MeterGisBadge(
                hasGisNumber: m.hasGisNumber,
                gisSyncStatus: m.gisSyncStatus,
                gisArchivePending: m.gisArchivePending,
                compact: false,
              ),
              if (m.gisReadingsLocked)
                IosStatusPill(
                  label: 'Есть показания в ГИС (lock)',
                  color: orange,
                ),
            ],
          ),

          if (m.gisStatusText != null && m.gisStatusText!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: (m.gisSyncStatus == 'error' ? red : orange).withAlpha(20),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                'Статус ГИС: ${m.gisStatusText}',
                style: TextStyle(
                  fontSize: 12,
                  color: m.gisSyncStatus == 'error' ? red : cs.onSurface,
                ),
              ),
            ),
          ],

          const SizedBox(height: 12),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            children: [
              _kv('Номер в ГИС', m.gisMeterNumber ?? '—'),
              _kv('Тарифность', '${m.tariffCount}'),
              if (m.transformationCoeff != null)
                _kv('K трансф.', MeterUiHelper.displayNumber(m.transformationCoeff)),
              if (m.digitCapacity != null)
                _kv('Разрядность', '${m.digitCapacity}'),
              _kv('Ввод в экспл.', MeterUiHelper.formatIsoDateRu(m.commissioningDate)),
              _kv('Посл. поверка', MeterUiHelper.formatIsoDateRu(m.lastVerificationDate)),
              _kv('След. поверка', MeterUiHelper.formatIsoDateRu(m.nextVerificationDate)),
              if (m.verificationIntervalYears != null)
                _kv('МПИ', '${m.verificationIntervalYears} лет'),
              if (m.factorySealDate != null)
                _kv('Опломб. изг.', MeterUiHelper.formatIsoDateRu(m.factorySealDate)),
              if (m.isArchived) ...[
                _kv('Дата архивации', MeterUiHelper.formatIsoDateRu(m.archiveDate)),
                if (m.archiveReason != null)
                  _kv('Причина', MeterUiHelper.archiveReasonLabel(m.archiveReason!)),
              ],
            ],
          ),

          if (m.notes != null && m.notes!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Примечание: ${m.notes}',
              style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(180)),
            ),
          ],

          // ── Кнопки операций ──
          if (canReadings || canWrite) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (canReadings && m.isActive)
                  FilledButton.icon(
                    key: const Key('meter_detail_add_reading_btn'),
                    onPressed: _onAddReading,
                    icon: const Icon(Icons.add_chart_rounded, size: 17),
                    label: const Text('Внести показания'),
                  ),
                if (canWrite && m.isActive) ...[
                  OutlinedButton.icon(
                    key: const Key('meter_detail_verify_btn'),
                    onPressed: _onVerify,
                    icon: const Icon(Icons.verified_outlined, size: 17),
                    label: const Text('Поверка'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('meter_detail_replace_btn'),
                    onPressed: _onReplace,
                    icon: const Icon(Icons.swap_horiz_rounded, size: 17),
                    label: const Text('Заменить'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('meter_detail_archive_btn'),
                    onPressed: _onArchive,
                    icon: const Icon(Icons.archive_outlined, size: 17),
                    label: const Text('В архив'),
                  ),
                ],
                if (canWrite && m.isArchived)
                  FilledButton.tonalIcon(
                    onPressed: _onRestore,
                    icon: const Icon(Icons.unarchive_outlined, size: 17),
                    label: const Text('Восстановить'),
                  ),
                if (canWrite && !m.hasGisNumber)
                  TextButton.icon(
                    onPressed: _onDelete,
                    icon: Icon(Icons.delete_outline_rounded, size: 17, color: red),
                    label: Text('Удалить', style: TextStyle(color: red)),
                  ),
              ],
            ),
            const MeterActionHint(
              '«Внести показания» — приём цифр и расчёт Δ · «Поверка» — продление срока поверки · «Заменить» — закрыть старый и сразу создать новый ПУ · «В архив» — демонтаж без замены · карандаш вверху — правка паспорта.',
              padding: EdgeInsets.only(top: 6),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRelationsCard(MeterModel m) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Ресурсы, привязки и цепочка замен',
            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final r in m.resources)
                Chip(
                  avatar: Icon(
                    MeterUiHelper.resourceIcon(r.resource),
                    size: 16,
                    color: MeterUiHelper.resourceColor(r.resource),
                  ),
                  label: Text(
                    '${r.resourceLabel} (${r.shortUnit})'
                    '${r.baseValueT1 != null ? ' · база ${MeterUiHelper.displayNumber(r.baseValueT1)}' : ''}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
            ],
          ),
          if (m.accounts.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Лицевые счета:',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: cs.onSurface.withAlpha(150),
              ),
            ),
            const SizedBox(height: 4),
            for (final a in m.accounts)
              Text(
                '• Л/С ${a.accountNumber ?? a.accountId}'
                '${a.apartment != null ? ' (кв. ${a.apartment})' : ''}'
                '${a.fio != null ? ' — ${a.fio}' : ''}'
                '${a.jkuIdentifier != null ? ' · ИЖКУ ${a.jkuIdentifier}' : ''}',
                style: const TextStyle(fontSize: 12.5),
              ),
          ],
          if (m.rooms.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Комнаты: ${m.rooms.map((r) => r.roomNumber ?? r.gisRoomUniqueNumber ?? '#${r.id}').join(', ')}',
              style: const TextStyle(fontSize: 12.5),
            ),
          ],
          if (m.links.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Связанные ПУ: ${m.links.map((l) => l.linkedGisMeterNumber ?? '#${l.linkedMeterId}').join(', ')}',
              style: const TextStyle(fontSize: 12.5),
            ),
          ],
          if (m.replacesMeterId != null || m.replacedByMeterId != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (m.replacesMeterId != null)
                  ActionChip(
                    avatar: const Icon(Icons.arrow_back_rounded, size: 16),
                    label: Text('Установлен взамен ПУ #${m.replacesMeterId}'),
                    onPressed: () => _openOtherMeter(m.replacesMeterId!),
                  ),
                if (m.replacedByMeterId != null)
                  ActionChip(
                    avatar: const Icon(Icons.arrow_forward_rounded, size: 16),
                    label: Text('Заменён на ПУ #${m.replacedByMeterId}'),
                    onPressed: () => _openOtherMeter(m.replacedByMeterId!),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildChartCard(MeterModel m) {
    final filtered = _values.where((v) {
      if (v.status != 'active' || v.readingType == 'base') return false;
      if (_selectedResourceId != null && v.meterResourceId != _selectedResourceId) {
        return false;
      }
      return v.totalDelta != null;
    }).toList();

    // Берём последние 12 периодов в хронологическом порядке.
    final points = filtered.take(12).toList().reversed.toList();
    if (points.isEmpty) {
      return const SizedBox.shrink();
    }

    BigInt maxScaled = BigInt.one;
    for (final p in points) {
      final s = p.totalDelta!.scaled;
      if (s > maxScaled) maxScaled = s;
    }

    final activeRes = m.resources.firstWhere(
      (r) => r.id == _selectedResourceId,
      orElse: () => m.primaryResource ?? m.resources.first,
    );
    final barColor = MeterUiHelper.resourceColor(activeRes.resource);
    final unit = activeRes.shortUnit;

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Динамика расхода по периодам',
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                unit,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 120,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final p in points)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text(
                            p.totalDelta!.format(comma: true, maxFrac: 1),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Container(
                            height: ((p.totalDelta!.scaled * BigInt.from(78)) ~/
                                    maxScaled)
                                .toInt()
                                .clamp(4, 78)
                                .toDouble(),
                            decoration: BoxDecoration(
                              color: barColor.withAlpha(200),
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            p.period != null && p.period!.length >= 7
                                ? '${p.period!.substring(5, 7)}.${p.period!.substring(2, 4)}'
                                : '—',
                            style: TextStyle(
                              fontSize: 9.5,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withAlpha(140),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHistoryCard(MeterModel m, bool canReadings) {
    final cs = Theme.of(context).colorScheme;
    final visible = _selectedResourceId == null
        ? _values
        : _values
            .where((v) => v.meterResourceId == _selectedResourceId)
            .toList();

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'История показаний',
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                ),
              ),
              FilterChip(
                label: const Text('С отменёнными', style: TextStyle(fontSize: 11.5)),
                selected: _showInactiveValues,
                onSelected: (v) {
                  setState(() => _showInactiveValues = v);
                  _load();
                },
              ),
            ],
          ),
          if (m.resources.length > 1) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              children: [
                for (final r in m.resources)
                  ChoiceChip(
                    label: Text(MeterUiHelper.resourceShortLabel(r.resource)),
                    selected: _selectedResourceId == r.id,
                    onSelected: (_) => setState(() => _selectedResourceId = r.id),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Text(
                'Показаний ещё нет.',
                style: TextStyle(color: cs.onSurface.withAlpha(140)),
              ),
            )
          else
            Column(
              children: [
                for (int i = 0; i < visible.length; i++) ...[
                  _buildValueRow(m, visible[i], canReadings),
                  if (i < visible.length - 1)
                    Divider(
                      height: 14,
                      thickness: 0.75,
                      color: cs.onSurface.withAlpha(18),
                    ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildValueRow(
    MeterModel m,
    MeterValueModel v,
    bool canReadings,
  ) {
    final cs = Theme.of(context).colorScheme;
    final isInactive = v.status != 'active';
    final canCancel = canReadings &&
        v.status == 'active' &&
        v.readingType != 'base' &&
        v.exportedToGisAt == null;

    return Opacity(
      opacity: isInactive ? 0.55 : 1.0,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      MeterUiHelper.formatPeriodRu(v.period),
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'от ${MeterUiHelper.formatIsoDateRu(v.readingDate)}',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurface.withAlpha(145),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  'Показание: ${v.formatValuesSummary(tariffCount: m.tariffCount)}'
                  '${v.totalDelta != null ? '  ·  Δ ${v.totalDelta!.toDisplayString()}' : ''}',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    IosStatusPill(
                      label: MeterUiHelper.readingTypeLabel(v.readingType),
                      color: AppTheme.accent(context),
                    ),
                    IosStatusPill(
                      label: MeterUiHelper.valueSourceLabel(v.source),
                      color: Colors.blueGrey,
                    ),
                    if (v.exportedToGisAt != null)
                      IosStatusPill(
                        label: v.gisStatus == 'accepted'
                            ? 'ГИС: принят'
                            : (v.gisStatus == 'error'
                                ? 'ГИС: ошибка'
                                : 'Выгружено в ГИС'),
                        color: v.gisStatus == 'error'
                            ? AppTheme.red(context)
                            : AppTheme.systemIndigo,
                      ),
                    if (isInactive)
                      IosStatusPill(
                        label: v.status == 'cancelled' ? 'Отменено' : 'Замещено',
                        color: Colors.grey,
                      ),
                    for (final flag in v.anomalyFlags)
                      IosStatusPill(
                        label: MeterUiHelper.anomalyLabel(flag),
                        color: AppTheme.orange(context),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (canCancel)
            IconButton(
              tooltip: 'Отменить показание',
              icon: Icon(
                Icons.cancel_outlined,
                size: 19,
                color: AppTheme.red(context),
              ),
              onPressed: () => _onCancelValue(v),
            ),
        ],
      ),
    );
  }

  Widget _buildAuditLogCard() {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      key: const Key('meter_detail_audit_card'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Журнал изменений ПУ',
            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          for (int i = 0; i < _logs.length; i++) ...[
            Builder(builder: (_) {
              final entry = _logs[i];
              final dt = entry.timestamp.toLocal();
              final stamp =
                  '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year} '
                  '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            entry.userName?.isNotEmpty == true
                                ? entry.userName!
                                : 'Система',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Text(
                          stamp,
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurface.withAlpha(140),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      entry.displayDescription,
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurface.withAlpha(190),
                      ),
                    ),
                  ],
                ),
              );
            }),
            if (i < _logs.length - 1)
              Divider(
                height: 10,
                thickness: 0.75,
                color: cs.onSurface.withAlpha(18),
              ),
          ],
        ],
      ),
    );
  }

  Widget _kv(String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      width: 150,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(135)),
          ),
          const SizedBox(height: 1),
          Text(
            value,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
