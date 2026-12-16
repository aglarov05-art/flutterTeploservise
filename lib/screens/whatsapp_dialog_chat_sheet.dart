import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/whatsapp_broadcast_models.dart';
import '../providers/connectivity_provider.dart';
import '../services/whatsapp_drafts.dart';
import '../services/whatsapp_broadcast_service.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import '../services/realtime_transport.dart';
import '../utils/network_errors.dart';
import '../widgets/incident_ai_reply.dart';
import 'resident_dossier_screen.dart';

const Color _kDialogWaGreen = Color(0xFF25D366);
const Color _kDialogWaDarkGreen = Color(0xFF128C7E);

/// Модальный чат диалога WhatsApp (история сообщений жильца, бота и оператора + ручной ответ
/// + кнопка 1-клик «Подставить в Л/С» для извлечённого номера собственника).
class WhatsappDialogChatSheet extends ConsumerStatefulWidget {
  final WidgetRef ref;
  final int conversationId;
  final WhatsappDialogItem? initialDialog;
  final bool canCreate;
  final VoidCallback? onChanged;

  const WhatsappDialogChatSheet({
    super.key,
    required this.ref,
    required this.conversationId,
    this.initialDialog,
    required this.canCreate,
    this.onChanged,
  });

  @override
  ConsumerState<WhatsappDialogChatSheet> createState() =>
      _WhatsappDialogChatSheetState();
}

class _WhatsappDialogChatSheetState extends ConsumerState<WhatsappDialogChatSheet>
    with RealtimeScreenMixin<WhatsappDialogChatSheet> {
  bool _pendingUpdate = false;
  bool _opening = false;
  int _dialogRevision = 0;

  void _updated() {
    _pendingUpdate = true;
    _flushUpdates();
  }

  void _flushUpdates() {
    if (!_pendingUpdate || !mounted || _opening || _loading ||
        _sending || _busyAction || _silentRefreshing) {
      return;
    }
    _pendingUpdate = false;
    _refreshSilent();
  }

  final TextEditingController _replyCtrl = TextEditingController();
  int _replyRevision = 0;
  final ScrollController _scrollCtrl = ScrollController();

  WhatsappDialogItem? _dialog;
  bool _loading = true;
  bool _sending = false;
  bool _busyAction = false;
  bool _silentRefreshing = false;
  String? _error;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _dialog = widget.initialDialog;
    if (widget.canCreate) _restoreReplyDraft();
    _load();
    subscribeRealtime(
      const {'whatsapp_dialog', 'whatsapp_settings', 'account'},
      readsFromServer: true,
      onEvents: (_) => _updated(),
    );
    _pollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) {
        if (mounted && !ref.read(realtimeTransportProvider).replayActive) {
          _refreshSilent();
        }
      },
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _replyCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  String _dialogSignature(WhatsappDialogItem? d) {
    if (d == null) return '';
    // Pulse replaces the queued fallback in place without changing its id.
    final msgSig = d.messages
        .map((m) => '${m.id}:${m.deliveryStatus}:${m.intent}:${m.text.hashCode}:${m.errorMessage ?? ''}')
        .join(',');
    return '${d.state}|${d.botPaused}|${d.needsOperator}|${d.ownerPhoneApplied}|${d.extractedOwnerPhone ?? ''}|$msgSig';
  }

  WhatsappReplySource? _replySource(WhatsappDialogItem? dialog) {
    if (dialog == null || dialog.id != widget.conversationId || dialog.id <= 0) {
      return null;
    }
    WhatsappDialogMessage? latest;
    for (final message in dialog.messages) {
      if (message.isIncoming &&
          message.senderType == 'resident' &&
          message.deliveryStatus != 'superseded' &&
          message.id > (latest?.id ?? 0)) {
        latest = message;
      }
    }
    if (latest == null || latest.text.trim().isEmpty) return null;
    return (
      conversationId: dialog.id,
      messageId: latest.id,
      text: latest.text.trim(),
    );
  }

  Future<void> _refreshSilent() async {
    if (!mounted || _opening || _loading || _sending || _busyAction || _silentRefreshing) {
      return;
    }
    final revision = _dialogRevision;
    _silentRefreshing = true;
    try {
      final det = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .getDialogDetail(widget.conversationId);
      if (!mounted || revision != _dialogRevision) return;
      final prev = _dialog;
      if (_dialogSignature(prev) != _dialogSignature(det) ||
          _replySource(prev) != _replySource(det)) {
        final hasNewMessages = det.messages.length > (prev?.messages.length ?? 0);
        final nearBottom = !_scrollCtrl.hasClients ||
            (_scrollCtrl.position.maxScrollExtent - _scrollCtrl.position.pixels) <
                120;
        setState(() => _dialog = det);
        widget.onChanged?.call();
        if (hasNewMessages && nearBottom) {
          _scrollToBottom();
        }
      }
    } catch (_) {
      // Тихое фоновое обновление — не перекрываем чат баннером ошибки
    } finally {
      _silentRefreshing = false;
      _flushUpdates();
    }
  }

  Future<void> _load() async {
    final revision = ++_dialogRevision;
    _opening = true;
    setState(() {
      _loading = _dialog == null;
      _error = null;
    });
    try {
      final det = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .getDialogDetail(widget.conversationId);
      if (!mounted || revision != _dialogRevision) return;
      setState(() {
        _dialog = det;
        _loading = false;
      });
      widget.onChanged?.call();
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = humanizeError(e);
        _loading = false;
      });
    } finally {
      _opening = false;
      _flushUpdates();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _restoreReplyDraft() async {
    final owner = ref.read(whatsappDraftsProvider);
    if (owner == null) return;
    try {
      final draft = await owner.read(dialogId: widget.conversationId);
      if (mounted && ref.read(whatsappDraftsProvider) == owner &&
          draft != null && _replyCtrl.text.isEmpty) {
        _replyCtrl.text = draft.message;
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось открыть черновик ответа');
    }
  }

  Future<void> _saveReplyDraft() async {
    final owner = ref.read(whatsappDraftsProvider);
    if (owner == null || !widget.canCreate || _sending) return;
    try {
      await owner.save(_replyCtrl.text, dialogId: widget.conversationId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Ответ сохранён на устройстве без отправки')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Проверьте текст ответа и свободное место на устройстве')),
        );
      }
    }
  }

  Future<void> _sendReply() async {
    if (ref.read(isOfflineProvider)) return _saveReplyDraft();
    final revision = _replyRevision;
    final draft = _replyCtrl.text;
    final text = draft.trim();
    if (text.isEmpty || _sending) return;
    if (text.runes.length > 4000) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Сократите ответ до 4000 символов.')),
      );
      return;
    }
    ++_dialogRevision;
    if (_opening || _silentRefreshing) _pendingUpdate = true;
    setState(() => _sending = true);
    try {
      final updated = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .replyDialog(widget.conversationId, text);
      if (!mounted) return;
      final owner = ref.read(whatsappDraftsProvider);
      if (owner != null) {
        unawaited(owner.removeSent(text, dialogId: widget.conversationId).catchError((Object _) {}));
      }
      if (_replyRevision == revision && _replyCtrl.text == draft) {
        _replyCtrl.clear();
      }
      setState(() {
        _dialog = updated;
        _sending = false;
      });
      widget.onChanged?.call();
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось отправить ответ: ${humanizeError(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      _flushUpdates();
    }
  }

  Future<void> _toggleBotPaused() async {
    final d = _dialog;
    if (d == null || _busyAction) return;
    ++_dialogRevision;
    if (_opening || _silentRefreshing) _pendingUpdate = true;
    setState(() => _busyAction = true);
    try {
      final updated = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .updateDialogState(
            widget.conversationId,
            botPaused: !d.botPaused,
            ifUnmodifiedSince: d.updatedAt,
          );
      if (!mounted) return;
      setState(() {
        _dialog = updated;
        _busyAction = false;
      });
      widget.onChanged?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyAction = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка: ${humanizeError(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      _flushUpdates();
    }
  }

  Future<void> _closeDialog() async {
    if (_busyAction) return;
    ++_dialogRevision;
    if (_opening || _silentRefreshing) _pendingUpdate = true;
    setState(() => _busyAction = true);
    try {
      final updated = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .updateDialogState(
            widget.conversationId, state: 'closed', ifUnmodifiedSince: _dialog?.updatedAt,
          );
      if (!mounted) return;
      setState(() {
        _dialog = updated;
        _busyAction = false;
      });
      widget.onChanged?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyAction = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка: ${humanizeError(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      _flushUpdates();
    }
  }

  Future<void> _applyOwnerPhone() async {
    final d = _dialog;
    if (d == null || !d.hasPendingOwnerPhone || _busyAction) return;
    ++_dialogRevision;
    if (_opening || _silentRefreshing) _pendingUpdate = true;
    setState(() => _busyAction = true);
    try {
      final res = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .applyOwnerPhone(widget.conversationId);
      if (!mounted) return;
      final convJson = res['conversation'];
      setState(() {
        if (convJson is Map) {
          _dialog = WhatsappDialogItem.fromJson(
            Map<String, dynamic>.from(convJson),
          );
        }
        _busyAction = false;
      });
      widget.onChanged?.call();
      final newDisp =
          res['new_phone_display']?.toString() ?? d.extractedOwnerPhone ?? '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Номер собственника $newDisp подставлен в Л/С'),
          backgroundColor: _kDialogWaDarkGreen,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyAction = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка подстановки номера: ${humanizeError(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      _flushUpdates();
    }
  }

  Future<void> _revertOwnerPhone() async {
    final d = _dialog;
    if (d == null || !d.ownerPhoneApplied || _busyAction) return;
    ++_dialogRevision;
    if (_opening || _silentRefreshing) _pendingUpdate = true;
    setState(() => _busyAction = true);
    try {
      final res = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .revertOwnerPhone(widget.conversationId);
      if (!mounted) return;
      final convJson = res['conversation'];
      setState(() {
        if (convJson is Map) {
          _dialog = WhatsappDialogItem.fromJson(
            Map<String, dynamic>.from(convJson),
          );
        }
        _busyAction = false;
      });
      widget.onChanged?.call();
      final restored = res['restored_phone_display']?.toString() ?? '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Замена номера отменена (возвращён: $restored)'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyAction = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка отката номера: ${humanizeError(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      _flushUpdates();
    }
  }

  static const Map<String, String> _collectedFieldLabels = <String, String>{
    'full_name': 'ФИО',
    'last_name': 'Фамилия',
    'first_name': 'Имя',
    'middle_name': 'Отчество',
    'birth_date': 'Дата рождения',
    'birth_place': 'Место рождения',
    'registration_address': 'Прописка',
    'passport_series': 'Серия паспорта',
    'passport_number': 'Номер паспорта',
    'passport_issued_by': 'Кем выдан',
    'passport_issue_date': 'Дата выдачи',
    'passport_department_code': 'Код подр.',
    'snils': 'СНИЛС',
    'inn': 'ИНН',
    'cadastral_number': 'Кадастровый №',
    'egrn_number': 'ЕГРН',
  };

  String _formatTime(String? iso) {
    if (iso == null || iso.isEmpty) return '';
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return '';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(dt.day)}.${two(dt.month)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mq = MediaQuery.of(context);
    final d = _dialog;
    final offline = ref.watch(isOfflineProvider);
    final canDraft = widget.canCreate && ref.watch(whatsappDraftsProvider) != null;
    final maxH = (mq.size.height - mq.viewInsets.bottom) * 0.88;

    return Padding(
      padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH.clamp(360.0, 760.0)),
        child: Container(
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF141923) : cs.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border.all(
              color: cs.onSurface.withAlpha(isDark ? 30 : 18),
              width: 0.8,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Drag handle
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 4),
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: cs.onSurface.withAlpha(60),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              // ── Закреплённая шапка диалога ──
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: (d?.needsOperator == true
                                ? AppTheme.orange(context)
                                : _kDialogWaGreen)
                            .withAlpha(28),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        d?.needsOperator == true
                            ? Icons.support_agent_rounded
                            : Icons.smart_toy_rounded,
                        color: d?.needsOperator == true
                            ? AppTheme.orange(context)
                            : _kDialogWaGreen,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            d?.contactName?.isNotEmpty == true
                                ? d!.contactName!
                                : (d?.phoneDisplay ?? d?.phone ?? 'Диалог'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            [
                              if (d?.accountNumber != null &&
                                  d!.accountNumber!.isNotEmpty)
                                'Л/С ${d.accountNumber}',
                              if (d?.address != null && d!.address!.isNotEmpty)
                                d.address!,
                              if (d?.phoneDisplay != null) d!.phoneDisplay!,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.onSurface.withAlpha(160),
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: _load,
                      tooltip: 'Обновить',
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      tooltip: 'Закрыть окно',
                      icon: const Icon(Icons.close_rounded, size: 22),
                    ),
                  ],
                ),
              ),

              // ── Подсказка статуса авто-закрытого диалога ──
              if (d != null && d.state == 'closed')
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest.withAlpha(isDark ? 95 : 130),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          d.botPaused
                              ? Icons.lock_outline_rounded
                              : Icons.mark_chat_read_rounded,
                          size: 16,
                          color: d.botPaused
                              ? cs.onSurface.withAlpha(155)
                              : _kDialogWaDarkGreen,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            d.botPaused
                                ? 'Диалог закрыт вручную (бот на паузе).'
                                : 'Диалог закрыт после уведомления. Если жилец задаст вопрос — бот автоматически ответит и поднимет чат вверх.',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.onSurface.withAlpha(175),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // ── Быстрые действия оператора ──
              if (d != null && widget.canCreate)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ActionChip(
                        avatar: Icon(
                          d.botPaused
                              ? Icons.play_arrow_rounded
                              : Icons.pause_rounded,
                          size: 15,
                          color: d.botPaused
                              ? _kDialogWaGreen
                              : AppTheme.orange(context),
                        ),
                        label: Text(
                          d.botPaused ? 'Вернуть боту' : 'Пауза бота',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: _busyAction ? null : _toggleBotPaused,
                      ),
                      if (d.state != 'closed')
                        ActionChip(
                          avatar: const Icon(
                            Icons.check_circle_outline_rounded,
                            size: 15,
                          ),
                          label: const Text(
                            'Закрыть диалог',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: _busyAction ? null : _closeDialog,
                        ),
                      if (d.ownerPhoneApplied && d.accountId != null)
                        ActionChip(
                          key: const Key('wa_revert_owner_phone_btn'),
                          avatar: Icon(
                            Icons.undo_rounded,
                            size: 15,
                            color: AppTheme.orange(context),
                          ),
                          label: Text(
                            d.previousAccountPhoneDisplay != null &&
                                    d.previousAccountPhoneDisplay!.isNotEmpty
                                ? 'Откатить к ${d.previousAccountPhoneDisplay}'
                                : 'Откатить замену номера',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: _busyAction ? null : _revertOwnerPhone,
                        ),
                    ],
                  ),
                ),

              // ── Баннер автоматически собранных данных досье ──
              if (d != null && d.collectedFields.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Container(
                    key: const Key('wa_collected_dossier_banner'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: _kDialogWaGreen.withAlpha(22),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _kDialogWaGreen.withAlpha(110),
                        width: 0.9,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.badge_rounded,
                              color: _kDialogWaDarkGreen,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Автозаполнено ботом в досье',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (d.accountId != null)
                              TextButton.icon(
                                key: const Key('wa_open_dossier_btn'),
                                onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => ResidentDossierScreen(
                                      accountId: d.accountId!,
                                      accountTitle: d.accountNumber != null
                                          ? 'Л/С ${d.accountNumber}'
                                          : d.contactName,
                                    ),
                                  ),
                                ),
                                icon: const Icon(Icons.open_in_new_rounded, size: 15),
                                label: const Text(
                                  'Открыть досье',
                                  style: TextStyle(fontSize: 11.5),
                                ),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final entry in d.collectedFields.entries)
                              if (!const {'last_name', 'first_name', 'middle_name'}
                                  .contains(entry.key))
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: cs.surface.withAlpha(185),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    '${_collectedFieldLabels[entry.key] ?? entry.key}: ${entry.value}',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),

              // ── Баннер извлечённого номера собственника ──
              if (d != null && d.hasPendingOwnerPhone)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.orange(context).withAlpha(24),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: AppTheme.orange(context).withAlpha(110),
                        width: 0.9,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.contact_phone_rounded,
                          color: AppTheme.orange(context),
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Номер собственника: ${d.extractedOwnerPhoneDisplay ?? d.extractedOwnerPhone}',
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (d.extractedOwnerNote != null &&
                                  d.extractedOwnerNote!.isNotEmpty)
                                Text(
                                  d.extractedOwnerNote!,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: cs.onSurface.withAlpha(170),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (widget.canCreate && d.accountId != null) ...[
                          const SizedBox(width: 8),
                          FilledButton(
                            key: const Key('wa_apply_owner_phone_btn'),
                            onPressed: _busyAction ? null : _applyOwnerPhone,
                            style: FilledButton.styleFrom(
                              backgroundColor: _kDialogWaDarkGreen,
                              foregroundColor: Colors.white,
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                            child: const Text(
                              'Подставить в Л/С',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),

              Divider(height: 1, color: cs.onSurface.withAlpha(22)),

              // ── Лента сообщений ──
              Flexible(
                child: _loading
                    ? const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : _error != null
                        ? Padding(
                            padding: const EdgeInsets.all(24),
                            child: Center(
                              child: Text(
                                _error!,
                                style: TextStyle(color: AppTheme.red(context)),
                              ),
                            ),
                          )
                        : (d == null || d.messages.isEmpty)
                            ? Padding(
                                padding: const EdgeInsets.all(32),
                                child: Center(
                                  child: Text(
                                    'Сообщений пока нет',
                                    style: TextStyle(
                                      color: cs.onSurface.withAlpha(140),
                                    ),
                                  ),
                                ),
                              )
                            : ListView.builder(
                                controller: _scrollCtrl,
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  12,
                                  14,
                                  12,
                                ),
                                itemCount: d.messages.length,
                                itemBuilder: (_, idx) {
                                  final m = d.messages[idx];
                                  return _buildBubble(context, m, isDark);
                                },
                              ),
              ),

              // ── Закреплённое поле ручного ответа оператора ──
              if (widget.canCreate) ...[
                Divider(height: 1, color: cs.onSurface.withAlpha(22)),
                if (_replySource(d) case final source? when _error == null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: IncidentAiReplyButton.whatsapp(
                        source: source,
                        controller: _replyCtrl,
                        enabled: !_sending && !_busyAction,
                      ),
                    ),
                  ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('wa_dialog_reply_input'),
                            controller: _replyCtrl,
                            minLines: 1,
                            maxLines: 4,
                            textInputAction: TextInputAction.send,
                            onChanged: (_) => _replyRevision++,
                            onSubmitted: (_) => _sendReply(),
                            decoration: InputDecoration(
                              hintText: 'Написать абоненту от имени оператора...',
                              isDense: true,
                              filled: true,
                              fillColor: cs.surfaceContainerHighest
                                  .withAlpha(isDark ? 95 : 130),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(18),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (canDraft)
                          IconButton(
                            key: const Key('wa_reply_draft_btn'),
                            tooltip: 'Сохранить черновик ответа',
                            onPressed: _sending ? null : _saveReplyDraft,
                            icon: const Icon(Icons.save_outlined),
                          ),
                        if (!offline) FilledButton(
                          key: const Key('wa_dialog_reply_send_btn'),
                          onPressed: _sending ? null : _sendReply,
                          style: FilledButton.styleFrom(
                            backgroundColor: _kDialogWaDarkGreen,
                            foregroundColor: Colors.white,
                            shape: const CircleBorder(),
                            padding: const EdgeInsets.all(12),
                          ),
                          child: _sending
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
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
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _copyMessage(String text) async {
    if (text.trim().isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Сообщение скопировано'),
            duration: Duration(milliseconds: 1500),
          ),
        );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Не удалось скопировать текст'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  Widget _buildBubble(
    BuildContext context,
    WhatsappDialogMessage m,
    bool isDark,
  ) {
    final cs = Theme.of(context).colorScheme;
    final incoming = m.isIncoming;
    final preparing = !incoming && m.senderType == 'bot' &&
        m.deliveryStatus == 'queued' &&
        (m.intent == 'pulse_pending' || m.intent == 'pulse_generating');
    final roleLabel = switch (m.senderType) {
      'resident' => 'Жилец',
      'bot' when preparing || m.intent == 'pulse_reply' => 'Pulse AI',
      'bot' when m.intent == 'local_help' => 'Бот · справка',
      'bot' when m.intent == 'local_clarify' => 'Бот · уточнение',
      'bot' => 'Бот',
      'campaign' => 'Рассылка',
      'operator' => 'Оператор',
      _ => m.senderType,
    };
    final bgColor = incoming
        ? cs.surfaceContainerHighest.withAlpha(isDark ? 120 : 170)
        : (m.senderType == 'operator'
            ? AppTheme.accent(context).withAlpha(isDark ? 55 : 28)
            : _kDialogWaGreen.withAlpha(isDark ? 45 : 30));
    final borderColor = incoming
        ? cs.onSurface.withAlpha(24)
        : (m.senderType == 'operator'
            ? AppTheme.accent(context).withAlpha(90)
            : _kDialogWaGreen.withAlpha(85));

    final statusIcon = incoming
        ? null
        : switch (m.deliveryStatus) {
            'sent' => Icons.done_all_rounded,
            'failed' => Icons.error_outline_rounded,
            'superseded' => Icons.cancel_outlined,
            _ => Icons.schedule_rounded,
          };

    return Align(
      alignment: incoming ? Alignment.centerLeft : Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(14),
              topRight: const Radius.circular(14),
              bottomLeft: Radius.circular(incoming ? 4 : 14),
              bottomRight: Radius.circular(incoming ? 14 : 4),
            ),
            border: Border.all(color: borderColor, width: 0.7),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      roleLabel,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: incoming
                            ? cs.onSurface.withAlpha(155)
                            : (m.senderType == 'operator'
                                ? AppTheme.accent(context)
                                : (isDark
                                    ? const Color(0xFF4ADE80)
                                    : _kDialogWaDarkGreen)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _formatTime(m.createdAt),
                    style: TextStyle(
                      fontSize: 10,
                      color: cs.onSurface.withAlpha(125),
                    ),
                  ),
                  if (statusIcon != null) ...[
                    const SizedBox(width: 4),
                    Tooltip(
                      message: switch (m.deliveryStatus) {
                        'sent' => 'Отправлено',
                        'failed' => 'Ошибка отправки',
                        'superseded' => 'Отправка отменена',
                        'queued' when preparing => 'Ещё не отправлено',
                        'sending' => 'Отправляется...',
                        _ => 'В очереди на отправку',
                      },
                      child: Icon(
                        statusIcon,
                        size: 12,
                        color: m.deliveryStatus == 'failed'
                            ? AppTheme.red(context)
                            : cs.onSurface.withAlpha(140),
                      ),
                    ),
                  ],
                  if (!preparing && m.text.trim().isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Tooltip(
                      message: 'Копировать сообщение',
                      child: InkWell(
                        key: Key('wa_msg_copy_btn_${m.id}'),
                        onTap: () => _copyMessage(m.text),
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(
                            Icons.copy_rounded,
                            size: 13,
                            color: cs.onSurface.withAlpha(145),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 3),
              if (preparing)
                Text(
                  m.intent == 'pulse_generating'
                      ? 'Ответ готовится. Текст ещё может измениться.'
                      : 'В очереди на подготовку. Ответ ещё не отправлен.',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                )
              else
                SelectableText(
                  m.text,
                  style: const TextStyle(fontSize: 13, height: 1.35),
                ),
              if (m.errorMessage != null && m.errorMessage!.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  m.errorMessage!,
                  style: TextStyle(
                    fontSize: 11,
                    color: AppTheme.red(context),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
