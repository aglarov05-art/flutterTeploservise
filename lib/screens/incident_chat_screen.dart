import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../providers/chat_providers.dart';
import '../services/permission_service.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../utils/offline_write.dart';
import '../widgets/ios_ui.dart';
import '../widgets/user_avatar_widget.dart';
import '../widgets/user_profile_sheet.dart';

/// Полноэкранный чат для инцидента — iOS 27.2.1 Liquid Glass iMessage-style.
class IncidentChatScreen extends ConsumerStatefulWidget {
  final int incidentId;

  const IncidentChatScreen({super.key, required this.incidentId});

  @override
  ConsumerState<IncidentChatScreen> createState() => _IncidentChatScreenState();
}

class _IncidentChatScreenState extends ConsumerState<IncidentChatScreen> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();

  bool _sending = false;
  int _lastCommentCount = -1;

  void _scrollToBottom({bool animated = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (animated) {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      } else {
        _scrollController.jumpTo(target);
      }
    });
  }

  @override
  void didUpdateWidget(covariant IncidentChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.incidentId != widget.incidentId) {
      _lastCommentCount = -1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// Свой id — из GET /users/me.
  ///
  /// Раньше читался `authProvider.user?.id` из второго провайдера с тем же
  /// именем (теперь удалён). Он инициализировался только как побочный
  /// эффект импорта, и при пустом состоянии `_currentUserId` == null — ВСЕ
  /// свои сообщения показывались как чужие: слева, серым пузырём, с
  /// аватаркой и именем другого человека.
  int? get _currentUserId => ref.watch(currentUserIdProvider);

  @override
  Widget build(BuildContext context) {
    final chatState = ref.watch(incidentChatProvider(widget.incidentId));
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final myId = _currentUserId;
    final permissions = ref.watch(permissionStateProvider);
    final canCreate = permissions.hasPermission(PermissionKey.incidentCommentCreate);
    final canDeleteAny = permissions.hasPermission(PermissionKey.incidentCommentDelete);
    final loadedCount = chatState.value?.length;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                'Чат • Инцидент #${widget.incidentId}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (loadedCount != null && loadedCount > 0) ...[
              const SizedBox(width: 8),
              IosStatusPill(
                label: '$loadedCount',
                color: accent,
              ),
            ],
          ],
        ),
        centerTitle: true,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(0.8),
          child: Divider(height: 0.8, color: AppTheme.glassBorder(context)),
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: IosAdaptiveBody(
              maxWidth: 860,
              addDesktopPadding: false,
              child: chatState.when(
                data: (comments) {
                  if (comments.isEmpty) {
                    _lastCommentCount = 0;
                    return IosEmptyState(
                      icon: Icons.chat_bubble_outline_rounded,
                      iconColor: accent,
                      title: 'Нет сообщений',
                      subtitle: 'Напишите первое сообщение по инциденту',
                    );
                  }
                  if (comments.length != _lastCommentCount) {
                    final initial = _lastCommentCount < 0;
                    _lastCommentCount = comments.length;
                    _scrollToBottom(animated: !initial);
                  }
                  return ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
                    itemCount: comments.length,
                    itemBuilder: (context, index) {
                      final comment = comments[index];
                      final showDate = index == 0 ||
                          _shouldShowDateSeparator(
                            comments[index - 1].createdAt,
                            comment.createdAt,
                          );

                      if (comment.isSystemMessage) {
                        return Column(
                          children: [
                            if (showDate) _buildDateSeparator(comment.createdAt),
                            _buildSystemMessage(comment),
                          ],
                        );
                      }

                      // Пока свой id не загружен — считаем сообщения чужими:
                      // показать чужое своим (справа, синим) хуже, чем
                      // наоборот. Раньше сравнение null == null делало
                      // «своими» все сообщения жильцов.
                      final isMine = myId != null &&
                          comment.userId != null &&
                          comment.userId == myId;

                      final prev = index > 0 ? comments[index - 1] : null;
                      // Show avatar only for first message in group or different user
                      final showAvatar = !isMine &&
                          (prev == null ||
                              showDate ||
                              prev.isSystemMessage ||
                              prev.userId != comment.userId ||
                              prev.residentId != comment.residentId);

                      final canDelete = isMine || canDeleteAny;

                      return Column(
                        children: [
                          if (showDate) _buildDateSeparator(comment.createdAt),
                          _buildBubble(
                            comment,
                            isMine: isMine,
                            showAvatar: showAvatar,
                            canDelete: canDelete,
                          ),
                        ],
                      );
                    },
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (err, _) => IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: AppTheme.red(context),
                  title: 'Не удалось загрузить чат',
                  subtitle: '$err',
                  action: FilledButton.icon(
                    onPressed: () =>
                        ref.invalidate(incidentChatProvider(widget.incidentId)),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Повторить'),
                  ),
                ),
              ),
            ),
          ),
          // Поле ввода — только при праве на добавление комментариев.
          // Сервер такой POST отклонит с 403, но раньше клиент этого не
          // знал: пользователь писал сообщение, отправлял и видел, что оно
          // исчезло без объяснения.
          if (canCreate)
            _buildInputBar(isDark)
          else
            _buildReadOnlyBar(),
        ],
      ),
    );
  }

  Widget _buildInputBar(bool isDark) {
    final accent = AppTheme.accent(context);
    final colorScheme = Theme.of(context).colorScheme;
    final onSurface = colorScheme.onSurface;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.only(
        left: 12,
        right: 10,
        top: 8,
        bottom: MediaQuery.of(context).padding.bottom + 8,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          top: BorderSide(color: AppTheme.glassBorder(context), width: 0.7),
        ),
      ),
      child: IosAdaptiveBody(
        maxWidth: 860,
        addDesktopPadding: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Container(
                constraints: const BoxConstraints(maxHeight: 120),
                decoration: BoxDecoration(
                  color: AppTheme.subtleFill(context),
                  borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                  border: Border.all(
                    color: AppTheme.glassBorder(context),
                    width: 0.75,
                  ),
                ),
                child: TextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  enabled: !_sending,
                  minLines: 1,
                  maxLines: 5,
                  keyboardType: TextInputType.text,
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 15.5,
                  ),
                  decoration: InputDecoration(
                    filled: false,
                    hintText: 'Сообщение...',
                    hintStyle: TextStyle(
                      color: onSurface.withAlpha(95),
                      fontSize: 15.5,
                    ),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                  ),
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _controller,
              builder: (context, value, _) {
                final hasText = value.text.trim().isNotEmpty;
                final active = hasText && !_sending;

                return AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  width: 38,
                  height: 38,
                  margin: const EdgeInsets.only(bottom: 1),
                  decoration: BoxDecoration(
                    color: active
                        ? accent
                        : (isDark
                            ? Colors.white.withAlpha(22)
                            : Colors.black.withAlpha(16)),
                    shape: BoxShape.circle,
                  ),
                  child: Material(
                    color: Colors.transparent,
                    shape: const CircleBorder(),
                    child: InkWell(
                      onTap: active ? _send : null,
                      customBorder: const CircleBorder(),
                      child: Center(
                        child: _sending
                            ? SizedBox(
                                width: 17,
                                height: 17,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: accent,
                                ),
                              )
                            : Icon(
                                Icons.arrow_upward_rounded,
                                color: active
                                    ? Colors.white
                                    : onSurface.withAlpha(90),
                                size: 20,
                              ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  /// Панель вместо поля ввода, когда права на комментарии нет.
  /// Объясняет причину: иначе исчезнувшее поле выглядит как поломка.
  Widget _buildReadOnlyBar() {
    final colorScheme = Theme.of(context).colorScheme;
    final onSurface = colorScheme.onSurface;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 12,
        bottom: MediaQuery.of(context).padding.bottom + 12,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          top: BorderSide(color: AppTheme.glassBorder(context), width: 0.7),
        ),
      ),
      child: IosAdaptiveBody(
        maxWidth: 860,
        addDesktopPadding: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.lock_outline_rounded,
              size: 16,
              color: onSurface.withAlpha(115),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                'Нет права на добавление комментариев — только чтение',
                style: TextStyle(
                  fontSize: 13,
                  color: onSurface.withAlpha(140),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDateSeparator(String dateStr) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    String label;
    try {
      final dt = DateTime.parse(dateStr).toLocal();
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final messageDate = DateTime(dt.year, dt.month, dt.day);

      if (messageDate == today) {
        label = 'Сегодня';
      } else if (messageDate == today.subtract(const Duration(days: 1))) {
        label = 'Вчера';
      } else {
        label =
            '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';
      }
    } catch (_) {
      label = dateStr;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.glassBorder(context), width: 0.6),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: onSurface.withAlpha(135),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSystemMessage(IncidentComment comment) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final timeStr = _formatTime(comment.createdAt);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 20),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppTheme.glassBorder(context), width: 0.65),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 14,
                color: onSurface.withAlpha(130),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  timeStr.isNotEmpty ? '${comment.text} · $timeStr' : comment.text,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    fontWeight: FontWeight.w500,
                    color: onSurface.withAlpha(165),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _shouldShowDateSeparator(String prev, String current) {
    try {
      final prevDt = DateTime.parse(prev).toLocal();
      final currDt = DateTime.parse(current).toLocal();
      return prevDt.day != currDt.day ||
          prevDt.month != currDt.month ||
          prevDt.year != currDt.year;
    } catch (_) {
      return false;
    }
  }

  Widget _buildBubble(
    IncidentComment comment, {
    required bool isMine,
    required bool showAvatar,
    required bool canDelete,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final colorScheme = Theme.of(context).colorScheme;
    final onSurface = colorScheme.onSurface;

    final bubbleColor = isMine
        ? accent
        : isDark
            ? colorScheme.surfaceContainerHighest
            : colorScheme.surface;

    final textColor = isMine ? Colors.white : onSurface;
    final nameColor = isMine ? Colors.white.withAlpha(200) : accent;
    final timeColor =
        isMine ? Colors.white.withAlpha(170) : onSurface.withAlpha(110);
    final residentTextColor = isDark
        ? AppTheme.systemMint
        : (Color.lerp(AppTheme.systemMint, onSurface, 0.42) ?? AppTheme.systemMint);

    final deleteButton = canDelete && AppTheme.isDesktopPlatform
        ? Tooltip(
            message: 'Удалить сообщение',
            child: InkWell(
              onTap: () => _confirmDelete(comment),
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Icon(
                  Icons.delete_outline_rounded,
                  size: 16,
                  color: onSurface.withAlpha(105),
                ),
              ),
            ),
          )
        : null;

    return Padding(
      padding: EdgeInsets.only(
        top: showAvatar ? 8 : 2,
        bottom: 2,
        left: isMine ? 60 : 0,
        right: isMine ? 0 : 60,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisAlignment:
            isMine ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [
          if (!isMine) ...[
            if (showAvatar)
              UserAvatarWidget(
                avatarUrl:
                    comment.author?.avatarUrl ?? comment.residentAuthor?.avatarUrl,
                displayName: comment.displayName,
                userId: comment.userId,
                radius: 16,
                onTap: () => _openUserProfile(comment),
              )
            else
              const SizedBox(width: 32), // Placeholder for avatar alignment
            const SizedBox(width: 6),
          ],
          if (isMine && deleteButton != null) ...[
            deleteButton,
            const SizedBox(width: 4),
          ],
          Flexible(
            child: GestureDetector(
              // Удаление по долгому нажатию. Своё сообщение автор удаляет
              // всегда, чужое — только с правом incident_comment.delete;
              // те же правила проверяет сервер.
              onLongPress: canDelete ? () => _confirmDelete(comment) : null,
              onSecondaryTap: canDelete ? () => _confirmDelete(comment) : null,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: bubbleColor,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(18),
                    topRight: const Radius.circular(18),
                    bottomLeft: Radius.circular(isMine ? 18 : 4),
                    bottomRight: Radius.circular(isMine ? 4 : 18),
                  ),
                  border: isMine
                      ? null
                      : Border.all(
                          color: AppTheme.glassBorder(context),
                          width: 0.7,
                        ),
                  boxShadow: isDark || isMine
                      ? null
                      : [
                          BoxShadow(
                            color: Colors.black.withAlpha(8),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ],
                ),
                child: IntrinsicWidth(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!isMine && showAvatar)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  comment.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: nameColor,
                                  ),
                                ),
                              ),
                              // Жилец и сотрудник выглядели одинаково — отвечая,
                              // можно было не понять, кому пишешь.
                              if (comment.isResidentComment) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppTheme.systemMint
                                        .withAlpha(isDark ? 45 : 30),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    'жилец',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      color: residentTextColor,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      Text(
                        comment.text,
                        style: TextStyle(
                          fontSize: 15.5,
                          color: textColor,
                          height: 1.32,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _formatTime(comment.createdAt),
                              style: TextStyle(
                                fontSize: 11,
                                color: timeColor,
                              ),
                            ),
                            // OFFLINE: написано без сети, ещё не отправлено.
                            if (comment.id < 0) ...[
                              const SizedBox(width: 4),
                              Icon(
                                Icons.schedule_rounded,
                                size: 12,
                                color: timeColor,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (!isMine && deleteButton != null) ...[
            const SizedBox(width: 4),
            deleteButton,
          ],
        ],
      ),
    );
  }

  Future<void> _confirmDelete(IncidentComment comment) async {
    final confirmed = await showIosConfirmDialog(
      context,
      title: 'Удалить сообщение?',
      message: 'Сообщение будет удалено у всех участников.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmed || !mounted) return;

    try {
      await ref
          .read(incidentChatProvider(widget.incidentId).notifier)
          .deleteComment(comment.id);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось удалить: $e'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  Future<void> _send() async {
    if (_sending) return;
    final text = _controller.text.trim();
    if (text.isEmpty) return;

    setState(() => _sending = true);
    _controller.clear();
    _focusNode.requestFocus();

    try {
      await ref
          .read(incidentChatProvider(widget.incidentId).notifier)
          .sendComment(text);
    } catch (e) {
      // Раньше ошибка отправки терялась молча: поле уже очищено, а
      // сообщения нет. Возвращаем текст, чтобы его можно было отправить снова.
      if (!mounted) return;
      if (_controller.text.isEmpty) {
        _controller.text = text;
        _controller.selection = TextSelection.collapsed(offset: text.length);
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is OfflineWriteNotPermitted
                ? offlineNotPermittedMessage
                : 'Не удалось отправить: $e',
          ),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  void _openUserProfile(IncidentComment comment) {
    if (comment.userId == null || comment.userId == 0) return;
    final usersMap = ref.read(usersMapProvider).value ?? {};
    final user = usersMap[comment.userId];
    if (user != null) {
      showModalBottomSheet(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (_) => UserProfileSheet(user: user),
      );
    }
  }

  String _formatTime(String createdAt) {
    try {
      final dt = DateTime.parse(createdAt).toLocal();
      return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return '';
    }
  }
}
