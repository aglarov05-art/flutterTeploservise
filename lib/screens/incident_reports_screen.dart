import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show Intl;

import '../database/offline_identity.dart';
import '../models/ai_report.dart';
import '../models/api_models.dart';
import '../models/heating_network_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../providers/incident_writes.dart';
import '../utils/offline_write.dart';
import '../services/file_export_helper.dart';
import '../services/heating_network_service.dart';
import '../services/incident_report_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../utils/heating_network_styles.dart';
import '../widgets/ai_report_sheet.dart';
import '../widgets/ios_ui.dart';
import '../widgets/month_year_picker_dialog.dart';

final emergencySegmentsAnalyticsProvider =
    FutureProvider.autoDispose.family<List<EmergencySegmentAnalyticsModel>, int>((ref, years) async {
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider);
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        {'incident', 'pipe_segment'},
        readsFromServer: true,
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref
      .watch(heatingNetworkServiceProvider)
      .getEmergencySegmentsAnalytics(years: years);
});

final activeTemporaryRepairsProvider =
    FutureProvider.autoDispose<List<TemporaryRepairItemModel>>((ref) async {
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider);
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        {'incident', 'pipe_segment'},
        readsFromServer: true,
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref
      .watch(heatingNetworkServiceProvider)
      .listTemporaryRepairs(activeOnly: true);
});

final summary1TepProvider = FutureProvider.autoDispose<Summary1TepModel>((ref) async {
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider);
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        {'pipe_segment', 'network_node', 'incident', 'saved_location'},
        readsFromServer: true,
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref.watch(heatingNetworkServiceProvider).getSummary1Tep();
});

final networkHeatLoadsProvider = FutureProvider.autoDispose<NetworkLoadsAnalyticsModel>((ref) async {
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider);
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        {'pipe_segment', 'network_node', 'saved_location'},
        readsFromServer: true,
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref.watch(heatingNetworkServiceProvider).getNetworkHeatLoads();
});

final shiftsProvider = FutureProvider.autoDispose<List<ShiftInfo>>((ref) async {
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider); // сброс кэша при смене организации
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        {'incident', 'user'},
        readsFromServer: true,
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref.watch(incidentReportServiceProvider).getShifts();
});

/// Сотрудники — для выбора диспетчера смены и главного инженера.
/// Читает из единого реактивного `usersProvider` (`usersWithPresenceProvider`)
/// без дублирующего HTTP `GET /users/`.
final reportStaffProvider = Provider<AsyncValue<List<APIUserResponse>>>((ref) {
  final rights = ref.watch(permissionStateProvider);
  // Список всех сотрудников требует user.read. Диспетчер без этого права
  // может подписать отчёт собой, в том числе из сохранённого профиля.
  if (rights.isLoaded && !rights.hasPermission(PermissionKey.userRead)) {
    return ref.watch(currentUserProvider).whenData((me) => [me]);
  }
  final staff = ref.watch(usersProvider);
  if (staff.hasError && ref.watch(isOfflineProvider)) {
    return ref.watch(currentUserProvider).whenData((me) => [me]);
  }
  return staff;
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
  int _networkAnalyticsTab = 0; // 0 = порывы, 1 = хомуты ОЗП, 2 = 1-ТЕП, 3 = нагрузки
  int? _resolvingClampIncidentId;
  String? _exportingNetworkFormat;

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

  Future<void> _exportPeriod(DateTimeRange range) async {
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
  // Только кнопка в блоке «Отчёт за период» передаёт диапазон.
  // Отсутствие shiftDate у текущего дежурства не означает выбор периода.
  Future<void> _preview({String? shiftDate, DateTimeRange? range}) async {
    assert(shiftDate == null || range == null);
    setState(() => _busy = true);
    try {
      final service = ref.read(incidentReportServiceProvider);
      final ReportSummary summary;
      if (range == null) {
        summary = await service.shiftSummary(shiftDate: shiftDate);
      } else {
        summary = await service.periodSummary(
          from: range.start,
          to: range.end,
          status: _statusFilter,
        );
      }
      if (!mounted) return;
      final export = await _showSummary(summary);
      if (!mounted || export != true) return;
      if (range == null) {
        await _exportShift(shiftDate: shiftDate, label: summary.title);
      } else {
        await _exportPeriod(range);
      }
    } catch (e) {
      if (mounted) _toast(_errorText(e), AppTheme.red(context));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool?> _showSummary(ReportSummary s) {
    return showModalBottomSheet<bool>(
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
              subtitleMaxLines: 2,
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
                  if (ref.read(currentOrganizationFunctionProvider).hasRso)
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
                      onPressed: () => Navigator.pop(ctx, true),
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
                    if (ref.read(currentOrganizationFunctionProvider).hasRso &&
                        (i['boiler_house']?.toString().trim().isNotEmpty ?? false))
                      '${i['boiler_house']}',
                    if (ref.read(currentOrganizationFunctionProvider).hasRso &&
                        (i['services']?.toString().trim().isNotEmpty ?? false))
                      '${i['services']}',
                    if ((i['duration']?.toString().trim().isNotEmpty ?? false))
                      '${i['duration_label'] ?? i['duration']}',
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
    final now = _today;
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 1, 12, 31),
      currentDate: now,
      initialDateRange:
          _range ??
          DateTimeRange(
            start: DateTime(now.year, now.month, now.day - 7),
            end: now,
          ),
      helpText: 'Период отчёта',
      saveText: 'Выбрать',
    );
    if (mounted && picked != null) setState(() => _range = picked);
  }

  // Календарные границы для отчёта задаются по Москве, независимо от
  // часового пояса устройства. Даты смен уже получены с сервера.
  DateTime get _today {
    final now = DateTime.now().toUtc().add(const Duration(hours: 3));
    return DateTime(now.year, now.month, now.day);
  }

  Future<void> _pickMonth() async {
    final today = _today;
    final month = await showMonthYearPickerDialog(
      context: context,
      initialDate: _range?.start ?? today,
      currentDate: today,
      lastYear: today.year,
      title: 'Месяц отчёта по инцидентам',
    );
    if (!mounted || month == null) return;
    if (month.isAfter(today)) {
      _toast('Выберите текущий или прошедший месяц', AppTheme.orange(context));
      return;
    }
    setState(() {
      _range = DateTimeRange(
        start: month,
        end: DateTime(month.year, month.month + 1, 0),
      );
    });
  }

  bool _isFullMonth(DateTimeRange range) =>
      range.start.day == 1 &&
      DateUtils.isSameMonth(range.start, range.end) &&
      range.end.day ==
          DateUtils.getDaysInMonth(range.end.year, range.end.month);

  Future<void> _aiPeriod(DateTimeRange range) async {
    if (range.start.isAfter(_today)) {
      _toast('Период ещё не начался', AppTheme.orange(context));
      return;
    }
    final start = range.start;
    final end = range.end;
    final month = _isFullMonth(range);
    DateTime day(DateTime d) => DateTime.utc(d.year, d.month, d.day);
    await showAiReport(
      context,
      kind: month ? 'month' : 'period',
      // Pulse accepts at most 731 days between the range boundaries.
      assistant: day(end).difference(day(start)).inDays <= 731
          ? AssistantTask.standardReport
          : null,
      dateFrom: start.toIso8601String().substring(0, 10),
      dateTo: month ? null : end.toIso8601String().substring(0, 10),
      status: _statusFilter,
    );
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
                    ref.invalidate(activeTemporaryRepairsProvider);
                    ref.invalidate(summary1TepProvider);
                    ref.invalidate(networkHeatLoadsProvider);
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
                  const IosSectionHeader('Отчёт за период', padding: EdgeInsets.fromLTRB(4, 0, 4, 8)),
                  _periodCard(cs),
                  const SizedBox(height: 22),
                  const IosSectionHeader('Прошлые смены', padding: EdgeInsets.fromLTRB(4, 0, 4, 8)),
                  if (current != null)
                    TextButton.icon(
                      onPressed: _busy ? null : () => _pickAiShift(current),
                      icon: const Icon(Icons.calendar_today_rounded, size: 18),
                      label: const Text('ИИ-отчёт по дате смены'),
                    ),
                  if (past.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text('Пока нет данных',
                          style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(150))),
                    )
                  else
                    ...past.map((s) => _shiftTile(s, cs)),
                  if (ref.watch(currentOrganizationFunctionProvider).hasRso &&
                      (!ref.watch(permissionStateProvider).isLoaded ||
                          ref.watch(permissionStateProvider).hasPermission(PermissionKey.heatingNetworkRead) ||
                          ref.watch(permissionStateProvider).hasPermission(PermissionKey.incidentRead))) ...[
                    const SizedBox(height: 22),
                    const IosSectionHeader(
                      'Аварийность участков теплосети',
                      padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                    ),
                    _emergencyNetworkAnalyticsCard(cs),
                  ],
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
              _chip(s.total, 'инцидент', 'инцидента', 'инцидентов', accent),
              if (ref.watch(currentOrganizationFunctionProvider).hasRso)
                _chip(s.boilerFailures, 'авария', 'аварии', 'аварий', AppTheme.red(context)),
              _chip(s.housesAffected, 'дом', 'дома', 'домов', AppTheme.orange(context)),
              _chip(s.stillActive, 'не закрыт', 'не закрыты', 'не закрыто',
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
              label: const Text('Краткий отчёт на лист'),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              onPressed: _busy ? null : () => _aiShift(s.shiftDate),
              icon: const Icon(Icons.auto_awesome_rounded, size: 18),
              label: const Text('ИИ-отчёт за дежурство'),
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
      style: TextStyle(fontSize: 12.5, color: Theme.of(context).colorScheme.onSurface),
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

  Widget _chip(int value, String one, String few, String many, Color color) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$value',
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w700, color: color)),
          const SizedBox(width: 4),
          Text(Intl.plural(value, locale: 'ru', one: one, few: few, other: many),
              style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(150))),
        ],
      );

  Future<void> _aiShift(String date) {
    return showAiReport(
      context,
      kind: 'shift',
      dateFrom: date,
      assistant: AssistantTask.standardReport,
    );
  }

  // В карточках доступны только последние 14 смен.
  Future<void> _pickAiShift(ShiftInfo current) async {
    final last = DateTime.tryParse(current.shiftDate);
    if (last == null || last.year < 2020) {
      _toast(
        'Обновите список смен и повторите выбор',
        AppTheme.orange(context),
      );
      return;
    }
    final date = await showDatePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: last,
      initialDate: last,
      currentDate: _today,
      helpText: 'Дата начала смены в 12:00 МСК',
    );
    if (!mounted || date == null) return;
    await _aiShift(date.toIso8601String().substring(0, 10));
  }

  Widget _shiftTile(ShiftInfo s, ColorScheme cs) {
    final empty = s.total == 0;
    final compact =
        MediaQuery.sizeOf(context).width < 490 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    final actions = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton.icon(
          icon: const Icon(Icons.auto_awesome_rounded, size: 17),
          label: const Text('ИИ-отчёт'),
          onPressed: _busy ? null : () => _aiShift(s.shiftDate),
        ),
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
                  shiftDate: s.shiftDate,
                  label: 'Отчёт о дежурстве',
                ),
        ),
      ],
    );
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      child: Column(
        children: [
          ListTile(
            dense: true,
            onTap: _busy ? null : () => _preview(shiftDate: s.shiftDate),
            leading: IosSquircleIcon(
              icon: empty
                  ? Icons.check_circle_outline_rounded
                  : Icons.warning_amber_rounded,
              color: empty ? AppTheme.green(context) : AppTheme.orange(context),
              size: 30,
            ),
            title: Text(
              s.label,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            subtitle: Text(
              empty
                  ? 'инцидентов не было'
                  : (ref.watch(currentOrganizationFunctionProvider).hasRso
                        ? 'инцидентов ${s.total} · аварий ${s.boilerFailures} · '
                              'домов ${s.housesAffected}'
                              '${s.stillActive > 0 ? " · не закрыто ${s.stillActive}" : ""}'
                        : 'инцидентов ${s.total} · домов ${s.housesAffected}'
                              '${s.stillActive > 0 ? " · не закрыто ${s.stillActive}" : ""}'),
              style: TextStyle(
                fontSize: 11.5,
                color: cs.onSurface.withAlpha(150),
              ),
            ),
            trailing: compact ? null : actions,
          ),
          if (compact) actions,
        ],
      ),
    );
  }

  Widget _periodCard(ColorScheme cs) {
    final range = _range;
    final month = range != null && _isFullMonth(range);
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
          TextButton.icon(
            onPressed: _busy ? null : _pickMonth,
            icon: const Icon(Icons.calendar_month_rounded, size: 18),
            label: Text(
              month ? formatMonthYearRu(range.start) : 'Выбрать месяц',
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
                  onPressed: (_busy || range == null) ? null : () => _preview(range: range),
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6)),
                  icon: const Icon(Icons.visibility_outlined, size: 18),
                  label: const Text('Посмотреть'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: (_busy || range == null) ? null : () => _exportPeriod(range),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: const Text('PDF'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              onPressed: _busy || range == null ? null : () => _aiPeriod(range),
              icon: const Icon(Icons.auto_awesome_rounded, size: 18),
              label: Text(month ? 'ИИ-отчёт за месяц' : 'ИИ-отчёт за период'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emergencyNetworkAnalyticsCard(ColorScheme cs) {
    final analyticsAsync =
        ref.watch(emergencySegmentsAnalyticsProvider(_analyticsYears));

    final clampsAsync = ref.watch(activeTemporaryRepairsProvider);
    final clampsCount = clampsAsync.asData?.value.length ?? 0;

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: switch (_networkAnalyticsTab) {
                  0 => Icons.analytics_outlined,
                  1 => Icons.build_rounded,
                  2 => Icons.table_chart_outlined,
                  _ => Icons.whatshot_rounded,
                },
                color: switch (_networkAnalyticsTab) {
                  0 => HeatingNetworkPalette.ageDilapidated,
                  1 => HeatingNetworkPalette.temporaryRepairClamp,
                  2 => HeatingNetworkPalette.steelPpm,
                  _ => HeatingNetworkPalette.steelPpuPe,
                },
                size: 30,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      switch (_networkAnalyticsTab) {
                        0 => 'Рейтинг аварийных участков (план перекладок)',
                        1 => 'Активные хомуты (план ОЗП)',
                        2 => 'Ведомость 1-ТЕП и экспорт ГИС',
                        _ => 'Тепловые нагрузки и узкие места (Гкал/ч)',
                      },
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      switch (_networkAnalyticsTab) {
                        0 => 'Сортировка по числу порывов и удельной аварийности на 100 м трассы',
                        1 => 'Временные ремонты (хомуты, латки, времянки), ожидающие перекладки',
                        2 => 'Протяжённость по Ду, прокладке, изоляции, ветхость и выгрузка Excel / GeoJSON / KML',
                        _ => 'Накопление нагрузок домов вниз по графу и проверка пропускной способности Ду',
                      },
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
            segments: {
              0: 'Порывы',
              1: clampsCount > 0 ? 'Хомуты ($clampsCount)' : 'Хомуты',
              2: '1-ТЕП',
              3: 'Нагрузки',
            },
            selected: _networkAnalyticsTab,
            onChanged: (tab) => setState(() => _networkAnalyticsTab = tab),
          ),
          const SizedBox(height: 10),
          if (_networkAnalyticsTab == 0) ...[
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
          ] else if (_networkAnalyticsTab == 1) ...[
            clampsAsync.when(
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
                        'Не удалось загрузить хомуты: ${_errorText(e)}',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: cs.onSurface.withAlpha(165),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => ref.invalidate(activeTemporaryRepairsProvider),
                      child: const Text('Повторить'),
                    ),
                  ],
                ),
              ),
              data: (clamps) {
                if (clamps.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Text(
                      'Активных временных ремонтов (хомутов / латок) нет.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurface.withAlpha(155),
                      ),
                    ),
                  );
                }
                final perms = ref.watch(permissionStateProvider);
                final canResolveClamp =
                    perms.hasPermission(PermissionKey.heatingNetworkWrite) ||
                        perms.hasPermission(PermissionKey.incidentUpdate);
                return Column(
                  children: [
                    for (int i = 0; i < clamps.length; i++) ...[
                      if (i > 0) const Divider(height: 14),
                      _temporaryRepairRow(clamps[i], cs, canResolve: canResolveClamp),
                    ],
                  ],
                );
              },
            ),
          ] else if (_networkAnalyticsTab == 2) ...[
            _summary1TepTabBody(cs),
          ] else ...[
            _networkLoadsTabBody(cs),
          ],
        ],
      ),
    );
  }

  Future<void> _exportNetworkFile(String format) async {
    if (_exportingNetworkFormat != null) return;
    setState(() => _exportingNetworkFormat = format);
    try {
      final svc = ref.read(heatingNetworkServiceProvider);
      final Uint8List bytes;
      final String fileName;
      final String mimeType;
      final String subject;
      switch (format) {
        case 'xlsx':
          bytes = await svc.downloadSummary1TepXlsxBytes();
          fileName = 'summary_1tep.xlsx';
          mimeType = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
          subject = 'Ведомость 1-ТЕП (Excel)';
          break;
        case 'geojson':
          bytes = await svc.downloadGeoJsonBytes();
          fileName = 'heating_network.geojson';
          mimeType = 'application/geo+json';
          subject = 'Тепловые сети (GeoJSON)';
          break;
        default:
          bytes = await svc.downloadKmlBytes();
          fileName = 'heating_network.kml';
          mimeType = 'application/vnd.google-earth.kml+xml';
          subject = 'Тепловые сети (KML)';
          break;
      }
      await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: fileName,
        mimeType: mimeType,
        subject: subject,
      );
      if (mounted) _toast('Файл $fileName готов', AppTheme.green(context));
    } catch (e) {
      if (mounted) _toast('Ошибка экспорта: ${_errorText(e)}', AppTheme.red(context));
    } finally {
      if (mounted) setState(() => _exportingNetworkFormat = null);
    }
  }

  Widget _summary1TepTabBody(ColorScheme cs) {
    final summaryAsync = ref.watch(summary1TepProvider);
    final isExporting = _exportingNetworkFormat != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              key: const ValueKey('export_1tep_xlsx_btn'),
              style: FilledButton.styleFrom(
                backgroundColor: HeatingNetworkPalette.steelPpm,
                foregroundColor: Colors.white,
              ),
              onPressed: isExporting ? null : () => _exportNetworkFile('xlsx'),
              icon: _exportingNetworkFormat == 'xlsx'
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.table_view_rounded, size: 17),
              label: const Text('Excel 1-ТЕП'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('export_geojson_btn'),
              onPressed: isExporting ? null : () => _exportNetworkFile('geojson'),
              icon: _exportingNetworkFormat == 'geojson'
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.public_rounded, size: 17),
              label: const Text('GeoJSON'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('export_kml_btn'),
              onPressed: isExporting ? null : () => _exportNetworkFile('kml'),
              icon: _exportingNetworkFormat == 'kml'
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.layers_outlined, size: 17),
              label: const Text('KML'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        summaryAsync.when(
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          ),
          error: (e, _) => Row(
            children: [
              Expanded(
                child: Text(
                  'Не удалось загрузить 1-ТЕП: ${_errorText(e)}',
                  style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(165)),
                ),
              ),
              TextButton(
                onPressed: () => ref.invalidate(summary1TepProvider),
                child: const Text('Повторить'),
              ),
            ],
          ),
          data: (s) {
            return Column(
              key: const ValueKey('summary_1tep_content'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _kpiPill(
                      cs,
                      'По трассе',
                      '${(s.totalRouteLengthM / 1000).toStringAsFixed(2)} км',
                      '${s.totalRouteLengthM.toStringAsFixed(0)} м • ${s.segmentsCount} уч.',
                      HeatingNetworkPalette.steelPpuPe,
                    ),
                    _kpiPill(
                      cs,
                      'В 1-тр. исчисл.',
                      '${(s.totalSinglePipeLengthM / 1000).toStringAsFixed(2)} км',
                      '${s.totalSinglePipeLengthM.toStringAsFixed(0)} м',
                      HeatingNetworkPalette.steelPpm,
                    ),
                    _kpiPill(
                      cs,
                      'Ветхие (1-ТЕП)',
                      '${s.dilapidatedSharePercent.toStringAsFixed(1)}%',
                      '${s.dilapidatedRouteLengthM.toStringAsFixed(0)} м по трассе',
                      HeatingNetworkPalette.ageDilapidated,
                    ),
                    _kpiPill(
                      cs,
                      'Нагрузка домов',
                      '${s.totalHeatLoadGcalH.toStringAsFixed(2)} Гкал/ч',
                      'Отопл. ${s.totalHeatLoadHeatingGcalH.toStringAsFixed(2)} + ГВС ${s.totalHeatLoadDhwGcalH.toStringAsFixed(2)}',
                      HeatingNetworkPalette.temporaryRepairClamp,
                    ),
                  ],
                ),
                if (s.byDnBand.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _breakdownBlock(cs, 'По группам диаметров (1-ТЕП)', s.byDnBand),
                ],
                if (s.byLayingMethod.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _breakdownBlock(cs, 'По способу прокладки', s.byLayingMethod),
                ],
                if (s.byInsulation.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _breakdownBlock(cs, 'По типу изоляции', s.byInsulation),
                ],
                if (s.byBoilerHouse.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    'По котельным',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ...s.byBoilerHouse.map(
                    (bh) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              bh.boilerHouseName,
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${bh.routeLengthM.toStringAsFixed(0)} м • ветх. ${bh.dilapidatedSharePercent.toStringAsFixed(0)}%',
                            style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(170)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _kpiPill(
    ColorScheme cs,
    String title,
    String mainValue,
    String sub,
    Color accent,
  ) {
    return Container(
      constraints: const BoxConstraints(minWidth: 140),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: TextStyle(fontSize: 10.8, color: cs.onSurface.withAlpha(170)),
          ),
          const SizedBox(height: 2),
          Text(
            mainValue,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: accent),
          ),
          Text(
            sub,
            style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(150)),
          ),
        ],
      ),
    );
  }

  Widget _breakdownBlock(
    ColorScheme cs,
    String title,
    List<Summary1TepBreakdownRow> rows,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.onSurface),
        ),
        const SizedBox(height: 4),
        ...rows.map(
          (r) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.5),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    r.label,
                    style: const TextStyle(fontSize: 12),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${r.routeLengthM.toStringAsFixed(0)} м (1-тр: ${r.singlePipeLengthM.toStringAsFixed(0)} м)',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface.withAlpha(190),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _networkLoadsTabBody(ColorScheme cs) {
    final loadsAsync = ref.watch(networkHeatLoadsProvider);
    return loadsAsync.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      ),
      error: (e, _) => Row(
        children: [
          Expanded(
            child: Text(
              'Не удалось рассчитать нагрузки: ${_errorText(e)}',
              style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(165)),
            ),
          ),
          TextButton(
            onPressed: () => ref.invalidate(networkHeatLoadsProvider),
            child: const Text('Повторить'),
          ),
        ],
      ),
      data: (data) {
        if (data.segments.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Text(
              'Нет участков с подключёнными домами. Укажите тепловую нагрузку (Гкал/ч) в карточках домов.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(155)),
            ),
          );
        }
        return Column(
          key: const ValueKey('network_loads_content'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _kpiPill(
                  cs,
                  'Суммарная нагрузка',
                  '${data.totalLoadGcalH.toStringAsFixed(2)} Гкал/ч',
                  'Отопл. ${data.totalHeatingLoadGcalH.toStringAsFixed(2)} + ГВС ${data.totalDhwLoadGcalH.toStringAsFixed(2)}',
                  HeatingNetworkPalette.steelPpuPe,
                ),
                _kpiPill(
                  cs,
                  'Узкие места (>100%)',
                  '${data.bottlenecksCount}',
                  'из ${data.totalSegments} участков',
                  data.bottlenecksCount > 0
                      ? HeatingNetworkPalette.ageDilapidated
                      : HeatingNetworkPalette.ageNew,
                ),
              ],
            ),
            const SizedBox(height: 10),
            for (int i = 0; i < data.segments.take(25).length; i++) ...[
              if (i > 0) const Divider(height: 12),
              _heatLoadSegmentRow(data.segments[i], cs),
            ],
          ],
        );
      },
    );
  }

  Widget _heatLoadSegmentRow(SegmentHeatLoadModel item, ColorScheme cs) {
    final accent = item.isBottleneck
        ? HeatingNetworkPalette.ageDilapidated
        : HeatingNetworkPalette.ageNew;
    final title = (item.name != null && item.name!.isNotEmpty)
        ? item.name!
        : 'Участок #${item.segmentId}';
    final ratioText = item.loadRatioPercent != null
        ? '${item.loadRatioPercent!.toStringAsFixed(0)}%'
        : '—';
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: widget.onFocusSegment == null
          ? null
          : () {
              Navigator.of(context).pop();
              widget.onFocusSegment!(item.segmentId);
            },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
        child: Row(
          children: [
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
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (item.isBottleneck)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            'Узкое место $ratioText',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                        )
                      else if (item.loadRatioPercent != null)
                        Text(
                          ratioText,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: accent,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Нагрузка: ${item.totalLoadGcalH.toStringAsFixed(3)} Гкал/ч'
                    '${item.maxCapacityGcalH != null ? ' / макс. ${item.maxCapacityGcalH!.toStringAsFixed(2)} Гкал/ч' : ''}'
                    ' • Ду${item.dnSupplyMm ?? '?'} • домов: ${item.downstreamHousesCount}',
                    style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(160)),
                  ),
                ],
              ),
            ),
            if (widget.onFocusSegment != null) ...[
              const SizedBox(width: 6),
              Icon(Icons.map_outlined, size: 17, color: cs.onSurface.withAlpha(120)),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _resolveClampFromReport(TemporaryRepairItemModel item) async {
    if (_resolvingClampIncidentId != null) return;
    setState(() => _resolvingClampIncidentId = item.incidentId);
    try {
      final outcome = await resolveIncidentRepair(ref, item.incidentId);
      if (!mounted) return;
      ref.invalidate(activeTemporaryRepairsProvider);
      ref.invalidate(emergencySegmentsAnalyticsProvider(_analyticsYears));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(outcome == WriteOutcome.queued
              ? offlineSavedMessage : 'Перекладка отмечена — хомут снят')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка снятия хомута: ${_errorText(e)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _resolvingClampIncidentId = null);
    }
  }

  Widget _temporaryRepairRow(
    TemporaryRepairItemModel item,
    ColorScheme cs, {
    required bool canResolve,
  }) {
    const amber = HeatingNetworkPalette.temporaryRepairClamp;
    const amberText = Color(0xFFB45309);
    final dt = item.installedAt != null ? DateTime.tryParse(item.installedAt!)?.toLocal() : null;
    final dateStr = dt != null ? _fmt(dt) : '—';
    final segInfo = <String>[
      if (item.pipeSegmentName != null && item.pipeSegmentName!.isNotEmpty) item.pipeSegmentName!,
      if (item.dnSupplyMm != null) 'Ду${item.dnSupplyMm}',
      if (item.contour != null) item.contour!.shortTitle,
    ];
    final isBusy = _resolvingClampIncidentId == item.incidentId;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: (widget.onFocusSegment != null && item.pipeSegmentId != null)
          ? () {
              Navigator.of(context).pop();
              widget.onFocusSegment!(item.pipeSegmentId!);
            }
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: amber.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: amber.withValues(alpha: 0.6)),
              ),
              child: const Icon(Icons.build_rounded, size: 15, color: amberText),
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
                          item.title,
                          style: TextStyle(
                            fontSize: 13.2,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: amber.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          item.temporaryRepairType.title,
                          style: const TextStyle(
                            fontSize: 10.8,
                            fontWeight: FontWeight.w700,
                            color: amberText,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (item.boilerHouseAddress != null && item.boilerHouseAddress!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        item.boilerHouseAddress!,
                        style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(165)),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      [
                        'Установлен: $dateStr',
                        if (segInfo.isNotEmpty) segInfo.join(' • '),
                      ].join('  |  '),
                      style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(150)),
                    ),
                  ),
                ],
              ),
            ),
            if (canResolve) ...[
              const SizedBox(width: 6),
              TextButton(
                onPressed: isBusy ? null : () => _resolveClampFromReport(item),
                child: isBusy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Снять', style: TextStyle(fontSize: 12)),
              ),
            ],
          ],
        ),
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
                  if (isCandidate || item.activeTemporaryRepairsCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          if (isCandidate)
                            Text(
                              'Кандидат на перекладку',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: accent,
                              ),
                            ),
                          if (item.activeTemporaryRepairsCount > 0)
                            Text(
                              'Активных хомутов: ${item.activeTemporaryRepairsCount}',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFFB45309),
                              ),
                            ),
                        ],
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
