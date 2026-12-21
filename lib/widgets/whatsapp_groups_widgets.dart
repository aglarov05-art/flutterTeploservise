import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/permission_key.dart';
import '../models/whatsapp_broadcast_models.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../services/whatsapp_broadcast_service.dart';
import '../utils/app_theme.dart';
import '../utils/pulse_ai.dart';
import '../utils/realtime_screen_mixin.dart';
import 'ios_ui.dart';
import '../widgets/house_selection_dialog.dart';

const Color _kGroupWaGreen = Color(0xFF25D366);
const Color _kGroupWaDarkGreen = Color(0xFF128C7E);
final _groupPulseTime = DateFormat('dd.MM HH:mm');

/// Null cancels the change. False explicitly saves monitoring without Pulse.
Future<bool?> confirmWhatsappGroupPulse(
  BuildContext context,
  String subject, {
  bool startingMonitoring = false,
}) {
  final notice = startingMonitoring
      ? 'Автоответы начнут работать, когда бот включён и доступен Pulse AI. '
          'Если выбрать «Только мониторинг», ответы Pulse AI останутся выключенными '
          'и после восстановления сервиса.\n\n'
      : '';
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(startingMonitoring
          ? 'Включить мониторинг и Pulse AI?'
          : 'Включить Pulse AI для группы?'),
      content: Text(
        'Группа «$subject». $notice'
        'На @упоминание бота или прямой вопрос бот отвечает '
        'сразу. Для остальных вопросов бот автоматически публикует один общий '
        'ответ раз в час.\n\n'
        'Pulse AI передаёт во внешний сервис сообщения с условными номерами, без имён и телефонов. '
        'Маскировка может пропустить личные данные. Сервер заменяет номера на '
        '@упоминания в WhatsApp. Участники группы могут увидеть телефоны друг '
        'друга. Строки с неподтверждённым адресатом или небезопасным ответом '
        'пропускаются.\n\n'
        'Публикация автоматическая, без проверки сотрудником. ИИ может ошибаться. '
        'Модерация, инциденты и срочные обращения идут отдельно.\n\n'
        'Нужно разрешение на передачу переписки во внешний сервис и автопубликацию.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        if (startingMonitoring)
          TextButton(
            key: const Key('wa_group_monitor_only'),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Только мониторинг'),
          ),
        FilledButton(
          key: const Key('wa_group_pulse_confirm'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Разрешение получено'),
        ),
      ],
    ),
  );
}

/// One server snapshot for the group row, saved settings and activity log.
class WhatsappGroupPulseStatus extends StatelessWidget {
  final WhatsappGroupChatItem group;

  const WhatsappGroupPulseStatus({super.key, required this.group});

  @override
  Widget build(BuildContext context) {
    final g = group;
    if (g.pulseHourlyEnabled == null && g.pulseHourlyStatus == null) {
      return const SizedBox.shrink();
    }
    final cs = Theme.of(context).colorScheme;
    final error = g.pulseHourlyError ?? '';
    final explanation = g.pulseHourlyStatusText ?? '';
    final status = g.pulseHourlyStatus ?? switch (g) {
      WhatsappGroupChatItem(monitoringEnabled: false) => 'monitoring_off',
      WhatsappGroupChatItem(pulseHourlyEnabled: true) =>
        error.isEmpty ? 'enabled' : 'failed',
      WhatsappGroupChatItem(pulseHourlyAutomatic: true) => 'browser_off',
      _ => 'off',
    };
    final disabled = status == 'off' || status == 'monitoring_off';
    final label = switch (status) {
      'monitoring_off' => 'Мониторинг выключен',
      'off' => 'Выключен',
      'worker_off' => 'Служба ответов остановлена',
      'dry_run' => 'Тестовый режим без отправки',
      'bot_paused' => 'Бот на паузе',
      'no_access' => 'Нет прав',
      'browser_off' when g.pulseHourlyWaiting => 'ожидает Pulse AI',
      'browser_off' => 'Недоступен',
      'collecting' => 'Работает · сбор сообщений за час',
      'due' => 'Час завершён, ожидается обработка',
      'processing' => 'Подготовка ответа',
      'queued' => 'Ответ в очереди на отправку',
      'sending' => 'Отправка ответа',
      'failed' => 'Последняя ошибка',
      'sent' => 'Ответ отправлен в группу',
      'empty' => 'Работает · за час нет новых вопросов',
      'enabled' => 'Включён',
      _ => 'Статус неизвестен',
    };
    final color = switch (status) {
      'worker_off' || 'no_access' || 'browser_off' || 'failed' => cs.error,
      'dry_run' || 'bot_paused' => AppTheme.orange(context),
      'sent' => AppTheme.green(context),
      _ => disabled ? cs.onSurfaceVariant : cs.primary,
    };
    final next = g.pulseHourlyNextAt?.toLocal();
    final last = g.pulseHourlyLastAt?.toLocal();
    final count = g.pulseHourlyPendingCount;
    final details = [
      if (g.pulseHourlyAutomatic == true)
        'Для автоответов нужны мониторинг, работающий бот и доступ к Pulse AI.'
      else if (g.pulseHourlyAutomatic == false && g.pulseHourlyEnabled == false)
        'Выключено вручную. Автоматически не включится.',
      if (explanation.isNotEmpty) explanation,
      if (!disabled && error.isNotEmpty && !explanation.contains(error)) error,
      if (!disabled && count != null && count >= 0) 'Ожидают обработки: $count',
      if (!disabled && next != null)
        '${status == 'due' || status == 'processing' ? 'Граница часа' : 'Следующая проверка'}: ${_groupPulseTime.format(next)}',
      if (last != null) 'Последний ответ подготовлен ${_groupPulseTime.format(last)}',
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            g.pulseHourlyWaiting ? 'Авто · $label' : 'Pulse AI · $label',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: color),
          ),
          for (final detail in details)
            Text(detail, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
        ],
      ),
    );
  }
}

class WhatsappGroupDecisions extends StatelessWidget {
  final List<WhatsappGroupDecision> decisions;

  const WhatsappGroupDecisions({super.key, required this.decisions});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 16),
        Text(
          decisions.isEmpty ? 'Решений бота пока нет' : 'Последние решения бота',
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
        ),
        for (final decision in decisions) ...[
          const SizedBox(height: 5),
          _entry(context, decision, cs),
        ],
      ],
    );
  }

  Widget _entry(BuildContext context, WhatsappGroupDecision decision, ColorScheme cs) {
    final (label, color) = switch (decision.outcome) {
      'replied' => ('Ответил', AppTheme.green(context)),
      'skipped' => ('Пропустил', AppTheme.orange(context)),
      'pending' => ('В работе', cs.primary),
      'failed' => ('Ошибка', cs.error),
      _ => ('Статус неизвестен', cs.onSurfaceVariant),
    };
    final at = decision.at?.toLocal();
    return Text.rich(
      TextSpan(children: [
        if (at != null) TextSpan(text: '${_groupPulseTime.format(at)}  '),
        TextSpan(
          text: label,
          style: TextStyle(fontWeight: FontWeight.w700, color: color),
        ),
        if (decision.reason.isNotEmpty) TextSpan(text: ' — ${decision.reason}'),
      ]),
      style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
    );
  }
}

/// Шторка детальных настроек группового чата WhatsApp (24/7 мониторинг,
/// автосоздание инцидентов ЖКХ, привязка к дому и правила антиспама).
class WhatsappGroupSettingsSheet extends ConsumerStatefulWidget {
  final WhatsappGroupChatItem group;
  final List<Map<String, dynamic>> locations;
  final String defaultRulesText;

  const WhatsappGroupSettingsSheet({
    super.key,
    required this.group,
    required this.locations,
    required this.defaultRulesText,
  });

  @override
  ConsumerState<WhatsappGroupSettingsSheet> createState() =>
      _WhatsappGroupSettingsSheetState();
}

class _WhatsappGroupSettingsSheetState
    extends ConsumerState<WhatsappGroupSettingsSheet> {
  final _sessionGeneration = TenantService.sessionGeneration;
  late bool _monitoringEnabled;
  bool? _pulseChoice;
  bool get _pulseHourlyEnabled =>
      _monitoringEnabled && (_pulseChoice ?? widget.group.pulseHourlyEnabled ?? false);
  bool get _pulseAutomatic => _pulseChoice == null && widget.group.pulseHourlyAutomatic == true;
  late bool _autoCreateIncidents;
  late bool _spamModerationEnabled;
  int? _savedLocationId;
  String? _savedLocationName;
  late final TextEditingController _rulesCtrl;
  late final TextEditingController _cooldownCtrl;
  late final TextEditingController _timeoutCtrl;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final g = widget.group;
    _monitoringEnabled = g.monitoringEnabled;
    _autoCreateIncidents = g.autoCreateIncidents;
    _spamModerationEnabled = g.spamModerationEnabled;
    _savedLocationId = g.savedLocationId;
    _savedLocationName = g.savedLocationName;
    _rulesCtrl = TextEditingController(
      text: g.groupRulesText.isNotEmpty
          ? g.groupRulesText
          : widget.defaultRulesText,
    );
    _cooldownCtrl = TextEditingController(
      text: g.spamCooldownMinutes.toString(),
    );
    _timeoutCtrl = TextEditingController(
      text: g.autoCreateTimeoutMinutes.toString(),
    );
  }

  @override
  void dispose() {
    _rulesCtrl.dispose();
    _cooldownCtrl.dispose();
    _timeoutCtrl.dispose();
    super.dispose();
  }

  Future<void> _changeMonitoring(bool enabled) async {
    if (_saving) return;
    final g = widget.group;
    if (enabled && g.pulseHourlyAutomatic != null &&
        (_pulseChoice ?? (g.pulseHourlyAutomatic == true || g.pulseHourlyEnabled == true))) {
      final choice = await confirmWhatsappGroupPulse(
        context,
        g.subject,
        startingMonitoring: true,
      );
      if (!mounted || choice == null) return;
      if (!choice) _pulseChoice = false;
    }
    setState(() {
      _monitoringEnabled = enabled;
      if (!enabled) {
        if (g.pulseHourlyAutomatic == null) {
          _pulseChoice = false;
        } else if (_pulseChoice == true) {
          _pulseChoice = null;
        }
      }
    });
  }

  Future<void> _changePulseHourly(bool enabled) async {
    if (_saving || !_monitoringEnabled) return;
    if (enabled) {
      final confirmed = await confirmWhatsappGroupPulse(context, widget.group.subject);
      if (!mounted || confirmed != true || !_monitoringEnabled) return;
    }
    setState(() => _pulseChoice = enabled);
  }

  Future<void> _save() async {
    if (_saving) return;
    final rights = ref.read(permissionStateProvider);
    if (_sessionGeneration != TenantService.sessionGeneration ||
        !rights.hasPermission(PermissionKey.announcementRead) ||
        !rights.hasPermission(PermissionKey.announcementCreate)) {
      setState(() => _error = 'Доступ изменился. Откройте настройки заново.');
      return;
    }
    final cooldown = int.tryParse(_cooldownCtrl.text.trim()) ?? 10;
    final timeout = int.tryParse(_timeoutCtrl.text.trim()) ?? 15;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await ref
          .read(whatsappBroadcastServiceProvider)
          .updateGroupSettings(
            widget.group.id,
            ifUnmodifiedSince: widget.group.updatedAt,
            monitoringEnabled: _monitoringEnabled,
            pulseHourlyEnabled: widget.group.pulseHourlyChange(_pulseChoice),
            autoCreateIncidents: _autoCreateIncidents,
            spamModerationEnabled: _spamModerationEnabled,
            groupRulesText: _rulesCtrl.text.trim(),
            updateGroupRulesText: true,
            spamCooldownMinutes: cooldown.clamp(1, 1440),
            autoCreateTimeoutMinutes: timeout.clamp(3, 180),
            savedLocationId: _savedLocationId,
            updateSavedLocationId: true,
          );
      if (!mounted) return;
      Navigator.of(context).pop(updated);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Не удалось сохранить настройки: ${pulseAiMessage(e.toString())}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    final uniqueLocations = <Map<String, dynamic>>[];
    final locationIds = <int>{};
    for (final loc in widget.locations) {
      final rawId = loc['id'];
      final id = rawId is int ? rawId : int.tryParse('$rawId');
      if (id != null && locationIds.add(id)) {
        uniqueLocations.add({'id': id, 'name': loc['name'] ?? 'Дом #$id'});
      }
    }
    final safeLocationId =
        (_savedLocationId != null && locationIds.contains(_savedLocationId))
            ? _savedLocationId
            : null;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.88,
          ),
          decoration: BoxDecoration(
            color: cs.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: cs.onSurface.withAlpha(45),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 10, 8),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: _kGroupWaGreen.withAlpha(28),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.groups_rounded,
                        color: _kGroupWaDarkGreen,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.group.subject,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            'Участников: ${widget.group.participantsCount} · ${widget.group.groupJid}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: cs.onSurface.withAlpha(140),
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.group.announceOnly) ...[
                        Container(
                          key: const Key('wa_group_sheet_announce_warning'),
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppTheme.orange(context).withAlpha(24),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: AppTheme.orange(context).withAlpha(95),
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.admin_panel_settings_outlined,
                                size: 18,
                                color: AppTheme.orange(context),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'В этой группе писать могут только администраторы. Назначьте номер бота администратором группы, иначе он не сможет отвечать и напоминать правила.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: AppTheme.orange(context),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      if (_error != null) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppTheme.red(context).withAlpha(22),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            _error!,
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.red(context),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      IosGlassCard(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        child: Column(
                          children: [
                            SwitchListTile.adaptive(
                              key: const Key('wa_group_sheet_monitoring_switch'),
                              contentPadding: EdgeInsets.zero,
                              activeTrackColor: _kGroupWaGreen,
                              title: const Text(
                                'Мониторинг группы 24/7',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                widget.group.pulseHourlyEnabled == null
                                    ? 'Бот круглосуточно читает сообщения в этой группе'
                                    : 'Нужен для ответов бота, обработки жалоб и антиспама.',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              value: _monitoringEnabled,
                              onChanged: _saving ? null : _changeMonitoring,
                            ),
                            if (widget.group.pulseHourlyEnabled != null) ...[
                              const Divider(height: 1),
                              SwitchListTile.adaptive(
                                key: const Key('wa_group_sheet_pulse_switch'),
                                contentPadding: EdgeInsets.zero,
                                activeTrackColor: _kGroupWaGreen,
                                title: const Text(
                                  'Pulse AI в группах',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  !_monitoringEnabled
                                      ? 'Сначала включите мониторинг группы 24/7.'
                                      : _pulseAutomatic
                                          ? 'Автоматически, когда бот включён и доступен Pulse AI.'
                                          : 'Настройка действует только для этой группы.',
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                                value: _pulseHourlyEnabled,
                                onChanged: _monitoringEnabled && !_saving
                                    ? _changePulseHourly
                                    : null,
                              ),
                              if (_monitoringEnabled && _pulseAutomatic && !_pulseHourlyEnabled)
                                TextButton(
                                  onPressed: _saving ? null : () => _changePulseHourly(false),
                                  child: const Text('Отключить автозапуск Pulse AI'),
                                )
                              else if (_monitoringEnabled && widget.group.pulseHourlyStatus != null)
                                Text(
                                  _pulseHourlyEnabled
                                      ? 'Упомяните бота через @ или напишите «Пульс, …». На прямые вопросы бот отвечает сразу. Для остальных раз в час публикует один ответ с @упоминаниями.'
                                      : 'Если бот включён, на @упоминание или прямой вопрос сразу ответит встроенный бот. Для общего ответа раз в час включите Pulse AI.',
                                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                                ),
                              if (_monitoringEnabled == widget.group.monitoringEnabled &&
                                  widget.group.pulseHourlyChange(_pulseChoice) == null)
                                WhatsappGroupPulseStatus(group: widget.group)
                              else
                                const Text(
                                  'Изменения вступят в силу после сохранения.',
                                  style: TextStyle(fontSize: 11.5),
                                ),
                            ],
                            const Divider(height: 1),
                            SwitchListTile.adaptive(
                              key: const Key('wa_group_sheet_incidents_switch'),
                              contentPadding: EdgeInsets.zero,
                              activeTrackColor: _kGroupWaGreen,
                              title: const Text(
                                'Автосоздание инцидентов ЖКХ',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: const Text(
                                'Сначала уточняет детали у жильца в чате, затем оформляет инцидент с заголовком, датой и выдержками',
                                style: TextStyle(fontSize: 11.5),
                              ),
                              value: _autoCreateIncidents,
                              onChanged: (v) =>
                                  setState(() => _autoCreateIncidents = v),
                            ),
                            const Divider(height: 1),
                            SwitchListTile.adaptive(
                              key: const Key('wa_group_sheet_spam_switch'),
                              contentPadding: EdgeInsets.zero,
                              activeTrackColor: _kGroupWaGreen,
                              title: const Text(
                                'Антиспам и правила группы',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: const Text(
                                'При рекламе, продажах и сторонних ссылках вежливо напоминает правила',
                                style: TextStyle(fontSize: 11.5),
                              ),
                              value: _spamModerationEnabled,
                              onChanged: (v) =>
                                  setState(() => _spamModerationEnabled = v),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Привязанный дом (для автоинцидентов)',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurface.withAlpha(180),
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (widget.locations.length >= houseMenuLimit)
                        HousePickerButton(
                          label: _savedLocationId == null
                              ? 'Не привязан'
                              : _savedLocationName ?? 'Дом №$_savedLocationId',
                          onSelected: (house) => setState(() {
                            _savedLocationId = house.id;
                            _savedLocationName = house.name;
                          }),
                          onClear: _savedLocationId == null ? null : () => setState(() {
                            _savedLocationId = null;
                            _savedLocationName = null;
                          }),
                        )
                      else
                        DropdownButtonFormField<int?>(
                        key: const Key('wa_group_sheet_location_dropdown'),
                        initialValue: safeLocationId,
                        isExpanded: true,
                        decoration: InputDecoration(
                          isDense: true,
                          filled: true,
                          fillColor: cs.surfaceContainerHighest
                              .withAlpha(isDark ? 95 : 130),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                        items: [
                          const DropdownMenuItem<int?>(
                            value: null,
                            child: Text(
                              'Не привязан (определять дом из сообщения / Л/С)',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          for (final loc in uniqueLocations)
                            DropdownMenuItem<int?>(
                              value: loc['id'] as int,
                              child: Text(
                                loc['name'].toString(),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (val) =>
                            setState(() => _savedLocationId = val),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Пауза правил (мин)',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: cs.onSurface.withAlpha(180),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                TextField(
                                  controller: _cooldownCtrl,
                                  keyboardType: TextInputType.number,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    filled: true,
                                    fillColor: cs.surfaceContainerHighest
                                        .withAlpha(isDark ? 95 : 130),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      borderSide: BorderSide.none,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Таймаут уточнения (мин)',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: cs.onSurface.withAlpha(180),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                TextField(
                                  controller: _timeoutCtrl,
                                  keyboardType: TextInputType.number,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    filled: true,
                                    fillColor: cs.surfaceContainerHighest
                                        .withAlpha(isDark ? 95 : 130),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      borderSide: BorderSide.none,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Текст правил группы (при спаме / продажах)',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurface.withAlpha(180),
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        key: const Key('wa_group_sheet_rules_input'),
                        controller: _rulesCtrl,
                        maxLines: 4,
                        minLines: 3,
                        decoration: InputDecoration(
                          hintText: 'Введите вежливый текст правил группы...',
                          filled: true,
                          fillColor: cs.surfaceContainerHighest
                              .withAlpha(isDark ? 95 : 130),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          key: const Key('wa_group_save_settings_btn'),
                          onPressed: _saving ? null : _save,
                          icon: _saving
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
                            _saving ? 'Сохранение...' : 'Сохранить настройки',
                          ),
                          style: FilledButton.styleFrom(
                            backgroundColor: _kGroupWaDarkGreen,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Шторка 24/7 журнала группового чата: активные диалоги уточнения,
/// созданные инциденты, распознанный спам и ручная отправка в группу.
class WhatsappGroupActivitySheet extends ConsumerStatefulWidget {
  final WhatsappGroupChatItem group;
  final bool canSend;

  const WhatsappGroupActivitySheet({
    super.key,
    required this.group,
    required this.canSend,
  });

  @override
  ConsumerState<WhatsappGroupActivitySheet> createState() =>
      _WhatsappGroupActivitySheetState();
}

class _WhatsappGroupActivitySheetState
    extends ConsumerState<WhatsappGroupActivitySheet>
    with RealtimeScreenMixin<WhatsappGroupActivitySheet> {
  int _version = 0;
  WhatsappGroupActivity? _activity;
  bool _loading = true;
  String? _error;
  bool _sending = false;
  final TextEditingController _msgCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    subscribeRealtime(const {'whatsapp_group'}, readsFromServer: true, onEvents: (_) => _load());
    _load();
  }

  @override
  void dispose() {
    _msgCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final version = ++_version;
    setState(() {
      _loading = _activity == null;
      _error = null;
    });
    try {
      final act = await ref
          .read(whatsappBroadcastServiceProvider)
          .getGroupActivity(widget.group.id);
      if (!mounted || version != _version) return;
      setState(() {
        _activity = act;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || version != _version) return;
      setState(() {
        _loading = false;
        _error = 'Не удалось загрузить журнал группы: $e';
      });
    }
  }

  Future<void> _send() async {
    final txt = _msgCtrl.text.trim();
    if (txt.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await ref
          .read(whatsappBroadcastServiceProvider)
          .sendGroupMessage(widget.group.id, txt);
      if (!mounted) return;
      _msgCtrl.clear();
      setState(() => _sending = false);
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка отправки в группу: $e'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  (String, Color) _classificationBadge(BuildContext context, String cls) {
    return switch (cls) {
      'jkh_complaint' => ('Жалоба ЖКХ', AppTheme.red(context)),
      'complaint_detail' => ('Уточнение жильца', AppTheme.orange(context)),
      'clarification_ask' => ('Вопрос бота', _kGroupWaDarkGreen),
      'incident_created' => ('Инцидент создан', AppTheme.green(context)),
      'spam' => ('Спам / реклама', Colors.purple),
      'rules_warning' => ('Правила группы', AppTheme.orange(context)),
      'pulse_pending' => ('Ожидает ответа за час', AppTheme.orange(context)),
      'pulse_included' => ('Учтено в ответе за час', _kGroupWaDarkGreen),
      'pulse_skipped' => ('Пропущено Pulse AI', AppTheme.orange(context)),
      'pulse_hourly' => ('Pulse AI за час', _kGroupWaDarkGreen),
      'pulse_direct' => ('Прямой вопрос в работе', AppTheme.orange(context)),
      'pulse_direct_done' => ('Прямой вопрос обработан', _kGroupWaDarkGreen),
      'pulse_direct_reply' => ('Прямой ответ Pulse AI', _kGroupWaDarkGreen),
      'pulse_direct_local' => ('Ответ встроенного бота', _kGroupWaDarkGreen),
      'info_who_are_you' => ('О боте / УК', _kGroupWaDarkGreen),
      'info_office_contacts' => ('Контакты УК', _kGroupWaDarkGreen),
      'info_payment' => ('Оплата / реквизиты', _kGroupWaDarkGreen),
      'info_meters' => ('Показания ПУ', _kGroupWaDarkGreen),
      'info_incident_status' => ('Статус аварии', AppTheme.orange(context)),
      'cancelled' => ('Решено / отбой', Colors.grey),
      _ => ('Чат', Theme.of(context).colorScheme.onSurface.withAlpha(130)),
    };
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final act = _activity;
    final sessions = act?.sessions ?? const <WhatsappGroupSessionItem>[];
    final messages = act?.messages ?? const <WhatsappGroupMessageItem>[];

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: Container(
          height: MediaQuery.of(context).size.height * 0.85,
          decoration: BoxDecoration(
            color: cs.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: cs.onSurface.withAlpha(45),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.group.subject,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            'Журнал 24/7 · Инцидентов: ${act?.group.incidentsCreatedCount ?? widget.group.incidentsCreatedCount} · Антиспам: ${act?.group.spamWarningsCount ?? widget.group.spamWarningsCount}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.onSurface.withAlpha(145),
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Обновить',
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(20),
                              child: Text(_error!, textAlign: TextAlign.center),
                            ),
                          )
                        : ListView(
                            padding: const EdgeInsets.all(14),
                            children: [
                              WhatsappGroupPulseStatus(
                                group: act?.group.pulseHourlyStatus != null
                                    ? act!.group
                                    : widget.group,
                              ),
                              if (sessions.isNotEmpty) ...[
                                Text(
                                  'Обращения ЖКХ и инциденты (${sessions.length})',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                for (final s in sessions.take(10))
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 6),
                                    child: IosGlassCard(
                                      padding: const EdgeInsets.all(10),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  s.extractedSummary ??
                                                      s.categoryLabel,
                                                  style: const TextStyle(
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 3,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: (s.status == 'created'
                                                          ? AppTheme.green(
                                                              context)
                                                          : s.status ==
                                                                  'gathering'
                                                              ? AppTheme.orange(
                                                                  context)
                                                              : Colors.grey)
                                                      .withAlpha(28),
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                ),
                                                child: Text(
                                                  s.incidentId != null
                                                      ? 'Инцидент #${s.incidentId}'
                                                      : (s.status == 'gathering'
                                                          ? 'Уточняет детали'
                                                          : s.status),
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w700,
                                                    color: s.status == 'created'
                                                        ? AppTheme.green(
                                                            context)
                                                        : s.status ==
                                                                'gathering'
                                                            ? AppTheme.orange(
                                                                context)
                                                            : Colors.grey,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            [
                                              if (s.senderName != null &&
                                                  s.senderName!.isNotEmpty)
                                                s.senderName!,
                                              if (s.senderPhoneDisplay != null)
                                                s.senderPhoneDisplay!,
                                              s.categoryLabel,
                                              s.severityLabel,
                                            ].join(' · '),
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color:
                                                  cs.onSurface.withAlpha(155),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                const SizedBox(height: 10),
                              ],
                              Text(
                                'Лента сообщений (${messages.length})',
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 6),
                              if (messages.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 24,
                                  ),
                                  child: Text(
                                    'Сообщений пока нет. Когда включён мониторинг 24/7, бот автоматически записывает и анализирует переписку.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: cs.onSurface.withAlpha(140),
                                    ),
                                  ),
                                )
                              else
                                for (final m in messages)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 6),
                                    child: _buildMessageBubble(context, m),
                                  ),
                            ],
                          ),
              ),
              if (widget.canSend) ...[
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _msgCtrl,
                          minLines: 1,
                          maxLines: 3,
                          decoration: InputDecoration(
                            hintText: 'Написать в группу от имени УК...',
                            isDense: true,
                            filled: true,
                            fillColor: cs.surfaceContainerHighest.withAlpha(115),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        onPressed: _sending ? null : _send,
                        style: IconButton.styleFrom(
                          backgroundColor: _kGroupWaDarkGreen,
                          foregroundColor: Colors.white,
                        ),
                        icon: _sending
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.send_rounded, size: 18),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _formatMsgTime(String? iso) {
    if (iso == null || iso.isEmpty) return '';
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.hour)}:${two(dt.minute)} · ${two(dt.day)}.${two(dt.month)}';
  }

  // The server already resolved the recipients. Preserve the exact reply and
  // only emphasize its line prefixes, never infer mentions from resident text.
  static final _mention = RegExp(r'^@[1-9][0-9]{9,14}(?= — )', multiLine: true);

  Text _pulseReply(String text, Color color) {
    final spans = <TextSpan>[];
    var offset = 0;
    for (final match in _mention.allMatches(text)) {
      if (offset < match.start) {
        spans.add(TextSpan(text: text.substring(offset, match.start)));
      }
      spans.add(TextSpan(
        text: match.group(0),
        style: TextStyle(color: color, fontWeight: FontWeight.w700),
      ));
      offset = match.end;
    }
    spans.add(TextSpan(text: text.substring(offset)));
    return Text.rich(
      TextSpan(children: spans),
      style: const TextStyle(fontSize: 12.5),
    );
  }

  Widget _buildMessageBubble(BuildContext context, WhatsappGroupMessageItem m) {
    final cs = Theme.of(context).colorScheme;
    final (badgeLabel, badgeColor) =
        _classificationBadge(context, m.classification);
    final isFailed = m.isOutgoing && m.deliveryStatus == 'failed';
    final pulseReply = m.isOutgoing && m.isBot &&
        const {'pulse_hourly', 'pulse_direct_reply', 'pulse_direct_local'}.contains(m.classification);
    final delivery = switch (m.deliveryStatus) {
      'queued' => 'В очереди на отправку',
      'sending' => 'Отправляется…',
      'sent' when pulseReply => 'Отправлено в группу',
      'superseded' => 'Отправка отменена',
      _ when pulseReply => 'Отправка не подтверждена',
      _ => null,
    };
    final cancelled = m.deliveryStatus == 'superseded';
    final timeStr = _formatMsgTime(m.createdAt);
    final author = m.isBot
        ? 'Бот УК'
        : (m.senderType == 'operator'
            ? 'Оператор'
            : [
                if (m.senderName != null && m.senderName!.isNotEmpty)
                  m.senderName!,
                if (m.senderPhoneDisplay != null) m.senderPhoneDisplay!,
              ].join(' · '));

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isFailed
            ? AppTheme.red(context).withAlpha(18)
            : (m.isOutgoing
                ? _kGroupWaGreen.withAlpha(20)
                : cs.surfaceContainerHighest.withAlpha(80)),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isFailed
              ? AppTheme.red(context).withAlpha(110)
              : (m.isOutgoing
                  ? _kGroupWaDarkGreen.withAlpha(55)
                  : cs.outline.withAlpha(35)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 4,
            children: [
              Text(
                author.isNotEmpty ? author : 'Участник',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: isFailed
                      ? AppTheme.red(context)
                      : (m.isOutgoing ? _kGroupWaDarkGreen : cs.onSurface),
                ),
              ),
              if (timeStr.isNotEmpty)
                Text(
                  timeStr,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: cs.onSurface.withAlpha(135),
                  ),
                ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeColor.withAlpha(24),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  m.incidentId != null && m.classification == 'incident_created'
                      ? 'Инцидент #${m.incidentId}'
                      : badgeLabel,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: badgeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (pulseReply)
            _pulseReply(m.text, cs.primary)
          else
            Text(m.text, style: const TextStyle(fontSize: 12.5)),
          if (m.isOutgoing && !isFailed && delivery != null) ...[
            const SizedBox(height: 4),
            Text(
              delivery,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: cancelled ? AppTheme.orange(context) : cs.onSurfaceVariant,
              ),
            ),
            if (cancelled && m.errorMessage?.trim().isNotEmpty == true)
              Text(m.errorMessage!, style: const TextStyle(fontSize: 11)),
          ],
          if (isFailed) ...[
            const SizedBox(height: 6),
            Container(
              key: Key('wa_group_msg_failed_${m.id}'),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: AppTheme.red(context).withAlpha(22),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                (m.errorMessage != null && m.errorMessage!.trim().isNotEmpty)
                    ? 'Не отправлено: ${m.errorMessage}'
                    : 'Ошибка доставки в группу',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.red(context),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
