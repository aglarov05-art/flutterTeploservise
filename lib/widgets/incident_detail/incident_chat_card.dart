import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/incident_models.dart';
import '../../models/permission_key.dart';
import '../../providers/chat_providers.dart';
import '../../providers/connectivity_provider.dart';
import '../../screens/incident_chat_screen.dart';
import '../../services/chat_hidden_users_service.dart';
import '../../services/comment_service.dart';
import '../../services/permission_service.dart';
import '../../services/tenant_service.dart';
import '../../services/user_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/chat_resilience.dart';
import '../../utils/error_message_mapper.dart';
import '../../utils/offline_write.dart';
import '../base_card.dart';
import '../chat_report_dialog.dart';
import '../incident_ai_reply.dart';
import '../incident_text_editor.dart';
import '../ios_ui.dart';
import '../resilient_ui.dart';
import '../user_avatar_widget.dart';
import '../user_profile_sheet.dart';

class IncidentChatCard extends ConsumerStatefulWidget {
  final int incidentId;

  const IncidentChatCard({super.key, required this.incidentId});

  @override
  ConsumerState<IncidentChatCard> createState() => _IncidentChatCardState();
}

class _IncidentChatCardState extends ConsumerState<IncidentChatCard> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();

  bool _sending = false;
  int _lastCommentCount = -1;
  final Set<int> _temporarilyRevealedIds = {};
  bool _restoringDraft = false;
  IncidentComment? _editingComment;
  String? _savedDraftBeforeEdit;

  int get _orgId => ref.read(currentOrganizationProvider) ?? 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onDraftChanged);
    _restoreDraft();
  }

  Future<void> _restoreDraft() async {
    _restoringDraft = true;
    try {
      final draft = await ChatDraftStorage.load(
        organizationId: _orgId,
        incidentId: widget.incidentId,
      );
      if (mounted && draft.isNotEmpty && _controller.text.isEmpty) {
        _controller.text = draft;
        _controller.selection = TextSelection.collapsed(offset: draft.length);
      }
    } finally {
      _restoringDraft = false;
    }
  }

  void _onDraftChanged() {
    if (_restoringDraft || _editingComment != null) return;
    ChatDraftStorage.save(
      organizationId: _orgId,
      incidentId: widget.incidentId,
      text: _controller.text,
    );
  }

  @override
  void didUpdateWidget(covariant IncidentChatCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.incidentId != widget.incidentId) {
      _lastCommentCount = -1;
      _editingComment = null;
      _savedDraftBeforeEdit = null;
      _controller.clear();
      _restoreDraft();
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onDraftChanged);
    _controller.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _scrollToBottom({bool animated = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (animated) {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
      } else {
        _scrollController.jumpTo(target);
      }
    });
  }

  void _openFullScreenChat() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => IncidentChatScreen(incidentId: widget.incidentId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final chatState = ref.watch(incidentChatProvider(widget.incidentId));
    final myId = ref.watch(currentUserIdProvider);
    final permissions = ref.watch(permissionStateProvider);
    final canCreate = permissions.hasPermission(PermissionKey.incidentCommentCreate);
    final canDeleteAny = permissions.hasPermission(PermissionKey.incidentCommentDelete);
    final accent = AppTheme.accent(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final count = chatState.value?.length ?? 0;

    return BaseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Заголовок карточки ──
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.chat_bubble_rounded,
                color: accent,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        'Чат и история',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: onSurface,
                        ),
                      ),
                    ),
                    if (count > 0) ...[
                      const SizedBox(width: 8),
                      IosStatusPill(
                        label: '$count',
                        color: accent,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: accent.withAlpha(isDark ? 30 : 18),
                borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                child: InkWell(
                  onTap: _openFullScreenChat,
                  borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                      border: Border.all(
                        color: accent.withAlpha(isDark ? 68 : 48),
                        width: 0.7,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Открыть',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: accent,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 17,
                          color: accent,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (ref.watch(isOfflineProvider)) ...[
            OfflineFreshnessBadge(
              cachedAt: ref.watch(chatFreshnessProvider(widget.incidentId)).value,
              onRefresh: () => ref
                  .read(incidentChatProvider(widget.incidentId).notifier)
                  .catchUp(fullIfEmpty: true),
            ),
            const SizedBox(height: 8),
          ],

          // ── Тело чата ──
          chatState.when(
            data: (comments) {
              if (comments.isEmpty) {
                _lastCommentCount = 0;
                return _buildEmptyState(context, accent, onSurface);
              }
              if (comments.length != _lastCommentCount) {
                final initial = _lastCommentCount < 0;
                _lastCommentCount = comments.length;
                _scrollToBottom(animated: !initial);
              }
              return _buildMessageList(
                context,
                comments: comments,
                myId: myId,
                canCreate: canCreate,
                canDeleteAny: canDeleteAny,
              );
            },
            loading: () => _buildStatusShell(
              context,
              child: const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.4),
              ),
            ),
            error: (err, _) => _buildStatusShell(
              context,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 28,
                      color: AppTheme.red(context),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Не удалось загрузить сообщения',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: onSurface,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: () =>
                          ref.invalidate(incidentChatProvider(widget.incidentId)),
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('Повторить'),
                    ),
                  ],
                ),
              ),
            ),
          ),

          const SizedBox(height: 12),

          // ── Поле ввода или read-only плашка ──
          if (canCreate) ...[
            if (_editingComment != null)
              _buildEditingBanner(context, accent, onSurface),
            IncidentComposerBar(
              key: ValueKey(widget.incidentId),
              controller: _controller,
              enabled: !_sending,
              child: IncidentAiReplyButton(
                incidentId: widget.incidentId,
                controller: _controller,
                enabled: !_sending,
              ),
            ),
            _buildInputRow(context, accent, onSurface, isDark),
          ] else
            _buildReadOnlyBanner(context, onSurface),
        ],
      ),
    );
  }

  Widget _buildStatusShell(BuildContext context, {required Widget child}) {
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 148),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.glassBorder(context), width: 0.7),
      ),
      alignment: Alignment.center,
      child: child,
    );
  }

  Widget _buildEmptyState(BuildContext context, Color accent, Color onSurface) {
    return _buildStatusShell(
      context,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IosSquircleIcon(
              icon: Icons.chat_bubble_outline_rounded,
              color: accent,
              size: 42,
              iconSize: 21,
            ),
            const SizedBox(height: 10),
            Text(
              'Пока нет сообщений',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
                color: onSurface,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              'Напишите комментарий или обновите статус',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                color: onSurface.withAlpha(135),
                height: 1.3,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageList(
    BuildContext context, {
    required List<IncidentComment> comments,
    required int? myId,
    required bool canCreate,
    required bool canDeleteAny,
  }) {
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 340),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.glassBorder(context), width: 0.7),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListView.builder(
        controller: _scrollController,
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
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
                if (showDate) _buildDateSeparator(context, comment.createdAt),
                _buildSystemMessage(context, comment),
              ],
            );
          }

          final isMine = myId != null &&
              comment.userId != null &&
              comment.userId == myId;

          final prev = index > 0 ? comments[index - 1] : null;
          final showAuthorHeader = !isMine &&
              (prev == null ||
                  showDate ||
                  prev.isSystemMessage ||
                  prev.userId != comment.userId ||
                  prev.residentId != comment.residentId);

          final canDelete = isMine || canDeleteAny;
          final canEdit = isMine &&
              canCreate &&
              !comment.isPendingLocal &&
              !comment.isFailedLocal &&
              comment.id > 0;

          return Column(
            children: [
              if (showDate) _buildDateSeparator(context, comment.createdAt),
              _buildBubble(
                context,
                comment,
                isMine: isMine,
                showAvatar: showAuthorHeader,
                canEdit: canEdit,
                canDelete: canDelete,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildDateSeparator(BuildContext context, String dateStr) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final label = _formatDateLabel(dateStr);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppTheme.glassBorder(context), width: 0.6),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: onSurface.withAlpha(135),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSystemMessage(BuildContext context, IncidentComment comment) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final timeStr = _formatTime(comment.createdAt);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 12),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
                size: 13,
                color: onSurface.withAlpha(130),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  timeStr.isNotEmpty ? '${comment.text} · $timeStr' : comment.text,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.3,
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

  Widget _buildBubble(
    BuildContext context,
    IncidentComment comment, {
    required bool isMine,
    required bool showAvatar,
    required bool canEdit,
    required bool canDelete,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final colorScheme = Theme.of(context).colorScheme;
    final onSurface = colorScheme.onSurface;

    final hiddenUsers = ref.watch(chatHiddenUsersProvider);
    final authorKey = ChatHiddenUsersNotifier.authorKeyForComment(comment);
    final isHiddenAuthor = !isMine &&
        authorKey != null &&
        hiddenUsers.containsKey(authorKey) &&
        !_temporarilyRevealedIds.contains(comment.id);

    if (isHiddenAuthor) {
      return Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 2, right: 40),
        child: Container(
          key: Key('chat_card_hidden_placeholder_${comment.id}'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppTheme.glassBorder(context), width: 0.7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.visibility_off_outlined,
                size: 14,
                color: onSurface.withAlpha(125),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  'Сообщение скрыто',
                  style: TextStyle(
                    fontSize: 12,
                    color: onSurface.withAlpha(140),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              InkWell(
                key: Key('chat_card_reveal_btn_${comment.id}'),
                onTap: () => setState(() => _temporarilyRevealedIds.add(comment.id)),
                child: Text(
                  'Показать',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: accent,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final bubbleColor = isMine
        ? accent
        : isDark
            ? AppTheme.subtleFill(context)
            : colorScheme.surface;

    final textColor = isMine ? Colors.white : onSurface;
    final timeColor = isMine ? Colors.white.withAlpha(175) : onSurface.withAlpha(115);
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
                padding: const EdgeInsets.all(4),
                child: Icon(
                  Icons.delete_outline_rounded,
                  size: 15,
                  color: onSurface.withAlpha(105),
                ),
              ),
            ),
          )
        : null;

    final canReport = !isMine &&
        !comment.isPendingLocal &&
        !comment.isFailedLocal &&
        comment.id > 0;
    final canCopy = comment.text.trim().isNotEmpty;

    final reportButton = canReport && AppTheme.isDesktopPlatform
        ? Tooltip(
            message: 'Пожаловаться администратору',
            child: InkWell(
              key: Key('chat_card_report_btn_${comment.id}'),
              onTap: () => _reportComment(comment),
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(
                  Icons.flag_outlined,
                  size: 15,
                  color: onSurface.withAlpha(105),
                ),
              ),
            ),
          )
        : null;

    final VoidCallback? onBubbleContextMenu = (canCopy || canEdit || canDelete || canReport)
        ? () => _showMessageActions(
              comment,
              canCopy: canCopy,
              canEdit: canEdit,
              canDelete: canDelete,
              canReport: canReport,
            )
        : null;

    return Padding(
      padding: EdgeInsets.only(
        top: showAvatar ? 8 : 3,
        bottom: 2,
        left: isMine ? 40 : 0,
        right: isMine ? 0 : 40,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisAlignment: isMine ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [
          if (!isMine) ...[
            if (showAvatar)
              UserAvatarWidget(
                avatarUrl: comment.author?.avatarUrl ?? comment.residentAuthor?.avatarUrl,
                displayName: comment.displayName,
                userId: comment.userId,
                radius: 14,
                onTap: () => _openUserProfile(comment),
              )
            else
              const SizedBox(width: 28),
            const SizedBox(width: 6),
          ],
          if (isMine && deleteButton != null) ...[
            deleteButton,
            const SizedBox(width: 4),
          ],
          Flexible(
            child: GestureDetector(
              onLongPress: onBubbleContextMenu,
              onSecondaryTap: onBubbleContextMenu,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
                  boxShadow: !isDark && !isMine
                      ? [
                          BoxShadow(
                            color: Colors.black.withAlpha(8),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: IntrinsicWidth(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!isMine && showAvatar)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  comment.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: accent,
                                  ),
                                ),
                              ),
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
                      if (comment.hasAttachment)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.attach_file_rounded, size: 13, color: textColor),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  comment.attachmentName ?? 'Вложение',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: textColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      Text(
                        comment.text,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.32,
                          color: textColor,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (canCopy)
                              Tooltip(
                                message: 'Копировать сообщение',
                                child: InkWell(
                                  key: Key('chat_card_copy_btn_${comment.id}'),
                                  onTap: () => _copyComment(comment),
                                  borderRadius: BorderRadius.circular(10),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                    child: Icon(
                                      Icons.copy_rounded,
                                      size: 13,
                                      color: timeColor,
                                    ),
                                  ),
                                ),
                              ),
                            if (canEdit)
                              Tooltip(
                                message: 'Редактировать сообщение',
                                child: InkWell(
                                  key: Key('chat_card_edit_btn_${comment.id}'),
                                  onTap: () => _startEditing(comment),
                                  borderRadius: BorderRadius.circular(10),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                    child: Icon(
                                      Icons.edit_outlined,
                                      size: 13,
                                      color: timeColor,
                                    ),
                                  ),
                                ),
                              ),
                            if (canCopy || canEdit) const SizedBox(width: 4),
                            if (comment.isEdited) ...[
                              Text(
                                'изм.',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontStyle: FontStyle.italic,
                                  color: timeColor,
                                ),
                              ),
                              const SizedBox(width: 4),
                            ],
                            Text(
                              _formatTime(comment.createdAt),
                              style: TextStyle(
                                fontSize: 10.5,
                                color: timeColor,
                              ),
                            ),
                            if (comment.isPendingLocal) ...[
                              const SizedBox(width: 4),
                              Icon(
                                Icons.schedule_rounded,
                                size: 12,
                                color: timeColor,
                              ),
                            ] else if (comment.isFailedLocal) ...[
                              const SizedBox(width: 4),
                              Icon(
                                Icons.error_outline_rounded,
                                size: 12,
                                color: AppTheme.red(context),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (comment.isFailedLocal && comment.localOutboxId != null) ...[
                        const SizedBox(height: 4),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            InkWell(
                              onTap: () => ref
                                  .read(incidentChatProvider(widget.incidentId).notifier)
                                  .retryPendingMessage(comment.localOutboxId!),
                              child: Text(
                                'Повторить',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.accent(context),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            InkWell(
                              onTap: () => ref
                                  .read(incidentChatProvider(widget.incidentId).notifier)
                                  .deletePendingMessage(comment.localOutboxId!),
                              child: Text(
                                'Удалить',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.red(context),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (!isMine && reportButton != null) ...[
            const SizedBox(width: 4),
            reportButton,
          ],
          if (!isMine && deleteButton != null) ...[
            const SizedBox(width: 4),
            deleteButton,
          ],
        ],
      ),
    );
  }

  Widget _buildEditingBanner(BuildContext context, Color accent, Color onSurface) {
    final editing = _editingComment!;
    return Container(
      key: const Key('chat_card_editing_banner'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: accent.withAlpha(20),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withAlpha(70)),
      ),
      child: Row(
        children: [
          Icon(Icons.edit_rounded, size: 15, color: accent),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Редактирование сообщения',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
                Text(
                  editing.text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: onSurface.withAlpha(165),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: const Key('chat_card_edit_cancel_btn'),
            tooltip: 'Отменить редактирование',
            onPressed: _sending ? null : _cancelEditing,
            icon: Icon(Icons.close_rounded, size: 17, color: onSurface.withAlpha(160)),
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            padding: EdgeInsets.zero,
          ),
        ],
      ),
    );
  }

  Future<void> _copyComment(IncidentComment comment) async {
    if (comment.text.trim().isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: comment.text));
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
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text('Не удалось скопировать текст'),
            backgroundColor: AppTheme.red(context),
          ),
        );
    }
  }

  void _startEditing(IncidentComment comment) {
    if (_sending) return;
    final previousDraft =
        _editingComment == null ? _controller.text : _savedDraftBeforeEdit;
    setState(() {
      _savedDraftBeforeEdit = previousDraft;
      _editingComment = comment;
    });
    _restoringDraft = true;
    _controller.text = comment.text;
    _controller.selection = TextSelection.collapsed(offset: comment.text.length);
    _restoringDraft = false;
    _focusNode.requestFocus();
  }

  void _cancelEditing() {
    if (_editingComment == null) return;
    final restored = _savedDraftBeforeEdit ?? '';
    setState(() {
      _editingComment = null;
      _savedDraftBeforeEdit = null;
    });
    _restoringDraft = true;
    _controller.text = restored;
    _controller.selection = TextSelection.collapsed(offset: restored.length);
    _restoringDraft = false;
  }

  Future<void> _showMessageActions(
    IncidentComment comment, {
    required bool canCopy,
    required bool canEdit,
    required bool canDelete,
    required bool canReport,
  }) async {
    final authorKey = canReport
        ? ChatHiddenUsersNotifier.authorKeyForComment(comment)
        : null;

    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canCopy)
              ListTile(
                key: const ValueKey('chat_card_action_copy'),
                leading: Icon(Icons.copy_rounded, color: AppTheme.accent(ctx)),
                title: const Text('Копировать текст'),
                onTap: () => Navigator.pop(ctx, 'copy'),
              ),
            if (canEdit)
              ListTile(
                key: const ValueKey('chat_card_action_edit'),
                leading: Icon(Icons.edit_outlined, color: AppTheme.accent(ctx)),
                title: const Text('Редактировать сообщение'),
                onTap: () => Navigator.pop(ctx, 'edit'),
              ),
            if (canReport)
              ListTile(
                key: const ValueKey('chat_card_action_report'),
                leading: Icon(Icons.flag_outlined, color: AppTheme.orange(ctx)),
                title: const Text('Пожаловаться администратору'),
                onTap: () => Navigator.pop(ctx, 'report'),
              ),
            if (authorKey != null)
              ListTile(
                key: const ValueKey('chat_card_action_hide_user'),
                leading: Icon(
                  Icons.visibility_off_outlined,
                  color: Theme.of(ctx).colorScheme.onSurface.withAlpha(175),
                ),
                title: const Text('Скрыть сообщения пользователя'),
                subtitle: Text(comment.displayName),
                onTap: () => Navigator.pop(ctx, 'hide_user'),
              ),
            if (canDelete)
              ListTile(
                key: const ValueKey('chat_card_action_delete'),
                leading: Icon(Icons.delete_outline_rounded, color: AppTheme.red(ctx)),
                title: Text(
                  'Удалить сообщение',
                  style: TextStyle(color: AppTheme.red(ctx)),
                ),
                onTap: () => Navigator.pop(ctx, 'delete'),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'copy') {
      await _copyComment(comment);
    } else if (action == 'edit') {
      _startEditing(comment);
    } else if (action == 'report') {
      await _reportComment(comment);
    } else if (action == 'hide_user' && authorKey != null) {
      await _hideUserMessages(comment, authorKey);
    } else if (action == 'delete') {
      await _confirmDelete(comment);
    }
  }

  Future<void> _hideUserMessages(
    IncidentComment comment,
    String authorKey,
  ) async {
    final confirmed = await showIosConfirmDialog(
      context,
      title: 'Скрыть сообщения пользователя?',
      message:
          'Сообщения пользователя «${comment.displayName}» будут скрыты только на вашем устройстве. Вернуть их можно в «Настройки → О приложении и приватность → Скрытые пользователи».',
      confirmLabel: 'Скрыть',
      icon: Icons.visibility_off_outlined,
    );
    if (!confirmed || !mounted) return;
    await ref.read(chatHiddenUsersProvider.notifier).hideAuthor(
          authorKey: authorKey,
          displayName: comment.displayName,
        );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Сообщения «${comment.displayName}» скрыты'),
        action: SnackBarAction(
          label: 'Отменить',
          onPressed: () {
            ref.read(chatHiddenUsersProvider.notifier).unhideAuthor(authorKey);
          },
        ),
      ),
    );
  }

  Future<void> _reportComment(IncidentComment comment) async {
    final reason = await showChatReportDialog(
      context,
      authorName: comment.displayName,
    );
    if (reason == null || !mounted) return;

    try {
      await ref.read(commentServiceProvider).reportComment(
            widget.incidentId,
            comment.id,
            reason: reason,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Жалоба отправлена администратору организации'),
          backgroundColor: AppTheme.green(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось отправить жалобу: ${ErrorMessageMapper.map(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  Widget _buildInputRow(
    BuildContext context,
    Color accent,
    Color onSurface,
    bool isDark,
  ) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Container(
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
              minLines: 2,
              maxLines: 10,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              textCapitalization: TextCapitalization.sentences,
              style: TextStyle(
                color: onSurface,
                fontSize: 16,
                height: 1.4,
              ),
              decoration: InputDecoration(
                filled: false,
                isDense: true,
                hintText: _editingComment != null
                    ? 'Изменить сообщение...'
                    : 'Написать сообщение...',
                hintStyle: TextStyle(
                  color: onSurface.withAlpha(105),
                  fontSize: 14.5,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
              ),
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
                  key: const Key('chat_card_send_btn'),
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
                            _editingComment != null
                                ? Icons.check_rounded
                                : Icons.arrow_upward_rounded,
                            size: 20,
                            color: active
                                ? Colors.white
                                : onSurface.withAlpha(90),
                          ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildReadOnlyBanner(BuildContext context, Color onSurface) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.glassBorder(context), width: 0.7),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.lock_outline_rounded,
            size: 15,
            color: onSurface.withAlpha(120),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              'Нет права на добавление комментариев — только чтение',
              style: TextStyle(
                fontSize: 12.5,
                color: onSurface.withAlpha(140),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _send() async {
    if (_sending) return;
    final editing = _editingComment;
    if (editing != null) {
      final text = _controller.text.trim();
      if (text.isEmpty) return;
      if (text == editing.text.trim()) {
        _cancelEditing();
        return;
      }
      setState(() => _sending = true);
      try {
        await ref
            .read(incidentChatProvider(widget.incidentId).notifier)
            .editComment(editing.id, text);
        if (!mounted) return;
        _cancelEditing();
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Сообщение изменено'),
              duration: Duration(milliseconds: 1500),
            ),
          );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось изменить: ${ErrorMessageMapper.map(e)}'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      } finally {
        if (mounted) setState(() => _sending = false);
      }
      return;
    }

    final text = _controller.text.trim();
    if (text.isEmpty) return;

    setState(() => _sending = true);
    _restoringDraft = true;
    _controller.clear();
    _restoringDraft = false;

    try {
      await ref
          .read(incidentChatProvider(widget.incidentId).notifier)
          .sendComment(text);
      await ChatDraftStorage.clear(
        organizationId: _orgId,
        incidentId: widget.incidentId,
      );
    } catch (e) {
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
                : 'Не удалось отправить: ${ErrorMessageMapper.map(e)}',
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

    if (_editingComment?.id == comment.id) {
      _cancelEditing();
    }

    try {
      await ref
          .read(incidentChatProvider(widget.incidentId).notifier)
          .deleteComment(comment.id, outboxId: comment.localOutboxId);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось удалить: ${ErrorMessageMapper.map(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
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

  String _formatDateLabel(String dateStr) {
    try {
      final dt = DateTime.parse(dateStr).toLocal();
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final messageDate = DateTime(dt.year, dt.month, dt.day);

      if (messageDate == today) return 'Сегодня';
      if (messageDate == today.subtract(const Duration(days: 1))) {
        return 'Вчера';
      }
      return '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';
    } catch (_) {
      return dateStr;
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
