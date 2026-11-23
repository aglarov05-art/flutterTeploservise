import 'dart:io' as io;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../models/incident_models.dart';
import '../models/location_models.dart';
import '../models/user_role.dart';
import '../providers/incident_form_controller.dart';
import '../providers/map_providers.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../utils/incident_types.dart';
import 'incident_type_picker.dart';
import 'ios_ui.dart';
import 'package:image_picker/image_picker.dart';

class HouseIncidentFormDialog extends ConsumerStatefulWidget {
  final SavedLocationResponse house;

  const HouseIncidentFormDialog({super.key, required this.house});

  @override
  ConsumerState<HouseIncidentFormDialog> createState() => _HouseIncidentFormDialogState();
}

class _HouseIncidentFormDialogState extends ConsumerState<HouseIncidentFormDialog> {
  final _formKey = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final controller = ref.read(incidentFormControllerProvider(null).notifier);
      if (widget.house.boilerHouseId != null) {
        controller.updateTitle('Инцидент по дому: ${widget.house.name}');
        controller.updateBoilerHouse(widget.house.boilerHouseId!);
        controller.toggleHouse(widget.house.id);
        controller.updateStopHeating(true);
        controller.updateStopHotWater(true);
      } else {
        // This will immediately fail validation if they try to save without selecting one
        controller.setError('Этот дом не привязан к котельной. Выберите котельную на основном экране инцидентов.');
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

  Widget _buildDialog(
    BuildContext context,
    IncidentFormState state,
    IncidentFormController controller,
    AsyncValue usersAsync,
  ) {
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);

    return IosDialogShell(
      maxWidth: 660,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IosCircleIconButton(
                  icon: Icons.close_rounded,
                  tooltip: 'Закрыть',
                  onPressed: () => Navigator.pop(context),
                ),
                Expanded(
                  child: Text(
                    'Новый инцидент',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.25,
                    ),
                  ),
                ),
                state.isSaving
                    ? const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : FilledButton(
                        onPressed: () async {
                          if (_formKey.currentState?.validate() ?? false) {
                            final success = await controller.save();
                            if (success && context.mounted) {
                              Navigator.pop(context, true);
                            }
                          }
                        },
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                        ),
                        child: const Text('Сохранить', style: TextStyle(fontWeight: FontWeight.w600)),
                      ),
              ],
            ),
          ),
          Divider(height: 0.75, thickness: 0.75, color: AppTheme.glassBorder(context)),

          // Content
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (state.errorMessage != null)
                      IosGlassCard(
                        tintColor: red,
                        borderRadius: 14,
                        margin: const EdgeInsets.only(bottom: 16.0),
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            IosSquircleIcon(icon: Icons.error_outline_rounded, color: red, size: 28),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                state.errorMessage!,
                                style: TextStyle(color: red, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                      ),
                    _buildSectionTitle('Основная информация'),
                    _buildContainer(
                      child: Column(
                        children: [
                          _buildRow(
                            'Тип',
                            state.title.isEmpty ? 'Инцидент' : state.title,
                            icon: Icons.list_rounded,
                            trailing: Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(97), size: 20),
                            onTap: () => _showTypeSelector(context, state, controller),
                          ),
                          _buildDivider(),
                          _buildDropdownRow<IncidentStatus>(
                            'Статус',
                            state.status,
                            IncidentStatus.values.map((s) => DropdownMenuItem(value: s, child: Text(s.title, style: TextStyle(color: red)))).toList(),
                            (v) { if (v != null) controller.updateStatus(v); },
                            icon: Icons.flag_rounded,
                          ),
                          _buildDivider(),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    IosSquircleIcon(icon: Icons.warning_amber_rounded, color: orange, size: 26),
                                    const SizedBox(width: 10),
                                    Text(
                                      'Серьёзность',
                                      style: TextStyle(
                                        color: Theme.of(context).colorScheme.onSurface,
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
                                        child: GestureDetector(
                                          onTap: () => controller.updateSeverity(item.$1),
                                          child: AnimatedContainer(
                                            duration: const Duration(milliseconds: 160),
                                            padding: const EdgeInsets.symmetric(vertical: 8),
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: state.severity == item.$1
                                                  ? item.$3
                                                  : item.$3.withAlpha(Theme.of(context).brightness == Brightness.dark ? 28 : 18),
                                              borderRadius: BorderRadius.circular(12),
                                              border: Border.all(
                                                color: state.severity == item.$1 ? item.$3 : item.$3.withAlpha(90),
                                              ),
                                            ),
                                            child: Text(
                                              item.$2,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                                color: state.severity == item.$1 ? Colors.white : item.$3,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (item.$1 != '3') const SizedBox(width: 8),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                      
                      const SizedBox(height: 16),
                      _buildSectionTitle('Сроки'),
                      _buildContainer(
                        child: Column(
                          children: [
                            // ─── Начало (startedAt) — может быть в будущем для запланированных ───
                            _buildRow(
                              'Начало', 
                              state.startedAt != null 
                                ? DateFormat('dd.MM.yyyy HH:mm').format(state.startedAt!)
                                : DateFormat('dd.MM.yyyy HH:mm').format(state.createdAt),
                              icon: Icons.play_arrow_rounded,
                              onTap: () async {
                                final initialDate = state.startedAt ?? state.createdAt;
                                final date = await showDatePicker(
                                  context: context,
                                  initialDate: initialDate,
                                  firstDate: DateTime(2000),
                                  lastDate: DateTime.now().add(const Duration(days: 365)),
                                );
                                if (date != null && context.mounted) {
                                  final time = await showTimePicker(
                                    context: context,
                                    initialTime: TimeOfDay.fromDateTime(initialDate),
                                  );
                                  if (time != null) {
                                    controller.updateStartedAt(DateTime(date.year, date.month, date.day, time.hour, time.minute));
                                  }
                                }
                              },
                            ),
                            _buildDivider(),
                            // ─── Окончание (finishedAt) — опционально ───
                            InkWell(
                              onTap: () async {
                                final initialDate = state.finishedAt ?? state.startedAt?.add(const Duration(hours: 1)) ?? DateTime.now().add(const Duration(hours: 1));
                                final date = await showDatePicker(
                                  context: context,
                                  initialDate: initialDate,
                                  firstDate: DateTime(2000),
                                  lastDate: DateTime.now().add(const Duration(days: 365)),
                                );
                                if (date != null && context.mounted) {
                                  final time = await showTimePicker(
                                    context: context,
                                    initialTime: TimeOfDay.fromDateTime(initialDate),
                                  );
                                  if (time != null) {
                                    controller.updateFinishedAt(DateTime(date.year, date.month, date.day, time.hour, time.minute));
                                  }
                                }
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                child: Row(
                                  children: [
                                    Icon(Icons.stop_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(140), size: 20),
                                    const SizedBox(width: 12),
                                    Text('Окончание', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15)),
                                    const SizedBox(width: 16),
                                    Expanded(
                                      child: Text(
                                        state.finishedAt != null ? DateFormat('dd.MM.yyyy HH:mm').format(state.finishedAt!) : '—',
                                        style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(128), fontSize: 15),
                                        textAlign: TextAlign.right,
                                      ),
                                    ),
                                    if (state.finishedAt != null) ...[
                                      const SizedBox(width: 4),
                                      GestureDetector(
                                        onTap: () => controller.updateFinishedAt(null),
                                        child: Icon(Icons.close_rounded, color: red, size: 18),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                            _buildDivider(),
                            // ─── Тумблер авто-завершения ───
                            _buildToggleRow(
                              'Авто-завершение',
                              Icons.check_circle_outline_rounded,
                              state.autoResolveOnFinish ? green : Colors.blueGrey,
                              state.autoResolveOnFinish,
                              (value) {
                                // Если включают автозавершение и нет finishedAt — предлагаем задать
                                if (value && state.finishedAt == null) {
                                  controller.updateAutoResolveOnFinish(value);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('Задайте "Окончание" для авто-завершения'), duration: Duration(seconds: 2)),
                                  );
                                } else {
                                  controller.updateAutoResolveOnFinish(value);
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                      
                      const SizedBox(height: 16),
                      _buildSectionTitle('Затронутые ресурсы и дома'),
                      _buildContainer(
                        child: Column(
                          children: [
                            _buildToggleRow('Остановить ГВС', Icons.water_drop_rounded, accent, state.stopHotWater, controller.updateStopHotWater),
                            _buildDivider(),
                            _buildToggleRow('Остановить отопление', Icons.local_fire_department_rounded, red, state.stopHeating, controller.updateStopHeating),
                            _buildDivider(),
                            _buildRow(
                              'Затронутые дома',
                              'выбрано: ${state.affectedHouseIds.length}',
                              icon: Icons.apartment_rounded,
                              trailing: Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(97), size: 20),
                              onTap: () => _showHouseSelector(context, ref, state, controller),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 16),
                      // ─── СОСТОЯНИЕ КОТЛОВ ───
                      _buildBoilerSection(context, state, controller),
                      
                      const SizedBox(height: 16),
                      _buildSectionTitle('Назначение и уведомления'),
                      _buildContainer(
                        child: Column(
                          children: [
                            usersAsync.when(
                              data: (users) {
                                return _buildDropdownRow<int?>(
                                  'Исполнитель',
                                  state.assignedTo,
                                  [
                                    DropdownMenuItem<int?>(
                                      value: null,
                                      child: Text('Не назначен', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180))),
                                    ),
                                    ...users.map((u) {
                                      final label = u.formattedDisplayName.split(' • ').first;
                                      return DropdownMenuItem<int?>(
                                        value: u.id,
                                        child: Text(label, style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
                                      );
                                    }),
                                  ],
                                  (v) => controller.updateAssignedTo(v),
                                  icon: Icons.person_outline,
                                );
                              },
                              loading: () => const Padding(
                                padding: EdgeInsets.all(16.0),
                                child: Center(child: CircularProgressIndicator()),
                              ),
                              error: (e, st) => Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text('Ошибка: $e', style: TextStyle(color: red)),
                              ),
                            ),
                            _buildDivider(),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Уведомить (Пуш)',
                                    style: TextStyle(
                                      color: Theme.of(context).colorScheme.onSurface.withAlpha(155),
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  IosSegmentedControl<AudienceType>(
                                    segments: const {
                                      AudienceType.broadcast: 'Всем',
                                      AudienceType.roleBased: 'По ролям',
                                      AudienceType.userBased: 'Людям',
                                    },
                                    selected: state.notificationConfig?.type ?? AudienceType.broadcast,
                                    onChanged: (v) {
                                      controller.updateNotificationConfig(
                                        NotificationConfig(
                                          type: v,
                                          userIds: state.notificationConfig?.userIds,
                                          roleIds: state.notificationConfig?.roleIds,
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                            if (state.notificationConfig?.type == AudienceType.userBased) ...[
                              _buildDivider(),
                              _buildRow(
                                'Выбрать получателей',
                                'выбрано: ${state.notificationConfig?.userIds?.length ?? 0}',
                                icon: Icons.group_add,
                                trailing: Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onSurface.withAlpha(97), size: 20),
                                onTap: () => _showUserSelector(context, ref, state, controller),
                              ),
                            ],
                            if (state.notificationConfig?.type == AudienceType.roleBased) ...[
                              _buildDivider(),
                              _buildRow(
                                'Выбрать роли',
                                'выбрано: ${state.notificationConfig?.roleIds?.length ?? 0}',
                                icon: Icons.admin_panel_settings,
                                trailing: Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onSurface.withAlpha(97), size: 20),
                                onTap: () => _showRoleSelector(context, ref, state, controller),
                              ),
                            ],
                          ],
                        ),
                      ),
                      
                      const SizedBox(height: 16),
                      _buildSectionTitle('Сведения'),
                      _buildContainer(
                        padding: EdgeInsets.zero,
                        child: TextFormField(
                          initialValue: state.description,
                          maxLines: 4,
                          style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
                          decoration: InputDecoration(
                            hintText: 'Описание инцидента...',
                            hintStyle: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(77)),
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.all(16),
                          ),
                          onChanged: controller.updateDescription,
                        ),
                      ),

                      const SizedBox(height: 16),
                      _buildSectionTitle('Фотографии'),
                      _buildPhotosSection(state, controller),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
    );
  }

  Widget _buildSectionTitle(String title) {
    return IosSectionHeader(title, padding: const EdgeInsets.fromLTRB(4, 0, 4, 8));
  }

  Widget _buildContainer({required Widget child, EdgeInsets padding = const EdgeInsets.all(0)}) {
    return IosGlassCard(
      padding: padding == EdgeInsets.zero ? null : padding,
      child: child,
    );
  }

  Widget _buildDivider() {
    return Divider(height: 1, color: Theme.of(context).colorScheme.onSurface.withAlpha(18), indent: 48, endIndent: 16);
  }

  Widget _buildRow(String title, String value, {required IconData icon, Widget? trailing, VoidCallback? onTap}) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Icon(icon, color: Theme.of(context).colorScheme.onSurface.withAlpha(140), size: 20),
            const SizedBox(width: 12),
            Text(title, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15)),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                value,
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(128), fontSize: 15),
                textAlign: TextAlign.right,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing],
          ],
        ),
      ),
    );
  }

  Widget _buildToggleRow(String title, IconData icon, Color iconColor, bool value, ValueChanged<bool> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Icon(icon, color: iconColor, size: 20),
          const SizedBox(width: 12),
          Text(title, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15)),
          const Spacer(),
          Switch.adaptive(
            value: value,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _buildDropdownRow<T>(
    String title, 
    T value, 
    List<DropdownMenuItem<T>> items, 
    ValueChanged<T?> onChanged, 
    {required IconData icon}
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          Icon(icon, color: Theme.of(context).colorScheme.onSurface.withAlpha(140), size: 20),
          const SizedBox(width: 12),
          Text(title, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15)),
          const SizedBox(width: 16),
          Expanded(
            child: DropdownButtonHideUnderline(
              child: DropdownButton<T>(
                isExpanded: true,
                alignment: AlignmentDirectional.centerEnd,
                value: value,
                items: items,
                onChanged: onChanged,
                dropdownColor: Theme.of(context).colorScheme.surface,
                icon: Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onSurface.withAlpha(97), size: 20),
                style: const TextStyle(fontSize: 15),
              ),
            ),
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
    final picked = await IncidentTypePicker.show(
      context,
      selected: state.title.isEmpty ? null : state.title,
    );
    if (picked == null) return;
    controller.updateTitle(picked);

    // Серьёзность и остановленные ресурсы подставляем по типу: диспетчер
    // ставил их наугад, а от серьёзности зависит цвет в журнале и
    // приоритет в работе. Значения остаются правимыми.
    final severity = IncidentTypeCatalog.suggestedSeverity(picked);
    if (severity != null) controller.updateSeverity(severity);
    final (heating, hotWater) = IncidentTypeCatalog.suggestedResources(picked);
    if (heating) controller.updateStopHeating(true);
    if (hotWater) controller.updateStopHotWater(true);
  }

  void _showUserSelector(
    BuildContext context,
    WidgetRef ref,
    IncidentFormState state,
    IncidentFormController controller,
  ) {
    final usersAsync = ref.read(usersProvider);
    final users = usersAsync.value ?? [];

    showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (context) {
        return Consumer(
          builder: (context, modalRef, child) {
            final modalState = modalRef.watch(incidentFormControllerProvider(null));
            final selectedUserIds = Set<int>.from(modalState.notificationConfig?.userIds ?? []);
            final allIds = users.map((u) => u.id).toList();
            final allIncluded = allIds.isNotEmpty && allIds.every((id) => selectedUserIds.contains(id));

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.7,
              builder: (context, scrollController) {
                return Column(
                  children: [
                    IosSheetHeader(
                      title: 'Выбор пользователей',
                      subtitle: 'Выбрано ${selectedUserIds.length} из ${users.length}',
                      icon: Icons.group_rounded,
                      iconColor: AppTheme.accent(context),
                      actions: [
                        TextButton(
                          onPressed: () {
                            if (allIncluded) {
                              controller.updateNotificationConfig(NotificationConfig(type: AudienceType.userBased, userIds: []));
                            } else {
                              controller.updateNotificationConfig(NotificationConfig(type: AudienceType.userBased, userIds: allIds));
                            }
                          },
                          child: Text(allIncluded ? 'Снять всех' : 'Выбрать всех'),
                        ),
                      ],
                    ),
                    Expanded(
                      child: ListView.builder(
                        controller: scrollController,
                        itemCount: users.length,
                        itemBuilder: (context, index) {
                          final user = users[index];
                          final isSelected = selectedUserIds.contains(user.id);
                          return SwitchListTile.adaptive(
                            title: Text(user.formattedDisplayName.split(' • ').first, style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
                            subtitle: Text(user.role.name, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 12)),
                            value: isSelected,
                            onChanged: (v) {
                              if (v) {
                                selectedUserIds.add(user.id);
                              } else {
                                selectedUserIds.remove(user.id);
                              }
                              controller.updateNotificationConfig(
                                NotificationConfig(type: AudienceType.userBased, userIds: selectedUserIds.toList()),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  void _showRoleSelector(
    BuildContext context,
    WidgetRef ref,
    IncidentFormState state,
    IncidentFormController controller,
  ) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (context) {
        return Consumer(
          builder: (context, modalRef, child) {
            final modalState = modalRef.watch(incidentFormControllerProvider(null));
            final selectedRoles = Set<String>.from(modalState.notificationConfig?.roleIds ?? []);
            final allRoles = UserRole.values.map((r) => r.serverValue).toList();
            final allIncluded = allRoles.every((r) => selectedRoles.contains(r));

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.7,
              builder: (context, scrollController) {
                return Column(
                  children: [
                    IosSheetHeader(
                      title: 'Выбор ролей',
                      subtitle: 'Выбрано ${selectedRoles.length} из ${UserRole.values.length}',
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
                          child: Text(allIncluded ? 'Снять все' : 'Выбрать все'),
                        ),
                      ],
                    ),
                    Expanded(
                      child: ListView.builder(
                        controller: scrollController,
                        itemCount: UserRole.values.length,
                        itemBuilder: (context, index) {
                          final role = UserRole.values[index];
                          final isSelected = selectedRoles.contains(role.serverValue);
                          return SwitchListTile.adaptive(
                            title: Text(role.title, style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
                            value: isSelected,
                            onChanged: (v) {
                              if (v) {
                                selectedRoles.add(role.serverValue);
                              } else {
                                selectedRoles.remove(role.serverValue);
                              }
                              controller.updateNotificationRoles(selectedRoles.toList());
                            },
                          );
                        },
                      ),
                    ),
                  ],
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

  Widget _buildPhotosSection(IncidentFormState state, IncidentFormController controller) {
    final accent = AppTheme.accent(context);
    return _buildContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Кнопка добавления фото
          InkWell(
            onTap: () => _pickPhoto(controller),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  IosSquircleIcon(icon: Icons.add_a_photo_rounded, color: accent, size: 28),
                  const SizedBox(width: 12),
                  Text('Добавить фото', style: TextStyle(color: accent, fontSize: 15, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  if (state.pendingPhotoPaths.isNotEmpty)
                    IosStatusPill(label: '${state.pendingPhotoPaths.length}', color: accent),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(97), size: 20),
                ],
              ),
            ),
          ),
          // Превью выбранных фото
          if (state.pendingPhotoPaths.isNotEmpty) ...[
            _buildDivider(),
            SizedBox(
              height: 100,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                itemCount: state.pendingPhotoPaths.length,
                itemBuilder: (context, index) {
                  final path = state.pendingPhotoPaths[index];
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.file(
                            io.File(path),
                            width: 84,
                            height: 84,
                            fit: BoxFit.cover,
                            errorBuilder: (context, error, stackTrace) {
                              return Container(
                                width: 84,
                                height: 84,
                                decoration: BoxDecoration(
                                  color: AppTheme.subtleFill(context),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(Icons.broken_image_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(110), size: 28),
                              );
                            },
                          ),
                        ),
                        Positioned(
                          top: 3,
                          right: 3,
                          child: GestureDetector(
                            onTap: () => controller.removePhoto(index),
                            child: Container(
                              padding: const EdgeInsets.all(3),
                              decoration: const BoxDecoration(
                                color: Colors.black54,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.close_rounded, color: Colors.white, size: 14),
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
        ],
      ),
    );
  }

  Future<void> _pickPhoto(IncidentFormController controller) async {
    final picker = ImagePicker();
    final accent = AppTheme.accent(context);

    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius))),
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка выбора фото: $e')),
        );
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
        ? mapData.boilerHouses.where((b) => b.id == state.boilerHouseId).firstOrNull
        : null;
    final totalBoilers = selectedBh?.totalBoilersCount ?? 0;

    if (totalBoilers == 0) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionTitle('Состояние котлов'),
        _buildContainer(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Чипы котлов ──
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: List.generate(totalBoilers, (index) {
                    final boilerNumber = index + 1;
                    final isInactive = state.inactiveBoilers.contains(boilerNumber);
                    final chipColor = isInactive ? AppTheme.red(context) : AppTheme.green(context);
                    return GestureDetector(
                      onTap: () => controller.toggleBoiler(boilerNumber, totalBoilers: totalBoilers),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeInOut,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          color: chipColor.withAlpha(Theme.of(context).brightness == Brightness.dark ? 45 : 26),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: chipColor.withAlpha(160),
                            width: 1.2,
                          ),
                        ),
                        child: Text(
                          'Котёл $boilerNumber',
                          style: TextStyle(
                            color: chipColor,
                            fontSize: 13,
                            fontWeight: isInactive ? FontWeight.w700 : FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ),

              _buildDivider(),

              // ── Тумблер «Услуги поступают» (инверсный) ──
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: [
                    IosSquircleIcon(
                      icon: state.supplyFullyStopped
                          ? Icons.cancel_outlined
                          : Icons.check_circle_outline_rounded,
                      color: state.supplyFullyStopped ? AppTheme.red(context) : AppTheme.green(context),
                      size: 28,
                    ),
                    const SizedBox(width: 12),
                    Text(
                      'Услуги поступают',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15, fontWeight: FontWeight.w500),
                    ),
                    const Spacer(),
                    Switch.adaptive(
                      value: !state.supplyFullyStopped,
                      onChanged: (state.inactiveBoilers.length >= totalBoilers && totalBoilers > 0)
                          ? null
                          : (value) => controller.updateSupplyFullyStopped(!value, totalBoilers: totalBoilers),
                    ),
                  ],
                ),
              ),

              // ── Статус-индикатор ──
              _buildBoilerStatusBanner(state, totalBoilers),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBoilerStatusBanner(IncidentFormState state, int totalBoilers) {
    if (totalBoilers == 0) return const SizedBox.shrink();

    final Color toneColor;
    final IconData statusIcon;
    final String statusText;
    final String subText;

    if (state.supplyFullyStopped) {
      toneColor = AppTheme.red(context);
      statusIcon = Icons.error_rounded;
      statusText = 'Полная остановка';
      subText = 'Подача полностью прекращена';
    } else if (state.inactiveBoilers.isEmpty) {
      toneColor = AppTheme.green(context);
      statusIcon = Icons.check_circle_rounded;
      statusText = 'Все котлы работают';
      subText = 'Подача в штатном режиме';
    } else if (state.inactiveBoilers.length >= totalBoilers) {
      toneColor = AppTheme.red(context);
      statusIcon = Icons.error_rounded;
      statusText = 'Полная остановка';
      subText = 'Все $totalBoilers котлов не работают';
    } else {
      toneColor = AppTheme.orange(context);
      statusIcon = Icons.warning_amber_rounded;
      statusText = 'Частичная остановка';
      subText = '${state.inactiveBoilers.length} из $totalBoilers котлов не работает';
    }

    return IosGlassCard(
      tintColor: toneColor,
      borderRadius: 14,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          IosSquircleIcon(icon: statusIcon, color: toneColor, size: 28),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(statusText, style: TextStyle(color: toneColor, fontWeight: FontWeight.w700, fontSize: 13)),
                Text(subText, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(165), fontSize: 11.5)),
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

  void _showHouseSelector(
    BuildContext context,
    WidgetRef ref,
    IncidentFormState state,
    IncidentFormController controller,
  ) {
    final mapData = ref.read(mapDataProvider);
    final relevantHouses = mapData.locations
        .where((loc) => loc.boilerHouseId == state.boilerHouseId)
        .toList();

    if (relevantHouses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Нет домов привязанных к этой котельной')),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (context) {
        return Consumer(
          builder: (context, modalRef, child) {
            final modalState = modalRef.watch(incidentFormControllerProvider(null));
            final allSelected = relevantHouses.every((h) => modalState.affectedHouseIds.contains(h.id));
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.7,
              builder: (context, scrollController) {
                return Column(
                  children: [
                    IosSheetHeader(
                      title: 'Затронутые дома',
                      subtitle: 'Выбрано ${modalState.affectedHouseIds.length} из ${relevantHouses.length}',
                      icon: Icons.apartment_rounded,
                      iconColor: AppTheme.accent(context),
                      actions: [
                        TextButton(
                          onPressed: () {
                            controller.toggleAllHouses(
                              relevantHouses.map((h) => h.id).toList(),
                            );
                          },
                          child: Text(allSelected ? 'Снять все' : 'Выбрать все'),
                        ),
                      ],
                    ),
                    Expanded(
                      child: ListView.builder(
                        controller: scrollController,
                        itemCount: relevantHouses.length,
                        itemBuilder: (context, index) {
                          final house = relevantHouses[index];
                          final isSelected = modalState.affectedHouseIds.contains(house.id);
                          return SwitchListTile.adaptive(
                            title: Text(
                              house.name,
                              style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
                            ),
                            value: isSelected,
                            onChanged: (_) => controller.toggleHouse(house.id),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }
}
