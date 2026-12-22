import 'package:universal_io/universal_io.dart' as io;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import '../models/api_models.dart';
import '../models/incident_models.dart';
import '../models/location_models.dart';
import '../models/permission_key.dart';
import '../models/user_role.dart';
import '../providers/incident_form_controller.dart';
import '../providers/map_providers.dart';
import '../widgets/paged_incident_houses.dart';
import '../providers/user_presence_provider.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';
import '../utils/compact_house_address.dart';
import '../utils/app_theme.dart';
import '../utils/media_permission_helper.dart';
import '../utils/incident_types.dart';
import 'boiler_house/digital_twin/boiler_live_telemetry_banner.dart';
import 'equipment/incident_equipment_defect_picker.dart';
import 'incident_type_picker.dart';
import 'ios_ui.dart';
import 'house_kind_filter.dart';
import '../utils/directory_search.dart';

class HouseIncidentFormDialog extends ConsumerStatefulWidget {
  final SavedLocationResponse house;

  const HouseIncidentFormDialog({super.key, required this.house});

  @override
  ConsumerState<HouseIncidentFormDialog> createState() =>
      _HouseIncidentFormDialogState();
}

class _HouseIncidentFormDialogState
    extends ConsumerState<HouseIncidentFormDialog> {
  final _formKey = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final controller =
          ref.read(incidentFormControllerProvider(null).notifier);
      final hasRso = ref.read(currentOrganizationFunctionProvider).hasRso;
      controller.updateTitle('Инцидент по дому: ${widget.house.name}');
      controller.toggleHouse(widget.house.id);
      if (hasRso && widget.house.boilerHouseId != null) {
        controller.updateBoilerHouse(widget.house.boilerHouseId!);
        controller.updateStopHeating(true);
        controller.updateStopHotWater(true);
      } else {
        // Общедомовой / УК инцидент без привязки к котельной
        controller.updateBoilerHouse(null);
        controller.updateStopHeating(false);
        controller.updateStopHotWater(false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(incidentFormControllerProvider(null));
    final controller = ref.read(incidentFormControllerProvider(null).notifier);
    final usersAsync = ref.watch(usersProvider);

    return PopScope(
      // Тап по фону и «назад» не выбрасывают введённое молча.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final navigator = Navigator.of(context);
        if (await _confirmLeave(state)) navigator.pop();
      },
      child: _buildDialog(context, state, controller, usersAsync),
    );
  }

  /// Подтверждение выхода, если оператор что-то ввёл.
  ///
  /// Заголовок и тумблеры ресурсов форма подставляет сама при открытии,
  /// поэтому «введено» — это изменённый тип, описание или назначенный
  /// исполнитель. Иначе подтверждение выскакивало бы на каждом закрытии
  /// пустой формы.
  Future<bool> _confirmLeave(IncidentFormState state) async {
    final preset = 'Инцидент по дому: ${widget.house.name}';
    final dirty = state.description.trim().isNotEmpty ||
        (state.title.isNotEmpty && state.title != preset) ||
        state.assignedTo != null;
    if (!dirty) return true;

    return showIosConfirmDialog(
      context,
      title: 'Выйти без сохранения?',
      message: 'Инцидент не будет создан.',
      cancelLabel: 'Продолжить',
      confirmLabel: 'Выйти',
      isDestructive: true,
      barrierDismissible: false,
      icon: Icons.warning_amber_rounded,
    );
  }

  Color _statusColor(BuildContext context, IncidentStatus status) {
    return switch (status) {
      IncidentStatus.open => AppTheme.red(context),
      IncidentStatus.inProgress => AppTheme.orange(context),
      IncidentStatus.resolved => AppTheme.green(context),
      IncidentStatus.closed => Theme.of(context).colorScheme.onSurfaceVariant,
    };
  }

  Future<void> _submit(IncidentFormController controller) async {
    if (_formKey.currentState?.validate() ?? false) {
      if (!ref.read(currentOrganizationFunctionProvider).hasRso) {
        controller.updateBoilerHouse(null);
        controller.updateStopHotWater(false);
        controller.updateStopHeating(false);
      }
      final success = await controller.save();
      if (success && mounted) {
        Navigator.pop(context, true);
      }
    }
  }

  Widget _buildDialog(
    BuildContext context,
    IncidentFormState state,
    IncidentFormController controller,
    AsyncValue<List<APIUserResponse>> usersAsync,
  ) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final borderColor = AppTheme.glassBorder(context);
    final statusColor = _statusColor(context, state.status);
    final perms = ref.watch(permissionStateProvider);
    final orgFn = ref.watch(currentOrganizationFunctionProvider);
    final hasRso = orgFn.hasRso;
    final canOpenDigitalTwin = hasRso &&
        (perms.hasPermission(PermissionKey.boilerHouseRead) ||
            perms.hasPermission(PermissionKey.equipmentRead));
    final selectedBh = (!hasRso || state.boilerHouseId == null)
        ? null
        : ref
            .watch(mapDataProvider)
            .boilerHouses
            .where((b) => b.id == state.boilerHouseId)
            .firstOrNull;
    final bhAddress = selectedBh?.address;
    final totalBoilers = selectedBh?.totalBoilersCount ?? 0;
    final allBoilersInactive =
        totalBoilers > 0 && state.inactiveBoilers.length >= totalBoilers;

    return IosDialogShell(
      maxWidth: 660,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IosSheetHeader(
            title: 'Новый инцидент',
            subtitle: widget.house.name,
            icon: Icons.warning_amber_rounded,
            iconColor: red,
            showHandle: false,
            onClose: () => Navigator.maybePop(context),
          ),

          // Content
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (state.errorMessage != null)
                      IosGlassCard(
                        tintColor: red,
                        borderRadius: 16,
                        margin: const EdgeInsets.only(bottom: 16),
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            IosSquircleIcon(
                              icon: Icons.error_outline_rounded,
                              color: red,
                              size: 30,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                state.errorMessage!,
                                style: TextStyle(
                                  color: red,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                    if (hasRso &&
                        state.boilerHouseId != null &&
                        state.boilerHouseId! > 0)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: BoilerLiveTelemetryBanner(
                          boilerHouseId: state.boilerHouseId!,
                          boilerHouseAddress: bhAddress,
                          canOpenDigitalTwin: canOpenDigitalTwin,
                          compact: true,
                        ),
                      ),

                    IosGroupedSection(
                      header: 'Основная информация',
                      dividerIndent: 56,
                      children: [
                        _buildRow(
                          'Тип',
                          state.title.isEmpty ? 'Инцидент' : state.title,
                          icon: Icons.category_rounded,
                          iconColor: accent,
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: cs.onSurface.withAlpha(95),
                            size: 20,
                          ),
                          onTap: () =>
                              _showTypeSelector(context, state, controller),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  IosSquircleIcon(
                                    icon: Icons.flag_rounded,
                                    color: statusColor,
                                    size: 28,
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    'Статус',
                                    style: TextStyle(
                                      color: cs.onSurface,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const Spacer(),
                                  IosStatusPill(
                                    label: state.status.title,
                                    color: statusColor,
                                    showDot: true,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              IosSegmentedControl<IncidentStatus>(
                                segments: const {
                                  IncidentStatus.open: 'Открыт',
                                  IncidentStatus.inProgress: 'В работе',
                                  IncidentStatus.resolved: 'Решен',
                                  IncidentStatus.closed: 'Закрыт',
                                },
                                selected: state.status,
                                onChanged: controller.updateStatus,
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  IosSquircleIcon(
                                    icon: Icons.priority_high_rounded,
                                    color: orange,
                                    size: 28,
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    'Серьёзность',
                                    style: TextStyle(
                                      color: cs.onSurface,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  for (final item in [
                                    ('1', '1 · Крит.', red),
                                    ('2', '2 · Высок.', orange),
                                    ('3', '3 · Обычн.', accent),
                                  ]) ...[
                                    Expanded(
                                      child: Material(
                                        color: Colors.transparent,
                                        child: InkWell(
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          onTap: () =>
                                              controller.updateSeverity(item.$1),
                                          child: AnimatedContainer(
                                            duration: const Duration(
                                              milliseconds: 160,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 9,
                                              horizontal: 6,
                                            ),
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: state.severity == item.$1
                                                  ? item.$3
                                                  : item.$3.withAlpha(
                                                      isDark ? 28 : 18,
                                                    ),
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                color: state.severity == item.$1
                                                    ? item.$3
                                                    : item.$3.withAlpha(90),
                                                width: state.severity == item.$1
                                                    ? 1.2
                                                    : 0.8,
                                              ),
                                            ),
                                            child: Text(
                                              item.$2,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                                color: state.severity == item.$1
                                                    ? Colors.white
                                                    : item.$3,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (item.$1 != '3')
                                      const SizedBox(width: 8),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 16),
                    IosGroupedSection(
                      header: 'Сроки',
                      dividerIndent: 56,
                      children: [
                        // ─── Начало (startedAt) — может быть в будущем для запланированных ───
                        _buildRow(
                          'Начало',
                          DateFormat('dd.MM.yyyy HH:mm')
                              .format(state.startedAt ?? state.createdAt),
                          icon: Icons.play_arrow_rounded,
                          iconColor: green,
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: cs.onSurface.withAlpha(95),
                            size: 20,
                          ),
                          onTap: () async {
                            final initialDate =
                                state.startedAt ?? state.createdAt;
                            final date = await showDatePicker(
                              context: context,
                              initialDate: initialDate,
                              firstDate: DateTime(2000),
                              lastDate: DateTime.now()
                                  .add(const Duration(days: 365)),
                            );
                            if (date != null && context.mounted) {
                              final time = await showTimePicker(
                                context: context,
                                initialTime:
                                    TimeOfDay.fromDateTime(initialDate),
                              );
                              if (time != null) {
                                controller.updateStartedAt(
                                  DateTime(
                                    date.year,
                                    date.month,
                                    date.day,
                                    time.hour,
                                    time.minute,
                                  ),
                                );
                              }
                            }
                          },
                        ),
                        // ─── Окончание (finishedAt) — опционально ───
                        InkWell(
                          onTap: () async {
                            final initialDate = state.finishedAt ??
                                state.startedAt
                                    ?.add(const Duration(hours: 1)) ??
                                DateTime.now().add(const Duration(hours: 1));
                            final date = await showDatePicker(
                              context: context,
                              initialDate: initialDate,
                              firstDate: DateTime(2000),
                              lastDate: DateTime.now()
                                  .add(const Duration(days: 365)),
                            );
                            if (date != null && context.mounted) {
                              final time = await showTimePicker(
                                context: context,
                                initialTime:
                                    TimeOfDay.fromDateTime(initialDate),
                              );
                              if (time != null) {
                                controller.updateFinishedAt(
                                  DateTime(
                                    date.year,
                                    date.month,
                                    date.day,
                                    time.hour,
                                    time.minute,
                                  ),
                                );
                              }
                            }
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            child: Row(
                              children: [
                                IosSquircleIcon(
                                  icon: Icons.stop_rounded,
                                  color: orange,
                                  size: 28,
                                ),
                                const SizedBox(width: 12),
                                Text(
                                  'Окончание',
                                  style: TextStyle(
                                    color: cs.onSurface,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    state.finishedAt != null
                                        ? DateFormat('dd.MM.yyyy HH:mm')
                                            .format(state.finishedAt!)
                                        : 'Не задано',
                                    style: TextStyle(
                                      color: state.finishedAt != null
                                          ? cs.onSurface.withAlpha(185)
                                          : cs.onSurface.withAlpha(115),
                                      fontSize: 14.5,
                                      fontWeight: state.finishedAt != null
                                          ? FontWeight.w500
                                          : FontWeight.w400,
                                    ),
                                    textAlign: TextAlign.right,
                                  ),
                                ),
                                if (state.finishedAt != null) ...[
                                  const SizedBox(width: 8),
                                  IosCircleIconButton(
                                    icon: Icons.close_rounded,
                                    tooltip: 'Очистить окончание',
                                    iconColor: red,
                                    size: 26,
                                    iconSize: 15,
                                    onPressed: () =>
                                        controller.updateFinishedAt(null),
                                  ),
                                ] else ...[
                                  const SizedBox(width: 4),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    color: cs.onSurface.withAlpha(95),
                                    size: 20,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        // ─── Тумблер авто-завершения ───
                        _buildToggleRow(
                          'Авто-завершение',
                          Icons.task_alt_rounded,
                          state.autoResolveOnFinish
                              ? green
                              : cs.onSurfaceVariant,
                          state.autoResolveOnFinish,
                          (value) {
                            // Если включают автозавершение и нет finishedAt — предлагаем задать
                            if (value && state.finishedAt == null) {
                              controller.updateAutoResolveOnFinish(value);
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Задайте «Окончание» для авто-завершения',
                                  ),
                                  duration: Duration(seconds: 2),
                                ),
                              );
                            } else {
                              controller.updateAutoResolveOnFinish(value);
                            }
                          },
                        ),
                      ],
                    ),

                    const SizedBox(height: 16),
                    IosGroupedSection(
                      header: hasRso
                          ? 'Затронутые ресурсы и дома'
                          : 'Затронутые дома',
                      dividerIndent: 56,
                      children: [
                        if (hasRso) ...[
                          _buildToggleRow(
                            'Остановить ГВС',
                            Icons.water_drop_rounded,
                            accent,
                            state.stopHotWater,
                            allBoilersInactive
                                ? null
                                : (v) => controller.updateStopHotWater(
                                      v,
                                      totalBoilers: totalBoilers,
                                    ),
                            subtitle: allBoilersInactive
                                ? 'Остановлено: все котлы не работают'
                                : (state.stopHotWater
                                    ? 'Жильцы без горячей воды'
                                    : 'Горячая вода подаётся'),
                          ),
                          _buildToggleRow(
                            'Остановить отопление',
                            Icons.local_fire_department_rounded,
                            red,
                            state.stopHeating,
                            allBoilersInactive
                                ? null
                                : (v) => controller.updateStopHeating(
                                      v,
                                      totalBoilers: totalBoilers,
                                    ),
                            subtitle: allBoilersInactive
                                ? 'Остановлено: все котлы не работают'
                                : (state.stopHeating
                                    ? 'Жильцы без отопления'
                                    : 'Отопление подаётся'),
                          ),
                        ],
                        _buildRow(
                          'Затронутые дома',
                          '',
                          icon: Icons.apartment_rounded,
                          iconColor: AppTheme.systemIndigo,
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IosStatusPill(
                                label: '${state.affectedHouseIds.length}',
                                color: accent,
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.chevron_right_rounded,
                                color: cs.onSurface.withAlpha(95),
                                size: 20,
                              ),
                            ],
                          ),
                          onTap: () => _showHouseSelector(
                            context,
                            ref,
                            state,
                            controller,
                          ),
                        ),
                      ],
                    ),

                    // ─── СОСТОЯНИЕ КОТЛОВ ───
                    if (hasRso) _buildBoilerSection(context, state, controller),

                    const SizedBox(height: 16),
                    IosGroupedSection(
                      header: 'Назначение и уведомления',
                      dividerIndent: 56,
                      children: [
                        _buildAssigneeRow(
                          context,
                          state,
                          controller,
                          usersAsync,
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const IosSquircleIcon(
                                    icon: Icons.notifications_active_rounded,
                                    color: AppTheme.systemIndigo,
                                    size: 28,
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    'Уведомить (Пуш)',
                                    style: TextStyle(
                                      color: cs.onSurface,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              IosSegmentedControl<AudienceType>(
                                segments: const {
                                  AudienceType.broadcast: 'Всем',
                                  AudienceType.roleBased: 'По ролям',
                                  AudienceType.userBased: 'Людям',
                                },
                                selected: state.notificationConfig?.type ??
                                    AudienceType.broadcast,
                                onChanged: (v) {
                                  controller.updateNotificationConfig(
                                    NotificationConfig(
                                      type: v,
                                      userIds:
                                          state.notificationConfig?.userIds,
                                      roleIds:
                                          state.notificationConfig?.roleIds,
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                        if (state.notificationConfig?.type ==
                            AudienceType.userBased)
                          _buildRow(
                            'Выбрать получателей',
                            '',
                            icon: Icons.group_add_rounded,
                            iconColor: accent,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IosStatusPill(
                                  label:
                                      '${state.notificationConfig?.userIds?.length ?? 0}',
                                  color: accent,
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  color: cs.onSurface.withAlpha(95),
                                  size: 20,
                                ),
                              ],
                            ),
                            onTap: () => _showUserSelector(
                              context,
                              ref,
                              state,
                              controller,
                            ),
                          ),
                        if (state.notificationConfig?.type ==
                            AudienceType.roleBased)
                          _buildRow(
                            'Выбрать роли',
                            '',
                            icon: Icons.admin_panel_settings_rounded,
                            iconColor: AppTheme.systemPurple,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IosStatusPill(
                                  label:
                                      '${state.notificationConfig?.roleIds?.length ?? 0}',
                                  color: AppTheme.systemPurple,
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  color: cs.onSurface.withAlpha(95),
                                  size: 20,
                                ),
                              ],
                            ),
                            onTap: () => _showRoleSelector(
                              context,
                              ref,
                              state,
                              controller,
                            ),
                          ),
                      ],
                    ),

                    const SizedBox(height: 16),
                    const IosSectionHeader('Сведения'),
                    TextFormField(
                      initialValue: state.description,
                      minLines: 3,
                      maxLines: 5,
                      style: TextStyle(color: cs.onSurface, fontSize: 15),
                      decoration: InputDecoration(
                        hintText: 'Описание инцидента...',
                        hintStyle:
                            TextStyle(color: cs.onSurface.withAlpha(95)),
                        filled: true,
                        fillColor: cs.surface,
                        contentPadding: const EdgeInsets.all(14),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            AppTheme.fieldCornerRadius,
                          ),
                          borderSide:
                              BorderSide(color: borderColor, width: 0.8),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            AppTheme.fieldCornerRadius,
                          ),
                          borderSide:
                              BorderSide(color: borderColor, width: 0.8),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            AppTheme.fieldCornerRadius,
                          ),
                          borderSide: BorderSide(color: accent, width: 1.5),
                        ),
                      ),
                      onChanged: controller.updateDescription,
                    ),

                    const SizedBox(height: 16),
                    _buildPhotosSection(state, controller),
                  ],
                ),
              ),
            ),
          ),

          // Footer
          Divider(height: 0.75, thickness: 0.75, color: borderColor),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: state.isSaving
                        ? null
                        : () => Navigator.maybePop(context),
                    child: const Text('Отмена'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    onPressed:
                        state.isSaving ? null : () => _submit(controller),
                    icon: state.isSaving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_rounded, size: 18),
                    label: Text(
                      state.isSaving ? 'Сохранение...' : 'Сохранить',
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

  Widget _buildAssigneeRow(
    BuildContext context,
    IncidentFormState state,
    IncidentFormController controller,
    AsyncValue<List<APIUserResponse>> usersAsync,
  ) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);

    return usersAsync.when(
      data: (users) {
        final assigned = state.assignedTo != null
            ? users.where((u) => u.id == state.assignedTo).firstOrNull
            : null;
        final label = assigned != null
            ? assigned.formattedDisplayName.split(' • ').first
            : 'Не назначен';
        return _buildRow(
          'Исполнитель',
          label,
          icon: Icons.person_rounded,
          iconColor: AppTheme.systemTeal,
          valueIsMuted: assigned == null,
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: cs.onSurface.withAlpha(95),
            size: 20,
          ),
          onTap: () => _showAssigneeSelector(context, users, state, controller),
        );
      },
      loading: () => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            const IosSquircleIcon(
              icon: Icons.person_rounded,
              color: AppTheme.systemTeal,
              size: 28,
            ),
            const SizedBox(width: 12),
            Text(
              'Исполнитель',
              style: TextStyle(
                color: cs.onSurface,
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
            ),
            const Spacer(),
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ),
      ),
      error: (e, st) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            IosSquircleIcon(
              icon: Icons.person_off_rounded,
              color: red,
              size: 28,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Не удалось загрузить исполнителей',
                style: TextStyle(color: red, fontSize: 13.5),
              ),
            ),
            TextButton(
              onPressed: () =>
                  ref.read(usersWithPresenceProvider.notifier).refresh(),
              child: const Text('Повторить'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRow(
    String title,
    String value, {
    required IconData icon,
    required Color iconColor,
    bool valueIsMuted = false,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              IosSquircleIcon(icon: icon, color: iconColor, size: 28),
              const SizedBox(width: 12),
              Text(
                title,
                style: TextStyle(
                  color: cs.onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: value.isEmpty
                    ? const SizedBox.shrink()
                    : Text(
                        value,
                        style: TextStyle(
                          color: valueIsMuted
                              ? cs.onSurface.withAlpha(115)
                              : cs.onSurface.withAlpha(175),
                          fontSize: 14.5,
                        ),
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
              if (trailing != null) ...[const SizedBox(width: 6), trailing],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildToggleRow(
    String title,
    IconData icon,
    Color iconColor,
    bool value,
    ValueChanged<bool>? onChanged, {
    String? subtitle,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: iconColor, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: cs.onSurface.withAlpha(135),
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Switch.adaptive(
            value: value,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  /// Выбор типа: две колонки (ресурсоснабжение / УК) с поиском.
  ///
  /// Раньше здесь лежал плоский список из 22 типов, целиком про
  /// ресурсоснабжение — типы УК приходилось писать руками. Каталог
  /// теперь общий с формой инцидента: `IncidentTypePicker`.
  Future<void> _showTypeSelector(
    BuildContext context,
    IncidentFormState state,
    IncidentFormController controller,
  ) async {
    final orgFn = ref.read(currentOrganizationFunctionProvider);
    final picked = await IncidentTypePicker.show(
      context,
      selected: state.title.isEmpty ? null : state.title,
      organizationFunction: orgFn,
    );
    if (picked == null) return;
    controller.updateTitle(picked);

    final isMgmt = IncidentTypeCatalog.isManagementType(picked);
    if (!orgFn.hasRso || isMgmt) {
      // Управляющая компания котлами не занимается: сбрасываем котельную и котлы
      controller.updateBoilerHouse(null);
    } else if (state.boilerHouseId == null &&
        widget.house.boilerHouseId != null) {
      // Вернулись на тип РСО — восстанавливаем котельную дома
      controller.updateBoilerHouse(widget.house.boilerHouseId!);
    }

    // Серьёзность и остановленные ресурсы подставляем по типу: диспетчер
    // ставил их наугад, а от серьёзности зависит цвет в журнале и
    // приоритет в работе. Значения остаются правимыми.
    final severity = IncidentTypeCatalog.suggestedSeverity(picked);
    if (severity != null) controller.updateSeverity(severity);
    if (!orgFn.hasRso) {
      controller.updateStopHeating(false);
      controller.updateStopHotWater(false);
      return;
    }
    final (heating, hotWater) = IncidentTypeCatalog.suggestedResources(picked);
    if (isMgmt) {
      controller.updateStopHeating(heating);
      controller.updateStopHotWater(hotWater);
    } else {
      if (heating) controller.updateStopHeating(true);
      if (hotWater) controller.updateStopHotWater(true);
    }
  }

  Future<void> _showAssigneeSelector(
    BuildContext context,
    List<APIUserResponse> users,
    IncidentFormState state,
    IncidentFormController controller,
  ) async {
    final searchCtrl = TextEditingController();
    var query = '';

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            final cs = Theme.of(sheetCtx).colorScheme;
            final accent = AppTheme.accent(sheetCtx);
            final q = query.trim().toLowerCase();
            final filtered = users.where((u) {
              if (q.isEmpty) return true;
              final name = u.formattedDisplayName.toLowerCase();
              final role = u.role.title.toLowerCase();
              return name.contains(q) || role.contains(q);
            }).toList();

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.72,
              maxChildSize: 0.92,
              builder: (sheetCtx, scrollController) {
                return SafeArea(
                  top: false,
                  child: Column(
                    children: [
                      IosSheetHeader(
                        title: 'Выбор исполнителя',
                        subtitle: 'Доступно сотрудников: ${users.length}',
                        icon: Icons.person_rounded,
                        iconColor: AppTheme.systemTeal,
                        onClose: () => Navigator.pop(sheetCtx),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                        child: IosSearchBar(
                          controller: searchCtrl,
                          hintText: 'Поиск по ФИО или роли...',
                          onChanged: (v) => setSheetState(() => query = v),
                          onClear: () => setSheetState(() => query = ''),
                        ),
                      ),
                      Expanded(
                        child: filtered.isEmpty && q.isNotEmpty
                            ? IosEmptyState(
                                icon: Icons.search_off_rounded,
                                iconColor: accent,
                                title: 'Сотрудники не найдены',
                                subtitle:
                                    'По запросу «${query.trim()}» ничего не найдено',
                                action: OutlinedButton.icon(
                                  onPressed: () {
                                    searchCtrl.clear();
                                    setSheetState(() => query = '');
                                  },
                                  icon:
                                      const Icon(Icons.close_rounded, size: 18),
                                  label: const Text('Сбросить поиск'),
                                ),
                              )
                            : ListView(
                                controller: scrollController,
                                padding:
                                    const EdgeInsets.fromLTRB(16, 4, 16, 16),
                                children: [
                                  if (q.isEmpty)
                                    IosGlassCard(
                                      margin:
                                          const EdgeInsets.only(bottom: 10),
                                      borderRadius: 16,
                                      onTap: () {
                                        controller.updateAssignedTo(null);
                                        Navigator.pop(sheetCtx);
                                      },
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 12,
                                      ),
                                      child: Row(
                                        children: [
                                          IosSquircleIcon(
                                            icon: Icons.person_off_rounded,
                                            color: cs.onSurfaceVariant,
                                            size: 32,
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Text(
                                              'Не назначен',
                                              style: TextStyle(
                                                color: cs.onSurface,
                                                fontSize: 15,
                                                fontWeight:
                                                    state.assignedTo == null
                                                        ? FontWeight.w600
                                                        : FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                          if (state.assignedTo == null)
                                            Icon(
                                              Icons.check_circle_rounded,
                                              color: accent,
                                              size: 22,
                                            ),
                                        ],
                                      ),
                                    ),
                                  IosGroupedSection(
                                    dividerIndent: 58,
                                    children: filtered.map((user) {
                                      final isSelected =
                                          state.assignedTo == user.id;
                                      final label = user.formattedDisplayName
                                          .split(' • ')
                                          .first;
                                      return Material(
                                        color: Colors.transparent,
                                        child: InkWell(
                                          onTap: () {
                                            controller
                                                .updateAssignedTo(user.id);
                                            Navigator.pop(sheetCtx);
                                          },
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 14,
                                              vertical: 11,
                                            ),
                                            child: Row(
                                              children: [
                                                IosSquircleIcon(
                                                  icon: Icons.person_rounded,
                                                  color: isSelected
                                                      ? accent
                                                      : AppTheme.systemTeal,
                                                  size: 32,
                                                ),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        label,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          color: cs.onSurface,
                                                          fontSize: 15,
                                                          fontWeight: isSelected
                                                              ? FontWeight.w600
                                                              : FontWeight.w500,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        user.role.title,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          color: cs.onSurface
                                                              .withAlpha(135),
                                                          fontSize: 12.5,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                if (isSelected)
                                                  Icon(
                                                    Icons.check_circle_rounded,
                                                    color: accent,
                                                    size: 22,
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                    }).toList(),
                                  ),
                                ],
                              ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );

    searchCtrl.dispose();
  }

  Future<void> _showUserSelector(
    BuildContext context,
    WidgetRef ref,
    IncidentFormState state,
    IncidentFormController controller,
  ) async {
    final usersAsync = ref.read(usersProvider);
    final users = usersAsync.value ?? [];
    final searchCtrl = TextEditingController();
    var query = '';

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            return Consumer(
              builder: (sheetCtx, modalRef, child) {
                final cs = Theme.of(sheetCtx).colorScheme;
                final accent = AppTheme.accent(sheetCtx);
                final modalState =
                    modalRef.watch(incidentFormControllerProvider(null));
                final selectedUserIds =
                    Set<int>.from(modalState.notificationConfig?.userIds ?? []);
                final allIds = users.map((u) => u.id).toList();
                final allIncluded = allIds.isNotEmpty &&
                    allIds.every((id) => selectedUserIds.contains(id));

                final q = query.trim().toLowerCase();
                final filtered = users.where((u) {
                  if (q.isEmpty) return true;
                  return u.formattedDisplayName.toLowerCase().contains(q) ||
                      u.role.title.toLowerCase().contains(q);
                }).toList();

                return DraggableScrollableSheet(
                  expand: false,
                  initialChildSize: 0.72,
                  maxChildSize: 0.92,
                  builder: (sheetCtx, scrollController) {
                    return SafeArea(
                      top: false,
                      child: Column(
                        children: [
                          IosSheetHeader(
                            title: 'Выбор пользователей',
                            subtitle:
                                'Выбрано ${selectedUserIds.length} из ${users.length}',
                            icon: Icons.group_rounded,
                            iconColor: accent,
                            actions: [
                              TextButton(
                                onPressed: () {
                                  if (allIncluded) {
                                    controller.updateNotificationConfig(
                                      NotificationConfig(
                                        type: AudienceType.userBased,
                                        userIds: [],
                                      ),
                                    );
                                  } else {
                                    controller.updateNotificationConfig(
                                      NotificationConfig(
                                        type: AudienceType.userBased,
                                        userIds: allIds,
                                      ),
                                    );
                                  }
                                },
                                child: Text(
                                  allIncluded ? 'Снять всех' : 'Выбрать всех',
                                ),
                              ),
                            ],
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                            child: IosSearchBar(
                              controller: searchCtrl,
                              hintText: 'Поиск по ФИО или роли...',
                              onChanged: (v) => setSheetState(() => query = v),
                              onClear: () => setSheetState(() => query = ''),
                            ),
                          ),
                          Expanded(
                            child: filtered.isEmpty
                                ? IosEmptyState(
                                    icon: q.isNotEmpty
                                        ? Icons.search_off_rounded
                                        : Icons.group_off_rounded,
                                    iconColor: accent,
                                    title: 'Пользователи не найдены',
                                    subtitle: q.isNotEmpty
                                        ? 'По запросу «${query.trim()}» ничего не найдено'
                                        : 'Список пользователей пуст',
                                    action: q.isNotEmpty
                                        ? OutlinedButton.icon(
                                            onPressed: () {
                                              searchCtrl.clear();
                                              setSheetState(() => query = '');
                                            },
                                            icon: const Icon(
                                              Icons.close_rounded,
                                              size: 18,
                                            ),
                                            label:
                                                const Text('Сбросить поиск'),
                                          )
                                        : null,
                                  )
                                : ListView(
                                    controller: scrollController,
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      4,
                                      16,
                                      16,
                                    ),
                                    children: [
                                      IosGroupedSection(
                                        dividerIndent: 16,
                                        children: filtered.map((user) {
                                          final isSelected = selectedUserIds
                                              .contains(user.id);
                                          return SwitchListTile.adaptive(
                                            title: Text(
                                              user.formattedDisplayName
                                                  .split(' • ')
                                                  .first,
                                              style: TextStyle(
                                                color: cs.onSurface,
                                                fontSize: 15,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                            subtitle: Text(
                                              user.role.title,
                                              style: TextStyle(
                                                color:
                                                    cs.onSurface.withAlpha(140),
                                                fontSize: 12.5,
                                              ),
                                            ),
                                            value: isSelected,
                                            onChanged: (v) {
                                              if (v) {
                                                selectedUserIds.add(user.id);
                                              } else {
                                                selectedUserIds.remove(user.id);
                                              }
                                              controller
                                                  .updateNotificationConfig(
                                                NotificationConfig(
                                                  type: AudienceType.userBased,
                                                  userIds:
                                                      selectedUserIds.toList(),
                                                ),
                                              );
                                            },
                                          );
                                        }).toList(),
                                      ),
                                    ],
                                  ),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );

    searchCtrl.dispose();
  }

  void _showRoleSelector(
    BuildContext context,
    WidgetRef ref,
    IncidentFormState state,
    IncidentFormController controller,
  ) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (sheetCtx) {
        return Consumer(
          builder: (sheetCtx, modalRef, child) {
            final cs = Theme.of(sheetCtx).colorScheme;
            final modalState =
                modalRef.watch(incidentFormControllerProvider(null));
            final selectedRoles =
                Set<String>.from(modalState.notificationConfig?.roleIds ?? []);
            final allRoles =
                UserRole.values.map((r) => r.serverValue).toList();
            final allIncluded = allRoles.every((r) => selectedRoles.contains(r));

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.7,
              maxChildSize: 0.9,
              builder: (sheetCtx, scrollController) {
                return SafeArea(
                  top: false,
                  child: Column(
                    children: [
                      IosSheetHeader(
                        title: 'Выбор ролей',
                        subtitle:
                            'Выбрано ${selectedRoles.length} из ${UserRole.values.length}',
                        icon: Icons.admin_panel_settings_rounded,
                        iconColor: AppTheme.systemPurple,
                        actions: [
                          TextButton(
                            onPressed: () {
                              if (allIncluded) {
                                controller.updateNotificationRoles([]);
                              } else {
                                controller.updateNotificationRoles(allRoles);
                              }
                            },
                            child: Text(
                              allIncluded ? 'Снять все' : 'Выбрать все',
                            ),
                          ),
                        ],
                      ),
                      Expanded(
                        child: ListView(
                          controller: scrollController,
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                          children: [
                            IosGroupedSection(
                              dividerIndent: 16,
                              children: UserRole.values.map((role) {
                                final isSelected =
                                    selectedRoles.contains(role.serverValue);
                                return SwitchListTile.adaptive(
                                  title: Text(
                                    role.title,
                                    style: TextStyle(
                                      color: cs.onSurface,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  value: isSelected,
                                  onChanged: (v) {
                                    if (v) {
                                      selectedRoles.add(role.serverValue);
                                    } else {
                                      selectedRoles.remove(role.serverValue);
                                    }
                                    controller.updateNotificationRoles(
                                      selectedRoles.toList(),
                                    );
                                  },
                                );
                              }).toList(),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  // ═══════════════════════════════════════════════════════════
  // ─── СЕКЦИЯ ФОТОГРАФИЙ ────────────────────────────────────
  // ═══════════════════════════════════════════════════════════

  Widget _buildPhotosSection(
    IncidentFormState state,
    IncidentFormController controller,
  ) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final borderColor = AppTheme.glassBorder(context);

    return IosGroupedSection(
      header: 'Фотографии',
      dividerIndent: 16,
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _pickPhoto(controller),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(
                children: [
                  IosSquircleIcon(
                    icon: Icons.add_a_photo_rounded,
                    color: accent,
                    size: 28,
                  ),
                  const SizedBox(width: 12),
                  Text(
                    'Добавить фото',
                    style: TextStyle(
                      color: accent,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  if (state.pendingPhotoPaths.isNotEmpty) ...[
                    IosStatusPill(
                      label: '${state.pendingPhotoPaths.length}',
                      color: accent,
                    ),
                    const SizedBox(width: 4),
                  ],
                  Icon(
                    Icons.chevron_right_rounded,
                    color: cs.onSurface.withAlpha(95),
                    size: 20,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (state.pendingPhotoPaths.isNotEmpty)
          SizedBox(
            height: 102,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              itemCount: state.pendingPhotoPaths.length,
              itemBuilder: (context, index) {
                final path = state.pendingPhotoPaths[index];
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Stack(
                    children: [
                      Container(
                        width: 84,
                        height: 84,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: borderColor, width: 0.8),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: () {
                          final webBytes = controller.pendingPhotoBytes(path);
                          Widget brokenBuilder(
                            BuildContext context,
                            Object error,
                            StackTrace? stackTrace,
                          ) =>
                              Container(
                                color: AppTheme.subtleFill(context),
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.broken_image_rounded,
                                  color: cs.onSurface.withAlpha(110),
                                  size: 28,
                                ),
                              );
                          if (webBytes != null) {
                            return Image.memory(
                              webBytes,
                              width: 84,
                              height: 84,
                              fit: BoxFit.cover,
                              errorBuilder: brokenBuilder,
                            );
                          }
                          if (kIsWeb) {
                            return brokenBuilder(context, 'web-no-file', null);
                          }
                          return Image.file(
                            io.File(path),
                            width: 84,
                            height: 84,
                            fit: BoxFit.cover,
                            errorBuilder: brokenBuilder,
                          );
                        }(),
                      ),
                      Positioned(
                        top: 4,
                        right: 4,
                        child: GestureDetector(
                          onTap: () => controller.removePhoto(index),
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: cs.scrim.withAlpha(165),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.close_rounded,
                              color: Colors.white,
                              size: 13,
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
      ],
    );
  }

  Future<void> _pickPhoto(IncidentFormController controller) async {
    final picker = ImagePicker();
    if (kIsWeb) {
      try {
        final image = await picker.pickImage(
          source: ImageSource.gallery,
          imageQuality: 70,
        );
        if (image != null) {
          final bytes = await image.readAsBytes();
          controller.addPhotoBytes(
            bytes,
            name: image.name.isNotEmpty ? image.name : 'photo.jpg',
          );
        }
      } catch (e) {
        if (mounted) {
          handleMediaPickerError(context, e, fallbackPrefix: 'Ошибка выбора фото');
        }
      }
      return;
    }
    final accent = AppTheme.accent(context);

    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IosSheetHeader(
              title: 'Добавить фото',
              icon: Icons.add_a_photo_rounded,
              iconColor: accent,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: IosGroupedSection(
                children: [
                  IosNavTile(
                    icon: Icons.photo_library_rounded,
                    iconColor: accent,
                    title: 'Галерея',
                    onTap: () => Navigator.pop(ctx, ImageSource.gallery),
                  ),
                  IosNavTile(
                    icon: Icons.camera_alt_rounded,
                    iconColor: AppTheme.systemMint,
                    title: 'Камера',
                    onTap: () => Navigator.pop(ctx, ImageSource.camera),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    if (source == null) return;

    try {
      final image = await picker.pickImage(
        source: source,
        imageQuality: 70,
      );
      if (image != null) {
        controller.addPhoto(image.path);
      }
    } catch (e) {
      if (mounted) {
        handleMediaPickerError(context, e, fallbackPrefix: 'Ошибка выбора фото');
      }
    }
  }

  // ═══════════════════════════════════════════════════════════
  // ─── СЕКЦИЯ СОСТОЯНИЯ КОТЛОВ (идентично iOS) ──────────────
  // ═══════════════════════════════════════════════════════════

  Widget _buildBoilerSection(
    BuildContext context,
    IncidentFormState state,
    IncidentFormController controller,
  ) {
    final mapData = ref.watch(mapDataProvider);
    final selectedBh = state.boilerHouseId != null
        ? mapData.boilerHouses
            .where((b) => b.id == state.boilerHouseId)
            .firstOrNull
        : null;
    final totalBoilers = selectedBh?.totalBoilersCount ?? 0;

    if (state.boilerHouseId == null ||
        IncidentTypeCatalog.isManagementType(state.title)) {
      return const SizedBox.shrink();
    }

    final red = AppTheme.red(context);
    final green = AppTheme.green(context);

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: IosGroupedSection(
        header: 'Состояние котлов и оборудования',
        dividerIndent: 16,
        children: [
          // ── Единый выбор котлов/групп + индивидуальные свойства каждого выбранного котла ──
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: IncidentEquipmentDefectPicker(
              boilerHouseId: state.boilerHouseId!,
              totalBoilers: totalBoilers,
              inactiveBoilers: state.inactiveBoilers,
              supplyFullyStopped: state.supplyFullyStopped,
              unitImpacts: state.unitImpacts,
              rootCauseSummary: state.rootCauseSummary,
              defects: state.equipmentDefects,
              onToggleUnitImpact: ({
                unitId,
                unitLocalUuid,
                boilerNumber,
                unitName,
                unitType = 'boiler',
                unitPowerMw,
              }) =>
                  controller.toggleUnitImpact(
                unitId: unitId,
                unitLocalUuid: unitLocalUuid,
                boilerNumber: boilerNumber,
                unitName: unitName,
                unitType: unitType,
                unitPowerMw: unitPowerMw,
                totalBoilers: totalBoilers,
              ),
              onRemoveUnitImpact: (key) =>
                  controller.removeUnitImpact(key, totalBoilers: totalBoilers),
              onUnitModeChanged: (key, mode, {unitPowerMw}) =>
                  controller.updateUnitImpactMode(
                key,
                mode,
                unitPowerMw: unitPowerMw,
                totalBoilers: totalBoilers,
              ),
              onUnitPowerLossChanged: (
                key, {
                percent,
                mw,
                gcalH,
                unitPowerMw,
                clear = false,
              }) =>
                  controller.updateUnitImpactPowerLoss(
                key,
                percent: percent,
                mw: mw,
                gcalH: gcalH,
                unitPowerMw: unitPowerMw,
                clear: clear,
                totalBoilers: totalBoilers,
              ),
              onUnitRootCauseChanged: controller.updateUnitImpactRootCause,
              onPassportUnitsLoaded: controller.rebindUnitImpactsFromPassport,
              onRootCauseChanged: controller.updateRootCauseSummary,
              onAddDefect: controller.addEquipmentDefect,
              onUpdateDefect: controller.updateEquipmentDefect,
              onRemoveDefect: controller.removeEquipmentDefect,
            ),
          ),

          if (totalBoilers > 0) ...[
            // ── Прямой тумблер «Подача теплоносителя прекращена» (единый с IncidentFormScreen) ──
            _buildToggleRow(
              'Подача теплоносителя прекращена',
              state.supplyFullyStopped
                  ? Icons.cancel_rounded
                  : Icons.check_circle_rounded,
              state.supplyFullyStopped ? red : green,
              state.supplyFullyStopped,
              (state.inactiveBoilers.length >= totalBoilers &&
                      totalBoilers > 0)
                  ? null
                  : (value) => controller.updateSupplyFullyStopped(
                        value,
                        totalBoilers: totalBoilers,
                      ),
              subtitle: (state.inactiveBoilers.length >= totalBoilers &&
                      totalBoilers > 0)
                  ? 'Все котлы остановлены — подача невозможна'
                  : (state.supplyFullyStopped
                      ? (state.inactiveBoilers.isEmpty
                          ? 'ГВС и отопление остановлены (котлы в работе — останов на сети)'
                          : 'Теплоноситель не подаётся · ГВС и отопление остановлены')
                      : (state.stopHotWater || state.stopHeating
                          ? 'Подача идёт частично'
                          : 'Теплоноситель подаётся · ГВС и отопление в работе')),
            ),

            // ── Статус-индикатор ──
            _buildBoilerStatusBanner(state, totalBoilers),
          ],
        ],
      ),
    );
  }

  Widget _buildBoilerStatusBanner(IncidentFormState state, int totalBoilers) {
    if (totalBoilers == 0) return const SizedBox.shrink();

    final stoppedServices = <String>[
      if (state.stopHotWater) 'ГВС',
      if (state.stopHeating) 'отопление',
    ];
    final servicesPart = stoppedServices.isEmpty
        ? 'ГВС и отопление подаются'
        : 'остановлено: ${stoppedServices.join(', ')}';
    final allInactive =
        totalBoilers > 0 && state.inactiveBoilers.length >= totalBoilers;

    final Color toneColor;
    final IconData statusIcon;
    final String statusText;
    final String subText;

    if (allInactive) {
      toneColor = AppTheme.red(context);
      statusIcon = Icons.error_rounded;
      statusText = 'Полная остановка котельной';
      subText = 'Все $totalBoilers котлов не работают • $servicesPart';
    } else if (state.supplyFullyStopped) {
      toneColor = AppTheme.red(context);
      statusIcon = Icons.error_rounded;
      statusText = 'Подача теплоносителя прекращена';
      subText = state.inactiveBoilers.isEmpty
          ? 'Котлы исправны (останов на теплосети / вводе) • $servicesPart'
          : '${state.inactiveBoilers.length} из $totalBoilers котлов не работают • $servicesPart';
    } else if (state.inactiveBoilers.isNotEmpty) {
      toneColor = AppTheme.orange(context);
      statusIcon = Icons.warning_amber_rounded;
      statusText = 'Частичная остановка котлов';
      subText =
          '${state.inactiveBoilers.length} из $totalBoilers котлов не работают • $servicesPart';
    } else if (state.unitImpacts.isNotEmpty) {
      toneColor = AppTheme.orange(context);
      statusIcon = Icons.trending_down_rounded;
      final hasReduced =
          state.unitImpacts.any((u) => u.operatingMode == 'reduced_power');
      statusText = hasReduced
          ? 'Снижение мощности'
          : 'Работа с дефектом оборудования';
      subText = [
        'Агрегатов: ${state.unitImpacts.length}',
        if (state.powerLossMw != null && state.powerLossMw! > 0)
          '−${state.powerLossMw!.toStringAsFixed(2)} МВт',
        servicesPart,
      ].join(' • ');
    } else if (stoppedServices.isNotEmpty) {
      toneColor = AppTheme.orange(context);
      statusIcon = Icons.warning_amber_rounded;
      statusText = 'Частичное ограничение подачи';
      subText = 'Все котлы в работе • $servicesPart';
    } else {
      toneColor = AppTheme.green(context);
      statusIcon = Icons.check_circle_rounded;
      statusText = 'Инцидент без отключения подачи';
      subText = 'Все котлы в работе • $servicesPart';
    }

    return IosGlassCard(
      tintColor: toneColor,
      borderRadius: 14,
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          IosSquircleIcon(icon: statusIcon, color: toneColor, size: 28),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  statusText,
                  style: TextStyle(
                    color: toneColor,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
                Text(
                  subText,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(165),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // ─── ВЫБОР ЗАТРОНУТЫХ ДОМОВ ───────────────────────────────
  // ═══════════════════════════════════════════════════════════

  Future<void> _showHouseSelector(
    BuildContext context,
    WidgetRef ref,
    IncidentFormState state,
    IncidentFormController controller,
  ) async {
    final mapData = ref.read(mapDataProvider);
    final hasRso = ref.read(currentOrganizationFunctionProvider).hasRso;
    if (mapData.directory != null) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => PagedIncidentHouses(
          incident: null,
          boilerHouseId: hasRso ? state.boilerHouseId : null,
          assignedOnly: hasRso && state.boilerHouseId == null,
          boilerAddresses: {
            if (hasRso) for (final bh in mapData.boilerHouses) bh.id: bh.address,
          },
        ),
      );
      return;
    }
    final relevantHouses = !hasRso
        ? mapData.locations.toList()
        : (state.boilerHouseId != null
            ? mapData.locations
                .where((loc) => loc.boilerHouseId == state.boilerHouseId)
                .toList()
            : mapData.locations
                .where(
                  (loc) =>
                      (loc.boilerHouseId != null && loc.boilerHouseId! > 0) ||
                      state.affectedHouseIds.contains(loc.id),
                )
                .toList());

    if (relevantHouses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            !hasRso
                ? 'В базе пока нет домов'
                : (state.boilerHouseId != null
                    ? 'Нет домов привязанных к этой котельной'
                    : 'Нет домов, привязанных к котельным'),
          ),
        ),
      );
      return;
    }

    final searchCtrl = TextEditingController();
    var query = '';
    HouseBuildingKind? kind;
    final kinds = houseKindsOf(relevantHouses);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            return Consumer(
              builder: (sheetCtx, modalRef, child) {
                final cs = Theme.of(sheetCtx).colorScheme;
                final accent = AppTheme.accent(sheetCtx);
                final modalState =
                    modalRef.watch(incidentFormControllerProvider(null));
                final filtered = AddressSearchQuery(query).houses(
                  relevantHouses.where((h) => kind == null || resolveHouseBuildingKind(h) == kind),
                );
                final allSelected = filtered.isNotEmpty && filtered.every(
                  (h) => modalState.affectedHouseIds.contains(h.id),
                );

                return IncidentHouseSheet(
                  initialChildSize: 0.72,
                  maxChildSize: 0.92,
                  controls: Column(
                        children: [
                          IosSheetHeader(
                            title: 'Затронутые дома',
                            subtitle:
                                'Выбрано ${modalState.affectedHouseIds.length} из ${relevantHouses.length}',
                            icon: Icons.apartment_rounded,
                            iconColor: accent,
                            actions: [
                              IncidentHouseSheet.selectionButton(
                                sheetCtx,
                                onPressed: filtered.isEmpty ? null : () {
                                  controller.toggleAllHouses(
                                    filtered.map((h) => h.id).toList(),
                                  );
                                },
                                label: allSelected ? 'Снять все' : 'Выбрать все',
                              ),
                            ],
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                            child: IosSearchBar(
                              controller: searchCtrl,
                              hintText: 'Поиск дома по адресу или УК...',
                              onChanged: (v) => setSheetState(() => query = v),
                              onClear: () => setSheetState(() => query = ''),
                            ),
                          ),
                          HouseKindFilter(
                            value: kind,
                            kinds: kinds,
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            onChanged: (value) => setSheetState(() => kind = value),
                          ),
                        ],
                  ),
                  results: (scrollController) => filtered.isEmpty
                                ? SingleChildScrollView(
                                  controller: scrollController,
                                  child: IosEmptyState(
                                    icon: Icons.search_off_rounded,
                                    iconColor: accent,
                                    title: 'Дома не найдены',
                                    subtitle:
                                        'По запросу «${query.trim()}» ничего не найдено',
                                    action: OutlinedButton.icon(
                                      onPressed: () {
                                        searchCtrl.clear();
                                        setSheetState(() => query = '');
                                      },
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        size: 18,
                                      ),
                                      label: const Text('Сбросить поиск'),
                                    ),
                                  ),
                                )
                                : ListView(
                                    controller: scrollController,
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      4,
                                      16,
                                      16,
                                    ),
                                    children: [
                                      IosGroupedSection(
                                        dividerIndent: 16,
                                        children: filtered.map((house) {
                                          final isSelected = modalState
                                              .affectedHouseIds
                                              .contains(house.id);
                                          return SwitchListTile.adaptive(
                                            title: Text(
                                              compactHouseAddress(house.name, query: query).label,
                                              semanticsLabel: house.name,
                                              style: TextStyle(
                                                color: cs.onSurface,
                                                fontSize: 15,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                            subtitle: Text(
                                              [
                                                houseRegistryLabel(house),
                                                if ((house.residentsCount ?? 0) > 0)
                                                  'Жителей: ${house.residentsCount}',
                                              ].join(' · '),
                                              style: TextStyle(
                                                color: cs.onSurface.withAlpha(135),
                                                fontSize: 12.5,
                                              ),
                                            ),
                                            value: isSelected,
                                            onChanged: (_) =>
                                                controller.toggleHouse(house.id),
                                          );
                                        }).toList(),
                                      ),
                                    ],
                                  ),
                );
              },
            );
          },
        );
      },
    );

    searchCtrl.dispose();
  }
}
