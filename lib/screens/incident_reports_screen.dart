import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/api_models.dart';
import '../models/heating_network_models.dart';
import '../services/file_export_helper.dart';
import '../services/heating_network_service.dart';
import '../services/incident_report_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../utils/heating_network_styles.dart';
import '../widgets/ios_ui.dart';

final emergencySegmentsAnalyticsProvider =
    FutureProvider.family<List<EmergencySegmentAnalyticsModel>, int>((ref, years) async {
  ref.watch(currentOrganizationProvider);
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        {'incident', 'pipe_segment'},
        window: const Duration(milliseconds: 250),
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref
      .watch(heatingNetworkServiceProvider)
      .getEmergencySegmentsAnalytics(years: years);
});

final shiftsProvider = FutureProvider<List<ShiftInfo>>((ref) async {
  ref.watch(currentOrganizationProvider); // сброс кэша при смене организации
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        {'incident', 'user'},
        window: const Duration(milliseconds: 250),
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref.watch(incidentReportServiceProvider).getShifts();
});

/// Сотрудники — для выбора диспетчера смены и главного инженера.
/// Читает из единого реактивного `usersProvider` (`usersWithPresenceProvider`)
/// без дублирующего HTTP `GET /users/`.
final reportStaffProvider = Provider<AsyncValue<List<APIUserResponse>>>((ref) {
  return ref.watch(usersProvider);
});

/// Отчёты по инцидентам.
///
/// Главный сценарий — сдача дежурства: диспетчер работает с 12:00 до 12:00
/// и должен отчитаться главному инженеру, что происходило за смену. Поэтому
/// кнопка отчёта за текущую смену стоит первой и не требует настроек.
class IncidentReportsScreen extends ConsumerStatefulWidget {
  final void Function(int segmentId)? onFocusSegment;

  const IncidentReportsScreen({super.key, this.onFocusSegment});

  @override
  ConsumerState<IncidentReportsScreen> createState() =>
      _IncidentReportsScreenState();
}

class _IncidentReportsScreenState extends ConsumerState<IncidentReportsScreen> {
  bool _busy = false;
  DateTimeRange? _range;
  String? _statusFilter;
  int _analyticsYears = 3;

  /// Кто подписывает отчёт. Выбирается из списка сотрудников: выгрузить
  /// может один человек, а подписывают дежурный и инженер.
  APIUserResponse? _dispatcher;
  APIUserResponse? _engineer;

  static const _pdfMime = 'application/pdf';

  Future<void> _exportShift({
    String? shiftDate,
    required String label,
    bool compact = false,
  }) async {
    setState(() => _busy = true);
    try {
      final service = ref.read(incidentReportServiceProvider);
      final downloaded = await service.downloadShiftPdfBytes(
        shiftDate: shiftDate,
        compact: compact,
        dispatcherId: _dispatcher?.id,
        engineerId: _engineer?.id,
      );
      await _shareBytes(downloaded.bytes, downloaded.fileName, label);
    } catch (e) {
      if (mounted) _toast(_errorText(e), AppTheme.red(context));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportPeriod() async {
    final range = _range;
    if (range == null) {
      _toast('Выберите период', AppTheme.orange(context));
      return;
    }
    setState(() => _busy = true);
    try {
      final downloaded =
          await ref.read(incidentReportServiceProvider).downloadPeriodPdfBytes(
                from: range.start,
                to: range.end,
                status: _statusFilter,
              );
      await _shareBytes(
        downloaded.bytes,
        downloaded.fileName,
        'Отчёт по инцидентам',
      );
    } catch (e) {
      if (mounted) _toast(_errorText(e), AppTheme.red(context));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _shareBytes(
    Uint8List bytes,
    String fileName,
    String subject,
  ) async {
    await FileExportHelper.exportBytes(
      bytes: bytes,
      fileName: fileName,
      mimeType: _pdfMime,
      subject: subject,
    );
    if (mounted) _toast('Отчёт готов', AppTheme.green(context));
  }

  /// Предпросмотр: диспетчер видит цифры до выгрузки и понимает, что
  /// отчёт не пустой и в нём есть незакрытые аварии.
  Future<void> _preview({String? shiftDate}) async {
    setState(() => _busy = true);
    try {
      final service = ref.read(incidentReportServiceProvider);
      final ReportSummary summary;
      if (shiftDate != null || _range == null) {
        summary = await service.shiftSummary(shiftDate: shiftDate);
      } else {
        summary = await service.periodSummary(
          from: _range!.start,
          to: _range!.end,
          status: _statusFilter,
        );
      }
      if (mounted) await _showSummary(summary, shiftDate: shiftDate);
    } catch (e) {
      if (mounted) _toast(_errorText(e), AppTheme.red(context));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showSummary(ReportSummary s, {String? shiftDate}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.75,
        maxChildSize: 0.95,
        builder: (ctx, controller) => Column(
          children: [
            IosSheetHeader(
              title: s.title,
              subtitle: s.periodLabel,
              icon: Icons.assessment_rounded,
              iconColor: AppTheme.accent(ctx),
            ),
            Expanded(
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
                children: [
                  _stat('Всего инцидентов', s.total, AppTheme.accent(ctx)),
                  if (s.inherited > 0)
                    _stat('Принято с прошлой смены', s.inherited, AppTheme.orange(ctx)),
                  _stat('Завершено', s.finished, AppTheme.green(ctx)),
                  _stat('Осталось активными', s.stillActive,
                      s.stillActive > 0 ? AppTheme.red(ctx) : AppTheme.green(ctx)),
                  _stat('Аварий на котельных', s.boilerFailures, AppTheme.red(ctx)),
                  if (s.plannedWorks > 0)
                    _stat('Плановых работ', s.plannedWorks, AppTheme.accent(ctx)),
                  _stat('Домов затронуто', s.housesAffected, AppTheme.accent(ctx)),
                  if (s.residentsAffected > 0)
                    _stat('Жителей затронуто', s.residentsAffected, AppTheme.accent(ctx)),
                  if (s.incidents.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    const Text('Инциденты',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    const SizedBox(height: 6),
                    ...s.incidents.map((i) => _incidentTile(ctx, i)),
                  ] else ...[
                    const SizedBox(height: 20),
                    Center(
                      child: Text('За период инцидентов не было',
                          style: TextStyle(
                              color: Theme.of(ctx).colorScheme.onSurface.withAlpha(150))),
                    ),
                  ],
                  const SizedBox(height: 18),
                  SizedBox(
                    height: 46,
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        if (shiftDate != null || _range == null) {
                          _exportShift(shiftDate: shiftDate, label: s.title);
                        } else {
                          _exportPeriod();
                        }
                      },
                      icon: const Icon(Icons.picture_as_pdf_outlined),
                      label: const Text('Выгрузить PDF'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _incidentTile(BuildContext ctx, Map<String, dynamic> i) {
    final active = i['still_active'] == true;
    final inherited = i['inherited'] == true;
    final cs = Theme.of(ctx).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 7, height: 7,
            margin: const EdgeInsets.only(top: 5, right: 8),
            decoration: BoxDecoration(
              color: active ? AppTheme.red(ctx) : AppTheme.green(ctx),
              shape: BoxShape.circle,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${i['title']}',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                Text(
                  [
                    '${i['boiler_house']}',
                    '${i['services']}',
                    '${i['duration']}',
                    if (inherited) 'принят с прошлой смены',
                  ].join(' · '),
                  style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(150)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(String label, int value, Color color) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          children: [
            Container(width: 8, height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
            Text('$value',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ],
        ),
      );

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: _range ??
          DateTimeRange(start: now.subtract(const Duration(days: 7)), end: now),
      helpText: 'Период отчёта',
      saveText: 'Выбрать',
    );
    if (picked != null) setState(() => _range = picked);
  }

  void _toast(String text, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: color,
      duration: const Duration(seconds: 4),
    ));
  }

  String _errorText(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      String? detail;
      if (data is Map) detail = data['detail']?.toString();
      if (detail != null && detail.startsWith('permission_denied')) {
        return 'Нет права на просмотр отчётов';
      }
      if (e.response?.statusCode == 503) {
        return detail ?? 'На сервере не настроен шрифт для PDF';
      }
      return detail ?? e.message ?? 'Ошибка сети';
    }
    return e.toString();
  }

  @override
  Widget build(BuildContext context) {
    final shifts = ref.watch(shiftsProvider);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Отчёты по инцидентам'),
        actions: [
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _busy
                ? null
                : () {
                    ref.invalidate(shiftsProvider);
                    ref.invalidate(emergencySegmentsAnalyticsProvider(_analyticsYears));
                  },
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: shifts.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => IosEmptyState(
          icon: Icons.error_outline_rounded,
          iconColor: AppTheme.red(context),
          title: 'Ошибка загрузки',
          subtitle: _errorText(e),
          action: OutlinedButton(
            onPressed: () => ref.invalidate(shiftsProvider),
            child: const Text('Повторить'),
          ),
        ),
        data: (list) {
          final current = list.isNotEmpty ? list.first : null;
          final past = list.length > 1 ? list.sublist(1) : const <ShiftInfo>[];

          return Center(
            child: IosAdaptiveBody(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (current != null) _currentShiftCard(current, cs),
                  const SizedBox(height: 22),
                  const IosSectionHeader('Прошлые смены', padding: EdgeInsets.fromLTRB(4, 0, 4, 8)),
                  if (past.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text('Пока нет данных',
                          style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(150))),
                    )
                  else
                    ...past.map((s) => _shiftTile(s, cs)),
                  const SizedBox(height: 22),
                  const IosSectionHeader('Отчёт за период', padding: EdgeInsets.fromLTRB(4, 0, 4, 8)),
                  _periodCard(cs),
                  const SizedBox(height: 22),
                  const IosSectionHeader(
                    'Аварийность участков теплосети',
                    padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                  ),
                  _emergencyNetworkAnalyticsCard(cs),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _currentShiftCard(ShiftInfo s, ColorScheme cs) {
    final accent = AppTheme.accent(context);
    return IosGlassCard(
      tintColor: accent,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.badge_outlined,
                color: accent,
                size: 32,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Текущее дежурство',
                        style: TextStyle(
                            fontSize: 15.5, fontWeight: FontWeight.w700, color: cs.onSurface)),
                    const SizedBox(height: 2),
                    Text(s.label,
                        style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(165))),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 14,
            runSpacing: 6,
            children: [
              _chip('инцидентов', s.total, accent),
              _chip('аварий', s.boilerFailures, AppTheme.red(context)),
              _chip('домов', s.housesAffected, AppTheme.orange(context)),
              _chip('не закрыто', s.stillActive,
                  s.stillActive > 0 ? AppTheme.red(context) : AppTheme.green(context)),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: FilledButton.icon(
                    onPressed: _busy ? null : () => _preview(),
                    icon: _busy
                        ? const SizedBox(
                            width: 14, height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.description_outlined, size: 18),
                    label: const Text('Отчёт за дежурство'),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 44,
                child: OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _exportShift(label: 'Отчёт о дежурстве'),
                  child: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Краткая форма: один лист, по котельным. Отдельной кнопкой —
          // полный отчёт остаётся как был.
          SizedBox(
            height: 40,
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => _exportShift(
                        label: 'Краткий отчёт о дежурстве',
                        compact: true,
                      ),
              icon: const Icon(Icons.table_rows_outlined, size: 17),
              label: const Text('Краткий отчёт (на один лист)'),
            ),
          ),
          const SizedBox(height: 10),
          _staffPickers(cs),
        ],
      ),
    );
  }

  /// Выбор диспетчера смены и главного инженера для подписей в отчёте.
  Widget _staffPickers(ColorScheme cs) {
    final staff = ref.watch(reportStaffProvider);
    return staff.when(
      loading: () => const SizedBox(
        height: 18,
        child: Center(
          child: SizedBox(
              width: 14, height: 14,
              child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      ),
      error: (e, _) => Text('Не удалось загрузить сотрудников',
          style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140))),
      data: (users) {
        final sorted = [...users]..sort(
            (a, b) => a.formattedDisplayName.compareTo(b.formattedDisplayName));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Подписи в отчёте',
                style: TextStyle(
                    fontSize: 11, color: cs.onSurface.withAlpha(150))),
            const SizedBox(height: 6),
            _staffDropdown(
              label: 'Диспетчер смены',
              value: _dispatcher,
              users: sorted,
              onChanged: (u) => setState(() => _dispatcher = u),
            ),
            const SizedBox(height: 6),
            _staffDropdown(
              label: 'Главный инженер',
              value: _engineer,
              users: sorted,
              onChanged: (u) => setState(() => _engineer = u),
            ),
          ],
        );
      },
    );
  }

  Widget _staffDropdown({
    required String label,
    required APIUserResponse? value,
    required List<APIUserResponse> users,
    required ValueChanged<APIUserResponse?> onChanged,
  }) {
    return DropdownButtonFormField<int?>(
      // Храним id, а не объект: после обновления списка приходят новые
      // экземпляры, и сравнение по ссылке сбрасывало бы выбор.
      initialValue: value?.id,
      isDense: true,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
      style: const TextStyle(fontSize: 12.5),
      items: [
        const DropdownMenuItem<int?>(
            value: null,
            child: Text('не выбран', style: TextStyle(fontSize: 12.5))),
        ...users.map((u) => DropdownMenuItem<int?>(
              value: u.id,
              child: Text(u.formattedDisplayName,
                  style: const TextStyle(fontSize: 12.5),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            )),
      ],
      onChanged: _busy
          ? null
          : (id) => onChanged(
              id == null ? null : users.firstWhere((u) => u.id == id)),
    );
  }

  Widget _chip(String label, int value, Color color) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$value',
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w700, color: color)),
          const SizedBox(width: 4),
          Text(label,
              style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(150))),
        ],
      );

  Widget _shiftTile(ShiftInfo s, ColorScheme cs) {
    final empty = s.total == 0;
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        dense: true,
        onTap: _busy ? null : () => _preview(shiftDate: s.shiftDate),
        leading: IosSquircleIcon(
          icon: empty ? Icons.check_circle_outline_rounded : Icons.warning_amber_rounded,
          color: empty ? AppTheme.green(context) : AppTheme.orange(context),
          size: 30,
        ),
        title: Text(s.label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
        subtitle: Text(
          empty
              ? 'инцидентов не было'
              : 'инцидентов ${s.total} · аварий ${s.boilerFailures} · '
                  'домов ${s.housesAffected}'
                  '${s.stillActive > 0 ? " · не закрыто ${s.stillActive}" : ""}',
          style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(150)),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Краткая форма доступна и для прошлых смен: отчёт за
            // вчерашнее дежурство нужен так же часто.
            IconButton(
              icon: const Icon(Icons.table_rows_outlined, size: 17),
              tooltip: 'Краткий отчёт',
              onPressed: _busy
                  ? null
                  : () => _exportShift(
                        shiftDate: s.shiftDate,
                        label: 'Краткий отчёт о дежурстве',
                        compact: true,
                      ),
            ),
            IconButton(
              icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
              tooltip: 'Полный отчёт PDF',
              onPressed: _busy
                  ? null
                  : () => _exportShift(
                      shiftDate: s.shiftDate, label: 'Отчёт о дежурстве'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _periodCard(ColorScheme cs) {
    final range = _range;
    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: _busy ? null : _pickRange,
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  IosSquircleIcon(
                    icon: Icons.date_range_rounded,
                    color: AppTheme.accent(context),
                    size: 30,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      range == null
                          ? 'Выбрать период'
                          : '${_fmt(range.start)} — ${_fmt(range.end)}',
                      style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500),
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: cs.onSurface.withAlpha(90)),
                ],
              ),
            ),
          ),
          const Divider(height: 18),
          Text('Какие инциденты включить',
              style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(150))),
          const SizedBox(height: 10),
          IosSegmentedControl<String?>(
            segments: const {
              null: 'Все',
              'active': 'Активные',
              'finished': 'Завершённые',
            },
            selected: _statusFilter,
            onChanged: (v) {
              if (!_busy) setState(() => _statusFilter = v);
            },
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: (_busy || range == null) ? null : () => _preview(),
                  icon: const Icon(Icons.visibility_outlined, size: 18),
                  label: const Text('Посмотреть'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: (_busy || range == null) ? null : _exportPeriod,
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: const Text('PDF'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _emergencyNetworkAnalyticsCard(ColorScheme cs) {
    final analyticsAsync =
        ref.watch(emergencySegmentsAnalyticsProvider(_analyticsYears));

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const IosSquircleIcon(
                icon: Icons.analytics_outlined,
                color: HeatingNetworkPalette.ageDilapidated,
                size: 30,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Рейтинг аварийных участков (план перекладок)',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Сортировка по числу порывов и удельной аварийности на 100 м трассы',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurface.withAlpha(155),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          IosSegmentedControl<int>(
            segments: const {
              1: '1 год',
              3: '3 года',
              5: '5 лет',
            },
            selected: _analyticsYears,
            onChanged: (y) => setState(() => _analyticsYears = y),
          ),
          const SizedBox(height: 12),
          analyticsAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            ),
            error: (e, _) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Не удалось загрузить аналитику: ${_errorText(e)}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurface.withAlpha(165),
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => ref.invalidate(
                      emergencySegmentsAnalyticsProvider(_analyticsYears),
                    ),
                    child: const Text('Повторить'),
                  ),
                ],
              ),
            ),
            data: (items) {
              if (items.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Text(
                    'За последние $_analyticsYears г. зафиксированных порывов на участках теплосети нет.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: cs.onSurface.withAlpha(155),
                    ),
                  ),
                );
              }
              return Column(
                children: [
                  for (int i = 0; i < items.length; i++) ...[
                    if (i > 0) const Divider(height: 14),
                    _emergencySegmentRow(items[i], i + 1, cs),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _emergencySegmentRow(
    EmergencySegmentAnalyticsModel item,
    int rank,
    ColorScheme cs,
  ) {
    final isCandidate = item.incidentsCount >= 2;
    final accent = isCandidate
        ? HeatingNetworkPalette.ageDilapidated
        : HeatingNetworkPalette.ageOld;
    final title = (item.name != null && item.name!.isNotEmpty)
        ? item.name!
        : 'Участок #${item.segmentId}';
    final matParts = <String>[
      if (item.dnSupplyMm != null) 'Ду${item.dnSupplyMm}',
      if (item.material != null) item.material!.shortTitle,
      if (item.insulationType != null) item.insulationType!.shortTitle,
    ];
    final ageParts = <String>[
      '${item.effectiveLengthM.toStringAsFixed(0)} м',
      if (item.installYear != null) '${item.installYear} г.',
      if (item.wearPercent != null) 'износ ${item.wearPercent}%',
    ];

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: widget.onFocusSegment == null
          ? null
          : () {
              Navigator.of(context).pop();
              widget.onFocusSegment!(item.segmentId);
            },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: accent.withValues(alpha: 0.45)),
              ),
              child: Text(
                '$rank',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${item.incidentsCount} пор. • ${item.incidentsPer100m.toStringAsFixed(2)}/100м',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (item.boilerHouseAddress != null &&
                      item.boilerHouseAddress!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        item.boilerHouseAddress!,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: cs.onSurface.withAlpha(165),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      [
                        if (matParts.isNotEmpty) matParts.join(' • '),
                        ageParts.join(' • '),
                      ].join('  |  '),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurface.withAlpha(150),
                      ),
                    ),
                  ),
                  if (isCandidate)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Кандидат на перекладку',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: accent,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (widget.onFocusSegment != null) ...[
              const SizedBox(width: 4),
              Icon(
                Icons.map_outlined,
                size: 18,
                color: cs.onSurface.withAlpha(120),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _fmt(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.'
      '${d.month.toString().padLeft(2, '0')}.${d.year}';
}
