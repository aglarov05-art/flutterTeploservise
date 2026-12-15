import 'package:universal_io/universal_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../providers/chat_providers.dart';
import '../providers/connectivity_provider.dart';
import '../services/chat_hidden_users_service.dart';
import '../services/chat_read_service.dart';
import '../services/comment_service.dart';
import '../services/file_export_helper.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../utils/chat_resilience.dart';
import '../utils/error_message_mapper.dart';
import '../utils/media_permission_helper.dart';
import '../utils/offline_write.dart';
import '../utils/platform_info.dart';
import '../widgets/chat_report_dialog.dart';
import '../widgets/incident_ai_reply.dart';
import '../widgets/incident_text_editor.dart';
import '../widgets/ios_ui.dart';
import '../services/offline_blob_store.dart';
import '../widgets/pending_photo_image.dart';
import '../widgets/offline_photo_image.dart';
import '../widgets/resilient_ui.dart';
import '../widgets/user_avatar_widget.dart';
import '../widgets/user_profile_sheet.dart';

/// Полноэкранный чат для инцидента — iOS 27.2.1 Liquid Glass iMessage-style
/// с полной поддержкой Resilient Online-First (SWR-кэш, офлайн-outbox,
/// постоянное хранение вложений, черновики и WebSocket catch-up).
class IncidentChatScreen extends ConsumerStatefulWidget {
  final int incidentId;

  const IncidentChatScreen({super.key, required this.incidentId});

  @override
  ConsumerState<IncidentChatScreen> createState() => _IncidentChatScreenState();
}

class _IncidentChatScreenState extends ConsumerState<IncidentChatScreen> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  bool _sending = false;
  String? _pendingAttachmentPath;
  Uint8List? _pendingAttachmentBytes;
  String? _pendingAttachmentName;
  bool _restoringDraft = false;
  IncidentComment? _editingComment;
  String? _savedDraftBeforeEdit;
  final Set<int> _temporarilyRevealedIds = {};
  late final UnreadCountsNotifier _unreadNotifier;

  bool get _hasPendingAttachment =>
      _pendingAttachmentPath != null || _pendingAttachmentBytes != null;

  int get _orgId => ref.read(currentOrganizationProvider) ?? 0;

  @override
  void initState() {
    super.initState();
    _unreadNotifier = ref.read(unreadCountsProvider.notifier);
    Future.microtask(() {
      _unreadNotifier.enterIncident(widget.incidentId);
    });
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
  void didUpdateWidget(covariant IncidentChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.incidentId != widget.incidentId) {
      _unreadNotifier.leaveIncident(oldWidget.incidentId);
      Future.microtask(() {
        _unreadNotifier.enterIncident(widget.incidentId);
      });
      _pendingAttachmentPath = null;
      _pendingAttachmentBytes = null;
      _pendingAttachmentName = null;
      _editingComment = null;
      _savedDraftBeforeEdit = null;
      _controller.clear();
      _restoreDraft();
    }
  }

  @override
  void dispose() {
    _unreadNotifier.leaveIncident(widget.incidentId);
    _controller.removeListener(_onDraftChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  int? get _currentUserId => ref.watch(currentUserIdProvider);

  Future<void> _pickAttachment() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: Theme.of(ctx).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppTheme.sheetCornerRadius),
          ),
        ),
        padding: EdgeInsets.fromLTRB(
          16,
          12,
          16,
          MediaQuery.of(ctx).padding.bottom + 16,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const IosSheetHeader(
                title: 'Прикрепить к сообщению',
                titleMaxLines: 2,
                subtitleMaxLines: 2,
                subtitle: 'Файл сохранится локально даже без сети',
                icon: Icons.attach_file_rounded,
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: IosSquircleIcon(
                  icon: Icons.photo_library_rounded,
                  color: AppTheme.accent(ctx),
                  size: 34,
                ),
                title: const Text('Фото из галереи'),
                onTap: () => Navigator.pop(ctx, 'gallery'),
              ),
              if (AppPlatform.isMobile)
                ListTile(
                  leading: IosSquircleIcon(
                    icon: Icons.photo_camera_rounded,
                    color: AppTheme.green(ctx),
                    size: 34,
                  ),
                  title: const Text('Сделать фото'),
                  onTap: () => Navigator.pop(ctx, 'camera'),
                ),
              ListTile(
                leading: IosSquircleIcon(
                  icon: Icons.insert_drive_file_rounded,
                  color: AppTheme.orange(ctx),
                  size: 34,
                ),
                title: const Text('Документ или файл'),
                subtitle: const Text('PDF, DOC, XLS, JPG, PNG, ZIP до 20 МБ'),
                onTap: () => Navigator.pop(ctx, 'file'),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;

    try {
      String? pickedPath;
      Uint8List? pickedBytes;
      String? pickedName;
      if (choice == 'gallery' || choice == 'camera') {
        final picker = ImagePicker();
        final xfile = await picker.pickImage(
          source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery,
          imageQuality: 85,
        );
        if (xfile != null) {
          if (kIsWeb) {
            pickedBytes = await xfile.readAsBytes();
          } else {
            pickedPath = xfile.path;
          }
          pickedName = xfile.name.isNotEmpty ? xfile.name : 'photo.jpg';
        }
      } else if (choice == 'file') {
        final result = await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: const [
            'jpg', 'jpeg', 'png', 'webp', 'heic', 'gif',
            'pdf', 'rtf', 'doc', 'docx', 'xls', 'xlsx', 'txt', 'zip',
          ],
          withData: kIsWeb,
        );
        final file = result?.files.singleOrNull;
        if (kIsWeb && file?.bytes != null) {
          pickedBytes = file!.bytes;
          pickedName = file.name;
        } else if (!kIsWeb && file?.path != null) {
          pickedPath = file!.path;
          pickedName = file.name;
        }
      }
      if ((pickedPath != null || pickedBytes != null) && mounted) {
        setState(() {
          _pendingAttachmentPath = pickedPath;
          _pendingAttachmentBytes = pickedBytes;
          _pendingAttachmentName = pickedName ??
              pickedPath?.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).last ??
              'Файл';
        });
      }
    } catch (e) {
      if (!mounted) return;
      handleMediaPickerError(context, e, fallbackPrefix: 'Не удалось выбрать файл');
    }
  }

  Future<void> _openAttachment(IncidentComment comment) async {
    try {
      if (AppPlatform.isWeb) {
        final safeName = (comment.attachmentName ?? 'attachment_${comment.id}')
            .replaceAll(RegExp(r'[/\\]'), '_');
        final List<int> bytes;
        if (comment.attachmentUrl == null || comment.attachmentUrl!.isEmpty) {
          final photo = await ref.read(offlineBlobStoreProvider).get('chat:${comment.clientMessageId}');
          if (photo == null) return;
          bytes = photo.bytes;
        } else {
          bytes = await ref
              .read(commentServiceProvider)
              .downloadAttachmentBytes(comment.attachmentUrl!);
        }
        await FileExportHelper.exportBytes(
          bytes: Uint8List.fromList(bytes),
          fileName: safeName,
          subject: comment.attachmentName,
        );
        return;
      }
      String? pathToShare;
      if (comment.localAttachmentPath != null &&
          await File(comment.localAttachmentPath!).exists()) {
        pathToShare = comment.localAttachmentPath!;
      } else if (comment.attachmentUrl != null && comment.attachmentUrl!.isNotEmpty) {
        final tmp = await getTemporaryDirectory();
        final safeName = (comment.attachmentName ?? 'attachment_${comment.id}')
            .replaceAll(RegExp(r'[/\\]'), '_');
        final savePath = '${tmp.path}${AppPlatform.pathSeparator}$safeName';
        await ref
            .read(commentServiceProvider)
            .downloadAttachment(comment.attachmentUrl!, savePath);
        pathToShare = savePath;
      }
      if (pathToShare == null || !mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      final origin = box != null && box.hasSize
          ? Rect.fromCenter(
              center: box.localToGlobal(
                Offset(box.size.width / 2, box.size.height / 2),
              ),
              width: 1,
              height: 1,
            )
          : const Rect.fromLTWH(0, 0, 1, 1);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(pathToShare)],
          text: comment.attachmentName,
          sharePositionOrigin: origin,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось открыть вложение: ${ErrorMessageMapper.map(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final chatState = ref.watch(incidentChatProvider(widget.incidentId));
    final isOffline = ref.watch(isOfflineProvider);
    final cachedAt = ref.watch(chatFreshnessProvider(widget.incidentId)).value;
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
        actions: [
          IconButton(
            tooltip: 'Догрузить сообщения',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => ref
                .read(incidentChatProvider(widget.incidentId).notifier)
                .catchUp(fullIfEmpty: true),
          ),
        ],
        centerTitle: true,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(0.8),
          child: Divider(height: 0.8, color: AppTheme.glassBorder(context)),
        ),
      ),
      body: Column(
        children: [
          if (isOffline)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: IosAdaptiveBody(
                maxWidth: 860,
                addDesktopPadding: false,
                child: OfflineFreshnessBadge(
                  cachedAt: cachedAt,
                  onRefresh: () => ref
                      .read(incidentChatProvider(widget.incidentId).notifier)
                      .catchUp(fullIfEmpty: true),
                ),
              ),
            ),
          Expanded(
            child: IosAdaptiveBody(
              maxWidth: 860,
              addDesktopPadding: false,
              child: chatState.when(
                data: (comments) {
                  if (comments.isEmpty) {
                    return IosEmptyState(
                      icon: Icons.chat_bubble_outline_rounded,
                      iconColor: accent,
                      title: 'Нет сообщений',
                      subtitle: isOffline
                          ? 'Нет сети · сообщения появятся после загрузки или отправки'
                          : (canCreate
                              ? 'Напишите первое сообщение по инциденту'
                              : 'Сообщений по инциденту пока нет'),
                    );
                  }
                  return IncidentChatHistory(
                    key: ValueKey(widget.incidentId),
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

                      final isMine = (myId != null &&
                              comment.userId != null &&
                              comment.userId == myId) ||
                          comment.localOutboxId != null;

                      final prev = index > 0 ? comments[index - 1] : null;
                      final showAvatar = !isMine &&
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
                          if (showDate) _buildDateSeparator(comment.createdAt),
                          _buildBubble(
                            comment,
                            isMine: isMine,
                            showAvatar: showAvatar,
                            canEdit: canEdit,
                            canDelete: canDelete,
                          ),
                        ],
                      );
                    },
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (err, _) => OfflineEmptyStateCard(
                  message: ErrorMessageMapper.map(err),
                  onRetry: () =>
                      ref.invalidate(incidentChatProvider(widget.incidentId)),
                ),
              ),
            ),
          ),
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
        left: 10,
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_editingComment != null)
              _buildEditingBanner(accent, onSurface),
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
            if (_hasPendingAttachment && _editingComment == null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: accent.withAlpha(20),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: accent.withAlpha(70)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.attach_file_rounded, size: 16, color: accent),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        _pendingAttachmentName ?? 'Файл',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      onTap: () => setState(() {
                        _pendingAttachmentPath = null;
                        _pendingAttachmentBytes = null;
                        _pendingAttachmentName = null;
                      }),
                      child: Icon(Icons.close_rounded, size: 16, color: onSurface.withAlpha(160)),
                    ),
                  ],
                ),
              ),
            ],
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (widget.incidentId > 0 && _editingComment == null)
                  IconButton(
                    key: const Key('chat_attach_btn'),
                    tooltip: 'Прикрепить фото или файл',
                    onPressed: _sending ? null : _pickAttachment,
                    icon: Icon(
                      Icons.attach_file_rounded,
                      color: _hasPendingAttachment
                          ? accent
                          : onSurface.withAlpha(150),
                    ),
                    constraints: const BoxConstraints.tightFor(width: 38, height: 38),
                    padding: EdgeInsets.zero,
                  ),
                const SizedBox(width: 4),
                Expanded(
                  child: Container(
                    constraints: BoxConstraints(
                      maxHeight: ((MediaQuery.sizeOf(context).height -
                          MediaQuery.viewInsetsOf(context).bottom) * 0.30)
                          .clamp(54.0, 236.0),
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.subtleFill(context),
                      borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                      border: Border.all(
                        color: AppTheme.glassBorder(context),
                        width: 0.75,
                      ),
                    ),
                    child: TextField(
                      key: const Key('chat_message_input'),
                      controller: _controller,
                      focusNode: _focusNode,
                      enabled: !_sending,
                      minLines: 1,
                      maxLines: 10,
                      keyboardType: TextInputType.multiline,
                      textCapitalization: TextCapitalization.sentences,
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 15.5,
                      ),
                      decoration: InputDecoration(
                        filled: false,
                        hintText: _editingComment != null
                            ? 'Изменить сообщение...'
                            : 'Сообщение...',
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
                      textInputAction: TextInputAction.newline,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _controller,
                  builder: (context, value, _) {
                    final isEditing = _editingComment != null;
                    final hasPayload = value.text.trim().isNotEmpty ||
                        (!isEditing && _hasPendingAttachment);
                    final active = hasPayload && !_sending;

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
                          key: const Key('chat_send_btn'),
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
                                    isEditing
                                        ? Icons.check_rounded
                                        : Icons.arrow_upward_rounded,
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
          ],
        ),
      ),
    );
  }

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

  Widget _buildAttachmentPreview(IncidentComment comment, Color textColor) {
    final localPath = comment.localAttachmentPath;
    final hasLocalFile =
        localPath != null && AppPlatform.fileExistsSync(localPath);
    final name = comment.attachmentName ?? 'Вложение';

    if (kIsWeb && comment.isImageAttachment && comment.isPendingLocal && comment.clientMessageId != null) {
      return InkWell(
        onTap: () => _openAttachment(comment),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 220, maxHeight: 180),
          child: PendingPhotoImage('chat:${comment.clientMessageId}', fit: BoxFit.contain),
        ),
      );
    }
    if (comment.isImageAttachment && comment.attachmentUrl != null &&
        !hasLocalFile && !comment.isPendingLocal) {
      return InkWell(
        onTap: () => _openAttachment(comment),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 220, maxHeight: 180),
          child: OfflinePhotoImage(comment.attachmentUrl!, fit: BoxFit.contain,
              errorBuilder: (_, _, _) => _attachmentChip(name, textColor, comment)),
        ),
      );
    }
    if (!kIsWeb && comment.isImageAttachment && hasLocalFile) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220, maxHeight: 180),
            child: Image.file(
              File(localPath),
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _attachmentChip(name, textColor, comment),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: _attachmentChip(name, textColor, comment),
    );
  }

  Widget _attachmentChip(String name, Color textColor, IncidentComment comment) {
    return InkWell(
      onTap: () => _openAttachment(comment),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.black.withAlpha(28),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              comment.isImageAttachment
                  ? Icons.image_rounded
                  : Icons.insert_drive_file_rounded,
              size: 16,
              color: textColor,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                name,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: textColor,
                  decoration: TextDecoration.underline,
                  decorationColor: textColor.withAlpha(140),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBubble(
    IncidentComment comment, {
    required bool isMine,
    required bool showAvatar,
    required bool canEdit,
    required bool canDelete,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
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
        padding: const EdgeInsets.only(top: 6, bottom: 2, right: 60),
        child: Container(
          key: Key('chat_hidden_placeholder_${comment.id}'),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
                size: 15,
                color: onSurface.withAlpha(125),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  'Сообщение скрыто',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: onSurface.withAlpha(140),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              InkWell(
                key: Key('chat_reveal_btn_${comment.id}'),
                onTap: () => setState(() => _temporarilyRevealedIds.add(comment.id)),
                child: Text(
                  'Показать',
                  style: TextStyle(
                    fontSize: 12.5,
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

    final isFailed = comment.isFailedLocal;
    final isPending = comment.isPendingLocal;

    final bubbleColor = isFailed
        ? red.withAlpha(isDark ? 70 : 35)
        : (isMine
            ? accent.withAlpha(isPending ? 210 : 255)
            : isDark
                ? colorScheme.surfaceContainerHighest
                : colorScheme.surface);

    final textColor = isFailed
        ? onSurface
        : (isMine ? Colors.white : onSurface);
    final nameColor = isMine ? Colors.white.withAlpha(200) : accent;
    final timeColor = isFailed
        ? red
        : (isMine ? Colors.white.withAlpha(180) : onSurface.withAlpha(110));
    final residentTextColor = isDark
        ? AppTheme.systemMint
        : (Color.lerp(AppTheme.systemMint, onSurface, 0.42) ?? AppTheme.systemMint);

    final canReport = !isMine && !isPending && !isFailed && comment.id > 0;
    final canCopy = comment.text.trim().isNotEmpty;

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

    final reportButton = canReport && AppTheme.isDesktopPlatform
        ? Tooltip(
            message: 'Пожаловаться администратору',
            child: InkWell(
              key: Key('chat_report_btn_${comment.id}'),
              onTap: () => _reportComment(comment),
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Icon(
                  Icons.flag_outlined,
                  size: 16,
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
              const SizedBox(width: 32),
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
                key: comment.localOutboxId != null
                    ? Key('chat_outbox_bubble_${comment.localOutboxId}')
                    : null,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: bubbleColor,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(18),
                    topRight: const Radius.circular(18),
                    bottomLeft: Radius.circular(isMine ? 18 : 4),
                    bottomRight: Radius.circular(isMine ? 4 : 18),
                  ),
                  border: isFailed
                      ? Border.all(color: red.withAlpha(140), width: 1)
                      : (isMine
                          ? null
                          : Border.all(
                              color: AppTheme.glassBorder(context),
                              width: 0.7,
                            )),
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
                        _buildAttachmentPreview(comment, textColor),
                      if (comment.text.isNotEmpty)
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
                        child: Wrap(
                          alignment: WrapAlignment.end,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          runSpacing: 4,
                          children: [
                            if (canCopy)
                              Tooltip(
                                message: 'Копировать сообщение',
                                child: InkWell(
                                  key: Key('chat_copy_btn_${comment.id}'),
                                  onTap: () => _copyComment(comment),
                                  borderRadius: BorderRadius.circular(10),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                    child: Icon(
                                      Icons.copy_rounded,
                                      size: 13.5,
                                      color: timeColor,
                                    ),
                                  ),
                                ),
                              ),
                            if (canEdit)
                              Tooltip(
                                message: 'Редактировать сообщение',
                                child: InkWell(
                                  key: Key('chat_edit_btn_${comment.id}'),
                                  onTap: () => _startEditing(comment),
                                  borderRadius: BorderRadius.circular(10),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                    child: Icon(
                                      Icons.edit_outlined,
                                      size: 13.5,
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
                                  fontSize: 10,
                                  fontStyle: FontStyle.italic,
                                  color: timeColor,
                                ),
                              ),
                              const SizedBox(width: 4),
                            ],
                            Text(
                              _formatTime(comment.createdAt),
                              style: TextStyle(
                                fontSize: 11,
                                color: timeColor,
                              ),
                            ),
                            if (isPending) ...[
                              const SizedBox(width: 4),
                              Icon(
                                Icons.schedule_rounded,
                                key: const Key('chat_pending_clock_icon'),
                                size: 12,
                                color: timeColor,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                'Ожидает отправки',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: timeColor,
                                ),
                              ),
                            ] else if (isFailed) ...[
                              const SizedBox(width: 4),
                              Icon(
                                Icons.error_outline_rounded,
                                key: const Key('chat_failed_error_icon'),
                                size: 13,
                                color: red,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                'Ошибка отправки',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: red,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (isFailed && comment.localOutboxId != null) ...[
                        if (comment.localOutboxError != null &&
                            comment.localOutboxError!.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            comment.localOutboxError!,
                            style: TextStyle(fontSize: 11.5, color: red),
                          ),
                        ],
                        const SizedBox(height: 6),
                        Wrap(
                          runSpacing: 6,
                          children: [
                            TextButton.icon(
                              key: Key('chat_retry_${comment.localOutboxId}'),
                              onPressed: () => ref
                                  .read(incidentChatProvider(widget.incidentId).notifier)
                                  .retryPendingMessage(comment.localOutboxId!),
                              icon: const Icon(Icons.refresh_rounded, size: 14),
                              label: const Text('Повторить', style: TextStyle(fontSize: 12)),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                            ),
                            const SizedBox(width: 6),
                            TextButton.icon(
                              key: Key('chat_delete_${comment.localOutboxId}'),
                              onPressed: () => ref
                                  .read(incidentChatProvider(widget.incidentId).notifier)
                                  .deletePendingMessage(comment.localOutboxId!),
                              icon: Icon(Icons.delete_outline_rounded, size: 14, color: red),
                              label: Text('Удалить', style: TextStyle(fontSize: 12, color: red)),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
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

  Widget _buildEditingBanner(Color accent, Color onSurface) {
    final editing = _editingComment!;
    return Container(
      key: const Key('chat_editing_banner'),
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
            key: const Key('chat_edit_cancel_btn'),
            tooltip: 'Отменить редактирование',
            onPressed: _sending ? null : _cancelEditing,
            icon: Icon(Icons.close_rounded, size: 18, color: onSurface.withAlpha(160)),
            constraints: const BoxConstraints.tightFor(width: 30, height: 30),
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
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (canCopy)
                  ListTile(
                    key: const ValueKey('chat_action_copy'),
                    leading: Icon(Icons.copy_rounded, color: AppTheme.accent(ctx)),
                    title: const Text('Копировать текст'),
                    onTap: () => Navigator.pop(ctx, 'copy'),
                  ),
                if (canEdit)
                  ListTile(
                    key: const ValueKey('chat_action_edit'),
                    leading: Icon(Icons.edit_outlined, color: AppTheme.accent(ctx)),
                    title: const Text('Редактировать сообщение'),
                    onTap: () => Navigator.pop(ctx, 'edit'),
                  ),
                if (canReport)
                  ListTile(
                    key: const ValueKey('chat_action_report'),
                    leading: Icon(Icons.flag_outlined, color: AppTheme.orange(ctx)),
                    title: const Text('Пожаловаться администратору'),
                    onTap: () => Navigator.pop(ctx, 'report'),
                  ),
                if (authorKey != null)
                  ListTile(
                    key: const ValueKey('chat_action_hide_user'),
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
                    key: const ValueKey('chat_action_delete'),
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

  Future<void> _confirmDelete(IncidentComment comment) async {
    final isLocalOnly = comment.isPendingLocal || comment.isFailedLocal;
    final confirmed = await showIosConfirmDialog(
      context,
      title: isLocalOnly ? 'Удалить неотправленное сообщение?' : 'Удалить сообщение?',
      message: isLocalOnly
          ? 'Сообщение будет удалено из локальной очереди и не отправится на сервер.'
          : 'Сообщение будет удалено у всех участников.',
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
    final attPath = _pendingAttachmentPath;
    final attBytes = _pendingAttachmentBytes;
    final attName = _pendingAttachmentName;
    if (text.isEmpty && attPath == null && attBytes == null) return;

    setState(() {
      _sending = true;
      _pendingAttachmentPath = null;
      _pendingAttachmentBytes = null;
      _pendingAttachmentName = null;
    });
    _restoringDraft = true;
    _controller.clear();
    _restoringDraft = false;
    _focusNode.requestFocus();

    try {
      final outcome = await ref
          .read(incidentChatProvider(widget.incidentId).notifier)
          .sendComment(
            text,
            attachmentPath: attPath,
            attachmentBytes: attBytes,
            attachmentName: attName,
          );
      await ChatDraftStorage.clear(
        organizationId: _orgId,
        incidentId: widget.incidentId,
      );
      if (outcome == WriteOutcome.queued && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Сохранено локально · отправится при появлении сети'),
            backgroundColor: AppTheme.orange(context),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      // Возвращаем текст и вложение при ошибке, чтобы ничего не пропало.
      if (!mounted) return;
      if (_controller.text.isEmpty && text.isNotEmpty) {
        _controller.text = text;
        _controller.selection = TextSelection.collapsed(offset: text.length);
      }
      if (attPath != null || attBytes != null) {
        setState(() {
          _pendingAttachmentPath = attPath;
          _pendingAttachmentBytes = attBytes;
          _pendingAttachmentName = attName;
        });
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

/// Общая прокрутка для чата в карточке и на отдельном экране.
class IncidentChatHistory extends StatefulWidget {
  const IncidentChatHistory({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    required this.padding,
    this.shrinkWrap = false,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsets padding;
  final bool shrinkWrap;

  @override
  State<IncidentChatHistory> createState() => _IncidentChatHistoryState();
}

class _IncidentChatHistoryState extends State<IncidentChatHistory> {
  final _scroll = ScrollController();
  var _nearEnd = true;
  var _pending = 0;
  int _scrollRequest = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _toEnd(animated: false);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    final nearEnd = _scroll.position.extentAfter <= 80;
    if (nearEnd == _nearEnd) return;
    setState(() {
      _nearEnd = nearEnd;
      if (nearEnd) _pending = 0;
    });
  }

  @override
  void didUpdateWidget(IncidentChatHistory oldWidget) {
    super.didUpdateWidget(oldWidget);
    final added = widget.itemCount - oldWidget.itemCount;
    if (added <= 0) return;
    if (_nearEnd) {
      _toEnd();
    } else {
      _pending += added;
    }
  }

  void _toEnd({bool animated = true}) {
    final request = ++_scrollRequest;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !_scroll.hasClients || request != _scrollRequest) return;
      final target = _scroll.position.maxScrollExtent;
      if (animated) {
        await _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      } else {
        _scroll.jumpTo(target);
      }
      // Пока длинное сообщение ещё не построено, ListView только оценивает
      // его высоту. Уточняем конец после раскладки, если читатель не ушёл.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients || request != _scrollRequest) return;
        final pos = _scroll.position;
        if (pos.extentAfter > 1) _scroll.jumpTo(pos.maxScrollExtent);
      });
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        NotificationListener<UserScrollNotification>(
          onNotification: (event) {
            if (event.depth == 0 && event.direction != ScrollDirection.idle) {
              ++_scrollRequest;
            }
            return false;
          },
          child: ListView.builder(
            controller: _scroll,
            shrinkWrap: widget.shrinkWrap,
            padding: widget.padding,
            itemCount: widget.itemCount,
            itemBuilder: widget.itemBuilder,
          ),
        ),
        if (!_nearEnd)
          Positioned(
            right: 12,
            bottom: 12,
            child: FilledButton.tonalIcon(
              key: const Key('chat_jump_to_latest_btn'),
              onPressed: _toEnd,
              icon: const Icon(Icons.arrow_downward_rounded, size: 16),
              label: Text(_pending > 0 ? 'Новые ($_pending)' : 'В конец'),
            ),
          ),
      ],
    );
  }
}
