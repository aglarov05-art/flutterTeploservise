/// Вкладка «Обслуживание» Цифрового двойника котельной (Фаза 4, Слайды 5, 7, 9 PDF v2).
///
/// Стиль iOS 27.2.1 Liquid Glass, адаптивно для Mobile (`375×812`), Web, macOS и Windows (`1440×900+`).
/// Отображает:
/// - 3 счётчика состояния ТО/ППР (`Просрочено`, `Ближайшие (14 дн / 150 ч)`, `В графике`) + поверки КИПиА;
/// - прогресс-бары наработки моточасов до следующего ТО по каждому котлу/агрегату;
/// - регламентные задачи с выполнением в 1 клик (iOS-диалог акта, фактическая наработка,
///   запись в `EquipmentChangeLog` + автосдвиг цикла) и диалогом добавления новой задачи;
/// - реестр сроков поверок датчиков и газоанализаторов с 1-клик планированием поверки + лента истории работ.
///
/// 100% Web-совместим, 0 `dart:io`.
library;

import '../../../utils/error_message_mapper.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../providers/boiler_digital_twin_provider.dart';
import '../../../services/equipment_service.dart';
import '../../../services/telemetry_service.dart';
import '../../../utils/realtime_screen_mixin.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';

class TwinMaintenanceTab extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final bool canWrite;
  final BoilerHouseMaintenanceOverviewModel? initialOverview;
  final Future<void> Function(MaintenanceTaskModel task, String? notes)? onCompleteTaskOverride;

  const TwinMaintenanceTab({
    super.key,
    required this.boilerHouseId,
    this.canWrite = false,
    this.initialOverview,
    this.onCompleteTaskOverride,
  });

  @override
  ConsumerState<TwinMaintenanceTab> createState() => _TwinMaintenanceTabState();
}

class _TwinMaintenanceTabState extends ConsumerState<TwinMaintenanceTab>
    with RealtimeScreenMixin<TwinMaintenanceTab> {
  BoilerHouseMaintenanceOverviewModel? _overview;
  bool _loading = false;
  String? _error;
  String _taskFilter = 'open';
  int _loadGeneration = 0;

  static String _verificationStatus(VerificationDueModel item) {
    if (item.isOverdue) return 'overdue';
    return item.daysLeft < 14 ? 'due_soon' : 'scheduled';
  }

  Map<String, String> get _filterLabels => {
    'open': 'Актуальные',
    'overdue': 'Просроч.',
    if (_taskFilter == 'due_soon') 'due_soon': 'Ближайшие',
    if (_taskFilter == 'scheduled') 'scheduled': 'В графике',
    'completed': 'Выполн.',
    'all': 'Все',
  };

  bool _matchesFilter(String status) {
    if (_taskFilter == 'all') return true;
    if (_taskFilter == 'open') return status != 'completed';
    return _taskFilter == status;
  }

  final Set<int> _busyTaskIds = <int>{};

  @override
  void initState() {
    super.initState();
    _overview = widget.initialOverview;
    subscribeRealtime(
      twinEvents,
      where: (e) => affectsBoilerHouse(e, widget.boilerHouseId),
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
    );
    if (widget.initialOverview == null) {
      Future.microtask(_load);
    }
  }

  @override
  void didUpdateWidget(covariant TwinMaintenanceTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialOverview != oldWidget.initialOverview || widget.boilerHouseId != oldWidget.boilerHouseId) {
      _loadGeneration++;
      _overview = widget.initialOverview;
      _error = null;
      _loading = false;
      if (widget.boilerHouseId != oldWidget.boilerHouseId) _taskFilter = 'open';
      if (widget.initialOverview == null) _load();
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!mounted || widget.initialOverview != null) return;
    final generation = ++_loadGeneration;
    setState(() {
      _loading = !silent || _overview == null;
      _error = null;
    });
    try {
      final ov = await ref
          .read(telemetryServiceProvider)
          .fetchMaintenanceOverview(widget.boilerHouseId);
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _overview = ov;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted && generation == _loadGeneration) {
        setState(() {
          if (!silent || _overview == null) _error = ErrorMessageMapper.map(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _handleCompleteTask(MaintenanceTaskModel task) async {
    if (_busyTaskIds.contains(task.id)) return;
    final res = await showDialog<_CompleteTaskResult>(
      context: context,
      builder: (_) => _CompleteMaintenanceDialog(task: task),
    );
    if (res == null || !mounted || widget.boilerHouseId != task.boilerHouseId) return;

    setState(() => _busyTaskIds.add(task.id));
    try {
      if (widget.onCompleteTaskOverride != null) {
        await widget.onCompleteTaskOverride!(task, res.notes);
      } else {
        await ref.read(telemetryServiceProvider).completeMaintenanceTask(
              widget.boilerHouseId,
              task.id,
              notes: res.notes,
              createNext: res.createNext,
              actualOperatingHours: res.actualOperatingHours,
            );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Работа зафиксирована в журнале обслуживания')),
        );
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка выполнения задачи: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyTaskIds.remove(task.id));
    }
  }

  Future<void> _openCreateTaskDialog(
    BoilerHouseMaintenanceOverviewModel ov, {
    String initialTaskType = 'to_hours',
    int? initialUnitId,
    int? initialComponentId,
    String? initialTitle,
    int? initialIntervalDays,
  }) async {
    final units = ov.unitProgress.where((unit) => unit.status != 'decommissioned').toList();
    final res = await showDialog<_CreateTaskResult>(
      context: context,
      builder: (_) => _CreateMaintenanceTaskDialog(
        units: units,
        initialTaskType: initialTaskType,
        initialUnitId: initialComponentId != null
            ? initialUnitId
            : initialUnitId ?? (units.isNotEmpty ? units.first.unitId : null),
        initialComponentId: initialComponentId,
        initialTitle: initialTitle,
        initialIntervalDays: initialIntervalDays,
      ),
    );
    if (res == null || !mounted || widget.boilerHouseId != ov.boilerHouseId) return;

    try {
      await ref.read(telemetryServiceProvider).createMaintenanceTask(
            widget.boilerHouseId,
            equipmentUnitId: res.equipmentUnitId,
            componentId: res.componentId,
            taskType: res.taskType,
            title: res.title,
            intervalHours: res.intervalHours,
            intervalDays: res.intervalDays,
            notes: res.notes,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Регламентная задача добавлена')),
        );
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка создания задачи: $e')),
        );
      }
    }
  }

  static String _fmtDate(DateTime dt) {
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.day)}.${two(l.month)}.${l.year}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final accent = AppTheme.accent(context);
    final ov = _overview;
    final planned = <int, MaintenanceTaskModel>{
      for (final task in ov?.tasks ?? const <MaintenanceTaskModel>[])
        if (task.taskType == 'verification' && task.status != 'completed' && task.componentId != null)
          task.componentId!: task,
    };
    final instruments = ov?.verificationsDue ?? const <VerificationDueModel>[];
    final visibleInstruments = instruments.where((v) => _matchesFilter(_verificationStatus(v))).toList();
    // Один и тот же прибор может иметь срок в паспорте и задачу в графике.
    int unplanned(String status) => instruments.where((v) =>
        !planned.containsKey(v.componentId) && _verificationStatus(v) == status).length;
    final overdueVerifications = planned.values.where((t) => t.status == 'overdue').length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 680;

        return Column(
          key: const ValueKey('twin_tab_maintenance_body'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Шапка iOS 27.2.1 Liquid Glass
            IosGlassCard(
              padding: EdgeInsets.all(isCompact ? 12 : 14),
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IosSquircleIcon(
                        icon: Icons.build_circle_rounded,
                        color: accent,
                        size: 38,
                      ),
                      const SizedBox(width: 11),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Обслуживание (ТО / ППР) и поверки КИПиА',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.25,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              'Автоучёт наработки по IoT, регламентные работы и календарь поверок',
                              style: TextStyle(
                                fontSize: 12,
                                color: onSurface.withValues(alpha: 0.60),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (widget.canWrite && ov != null)
                        FilledButton.icon(
                          key: const ValueKey('maint_add_task_btn'),
                          onPressed: () => _openCreateTaskDialog(ov),
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: const Text('Задача ТО', style: TextStyle(fontSize: 12.5)),
                        ),
                      if (widget.initialOverview == null)
                        IosCircleIconButton(
                          icon: Icons.refresh_rounded,
                          tooltip: 'Обновить сводку ТО',
                          size: 34,
                          iconSize: 18,
                          onPressed: _loading ? null : _load,
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            if (_loading && ov == null)
              const Padding(
                padding: EdgeInsets.all(36),
                child: Center(child: CircularProgressIndicator.adaptive()),
              )
            else if (_error != null && ov == null)
              IosGlassCard(
                child: IosEmptyState(
                  icon: Icons.cloud_off_rounded,
                  iconColor: red,
                  title: 'Не удалось загрузить график обслуживания',
                  subtitle: _error!,
                  action: FilledButton.tonalIcon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('Повторить'),
                  ),
                ),
              )
            else if (ov != null) ...[
              // 3 счётчика статуса ТО (выровненные по высоте)
              LayoutBuilder(
                builder: (ctx, box) {
                  final stack = box.maxWidth < 560;
                  final cards = [
                    _MaintCounterCard(
                      key: const ValueKey('maint_cnt_overdue'),
                      icon: Icons.warning_amber_rounded,
                      title: 'Просрочено',
                      subtitle:
                          'ТО: ${ov.overdueCount - overdueVerifications} · Поверки: ${overdueVerifications + unplanned('overdue')}',
                      count: ov.overdueCount + unplanned('overdue'),
                      color: red,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _taskFilter = 'overdue');
                      },
                    ),
                    _MaintCounterCard(
                      key: const ValueKey('maint_cnt_due_soon'),
                      icon: Icons.schedule_rounded,
                      title: 'Ближайшие',
                      subtitle: 'Меньше 14 дней или 150 ч',
                      count: ov.dueSoonCount + unplanned('due_soon'),
                      color: orange,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _taskFilter = 'due_soon');
                      },
                    ),
                    _MaintCounterCard(
                      key: const ValueKey('maint_cnt_scheduled'),
                      icon: Icons.verified_rounded,
                      title: 'В графике',
                      subtitle: 'Выполнено всего: ${ov.completedCount}',
                      count: ov.scheduledCount + unplanned('scheduled'),
                      color: green,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _taskFilter = 'scheduled');
                      },
                    ),
                  ];
                  if (stack) {
                    return Column(
                      children: [
                        for (int i = 0; i < cards.length; i++) ...[
                          if (i > 0) const SizedBox(height: 8),
                          cards[i],
                        ],
                      ],
                    );
                  }
                  return IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (int i = 0; i < cards.length; i++) ...[
                          if (i > 0) const SizedBox(width: 10),
                          Expanded(child: cards[i]),
                        ],
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),

              // Прогресс наработки агрегатов до следующего ТО
              if (ov.unitProgress.isNotEmpty) ...[
                IosGlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.av_timer_rounded,
                            color: accent,
                            size: 30,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Наработка агрегатов до следующего ТО',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      for (int i = 0; i < ov.unitProgress.length; i++) ...[
                        if (i > 0) const SizedBox(height: 10),
                        _UnitRuntimeBarRow(
                          progress: ov.unitProgress[i],
                          green: green,
                          orange: orange,
                          red: red,
                          formatDate: _fmtDate,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Регламентные задачи ТО/ППР
              IosGlassCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (isCompact) ...[
                      Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.checklist_rounded,
                            color: accent,
                            size: 30,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'График регламентных работ',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      IosSegmentedControl<String>(
                        segments: _filterLabels,
                        selected: _taskFilter,
                        onChanged: (code) {
                          HapticFeedback.selectionClick();
                          setState(() => _taskFilter = code);
                        },
                      ),
                    ] else
                      Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.checklist_rounded,
                            color: accent,
                            size: 30,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'График регламентных работ',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          SizedBox(
                            width: 340,
                            child: IosSegmentedControl<String>(
                              segments: _filterLabels,
                              selected: _taskFilter,
                              onChanged: (code) {
                                HapticFeedback.selectionClick();
                                setState(() => _taskFilter = code);
                              },
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 12),
                    Builder(
                      builder: (ctx) {
                        final shown = ov.tasks.where((t) => _matchesFilter(t.status)).toList();
                        if (shown.isEmpty) {
                          return IosEmptyState(
                            icon: Icons.task_alt_rounded,
                            iconColor: green,
                            title: 'Нет задач в выбранной категории',
                            subtitle: _taskFilter == 'overdue'
                                ? 'Просроченных регламентных работ нет.'
                                : 'Создайте задачу ТО или переключите фильтр.',
                          );
                        }
                        return Column(
                          children: [
                            for (int i = 0; i < shown.length; i++) ...[
                              if (i > 0)
                                Divider(height: 18, color: onSurface.withValues(alpha: 0.08)),
                              _MaintenanceTaskRow(
                                task: shown[i],
                                canWrite: widget.canWrite,
                                isBusy: _busyTaskIds.contains(shown[i].id),
                                green: green,
                                orange: orange,
                                red: red,
                                accent: accent,
                                formatDate: _fmtDate,
                                onComplete: () => _handleCompleteTask(shown[i]),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),

              // Поверки КИПиА
              if (visibleInstruments.isNotEmpty) ...[
                const SizedBox(height: 12),
                IosGlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.verified_user_rounded,
                            color: ov.verificationsOverdueCount > 0 ? red : orange,
                            size: 30,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Поверки КИПиА и газоанализаторов',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          IosStatusPill(
                            label: '${visibleInstruments.length}',
                            color: ov.verificationsOverdueCount > 0 ? red : orange,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      for (int i = 0; i < visibleInstruments.length; i++) ...[
                        if (i > 0) Divider(height: 14, color: onSurface.withValues(alpha: 0.08)),
                        _VerificationRow(
                          item: visibleInstruments[i],
                          canWrite: widget.canWrite && widget.initialOverview == null &&
                              !planned.containsKey(visibleInstruments[i].componentId),
                          red: red,
                          orange: orange,
                          green: green,
                          accent: accent,
                          formatDate: _fmtDate,
                          onScheduleVerification: () => _openCreateTaskDialog(
                            ov,
                            initialTaskType: 'verification',
                            initialUnitId: visibleInstruments[i].equipmentUnitId,
                            initialComponentId: visibleInstruments[i].componentId,
                            initialTitle: 'Поверка: ${visibleInstruments[i].slotName}',
                            initialIntervalDays: 365,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],

              // История выполненных работ
              if (ov.recentHistory.isNotEmpty) ...[
                const SizedBox(height: 12),
                IosGlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.history_rounded,
                            color: green,
                            size: 30,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Последние выполненные работы и замены',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      for (int i = 0; i < ov.recentHistory.take(8).length; i++) ...[
                        if (i > 0) Divider(height: 12, color: onSurface.withValues(alpha: 0.07)),
                        Builder(
                          builder: (_) {
                            final h = ov.recentHistory[i];
                            final isVerif = h.eventType == 'verification';
                            final hColor = isVerif ? green : accent;
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                IosSquircleIcon(
                                  icon: isVerif
                                      ? Icons.verified_rounded
                                      : Icons.handyman_rounded,
                                  color: hColor,
                                  size: 26,
                                  iconSize: 14,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        [
                                          if (h.equipmentUnitName != null) h.equipmentUnitName!,
                                          if (h.notes != null && h.notes!.isNotEmpty) h.notes!,
                                        ].join(' · '),
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _fmtDate(h.performedAt),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: onSurface.withValues(alpha: 0.56),
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ],
        );
      },
    );
  }
}

class _CompleteTaskResult {
  final String? notes;
  final bool createNext;
  final int? actualOperatingHours;

  const _CompleteTaskResult({
    this.notes,
    required this.createNext,
    this.actualOperatingHours,
  });
}

class _CompleteMaintenanceDialog extends StatefulWidget {
  final MaintenanceTaskModel task;
  const _CompleteMaintenanceDialog({required this.task});

  @override
  State<_CompleteMaintenanceDialog> createState() => _CompleteMaintenanceDialogState();
}

class _CompleteMaintenanceDialogState extends State<_CompleteMaintenanceDialog> {
  final _notesCtrl = TextEditingController();
  late final TextEditingController _hoursCtrl;
  bool _createNext = true;

  @override
  void initState() {
    super.initState();
    // Текущее показание служит подсказкой. Изменение отправляем только
    // при явном вводе, чтобы фоновая телеметрия не потеряла наработку.
    _hoursCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    _hoursCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final green = AppTheme.green(context);
    final task = widget.task;

    return IosDialogShell(
      maxWidth: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IosSheetHeader(
            title: 'Выполнить ТО / Поверку',
            subtitle: task.equipmentUnitName ?? task.taskTypeLabel,
            icon: Icons.task_alt_rounded,
            iconColor: green,
            showHandle: false,
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    task.title,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _notesCtrl,
                    maxLines: 3,
                    decoration: InputDecoration(
                      labelText: 'Акт / комментарий (что сделано)',
                      filled: true,
                      fillColor: isDark
                          ? Colors.white.withValues(alpha: 0.05)
                          : Colors.black.withValues(alpha: 0.035),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AppTheme.glassBorder(context)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AppTheme.glassBorder(context)),
                      ),
                    ),
                  ),
                  if (task.equipmentUnitId != null) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _hoursCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: 'Уточнить наработку (необязательно)',
                        hintText: task.currentOperatingHours?.toString(),
                        suffixText: 'ч',
                        isDense: true,
                        filled: true,
                        fillColor: isDark
                            ? Colors.white.withValues(alpha: 0.05)
                            : Colors.black.withValues(alpha: 0.035),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: AppTheme.glassBorder(context)),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: AppTheme.glassBorder(context)),
                        ),
                      ),
                    ),
                  ],
                  if (task.intervalHours != null || task.intervalDays != null) ...[
                    const SizedBox(height: 10),
                    IosGlassCard(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      child: SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        value: _createNext,
                        onChanged: (v) => setState(() => _createNext = v),
                        title: const Text(
                          'Автоматически запланировать следующий цикл',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Divider(height: 0.75, thickness: 0.75, color: onSurface.withAlpha(18)),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Отмена'),
                  ),
                  FilledButton.icon(
                    key: const ValueKey('maint_confirm_complete_btn'),
                    onPressed: () {
                      final notesText = _notesCtrl.text.trim();
                      final parsedHours = int.tryParse(_hoursCtrl.text.trim());
                      Navigator.of(context).pop(
                        _CompleteTaskResult(
                          notes: notesText.isEmpty ? null : notesText,
                          createNext: _createNext,
                          actualOperatingHours: parsedHours,
                        ),
                      );
                    },
                    icon: const Icon(Icons.check_rounded, size: 17),
                    label: const Text('Подтвердить выполнение'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CreateTaskResult {
  final int? equipmentUnitId;
  final int? componentId;
  final String taskType;
  final String title;
  final int? intervalHours;
  final int? intervalDays;
  final String? notes;

  const _CreateTaskResult({
    this.equipmentUnitId,
    this.componentId,
    required this.taskType,
    required this.title,
    this.intervalHours,
    this.intervalDays,
    this.notes,
  });
}

class _CreateMaintenanceTaskDialog extends StatefulWidget {
  final List<MaintenanceUnitProgressModel> units;
  final String initialTaskType;
  final int? initialUnitId;
  final int? initialComponentId;
  final String? initialTitle;
  final int? initialIntervalDays;

  const _CreateMaintenanceTaskDialog({
    required this.units,
    required this.initialTaskType,
    this.initialUnitId,
    this.initialComponentId,
    this.initialTitle,
    this.initialIntervalDays,
  });

  @override
  State<_CreateMaintenanceTaskDialog> createState() => _CreateMaintenanceTaskDialogState();
}

class _CreateMaintenanceTaskDialogState extends State<_CreateMaintenanceTaskDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _hoursCtrl;
  late final TextEditingController _daysCtrl;
  final _notesCtrl = TextEditingController();
  late String _taskType;
  int? _selectedUnitId;
  bool _showValidation = false;

  @override
  void initState() {
    super.initState();
    _taskType = widget.initialTaskType;
    _selectedUnitId = widget.initialUnitId;
    _titleCtrl = TextEditingController(text: widget.initialTitle ?? '');
    _hoursCtrl = TextEditingController(text: _taskType == 'to_hours' ? '2000' : '');
    _daysCtrl = TextEditingController(
      text: widget.initialIntervalDays != null
          ? '${widget.initialIntervalDays}'
          : (_taskType == 'verification' ? '365' : (_taskType != 'to_hours' ? '180' : '')),
    );
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _hoursCtrl.dispose();
    _daysCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  int? get _hours => int.tryParse(_hoursCtrl.text.trim());
  int? get _days => int.tryParse(_daysCtrl.text.trim());

  String? _validate() {
    if (_titleCtrl.text.trim().length < 2) {
      return 'Укажите название регламентной работы (минимум 2 символа)';
    }
    if (_taskType == 'to_hours') {
      if (_selectedUnitId == null) return 'Для учёта моточасов выберите агрегат';
      final hours = _hours;
      if (hours == null || hours <= 0 || hours > 100000) {
        return 'Укажите интервал от 1 до 100 000 моточасов';
      }
    } else {
      final days = _days;
      if (days == null || days <= 0 || days > 3650) {
        return 'Укажите периодичность от 1 до 3650 дней';
      }
    }
    return null;
  }

  void _revalidate(String _) {
    if (_showValidation) setState(() {});
  }

  void _submit() {
    if (_validate() != null) {
      setState(() => _showValidation = true);
      return;
    }
    final notes = _notesCtrl.text.trim();
    Navigator.of(context).pop(
      _CreateTaskResult(
        equipmentUnitId: _selectedUnitId,
        componentId: widget.initialComponentId,
        taskType: _taskType,
        title: _titleCtrl.text.trim(),
        intervalHours: _taskType == 'to_hours' ? _hours : null,
        intervalDays: _taskType != 'to_hours' ? _days : null,
        notes: notes.isEmpty ? null : notes,
      ),
    );
  }

  InputDecoration _inputDec(BuildContext context, String label, {String? suffix}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InputDecoration(
      labelText: label,
      suffixText: suffix,
      isDense: true,
      filled: true,
      fillColor: isDark
          ? Colors.white.withValues(alpha: 0.05)
          : Colors.black.withValues(alpha: 0.035),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: AppTheme.glassBorder(context)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: AppTheme.glassBorder(context)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final validationError = _showValidation ? _validate() : null;

    return IosDialogShell(
      maxWidth: 520,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IosSheetHeader(
            title: 'Новая задача ТО / Поверки',
            subtitle: 'Регламентное обслуживание оборудования',
            icon: Icons.add_task_rounded,
            iconColor: accent,
            showHandle: false,
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (validationError != null) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: red.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: red.withValues(alpha: 0.35)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.error_outline_rounded, size: 17, color: red),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              validationError,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: red,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (widget.initialComponentId == null) ...[
                    const IosSectionHeader(
                      'Тип регламента',
                      padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                    ),
                    IosSegmentedControl<String>(
                      segments: const {
                        'to_hours': 'Моточасы',
                        'to_calendar': 'Календарь',
                        'verification': 'Поверка',
                        'seasonal_prep': 'К сезону',
                      },
                      selected: _taskType,
                      onChanged: (v) {
                        HapticFeedback.selectionClick();
                        setState(() {
                          _taskType = v;
                          if (v == 'verification' && _daysCtrl.text.isEmpty) {
                            _daysCtrl.text = '365';
                          } else if (v != 'to_hours' && _daysCtrl.text.isEmpty) {
                            _daysCtrl.text = '180';
                          } else if (v == 'to_hours' && _hoursCtrl.text.isEmpty) {
                            _hoursCtrl.text = '2000';
                          }
                        });
                      },
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: _titleCtrl,
                    onChanged: _revalidate,
                    decoration: _inputDec(context, 'Название работы (например, ТО-1 котла)'),
                  ),
                  if (widget.units.isNotEmpty && widget.initialComponentId == null) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int?>(
                      initialValue: _selectedUnitId,
                      isExpanded: true,
                      decoration: _inputDec(context, 'Агрегат'),
                      items: [
                        if (_taskType != 'to_hours')
                          const DropdownMenuItem<int?>(value: null, child: Text('Вся котельная')),
                        for (final u in widget.units)
                          DropdownMenuItem<int?>(
                            value: u.unitId,
                            child: Text('${u.unitName} (${TelemetryFormat.hoursRu(u.operatingHours)})'),
                          ),
                      ],
                      onChanged: (v) => setState(() => _selectedUnitId = v),
                    ),
                  ],
                  const SizedBox(height: 10),
                  if (_taskType == 'to_hours')
                    TextField(
                      controller: _hoursCtrl,
                      onChanged: _revalidate,
                      keyboardType: TextInputType.number,
                      decoration: _inputDec(context, 'Интервал наработки', suffix: 'ч'),
                    )
                  else
                    TextField(
                      controller: _daysCtrl,
                      onChanged: _revalidate,
                      keyboardType: TextInputType.number,
                      decoration: _inputDec(context, 'Периодичность', suffix: 'дн.'),
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _notesCtrl,
                    maxLines: 2,
                    decoration: _inputDec(context, 'Примечание (опционально)'),
                  ),
                ],
              ),
            ),
          ),
          Divider(height: 0.75, thickness: 0.75, color: onSurface.withAlpha(18)),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Отмена'),
                  ),
                  FilledButton.icon(
                    onPressed: _submit,
                    icon: const Icon(Icons.add_rounded, size: 17),
                    label: const Text('Создать'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MaintCounterCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final int count;
  final Color color;
  final VoidCallback? onTap;

  const _MaintCounterCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.count,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: color, size: 36),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.60)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$count',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w900,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _UnitRuntimeBarRow extends StatelessWidget {
  final MaintenanceUnitProgressModel progress;
  final Color green;
  final Color orange;
  final Color red;
  final String Function(DateTime) formatDate;

  const _UnitRuntimeBarRow({
    required this.progress,
    required this.green,
    required this.orange,
    required this.red,
    required this.formatDate,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final barColor = progress.healthStatus == 'overdue'
        ? red
        : (progress.healthStatus == 'due_soon' ? orange : green);
    final remLabel = progress.hoursRemaining == null
        ? 'Наработка: ${TelemetryFormat.hoursRu(progress.operatingHours)}'
        : (progress.hoursRemaining! <= 0
            ? (progress.hoursRemaining == 0 ? 'Достигнут срок ТО' : 'Просрочено на ${progress.hoursRemaining!.abs()} ч')
            : 'До ТО: ${progress.hoursRemaining} ч');
    final subLine = [
      'Наработка: ${TelemetryFormat.hoursRu(progress.operatingHours)}',
      if (progress.nextDueHours != null) 'Порог: ${TelemetryFormat.hoursRu(progress.nextDueHours)}',
      if (progress.lastMaintenanceAt != null) 'Посл. ТО: ${formatDate(progress.lastMaintenanceAt!)}',
    ].join(' · ');

    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : Colors.black.withValues(alpha: 0.025),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppTheme.glassBorder(context).withValues(alpha: 0.7),
          width: 0.7,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                progress.nextTaskTitle != null
                    ? '${progress.unitName} · ${progress.nextTaskTitle}'
                    : progress.unitName,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
              ),
              IosStatusPill(label: remLabel, color: barColor, showDot: true),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              minHeight: 7,
              value: (progress.progressPct / 100.0).clamp(0.0, 1.0),
              backgroundColor: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : Colors.black.withValues(alpha: 0.07),
              valueColor: AlwaysStoppedAnimation(barColor),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subLine,
            style: TextStyle(
              fontSize: 11.5,
              color: onSurface.withValues(alpha: 0.60),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _MaintenanceTaskRow extends StatelessWidget {
  final MaintenanceTaskModel task;
  final bool canWrite;
  final bool isBusy;
  final Color green;
  final Color orange;
  final Color red;
  final Color accent;
  final String Function(DateTime) formatDate;
  final VoidCallback onComplete;

  const _MaintenanceTaskRow({
    required this.task,
    required this.canWrite,
    required this.isBusy,
    required this.green,
    required this.orange,
    required this.red,
    required this.accent,
    required this.formatDate,
    required this.onComplete,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final stColor = task.status == 'overdue'
        ? red
        : (task.status == 'due_soon'
            ? orange
            : (task.status == 'completed' ? green : accent));

    final dueParts = <String>[];
    if (task.hoursRemaining != null && task.status != 'completed') {
      dueParts.add(
        task.hoursRemaining! <= 0
            ? 'просрочка ${task.hoursRemaining!.abs()} ч'
            : 'через ${task.hoursRemaining} ч (порог ${task.dueAtHours} ч)',
      );
    }
    if (task.dueAtDate != null && task.status != 'completed') {
      dueParts.add('до ${formatDate(task.dueAtDate!)}');
    }
    if (task.completedAt != null) {
      dueParts.add('выполнено ${formatDate(task.completedAt!)}');
    }

    return Column(
      key: ValueKey('maint_task_${task.id}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Wrap(
              spacing: 7,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                IosStatusPill(label: task.statusLabel, color: stColor, showDot: true),
                Text(
                  task.taskTypeLabel,
                  style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.62)),
                ),
                if (task.equipmentUnitName != null)
                  Text(
                    '· ${task.equipmentUnitName}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: onSurface.withValues(alpha: 0.82),
                    ),
                  ),
                if (task.componentSlotName != null)
                  Text(
                    '· ${task.componentSlotName}',
                    style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.62)),
                  ),
              ],
            ),
            if (canWrite && task.status != 'completed')
              FilledButton.tonalIcon(
                key: ValueKey('maint_complete_btn_${task.id}'),
                onPressed: isBusy ? null : onComplete,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                ),
                icon: isBusy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_circle_outline_rounded, size: 15),
                label: const Text('Выполнить', style: TextStyle(fontSize: 12)),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(task.title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        if (dueParts.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            dueParts.join(' · '),
            style: TextStyle(
              fontSize: 12,
              color: onSurface.withValues(alpha: 0.65),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
        if (task.notes != null && task.notes!.trim().isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            task.notes!.trim(),
            style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.56)),
          ),
        ],
        if (task.progressPct != null && task.status != 'completed') ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              minHeight: 4,
              value: (task.progressPct! / 100.0).clamp(0.0, 1.0),
              backgroundColor: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : Colors.black.withValues(alpha: 0.07),
              valueColor: AlwaysStoppedAnimation(stColor),
            ),
          ),
        ],
      ],
    );
  }
}

class _VerificationRow extends StatelessWidget {
  final VerificationDueModel item;
  final bool canWrite;
  final Color red;
  final Color orange;
  final Color green;
  final Color accent;
  final String Function(DateTime) formatDate;
  final VoidCallback onScheduleVerification;

  const _VerificationRow({
    required this.item,
    required this.canWrite,
    required this.red,
    required this.orange,
    required this.green,
    required this.accent,
    required this.formatDate,
    required this.onScheduleVerification,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final col = item.isOverdue ? red : (item.daysLeft < 14 ? orange : green);
    final label = item.isOverdue
        ? 'Срок истёк ${formatDate(item.nextVerificationAt)}'
        : 'Через ${item.daysLeft} дн. (${formatDate(item.nextVerificationAt)})';

    return Wrap(
      spacing: 10,
      runSpacing: 6,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IosSquircleIcon(
              icon: Icons.sensors_rounded,
              color: col,
              size: 28,
              iconSize: 15,
            ),
            const SizedBox(width: 9),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.slotName,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                  Text(
                    [
                      if (item.equipmentUnitName != null) item.equipmentUnitName!,
                      if (item.model != null && item.model!.isNotEmpty) item.model!,
                    ].join(' · '),
                    style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.58)),
                  ),
                ],
              ),
            ),
          ],
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IosStatusPill(label: label, color: col, showDot: true),
            if (canWrite)
              TextButton.icon(
                onPressed: onScheduleVerification,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: accent,
                ),
                icon: const Icon(Icons.event_available_rounded, size: 15),
                label: const Text('Запланировать', style: TextStyle(fontSize: 12)),
              ),
          ],
        ),
      ],
    );
  }
}
