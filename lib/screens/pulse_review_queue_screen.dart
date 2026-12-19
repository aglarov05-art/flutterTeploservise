import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/permission_key.dart';
import '../models/pulse_review.dart';
import '../providers/connectivity_provider.dart';
import '../services/permission_service.dart';
import '../services/pulse_review_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';

/// Очередь ручного разбора обращений Pulse AI v2.
class PulseReviewQueueScreen extends ConsumerStatefulWidget {
  const PulseReviewQueueScreen({
    super.key,
    this.initialState = 'open',
    this.onOpenConversation,
    this.onOpenGroupChat,
  });

  final String initialState;
  final ValueChanged<int>? onOpenConversation;
  final ValueChanged<int>? onOpenGroupChat;

  @override
  ConsumerState<PulseReviewQueueScreen> createState() =>
      _PulseReviewQueueScreenState();
}

class _PulseReviewQueueScreenState extends ConsumerState<PulseReviewQueueScreen>
    with RealtimeScreenMixin<PulseReviewQueueScreen> {
  late String _tab; // open | accepted | completed
  int _sessionGeneration = TenantService.sessionGeneration;
  CancelToken? _loadToken;
  int _loadVersion = 0;

  List<PulseReviewTask> _items = const [];
  PulseReviewSummary? _summary;
  bool _hasMore = false;
  bool _loading = true;
  bool _releasingStale = false;
  bool _unavailable = false;
  String? _error;
  final Set<int> _busyTaskIds = {};

  @override
  void initState() {
    super.initState();
    _tab = switch (widget.initialState) {
      'accepted' || 'completed' => widget.initialState,
      _ => 'open',
    };

    ref.listenManual(currentOrganizationProvider, (prev, next) {
      if (prev != next) _handleSessionChanged();
    });
    ref.listenManual(permissionStateProvider, (_, rights) {
      if (!rights.hasPermission(PermissionKey.announcementRead)) {
        _resetState(error: 'Недостаточно прав для просмотра очереди Pulse AI.');
      }
    });

    subscribeRealtime(
      const {'pulse_review', 'pulse_reviews'},
      readsFromServer: true,
      onEvents: (events) {
        if (!mounted) return;
        if (_sessionGeneration != TenantService.sessionGeneration) {
          _handleSessionChanged();
          return;
        }
        final relevant = events.any(
          (event) =>
              event.isSystemReload ||
              TenantService.belongsToCurrentOrg(event.organizationId),
        );
        if (!relevant) return;
        unawaited(_load(silent: true));
      },
    );

    _load();
  }

  @override
  void dispose() {
    _loadToken?.cancel();
    super.dispose();
  }

  void _handleSessionChanged() {
    _loadToken?.cancel();
    _loadToken = null;
    ref.read(pulseReviewServiceProvider).clearCache();
    _sessionGeneration = TenantService.sessionGeneration;
    if (!mounted) return;
    setState(() {
      _items = const [];
      _summary = null;
      _hasMore = false;
      _busyTaskIds.clear();
      _releasingStale = false;
      _unavailable = false;
      _error = null;
      _loading = true;
    });
    _load();
  }

  void _resetState({String? error}) {
    _loadToken?.cancel();
    _loadToken = null;
    if (!mounted) return;
    setState(() {
      _items = const [];
      _summary = null;
      _hasMore = false;
      _busyTaskIds.clear();
      _releasingStale = false;
      _loading = false;
      _unavailable = false;
      _error = error;
    });
  }

  Future<void> _load({bool silent = false}) async {
    if (!mounted) return;
    if (_sessionGeneration != TenantService.sessionGeneration) {
      _handleSessionChanged();
      return;
    }
    final perms = ref.read(permissionStateProvider);
    if (!perms.isLoaded || !perms.hasPermission(PermissionKey.announcementRead)) {
      _resetState(error: 'Недостаточно прав для просмотра очереди Pulse AI.');
      return;
    }
    if (ref.read(isOfflineProvider)) {
      setState(() {
        _loading = false;
        _error = 'Для работы с очередью Pulse AI нужно подключение к серверу.';
      });
      return;
    }

    _loadToken?.cancel();
    final token = CancelToken();
    _loadToken = token;
    final version = ++_loadVersion;
    final generation = _sessionGeneration;
    final tab = _tab;
    final service = ref.read(pulseReviewServiceProvider);

    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
        _unavailable = false;
      });
    }

    try {
      final queueFuture = service.fetchQueue(
        state: tab,
        offset: 0,
        limit: 50,
        cancelToken: token,
      );
      final summaryFuture = service
          .fetchSummary(cancelToken: token)
          .then<PulseReviewSummary?>((value) => value)
          .catchError((Object err) {
            if (PulseReviewService.isUnavailable(err)) return null;
            return null;
          });

      final page = await queueFuture;
      final summary = await summaryFuture;
      if (!mounted || token.isCancelled || version != _loadVersion) return;
      if (generation != TenantService.sessionGeneration) {
        _handleSessionChanged();
        return;
      }
      setState(() {
        _items = page.items;
        _hasMore = page.hasMore;
        _summary = summary ?? page.summary ?? _summary;
        _loading = false;
        _unavailable = false;
        _error = null;
      });
    } catch (err) {
      if (!mounted || token.isCancelled || version != _loadVersion) return;
      if (err is PulseReviewSessionChangedException ||
          generation != TenantService.sessionGeneration) {
        _handleSessionChanged();
        return;
      }
      if (PulseReviewService.isUnavailable(err)) {
        setState(() {
          _items = const [];
          _summary = null;
          _hasMore = false;
          _loading = false;
          _unavailable = true;
          _error = null;
        });
        return;
      }
      setState(() {
        _loading = false;
        _unavailable = false;
        if (!silent || _items.isEmpty) {
          _error = PulseReviewService.errorMessage(err);
        }
      });
    }
  }

  Future<void> _runAction<T>(
    PulseReviewTask task,
    Future<T> Function(PulseReviewService service) action, {
    required String Function(T result) successMessage,
  }) async {
    if (_busyTaskIds.contains(task.id)) return;
    if (_sessionGeneration != TenantService.sessionGeneration) {
      _handleSessionChanged();
      return;
    }
    final generation = _sessionGeneration;
    setState(() => _busyTaskIds.add(task.id));
    try {
      final result = await action(ref.read(pulseReviewServiceProvider));
      if (!mounted) return;
      if (generation != TenantService.sessionGeneration) {
        _handleSessionChanged();
        return;
      }
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(successMessage(result))));
      await _load(silent: true);
    } catch (err) {
      if (!mounted) return;
      if (err is PulseReviewSessionChangedException ||
          generation != TenantService.sessionGeneration) {
        _handleSessionChanged();
        return;
      }
      final message = PulseReviewService.isConflict(err)
          ? '${PulseReviewService.errorMessage(err)} Очередь обновлена.'
          : PulseReviewService.errorMessage(err);
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      if (PulseReviewService.isConflict(err) ||
          PulseReviewService.isUnavailable(err)) {
        await _load(silent: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busyTaskIds.remove(task.id));
      }
    }
  }

  Future<void> _releaseStale() async {
    if (_releasingStale || _loading) return;
    if (_sessionGeneration != TenantService.sessionGeneration) {
      _handleSessionChanged();
      return;
    }
    if (ref.read(isOfflineProvider)) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: const Text(
              'Для освобождения заданий нужно подключение к серверу.',
            ),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      return;
    }
    final generation = _sessionGeneration;
    setState(() => _releasingStale = true);
    try {
      final result = await ref.read(pulseReviewServiceProvider).releaseStale();
      if (!mounted) return;
      if (generation != TenantService.sessionGeneration) {
        _handleSessionChanged();
        return;
      }
      final message = result.releasedCount > 0
          ? 'Возвращено в очередь: ${result.releasedCount}'
          : 'Зависших заданий сверх SLA нет.';
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(message)));
      await _load(silent: true);
    } catch (err) {
      if (!mounted) return;
      if (err is PulseReviewSessionChangedException ||
          generation != TenantService.sessionGeneration) {
        _handleSessionChanged();
        return;
      }
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(PulseReviewService.errorMessage(err)),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      if (PulseReviewService.isConflict(err) ||
          PulseReviewService.isUnavailable(err)) {
        await _load(silent: true);
      }
    } finally {
      if (mounted) setState(() => _releasingStale = false);
    }
  }

  void _selectTab(String next) {
    if (_tab == next) return;
    setState(() {
      _tab = next;
      _items = const [];
      _hasMore = false;
      _error = null;
    });
    _load();
  }

  Color _priorityColor(BuildContext context, PulseReviewPriority? priority) =>
      switch (priority) {
        PulseReviewPriority.p0 => const Color(0xFFD92D20),
        PulseReviewPriority.p1 => const Color(0xFFEA580C),
        PulseReviewPriority.p2 => const Color(0xFFD97706),
        PulseReviewPriority.p3 ||
        PulseReviewPriority.p4 ||
        null => Theme.of(context).colorScheme.onSurfaceVariant,
      };

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canManage = perms.hasPermission(PermissionKey.announcementCreate);
    final isAdmin = perms.isAdmin;
    final theme = Theme.of(context);
    final summary = _summary;

    final segments = <String, String>{
      'open': summary != null && summary.openCount > 0
          ? 'Открытые · ${summary.openCount}'
          : 'Открытые',
      'accepted': summary != null && summary.acceptedCount > 0
          ? 'В работе · ${summary.acceptedCount}'
          : 'В работе',
      'completed': 'Завершённые',
    };

    return Scaffold(
      appBar: AppBar(
        title: const Text('Очередь Pulse AI'),
        actions: [
          if (isAdmin && canManage && !_unavailable) ...[
            IosCircleIconButton(
              key: const Key('pulse_review_release_stale_btn'),
              icon: Icons.restore_rounded,
              tooltip: 'Освободить зависшие по SLA',
              onPressed: _loading || _releasingStale ? null : _releaseStale,
            ),
            const SizedBox(width: 6),
          ],
          IosCircleIconButton(
            key: const Key('pulse_review_refresh_btn'),
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить очередь',
            onPressed: _loading || _releasingStale ? null : () => _load(),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          maxWidth: 840,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (summary != null && !_unavailable)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                  child: _SummaryStrip(summary: summary),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                child: IosSegmentedControl<String>(
                  key: const Key('pulse_review_tabs'),
                  segments: segments,
                  selected: _tab,
                  onChanged: _selectTab,
                ),
              ),
              Expanded(
                child: _buildBody(
                  theme: theme,
                  canManage: canManage,
                  isAdmin: isAdmin,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody({
    required ThemeData theme,
    required bool canManage,
    required bool isAdmin,
  }) {
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_unavailable) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.pause_circle_outline_rounded,
                size: 44,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(
                'Очередь Pulse AI недоступна для этой организации.',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                'Функция активна только при включённом Pulse AI v2 или открытых заданиях.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      );
    }
    if (_error != null && _items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.error),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () => _load(),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      final emptyMessage = switch (_tab) {
        'accepted' => 'Нет заданий в работе.',
        'completed' => 'Нет завершённых заданий.',
        _ => 'Нет открытых заданий Pulse AI.',
      };
      return RefreshIndicator(
        onRefresh: () => _load(),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 48),
            Icon(
              Icons.check_circle_outline_rounded,
              size: 44,
              color: AppTheme.green(context),
            ),
            const SizedBox(height: 12),
            Text(
              emptyMessage,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(),
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        itemCount: _items.length + (_hasMore ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          if (index >= _items.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Показаны первые ${_items.length} заданий. Обработайте текущие и обновите список.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            );
          }
          final task = _items[index];
          return _buildTaskCard(
            task: task,
            theme: theme,
            canManage: canManage,
            isAdmin: isAdmin,
          );
        },
      ),
    );
  }

  Widget _buildTaskCard({
    required PulseReviewTask task,
    required ThemeData theme,
    required bool canManage,
    required bool isAdmin,
  }) {
    final busy = _busyTaskIds.contains(task.id);
    final priorityColor = _priorityColor(context, task.priority);
    final canRelease = canManage && task.isAccepted && (task.isMine || isAdmin);
    final canComplete = canManage && task.isAccepted && task.isMine;
    final isDm = task.channel == 'dm';
    final chatId = task.chatId;
    final openChatCallback = chatId == null
        ? null
        : isDm
        ? widget.onOpenConversation
        : widget.onOpenGroupChat;
    final showActions =
        openChatCallback != null ||
        (canManage &&
            task.isOpen &&
            (task.isPending || canRelease || canComplete));

    return Card(
      key: ValueKey('pulse_review_card_${task.id}'),
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: task.slaBreached || task.priority == PulseReviewPriority.p0
              ? const Color(0xFFD92D20).withValues(alpha: 0.45)
              : theme.colorScheme.outlineVariant,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (task.priority case final priority?)
                  _Pill(
                    key: ValueKey('pulse_review_priority_${task.id}'),
                    label: '${priority.apiValue} · ${priority.label}',
                    color: priorityColor,
                  ),
                _Pill(
                  label: task.status.label,
                  color: task.isCompleted
                      ? AppTheme.green(context)
                      : task.isAccepted
                      ? AppTheme.accent(context)
                      : theme.colorScheme.onSurfaceVariant,
                ),
                if (task.isMine && !task.isCompleted)
                  _Pill(label: 'Моё', color: AppTheme.accent(context)),
                if (task.slaBreached)
                  _Pill(
                    key: ValueKey('pulse_review_sla_breach_${task.id}'),
                    label: 'SLA нарушен · ${task.ageLabel}',
                    color: const Color(0xFFD92D20),
                  )
                else
                  Text(
                    'Возраст: ${task.ageLabel}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(task.reasonLabel, style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              [
                task.channelLabel,
                if (task.chatId != null) 'Чат #${task.chatId}',
                'Сообщений: ${task.messageIds.length}',
                'Задание #${task.id}',
              ].join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (task.technicalError != null &&
                task.technicalError!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'Код: ${task.technicalError}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            if (showActions) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (openChatCallback != null && chatId != null)
                    OutlinedButton.icon(
                      key: ValueKey('pulse_review_open_chat_${task.id}'),
                      onPressed: busy ? null : () => openChatCallback(chatId),
                      icon: Icon(
                        isDm ? Icons.chat_outlined : Icons.groups_outlined,
                        size: 18,
                      ),
                      label: Text(isDm ? 'Открыть диалог' : 'Открыть группу'),
                    ),
                  if (canManage && task.isOpen && task.isPending)
                    FilledButton.icon(
                      key: ValueKey('pulse_review_accept_${task.id}'),
                      onPressed: busy
                          ? null
                          : () => _runAction<PulseReviewTask>(
                              task,
                              (service) => service.accept(task.id),
                              successMessage: (_) =>
                                  'Задание #${task.id} принято в работу.',
                            ),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: const Text('Принять'),
                    ),
                  if (canRelease)
                    OutlinedButton.icon(
                      key: ValueKey('pulse_review_release_${task.id}'),
                      onPressed: busy
                          ? null
                          : () => _runAction<PulseReviewTask>(
                              task,
                              (service) => service.release(
                                task.id,
                                force: isAdmin && !task.isMine,
                              ),
                              successMessage: (_) =>
                                  'Задание #${task.id} возвращено в очередь.',
                            ),
                      icon: const Icon(Icons.undo_rounded, size: 18),
                      label: const Text('Вернуть в очередь'),
                    ),
                  if (canComplete)
                    FilledButton.tonalIcon(
                      key: ValueKey('pulse_review_complete_${task.id}'),
                      onPressed: busy
                          ? null
                          : () => _runAction<PulseReviewCompleteResult>(
                              task,
                              (service) => service.complete(task.id),
                              successMessage: (res) => isDm
                                  ? (res.botResumed
                                        ? 'Задание #${task.id} завершено, пауза бота снята.'
                                        : 'Задание #${task.id} завершено. Бот остаётся на паузе.')
                                  : 'Задание #${task.id} завершено.',
                            ),
                      icon: const Icon(Icons.check_rounded, size: 18),
                      label: const Text('Завершить'),
                    ),
                  if (canComplete && isDm)
                    OutlinedButton.icon(
                      key: ValueKey('pulse_review_complete_resume_${task.id}'),
                      onPressed: busy
                          ? null
                          : () => _runAction<PulseReviewCompleteResult>(
                              task,
                              (service) => service.complete(
                                task.id,
                                resumeBot: true,
                              ),
                              successMessage: (res) => res.botResumed
                                  ? 'Задание #${task.id} завершено, пауза бота снята.'
                                  : 'Задание #${task.id} завершено. Бот остаётся на паузе.',
                            ),
                      icon: const Icon(Icons.smart_toy_outlined, size: 18),
                      label: const Text('Завершить и возобновить бота'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SummaryStrip extends StatelessWidget {
  const _SummaryStrip({required this.summary});

  final PulseReviewSummary summary;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Wrap(
      key: const Key('pulse_review_summary_strip'),
      spacing: 8,
      runSpacing: 6,
      children: [
        _Pill(label: 'Открыто: ${summary.openCount}', color: muted),
        _Pill(label: 'Ожидают: ${summary.pendingCount}', color: muted),
        if (summary.p0Count > 0)
          _Pill(
            label: 'P0: ${summary.p0Count}',
            color: const Color(0xFFD92D20),
          ),
        if (summary.p1Count > 0)
          _Pill(
            label: 'P1: ${summary.p1Count}',
            color: const Color(0xFFEA580C),
          ),
        if (summary.slaBreachedCount > 0)
          _Pill(
            label: 'SLA нарушен: ${summary.slaBreachedCount}',
            color: const Color(0xFFD92D20),
          ),
      ],
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: color.withValues(alpha: 0.35)),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}
