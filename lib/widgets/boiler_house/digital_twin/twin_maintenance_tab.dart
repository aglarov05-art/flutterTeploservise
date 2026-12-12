/// Вкладка «Обслуживание» Цифрового двойника котельной (Фаза 4, Слайды 5, 7, 9 PDF v2).
///
/// Отображает:
/// - 3 счётчика состояния ТО/ППР (`Просрочено`, `Ближайшие (14 дн / 150 ч)`, `В графике`) + поверки КИПиА;
/// - прогресс-бары наработки моточасов до следующего ТО по каждому котлу/агрегату;
/// - регламентные задачи с выполнением в 1 клик (запись в `EquipmentChangeLog` + автосдвиг цикла)
///   и диалогом добавления новой задачи;
/// - реестр сроков поверок датчиков и газоанализаторов + ленту последних выполненных работ.
///
/// 100% Web-совместим, 0 `dart:io`, адаптивно для Desktop (`1440×900`) и Mobile (`375×812`).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../services/telemetry_service.dart';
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

class _TwinMaintenanceTabState extends ConsumerState<TwinMaintenanceTab> {
  BoilerHouseMaintenanceOverviewModel? _overview;
  bool _loading = false;
  String? _error;
  String _taskFilter = 'open'; // open | completed | all

  @override
  void initState() {
    super.initState();
    _overview = widget.initialOverview;
    if (widget.initialOverview == null) {
      Future.microtask(_load);
    }
  }

  @override
  void didUpdateWidget(covariant TwinMaintenanceTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialOverview != null && widget.initialOverview != oldWidget.initialOverview) {
      _overview = widget.initialOverview;
    } else if (widget.boilerHouseId != oldWidget.boilerHouseId && widget.initialOverview == null) {
      _load();
    }
  }

  Future<void> _load() async {
    if (widget.initialOverview != null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ov = await ref
          .read(telemetryServiceProvider)
          .fetchMaintenanceOverview(widget.boilerHouseId);
      if (mounted) {
        setState(() {
          _overview = ov;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _handleCompleteTask(MaintenanceTaskModel task) async {
    final notesCtrl = TextEditingController();
    bool createNext = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Выполнить ТО / Поверку'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(task.title, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                TextField(
                  controller: notesCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: 'Акт / комментарий (что сделано)',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
                if (task.intervalHours != null || task.intervalDays != null) ...[
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: createNext,
                    onChanged: (v) => setDlg(() => createNext = v ?? true),
                    title: const Text(
                      'Автоматически запланировать следующий цикл',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Отмена')),
            FilledButton(
              key: const ValueKey('maint_confirm_complete_btn'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Подтвердить выполнение'),
            ),
          ],
        ),
      ),
    );
    final notesText = notesCtrl.text.trim();
    notesCtrl.dispose();
    if (confirmed != true || !mounted) return;

    try {
      if (widget.onCompleteTaskOverride != null) {
        await widget.onCompleteTaskOverride!(task, notesText.isEmpty ? null : notesText);
      } else {
        await ref.read(telemetryServiceProvider).completeMaintenanceTask(
              widget.boilerHouseId,
              task.id,
              notes: notesText.isEmpty ? null : notesText,
              createNext: createNext,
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
    }
  }

  Future<void> _openCreateTaskDialog(BoilerHouseMaintenanceOverviewModel ov) async {
    final titleCtrl = TextEditingController();
    final hoursCtrl = TextEditingController(text: '2000');
    final daysCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    String taskType = 'to_hours';
    int? selectedUnitId = ov.unitProgress.isNotEmpty ? ov.unitProgress.first.unitId : null;

    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Новая задача ТО / Поверки'),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    decoration: InputDecoration(
                      labelText: 'Название работы (например, ТО-1 котла)',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: taskType,
                    decoration: InputDecoration(
                      labelText: 'Тип регламента',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'to_hours', child: Text('ТО по моточасам')),
                      DropdownMenuItem(value: 'to_calendar', child: Text('Календарное ТО')),
                      DropdownMenuItem(value: 'verification', child: Text('Поверка КИПиА')),
                      DropdownMenuItem(value: 'seasonal_prep', child: Text('Подготовка к сезону')),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      setDlg(() {
                        taskType = v;
                        if (v == 'verification' && daysCtrl.text.isEmpty) {
                          daysCtrl.text = '365';
                          hoursCtrl.text = '';
                        }
                      });
                    },
                  ),
                  if (ov.unitProgress.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int?>(
                      initialValue: selectedUnitId,
                      decoration: InputDecoration(
                        labelText: 'Агрегат',
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      items: [
                        const DropdownMenuItem<int?>(value: null, child: Text('Вся котельная')),
                        for (final u in ov.unitProgress)
                          DropdownMenuItem<int?>(
                            value: u.unitId,
                            child: Text('${u.unitName} (${u.operatingHours} ч)'),
                          ),
                      ],
                      onChanged: (v) => setDlg(() => selectedUnitId = v),
                    ),
                  ],
                  const SizedBox(height: 10),
                  if (taskType == 'to_hours')
                    TextField(
                      controller: hoursCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: 'Интервал наработки (моточасы)',
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    )
                  else
                    TextField(
                      controller: daysCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: 'Периодичность (дней)',
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: notesCtrl,
                    maxLines: 2,
                    decoration: InputDecoration(
                      labelText: 'Примечание (опционально)',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Отмена')),
            FilledButton(
              onPressed: () {
                if (titleCtrl.text.trim().length < 2) return;
                Navigator.of(ctx).pop(true);
              },
              child: const Text('Создать'),
            ),
          ],
        ),
      ),
    );

    final title = titleCtrl.text.trim();
    final ih = int.tryParse(hoursCtrl.text.trim());
    final idays = int.tryParse(daysCtrl.text.trim());
    final notes = notesCtrl.text.trim();
    titleCtrl.dispose();
    hoursCtrl.dispose();
    daysCtrl.dispose();
    notesCtrl.dispose();

    if (created != true || !mounted) return;
    try {
      await ref.read(telemetryServiceProvider).createMaintenanceTask(
            widget.boilerHouseId,
            equipmentUnitId: selectedUnitId,
            taskType: taskType,
            title: title,
            intervalHours: taskType == 'to_hours' ? ih : null,
            intervalDays: taskType != 'to_hours' ? (idays ?? 180) : null,
            notes: notes.isEmpty ? null : notes,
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

    return Column(
      key: const ValueKey('twin_tab_maintenance_body'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Обслуживание (ТО / ППР) и поверки КИПиА',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
                Text(
                  'Автоучёт наработки по IoT, регламентные работы и календарь поверок',
                  style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.6)),
                ),
              ],
            ),
            if (widget.canWrite && ov != null)
              FilledButton.icon(
                key: const ValueKey('maint_add_task_btn'),
                onPressed: () => _openCreateTaskDialog(ov),
                icon: const Icon(Icons.add_rounded, size: 17),
                label: const Text('Задача ТО', style: TextStyle(fontSize: 12.5)),
              ),
          ],
        ),
        const SizedBox(height: 12),

        if (_loading && ov == null)
          const Padding(
            padding: EdgeInsets.all(28),
            child: Center(child: CircularProgressIndicator.adaptive()),
          )
        else if (_error != null && ov == null)
          IosGlassCard(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Не удалось загрузить график обслуживания: $_error', style: TextStyle(color: red)),
                  const SizedBox(height: 8),
                  FilledButton.tonal(onPressed: _load, child: const Text('Повторить')),
                ],
              ),
            ),
          )
        else if (ov != null) ...[
          // 3 счётчика статуса ТО
          LayoutBuilder(
            builder: (ctx, box) {
              final compact = box.maxWidth < 540;
              final cards = [
                _MaintCounterCard(
                  key: const ValueKey('maint_cnt_overdue'),
                  title: 'Просрочено',
                  subtitle: 'ТО: ${ov.overdueCount} · Поверки: ${ov.verificationsOverdueCount}',
                  count: ov.overdueCount + ov.verificationsOverdueCount,
                  color: red,
                ),
                _MaintCounterCard(
                  key: const ValueKey('maint_cnt_due_soon'),
                  title: 'Ближайшие',
                  subtitle: 'До 14 дн или < 150 ч',
                  count: ov.dueSoonCount + ov.verificationsDue30dCount,
                  color: orange,
                ),
                _MaintCounterCard(
                  key: const ValueKey('maint_cnt_scheduled'),
                  title: 'В графике',
                  subtitle: 'Выполнено всего: ${ov.completedCount}',
                  count: ov.scheduledCount,
                  color: green,
                ),
              ];
              if (compact) {
                return Column(
                  children: [
                    for (int i = 0; i < cards.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      cards[i],
                    ],
                  ],
                );
              }
              return Row(
                children: [
                  for (int i = 0; i < cards.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(child: cards[i]),
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: 12),

          // Прогресс наработки агрегатов до следующего ТО
          if (ov.unitProgress.isNotEmpty) ...[
            IosGlassCard(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Наработка агрегатов до следующего ТО',
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 10),
                    for (final up in ov.unitProgress) ...[
                      _UnitRuntimeBarRow(
                        progress: up,
                        green: green,
                        orange: orange,
                        red: red,
                      ),
                      const SizedBox(height: 10),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],

          // Регламентные задачи ТО/ППР
          IosGlassCard(
            child: Padding(
              padding: const EdgeInsets.all(14),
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
                        'График регламентных работ',
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final (code, label) in const [
                            ('open', 'Актуальные'),
                            ('completed', 'Выполненные'),
                            ('all', 'Все'),
                          ])
                            ChoiceChip(
                              label: Text(label, style: const TextStyle(fontSize: 11.5)),
                              selected: _taskFilter == code,
                              onSelected: (_) {
                                HapticFeedback.selectionClick();
                                setState(() => _taskFilter = code);
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Builder(
                    builder: (ctx) {
                      final shown = ov.tasks.where((t) {
                        if (_taskFilter == 'open') return t.status != 'completed';
                        if (_taskFilter == 'completed') return t.status == 'completed';
                        return true;
                      }).toList();
                      if (shown.isEmpty) {
                        return Text(
                          'Нет регламентных задач в выбранной категории.',
                          style: TextStyle(fontSize: 12.5, color: onSurface.withValues(alpha: 0.6)),
                        );
                      }
                      return Column(
                        children: [
                          for (int i = 0; i < shown.length; i++) ...[
                            if (i > 0) Divider(height: 16, color: onSurface.withValues(alpha: 0.08)),
                            _MaintenanceTaskRow(
                              task: shown[i],
                              canWrite: widget.canWrite,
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
          ),

          // Поверки КИПиА
          if (ov.verificationsDue.isNotEmpty) ...[
            const SizedBox(height: 12),
            IosGlassCard(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Поверки КИПиА и газоанализаторов (${ov.verificationsDue.length})',
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 8),
                    for (int i = 0; i < ov.verificationsDue.length; i++) ...[
                      if (i > 0) Divider(height: 12, color: onSurface.withValues(alpha: 0.08)),
                      _VerificationRow(
                        item: ov.verificationsDue[i],
                        red: red,
                        orange: orange,
                        green: green,
                        formatDate: _fmtDate,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],

          // История выполненных работ
          if (ov.recentHistory.isNotEmpty) ...[
            const SizedBox(height: 12),
            IosGlassCard(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Последние выполненные работы и замены',
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 8),
                    for (final h in ov.recentHistory.take(8))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _fmtDate(h.performedAt),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: accent,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                [
                                  if (h.equipmentUnitName != null) h.equipmentUnitName!,
                                  if (h.notes != null && h.notes!.isNotEmpty) h.notes!,
                                ].join(' · '),
                                style: const TextStyle(fontSize: 12),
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
        ],
      ],
    );
  }
}

class _MaintCounterCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final int count;
  final Color color;

  const _MaintCounterCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.count,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
        child: Row(
          children: [
            Container(
              width: 4,
              height: 38,
              decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.6)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$count',
              style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w900,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UnitRuntimeBarRow extends StatelessWidget {
  final MaintenanceUnitProgressModel progress;
  final Color green;
  final Color orange;
  final Color red;

  const _UnitRuntimeBarRow({
    required this.progress,
    required this.green,
    required this.orange,
    required this.red,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final barColor = progress.healthStatus == 'overdue'
        ? red
        : (progress.healthStatus == 'due_soon' ? orange : green);
    final remLabel = progress.hoursRemaining == null
        ? 'Наработка: ${progress.operatingHours} ч'
        : (progress.hoursRemaining! <= 0
            ? 'Просрочено на ${progress.hoursRemaining!.abs()} ч (${progress.operatingHours} ч)'
            : 'До ТО: ${progress.hoursRemaining} ч (${progress.operatingHours} / ${progress.nextDueHours ?? '—'} ч)');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 2,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(
              progress.nextTaskTitle != null
                  ? '${progress.unitName} · ${progress.nextTaskTitle}'
                  : progress.unitName,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
            Text(
              remLabel,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: barColor,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            minHeight: 7,
            value: (progress.progressPct / 100.0).clamp(0.0, 1.0),
            backgroundColor: onSurface.withValues(alpha: 0.08),
            valueColor: AlwaysStoppedAnimation(barColor),
          ),
        ),
      ],
    );
  }
}

class _MaintenanceTaskRow extends StatelessWidget {
  final MaintenanceTaskModel task;
  final bool canWrite;
  final Color green;
  final Color orange;
  final Color red;
  final Color accent;
  final String Function(DateTime) formatDate;
  final VoidCallback onComplete;

  const _MaintenanceTaskRow({
    required this.task,
    required this.canWrite,
    required this.green,
    required this.orange,
    required this.red,
    required this.accent,
    required this.formatDate,
    required this.onComplete,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final stColor = task.status == 'overdue'
        ? red
        : (task.status == 'due_soon'
            ? orange
            : (task.status == 'completed' ? green : accent));

    final dueParts = <String>[];
    if (task.hoursRemaining != null) {
      dueParts.add(
        task.hoursRemaining! <= 0
            ? 'просрочка ${task.hoursRemaining!.abs()} ч'
            : 'через ${task.hoursRemaining} ч (порог ${task.dueAtHours} ч)',
      );
    }
    if (task.dueAtDate != null) {
      dueParts.add('до ${formatDate(task.dueAtDate!)}');
    }

    return Column(
      key: ValueKey('maint_task_${task.id}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: stColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    task.statusLabel,
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: stColor),
                  ),
                ),
                Text(
                  task.taskTypeLabel,
                  style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.6)),
                ),
                if (task.equipmentUnitName != null)
                  Text(
                    '· ${task.equipmentUnitName}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: onSurface.withValues(alpha: 0.8),
                    ),
                  ),
              ],
            ),
            if (canWrite && task.status != 'completed')
              FilledButton.tonalIcon(
                key: ValueKey('maint_complete_btn_${task.id}'),
                onPressed: onComplete,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                ),
                icon: const Icon(Icons.check_circle_outline_rounded, size: 15),
                label: const Text('Выполнить', style: TextStyle(fontSize: 11.5)),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(task.title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
        if (dueParts.isNotEmpty)
          Text(
            dueParts.join(' · '),
            style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.65)),
          ),
      ],
    );
  }
}

class _VerificationRow extends StatelessWidget {
  final VerificationDueModel item;
  final Color red;
  final Color orange;
  final Color green;
  final String Function(DateTime) formatDate;

  const _VerificationRow({
    required this.item,
    required this.red,
    required this.orange,
    required this.green,
    required this.formatDate,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final col = item.isOverdue ? red : (item.daysLeft <= 30 ? orange : green);
    final label = item.isOverdue
        ? 'Просрочено на ${item.daysLeft.abs()} дн.'
        : 'Через ${item.daysLeft} дн. (${formatDate(item.nextVerificationAt)})';

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.slotName, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
              Text(
                [
                  if (item.equipmentUnitName != null) item.equipmentUnitName!,
                  if (item.model != null && item.model!.isNotEmpty) item.model!,
                ].join(' · '),
                style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.6)),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w800,
            color: col,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
