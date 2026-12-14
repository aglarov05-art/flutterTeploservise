import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/whatsapp_broadcast_models.dart';
import '../services/whatsapp_broadcast_service.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import 'ios_ui.dart';

const Color _kGroupWaGreen = Color(0xFF25D366);
const Color _kGroupWaDarkGreen = Color(0xFF128C7E);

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
  late bool _monitoringEnabled;
  late bool _autoCreateIncidents;
  late bool _spamModerationEnabled;
  int? _savedLocationId;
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

  Future<void> _save() async {
    if (_saving) return;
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
        _error = 'Не удалось сохранить настройки: $e';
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
                              subtitle: const Text(
                                'Бот круглосуточно читает сообщения в этой группе',
                                style: TextStyle(fontSize: 11.5),
                              ),
                              value: _monitoringEnabled,
                              onChanged: (v) =>
                                  setState(() => _monitoringEnabled = v),
                            ),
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

  Widget _buildMessageBubble(BuildContext context, WhatsappGroupMessageItem m) {
    final cs = Theme.of(context).colorScheme;
    final (badgeLabel, badgeColor) =
        _classificationBadge(context, m.classification);
    final isFailed = m.isOutgoing && m.deliveryStatus == 'failed';
    final isPendingSend = m.isOutgoing &&
        (m.deliveryStatus == 'queued' || m.deliveryStatus == 'sending');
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
          Row(
            children: [
              Expanded(
                child: Text(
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
              ),
              if (timeStr.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  timeStr,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: cs.onSurface.withAlpha(135),
                  ),
                ),
              ],
              const SizedBox(width: 6),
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
          Text(m.text, style: const TextStyle(fontSize: 12.5)),
          if (isPendingSend) ...[
            const SizedBox(height: 4),
            Text(
              m.deliveryStatus == 'sending' ? 'Отправляется...' : 'В очереди...',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: cs.onSurface.withAlpha(140),
              ),
            ),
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
