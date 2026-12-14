import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../utils/app_theme.dart';
import '../../../utils/realtime_screen_mixin.dart';
import '../../../widgets/ios_ui.dart';
import '../report_utils.dart';
import '../report_fetchers.dart';

/// Открывает интерактивную шторку для выбранной корзины старения долгов или
/// сегмента дисциплины: список жильцов с выбором конкретных ЛС и реестр их
/// реальных платежей (Касса + Реестр XLS/банк).
Future<void> showAgingBucketPaymentsSheet({
  required BuildContext context,
  required Dio dio,
  required String title,
  String? agingBucket,
  String? disciplineSegment,
  String? periodDate,
  String? periodFrom,
  String? periodTo,
  int? locationId,
  int? boilerHouseId,
  String offBalance = 'exclude',
  bool byPaymentDate = false,
  String paymentSource = 'all',
  double courtMinDebt = 5000.0,
  int courtMinMonths = 3,
  bool onlyOverdue = true,
  required void Function(int? docId) onOpenAccountDoc,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => AgingBucketPaymentsSheet(
      dio: dio,
      title: title,
      agingBucket: agingBucket,
      disciplineSegment: disciplineSegment,
      periodDate: periodDate,
      periodFrom: periodFrom,
      periodTo: periodTo,
      locationId: locationId,
      boilerHouseId: boilerHouseId,
      offBalance: offBalance,
      byPaymentDate: byPaymentDate,
      paymentSource: paymentSource,
      courtMinDebt: courtMinDebt,
      courtMinMonths: courtMinMonths,
      onlyOverdue: onlyOverdue,
      onOpenAccountDoc: (docId) {
        Navigator.pop(ctx);
        onOpenAccountDoc(docId);
      },
    ),
  );
}

class AgingBucketPaymentsSheet extends ConsumerStatefulWidget {
  final Dio dio;
  final String title;
  final String? agingBucket;
  final String? disciplineSegment;
  final String? periodDate;
  final String? periodFrom;
  final String? periodTo;
  final int? locationId;
  final int? boilerHouseId;
  final String offBalance;
  final bool byPaymentDate;
  final String paymentSource;
  final double courtMinDebt;
  final int courtMinMonths;
  final bool onlyOverdue;
  final void Function(int? docId) onOpenAccountDoc;

  const AgingBucketPaymentsSheet({
    super.key,
    required this.dio,
    required this.title,
    this.agingBucket,
    this.disciplineSegment,
    this.periodDate,
    this.periodFrom,
    this.periodTo,
    this.locationId,
    this.boilerHouseId,
    this.offBalance = 'exclude',
    this.byPaymentDate = false,
    this.paymentSource = 'all',
    this.courtMinDebt = 5000.0,
    this.courtMinMonths = 3,
    this.onlyOverdue = true,
    required this.onOpenAccountDoc,
  });

  @override
  ConsumerState<AgingBucketPaymentsSheet> createState() =>
      _AgingBucketPaymentsSheetState();
}

class _AgingBucketPaymentsSheetState
    extends ConsumerState<AgingBucketPaymentsSheet>
    with RealtimeScreenMixin<AgingBucketPaymentsSheet> {
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';

  int _activeTab = 0; // 0 = Жильцы, 1 = Платежи выбранных
  bool _loadingResidents = true;
  String? _residentsError;
  bool _isOpenPeriod = false;
  List<Map<String, dynamic>> _residents = const [];
  final Set<int> _selectedAccountIds = <int>{};
  bool _hasLoadedOnce = false;

  bool _loadingPayments = false;
  String? _paymentsError;
  String _paymentSource = 'all'; // all | cashier | xls
  bool _allTimePayments = true; // По умолчанию «За всё время», чтобы видеть прошлые оплаты должников
  int _paymentsReqSeq = 0;

  List<Map<String, dynamic>> _payments = const [];
  double _paymentsTotal = 0.0;
  int _paymentsCount = 0;
  double _cashierTotal = 0.0;
  double _xlsTotal = 0.0;
  int _residentsReqSeq = 0;

  @override
  void initState() {
    super.initState();
    _paymentSource = widget.paymentSource;
    _loadResidents();
    subscribeRealtime(
      const {'payment_document', 'cashier_operation', 'account', 'debt_notice'},
      readsFromServer: true,
      where: (e) {
        if (e.isBulkReload || widget.locationId == null) return true;
        return e.locationId == null || e.locationId == widget.locationId;
      },
      onEvents: (_) => _loadResidents(silent: true),
    );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  int? _extractAccountId(Map<String, dynamic> d) {
    final v = d['account_id'];
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '');
  }

  int? _extractDocId(Map<String, dynamic> d) {
    final v = d['doc_id'] ?? d['id'];
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '');
  }

  Future<void> _loadResidents({bool silent = false}) async {
    final seq = ++_residentsReqSeq;
    if (!silent) {
      setState(() {
        _loadingResidents = true;
        _residentsError = null;
      });
    }
    try {
      final items = <Map<String, dynamic>>[];
      var isOpen = false;
      while (true) {
        final resp = await widget.dio.get(
          '/payment-documents/reports/debtors',
          queryParameters: {
            'period_date': ?widget.periodDate,
            'location_id': ?widget.locationId,
            'boiler_house_id': ?widget.boilerHouseId,
            'off_balance': widget.offBalance,
            'only_overdue': widget.onlyOverdue,
            'court_min_debt': widget.courtMinDebt,
            'court_min_months': widget.courtMinMonths,
            'aging_bucket': ?widget.agingBucket,
            'discipline_segment': ?widget.disciplineSegment,
            'limit': 500,
            'offset': items.length,
          },
        );
        if (!mounted || seq != _residentsReqSeq) return;
        final data = resp.data;
        final map = data is Map ? data : const {};
        final rawItems = data is List ? data : (map['items'] as List?) ?? const [];
        items.addAll(rawItems.cast<Map<String, dynamic>>());
        isOpen = map['is_open_period'] == true;
        if (items.length >= (map['total_matched'] as int? ?? items.length)) break;
        if (rawItems.isEmpty) throw StateError('Список ЛС изменился. Обновите данные.');
      }

      final availableIds = <int>{};
      for (final item in items) {
        final aid = _extractAccountId(item);
        if (aid != null) availableIds.add(aid);
      }

      setState(() {
        _residents = items;
        _isOpenPeriod = isOpen;
        if (!silent || !_hasLoadedOnce) {
          _selectedAccountIds
            ..clear()
            ..addAll(availableIds);
        } else {
          // Сохраняем выбор пользователя, убирая только выбывшие из корзины ЛС.
          _selectedAccountIds.retainWhere(availableIds.contains);
        }
        _hasLoadedOnce = true;
        _loadingResidents = false;
        _residentsError = null;
      });

      if (_selectedAccountIds.isNotEmpty) {
        await _loadPayments(silent: silent);
      } else {
        await _loadPayments(silent: true);
      }
    } catch (e) {
      if (!mounted || seq != _residentsReqSeq) return;
      if (silent && _residents.isNotEmpty) return;
      setState(() {
        _residentsError = e.toString();
        _loadingResidents = false;
      });
    }
  }

  Future<void> _loadPayments({bool silent = false}) async {
    final reqSeq = ++_paymentsReqSeq;
    if (_selectedAccountIds.isEmpty) {
      setState(() {
        _loadingPayments = false;
        _paymentsError = null;
        _payments = const [];
        _paymentsTotal = 0.0;
        _paymentsCount = 0;
        _cashierTotal = 0.0;
        _xlsTotal = 0.0;
      });
      return;
    }

    if (!silent) {
      setState(() {
        _loadingPayments = true;
        _paymentsError = null;
      });
    }

    final sortedIds = _selectedAccountIds.toList()..sort();
    final params = <String, dynamic>{
      'source': _paymentSource,
      'sort_by': 'date',
      'sort_order': 'desc',
      'location_id': ?widget.locationId,
      'boiler_house_id': ?widget.boilerHouseId,
      'off_balance': widget.offBalance,
      if (!_allTimePayments) ...reportPaymentDates(
        widget.periodFrom ?? widget.periodDate,
        widget.periodTo ?? widget.periodDate,
        byPaymentDate: widget.byPaymentDate,
      ),
    };

    try {
      final items = <Map<String, dynamic>>[];
      // API ограничивает число ЛС в одном запросе. Суммы считаем один раз
      // после объединения непересекающихся выборок.
      for (var offset = 0; offset < sortedIds.length; offset += 500) {
        final batch = await loadGroupedPayments(widget.dio, {
          ...params,
          'account_ids': sortedIds.skip(offset).take(500).join(','),
        });
        if (!mounted || reqSeq != _paymentsReqSeq) return;
        items.addAll(batch['rows'] as List<Map<String, dynamic>>);
      }
      if (sortedIds.length > 500) {
        String stamp(Map row) => '${row['date'] ?? ''} ${row['time'] ?? ''}';
        items.sort((a, b) => stamp(b).compareTo(stamp(a)));
      }
      final body = summarizePayments(items);
      final byCh = body['by_channel'] is Map
          ? Map<String, dynamic>.from(body['by_channel'] as Map)
          : <String, dynamic>{};
      final cMap = byCh['cashier'] is Map
          ? Map<String, dynamic>.from(byCh['cashier'] as Map)
          : <String, dynamic>{};
      final xMap = byCh['xls_registry'] is Map
          ? Map<String, dynamic>.from(byCh['xls_registry'] as Map)
          : <String, dynamic>{};

      setState(() {
        _payments = items;
        _paymentsTotal = (body['total'] as num?)?.toDouble() ?? 0.0;
        _paymentsCount = (body['count'] as num?)?.toInt() ?? items.length;
        _cashierTotal = ((cMap['amount'] ?? cMap['total']) as num?)?.toDouble() ?? 0.0;
        _xlsTotal = ((xMap['amount'] ?? xMap['total']) as num?)?.toDouble() ?? 0.0;
        _loadingPayments = false;
      });
    } catch (e) {
      if (!mounted || reqSeq != _paymentsReqSeq) return;
      setState(() {
        _paymentsError = e.toString();
        _loadingPayments = false;
      });
    }
  }

  void _toggleResident(int accountId) {
    setState(() {
      if (_selectedAccountIds.contains(accountId)) {
        _selectedAccountIds.remove(accountId);
      } else {
        _selectedAccountIds.add(accountId);
      }
    });
  }

  void _selectAllResidents() {
    setState(() {
      for (final r in _filteredResidents) {
        final aid = _extractAccountId(r);
        if (aid != null) _selectedAccountIds.add(aid);
      }
    });
  }

  void _clearSelection() {
    setState(() {
      _selectedAccountIds.clear();
    });
  }

  void _openSingleResidentPayments(int accountId) {
    setState(() {
      _selectedAccountIds
        ..clear()
        ..add(accountId);
      _activeTab = 1;
    });
    _loadPayments();
  }

  void _openSelectedPayments() {
    setState(() {
      _activeTab = 1;
    });
    _loadPayments();
  }

  void _resetToAllBucketResidents() {
    setState(() {
      _selectedAccountIds.clear();
      for (final r in _residents) {
        final aid = _extractAccountId(r);
        if (aid != null) _selectedAccountIds.add(aid);
      }
    });
    _loadPayments();
  }

  List<Map<String, dynamic>> get _filteredResidents {
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return _residents;
    return _residents.where((d) {
      final fio = (d['fio'] ?? '').toString().toLowerCase();
      final acc = (d['account_number'] ?? '').toString().toLowerCase();
      final addr = (d['address'] ?? '').toString().toLowerCase();
      return fio.contains(q) || acc.contains(q) || addr.contains(q);
    }).toList();
  }

  bool get _hasPeriodScope =>
      (widget.periodFrom != null && widget.periodFrom!.isNotEmpty) ||
      (widget.periodTo != null && widget.periodTo!.isNotEmpty) ||
      (widget.periodDate != null && widget.periodDate!.isNotEmpty);

  String _selectionSummaryLabel() {
    if (_selectedAccountIds.isEmpty) return 'Жильцы не выбраны';
    if (_selectedAccountIds.length == 1) {
      final aid = _selectedAccountIds.first;
      final match = _residents.where((r) => _extractAccountId(r) == aid);
      if (match.isNotEmpty) {
        final r = match.first;
        final fio = r['fio']?.toString() ?? 'ЛС';
        final acc = r['account_number']?.toString() ?? '';
        return acc.isNotEmpty ? '$fio · ЛС $acc' : fio;
      }
      return '1 жилец';
    }
    if (_selectedAccountIds.length == _residents.length) {
      return 'Все жильцы категории (${_selectedAccountIds.length} ЛС)';
    }
    return 'Выбрано ${_selectedAccountIds.length} из ${_residents.length} ЛС';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final height = MediaQuery.of(context).size.height * 0.86;

    return Container(
      height: height,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      child: Column(
        children: [
          IosSheetHeader(
            title: widget.title,
            icon: Icons.payments_outlined,
            onClose: () => Navigator.pop(context),
          ),
          // Переключатель вкладок «Жильцы / Платежи выбранных»
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment<int>(
                  value: 0,
                  icon: const Icon(Icons.people_alt_outlined, size: 16),
                  label: Text(
                    'Жильцы (${_residents.length})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment<int>(
                  value: 1,
                  icon: const Icon(Icons.receipt_long_rounded, size: 16),
                  label: Text(
                    _loadingPayments
                        ? 'Платежи…'
                        : 'Платежи ($_paymentsCount)',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              selected: {_activeTab},
              onSelectionChanged: (sel) {
                final next = sel.first;
                setState(() => _activeTab = next);
                if (next == 1) {
                  _loadPayments();
                }
              },
            ),
          ),
          Expanded(
            child: _activeTab == 0
                ? _buildResidentsTab(context, cs, isDark)
                : _buildPaymentsTab(context, cs, isDark),
          ),
        ],
      ),
    );
  }

  Widget _buildResidentsTab(BuildContext context, ColorScheme cs, bool isDark) {
    if (_loadingResidents) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_residentsError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Ошибка загрузки списка: $_residentsError', textAlign: TextAlign.center),
              const SizedBox(height: 10),
              FilledButton.tonal(
                onPressed: _loadResidents,
                child: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (_residents.isEmpty) {
      return const Center(child: Text('Нет лицевых счетов в этой категории'));
    }

    final filtered = _filteredResidents;
    final selectedCount = _selectedAccountIds.length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: TextField(
            controller: _searchCtrl,
            onChanged: (v) => setState(() => _searchQuery = v),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Поиск жильца по ФИО, ЛС или адресу…',
              prefixIcon: const Icon(Icons.search, size: 18),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            ),
          ),
        ),
        // Панель массового выбора
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Row(
            children: [
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _selectAllResidents,
                icon: const Icon(Icons.done_all_rounded, size: 15),
                label: Text('Выбрать всех (${filtered.length})', style: const TextStyle(fontSize: 12)),
              ),
              const SizedBox(width: 6),
              if (selectedCount > 0)
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: _clearSelection,
                  child: const Text('Снять выбор', style: TextStyle(fontSize: 12)),
                ),
              const Spacer(),
              Text(
                'Выбрано: $selectedCount',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.accent(context),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('По запросу жильцы не найдены'))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                  itemCount: filtered.length,
                  itemBuilder: (_, i) {
                    final d = filtered[i];
                    final aid = _extractAccountId(d);
                    final docId = _extractDocId(d);
                    final isSelected = aid != null && _selectedAccountIds.contains(aid);

                    final debt = (d['total_debt_end'] as num?)?.toDouble() ?? 0.0;
                    final overdue = (d['overdue_debt'] as num?)?.toDouble() ?? debt;
                    final paidInPeriod = (d['total_paid'] as num?)?.toDouble() ?? 0.0;
                    final sid = (d['sid_over_36m_debt'] as num?)?.toDouble() ?? 0.0;
                    final oldest = d['oldest_unpaid_label']?.toString();
                    final lastPaidLabel = d['last_paid_label']?.toString();
                    final court = d['court_order_ready'] == true;
                    final tokenPay = d['token_payment'] == true;
                    final isRegular = widget.disciplineSegment == 'regular' || debt <= 0.01;
                    final shownDebt = isRegular
                        ? debt
                        : (_isOpenPeriod && widget.onlyOverdue ? overdue : debt);

                    return Container(
                      margin: const EdgeInsets.only(bottom: 7),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? Color.alphaBlend(
                                AppTheme.accent(context).withAlpha(isDark ? 26 : 14),
                                cs.surface,
                              )
                            : cs.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isSelected
                              ? AppTheme.accent(context).withAlpha(isDark ? 120 : 95)
                              : AppTheme.glassBorder(context),
                          width: isSelected ? 1.1 : 0.8,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(4, 6, 10, 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Checkbox(
                              value: isSelected,
                              visualDensity: VisualDensity.compact,
                              onChanged: aid != null ? (_) => _toggleResident(aid) : null,
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          d['fio']?.toString() ?? '—',
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        shownDebt < -0.005
                                            ? 'Аванс ${fmtRub(-shownDebt)}'
                                            : fmtRub(shownDebt),
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w800,
                                          color: isRegular || shownDebt <= 0.01
                                              ? AppTheme.green(context)
                                              : AppTheme.red(context),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${d['address'] ?? ''} • ЛС ${d['account_number'] ?? ''}',
                                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 4),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 3,
                                    children: [
                                      if (paidInPeriod > 0.01)
                                        IosStatusPill(
                                          label: 'Опл. в мес.: ${fmtRub(paidInPeriod)}',
                                          color: AppTheme.green(context),
                                        ),
                                      if (lastPaidLabel != null && lastPaidLabel.isNotEmpty)
                                        IosStatusPill(
                                          label: 'Посл. опл.: $lastPaidLabel',
                                          color: Colors.teal,
                                        ),
                                      if (oldest != null && oldest != '—')
                                        IosStatusPill(
                                          label: 'Долг с $oldest',
                                          color: Colors.blueGrey,
                                        ),
                                      if (tokenPay)
                                        IosStatusPill(
                                          label: 'Символ. оплата',
                                          color: AppTheme.orange(context),
                                        ),
                                      if (court)
                                        const IosStatusPill(
                                          label: 'Суд. приказ',
                                          color: AppTheme.systemIndigo,
                                        ),
                                      if (sid > 0.01)
                                        IosStatusPill(
                                          label: 'СИД ${fmtRub(sid)}',
                                          color: AppTheme.red(context),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Row(
                                    children: [
                                      if (aid != null)
                                        FilledButton.tonalIcon(
                                          style: FilledButton.styleFrom(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 4,
                                            ),
                                            minimumSize: Size.zero,
                                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                          ),
                                          onPressed: () => _openSingleResidentPayments(aid),
                                          icon: const Icon(Icons.payments_outlined, size: 14),
                                          label: const Text(
                                            'Платежи жильца',
                                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                                          ),
                                        ),
                                      const SizedBox(width: 8),
                                      if (docId != null)
                                        OutlinedButton.icon(
                                          style: OutlinedButton.styleFrom(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 9,
                                              vertical: 4,
                                            ),
                                            minimumSize: Size.zero,
                                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                          ),
                                          onPressed: () => widget.onOpenAccountDoc(docId),
                                          icon: const Icon(Icons.open_in_new_rounded, size: 13),
                                          label: const Text(
                                            'Карточка ЛС',
                                            style: TextStyle(fontSize: 11.5),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        // Нижняя панель быстрого перехода к платежам выбранных жильцов
        SafeArea(
          top: false,
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
            decoration: BoxDecoration(
              color: cs.surface,
              border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(90))),
            ),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: selectedCount > 0 ? _openSelectedPayments : null,
                icon: const Icon(Icons.receipt_long_rounded, size: 18),
                label: Text(
                  selectedCount > 0
                      ? 'Показать платежи выбранных ($selectedCount ЛС)'
                      : 'Выберите жильцов для просмотра платежей',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPaymentsTab(BuildContext context, ColorScheme cs, bool isDark) {
    if (_selectedAccountIds.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.person_search_rounded, size: 40, color: cs.onSurfaceVariant),
              const SizedBox(height: 8),
              const Text(
                'Не выбран ни один жилец',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                'Отметьте конкретных жильцов на вкладке «Жильцы», чтобы увидеть их платежи.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () => setState(() => _activeTab = 0),
                child: const Text('Перейти к выбору жильцов'),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      children: [
        // Полоса выбранных жильцов + сброс
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: AppTheme.accent(context).withAlpha(isDark ? 30 : 14),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.accent(context).withAlpha(70)),
            ),
            child: Row(
              children: [
                Icon(Icons.filter_alt_outlined, size: 16, color: AppTheme.accent(context)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _selectionSummaryLabel(),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.accent(context),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (_selectedAccountIds.length < _residents.length)
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: _resetToAllBucketResidents,
                    child: const Text('Все в группе', style: TextStyle(fontSize: 11.5)),
                  ),
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => setState(() => _activeTab = 0),
                  child: const Text('Изменить', style: TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
          ),
        ),
        // Фильтры: период и источник
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_hasPeriodScope) ...[
                ChoiceChip(
                  label: const Text('За всё время', style: TextStyle(fontSize: 11.5)),
                  selected: _allTimePayments,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    if (!_allTimePayments) {
                      setState(() => _allTimePayments = true);
                      _loadPayments();
                    }
                  },
                ),
                ChoiceChip(
                  label: const Text('За период отчёта', style: TextStyle(fontSize: 11.5)),
                  selected: !_allTimePayments,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    if (_allTimePayments) {
                      setState(() => _allTimePayments = false);
                      _loadPayments();
                    }
                  },
                ),
              ],
              for (final src in const [
                ('all', 'Все каналы'),
                ('cashier', 'Касса'),
                ('xls', 'Реестр XLS'),
              ])
                ChoiceChip(
                  label: Text(src.$2, style: const TextStyle(fontSize: 11.5)),
                  selected: _paymentSource == src.$1,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    if (_paymentSource != src.$1) {
                      setState(() => _paymentSource = src.$1);
                      _loadPayments();
                    }
                  },
                ),
            ],
          ),
        ),
        // Итоговая плашка
        if (!_loadingPayments && _paymentsError == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: IosGlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              tintColor: AppTheme.green(context).withAlpha(18),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Платежей: $_paymentsCount',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Касса: ${fmtRub(_cashierTotal)} · Реестр XLS: ${fmtRub(_xlsTotal)}',
                          style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    fmtRub(_paymentsTotal),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.green(context),
                    ),
                  ),
                ],
              ),
            ),
          ),
        // Контент списка платежей
        Expanded(
          child: _loadingPayments
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : _paymentsError != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('Ошибка загрузки платежей: $_paymentsError', textAlign: TextAlign.center),
                            const SizedBox(height: 10),
                            FilledButton.tonal(
                              onPressed: _loadPayments,
                              child: const Text('Повторить'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : _payments.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.payments_outlined, size: 38, color: cs.onSurfaceVariant),
                                const SizedBox(height: 8),
                                Text(
                                  _allTimePayments
                                      ? 'У выбранных жильцов платежей не найдено'
                                      : 'За выбранный период у этих жильцов нет платежей',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                                ),
                                if (!_allTimePayments) ...[
                                  const SizedBox(height: 10),
                                  FilledButton.tonal(
                                    onPressed: () {
                                      setState(() => _allTimePayments = true);
                                      _loadPayments();
                                    },
                                    child: const Text('Показать платежи за всё время'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
                          itemCount: _payments.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (_, i) {
                            final p = _payments[i];
                            final amount = (p['amount'] as num?)?.toDouble() ?? 0.0;
                            final isCashier = p['channel'] == 'cashier';
                            final chColor = isCashier ? AppTheme.accent(context) : Colors.teal;
                            final docId = p['doc_id'] is num
                                ? (p['doc_id'] as num).toInt()
                                : int.tryParse(p['doc_id']?.toString() ?? '');
                            final dateStr = p['date']?.toString() ?? '—';
                            final timeStr = p['time']?.toString();
                            final period = paymentPeriodLabel(p);
                            final periodCaption = period.isEmpty ? null : 'Период: $period';

                            return IosGlassCard(
                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                              onTap: docId != null ? () => widget.onOpenAccountDoc(docId) : null,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                p['fio']?.toString() ?? '—',
                                                style: const TextStyle(
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              '+${fmtRub(amount)}',
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w800,
                                                color: AppTheme.green(context),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${p['address'] ?? ''} • ЛС ${p['account_number'] ?? ''}',
                                          style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 3,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          children: [
                                            IosStatusPill(
                                              label: p['channel_label']?.toString() ??
                                                  (isCashier ? 'Касса' : 'Реестр XLS'),
                                              color: chColor,
                                            ),
                                            Text(
                                              timeStr != null && timeStr.isNotEmpty
                                                  ? '$dateStr $timeStr'
                                                  : dateStr,
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w600,
                                                color: cs.onSurface,
                                              ),
                                            ),
                                            if (p['service'] != null &&
                                                p['service'].toString().isNotEmpty)
                                              Text(
                                                '· ${p['service']}',
                                                style: TextStyle(
                                                  fontSize: 10.5,
                                                  color: cs.onSurfaceVariant,
                                                ),
                                              ),
                                          ],
                                        ),
                                        if (periodCaption != null ||
                                            (p['cashier'] != null &&
                                                p['cashier'].toString().isNotEmpty)) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            [
                                              ?periodCaption,
                                              if (p['cashier'] != null &&
                                                  p['cashier'].toString().isNotEmpty)
                                                p['cashier'].toString(),
                                            ].join(' · '),
                                            style: TextStyle(
                                              fontSize: 10,
                                              color: cs.onSurfaceVariant,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (docId != null) ...[
                                    const SizedBox(width: 4),
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Icon(
                                        Icons.chevron_right_rounded,
                                        size: 16,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            );
                          },
                        ),
        ),
      ],
    );
  }
}
