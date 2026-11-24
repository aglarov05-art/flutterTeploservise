import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:uuid/uuid.dart';
import '../database/database.dart';
import '../models/permission_key.dart';
import '../repositories/offline_outbox_repository.dart';
import '../services/base_api_service.dart';
import '../services/file_export_helper.dart';
import '../services/offline_cache_interceptor.dart';
import '../services/offline_cache_store.dart';
import '../services/outbox_sync_service.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../utils/cp1251.dart';
import '../utils/error_message_mapper.dart';
import '../utils/gost_qr_builder.dart';
import '../utils/network_errors.dart';
import '../widgets/ios_ui.dart';
import '../widgets/resilient_ui.dart';
import '../widgets/sync_center_sheet.dart';
import 'cashier_help_screen.dart';
import 'pd_extra_screen.dart';
import '../utils/pdf_qr.dart';

/// Экран деталей платёжного документа — рабочее место кассира
class CashierDetailScreen extends ConsumerStatefulWidget {
  final int docId;
  const CashierDetailScreen({super.key, required this.docId});

  @override
  ConsumerState<CashierDetailScreen> createState() => _CashierDetailScreenState();
}

class _CashierDetailScreenState extends ConsumerState<CashierDetailScreen> {
  Map<String, dynamic>? _details;
  /// Строки из второго XLS по этому лицевому счёту (может быть пусто).
  List<Map<String, dynamic>> _xlsDetails = const [];
  bool _isLoading = true;
  String? _error;
  bool _isNetworkError = false;
  bool _servedFromCache = false;
  DateTime? _cachedAt;
  ProviderSubscription<AsyncValue<OutboxSyncActivity>>? _outboxSyncSub;
  /// id документов, у которых раскрыта расшифровка баланса в истории
  final Set<int> _expandedPeriods = {};
  /// Вид финансовой истории: true — по событиям (выписка), false — по месяцам.
  /// По событиям по умолчанию: месячная сводка не отвечает на вопрос «откуда
  /// долг» — баланс в ней это накопительный итог, а не арифметика строки.
  bool _ledgerView = true;

  @override
  void initState() {
    super.initState();
    _loadDetails();
    // Как только офлайн-очередь кассы дослала платежи на сервер, тихо
    // перечитываем карточку: локальные оптимистичные записи заменяются серверными.
    _outboxSyncSub = ref.listenManual<AsyncValue<OutboxSyncActivity>>(
      outboxSyncActivityProvider,
      (prev, next) {
        final act = next.value;
        if (act != null && !act.isSyncing && act.lastSyncedCount > 0 && mounted) {
          _loadDetails(silent: true);
        }
      },
    );
  }

  @override
  void dispose() {
    _outboxSyncSub?.close();
    super.dispose();
  }

  Future<void> _loadDetails({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
        _isNetworkError = false;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/payment-documents/${widget.docId}/details');
      if (!mounted) return;
      final fromCache = resp.extra[offlineCacheExtraKey] == true;
      final savedAtRaw = resp.extra[offlineCacheSavedAtExtraKey]?.toString();
      setState(() {
        _details = Map<String, dynamic>.from(resp.data as Map);
        _servedFromCache = fromCache;
        _cachedAt = savedAtRaw != null ? DateTime.tryParse(savedAtRaw) : null;
        _error = null;
        _isNetworkError = false;
        _isLoading = false;
      });
      _loadXlsDetails();
    } catch (e) {
      if (!mounted) return;
      if (silent && _details != null) return;
      setState(() {
        _error = ErrorMessageMapper.map(e);
        _isNetworkError = isNetworkError(e);
        _isLoading = false;
      });
    }
  }

  /// Детализация из второго XLS (2BD9GISTOODN): площадь, жильцы, тариф,
  /// период и суммы оплат, ОДН отдельно.
  ///
  /// Загружается отдельным запросом и молча пропускается при ошибке:
  /// у большинства документов этих строк нет (второй файл
  /// необязателен), и падать из-за их отсутствия экран не должен.
  Future<void> _loadXlsDetails() async {
    final accountId = _details?['account_id'];
    if (accountId == null) return;
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/import/xls-details/$accountId');
      if (!mounted) return;
      final rows = (resp.data as List?)?.cast<Map<String, dynamic>>() ?? [];
      setState(() => _xlsDetails = rows);
    } catch (_) {
      // нет прав или нет данных — блок просто не показываем
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Карточка документа'),
        actions: [
          const CashierOutboxHeaderChip(),
          IosCircleIconButton(
            icon: Icons.help_outline_rounded,
            tooltip: 'Инструкция',
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const CashierHelpScreen())),
          ),
          const SizedBox(width: 6),
          // Дополнительные листы шаблона ГИС: неустойки, ДПД,
          // составляющие стоимости электроэнергии, платёжные реквизиты.
          IosCircleIconButton(
            icon: Icons.playlist_add_rounded,
            tooltip: 'Сведения для ГИС ЖКХ',
            onPressed: _details == null ? null : _openGisExtras,
          ),
          if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.accountCreate)) ...[
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.delete_outline_rounded,
              iconColor: AppTheme.red(context),
              tooltip: 'Удалить документ',
              onPressed: _details == null ? null : _deleteDocument,
            ),
          ],
          const SizedBox(width: 6),
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _loadDetails,
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? (_isNetworkError
                  ? OfflineEmptyStateCard(
                      message: _error,
                      onRetry: _loadDetails,
                    )
                  : IosEmptyState(
                      icon: Icons.error_outline_rounded,
                      iconColor: AppTheme.red(context),
                      title: 'Не удалось загрузить документ',
                      subtitle: _error!,
                      action: FilledButton.icon(
                        onPressed: _loadDetails,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Повторить'),
                      ),
                    ))
              : _buildContent(theme),
    );
  }

  /// Серверная PDF-квитанция по документу (GET /receipts/preview/{doc_id}).
  Future<void> _downloadServerReceiptPreview() async {
    try {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('📄 Формирование PDF-квитанции...'), duration: Duration(seconds: 2)),
      );
      final dio = ref.read(dioProvider);
      final resp = await dio.get(
        '/receipts/preview/${widget.docId}',
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(minutes: 2),
        ),
      );
      final bytes = resp.data as List<int>;
      final fileName = 'receipt_${widget.docId}.pdf';
      final tmpDir = await getTemporaryDirectory();
      final tmpFile = File('${tmpDir.path}/$fileName');
      await tmpFile.writeAsBytes(bytes);

      final savedPath = await FileExportHelper.exportFile(
        sourceFile: tmpFile,
        fileName: fileName,
        mimeType: 'application/pdf',
        subject: 'Квитанция №${widget.docId}',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(savedPath != null ? '✅ Сохранено: $savedPath' : '✅ Квитанция готова'),
          backgroundColor: AppTheme.green(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось сформировать квитанцию: ${ErrorMessageMapper.map(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  /// Удаление текущего платёжного документа (DELETE /payment-documents/{doc_id}).
  Future<void> _deleteDocument() async {
    final doc = _details ?? const {};
    final accNum = doc['account_number']?.toString() ?? '';
    final period = doc['period_date']?.toString() ?? '';
    final ok = await showIosConfirmDialog(
      context,
      title: 'Удалить платёжный документ?',
      message: 'Документ №${widget.docId}'
          '${accNum.isNotEmpty ? ' (Л/С $accNum' : ''}'
          '${period.isNotEmpty ? ', период $period)' : (accNum.isNotEmpty ? ')' : '')} '
          'будет удалён безвозвратно.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!ok || !mounted) return;

    try {
      await ref.read(dioProvider).delete(
        '/payment-documents/${widget.docId}',
        options: Options(headers: {'Idempotency-Key': const Uuid().v4()}),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: const Text('✅ Документ удалён'), backgroundColor: AppTheme.green(context)),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось удалить документ: ${ErrorMessageMapper.map(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  /// Дополнительные сведения ПД для шаблона ГИС.
  void _openGisExtras() {
    final doc = _details ?? const {};
    final period = doc['period_label'] ?? doc['period_date'] ?? '';
    final account = doc['account_number'] ?? doc['account'] ?? '';
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => PdExtraScreen(
        documentId: widget.docId,
        documentTitle: [account, period]
            .where((e) => '$e'.isNotEmpty)
            .join(' · '),
        pdType: doc['gis_pd_type'] as String?,
      ),
    ));
  }

  Widget _buildContent(ThemeData theme) {
    final d = _details!;
    final services = d['services'] as List? ?? [];
    final totals = Map<String, dynamic>.from(d['totals'] as Map? ?? {});
    final pendingOps =
        ref.watch(outboxDocItemsProvider(widget.docId)).value ?? const <OfflineOutboxDb>[];

    // Optimistic UI: учитываем локально принятые офлайн-платежи по этому документу
    final pendingPaidSum = _pendingPaymentSum(pendingOps);
    if (pendingPaidSum > 0.001) {
      totals['paid'] = ((totals['paid'] as num?)?.toDouble() ?? 0.0) + pendingPaidSum;
      totals['debt_end'] = ((totals['debt_end'] as num?)?.toDouble() ?? 0.0) - pendingPaidSum;
    }

    return LayoutBuilder(builder: (context, constraints) {
      final isWide = constraints.maxWidth > 800;
      final padding = isWide ? 24.0 : 12.0;

      final freshnessCard = _servedFromCache
          ? OfflineFreshnessBadge(cachedAt: _cachedAt, onRefresh: _loadDetails)
          : null;
      final pendingOutboxCard =
          pendingOps.isNotEmpty ? _buildPendingOutboxCard(theme, pendingOps) : null;
      final headerCard = _buildHeader(theme, d, totals, isWide, pendingPaidSum: pendingPaidSum);
      final residentCard = _buildResidentCard(theme, d);
      final tableCard = _buildServiceTable(theme, services, totals, isWide, pendingPaidSum: pendingPaidSum);
      final actionsCard = _buildActions(theme, isWide);
      final periodHistoryCard = _buildPeriodHistory(theme, d);
      final xlsCard = _buildXlsDetailsCard(theme);

      if (isWide) {
        // ═══ Desktop: 2 колонки ═══
        return RefreshIndicator(
          onRefresh: _loadDetails,
          child: SingleChildScrollView(
            padding: EdgeInsets.all(padding),
            child: Center(
              child: IosAdaptiveBody(
                child: Column(children: [
                  ?freshnessCard,
                  if (pendingOutboxCard != null) ...[
                    pendingOutboxCard,
                    const SizedBox(height: 10),
                  ],
                  headerCard,
                  residentCard,
                  const SizedBox(height: 16),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Левая — таблица + история
                      Expanded(flex: 3, child: Column(children: [
                        tableCard,
                        if (xlsCard != null) ...[
                          const SizedBox(height: 16),
                          xlsCard,
                        ],
                        const SizedBox(height: 16),
                        periodHistoryCard,
                      ])),
                      const SizedBox(width: 16),
                      // Правая — действия
                      Expanded(flex: 2, child: actionsCard),
                    ],
                  ),
                ]),
              ),
            ),
          ),
        );
      } else {
        // ═══ Mobile: 1 колонка ═══
        return RefreshIndicator(
          onRefresh: _loadDetails,
          child: Center(
            child: IosAdaptiveBody(
              child: ListView(
                padding: EdgeInsets.all(padding),
                children: [
                  ?freshnessCard,
                  if (pendingOutboxCard != null) ...[
                    pendingOutboxCard,
                    const SizedBox(height: 10),
                  ],
                  headerCard,
                  residentCard,
                  const SizedBox(height: 12),
                  tableCard,
                  if (xlsCard != null) ...[
                    const SizedBox(height: 12),
                    xlsCard,
                  ],
                  const SizedBox(height: 12),
                  actionsCard,
                  const SizedBox(height: 12),
                  periodHistoryCard,
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        );
      }
    });
  }

  double _pendingPaymentSum(List<OfflineOutboxDb> ops) {
    var sum = 0.0;
    for (final op in ops) {
      if (op.operationType == OutboxOperationType.cashierPayment ||
          op.operationType == OutboxOperationType.cashierPayAuto) {
        sum += (op.amount ?? 0.0);
      }
    }
    return sum;
  }

  /// Карточка Optimistic UI: платежи по этому документу, ожидающие отправки на сервер.
  Widget _buildPendingOutboxCard(ThemeData theme, List<OfflineOutboxDb> ops) {
    final cs = theme.colorScheme;
    final hasError = ops.any((o) => o.status == OutboxStatus.failedNeedsReview);
    final accentColor = hasError ? AppTheme.red(context) : AppTheme.orange(context);

    return InkWell(
      key: const Key('doc_pending_outbox_card'),
      onTap: () => showSyncCenterSheet(context),
      borderRadius: BorderRadius.circular(AppTheme.cardCornerRadius),
      child: IosGlassCard(
        tintColor: accentColor,
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IosSquircleIcon(
                  icon: hasError
                      ? Icons.sync_problem_rounded
                      : Icons.schedule_rounded,
                  color: accentColor,
                  size: 30,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    hasError
                        ? 'Операции требуют внимания (${ops.length})'
                        : 'Ожидает отправки (${ops.length})',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                IosStatusPill(
                  label: hasError ? 'Ошибка отправки' : 'Ожидает отправки',
                  color: accentColor,
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final op in ops)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Icon(
                      op.status == OutboxStatus.failedNeedsReview
                          ? Icons.error_outline_rounded
                          : (op.status == OutboxStatus.syncing
                              ? Icons.sync_rounded
                              : Icons.schedule_rounded),
                      size: 14,
                      color: op.status == OutboxStatus.failedNeedsReview
                          ? AppTheme.red(context)
                          : (op.status == OutboxStatus.syncing
                              ? AppTheme.accent(context)
                              : AppTheme.orange(context)),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            op.title,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: cs.onSurface.withAlpha(220),
                            ),
                          ),
                          Text(
                            op.status == OutboxStatus.syncing
                                ? 'Отправляется · ${_formatDateTime(op.clientCreatedAt.toLocal().toIso8601String())}'
                                : _formatDateTime(op.clientCreatedAt.toLocal().toIso8601String()),
                            style: TextStyle(
                              fontSize: 10.5,
                              color: cs.onSurface.withAlpha(140),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    TextButton(
                      key: Key('cancel_pending_outbox_${op.id}'),
                      onPressed: () => _confirmCancelLocalOutboxOp(op),
                      style: TextButton.styleFrom(
                        foregroundColor: AppTheme.red(context),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        'Отменить',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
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

  /// Локальная отмена ожидающего платежа из `offline_outbox` БЕЗ отправки `/undo`
  /// на несуществующий ID на сервере.
  Future<void> _confirmCancelLocalOutboxOp(OfflineOutboxDb op) async {
    final isSyncing = op.status == OutboxStatus.syncing;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            IosSquircleIcon(
              icon: isSyncing
                  ? Icons.warning_amber_rounded
                  : Icons.delete_outline_rounded,
              color: isSyncing ? AppTheme.orange(ctx) : AppTheme.red(ctx),
              size: 32,
            ),
            const SizedBox(width: 10),
            const Expanded(child: Text('Отменить платёж в очереди?')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              op.title,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            const SizedBox(height: 8),
            if (isSyncing) ...[
              Container(
                padding: const EdgeInsets.all(8),
                margin: const EdgeInsets.only(bottom: 8),
                decoration: BoxDecoration(
                  color: AppTheme.orange(ctx).withAlpha(25),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.orange(ctx).withAlpha(90)),
                ),
                child: Text(
                  'Внимание: эта запись сейчас отправляется на сервер. '
                  'Если сервер уже успел принять платёж, локальное удаление уберёт '
                  'её только из очереди — проверьте баланс после обновления.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.orange(ctx),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            const Text(
              'Запись ещё не подтверждена сервером и будет удалена локально из очереди отправки.',
              style: TextStyle(fontSize: 13, height: 1.4),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Назад'),
          ),
          FilledButton(
            key: const Key('confirm_cancel_local_outbox_btn'),
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить из очереди'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(offlineOutboxRepositoryProvider).deleteItem(op.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Платёж удалён из локальной очереди'),
        backgroundColor: AppTheme.orange(context),
      ),
    );
  }

  // ═══════ Шапка документа ═══════

  Widget _buildHeader(
    ThemeData theme,
    Map<String, dynamic> d,
    Map<String, dynamic> totals,
    bool isWide, {
    double pendingPaidSum = 0.0,
  }) {
    final totalDebt = (totals['debt_end'] as num?)?.toDouble() ?? 0;
    final debtColor = totalDebt > 0 ? AppTheme.red(context) : AppTheme.green(context);

    return IosGlassCard(
      tintColor: AppTheme.accent(context),
      padding: EdgeInsets.all(isWide ? 20 : 14),
      child: isWide
          ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: _headerInfo(theme, d)),
              const SizedBox(width: 24),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                _debtBadge(theme, totalDebt, debtColor, isWide, pendingPaidSum: pendingPaidSum),
                _advanceBadge(d),
              ]),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _headerInfo(theme, d),
              const SizedBox(height: 12),
              _debtBadge(theme, totalDebt, debtColor, isWide, pendingPaidSum: pendingPaidSum),
              _advanceBadge(d),
            ]),
    );
  }

  Widget _headerInfo(ThemeData theme, Map<String, dynamic> d) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        d['fio'] ?? '—',
        style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, fontSize: 19, letterSpacing: -0.3),
        maxLines: 2, overflow: TextOverflow.ellipsis,
      ),
      const SizedBox(height: 8),
      _infoRow(Icons.credit_card_rounded, d['account_number'] ?? '—', theme),
      const SizedBox(height: 4),
      _infoRow(Icons.location_on_rounded, d['address'] ?? d['location_name'] ?? '—', theme),
      const SizedBox(height: 4),
      _infoRow(Icons.calendar_today_rounded, _formatPeriod(d['period_date']), theme, bold: true),
      if (d['area'] != null) ...[
        const SizedBox(height: 4),
        _infoRow(Icons.square_foot_rounded, '${d['area']} м²', theme),
      ],
      if (d['cadastral_number'] != null && d['cadastral_number'].toString().isNotEmpty) ...[
        const SizedBox(height: 4),
        _infoRow(Icons.pin_rounded, 'Кадастр: ${d['cadastral_number']}', theme),
      ],
      if (d['rooms_count'] != null) ...[
        const SizedBox(height: 4),
        _infoRow(Icons.meeting_room_rounded, 'Комнат: ${d['rooms_count']}', theme),
      ],
    ]);
  }

  Widget _infoRow(IconData icon, String text, ThemeData theme, {bool bold = false}) {
    return Row(children: [
      Icon(icon, size: 15, color: theme.colorScheme.onSurface.withAlpha(140)),
      const SizedBox(width: 8),
      Expanded(child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(
        fontSize: 14,
        fontWeight: bold ? FontWeight.w600 : null,
      ))),
    ]);
  }

  // ═══════ Блок жильца (нанимателя) ═══════

  Widget _buildResidentCard(ThemeData theme, Map<String, dynamic> d) {
    final resident = d['resident'] as Map<String, dynamic>?;
    if (resident == null) return const SizedBox.shrink();

    final cs = theme.colorScheme;
    final fullName = resident['full_name'] ?? resident['username'] ?? 'Без имени';
    final phone = resident['phone_number']?.toString() ?? '';
    final email = resident['email']?.toString() ?? '';
    final isBlocked = resident['is_blocked'] == true;
    final color = isBlocked ? AppTheme.red(context) : AppTheme.green(context);
    final accent = AppTheme.accent(context);

    return IosGlassCard(
      tintColor: color,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: isBlocked ? Icons.person_off_rounded : Icons.person_rounded,
                color: color,
                size: 30,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Наниматель помещения',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: color,
                  ),
                ),
              ),
              if (isBlocked)
                IosStatusPill(
                  label: 'Заблокирован',
                  color: AppTheme.red(context),
                  icon: Icons.block_rounded,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            fullName,
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: cs.onSurface),
          ),
          if (phone.isNotEmpty) ...[
            const SizedBox(height: 4),
            Row(children: [
              Icon(Icons.phone_rounded, size: 14, color: accent),
              const SizedBox(width: 6),
              Text(phone, style: TextStyle(fontSize: 14, color: accent, fontWeight: FontWeight.w500)),
            ]),
          ],
          if (email.isNotEmpty) ...[
            const SizedBox(height: 4),
            Row(children: [
              Icon(Icons.email_outlined, size: 14, color: cs.onSurface.withAlpha(135)),
              const SizedBox(width: 6),
              Text(email, style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(155))),
            ]),
          ],
        ],
      ),
    );
  }

  Widget _debtBadge(
    ThemeData theme,
    double totalDebt,
    Color debtColor,
    bool isWide, {
    double pendingPaidSum = 0.0,
  }) {
    final orange = AppTheme.orange(context);
    return IosGlassCard(
      tintColor: debtColor,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      child: Column(
        crossAxisAlignment: isWide ? CrossAxisAlignment.end : CrossAxisAlignment.center,
        children: [
          Text('Итого долг', style: TextStyle(fontSize: 12, color: debtColor.withAlpha(210), fontWeight: FontWeight.w500)),
          const SizedBox(height: 3),
          Text(
            '${_fmt(totalDebt)} ₽',
            key: const Key('cashier_debt_badge_amount'),
            style: TextStyle(fontSize: isWide ? 26 : 23, fontWeight: FontWeight.w800, color: debtColor, letterSpacing: -0.4),
          ),
          if (pendingPaidSum > 0.001) ...[
            const SizedBox(height: 4),
            Text(
              '(с учётом ${_fmt(pendingPaidSum)} ₽ в очереди отправки)',
              key: const Key('cashier_debt_pending_note'),
              textAlign: isWide ? TextAlign.right : TextAlign.center,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: orange,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _advanceBadge(Map<String, dynamic> d) {
    final advance = d['advance'] as Map<String, dynamic>?;
    final available = (advance?['available'] as num?)?.toDouble() ?? 0;
    final appliedNow = (advance?['applied_now'] as num?)?.toDouble() ?? 0;
    if (available <= 0.01 && appliedNow <= 0.01) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final lines = <String>[
      if (available > 0.01) 'Аванс: ${_fmt(available)} ₽ — зачтётся при следующей оплате',
      if (appliedNow > 0.01) 'Зачтено авансом в этом периоде: ${_fmt(appliedNow)} ₽',
    ];

    return IosGlassCard(
      tintColor: AppTheme.systemMint,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.savings_rounded, size: 16, color: AppTheme.systemMint),
        const SizedBox(width: 8),
        Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final l in lines)
            Text(l, style: TextStyle(
              fontSize: 11.5, color: cs.onSurface.withAlpha(230), fontWeight: FontWeight.w600,
            )),
        ])),
      ]),
    );
  }

  // ═══════ Таблица услуг (адаптивная) ═══════

  Widget _buildServiceTable(
    ThemeData theme,
    List services,
    Map<String, dynamic> totals,
    bool isWide, {
    double pendingPaidSum = 0.0,
  }) {
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);

    return IosGlassCard(
      padding: EdgeInsets.all(isWide ? 16 : 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10, left: 4),
            child: Row(
              children: [
                IosSquircleIcon(icon: Icons.receipt_long_rounded, color: accent, size: 28),
                const SizedBox(width: 10),
                Text('Услуги', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: AppTheme.subtleFill(context),
              borderRadius: BorderRadius.circular(10),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
            child: Row(children: [
              Expanded(flex: isWide ? 3 : 2, child: Text('Услуга', style: _headerStyle(theme))),
              Expanded(flex: 2, child: Text('Д.нач', style: _headerStyle(theme), textAlign: TextAlign.right)),
              Expanded(flex: 2, child: Text('Начис.', style: _headerStyle(theme), textAlign: TextAlign.right)),
              Expanded(flex: 2, child: Text('Оплат.', style: _headerStyle(theme), textAlign: TextAlign.right)),
              Expanded(flex: 2, child: Text('Перер.', style: _headerStyle(theme), textAlign: TextAlign.right)),
              Expanded(flex: 2, child: Text('Д.кон', style: _headerStyle(theme), textAlign: TextAlign.right)),
            ]),
          ),
          const SizedBox(height: 2),
          ...services.map((s) => _serviceRow(theme, s, isWide)),
          IosGlassCard(
            tintColor: accent,
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Expanded(flex: isWide ? 3 : 2, child: Text('ИТОГО', style: _cellStyle(bold: true, size: isWide ? 14 : 12))),
                  Expanded(flex: 2, child: Text(_fmt(totals['debt_start']), style: _cellStyle(bold: true, size: isWide ? 14 : 12), textAlign: TextAlign.right)),
                  Expanded(flex: 2, child: Text(_fmt(totals['charged']), style: _cellStyle(bold: true, color: orange, size: isWide ? 14 : 12), textAlign: TextAlign.right)),
                  Expanded(flex: 2, child: Text(_fmt(totals['paid']), style: _cellStyle(bold: true, color: green, size: isWide ? 14 : 12), textAlign: TextAlign.right)),
                  Expanded(flex: 2, child: Text(_fmt(totals['recalc']), style: _cellStyle(bold: true, size: isWide ? 14 : 12), textAlign: TextAlign.right)),
                  Expanded(flex: 2, child: Text(
                    _fmt(totals['debt_end']),
                    style: _cellStyle(bold: true, color: (totals['debt_end'] ?? 0) > 0 ? red : green, size: isWide ? 15 : 13),
                    textAlign: TextAlign.right,
                  )),
                ]),
                if (pendingPaidSum > 0.001) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Оплаты и остаток указаны с учётом ${_fmt(pendingPaidSum)} ₽ в очереди отправки',
                    textAlign: TextAlign.right,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: orange),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _serviceRow(ThemeData theme, Map<String, dynamic> s, bool isWide) {
    final debtEnd = (s['debt_end'] as num?)?.toDouble() ?? 0;
    final fontSize = isWide ? 13.0 : 11.5;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: AppTheme.glassBorder(context))),
      ),
      child: Row(children: [
        Expanded(
          flex: isWide ? 3 : 2,
          child: Row(children: [
            Flexible(
              child: Text(s['label'] ?? '',
                  style: _cellStyle(size: fontSize),
                  overflow: TextOverflow.ellipsis),
            ),
            // Ответ портала по этой услуге — лист «Разделы 3-6», колонка
            // «Статус обработки». Приходит обратным импортом: без него
            // оператор видел только общий статус документа и не знал,
            // какая именно услуга его завалила.
            if ((s['gis_status'] as String?)?.isNotEmpty == true)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Tooltip(
                  message: 'ГИС ЖКХ: ${s['gis_status']}',
                  triggerMode: TooltipTriggerMode.tap,
                  child: Icon(
                    _gisStatusOk(s['gis_status'] as String)
                        ? Icons.cloud_done_outlined
                        : Icons.cloud_off_outlined,
                    size: fontSize + 3,
                    color: _gisStatusOk(s['gis_status'] as String)
                        ? green
                        : red,
                  ),
                ),
              ),
          ]),
        ),
        Expanded(flex: 2, child: Text(_fmt(s['debt_start']), style: _cellStyle(size: fontSize), textAlign: TextAlign.right)),
        Expanded(flex: 2, child: Text(_fmt(s['charged']), style: _cellStyle(color: orange, size: fontSize), textAlign: TextAlign.right)),
        Expanded(flex: 2, child: Text(_fmt(s['paid']), style: _cellStyle(color: green, size: fontSize), textAlign: TextAlign.right)),
        Expanded(flex: 2, child: Text(_fmt(s['recalc']), style: _cellStyle(
          color: (s['recalc'] ?? 0) < 0 ? green : ((s['recalc'] ?? 0) > 0 ? accent : null),
          size: fontSize,
        ), textAlign: TextAlign.right)),
        Expanded(flex: 2, child: Text(_fmt(s['debt_end']), style: _cellStyle(
          bold: true, color: debtEnd > 0 ? red : (debtEnd < 0 ? green : null),
          size: fontSize,
        ), textAlign: TextAlign.right)),
      ]),
    );
  }

  /// Портал принял строку услуги или вернул ошибку.
  ///
  /// Коды ошибок шаблонов всегда начинаются с трёх букв и цифр
  /// («INT021048», «FMT001308»); успешную обработку он пишет словами.
  bool _gisStatusOk(String status) =>
      !RegExp(r'^[A-Z]{3}\d{6}').hasMatch(status.trim());

  TextStyle _headerStyle(ThemeData theme) => TextStyle(
    fontSize: 11, fontWeight: FontWeight.w700,
    color: theme.colorScheme.onSurfaceVariant,
    letterSpacing: 0.3,
  );

  TextStyle _cellStyle({bool bold = false, Color? color, double size = 12}) => TextStyle(
    fontSize: size, fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
    color: color, fontFeatures: const [FontFeature.tabularFigures()],
  );

  // ═══════ История по месяцам ═══════

  /// Финансовая история ЛС: «По событиям» (выписка) / «По месяцам» (сводка).
  ///
  /// Раньше здесь была только месячная таблица, где «Баланс» — это debt_end
  /// документа, то есть накопительный итог, а не результат арифметики строки.
  /// Жилец видел «Начислено 1062, Оплачено 0, Баланс 19684» и не понимал,
  /// откуда 19684. Дат и сумм отдельных платежей не было вовсе.
  Widget _buildPeriodHistory(ThemeData theme, Map<String, dynamic> d) {
    final history = d['period_history'] as List? ?? [];
    final ledger = d['ledger'] as List? ?? [];
    if (history.length <= 1 && ledger.isEmpty) return const SizedBox.shrink();

    final accountingStart = d['accounting_start'] as Map<String, dynamic>?;
    final hasLedger = ledger.isNotEmpty;
    final showLedger = hasLedger && _ledgerView;
    final accent = AppTheme.accent(context);

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            IosSquircleIcon(icon: Icons.account_balance_wallet_rounded, color: accent, size: 28),
            const SizedBox(width: 10),
            Expanded(
              child: Text('Финансовая история',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            ),
            IosStatusPill(
              label: showLedger ? '${ledger.length} оп.' : '${history.length} пер.',
              color: accent,
            ),
          ]),
          if (hasLedger) ...[
            const SizedBox(height: 12),
            IosSegmentedControl<bool>(
              segments: const {
                true: 'По событиям',
                false: 'По месяцам',
              },
              selected: _ledgerView,
              onChanged: (v) => setState(() => _ledgerView = v),
            ),
          ],
          if (accountingStart != null) _accountingStartNote(theme, accountingStart),
          const SizedBox(height: 12),
          if (showLedger)
            _buildLedgerList(theme, ledger)
          else
            _buildMonthlyTable(theme, history),
        ],
      ),
    );
  }

  /// «Учёт ведётся с …» — честно, вместо выдуманных периодов. Если первый
  /// документ пришёл с долгом, он объясняется здесь, а не висит необъяснённым.
  Widget _accountingStartNote(ThemeData theme, Map<String, dynamic> start) {
    final orange = AppTheme.orange(context);
    final cs = theme.colorScheme;
    final opening = (start['opening_balance'] as num?)?.toDouble()
        ?? (start['opening_debt'] as num?)?.toDouble() ?? 0;
    final label = start['period_label'] as String? ?? '—';
    final String text;
    if (opening > 0.01) {
      text = 'Учёт в системе ведётся с $label. Входящий долг ${_fmt(opening)} ₽ '
          'накоплен ранее — данные за те периоды в систему не вносились.';
    } else if (opening < -0.01) {
      text = 'Учёт в системе ведётся с $label. Входящая переплата '
          '${_fmt(opening.abs())} ₽ сложилась ранее — данные за те периоды '
          'в систему не вносились.';
    } else {
      text = 'Учёт в системе ведётся с $label.';
    }

    return IosGlassCard(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      tintColor: orange,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.info_outline_rounded, size: 16, color: orange),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: TextStyle(
          fontSize: 12, height: 1.38, color: cs.onSurface.withAlpha(220),
        ))),
      ]),
    );
  }

  // ═══════ Вид «По месяцам» (сводка) ═══════

  Widget _buildMonthlyTable(ThemeData theme, List history) {
    final cs = theme.colorScheme;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    const months = ['', 'Янв', 'Фев', 'Мар', 'Апр', 'Май', 'Июн', 'Июл', 'Авг', 'Сен', 'Окт', 'Ноя', 'Дек'];

    String formatPeriod(String? iso) {
      if (iso == null) return '—';
      try {
        final dt = DateTime.parse(iso);
        return '${months[dt.month]} ${dt.year}';
      } catch (_) {
        return iso;
      }
    }

    return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Заголовок
            Container(
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(10),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(children: [
                const Expanded(flex: 3, child: Text('Период', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700))),
                // Долг на начало — то, что пришло из предыдущего месяца. Без
                // него формула строки не читается и «Баланс» выглядит
                // взявшимся из воздуха.
                const Expanded(flex: 2, child: Text('Долг.нач', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
                const Expanded(flex: 2, child: Text('Начис.', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
                const Expanded(flex: 2, child: Text('Перерасч.', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
                const Expanded(flex: 2, child: Text('Оплач.', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
                const Expanded(flex: 2, child: Text('Долг.кон', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
                const SizedBox(width: 24),
              ]),
            ),
            const SizedBox(height: 4),
            // Строки
            ...history.map((p) {
              final isCurrent = p['is_current'] == true;
              final docId = p['id'] as int?;
              // Баланс: > 0 — долг, < 0 — переплата, 0 — расчёт закрыт
              final balance = (p['balance'] as num?)?.toDouble()
                  ?? (p['debt_end'] as num?)?.toDouble() ?? 0;
              final recalc = (p['recalc'] as num?)?.toDouble() ?? 0;
              final prevBalance = (p['prev_balance'] as num?)?.toDouble() ?? 0;
              final isFirst = p['is_first'] == true;
              final isExpanded = docId != null && _expandedPeriods.contains(docId);
              final Color? balanceColor = balance > 0.01
                  ? red
                  : (balance < -0.01 ? green : null);

              return Column(children: [
              InkWell(
                onTap: isCurrent ? null : () {
                  // Навигация к карточке другого периода
                  final periodDocId = p['id'] as int?;
                  if (periodDocId != null) {
                    Navigator.pushReplacement(
                      context,
                      MaterialPageRoute(builder: (_) => CashierDetailScreen(docId: periodDocId)),
                    );
                  }
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: isCurrent ? accent.withAlpha(35) : null,
                    borderRadius: BorderRadius.circular(8),
                    border: isCurrent ? Border.all(color: accent.withAlpha(50)) : null,
                  ),
                  child: Row(children: [
                    Expanded(flex: 3, child: Row(children: [
                      if (isCurrent) Icon(Icons.arrow_right, size: 16, color: accent),
                      Text(
                        formatPeriod(p['period_date'] as String?),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                          color: isCurrent ? accent : null,
                        ),
                      ),
                    ])),
                    Expanded(flex: 2, child: Text(
                      _fmt(prevBalance),
                      style: TextStyle(
                        fontSize: 12,
                        color: prevBalance > 0.01 ? red : cs.onSurface.withAlpha(140),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                      textAlign: TextAlign.right,
                    )),
                    Expanded(flex: 2, child: Text(
                      _fmt(p['charged']),
                      style: TextStyle(fontSize: 12, color: orange, fontFeatures: const [FontFeature.tabularFigures()]),
                      textAlign: TextAlign.right,
                    )),
                    Expanded(flex: 2, child: Text(
                      recalc.abs() < 0.01 ? '—' : _fmt(recalc),
                      style: TextStyle(
                        fontSize: 12,
                        color: recalc.abs() < 0.01 ? cs.onSurface.withAlpha(120) : accent,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                      textAlign: TextAlign.right,
                    )),
                    Expanded(flex: 2, child: Text(
                      _fmt(p['paid']),
                      style: TextStyle(fontSize: 12, color: green, fontFeatures: const [FontFeature.tabularFigures()]),
                      textAlign: TextAlign.right,
                    )),
                    Expanded(flex: 2, child: Text(
                      _fmt(balance),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: balanceColor, fontFeatures: const [FontFeature.tabularFigures()]),
                      textAlign: TextAlign.right,
                    )),
                    SizedBox(
                      width: 24,
                      child: docId == null ? null : IosCircleIconButton(
                        size: 24,
                        iconSize: 16,
                        icon: isExpanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                        tooltip: 'Расшифровка баланса',
                        onPressed: () => setState(() {
                          isExpanded ? _expandedPeriods.remove(docId) : _expandedPeriods.add(docId);
                        }),
                      ),
                    ),
                  ]),
                ),
              ),
              // Самый ранний период с входящим долгом — объясняем строкой,
              // а не оставляем цифру без происхождения.
              if (isFirst && prevBalance > 0.01)
                Padding(
                  padding: const EdgeInsets.only(left: 12, right: 12, bottom: 6),
                  child: Row(children: [
                    Icon(Icons.subdirectory_arrow_right, size: 13, color: cs.onSurface.withAlpha(130)),
                    const SizedBox(width: 6),
                    Expanded(child: Text(
                      'Входящий долг ${_fmt(prevBalance)} ₽ — данные за более ранние '
                      'периоды в систему не вносились',
                      style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(140), height: 1.3),
                    )),
                  ]),
                ),
              if (isExpanded) _buildBalanceBreakdown(theme, p, balance, recalc),
              ]);
            }),
          ],
        );
  }

  // ═══════ Вид «По событиям» (банковская выписка) ═══════

  /// Каждая строка — одно событие с датой, суммой и остатком долга ПОСЛЕ него.
  /// Жилец видит цепочку и может проверить каждый шаг; бухгалтер сверяет
  /// бегущий остаток с карточкой.
  Widget _buildLedgerList(ThemeData theme, List ledger) {
    // От нового к старому: кассира интересует последнее, а не 2019 год.
    final events = ledger.reversed.toList();

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(
        decoration: BoxDecoration(
          color: AppTheme.subtleFill(context),
          borderRadius: BorderRadius.circular(10),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(children: const [
          Expanded(flex: 5, child: Text('Событие', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700))),
          Expanded(flex: 2, child: Text('Сумма', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
          Expanded(flex: 2, child: Text('Остаток', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
        ]),
      ),
      const SizedBox(height: 2),
      ...events.map((e) => _ledgerRow(theme, e as Map<String, dynamic>)),
    ]);
  }

  Widget _ledgerRow(ThemeData theme, Map<String, dynamic> e) {
    final cs = theme.colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final kind = e['kind'] as String? ?? '';
    final amount = (e['amount'] as num?)?.toDouble() ?? 0;
    final balanceAfter = (e['balance_after'] as num?)?.toDouble() ?? 0;
    final detail = e['detail'] as String? ?? '';
    final isCurrent = e['doc_id'] != null && e['doc_id'] == _details?['id'];

    final (IconData icon, Color color) = switch (kind) {
      'payment' => (Icons.payments_rounded, green),
      'charge' => (Icons.receipt_long_rounded, orange),
      'recalc' => (Icons.calculate_rounded, accent),
      'opening' => (Icons.flag_outlined, orange),
      'adjustment' => (Icons.edit_note_rounded, orange),
      _ => (Icons.circle_outlined, cs.onSurface.withAlpha(135)),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: isCurrent ? accent.withAlpha(24) : null,
        border: Border(bottom: BorderSide(color: AppTheme.glassBorder(context))),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(flex: 5, child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 8),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              if (e['date'] != null) ...[
                Text(_formatDate(e['date'] as String?), style: TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w600, color: cs.onSurface.withAlpha(155),
                  fontFeatures: const [FontFeature.tabularFigures()],
                )),
                const SizedBox(width: 6),
              ],
              Expanded(child: Text(
                e['label'] as String? ?? '',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: cs.onSurface),
              )),
            ]),
            if (detail.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(detail, style: TextStyle(
                fontSize: 10.5, color: cs.onSurface.withAlpha(140), height: 1.3,
              )),
            ],
          ])),
        ])),
        Expanded(flex: 2, child: Text(
          '${amount > 0 ? '+' : (amount < 0 ? '−' : '')}${_fmt(amount.abs())}',
          style: TextStyle(
            fontSize: 12, fontWeight: FontWeight.w600, color: color,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
          textAlign: TextAlign.right,
        )),
        Expanded(flex: 2, child: Text(
          _fmt(balanceAfter),
          style: TextStyle(
            fontSize: 12, fontWeight: FontWeight.w700,
            color: balanceAfter > 0.01
                ? red
                : (balanceAfter < -0.01 ? green : cs.onSurface.withAlpha(145)),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
          textAlign: TextAlign.right,
        )),
      ]),
    );
  }

  Widget _buildBalanceBreakdown(
      ThemeData theme, Map<dynamic, dynamic> p, double balance, double recalc) {
    final cs = theme.colorScheme;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final charged = (p['charged'] as num?)?.toDouble() ?? 0;
    final paid = (p['paid'] as num?)?.toDouble() ?? 0;
    final prevBalance = (p['prev_balance'] as num?)?.toDouble() ?? 0;
    final computed = (p['computed_balance'] as num?)?.toDouble()
        ?? (prevBalance + charged + recalc - paid);
    final hasGap = (computed - balance).abs() > 0.01;

    Widget line(String label, double value, {Color? color, bool bold = false, String? sign}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          SizedBox(width: 14, child: Text(sign ?? '', style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(140)))),
          Expanded(child: Text(label, style: TextStyle(
            fontSize: 12,
            color: cs.onSurface.withAlpha(215),
            fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          ))),
          Text('${_fmt(value)} ₽', style: TextStyle(
            fontSize: 12,
            color: color ?? cs.onSurface,
            fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          )),
        ]),
      );
    }

    final String verdict = balance > 0.01
        ? 'Долг'
        : (balance < -0.01 ? 'Переплата' : 'Расчёт закрыт');
    final Color verdictColor = balance > 0.01
        ? red
        : (balance < -0.01 ? green : cs.onSurface.withAlpha(165));

    return IosGlassCard(
      margin: const EdgeInsets.only(left: 10, right: 10, bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        line('Долг на начало периода', prevBalance,
            color: prevBalance > 0.01 ? red : (prevBalance < -0.01 ? green : null)),
        line('Начислено', charged, color: orange, sign: '+'),
        if (recalc.abs() >= 0.01)
          line('Перерасчёт', recalc, color: accent, sign: recalc >= 0 ? '+' : '−'),
        line('Оплачено', paid, color: green, sign: '−'),
        Divider(height: 12, color: AppTheme.glassBorder(context)),
        if (hasGap) ...[
          line('По формуле', computed, color: cs.onSurface.withAlpha(165), sign: '='),
          line('Корректировка (правка задним числом)', balance - computed,
              color: orange, sign: '+'),
          Divider(height: 12, color: AppTheme.glassBorder(context)),
        ],
        line('$verdict на конец периода', balance, color: verdictColor, bold: true, sign: '='),
      ]),
    );
  }

  // ═══════ Панель действий ═══════

  Widget _buildActions(ThemeData theme, bool isWide) {
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final cs = theme.colorScheme;

    return IosGlassCard(
      padding: EdgeInsets.all(isWide ? 16 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10, left: 4),
            child: Text('Операции', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ),
          _actionTile(Icons.payments_rounded, 'Оплата по услуге', 'Внести оплату по конкретной услуге', green, () => _showPayDialog()),
          _actionTile(Icons.auto_fix_high_rounded, 'Авто-оплата', 'Распределить общую сумму по долгам', AppTheme.systemMint, () => _showAutoPayDialog()),
          _actionTile(Icons.receipt_long_rounded, 'Выдать чек', 'Сформировать чек об оплате', AppTheme.systemIndigo, () => _showReceipt()),
          _actionTile(Icons.picture_as_pdf_rounded, 'Квитанция PDF', 'Сформировать квитанцию с сервера с QR', AppTheme.systemPurple, () => _downloadServerReceiptPreview()),
          Divider(height: 18, color: AppTheme.glassBorder(context)),
          _actionTile(Icons.calculate_rounded, 'Перерасчёт', 'Увеличить или уменьшить начисление', accent, () => _showRecalcDialog()),
          _actionTile(Icons.add_circle_outline_rounded, 'Начисление', 'Добавить начисление по услуге', orange, () => _showChargeDialog()),
          _actionTile(Icons.edit_note_rounded, 'Корректировка', 'Точная установка значения поля', orange, () => _showCorrectionDialog()),
          Divider(height: 18, color: AppTheme.glassBorder(context)),
          _actionTile(Icons.history_rounded, 'История операций', 'Все изменения по документу', AppTheme.systemPurple, () => _showHistory()),
          Divider(height: 18, color: AppTheme.glassBorder(context)),
          Row(children: [
            Expanded(child: _compactAction(Icons.undo_rounded, 'Отменить', cs.onSurface.withAlpha(200), () => _confirmUndo())),
            const SizedBox(width: 8),
            Expanded(child: _compactAction(Icons.redo_rounded, 'Вернуть', accent, () => _confirmRedo())),
          ]),
        ],
      ),
    );
  }

  Widget _actionTile(IconData icon, String title, String subtitle, Color color, VoidCallback onTap) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(children: [
          IosSquircleIcon(icon: icon, color: color, size: 36),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: cs.onSurface)),
            Text(subtitle, style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(140))),
          ])),
          Icon(Icons.chevron_right_rounded, size: 20, color: cs.onSurface.withAlpha(85)),
        ]),
      ),
    );
  }

  Widget _compactAction(IconData icon, String label, Color color, VoidCallback onTap) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 18, color: color),
      label: Text(label, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: color)),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 12),
        side: BorderSide(color: color.withAlpha(90)),
      ),
    );
  }


  // ═══════ Общий helper для стилизованного bottom sheet ═══════

  Future<void> _showStyledSheet({
    required String title,
    required IconData icon,
    required Color color,
    required Widget Function(BuildContext ctx, StateSetter setSheetState) bodyBuilder,
    required String actionLabel,
    required Future<bool> Function() onAction,
    double initialSize = 0.6,
  }) {
    var submitting = false;
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheetState) {
        return Container(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.9),
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            IosSheetHeader(title: title, icon: icon, iconColor: color),
            const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: bodyBuilder(ctx, setSheetState),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
              child: Row(children: [
                Expanded(child: OutlinedButton(
                  onPressed: submitting ? null : () => Navigator.pop(ctx),
                  child: const Text('Отмена'),
                )),
                const SizedBox(width: 10),
                Expanded(flex: 2, child: FilledButton.icon(
                  key: const Key('cashier_sheet_submit_btn'),
                  onPressed: submitting
                      ? null
                      : () async {
                          // Блокируем повторное нажатие до завершения операции;
                          // поля формы НЕ очищаются при ошибке — черновик сохраняется!
                          setSheetState(() => submitting = true);
                          bool shouldClose = false;
                          try {
                            shouldClose = await onAction();
                          } finally {
                            if (ctx.mounted) {
                              if (shouldClose) {
                                Navigator.pop(ctx);
                              } else {
                                setSheetState(() => submitting = false);
                              }
                            }
                          }
                        },
                  icon: submitting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Icon(icon, size: 18),
                  label: Text(submitting ? 'Выполняется...' : actionLabel),
                  style: FilledButton.styleFrom(backgroundColor: color),
                )),
              ]),
            ),
          ]),
        );
      }),
    );
  }

  Widget _styledInput(TextEditingController ctrl, String label, {String? suffix, bool signed = false, bool decimal = true, int maxLines = 1}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: ctrl,
        maxLines: maxLines,
        keyboardType: decimal ? TextInputType.numberWithOptions(decimal: true, signed: signed) : TextInputType.text,
        decoration: InputDecoration(
          labelText: label,
          suffixText: suffix,
        ),
      ),
    );
  }

  static const _monthNames = ['Январь','Февраль','Март','Апрель','Май','Июнь','Июль','Август','Сентябрь','Октябрь','Ноябрь','Декабрь'];

  Widget _monthYearPickerRow(String label, DateTime date, void Function(DateTime) onChanged) {
    final formatted = '${_monthNames[date.month - 1]} ${date.year}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          int selectedMonth = date.month;
          int selectedYear = date.year;
          final now = DateTime.now();
          final result = await showDialog<DateTime>(
            context: context,
            builder: (ctx) => StatefulBuilder(
              builder: (ctx, setDialogState) => AlertDialog(
                title: Text(label),
                content: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: DropdownButton<int>(
                        isExpanded: true,
                        value: selectedMonth,
                        items: List.generate(12, (i) => DropdownMenuItem(value: i + 1, child: Text(_monthNames[i]))),
                        onChanged: (v) => setDialogState(() => selectedMonth = v!),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: DropdownButton<int>(
                        isExpanded: true,
                        value: selectedYear,
                        items: List.generate(now.year - 2019, (i) => DropdownMenuItem(value: 2020 + i, child: Text('${2020 + i}'))),
                        onChanged: (v) => setDialogState(() => selectedYear = v!),
                      ),
                    ),
                  ],
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, DateTime(selectedYear, selectedMonth)), child: const Text('ОК')),
                ],
              ),
            ),
          );
          if (result != null) onChanged(result);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.glassBorder(context)),
          ),
          child: Row(
            children: [
              Icon(Icons.date_range, size: 18, color: AppTheme.accent(context)),
              const SizedBox(width: 10),
              Expanded(child: Text(label, style: TextStyle(fontSize: 14, color: Theme.of(context).colorScheme.onSurfaceVariant))),
              Text(formatted, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurface)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _datePickerRow(String label, DateTime date, void Function(DateTime) onChanged) {
    final formatted = '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          final picked = await showDatePicker(
            context: context,
            initialDate: date,
            firstDate: DateTime(2020),
            lastDate: DateTime.now(),
            locale: const Locale('ru'),
          );
          if (picked != null) onChanged(picked);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.glassBorder(context)),
          ),
          child: Row(
            children: [
              Icon(Icons.calendar_today, size: 18, color: AppTheme.accent(context)),
              const SizedBox(width: 10),
              Expanded(child: Text(label, style: TextStyle(fontSize: 14, color: Theme.of(context).colorScheme.onSurfaceVariant))),
              Text(formatted, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurface)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _serviceSelector(List services, String? selected, void Function(String?) onChanged) {
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final cs = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Выберите услугу', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant)),
        const SizedBox(height: 8),
        ...services.map((s) {
          final key = s['key'] as String;
          final isSelected = selected == key;
          final debt = (s['debt_end'] as num?)?.toDouble() ?? 0;
          return GestureDetector(
            onTap: () => onChanged(key),
            child: Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: isSelected ? accent.withAlpha(28) : AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: isSelected ? accent : AppTheme.glassBorder(context)),
              ),
              child: Row(children: [
                Container(
                  width: 20, height: 20,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isSelected ? accent : Colors.transparent,
                    border: Border.all(color: isSelected ? accent : cs.onSurface.withAlpha(80), width: 2),
                  ),
                  child: isSelected ? const Icon(Icons.check, size: 14, color: Colors.white) : null,
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(s['label'] ?? '', style: TextStyle(fontSize: 14, fontWeight: isSelected ? FontWeight.w600 : null))),
                Text('${_fmt(debt)} ₽', style: TextStyle(fontSize: 12, color: debt > 0 ? red : green, fontWeight: FontWeight.w500)),
              ]),
            ),
          );
        }),
        const SizedBox(height: 8),
      ],
    );
  }

  // ═══════ Диалог оплаты ═══════

  /// Диалог оплаты. Три режима:
  ///
  ///   * «по услуге» (по умолчанию) — кассир выбирает из списка ОДНУ услугу
  ///     (техобслуживание, отопление, домофон…) и сумму; бэкенд считает,
  ///     за какие месяцы ЭТОЙ услуги идут деньги. Жилец часто гасит не всё,
  ///     а конкретную услугу — раньше диалог открывался «одной суммой», и
  ///     выбрать услугу было нельзя;
  ///   * «одной суммой» — сумма от жильца по всему долгу, бэкенд раскладывает
  ///     её по месяцам и услугам;
  ///   * «ручной» — период руками + сумма по каждой услуге.
  ///
  /// [initialMode]: `_payModeService`, `_payModeSmart` или `_payModeManual`.
  void _showPayDialog({String initialMode = _payModeService}) {
    final allServices = (_details?['services'] as List?) ?? [];
    final debtServices = allServices.where((s) => (s['debt_end'] ?? 0) > 0).toList();
    // Долгов может не быть — это оплата вперёд, её блокировать нельзя.
    final currentServices = debtServices.isNotEmpty ? debtServices : allServices;
    final controllers = <String, TextEditingController>{};
    for (final s in currentServices) { controllers[s['key']] = TextEditingController(); }
    final noteCtrl = TextEditingController();
    final totalCtrl = TextEditingController();
    DateTime paymentDate = DateTime.now();

    /// Зачесть деньги строго в выбранный период, а не в самый старый долг.
    ///
    /// Это назначение платежа по ст. 319.1 ГК РФ — осознанное указание,
    /// которое нужно редко: жилец платит «именно за сентябрь», имея
    /// непогашенный июнь. По умолчанию выключено, и зачёт идёт по общему
    /// правилу «сначала самая ранняя задолженность».
    bool strictPeriod = false;

    String payMode = initialMode;
    // Умный режим: расчёт с бэкенда.
    Map<String, dynamic>? plan;
    bool planLoading = false;
    String? planError;
    Timer? debounce;
    String lastQueried = '';
    bool sheetClosed = false;

    // Режим «По услуге»: кассир выбирает услугу и сумму, бэкенд считает,
    // за какие месяцы ЭТОЙ услуги идут деньги (FIFO внутри услуги).
    // Список — все услуги жильца, включая дополнительные (домофон,
    // автостоянка): сначала те, по которым есть долг.
    final serviceOptions = List<Map<String, dynamic>>.from(
      allServices.map((s) => Map<String, dynamic>.from(s as Map)),
    )..sort((a, b) {
        final da = ((a['debt_end'] as num?)?.toDouble() ?? 0) > 0.01 ? 0 : 1;
        final db = ((b['debt_end'] as num?)?.toDouble() ?? 0) > 0.01 ? 0 : 1;
        return da.compareTo(db);
      });
    String? payService = serviceOptions.isNotEmpty ? serviceOptions.first['key'] as String? : null;
    final serviceAmountCtrl = TextEditingController();
    Map<String, dynamic>? servicePlan;
    bool servicePlanLoading = false;
    String? servicePlanError;
    String lastServiceQuery = '';

    // Период из текущего документа
    final periodStr = _details?['period_date'] as String?;
    DateTime docPeriod;
    if (periodStr != null) {
      docPeriod = DateTime.tryParse(periodStr) ?? DateTime.now();
    } else {
      docPeriod = DateTime.now();
    }
    // Дефолт period_from из estimated_period_from (рассчитан по долгу/площади/тарифу)
    final estimatedStr = _details?['estimated_period_from'] as String?;
    DateTime periodFrom;
    if (estimatedStr != null) {
      periodFrom = DateTime.tryParse(estimatedStr) ?? DateTime(docPeriod.year, docPeriod.month);
    } else {
      periodFrom = DateTime(docPeriod.year, docPeriod.month);
    }
    DateTime periodTo = DateTime(docPeriod.year, docPeriod.month);

    // Долги за выбранный период (обновляются динамически)
    List<Map<String, dynamic>> periodServices = List<Map<String, dynamic>>.from(currentServices);
    double periodTotalDebt = periodServices.fold(0.0, (sum, s) => sum + ((s['debt_end'] as num?)?.toDouble() ?? 0));
    bool loading = false;

    Future<void> loadPeriodDebt(StateSetter setSheetState) async {
      setSheetState(() => loading = true);
      try {
        final dio = ref.read(dioProvider);
        final fromStr = '${periodFrom.year}-${periodFrom.month.toString().padLeft(2, '0')}-01';
        final toStr = '${periodTo.year}-${periodTo.month.toString().padLeft(2, '0')}-01';
        final resp = await dio.get('/payment-documents/${widget.docId}/period-debt', queryParameters: {
          'period_from': fromStr,
          'period_to': toStr,
        });
        final data = resp.data as Map<String, dynamic>;
        final svcs = (data['services'] as List?) ?? [];
        // Обновляем контроллеры — убираем старые, добавляем новые
        final newServices = <Map<String, dynamic>>[];
        for (final s in svcs) {
          final debt = (s['debt'] as num?)?.toDouble() ?? 0;
          if (debt > 0) {
            newServices.add(s);
            final key = s['key'] as String;
            if (!controllers.containsKey(key)) {
              controllers[key] = TextEditingController();
            }
          }
        }
        setSheetState(() {
          periodServices = newServices;
          periodTotalDebt = (data['total_debt'] as num?)?.toDouble() ?? 0;
          loading = false;
        });
      } catch (e) {
        setSheetState(() => loading = false);
      }
    }

    // Расчёт покрытия по одной сумме. Debounce: кассир набирает «5000» в
    // четыре нажатия, запрос нужен один.
    Future<void> loadPlan(StateSetter setSheetState) async {
      // Ответ может прийти уже после закрытия листа — setSheetState тогда
      // работает с мёртвым элементом.
      void apply(VoidCallback fn) {
        if (sheetClosed) return;
        setSheetState(fn);
      }

      final amount = double.tryParse(totalCtrl.text.replaceAll(',', '.'));
      if (amount == null || amount <= 0) {
        apply(() { plan = null; planError = null; planLoading = false; });
        return;
      }
      apply(() { planLoading = true; planError = null; });
      try {
        final dio = ref.read(dioProvider);
        final resp = await dio.post(
          '/payment-documents/${widget.docId}/calculate-payment',
          data: {'total_amount': amount},
        );
        apply(() {
          plan = resp.data as Map<String, dynamic>;
          planLoading = false;
        });
      } catch (e) {
        apply(() {
          plan = null;
          planLoading = false;
          planError = isNetworkError(e)
              ? 'Нет связи для авторасчёта — оплатите в режиме «По услуге» или «Ручной ввод»'
              : 'Не удалось рассчитать: ${ErrorMessageMapper.map(e)}';
        });
      }
    }

    /// Перезапускает таймер на каждое нажатие. Читает `debounce` напрямую:
    /// если захватывать его значением при build, два нажатия подряд дали бы
    /// два живых таймера и два запроса.
    void scheduleRecalc(StateSetter setSheetState) {
      final text = totalCtrl.text;
      if (text == lastQueried) return;
      lastQueried = text;
      debounce?.cancel();
      debounce = Timer(const Duration(milliseconds: 500), () {
        if (!sheetClosed) loadPlan(setSheetState);
      });
    }

    Future<void> loadServicePlan(StateSetter setSheetState) async {
      void apply(VoidCallback fn) {
        if (sheetClosed) return;
        setSheetState(fn);
      }

      final amount = double.tryParse(serviceAmountCtrl.text.replaceAll(',', '.'));
      final service = payService;
      if (service == null || amount == null || amount <= 0) {
        apply(() { servicePlan = null; servicePlanError = null; servicePlanLoading = false; });
        return;
      }
      apply(() { servicePlanLoading = true; servicePlanError = null; });
      try {
        final dio = ref.read(dioProvider);
        final resp = await dio.post(
          '/payment-documents/${widget.docId}/calculate-service-payment',
          data: {'service': service, 'amount': amount},
        );
        // Пока считалось, кассир мог сменить услугу или сумму.
        if (payService != service ||
            double.tryParse(serviceAmountCtrl.text.replaceAll(',', '.')) != amount) {
          return;
        }
        apply(() {
          servicePlan = resp.data as Map<String, dynamic>;
          servicePlanLoading = false;
        });
      } catch (e) {
        apply(() {
          servicePlan = null;
          servicePlanLoading = false;
          servicePlanError = isNetworkError(e)
              ? 'Без сети предпросмотр месяцев недоступен, но оплату можно провести в очередь'
              : 'Не удалось рассчитать: ${ErrorMessageMapper.map(e)}';
        });
      }
    }

    void scheduleServiceRecalc(StateSetter setSheetState, {bool force = false}) {
      final query = '$payService|${serviceAmountCtrl.text}';
      if (!force && query == lastServiceQuery) return;
      lastServiceQuery = query;
      debounce?.cancel();
      debounce = Timer(const Duration(milliseconds: 500), () {
        if (!sheetClosed) loadServicePlan(setSheetState);
      });
    }

    final sheet = _showStyledSheet(
      title: 'Оплата',
      icon: Icons.payments,
      color: AppTheme.green(context),
      initialSize: 0.85,
      actionLabel: 'Оплатить',
      onAction: () async {
        final body = <String, dynamic>{};
        double totalAmount = 0.0;
        if (payMode == _payModeService) {
          final amount = double.tryParse(serviceAmountCtrl.text.replaceAll(',', '.'));
          if (payService == null || amount == null || amount <= 0) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: const Text('Укажите услугу и сумму оплаты больше 0'),
                  backgroundColor: AppTheme.orange(context),
                ),
              );
            }
            return false;
          }
          body['paid_$payService'] = amount;
          totalAmount = amount;
        } else if (payMode == _payModeSmart) {
          final dist = plan?['distribution'] as Map<String, dynamic>?;
          if (dist == null || dist.isEmpty) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: const Text('Дождитесь расчёта суммы или выберите режим «По услуге»'),
                  backgroundColor: AppTheme.orange(context),
                ),
              );
            }
            return false;
          }
          dist.forEach((key, value) {
            final v = (value as num?)?.toDouble() ?? 0;
            if (v > 0) {
              body[key] = v;
              totalAmount += v;
            }
          });
        } else {
          controllers.forEach((key, ctrl) {
            final val = double.tryParse(ctrl.text.replaceAll(',', '.'));
            if (val != null && val > 0) {
              body['paid_$key'] = val;
              totalAmount += val;
            }
          });
          if (body.isEmpty) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: const Text('Укажите хотя бы одну сумму оплаты больше 0'),
                  backgroundColor: AppTheme.orange(context),
                ),
              );
            }
            return false;
          }
          if (strictPeriod) {
            body['period_from'] = '${periodFrom.year}-${periodFrom.month.toString().padLeft(2, '0')}-01';
            body['period_to'] = '${periodTo.year}-${periodTo.month.toString().padLeft(2, '0')}-01';
          }
        }
        if (noteCtrl.text.isNotEmpty) body['note'] = noteCtrl.text;
        body['payment_date'] = '${paymentDate.year}-${paymentDate.month.toString().padLeft(2, '0')}-${paymentDate.day.toString().padLeft(2, '0')}';
        return _executeOperation(
          '/payment-documents/${widget.docId}/pay',
          body,
          'Оплата',
          operationType: OutboxOperationType.cashierPayment,
          amount: totalAmount,
        );
      },
      bodyBuilder: (ctx, setSheetState) {
        // В ручном режиме — подтянуть долг за estimated период, как раньше.
        if (payMode == _payModeManual && !loading && estimatedStr != null && periodServices == currentServices) {
          Future.microtask(() => loadPeriodDebt(setSheetState));
        }
        return Column(mainAxisSize: MainAxisSize.min, children: [
          _payModeToggle(ctx, payMode, (v) => setSheetState(() => payMode = v)),
          const SizedBox(height: 12),
          if (payMode == _payModeService) ...[
            if (serviceOptions.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text('У документа нет услуг', style: TextStyle(color: AppTheme.red(ctx))),
              )
            else
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: DropdownButtonFormField<String>(
                  initialValue: payService,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Услуга',
                  ),
                  items: serviceOptions.map((s) {
                    final debt = (s['debt_end'] as num?)?.toDouble() ?? 0;
                    final debtText = debt > 0.01
                        ? 'долг ${_fmt(debt)} ₽'
                        : (debt < -0.01 ? 'переплата ${_fmt(-debt)} ₽' : 'долга нет');
                    return DropdownMenuItem<String>(
                      value: s['key'] as String,
                      child: Row(children: [
                        Expanded(child: Text(
                          '${s['label'] ?? s['key']}${s['is_extra'] == true ? ' (доп.)' : ''}',
                          overflow: TextOverflow.ellipsis,
                        )),
                        const SizedBox(width: 8),
                        Text(debtText, style: TextStyle(
                          fontSize: 12,
                          color: debt > 0.01 ? AppTheme.red(ctx) : AppTheme.green(ctx),
                        )),
                      ]),
                    );
                  }).toList(),
                  onChanged: (v) {
                    setSheetState(() { payService = v; servicePlan = null; });
                    scheduleServiceRecalc(setSheetState, force: true);
                  },
                ),
              ),
            _styledInput(serviceAmountCtrl, 'Сумма оплаты по услуге', suffix: '₽'),
            _OnceListener(
              controller: serviceAmountCtrl,
              onChanged: () => scheduleServiceRecalc(setSheetState),
            ),
            // «Весь долг» — частый случай: жилец гасит услугу целиком.
            Builder(builder: (_) {
              final selected = serviceOptions.where((s) => s['key'] == payService).firstOrNull;
              final debt = (selected?['debt_end'] as num?)?.toDouble() ?? 0;
              if (debt <= 0.01) return const SizedBox.shrink();
              return Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () {
                    serviceAmountCtrl.text = debt.toStringAsFixed(2);
                    scheduleServiceRecalc(setSheetState, force: true);
                  },
                  icon: const Icon(Icons.done_all, size: 16),
                  label: Text('Весь долг по услуге: ${_fmt(debt)} ₽'),
                ),
              );
            }),
            if (servicePlanLoading)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
              )
            else if (servicePlanError != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(servicePlanError!, style: TextStyle(fontSize: 12, color: AppTheme.red(ctx))),
              )
            else if (servicePlan != null)
              _servicePayPreview(ctx, servicePlan!),
          ] else if (payMode == _payModeSmart) ...[
            _styledInput(totalCtrl, 'Сумма от жильца', suffix: '₽'),
            // _styledInput не принимает onChanged — подписываемся отдельным
            // виджетом, чтобы слушатель не копился на каждый rebuild.
            _OnceListener(
              controller: totalCtrl,
              onChanged: () => scheduleRecalc(setSheetState),
            ),
            _advanceHint(ctx),
            if (planLoading)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
              )
            else if (planError != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(planError!, style: TextStyle(fontSize: 12, color: AppTheme.red(ctx))),
              )
            else if (plan != null)
              _payPreview(ctx, plan!),
          ] else ...[
            _monthYearPickerRow('Период от', periodFrom, (d) {
              setSheetState(() => periodFrom = d);
              loadPeriodDebt(setSheetState);
            }),
            _monthYearPickerRow('Период до', periodTo, (d) {
              setSheetState(() => periodTo = d);
              loadPeriodDebt(setSheetState);
            }),
            // Назначение платежа — осознанный выбор, по умолчанию выключен.
            // Пикеры выше нужны и просто чтобы посмотреть долг за диапазон;
            // раньше их значения уходили как «заявленный период» всегда, и
            // чек печатал месяцы, которые жилец не оплачивал.
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                'Зачесть строго в этот период',
                style: TextStyle(
                  fontSize: 13.5,
                  color: Theme.of(ctx).colorScheme.onSurface,
                ),
              ),
              subtitle: Text(
                strictPeriod
                    ? 'Деньги уйдут в выбранный период, даже если есть более '
                      'ранний долг'
                    : 'Обычный порядок: сначала погашается самая ранняя '
                      'задолженность',
                style: TextStyle(
                  fontSize: 11.5,
                  color: Theme.of(ctx).colorScheme.onSurface.withAlpha(140),
                ),
              ),
              value: strictPeriod,
              onChanged: (v) => setSheetState(() => strictPeriod = v),
            ),
            if (loading)
              const Padding(padding: EdgeInsets.all(8), child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))))
            else ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text('Общий долг за период: ${_fmt(periodTotalDebt)}₽',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: periodTotalDebt > 0 ? AppTheme.red(ctx) : AppTheme.green(ctx))),
              ),
              Divider(height: 16, color: AppTheme.glassBorder(ctx)),
              ...periodServices.map((s) {
                final key = s['key'] as String;
                final label = s['label'] ?? key;
                final debt = (s['debt'] as num?)?.toDouble() ?? (s['debt_end'] as num?)?.toDouble() ?? 0;
                if (!controllers.containsKey(key)) controllers[key] = TextEditingController();
                return _styledInput(controllers[key]!, '$label (долг: ${_fmt(debt)}₽)', suffix: '₽');
              }),
            ],
          ],
          _styledInput(noteCtrl, 'Комментарий', decimal: false),
          _datePickerRow('Дата платежа', paymentDate, (d) => setSheetState(() => paymentDate = d)),
        ]);
      },
    );

    // Лист закрыли — отложенный расчёт больше не нужен, а его setSheetState
    // сработал бы уже после dispose.
    sheet.whenComplete(() {
      sheetClosed = true;
      debounce?.cancel();
    });
  }

  static const _payModeService = 'service';
  static const _payModeSmart = 'smart';
  static const _payModeManual = 'manual';

  Widget _payModeToggle(BuildContext ctx, String mode, ValueChanged<String> onChanged) {
    return IosSegmentedControl<String>(
      segments: const {
        _payModeService: 'По услуге',
        _payModeSmart: 'Одной суммой',
        _payModeManual: 'Ручной ввод',
      },
      selected: mode,
      onChanged: onChanged,
    );
  }

  /// Что закроет оплата одной услуги: её месяцы, аванс, остаток.
  Widget _servicePayPreview(BuildContext ctx, Map<String, dynamic> plan) {
    final cs = Theme.of(ctx).colorScheme;
    final red = AppTheme.red(ctx);
    final coverage = (plan['coverage'] as List? ?? []).cast<Map<String, dynamic>>();
    final advance = (plan['advance'] as num?)?.toDouble() ?? 0;
    final debtAfter = (plan['debt_after'] as num?)?.toDouble() ?? 0;
    final coveredText = plan['covered_text'] as String? ?? '';
    final label = plan['label'] as String? ?? '';
    final months = coverage.where((c) => c['kind'] == 'period').toList();
    final full = months.where((c) => c['status'] == 'full').length;

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          coveredText.isNotEmpty ? '$label: $coveredText' : (plan['summary'] as String? ?? ''),
          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: cs.onSurface),
        ),
        const SizedBox(height: 8),
        if (months.isNotEmpty) ...[
          _coverageBar(full, months.length),
          const SizedBox(height: 4),
          Text('Закрыто полностью: $full из ${months.length} мес. долга по услуге',
              style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(155))),
          const SizedBox(height: 10),
        ],
        ...coverage.map((c) => _coverageRow(c)),
        if (advance > 0.01) ...[
          const SizedBox(height: 8),
          Row(children: [
            const Icon(Icons.savings_rounded, size: 15, color: AppTheme.systemMint),
            const SizedBox(width: 6),
            Expanded(child: Text(
              'Аванс ${_fmt(advance)} ₽ по услуге — зачтётся в следующих месяцах',
              style: const TextStyle(fontSize: 12, color: AppTheme.systemMint, fontWeight: FontWeight.w600),
            )),
          ]),
        ],
        if (debtAfter > 0.01) ...[
          const SizedBox(height: 6),
          Text('Остаток долга по услуге: ${_fmt(debtAfter)} ₽',
              style: TextStyle(fontSize: 12, color: red, fontWeight: FontWeight.w600)),
        ],
      ]),
    );
  }

  Widget _advanceHint(BuildContext ctx) {
    final advance = _details?['advance'] as Map<String, dynamic>?;
    final available = (advance?['available'] as num?)?.toDouble() ?? 0;
    if (available <= 0.01) return const SizedBox.shrink();

    final cs = Theme.of(ctx).colorScheme;
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      tintColor: AppTheme.systemMint,
      child: Row(children: [
        const Icon(Icons.savings_rounded, size: 17, color: AppTheme.systemMint),
        const SizedBox(width: 8),
        Expanded(child: Text(
          'Имеется аванс ${_fmt(available)} ₽ — будет учтён при расчёте',
          style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(225)),
        )),
      ]),
    );
  }

  Widget _payPreview(BuildContext ctx, Map<String, dynamic> plan) {
    final cs = Theme.of(ctx).colorScheme;
    final red = AppTheme.red(ctx);
    final coverage = (plan['coverage'] as List? ?? []).cast<Map<String, dynamic>>();
    final months = coverage.where((c) => c['kind'] == 'period').toList();
    final fullMonths = (plan['fully_covered_months'] as num?)?.toInt() ?? 0;
    final advance = (plan['advance'] as num?)?.toDouble() ?? 0;
    final overpayment = (plan['existing_overpayment'] as num?)?.toDouble() ?? 0;
    final debtAfter = (plan['debt_after'] as num?)?.toDouble() ?? 0;
    final periodFrom = plan['period_from'] as String?;
    final periodTo = plan['period_to'] as String?;

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (overpayment > 0.01) ...[
          Row(children: [
            const Icon(Icons.add_circle_rounded, size: 15, color: AppTheme.systemMint),
            const SizedBox(width: 6),
            Expanded(child: Text(
              '+ ${_fmt(overpayment)} ₽ переплата с прошлого раза',
              style: const TextStyle(fontSize: 12, color: AppTheme.systemMint, fontWeight: FontWeight.w600),
            )),
          ]),
          const SizedBox(height: 8),
        ],
        if (months.isNotEmpty) ...[
          _coverageBar(fullMonths, months.length),
          const SizedBox(height: 4),
          Text('Закрыто полностью: $fullMonths из ${months.length} мес.',
              style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(155))),
          const SizedBox(height: 10),
        ],
        ...coverage.map((c) => _coverageRow(c)),
        if (advance > 0.01) ...[
          const SizedBox(height: 8),
          Row(children: [
            const Icon(Icons.savings_rounded, size: 15, color: AppTheme.systemMint),
            const SizedBox(width: 6),
            Expanded(child: Text(
              'Аванс ${_fmt(advance)} ₽ перейдёт на следующий период',
              style: const TextStyle(fontSize: 12, color: AppTheme.systemMint, fontWeight: FontWeight.w600),
            )),
          ]),
        ],
        if (debtAfter > 0.01) ...[
          const SizedBox(height: 6),
          Text('Остаток долга после оплаты: ${_fmt(debtAfter)} ₽',
              style: TextStyle(fontSize: 12, color: red, fontWeight: FontWeight.w600)),
        ],
        Divider(height: 18, color: AppTheme.glassBorder(ctx)),
        Row(children: [
          Icon(Icons.date_range_rounded, size: 14, color: cs.onSurface.withAlpha(140)),
          const SizedBox(width: 6),
          Expanded(child: Text(
            periodFrom != null && periodTo != null
                ? 'Период оплаты: ${_formatPeriod(periodFrom)} — ${_formatPeriod(periodTo)}'
                : 'Период: зачёт в самый старый долг (входящая задолженность)',
            style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(160)),
          )),
        ]),
      ]),
    );
  }

  Widget _coverageBar(int full, int total) {
    if (total <= 0) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    return Row(children: List.generate(total, (i) {
      return Expanded(child: Container(
        margin: const EdgeInsets.only(right: 2),
        height: 7,
        decoration: BoxDecoration(
          color: i < full ? green : cs.onSurface.withAlpha(32),
          borderRadius: BorderRadius.circular(4),
        ),
      ));
    }));
  }

  Widget _coverageRow(Map<String, dynamic> c) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final status = c['status'] as String? ?? 'untouched';
    final covered = (c['covered'] as num?)?.toDouble() ?? 0;
    final debtBefore = (c['debt_before'] as num?)?.toDouble() ?? 0;
    final label = c['period_label'] as String? ?? '—';

    final (String mark, Color color) = switch (status) {
      'full' => ('✓', green),
      'partial' => ('◐', orange),
      _ => ('○', cs.onSurface.withAlpha(120)),
    };

    final String value = switch (status) {
      'full' => '${_fmt(debtBefore)} ₽ закрыт',
      'partial' => '${_fmt(covered)} из ${_fmt(debtBefore)} ₽',
      _ => 'не закрыт — ${_fmt(debtBefore)} ₽',
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        SizedBox(width: 18, child: Text(mark, style: TextStyle(fontSize: 13, color: color))),
        Expanded(child: Text(
          c['kind'] == 'prior' ? 'Входящая задолженность' : label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: status == 'untouched' ? FontWeight.w400 : FontWeight.w600,
            color: status == 'untouched' ? cs.onSurface.withAlpha(140) : cs.onSurface,
          ),
        )),
        Text(value, style: TextStyle(
          fontSize: 11.5, color: color,
          fontFeatures: const [FontFeature.tabularFigures()],
        )),
      ]),
    );
  }

  // ═══════ Диалог перерасчёта ═══════

  void _showRecalcDialog() {
    _showServiceAmountSheet(
      title: 'Перерасчёт',
      icon: Icons.calculate,
      color: AppTheme.accent(context),
      hint: 'Сумма (минус для уменьшения)',
      endpoint: '/payment-documents/${widget.docId}/recalc',
      opType: 'recalc',
      allowNegative: true,
    );
  }

  // ═══════ Диалог начисления ═══════

  void _showChargeDialog() {
    _showServiceAmountSheet(
      title: 'Начисление',
      icon: Icons.add_circle_outline,
      color: AppTheme.orange(context),
      hint: 'Сумма начисления',
      endpoint: '/payment-documents/${widget.docId}/charge',
      opType: 'charge',
      allowNegative: false,
    );
  }

  void _showServiceAmountSheet({
    required String title,
    required IconData icon,
    required Color color,
    required String hint,
    required String endpoint,
    required String opType,
    required bool allowNegative,
  }) {
    final services = _details?['services'] as List? ?? [];
    String? selectedService;
    final amountCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    DateTime paymentDate = DateTime.now();

    _showStyledSheet(
      title: title,
      icon: icon,
      color: color,
      actionLabel: 'Применить',
      onAction: () async {
        if (selectedService == null) return false;
        final amount = double.tryParse(amountCtrl.text.replaceAll(',', '.'));
        if (amount == null || (!allowNegative && amount <= 0)) return false;
        return _executeOperation(
          endpoint,
          {
            'service': selectedService,
            'amount': amount,
            if (noteCtrl.text.isNotEmpty) 'note': noteCtrl.text,
            'payment_date': '${paymentDate.year}-${paymentDate.month.toString().padLeft(2, '0')}-${paymentDate.day.toString().padLeft(2, '0')}',
          },
          title,
          operationType: opType == 'recalc'
              ? OutboxOperationType.cashierRecalc
              : OutboxOperationType.cashierCharge,
          amount: amount,
        );
      },
      bodyBuilder: (ctx, setSheetState) => Column(mainAxisSize: MainAxisSize.min, children: [
        _serviceSelector(services, selectedService, (v) => setSheetState(() => selectedService = v)),
        _styledInput(amountCtrl, hint, suffix: '₽', signed: allowNegative),
        _styledInput(noteCtrl, 'Комментарий', decimal: false),
        // Дата платежа
        _datePickerRow('Дата платежа', paymentDate, (d) => setSheetState(() => paymentDate = d)),
      ]),
    );
  }

  // ═══════ Авто-оплата ═══════

  void _showAutoPayDialog() {
    final totals = _details?['totals'] as Map<String, dynamic>? ?? {};
    final totalDebt = (totals['debt_end'] as num?)?.toDouble() ?? 0;
    if (totalDebt <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Нет долгов')));
      return;
    }
    final amountCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    DateTime paymentDate = DateTime.now();

    _showStyledSheet(
      title: 'Авто-оплата',
      icon: Icons.auto_fix_high,
      color: AppTheme.systemTeal,
      actionLabel: 'Оплатить',
      onAction: () async {
        final amount = double.tryParse(amountCtrl.text.replaceAll(',', '.'));
        if (amount == null || amount <= 0) return false;
        return _executeOperation(
          '/payment-documents/${widget.docId}/pay-auto',
          {
            'total_amount': amount,
            if (noteCtrl.text.isNotEmpty) 'note': noteCtrl.text,
            'payment_date': '${paymentDate.year}-${paymentDate.month.toString().padLeft(2, '0')}-${paymentDate.day.toString().padLeft(2, '0')}',
          },
          'Авто-оплата',
          operationType: OutboxOperationType.cashierPayAuto,
          amount: amount,
        );
      },
      bodyBuilder: (ctx, setSheetState) => Column(mainAxisSize: MainAxisSize.min, children: [
        IosGlassCard(
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.all(14),
          tintColor: AppTheme.systemTeal,
          child: Row(children: [
            const Icon(Icons.info_outline, color: AppTheme.systemTeal, size: 20),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Общий долг: ${_fmt(totalDebt)} ₽', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              const SizedBox(height: 2),
              Text('Сумма будет распределена пропорционально долгам', style: TextStyle(fontSize: 11, color: Theme.of(ctx).colorScheme.onSurface.withAlpha(140))),
            ])),
          ]),
        ),
        _styledInput(amountCtrl, 'Общая сумма оплаты', suffix: '₽'),
        _styledInput(noteCtrl, 'Комментарий', decimal: false),
        _datePickerRow('Дата платежа', paymentDate, (d) => setSheetState(() => paymentDate = d)),
      ]),
    );
  }

  // ═══════ Корректировка ═══════

  void _showCorrectionDialog() {
    final services = _details?['services'] as List? ?? [];
    String? selectedService;
    String? selectedField;
    final valueCtrl = TextEditingController();
    final noteCtrl = TextEditingController();

    final fieldLabels = {
      'debt_start': 'Долг на начало',
      'charged': 'Начислено',
      'paid': 'Оплачено',
      'recalc': 'Перерасчёт',
      'debt_end': 'Долг на конец',
    };
    final fieldIcons = {
      'debt_start': Icons.arrow_forward,
      'charged': Icons.receipt_long,
      'paid': Icons.payments,
      'recalc': Icons.calculate,
      'debt_end': Icons.arrow_back,
    };

    _showStyledSheet(
      title: 'Корректировка',
      icon: Icons.edit_note,
      color: AppTheme.orange(context),
      initialSize: 0.85,
      actionLabel: 'Применить',
      onAction: () async {
        if (selectedService == null || selectedField == null) return false;
        final value = double.tryParse(valueCtrl.text.replaceAll(',', '.'));
        if (value == null) return false;
        if (noteCtrl.text.length < 3) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: const Text('Укажите причину (мин 3 символа)'),
            backgroundColor: AppTheme.red(context),
          ));
          return false;
        }
        return _executeOperation(
          '/payment-documents/${widget.docId}/correct',
          {
            'service': selectedService,
            'field': selectedField,
            'value': value,
            'note': noteCtrl.text,
          },
          'Корректировка',
          operationType: OutboxOperationType.cashierCorrection,
          amount: value,
        );
      },
      bodyBuilder: (ctx, setSheetState) => Column(mainAxisSize: MainAxisSize.min, children: [
        _serviceSelector(services, selectedService, (v) => setSheetState(() => selectedService = v)),
        const SizedBox(height: 4),
        Text('Выберите поле', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
        const SizedBox(height: 8),
        ...fieldLabels.entries.map((e) {
          final isSelected = selectedField == e.key;
          final currentVal = selectedService != null ? _getServiceFieldValue(selectedService!, e.key) : null;
          final orange = AppTheme.orange(ctx);
          return GestureDetector(
            onTap: () => setSheetState(() => selectedField = e.key),
            child: Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: isSelected ? orange.withAlpha(28) : AppTheme.subtleFill(ctx),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: isSelected ? orange : AppTheme.glassBorder(ctx)),
              ),
              child: Row(children: [
                Icon(fieldIcons[e.key] ?? Icons.edit, size: 18, color: isSelected ? orange : Theme.of(ctx).colorScheme.onSurface.withAlpha(120)),
                const SizedBox(width: 12),
                Expanded(child: Text(e.value, style: TextStyle(fontSize: 13, fontWeight: isSelected ? FontWeight.w600 : null))),
                if (currentVal != null) Text('${_fmt(currentVal)} ₽', style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurface.withAlpha(130))),
              ]),
            ),
          );
        }),
        const SizedBox(height: 12),
        _styledInput(valueCtrl, 'Новое значение', suffix: '₽', signed: true),
        _styledInput(noteCtrl, 'Причина (обязательно)', decimal: false),
      ]),
    );
  }

  dynamic _getServiceFieldValue(String serviceKey, String fieldKey) {
    final services = _details?['services'] as List? ?? [];
    final svc = services.firstWhere((s) => s['key'] == serviceKey, orElse: () => {});
    return svc[fieldKey] ?? 0;
  }

  // ═══════ Отмена / Redo ═══════

  void _confirmUndo() {
    _showConfirmSheet(
      title: 'Отменить последнее действие?',
      icon: Icons.undo_rounded,
      color: AppTheme.orange(context),
      description: 'Будет отменена последняя операция. Значение вернётся к состоянию до неё.\n\nМаксимум 10 отмен подряд.',
      actionLabel: 'Да, отменить',
      onAction: () async {
        final idemKey = const Uuid().v4();
        try {
          final dio = ref.read(dioProvider);
          final resp = await dio.post(
            '/payment-documents/${widget.docId}/undo',
            options: Options(headers: {'Idempotency-Key': idemKey}),
          );
          final data = resp.data;
          final undone = data['undone_operation'];
          final remaining = data['undos_remaining'];
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('⏪ Отменена: ${undone['type_label']} ${undone['service_label']} (${_fmt(undone['amount'])}₽). Осталось: $remaining'),
              backgroundColor: AppTheme.orange(context), duration: const Duration(seconds: 4),
            ));
          }
          await _loadDetails(silent: true);
        } catch (e) {
          _showError(e);
        }
      },
    );
  }

  void _confirmRedo() {
    _showConfirmSheet(
      title: 'Вернуть отменённое действие?',
      icon: Icons.redo,
      color: AppTheme.accent(context),
      description: 'Последняя отменённая операция будет восстановлена.',
      actionLabel: 'Да, вернуть',
      onAction: () async {
        final idemKey = const Uuid().v4();
        try {
          final dio = ref.read(dioProvider);
          final resp = await dio.post(
            '/payment-documents/${widget.docId}/redo',
            options: Options(headers: {'Idempotency-Key': idemKey}),
          );
          final data = resp.data;
          final restored = data['restored_operation'];
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('⏩ Восстановлена: ${restored['type_label']} ${restored['service_label']} (${_fmt(restored['amount'])}₽)'),
              backgroundColor: AppTheme.accent(context), duration: const Duration(seconds: 4),
            ));
          }
          await _loadDetails(silent: true);
        } catch (e) {
          _showError(e);
        }
      },
    );
  }

  void _showConfirmSheet({
    required String title, required IconData icon, required Color color,
    required String description, required String actionLabel, required VoidCallback onAction,
  }) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return Container(
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            IosSheetHeader(title: title, icon: icon, iconColor: color),
            Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(description, style: TextStyle(fontSize: 14, color: cs.onSurface.withAlpha(155), height: 1.45), textAlign: TextAlign.center),
                const SizedBox(height: 20),
                Row(children: [
                  Expanded(child: OutlinedButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Нет'),
                  )),
                  const SizedBox(width: 10),
                  Expanded(flex: 2, child: FilledButton.icon(
                    onPressed: () { Navigator.pop(ctx); onAction(); },
                    icon: Icon(icon, size: 18),
                    label: Text(actionLabel),
                    style: FilledButton.styleFrom(backgroundColor: color),
                  )),
                ]),
              ]),
            ),
          ]),
        );
      },
    );
  }

  void _showError(dynamic e) {
    if (!mounted) return;
    final msg = ErrorMessageMapper.map(e as Object);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: AppTheme.red(context)),
    );
  }

  Future<bool> _executeOperation(
    String endpoint,
    Map<String, dynamic> body,
    String label, {
    required String operationType,
    double? amount,
  }) async {
    final idemKey = const Uuid().v4();
    final clientCreatedAt = DateTime.now().toUtc();
    final payload = Map<String, dynamic>.from(body)
      ..['client_tx_id'] = idemKey
      ..['client_created_at'] = clientCreatedAt.toIso8601String();

    try {
      final dio = ref.read(dioProvider);
      await dio.post(
        endpoint,
        data: payload,
        options: Options(headers: {'Idempotency-Key': idemKey}),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✅ $label выполнена'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
      await _loadDetails(silent: true);
      return true;
    } catch (e) {
      // Если интернета нет или сервер не ответил после быстрых ретраев —
      // атомарно сохраняем операцию в персистентную очередь offline_outbox
      // с тем же самым Idempotency-Key.
      if (isNetworkError(e)) {
        final scope = ref.read(outboxActorScopeProvider);
        final accNum = _details?['account_number']?.toString() ?? '';
        final amountText = amount != null ? '${_fmt(amount)} ₽' : '';
        final humanTitle = [
          label,
          if (amountText.isNotEmpty) amountText,
          if (accNum.isNotEmpty) 'л/с $accNum',
        ].join(' · ');

        await ref.read(offlineOutboxRepositoryProvider).enqueue(
              organizationId: scope.organizationId,
              userId: scope.userId,
              idempotencyKey: idemKey,
              operationType: operationType,
              title: humanTitle,
              endpoint: endpoint,
              method: 'POST',
              payload: payload,
              clientCreatedAt: clientCreatedAt,
              docId: widget.docId,
              amount: amount,
              accountNumber: accNum.isNotEmpty ? accNum : null,
            );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text(
                'Связи нет — платёж сохранён в очередь на устройстве и '
                'отправится автоматически, как только появится интернет',
              ),
              backgroundColor: AppTheme.orange(context),
              duration: const Duration(seconds: 5),
              action: SnackBarAction(
                label: 'Очередь',
                textColor: Colors.white,
                onPressed: () {
                  if (mounted) showSyncCenterSheet(context);
                },
              ),
            ),
          );
        }
        return true;
      }

      // Бизнес-ошибка сервера (400/403/404/422) — не закрываем лист и не
      // очищаем поля формы!
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ErrorMessageMapper.map(e)),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return false;
    }
  }

  // ═══════ Чек об оплате с расчётом периодов + QR ═══════

  void _showReceipt() async {
    final d = _details;
    if (d == null) return;

    // Учитываем локально принятые офлайн-платежи, ожидающие отправки в очереди.
    final pendingOps =
        ref.read(outboxDocItemsProvider(widget.docId)).value ?? const <OfflineOutboxDb>[];
    final pendingPaidSum = _pendingPaymentSum(pendingOps);

    // Загружаем данные чека с backend; при отсутствии сети — строим офлайн
    // на базе кэшированных реквизитов организации (включая банковский QR по ГОСТ).
    Map<String, dynamic>? receiptData;
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/payment-documents/${widget.docId}/receipt-data');
      if (resp.data is Map) {
        receiptData = Map<String, dynamic>.from(resp.data as Map);
      }
    } catch (_) {
      receiptData = null;
    }

    Map<String, dynamic>? cachedOrg;
    if (receiptData == null) {
      cachedOrg = await ref.read(offlineCacheStoreProvider).getDefaultOrgRequisites();
    }

    final services = (receiptData?['services'] ?? d['services']) as List? ?? [];
    final serverTotalPaid = (receiptData?['total_paid'] as num?)?.toDouble() ??
        services.fold<double>(0, (sum, s) => sum + ((s['paid'] as num?)?.toDouble() ?? 0));
    final totalPaid = serverTotalPaid + pendingPaidSum;
    final totalDebt = (receiptData?['total_debt'] as num?)?.toDouble() ??
        services.fold<double>(0, (sum, s) => sum + ((s['debt_end'] as num?)?.toDouble() ?? 0));

    final cardDebt = (d['totals'] as Map?)?['debt_end'] as num? ?? 0;
    final rawEffectiveDebt = receiptData != null
        ? totalDebt
        : (cardDebt > 0.01 ? cardDebt.toDouble() : 0.0);
    final effectiveDebt = (rawEffectiveDebt - pendingPaidSum).clamp(0.0, double.infinity);

    String? qrString = receiptData?['qr_string'] as String?;
    String? qrBytesB64 = receiptData?['qr_bytes'] as String?;
    String? qrError = receiptData?['qr_error'] as String?;

    // Офлайн-сборка банковского QR (ГОСТ Р 56042-2014, ST00011, CP1251)
    // из кэшированных реквизитов организации.
    if (receiptData == null || (pendingPaidSum > 0.01 && effectiveDebt > 0.01)) {
      final orgSource = (receiptData?['org'] as Map<String, dynamic>?) ?? cachedOrg;
      if (effectiveDebt > 0.01) {
        final offlineQr = GostQrBuilder.build(
          orgRequisites: orgSource,
          accountNumber: (receiptData?['account_number'] ?? d['account_number'] ?? '').toString(),
          amountRub: effectiveDebt,
          periodDateIso: (receiptData?['period_date'] ?? d['period_date'])?.toString(),
        );
        if (offlineQr.isValid) {
          qrString = offlineQr.qrString;
          qrBytesB64 = offlineQr.qrBytesBase64;
          qrError = null;
        } else {
          qrString = null;
          qrBytesB64 = null;
          qrError = offlineQr.error;
        }
      }
    }

    final periodLines = (receiptData?['payment_period_lines'] as List? ?? [])
        .cast<Map<String, dynamic>>();
    final recalcLines = (receiptData?['recalc_lines'] as List? ?? [])
        .cast<Map<String, dynamic>>();
    final servicePeriods = <String, String>{
      for (final l in (receiptData?['service_payment_lines'] as List? ?? []).cast<Map>())
        if ((l['periods'] as String? ?? '').isNotEmpty) l['key'] as String: l['periods'] as String,
    };
    final debtPeriodLabel = receiptData?['debt_period_label'] as String? ?? '';
    final overpayment = (receiptData?['overpayment'] as num?)?.toDouble() ?? 0;
    final org = (receiptData?['org'] as Map<String, dynamic>?) ??
        (cachedOrg != null
            ? {
                'name': cachedOrg['org_name'] ?? cachedOrg['name'] ?? '',
                'bank_name': cachedOrg['bank_name'] ?? '',
                'bik': cachedOrg['bik'] ?? '',
                'account_number': cachedOrg['account_number'] ?? '',
                'corr_account': cachedOrg['corr_account'] ?? '',
                'inn': cachedOrg['inn'] ?? '',
                'kpp': cachedOrg['kpp'] ?? '',
              }
            : <String, dynamic>{});
    final periodLabel = receiptData?['period_label'] as String? ?? _formatPeriod(d['period_date']);

    final qrAmount = pendingPaidSum > 0.01
        ? effectiveDebt
        : ((receiptData?['qr_amount'] as num?)?.toDouble() ?? effectiveDebt);

    final hasData = totalPaid > 0.01 || effectiveDebt > 0.01 || overpayment > 0.01;

    if (!hasData) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Нет данных для формирования чека')),
        );
      }
      return;
    }

    final now = DateTime.now();
    final dateStr = '${now.day.toString().padLeft(2, '0')}.${now.month.toString().padLeft(2, '0')}.${now.year}';
    final timeStr = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) {
        return Dialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.cardCornerRadius)),
          child: Container(
            width: 380,
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
            padding: const EdgeInsets.all(24),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // === Заголовок ===
                  const Icon(Icons.receipt_long, size: 40, color: AppTheme.systemIndigo),
                  const SizedBox(height: 8),
                  const Text('ЧЕК ОБ ОПЛАТЕ', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.black87)),
                  Text('$dateStr  $timeStr', style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),

                  // Организация
                  if (org['name'] != null && (org['name'] as String).isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(org['name'], style: TextStyle(fontSize: 11, color: Colors.grey.shade700), textAlign: TextAlign.center),
                  ],
                  const SizedBox(height: 16),

                  _receiptDivider(),

                  // === Данные плательщика ===
                  _receiptRow('Плательщик:', receiptData?['fio'] ?? d['fio'] ?? '—'),
                  _receiptRow('Лицевой счёт:', receiptData?['account_number'] ?? d['account_number'] ?? '—'),
                  _receiptRow('Адрес:', receiptData?['address'] ?? d['address'] ?? '—'),
                  // Период оплаты — строки готовит бэкенд.
                  if (periodLines.isNotEmpty)
                    ...periodLines.map((l) => _receiptRow(
                          l['label'] as String? ?? '',
                          l['value'] as String? ?? '',
                        ))
                  else
                    // Оплаты по документу не было — печатаем период документа,
                    // иначе в чеке вообще не будет периода.
                    _receiptRow('Период:', periodLabel),
                  // Перерасчёт печатается всегда, когда он был: и с оплатой, и
                  // без неё.
                  ...recalcLines.map((l) => _receiptRow(
                        l['label'] as String? ?? '',
                        l['value'] as String? ?? '',
                      )),
                  if ((receiptData?['area'] ?? d['area']) != null)
                    _receiptRow('Площадь:', '${receiptData?['area'] ?? d['area']} м²'),

                  _receiptDivider(),

                  // === Услуги ===
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Услуги:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.black87)),
                  ),
                  const SizedBox(height: 6),
                  ...services.where((s) => ((s['paid'] as num?)?.toDouble() ?? 0) > 0 || ((s['charged'] as num?)?.toDouble() ?? 0) > 0).map((s) {
                    final paid = (s['paid'] as num?)?.toDouble() ?? 0;
                    final charged = (s['charged'] as num?)?.toDouble() ?? 0;
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s['label'] ?? s['key'] ?? '',
                                  style: const TextStyle(fontSize: 12, color: Colors.black87),
                                ),
                                if (paid > 0 && servicePeriods[s['key']] != null)
                                  Text(
                                    servicePeriods[s['key']]!,
                                    style: TextStyle(fontSize: 10.5, color: Colors.grey.shade700),
                                  ),
                              ],
                            ),
                          ),
                          if (paid > 0)
                            Text(
                              '${_fmt(paid)} ₽',
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.black87),
                            )
                          else
                            Text(
                              'начисл. ${_fmt(charged)} ₽',
                              style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                            ),
                        ],
                      ),
                    );
                  }),

                  _receiptDivider(),

                  // === Итого ===
                  if (totalPaid > 0)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('ИТОГО ОПЛАЧЕНО:', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.black87)),
                        Text('${_fmt(totalPaid)} ₽', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.green(ctx))),
                      ],
                    ),

                  const SizedBox(height: 4),

                  // Долг ИЛИ переплата — одновременно быть не может
                  if (effectiveDebt > 0.01)
                    Column(children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Остаток долга:', style: TextStyle(fontSize: 12, color: AppTheme.red(ctx))),
                          Text(
                            '${_fmt(effectiveDebt)} ₽',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.red(ctx)),
                          ),
                        ],
                      ),
                      // За КАКИЕ месяцы — сразу под суммой. Бэкенд выводит
                      // раскладку из самой суммы долга, поэтому названные
                      // месяцы складываются в неё.
                      if (debtPeriodLabel.isNotEmpty)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              'за $debtPeriodLabel',
                              style: TextStyle(fontSize: 10.5, color: AppTheme.red(ctx).withAlpha(190)),
                            ),
                          ),
                        ),
                    ])
                  else if (overpayment > 0.01)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Переплата:', style: TextStyle(fontSize: 12, color: AppTheme.green(ctx))),
                        Text('${_fmt(overpayment)} ₽', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.green(ctx))),
                      ],
                    )
                  else
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Задолженности нет', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.green(ctx))),
                        Text('0.00 ₽', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.green(ctx))),
                      ],
                    ),

                  // Периоды долга печатаются прямо под суммой долга выше.
                  // Отдельный блок «Долг за периоды» убран: он повторял ту же
                  // информацию в другом месте чека, и жилец видел период
                  // дважды.

                  // === QR код для оплаты ===
                  // Показываем ВСЕГДА, когда есть долг. Раньше условие шло по
                  // totalDebt, а сумма долга в чеке — по effectiveDebt: при
                  // расхождении жилец получал чек с долгом и без QR.
                  if (effectiveDebt > 0.01) ...[
                    _receiptDivider(),
                    const Text('Оплата по QR-коду', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.black87)),
                    const SizedBox(height: 4),
                    if (qrString != null && qrString.isNotEmpty) ...[
                      Text(
                        'Банковский QR-код (ГОСТ Р 56042-2014) для оплаты жилищно-коммунальных услуг (ЖКХ) на расчётный счёт УК',
                        style: TextStyle(fontSize: 9.5, color: Colors.grey.shade600),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Center(
                        child: _buildQrWidget(qrBytesB64, qrString, 160),
                      ),
                      const SizedBox(height: 4),
                      Text('Сумма: ${_fmt(qrAmount)} ₽', style: TextStyle(fontSize: 11, color: Colors.grey.shade700)),
                    ] else
                      // Кассир должен узнать, ЧТО заполнить, а не смотреть на
                      // пустое место.
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          qrError ?? 'QR-код недоступен',
                          style: TextStyle(fontSize: 10.5, color: AppTheme.orange(ctx)),
                          textAlign: TextAlign.center,
                        ),
                      ),
                  ],

                  _receiptDivider(),

                  // Банковские реквизиты
                  if (org['bank_name'] != null && (org['bank_name'] as String).isNotEmpty) ...[
                    Text(
                      'Банк: ${org['bank_name']}  БИК: ${org['bik'] ?? ''}  р/с: ${org['account_number'] ?? ''}',
                      style: TextStyle(fontSize: 9, color: Colors.grey.shade500),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                  ],

                  Text('Спасибо за оплату!', style: TextStyle(fontSize: 12, color: Colors.grey.shade500, fontStyle: FontStyle.italic)),

                  const SizedBox(height: 20),

                  // === Кнопки ===
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => Navigator.pop(ctx),
                          icon: const Icon(Icons.close, size: 16),
                          label: const Text('Закрыть'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.grey.shade700,
                            side: BorderSide(color: Colors.grey.shade300),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () => _generateAndSharePdf(
                            receiptData ?? d, services, totalPaid, dateStr, timeStr,
                            qrString: qrString, qrBytesB64: qrBytesB64,
                            qrAmount: qrAmount, qrError: qrError,
                            totalDebt: effectiveDebt, overpayment: overpayment, org: org,
                            // Те же строки, что в диалоге: PDF и экран обязаны
                            // показывать жильцу один и тот же период.
                            periodLines: periodLines, debtPeriodLabel: debtPeriodLabel,
                            recalcLines: recalcLines, servicePeriods: servicePeriods,
                          ),
                          icon: const Icon(Icons.picture_as_pdf, size: 16),
                          label: const Text('PDF'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.systemIndigo,
                            foregroundColor: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _receiptDivider() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: List.generate(30, (_) => Expanded(
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 1),
            height: 1,
            color: Colors.grey.shade300,
          ),
        )),
      ),
    );
  }

  Widget _receiptRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            // 150, а не 110: подписи периода оплаты длиннее («В т.ч.
            // погашение долга за:», «Погашение входящей задолженности:») и
            // при 110 рвались на три строки.
            width: 150,
            child: Text(label, style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600)),
          ),
          Expanded(
            child: Text(value, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Colors.black87)),
          ),
        ],
      ),
    );
  }

  /// Байты для QR: от бэкенда или своим кодированием CP1251.
  ///
  /// ПУТИ UTF-8 ЗДЕСЬ НЕТ — ЭТО НАМЕРЕННО.
  ///     `QrImageView(data: строка)` прогоняет её через `utf8.encode`,
  ///     и в код попадают UTF-8 байты вопреки маркеру ST00011. Банк
  ///     читает байты и показывает каракули («Р”Р°РіРµСЃС‚Р°РЅ»).
  ///     Раньше это был «безобидный» fallback на случай старого
  ///     бэкенда — и именно он срабатывал, рисуя нерабочий QR молча.
  ///
  ///     Теперь при пустом `qr_bytes` строка кодируется в CP1251
  ///     самостоятельно (`cp1251Encode`): QR верный и со старым
  ///     сервером.
  Uint8List? _qrPayload(String? qrBytesB64, String? qrString) {
    if (qrBytesB64 != null && qrBytesB64.isNotEmpty) {
      try {
        return base64Decode(qrBytesB64);
      } catch (_) {
        // Поле испорчено — кодируем строку сами, ниже.
      }
    }
    if (qrString != null && qrString.isNotEmpty) {
      return cp1251Encode(qrString);
    }
    return null;
  }

  /// QR виджет из байтов CP1251.
  Widget _buildQrWidget(String? qrBytesB64, String? qrString, double size) {
    final bytes = _qrPayload(qrBytesB64, qrString);
    if (bytes == null) return const SizedBox.shrink();
    final qr = QrCode.fromUint8List(
      data: bytes,
      errorCorrectLevel: QrErrorCorrectLevel.M,
    );
    return QrImageView.withQr(
      qr: qr,
      size: size,
      backgroundColor: Colors.white,
    );
  }

  Future<void> _generateAndSharePdf(
    Map<String, dynamic> d, List services, double totalPaid, String date, String time, {
    String? qrString, String? qrBytesB64, double? qrAmount, String? qrError, double totalDebt = 0,
    double overpayment = 0, Map<String, dynamic>? org,
    // Период оплаты и долга приходят готовыми строками с бэкенда, чтобы PDF и
    // диалог не пересчитывали их по-разному.
    List<Map<String, dynamic>> periodLines = const [],
    Map<String, String> servicePeriods = const {},
    List<Map<String, dynamic>> recalcLines = const [],
    String debtPeriodLabel = '',
  }) async {
    try {
      final fontData = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
      final ttf = pw.Font.ttf(fontData);

      final pdf = pw.Document(
        theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
      );
      final paidServices = services.where((s) => ((s['paid'] as num?)?.toDouble() ?? 0) > 0).toList();
      // totalDebt уже посчитан по накопительному балансу (backend).
      // Fallback по sum(debt_end) недопустим: при переплате он даёт ложный долг.
      final debtEnd = totalDebt;

      // QR — векторный, из тех же CP1251-байтов (см. pdfQrCode: PNG с
      // прозрачным фоном и без тихой зоны банки не читали).
      Uint8List? qrPdfBytes;
      if (debtEnd > 0.01) {
        qrPdfBytes = _qrPayload(qrBytesB64, qrString);
      }
      final qrSum = qrAmount ?? debtEnd;

      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a5,
          margin: const pw.EdgeInsets.all(24),
          theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
          build: (pw.Context context) {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                // Заголовок
                pw.Center(
                  child: pw.Text('ЧЕК ОБ ОПЛАТЕ', style: pw.TextStyle(font: ttf, fontSize: 20, fontWeight: pw.FontWeight.bold)),
                ),
                pw.Center(
                  child: pw.Text('$date  $time', style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.grey700)),
                ),
                if (org != null && (org['name'] ?? '').toString().isNotEmpty)
                  pw.Center(
                    child: pw.Text(org['name'], style: pw.TextStyle(font: ttf, fontSize: 9, color: PdfColors.grey600)),
                  ),
                pw.SizedBox(height: 12),
                pw.Divider(thickness: 1.5),
                pw.SizedBox(height: 8),

                // Данные плательщика
                _pdfInfoRow('Плательщик:', d['fio'] ?? '—', ttf),
                _pdfInfoRow('Лицевой счёт:', d['account_number'] ?? '—', ttf),
                _pdfInfoRow('Адрес:', d['address'] ?? '—', ttf),
                // Период оплаты — те же строки, что в диалоге (считает бэкенд).
                if (periodLines.isNotEmpty)
                  ...periodLines.map((l) => _pdfInfoRow(
                        l['label'] as String? ?? '',
                        l['value'] as String? ?? '',
                        ttf,
                      ))
                else
                  _pdfInfoRow('Период:', d['period_label'] ?? _formatPeriod(d['period_date']), ttf),
                // Перерасчёт — и с оплатой, и без неё.
                ...recalcLines.map((l) => _pdfInfoRow(
                      l['label'] as String? ?? '',
                      l['value'] as String? ?? '',
                      ttf,
                    )),
                if (d['area'] != null) _pdfInfoRow('Площадь:', '${d['area']} м²', ttf),

                pw.SizedBox(height: 10),
                pw.Divider(),
                pw.SizedBox(height: 6),

                // Таблица услуг
                if (paidServices.isNotEmpty) ...[
                  pw.Text('Оплаченные услуги:', style: pw.TextStyle(font: ttf, fontSize: 11, fontWeight: pw.FontWeight.bold)),
                  pw.SizedBox(height: 4),
                  pw.Table(
                    border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
                    columnWidths: {0: const pw.FlexColumnWidth(3), 1: const pw.FlexColumnWidth(1)},
                    children: [
                      pw.TableRow(
                        decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                        children: [
                          pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Услуга', style: pw.TextStyle(font: ttf, fontWeight: pw.FontWeight.bold, fontSize: 9))),
                          pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Сумма', style: pw.TextStyle(font: ttf, fontWeight: pw.FontWeight.bold, fontSize: 9), textAlign: pw.TextAlign.right)),
                        ],
                      ),
                      ...paidServices.map((s) => pw.TableRow(
                        children: [
                          pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              pw.Text(s['label'] ?? s['key'] ?? '', style: pw.TextStyle(font: ttf, fontSize: 9)),
                              // За какие месяцы этой услуги внесены деньги.
                              if (servicePeriods[s['key']] != null)
                                pw.Text(servicePeriods[s['key']]!, style: pw.TextStyle(font: ttf, fontSize: 7.5, color: PdfColors.grey700)),
                            ],
                          )),
                          pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('${_fmt(s['paid'])} р.', style: pw.TextStyle(font: ttf, fontSize: 9), textAlign: pw.TextAlign.right)),
                        ],
                      )),
                    ],
                  ),
                  pw.SizedBox(height: 8),
                ],

                pw.Divider(thickness: 1.5),
                pw.SizedBox(height: 6),

                // Итого
                if (totalPaid > 0)
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('ИТОГО ОПЛАЧЕНО:', style: pw.TextStyle(font: ttf, fontSize: 13, fontWeight: pw.FontWeight.bold)),
                      pw.Text('${_fmt(totalPaid)} р.', style: pw.TextStyle(font: ttf, fontSize: 13, fontWeight: pw.FontWeight.bold)),
                    ],
                  ),
                pw.SizedBox(height: 3),
                // Долг ИЛИ переплата — одновременно быть не может
                if (debtEnd > 0.01)
                  pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text('Остаток долга:', style: pw.TextStyle(font: ttf, fontSize: 9, color: PdfColors.red700)),
                        pw.Text('${_fmt(debtEnd)} р.', style: pw.TextStyle(font: ttf, fontSize: 9, color: PdfColors.red700)),
                      ],
                    ),
                    // За какие месяцы — сразу под суммой, как в диалоге.
                    if (debtPeriodLabel.isNotEmpty)
                      pw.Text('за $debtPeriodLabel',
                          style: pw.TextStyle(font: ttf, fontSize: 8, color: PdfColors.red400)),
                  ])
                else if (overpayment > 0.01)
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('Переплата:', style: pw.TextStyle(font: ttf, fontSize: 9, color: PdfColors.green700)),
                      pw.Text('${_fmt(overpayment)} р.', style: pw.TextStyle(font: ttf, fontSize: 9, color: PdfColors.green700)),
                    ],
                  )
                else
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('Задолженности нет', style: pw.TextStyle(font: ttf, fontSize: 9, color: PdfColors.green700)),
                      pw.Text('0.00 р.', style: pw.TextStyle(font: ttf, fontSize: 9, color: PdfColors.green700)),
                    ],
                  ),


                // QR код — есть долг, значит есть и чем его заплатить.
                if (debtEnd > 0.01) ...[
                  pw.SizedBox(height: 8),
                  pw.Divider(),
                  pw.SizedBox(height: 4),
                  pw.Center(child: pw.Text('Оплата по QR-коду', style: pw.TextStyle(font: ttf, fontSize: 10, fontWeight: pw.FontWeight.bold))),
                  pw.SizedBox(height: 4),
                  if (qrPdfBytes != null) ...[
                    pw.Center(child: pdfQrCode(qrPdfBytes)),
                    pw.SizedBox(height: 2),
                    pw.Center(child: pw.Text('Отсканируйте для оплаты • ${_fmt(qrSum)} р.', style: pw.TextStyle(font: ttf, fontSize: 8, color: PdfColors.grey600))),
                  ] else
                    pw.Center(child: pw.Text(
                      qrError ?? 'QR-код недоступен',
                      style: pw.TextStyle(font: ttf, fontSize: 8, color: PdfColors.orange800),
                    )),
                ],

                pw.SizedBox(height: 10),
                pw.Divider(),
                pw.SizedBox(height: 4),

                // Банковские реквизиты
                if (org != null && (org['bank_name'] ?? '').toString().isNotEmpty)
                  pw.Center(
                    child: pw.Text(
                      'Банк: ${org['bank_name']}  БИК: ${org['bik'] ?? ''}  р/с: ${org['account_number'] ?? ''}',
                      style: pw.TextStyle(font: ttf, fontSize: 7, color: PdfColors.grey500),
                    ),
                  ),

                pw.SizedBox(height: 4),
                pw.Center(
                  child: pw.Text('Спасибо за оплату!', style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.grey600)),
                ),
              ],
            );
          },
        ),
      );

      final dir = await getTemporaryDirectory();
      final fileName = 'check_${d['account_number'] ?? 'receipt'}_${date.replaceAll('.', '')}.pdf';
      final file = File('${dir.path}/$fileName');
      await file.writeAsBytes(await pdf.save());

      if (mounted) {
        final savedPath = await FileExportHelper.exportFile(
          sourceFile: file,
          fileName: fileName,
          mimeType: 'application/pdf',
          subject: 'Чек об оплате — ${d['fio'] ?? ''}',
        );
        if (savedPath != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('✅ Чек сохранён: $savedPath'), backgroundColor: AppTheme.green(context)),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось сформировать PDF: ${ErrorMessageMapper.map(e)}'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    }
  }

  pw.Widget _pdfInfoRow(String label, String value, pw.Font ttf) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          // 140, а не 100: длинные подписи периода оплаты не должны рваться.
          pw.SizedBox(width: 140, child: pw.Text(label, style: pw.TextStyle(font: ttf, fontSize: 9.5, color: PdfColors.grey700))),
          pw.Expanded(child: pw.Text(value, style: pw.TextStyle(font: ttf, fontSize: 10, fontWeight: pw.FontWeight.bold))),
        ],
      ),
    );
  }


  // ═══════ История операций ═══════

  void _showHistory() async {
    List<Map<String, dynamic>> serverOps = [];
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/payment-documents/${widget.docId}/operations');
      serverOps = ((resp.data['operations'] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (e) {
      // Если сети нет, но есть локальные операции в очереди — показываем их!
      final localOnly =
          ref.read(outboxDocItemsProvider(widget.docId)).value ?? const <OfflineOutboxDb>[];
      if (!isNetworkError(e) || localOnly.isEmpty) {
        _showError(e);
        return;
      }
    }

    // Мержим локальные ожидающие операции из offline_outbox и убираем дубли
    // по client_tx_id == idempotencyKey.
    final serverTxIds = {
      for (final op in serverOps)
        if (op['client_tx_id'] != null) op['client_tx_id'].toString(),
    };
    final localPending =
        ref.read(outboxDocItemsProvider(widget.docId)).value ?? const <OfflineOutboxDb>[];
    final mergedOps = <Map<String, dynamic>>[
      for (final item in localPending.reversed)
        if (!serverTxIds.contains(item.idempotencyKey))
          {
            'id': -item.id,
            'operation_type': item.operationType == OutboxOperationType.cashierPayment ||
                    item.operationType == OutboxOperationType.cashierPayAuto
                ? 'payment'
                : item.operationType,
            'operation_label': item.status == OutboxStatus.failedNeedsReview
                ? 'Ошибка отправки'
                : 'Ожидает отправки',
            'service_label': item.title,
            'amount': item.amount ?? 0.0,
            'is_undone': false,
            'note': item.lastErrorRu ?? 'Сохранено на устройстве до появления сети',
            'created_at': item.clientCreatedAt.toLocal().toIso8601String(),
            '_is_local_outbox': true,
            '_outbox_failed': item.status == OutboxStatus.failedNeedsReview,
          },
      ...serverOps,
    ];

    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.75,
        maxChildSize: 0.95,
        expand: false,
        builder: (ctx, scroll) => Container(
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
          ),
          child: Column(children: [
            IosSheetHeader(
              title: 'История операций',
              subtitle: 'Всего записей: ${mergedOps.length}',
              icon: Icons.history_rounded,
              iconColor: AppTheme.systemPurple,
            ),
            Expanded(
              child: mergedOps.isEmpty
                  ? const IosEmptyState(
                      icon: Icons.history_rounded,
                      iconColor: AppTheme.systemPurple,
                      title: 'Нет операций',
                      subtitle: 'Все изменения по документу будут отображаться здесь',
                    )
                  : ListView.separated(
                      controller: scroll,
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemCount: mergedOps.length,
                      itemBuilder: (ctx, i) => _buildHistoryItem(mergedOps[i]),
                    ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _buildHistoryItem(Map<String, dynamic> op) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final amount = op['amount'] as num? ?? 0;
    final isPositive = amount >= 0;
    final isUndone = op['is_undone'] == true;
    final isLocalOutbox = op['_is_local_outbox'] == true;
    final isLocalFailed = op['_outbox_failed'] == true;
    final color = isLocalOutbox
        ? (isLocalFailed ? red : orange)
        : _opColor(op['operation_type']);

    return Opacity(
      opacity: isUndone ? 0.6 : 1.0,
      child: IosGlassCard(
        tintColor: isLocalOutbox ? color : null,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(children: [
          IosSquircleIcon(
            icon: isLocalOutbox
                ? (isLocalFailed ? Icons.error_outline_rounded : Icons.schedule_rounded)
                : _opIconData(op['operation_type']),
            color: isUndone ? cs.onSurface.withAlpha(120) : color,
            size: 34,
          ),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text(
                  isLocalOutbox
                      ? '${op['service_label']}'
                      : '${op['operation_label']} — ${op['service_label']}${isUndone ? ' (ОТМЕНЕНО)' : ''}',
                  style: TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.w600,
                    decoration: isUndone ? TextDecoration.lineThrough : null,
                    color: isUndone ? cs.onSurface.withAlpha(135) : cs.onSurface,
                  ),
                ),
              ),
              if (isLocalOutbox) ...[
                const SizedBox(width: 6),
                IosStatusPill(
                  label: isLocalFailed ? 'Ошибка отправки' : 'Ожидает отправки',
                  color: color,
                ),
              ],
            ]),
            const SizedBox(height: 2),
            Text(
              '${isPositive ? '+' : ''}${amount.toStringAsFixed(2)} ₽ · ${_formatDateTime(op['created_at'])}${op['note'] != null ? '\n${op['note']}' : ''}',
              style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(140), height: 1.38),
            ),
          ])),
          if (!isLocalOutbox) ...[
            const SizedBox(width: 8),
            Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(_fmt(op['old_debt_end']), style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(130))),
              Icon(Icons.arrow_downward_rounded, size: 11, color: cs.onSurface.withAlpha(100)),
              Text(_fmt(op['new_debt_end']), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                color: isUndone ? cs.onSurface.withAlpha(130) : ((op['new_debt_end'] ?? 0) > 0 ? red : green))),
            ]),
          ],
        ]),
      ),
    );
  }

  Color _opColor(String? type) {
    switch (type) {
      case 'payment': return AppTheme.green(context);
      case 'recalc': return AppTheme.accent(context);
      case 'charge': return AppTheme.orange(context);
      case 'undo': return AppTheme.orange(context);
      case 'redo': return AppTheme.systemMint;
      default: return AppTheme.accent(context);
    }
  }

  IconData _opIconData(String? type) {
    switch (type) {
      case 'payment': return Icons.payments_rounded;
      case 'recalc': return Icons.calculate_rounded;
      case 'charge': return Icons.receipt_long_rounded;
      case 'undo': return Icons.undo_rounded;
      case 'redo': return Icons.redo_rounded;
      default: return Icons.edit_note_rounded;
    }
  }

  String _fmt(dynamic val) {
    if (val == null) return '0';
    final n = (val is num) ? val.toDouble() : double.tryParse(val.toString()) ?? 0;
    if (n == 0) return '0';
    return n.toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), '');
  }

  // ═══════ Детализация из второго XLS ═══════

  /// Карточка со строками второго файла (2BD9GISTOODN) по этому ЛС.
  ///
  /// `null`, когда строк нет: второй файл необязателен, и пустой блок
  /// только занимал бы место. Строк на один счёт бывает несколько —
  /// по периодам оплаты, поэтому каждая показывается отдельно.
  Widget? _buildXlsDetailsCard(ThemeData theme) {
    if (_xlsDetails.isEmpty) return null;
    final cs = theme.colorScheme;
    final accent = AppTheme.accent(context);
    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            IosSquircleIcon(icon: Icons.receipt_long_rounded, color: accent, size: 28),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Детализация оплат',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            IosStatusPill(
              label: '${_xlsDetails.length} ${_xlsDetails.length == 1 ? "запись" : "записи"}',
              color: accent,
            ),
          ]),
          const SizedBox(height: 6),
          Text(
            'Из файла детализации, загруженного в «Импорт XLS»',
            style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(135)),
          ),
          Divider(height: 20, color: AppTheme.glassBorder(context)),
          ..._xlsDetails.map((r) => _xlsDetailRow(theme, r)),
        ],
      ),
    );
  }

  /// Одна строка детализации: период, суммы, ОДН.
  Widget _xlsDetailRow(ThemeData theme, Map<String, dynamic> r) {
    final cs = theme.colorScheme;
    final from = _shortPeriod(r['period_start']);
    final to = _shortPeriod(r['period_end']);
    final periodLabel = (from == to) ? from : '$from — $to';
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.date_range, size: 15, color: cs.onSurface.withAlpha(140)),
            const SizedBox(width: 6),
            Text(periodLabel,
                style: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.bold)),
            const Spacer(),
            if (r['payment_date'] != null)
              Text('оплата ${_shortDate(r['payment_date'])}',
                  style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140))),
          ]),
          const SizedBox(height: 6),
          // Площадь, жильцы и тариф — то, из чего получилось начисление.
          Wrap(spacing: 14, runSpacing: 4, children: [
            if (r['plosh'] != null) _xlsChip('${_fmt(r['plosh'])} м²'),
            if (r['zhilc'] != null) _xlsChip('${r['zhilc']} чел.'),
            if (r['tarif'] != null) _xlsChip('${_fmt(r['tarif'])} ₽/м²'),
          ]),
          const SizedBox(height: 8),
          _xlsMoney('Начислено за месяц', r['nachmes'], theme),
          _xlsMoney('Оплачено за период', r['sumopl'], theme),
          if (r['nachmes_odn'] != null || r['opl_odn'] != null)
            _xlsMoney('ОДН электричество: начислено / оплачено',
                null, theme,
                pair: [r['nachmes_odn'], r['opl_odn']],
                hint: r['tarif_odn'] != null
                    ? '${_fmt(r['tarif_odn'])} ₽/м²'
                    : null),
          if (r['nachmes_odn_voda'] != null || r['opl_odn_voda'] != null)
            _xlsMoney('ОДН вода: начислено / оплачено', null, theme,
                pair: [r['nachmes_odn_voda'], r['opl_odn_voda']]),
          if (r['opl_vsego'] != null)
            _xlsMoney('Оплачено всего', r['opl_vsego'], theme, bold: true),
        ],
      ),
    );
  }

  Widget _xlsChip(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: AppTheme.subtleFill(context),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppTheme.glassBorder(context)),
        ),
        child: Text(text, style: const TextStyle(fontSize: 12)),
      );

  /// Строка «подпись — сумма». `pair` — два числа через «/»
  /// (начислено / оплачено), `hint` — тариф мелким шрифтом.
  Widget _xlsMoney(
    String label,
    dynamic value,
    ThemeData theme, {
    bool bold = false,
    List<dynamic>? pair,
    String? hint,
  }) {
    final text = pair != null
        ? '${_fmt(pair[0])} / ${_fmt(pair[1])} ₽'
        : '${_fmt(value)} ₽';
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              hint == null ? label : '$label  ($hint)',
              style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface.withAlpha(150)),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            text,
            style: TextStyle(
              fontSize: 13,
              fontWeight: bold ? FontWeight.bold : FontWeight.w500,
              color: bold ? AppTheme.accent(context) : null,
            ),
          ),
        ],
      ),
    );
  }

  /// «04.2026» из ISO-даты: в файле период задан месяцем.
  String _shortPeriod(dynamic iso) {
    if (iso == null) return '—';
    try {
      final d = DateTime.parse(iso.toString());
      return '${d.month.toString().padLeft(2, '0')}.${d.year}';
    } catch (_) {
      return iso.toString();
    }
  }

  /// «01.08.2026» — дата оплаты.
  String _shortDate(dynamic iso) {
    if (iso == null) return '—';
    try {
      final d = DateTime.parse(iso.toString());
      return '${d.day.toString().padLeft(2, '0')}.'
          '${d.month.toString().padLeft(2, '0')}.${d.year}';
    } catch (_) {
      return iso.toString();
    }
  }

  String _formatPeriod(String? date) {
    if (date == null) return '—';
    try {
      final d = DateTime.parse(date);
      const months = ['', 'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь',
        'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь'];
      return '${months[d.month]} ${d.year}';
    } catch (_) {
      return date;
    }
  }

  /// «15.09.2026» — дата события в финансовой истории.
  String _formatDate(String? iso) {
    if (iso == null) return '';
    try {
      final d = DateTime.parse(iso);
      return '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
    } catch (_) {
      return iso;
    }
  }

  String _formatDateTime(String? dt) {
    if (dt == null) return '';
    try {
      final d = DateTime.parse(dt);
      return '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return dt;
    }
  }
}

/// Подписка на контроллер, которая живёт ровно столько, сколько виджет.
///
/// Нужна, чтобы поле суммы в диалоге оплаты запускало расчёт. Вешать
/// `addListener` прямо в bodyBuilder нельзя: StatefulBuilder перестраивается
/// на каждый setSheetState, и слушатели копились бы — один ввод давал бы
/// N запросов. Здесь подписка одна и снимается в dispose.
class _OnceListener extends StatefulWidget {
  final TextEditingController controller;
  final VoidCallback onChanged;

  const _OnceListener({required this.controller, required this.onChanged});

  @override
  State<_OnceListener> createState() => _OnceListenerState();
}

class _OnceListenerState extends State<_OnceListener> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handle);
  }

  void _handle() => widget.onChanged();

  @override
  void dispose() {
    widget.controller.removeListener(_handle);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
