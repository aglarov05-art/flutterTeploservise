import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../services/base_api_service.dart';
import '../services/file_export_helper.dart';
import '../utils/app_theme.dart';
import '../utils/platform_info.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import 'payment_documents_screen.dart';

/// Монитор активности жильцов — анализ платёжной дисциплины
class ActivityMonitorScreen extends ConsumerStatefulWidget {
  const ActivityMonitorScreen({super.key});

  @override
  ConsumerState<ActivityMonitorScreen> createState() =>
      _ActivityMonitorScreenState();
}

class _ActivityMonitorScreenState extends ConsumerState<ActivityMonitorScreen>
    with SingleTickerProviderStateMixin, RealtimeScreenMixin<ActivityMonitorScreen> {
  late TabController _tabController;
  Map<String, dynamic> _data = {};
  bool _isLoading = true;
  String? _error;
  final _searchController = TextEditingController();
  Timer? _searchDebounce;
  int? _locationId;

  final _tabs = const [
    Tab(icon: Icon(Icons.warning_amber_rounded, size: 19), text: 'Злостные'),
    Tab(icon: Icon(Icons.trending_down_rounded, size: 19), text: 'Нерегулярные'),
    Tab(icon: Icon(Icons.check_circle_rounded, size: 19), text: 'Стабильные'),
    Tab(icon: Icon(Icons.handshake_rounded, size: 19), text: 'Обещали'),
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _loadData();
    subscribeRealtime(
      {
        'payment_promise',
        'session_event',
        'action_log',
        'payment_document',
        'cashier_operation',
        'account',
        'user',
        'presence',
      },
      onEvents: (_) => _loadData(silent: true),
    );
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadData({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{};
      if (_locationId != null) params['location_id'] = _locationId;
      final q = _searchController.text.trim();
      if (q.isNotEmpty) params['search'] = q;

      final response =
          await dio.get('/activity-monitor/', queryParameters: params);
      if (!mounted) return;
      if (response.statusCode == 200) {
        setState(() {
          _data = response.data as Map<String, dynamic>;
          _error = null;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      if (!silent || _data.isEmpty) {
        setState(() {
          _error = '$e';
          _isLoading = false;
        });
      }
    }
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _loadData();
    });
  }

  Future<void> _exportPdf() async {
    final currentTab = _tabController.index;
    final cat = currentTab == 0
        ? 'chronic'
        : currentTab == 1
            ? 'irregular'
            : currentTab == 2
                ? 'stable'
                : 'promised';
    final defaultName =
        'monitor_${cat}_${DateTime.now().millisecondsSinceEpoch}.pdf';

    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{'category': cat};
      if (_locationId != null) params['location_id'] = _locationId;
      final q = _searchController.text.trim();
      if (q.isNotEmpty) params['search'] = q;

      final response = await dio.get(
        '/activity-monitor/export/pdf',
        queryParameters: params,
        options: Options(responseType: ResponseType.bytes),
      );

      if (response.statusCode != 200) return;
      final bytes = response.data as List<int>;

      if (kIsWeb) {
        await FileExportHelper.exportBytes(
          bytes: Uint8List.fromList(bytes),
          fileName: defaultName,
          mimeType: 'application/pdf',
          subject: defaultName,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Скачано: $defaultName'),
            backgroundColor: AppTheme.green(context),
          ));
        }
        return;
      }

      if (AppPlatform.isMobile) {
        final tempDir = await getTemporaryDirectory();
        final tempFile = File('${tempDir.path}/$defaultName');
        await tempFile.writeAsBytes(bytes);
        if (!mounted) return;
        final box = context.findRenderObject() as RenderBox?;
        final shareOrigin = box != null
            ? box.localToGlobal(Offset.zero) & box.size
            : const Rect.fromLTWH(0, 0, 100, 100);
        await SharePlus.instance.share(ShareParams(
          files: [XFile(tempFile.path, mimeType: 'application/pdf')],
          subject: defaultName,
          sharePositionOrigin: shareOrigin,
        ));
        return;
      }

      String? savePath;
      try {
        savePath = await FilePicker.saveFile(
            dialogTitle: 'Сохранить PDF', fileName: defaultName);
      } catch (_) {
        try {
          final dir =
              await FilePicker.getDirectoryPath(dialogTitle: 'Выберите папку');
          if (dir != null) savePath = '$dir/$defaultName';
        } catch (_) {}
      }
      if (savePath == null) return;

      final filePath = savePath.endsWith('.pdf') ? savePath : '$savePath.pdf';
      await File(filePath).writeAsBytes(bytes);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Сохранено: $filePath'),
          backgroundColor: AppTheme.green(context),
          duration: const Duration(seconds: 5),
        ));
      }
    } on DioException catch (e) {
      if (!mounted) return;
      final statusCode = e.response?.statusCode;
      String msg;
      if (statusCode == 404) {
        msg =
            'Функция экспорта PDF ещё не доступна на сервере. Требуется обновление бэкенда.';
      } else if (statusCode == 500) {
        msg = 'Ошибка сервера при генерации PDF. Обратитесь к администратору.';
      } else {
        msg = 'Ошибка сети ($statusCode). Проверьте подключение.';
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(msg),
        backgroundColor:
            statusCode == 404 ? AppTheme.orange(context) : AppTheme.red(context),
        duration: const Duration(seconds: 4),
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Ошибка: $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Map<String, dynamic> get _summary =>
      (_data['summary'] as Map<String, dynamic>?) ?? {};
  Map<String, dynamic> get _categories =>
      (_data['categories'] as Map<String, dynamic>?) ?? {};

  List<Map<String, dynamic>> _getList(String key) {
    final list = _categories[key];
    if (list is List) return list.cast<Map<String, dynamic>>();
    return [];
  }

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Монитор активности'),
        actions: [
          IosCircleIconButton(
            icon: Icons.picture_as_pdf_rounded,
            tooltip: 'Экспорт PDF',
            onPressed: _exportPdf,
          ),
          const SizedBox(width: 8),
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _loadData,
          ),
          const SizedBox(width: 12),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: _tabs,
          isScrollable: false,
        ),
      ),
      body: LayoutBuilder(builder: (context, constraints) {
        final isWide = constraints.maxWidth > 720;
        final pad = isWide ? 20.0 : 14.0;

        return Center(
          child: IosAdaptiveBody(
            child: Column(
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(pad, 10, pad, 6),
                  child: IosSearchBar(
                    controller: _searchController,
                    hintText: 'Поиск по ФИО, лицевому счёту, адресу...',
                    onChanged: (_) {
                      setState(() {});
                      _onSearchChanged();
                    },
                    onClear: _loadData,
                  ),
                ),
                if (!_isLoading && _summary.isNotEmpty)
                  _buildSummaryBar(context, isWide, pad),
                Expanded(
                  child: _isLoading
                      ? const Center(child: CircularProgressIndicator())
                      : _error != null
                          ? IosEmptyState(
                              icon: Icons.error_outline_rounded,
                              iconColor: red,
                              title: 'Ошибка загрузки',
                              subtitle: _error!,
                              action: FilledButton.icon(
                                icon: const Icon(Icons.refresh_rounded, size: 18),
                                label: const Text('Повторить'),
                                onPressed: _loadData,
                              ),
                            )
                          : TabBarView(
                              controller: _tabController,
                              children: [
                                _buildList(
                                  _getList('chronic'),
                                  red,
                                  Icons.warning_amber_rounded,
                                  isWide,
                                  pad,
                                ),
                                _buildList(
                                  _getList('irregular'),
                                  orange,
                                  Icons.trending_down_rounded,
                                  isWide,
                                  pad,
                                ),
                                _buildList(
                                  _getList('stable'),
                                  green,
                                  Icons.check_circle_rounded,
                                  isWide,
                                  pad,
                                ),
                                _buildList(
                                  _getList('promised'),
                                  accent,
                                  Icons.handshake_rounded,
                                  isWide,
                                  pad,
                                ),
                              ],
                            ),
                ),
              ],
            ),
          ),
        );
      }),
    );
  }

  Widget _buildSummaryBar(BuildContext context, bool isWide, double pad) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final accent = AppTheme.accent(context);

    if (isWide) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: pad, vertical: 6),
        child: Row(children: [
          Expanded(
              child: _summaryCard(context, 'Всего',
                  '${_summary['total_accounts'] ?? 0}', cs.onSurface, Icons.people_rounded)),
          const SizedBox(width: 10),
          Expanded(
              child: _summaryCard(context, 'Стабильные',
                  '${_summary['stable_count'] ?? 0}', green, Icons.check_circle_rounded)),
          const SizedBox(width: 10),
          Expanded(
              child: _summaryCard(context, 'Нерегулярные',
                  '${_summary['irregular_count'] ?? 0}', orange, Icons.trending_down_rounded)),
          const SizedBox(width: 10),
          Expanded(
              child: _summaryCard(context, 'Злостные',
                  '${_summary['chronic_count'] ?? 0}', red, Icons.warning_amber_rounded)),
          const SizedBox(width: 10),
          Expanded(
              child: _summaryCard(context, 'Обещали',
                  '${_summary['promised_count'] ?? 0}', accent, Icons.handshake_rounded)),
        ]),
      );
    }

    return IosGlassCard(
      margin: EdgeInsets.symmetric(horizontal: pad, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          _summaryItem('Всего', '${_summary['total_accounts'] ?? 0}', cs.onSurface),
          _summaryItem('Стабильн.', '${_summary['stable_count'] ?? 0}', green),
          _summaryItem('Нерегул.', '${_summary['irregular_count'] ?? 0}', orange),
          _summaryItem('Злостные', '${_summary['chronic_count'] ?? 0}', red),
          _summaryItem('Обещали', '${_summary['promised_count'] ?? 0}', accent),
        ],
      ),
    );
  }

  Widget _summaryCard(BuildContext context, String label, String value,
      Color color, IconData icon) {
    final cs = Theme.of(context).colorScheme;
    final tint = color == cs.onSurface ? AppTheme.systemIndigo : color;
    return IosGlassCard(
      tintColor: tint,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      child: Row(children: [
        IosSquircleIcon(icon: icon, color: tint, size: 34),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140)),
              ),
              Text(
                value,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ]),
    );
  }

  Widget _summaryItem(String label, String value, Color color) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(value,
            style: TextStyle(
                fontSize: 16, fontWeight: FontWeight.w700, color: color)),
        const SizedBox(height: 1),
        Text(label, style: TextStyle(fontSize: 10, color: color.withAlpha(200))),
      ],
    );
  }

  Widget _buildList(List<Map<String, dynamic>> items, Color color,
      IconData icon, bool isWide, double pad) {
    if (items.isEmpty) {
      return IosEmptyState(
        icon: icon,
        iconColor: color,
        title: 'Нет записей',
        subtitle: 'В этой категории пока нет лицевых счетов',
      );
    }

    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView.separated(
        padding: EdgeInsets.fromLTRB(pad, 8, pad, 24),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) =>
            _buildResidentCard(items[index], color, isWide),
      ),
    );
  }

  Widget _buildResidentCard(
      Map<String, dynamic> item, Color color, bool isWide) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final accent = AppTheme.accent(context);

    final fio = item['fio'] ?? 'Не указано';
    final address = item['address'] ?? '';
    final debt = (item['current_debt'] as num?)?.toDouble() ?? 0;
    final payRatio = (item['pay_ratio'] as num?)?.toDouble() ?? 0;
    final totalPeriods = item['total_periods'] ?? 0;
    final paidPeriods = item['paid_periods'] ?? 0;
    final hasPromise = item['has_active_promise'] == true;
    final neverPaid = item['never_paid'] == true;
    final unpaidStreak = (item['unpaid_streak'] as num?)?.toInt() ?? 0;
    final debtColor = debt > 0.01 ? red : green;

    return IosGlassCard(
      onTap: () => _showResidentDetails(item, color),
      padding: EdgeInsets.symmetric(
          vertical: isWide ? 12 : 10, horizontal: isWide ? 14 : 12),
      child: Row(
        children: [
          Container(
            width: 3.5,
            height: isWide ? 46 : 42,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          SizedBox(width: isWide ? 12 : 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  fio,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: isWide ? 14.5 : 13.5,
                    color: cs.onSurface,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  address,
                  style: TextStyle(
                    fontSize: isWide ? 12 : 11,
                    color: cs.onSurface.withAlpha(140),
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Row(children: [
                  SizedBox(
                    width: isWide ? 120 : 82,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: (payRatio / 100).clamp(0.0, 1.0),
                        backgroundColor: cs.onSurface.withAlpha(22),
                        color: payRatio >= 70
                            ? green
                            : payRatio >= 30
                                ? orange
                                : red,
                        minHeight: 5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '$paidPeriods/$totalPeriods',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: cs.onSurface.withAlpha(135),
                    ),
                  ),
                  if (neverPaid) ...[
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        'никогда не платил',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: red,
                        ),
                      ),
                    ),
                  ] else if (unpaidStreak >= 2) ...[
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        'без опл. $unpaidStreak мес.',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: orange,
                        ),
                      ),
                    ),
                  ],
                  if (hasPromise) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.handshake_rounded, size: 13, color: accent),
                  ],
                ]),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            debt < -0.01
                ? 'Аванс ${(-debt).toStringAsFixed(0)} ₽'
                : '${debt.toStringAsFixed(0)} ₽',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: isWide ? 14.5 : 13.5,
              color: debtColor,
            ),
          ),
          const SizedBox(width: 4),
          Icon(Icons.chevron_right_rounded,
              size: 18, color: cs.onSurface.withAlpha(90)),
        ],
      ),
    );
  }

  void _showResidentDetails(Map<String, dynamic> item, Color color) {
    final accountId = item['account_id'] as int?;
    final promises =
        (item['promises'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final debt = (item['current_debt'] as num?)?.toDouble() ?? 0;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final red = AppTheme.red(ctx);
        final green = AppTheme.green(ctx);
        final orange = AppTheme.orange(ctx);
        final debtColor = debt > 0 ? red : green;

        return DraggableScrollableSheet(
          initialChildSize: 0.68,
          minChildSize: 0.35,
          maxChildSize: 0.92,
          expand: false,
          builder: (ctx, scroll) => Container(
            decoration: BoxDecoration(
              color: Theme.of(ctx).scaffoldBackgroundColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppTheme.sheetCornerRadius),
              ),
            ),
            child: Column(
              children: [
                IosSheetHeader(
                  title: item['fio'] ?? 'Жилец',
                  subtitle:
                      '${item['address'] ?? ''} · Л/С ${item['account_number'] ?? '-'}',
                  icon: Icons.person_rounded,
                  iconColor: color,
                ),
                Expanded(
                  child: SingleChildScrollView(
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        IosGlassCard(
                          tintColor: debtColor,
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              IosSquircleIcon(
                                icon: debt > 0
                                    ? Icons.account_balance_wallet_rounded
                                    : Icons.verified_rounded,
                                color: debtColor,
                                size: 36,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  debt > 0 ? 'Текущая задолженность' : 'Баланс',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: cs.onSurface.withAlpha(160),
                                  ),
                                ),
                              ),
                              Text(
                                '${debt.toStringAsFixed(2)} ₽',
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                  color: debtColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        IosGlassCard(
                          padding: const EdgeInsets.all(14),
                          child: Column(children: [
                            _detailRow(
                              ctx,
                              'Оплачено периодов',
                              '${item['paid_periods']} из ${item['total_periods']}',
                              icon: Icons.calendar_today_rounded,
                            ),
                            _detailRow(
                              ctx,
                              'Процент оплаты',
                              '${item['pay_ratio']}%',
                              icon: Icons.pie_chart_rounded,
                            ),
                            if (item['never_paid'] == true)
                              _detailRow(
                                ctx,
                                'Давность неоплаты',
                                'Никогда не платил',
                                icon: Icons.warning_amber_rounded,
                                valueColor: red,
                              )
                            else if (((item['unpaid_streak'] as num?)
                                        ?.toInt() ??
                                    0) >
                                0)
                              _detailRow(
                                ctx,
                                'Без оплаты подряд',
                                '${item['unpaid_streak']} мес.',
                                icon: Icons.hourglass_bottom_rounded,
                                valueColor: orange,
                              ),
                            if (item['last_paid_period'] != null)
                              _detailRow(
                                ctx,
                                'Последняя оплата',
                                '${item['last_paid_period']}',
                                icon: Icons.event_available_rounded,
                              ),
                            _detailRow(
                              ctx,
                              'Всего начислено',
                              '${(item['total_charged'] as num?)?.toStringAsFixed(2) ?? '0'} ₽',
                              icon: Icons.receipt_long_rounded,
                            ),
                            _detailRow(
                              ctx,
                              'Всего оплачено',
                              '${(item['total_paid'] as num?)?.toStringAsFixed(2) ?? '0'} ₽',
                              icon: Icons.payments_rounded,
                            ),
                          ]),
                        ),
                        const SizedBox(height: 16),
                        if (promises.isNotEmpty) ...[
                          const IosSectionHeader('Обещания оплаты'),
                          ...promises.map((p) {
                            String dateStr = p['promised_date'] ?? '-';
                            final parsed = DateTime.tryParse(dateStr);
                            if (parsed != null) {
                              dateStr =
                                  '${parsed.day.toString().padLeft(2, '0')}.${parsed.month.toString().padLeft(2, '0')}.${parsed.year}';
                            }
                            final statusColor = p['status'] == 'fulfilled'
                                ? green
                                : p['status'] == 'broken'
                                    ? red
                                    : orange;
                            final statusIcon = p['status'] == 'fulfilled'
                                ? Icons.check_circle_rounded
                                : p['status'] == 'broken'
                                    ? Icons.cancel_rounded
                                    : Icons.schedule_rounded;

                            return IosGlassCard(
                              tintColor: statusColor,
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
                              child: Row(children: [
                                Icon(statusIcon, color: statusColor, size: 22),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'До $dateStr${p['promised_amount'] != null ? ' — ${p['promised_amount']} ₽' : ''}',
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: cs.onSurface,
                                        ),
                                      ),
                                      if (p['note'] != null)
                                        Text(
                                          p['note'],
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: cs.onSurface.withAlpha(140),
                                          ),
                                          maxLines: 2,
                                        ),
                                    ],
                                  ),
                                ),
                                PopupMenuButton<String>(
                                  icon: Icon(Icons.more_horiz_rounded,
                                      size: 20,
                                      color: cs.onSurface.withAlpha(150)),
                                  onSelected: (v) {
                                    if (v == 'edit') {
                                      Navigator.pop(ctx);
                                      _addPromise(accountId!,
                                          existingPromise: p);
                                    } else {
                                      _updatePromise(p['id'], v, ctx);
                                    }
                                  },
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                        value: 'edit',
                                        child: Text('Редактировать')),
                                    PopupMenuItem(
                                        value: 'fulfilled',
                                        child: Text('Выполнено')),
                                    PopupMenuItem(
                                        value: 'broken',
                                        child: Text('Не выполнено')),
                                    PopupMenuItem(
                                        value: 'delete',
                                        child: Text('Удалить')),
                                  ],
                                ),
                              ]),
                            );
                          }),
                          const SizedBox(height: 10),
                        ],
                        Row(children: [
                          Expanded(
                            child: FilledButton.icon(
                              icon: const Icon(Icons.handshake_rounded,
                                  size: 18),
                              label: const Text('Обещание'),
                              onPressed: () {
                                Navigator.pop(ctx);
                                _addPromise(accountId!);
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.receipt_long_rounded,
                                  size: 18),
                              label: const Text('Документы'),
                              onPressed: () {
                                Navigator.pop(ctx);
                                if (accountId != null) {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => PaymentDocumentsScreen(
                                        accountId: accountId,
                                        accountNumber: item['account_number'],
                                        fio: item['fio'],
                                      ),
                                    ),
                                  );
                                }
                              },
                            ),
                          ),
                        ]),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _detailRow(BuildContext ctx, String label, String value,
      {IconData? icon, Color? valueColor}) {
    final cs = Theme.of(ctx).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        if (icon != null) ...[
          Icon(icon, size: 16, color: cs.onSurface.withAlpha(130)),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Text(
            label,
            style: TextStyle(fontSize: 13.5, color: cs.onSurface.withAlpha(155)),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: valueColor ?? cs.onSurface,
          ),
        ),
      ]),
    );
  }

  Future<void> _addPromise(int accountId,
      {Map<String, dynamic>? existingPromise}) async {
    final amountCtrl = TextEditingController(
        text: existingPromise?['promised_amount']?.toString() ?? '');
    final noteCtrl = TextEditingController(text: existingPromise?['note'] ?? '');
    DateTime selectedDate = DateTime.now();

    if (existingPromise?['promised_date'] != null) {
      final parsed =
          DateTime.tryParse(existingPromise!['promised_date'].toString());
      if (parsed != null) selectedDate = parsed;
    }

    final result = await showModalBottomSheet<Map<String, dynamic>?>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setDialogState) {
          final accent = AppTheme.accent(ctx);
          final cs = Theme.of(ctx).colorScheme;
          return Container(
            padding: EdgeInsets.only(
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 20),
            decoration: BoxDecoration(
              color: Theme.of(ctx).scaffoldBackgroundColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppTheme.sheetCornerRadius),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                IosSheetHeader(
                  title: existingPromise != null
                      ? 'Редактировать обещание'
                      : 'Обещание оплаты',
                  icon: Icons.handshake_rounded,
                  iconColor: accent,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IosGlassCard(
                        onTap: () async {
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: selectedDate,
                            firstDate:
                                DateTime.now().subtract(const Duration(days: 30)),
                            lastDate:
                                DateTime.now().add(const Duration(days: 365)),
                          );
                          if (picked != null) {
                            setDialogState(() => selectedDate = picked);
                          }
                        },
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 12),
                        child: Row(children: [
                          IosSquircleIcon(
                            icon: Icons.calendar_today_rounded,
                            color: accent,
                            size: 32,
                          ),
                          const SizedBox(width: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Дата оплаты',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: cs.onSurface.withAlpha(135),
                                ),
                              ),
                              Text(
                                '${selectedDate.day.toString().padLeft(2, '0')}.${selectedDate.month.toString().padLeft(2, '0')}.${selectedDate.year}',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                            ],
                          ),
                          const Spacer(),
                          Icon(Icons.edit_calendar_rounded,
                              size: 19, color: cs.onSurface.withAlpha(120)),
                        ]),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: amountCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Сумма (необязательно)',
                          suffixText: '₽',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: noteCtrl,
                        maxLines: 2,
                        decoration: const InputDecoration(
                          labelText: 'Комментарий',
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('Отмена'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: FilledButton.icon(
                            onPressed: () => Navigator.pop(ctx, {
                              'date': selectedDate,
                              'amount': amountCtrl.text,
                              'note': noteCtrl.text,
                            }),
                            icon: const Icon(Icons.save_rounded, size: 18),
                            label: const Text('Сохранить'),
                          ),
                        ),
                      ]),
                    ],
                  ),
                ),
              ],
            ),
          );
        });
      },
    );

    if (result == null) return;

    try {
      final date = result['date'] as DateTime;
      final isoDate =
          '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

      final dio = ref.read(dioProvider);

      if (existingPromise != null) {
        await dio.put('/activity-monitor/promises/${existingPromise['id']}',
            data: {
              'promised_date': isoDate,
              if (result['amount'].toString().isNotEmpty)
                'promised_amount': double.tryParse(result['amount']),
              if (result['note'].toString().isNotEmpty) 'note': result['note'],
            });
      } else {
        await dio.post('/activity-monitor/promises', data: {
          'account_id': accountId,
          'promised_date': isoDate,
          if (result['amount'].toString().isNotEmpty)
            'promised_amount': double.tryParse(result['amount']),
          if (result['note'].toString().isNotEmpty) 'note': result['note'],
        });
      }

      try {
        final accResp = await dio
            .get('/accounts', queryParameters: {'skip': 0, 'limit': 5000});
        if (accResp.statusCode == 200) {
          final accounts = accResp.data is List ? accResp.data : [];
          for (final acc in accounts) {
            if (acc['id'] == accountId && acc['resident'] != null) {
              final residentId = acc['resident']['id'];
              await dio.put('/residents/$residentId', data: {
                'promise_to_pay': true,
                'promise_date': isoDate,
              });
              break;
            }
          }
        }
      } catch (_) {}

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(existingPromise != null
              ? 'Обещание обновлено'
              : 'Обещание добавлено'),
          backgroundColor: AppTheme.green(context),
        ));
      }
      _loadData();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Ошибка: $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Future<void> _updatePromise(
      int promiseId, String action, BuildContext ctx) async {
    try {
      final dio = ref.read(dioProvider);
      if (action == 'delete') {
        await dio.delete('/activity-monitor/promises/$promiseId');
      } else {
        await dio.put('/activity-monitor/promises/$promiseId',
            data: {'status': action});
      }
      if (ctx.mounted) Navigator.pop(ctx);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('Обновлено'),
          backgroundColor: AppTheme.green(context),
        ));
      }
      _loadData();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Ошибка: $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }
}
