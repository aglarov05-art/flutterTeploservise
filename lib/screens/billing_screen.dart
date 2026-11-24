import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../widgets/cashier_financial_guard.dart';
import '../widgets/ios_ui.dart';

/// Экран массового начисления — аналог nachtm.prg / NACHIK.PRG из FoxPro.
/// Позволяет выбрать период, дом и услуги, запустить массовое начисление
/// и просмотреть результат.
class BillingScreen extends ConsumerStatefulWidget {
  const BillingScreen({super.key});

  @override
  ConsumerState<BillingScreen> createState() => _BillingScreenState();
}

class _BillingScreenState extends ConsumerState<BillingScreen> {
  // Параметры начисления
  DateTime _selectedDate =
      DateTime(DateTime.now().year, DateTime.now().month, 1);
  int? _selectedLocationId;
  String _selectedLocationName = 'Все дома';
  final Set<String> _selectedServices = {};
  bool _selectAll = true;
  bool _copyPrevious = false; // Копировать начисления из прошлого месяца

  // Результат
  bool _isCharging = false;
  bool _isUndoing = false;
  bool _isClosingPeriod = false;
  Map<String, dynamic>? _result;
  Map<String, dynamic>? _undoResult;
  Map<String, dynamic>? _closePeriodResult;
  String? _error;

  // История начислений (последние)
  List<Map<String, dynamic>> _recentPeriods = [];
  bool _loadingPeriods = true;

  static const Map<String, String> serviceLabels = {
    'heating': 'Отопление',
    'hot_water': 'Горячая вода',
    'maintenance': 'Техобслуживание',
    'waste': 'ТБО',
    'odn_electricity': 'ОДН Электричество',
    'odn_water': 'ОДН Вода',
  };

  static const Map<String, IconData> serviceIcons = {
    'heating': Icons.whatshot_rounded,
    'hot_water': Icons.water_drop_rounded,
    'maintenance': Icons.build_circle_rounded,
    'waste': Icons.delete_sweep_rounded,
    'odn_electricity': Icons.electrical_services_rounded,
    'odn_water': Icons.water_rounded,
  };

  static const Map<String, Color> serviceColors = {
    'heating': Colors.deepOrange,
    'hot_water': AppTheme.primaryBlue,
    'maintenance': Colors.teal,
    'waste': Colors.brown,
    'odn_electricity': Colors.amber,
    'odn_water': Colors.cyan,
  };

  @override
  void initState() {
    super.initState();
    _loadRecentPeriods();
  }

  Future<void> _loadRecentPeriods() async {
    setState(() => _loadingPeriods = true);
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/payment-documents/periods');
      if (resp.statusCode == 200) {
        setState(() {
          _recentPeriods = (resp.data as List)
              .map((e) => {'period': e.toString()})
              .toList();
        });
      }
    } catch (_) {}
    setState(() => _loadingPeriods = false);
  }

  Future<void> _runMassCharge() async {
    final services = _selectAll ? null : _selectedServices.toList();

    if (!_selectAll && _selectedServices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Выберите хотя бы одну услугу'),
          backgroundColor: AppTheme.red(context),
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: IosSquircleIcon(
          icon: Icons.calculate_rounded,
          color: AppTheme.accent(ctx),
          size: 48,
        ),
        title: const Text('Запуск начисления'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoRow(
                ctx, Icons.calendar_today_rounded, 'Период', _formatPeriod(_selectedDate)),
            const SizedBox(height: 8),
            _infoRow(ctx, Icons.home_rounded, 'Дом', _selectedLocationName),
            const SizedBox(height: 8),
            _infoRow(
              ctx,
              Icons.category_rounded,
              'Услуги',
              _selectAll
                  ? 'Все (${serviceLabels.length})'
                  : _selectedServices
                      .map((s) => serviceLabels[s] ?? s)
                      .join(', '),
            ),
            const SizedBox(height: 8),
            _infoRow(
              ctx,
              Icons.content_copy_rounded,
              'Режим',
              _copyPrevious ? 'Копия прошлого месяца' : 'Расчёт по тарифам',
            ),
            const SizedBox(height: 14),
            _warningBox(
              ctx,
              AppTheme.orange(ctx),
              _copyPrevious
                  ? 'Начисление скопирует суммы из предыдущего периода. '
                      'Долг увеличится на сумму начислений.'
                  : 'Начисление добавит суммы к существующим документам. '
                      'Убедитесь, что тарифы настроены корректно.',
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: const Text('Начислить'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _isCharging = true;
      _result = null;
      _error = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final body = <String, dynamic>{
        'period_date': _selectedDate.toIso8601String().substring(0, 10),
      };
      if (_selectedLocationId != null) {
        body['location_id'] = _selectedLocationId;
      }
      if (services != null) body['services'] = services;
      if (_copyPrevious) body['copy_previous'] = true;

      final resp = await dio.post(
        '/tariffs/mass-charge',
        data: body,
        options: Options(
          sendTimeout: const Duration(seconds: 180),
          receiveTimeout: const Duration(seconds: 180),
        ),
      );
      if (resp.statusCode == 200) {
        setState(() => _result = resp.data as Map<String, dynamic>);
      }
    } on DioException catch (e) {
      final detail = e.response?.data;
      String msg;
      if (detail is Map && detail.containsKey('detail')) {
        msg = detail['detail'].toString();
      } else if (detail is String && detail.isNotEmpty) {
        msg = detail;
      } else {
        msg = 'Ошибка сервера: ${e.response?.statusCode ?? "нет ответа"}';
      }
      setState(() => _error = msg);
    } catch (e) {
      setState(() => _error = e.toString());
    }
    setState(() => _isCharging = false);
  }

  Future<void> _undoMassCharge() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: IosSquircleIcon(
          icon: Icons.undo_rounded,
          color: AppTheme.red(ctx),
          size: 48,
        ),
        title: const Text('Отмена начислений'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _infoRow(
                ctx, Icons.calendar_today_rounded, 'Период', _formatPeriod(_selectedDate)),
            const SizedBox(height: 8),
            _infoRow(ctx, Icons.home_rounded, 'Дом', _selectedLocationName),
            const SizedBox(height: 14),
            _warningBox(
              ctx,
              AppTheme.red(ctx),
              'Будут отменены все начисления из последнего массового начисления за выбранный период.',
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Нет')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.undo_rounded, size: 18),
            label: const Text('Отменить начисления'),
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _isUndoing = true;
      _undoResult = null;
      _error = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final body = <String, dynamic>{
        'period_date': _selectedDate.toIso8601String().substring(0, 10),
      };
      if (_selectedLocationId != null) {
        body['location_id'] = _selectedLocationId;
      }

      final resp = await dio.post(
        '/tariffs/mass-charge/undo',
        data: body,
        options: Options(
          sendTimeout: const Duration(seconds: 180),
          receiveTimeout: const Duration(seconds: 180),
        ),
      );
      if (resp.statusCode == 200) {
        setState(() => _undoResult = resp.data as Map<String, dynamic>);
      }
    } on DioException catch (e) {
      final detail = e.response?.data;
      String msg;
      if (detail is Map && detail.containsKey('detail')) {
        msg = detail['detail'].toString();
      } else if (detail is String && detail.isNotEmpty) {
        msg = detail;
      } else {
        msg = 'Ошибка сервера: ${e.response?.statusCode ?? "нет ответа"}';
      }
      setState(() => _error = msg);
    } catch (e) {
      setState(() => _error = e.toString());
    }
    setState(() => _isUndoing = false);
  }

  /// Закрытие текущего периода (POST /payment-documents/period/close):
  /// создаёт платёжные документы следующего месяца, перенося долг конца → долг начала.
  Future<void> _closePeriod() async {
    // Финансовый предохранитель кассы: нельзя закрывать смену/период, пока
    // в локальной очереди есть неотправленные платежи.
    final allowed = await CashierFinancialGuard.checkBeforeShiftClose(context, ref);
    if (!allowed || !mounted) return;

    final nextMonth = DateTime(_selectedDate.year, _selectedDate.month + 1, 1);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const IosSquircleIcon(
          icon: Icons.event_available_rounded,
          color: AppTheme.systemMint,
          size: 48,
        ),
        title: const Text('Закрыть период'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoRow(ctx, Icons.calendar_today_rounded, 'Текущий период',
                _formatPeriod(_selectedDate)),
            const SizedBox(height: 8),
            _infoRow(ctx, Icons.arrow_forward_rounded, 'Следующий период',
                _formatPeriod(nextMonth)),
            const SizedBox(height: 8),
            _infoRow(ctx, Icons.home_rounded, 'Дом', _selectedLocationName),
            const SizedBox(height: 14),
            _warningBox(
              ctx,
              AppTheme.systemMint,
              'Создаст платёжные документы на следующий месяц с переносом '
              'конечного долга в начальный. Уже созданные документы будут пропущены.',
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.lock_clock, size: 18),
            label: const Text('Закрыть период'),
            style: FilledButton.styleFrom(backgroundColor: AppTheme.systemMint),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _isClosingPeriod = true;
      _closePeriodResult = null;
      _error = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final body = <String, dynamic>{
        'current_period': _selectedDate.toIso8601String().substring(0, 10),
      };
      if (_selectedLocationId != null) {
        body['location_id'] = _selectedLocationId;
      }
      final resp = await dio.post(
        '/payment-documents/period/close',
        data: body,
        options: Options(
          headers: {'Idempotency-Key': const Uuid().v4()},
          sendTimeout: const Duration(seconds: 180),
          receiveTimeout: const Duration(seconds: 180),
        ),
      );
      if (resp.statusCode == 200 && mounted) {
        setState(() =>
            _closePeriodResult = Map<String, dynamic>.from(resp.data as Map));
        _loadRecentPeriods();
      }
    } catch (e) {
      if (mounted) setState(() => _error = ErrorMessageMapper.map(e));
    }
    if (mounted) setState(() => _isClosingPeriod = false);
  }

  String _formatPeriod(DateTime d) {
    const months = [
      '',
      'Январь',
      'Февраль',
      'Март',
      'Апрель',
      'Май',
      'Июнь',
      'Июль',
      'Август',
      'Сентябрь',
      'Октябрь',
      'Ноябрь',
      'Декабрь',
    ];
    return '${months[d.month]} ${d.year}';
  }

  Widget _infoRow(
      BuildContext ctx, IconData icon, String label, String value) {
    final cs = Theme.of(ctx).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 17, color: cs.onSurface.withAlpha(135)),
        const SizedBox(width: 8),
        Text('$label: ',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
        Expanded(child: Text(value, style: const TextStyle(fontSize: 13.5))),
      ],
    );
  }

  Widget _warningBox(BuildContext ctx, Color color, String text) {
    final isDark = Theme.of(ctx).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withAlpha(isDark ? 34 : 20),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withAlpha(isDark ? 80 : 60), width: 0.8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, color: color, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: Theme.of(ctx).colorScheme.onSurface.withAlpha(220),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Начисления'),
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const IosSectionHeader('Параметры начисления'),
                _buildParamsCard(context),
                const SizedBox(height: 20),
                const IosSectionHeader('Услуги для начисления'),
                _buildServicesCard(context),
                const SizedBox(height: 22),

                // Кнопка запуска
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: _isCharging ? null : _runMassCharge,
                    icon: _isCharging
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.calculate_rounded, size: 22),
                    label: Text(
                      _isCharging ? 'Начисление...' : 'Запустить начисление',
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),

                const SizedBox(height: 10),

                // Кнопка закрытия периода
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: OutlinedButton.icon(
                    onPressed: (_isClosingPeriod || _isCharging || _isUndoing)
                        ? null
                        : _closePeriod,
                    icon: _isClosingPeriod
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.lock_clock, size: 20),
                    label: Text(
                      _isClosingPeriod
                          ? 'Закрытие периода...'
                          : 'Закрыть период и перенести остатки',
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.systemMint,
                      side: BorderSide(color: AppTheme.systemMint.withAlpha(150)),
                    ),
                  ),
                ),

                const SizedBox(height: 10),

                // Кнопка отмены
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: OutlinedButton.icon(
                    onPressed: (_isUndoing || _isCharging || _isClosingPeriod)
                        ? null
                        : _undoMassCharge,
                    icon: _isUndoing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.undo_rounded, size: 20),
                    label: Text(
                      _isUndoing ? 'Отмена...' : 'Отменить последнее начисление',
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: red,
                      side: BorderSide(color: red.withAlpha(150)),
                    ),
                  ),
                ),

                if (_result != null) ...[
                  const SizedBox(height: 20),
                  _buildResultCard(context),
                ],
                if (_closePeriodResult != null) ...[
                  const SizedBox(height: 20),
                  _buildClosePeriodResultCard(context),
                ],
                if (_undoResult != null) ...[
                  const SizedBox(height: 20),
                  _buildUndoResultCard(context),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 20),
                  _buildErrorCard(context),
                ],

                const SizedBox(height: 24),
                const IosSectionHeader('Доступные периоды'),
                _buildPeriodsCard(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildParamsCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
            onTap: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: _selectedDate,
                firstDate: DateTime(2020),
                lastDate: DateTime(2100),
              );
              if (picked != null) {
                setState(
                    () => _selectedDate = DateTime(picked.year, picked.month, 1));
              }
            },
            child: InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Период начисления',
                isDense: true,
                prefixIcon: Icon(Icons.calendar_month_rounded, size: 20),
                suffixIcon: Icon(Icons.chevron_right_rounded, size: 20),
              ),
              child: Text(
                _formatPeriod(_selectedDate),
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
              ),
            ),
          ),
          const SizedBox(height: 14),
          InkWell(
            borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
            onTap: _selectLocation,
            child: InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Дом',
                isDense: true,
                prefixIcon: Icon(Icons.home_outlined, size: 20),
                suffixIcon: Icon(Icons.chevron_right_rounded, size: 20),
              ),
              child: Text(
                _selectedLocationName,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _copyPrevious
                    ? AppTheme.systemPurple.withAlpha(isDark ? 110 : 90)
                    : AppTheme.glassBorder(context),
                width: 0.8,
              ),
              color: _copyPrevious
                  ? AppTheme.systemPurple.withAlpha(isDark ? 30 : 18)
                  : AppTheme.subtleFill(context),
            ),
            child: SwitchListTile.adaptive(
              title: Text(
                _copyPrevious ? 'Как прошлый месяц' : 'По тарифам',
                style:
                    const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
              ),
              subtitle: Text(
                _copyPrevious
                    ? 'Суммы копируются из предыдущего периода'
                    : 'Расчёт по текущим тарифам и площади',
                style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(140)),
              ),
              secondary: IosSquircleIcon(
                icon: _copyPrevious
                    ? Icons.content_copy_rounded
                    : Icons.calculate_rounded,
                color: _copyPrevious ? AppTheme.systemPurple : accent,
                size: 32,
              ),
              value: _copyPrevious,
              onChanged: (v) => setState(() => _copyPrevious = v),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildServicesCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Column(
        children: [
          SwitchListTile.adaptive(
            title: const Text('Все услуги',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            subtitle: Text(
              _selectAll
                  ? 'Начисление по всем ${serviceLabels.length} услугам'
                  : 'Выберите конкретные услуги',
              style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(140)),
            ),
            value: _selectAll,
            onChanged: (v) => setState(() {
              _selectAll = v;
              if (v) _selectedServices.clear();
            }),
          ),
          if (!_selectAll) ...[
            Divider(
              height: 0.75,
              thickness: 0.75,
              color: AppTheme.glassBorder(context),
              indent: 14,
              endIndent: 14,
            ),
            ...serviceLabels.entries.map((entry) {
              final isChecked = _selectedServices.contains(entry.key);
              final color = serviceColors[entry.key] ?? Colors.grey;
              return SwitchListTile.adaptive(
                value: isChecked,
                onChanged: (v) {
                  setState(() {
                    if (v) {
                      _selectedServices.add(entry.key);
                    } else {
                      _selectedServices.remove(entry.key);
                    }
                  });
                },
                secondary: IosSquircleIcon(
                  icon: serviceIcons[entry.key] ?? Icons.category_rounded,
                  color: color,
                  size: 28,
                ),
                title: Text(entry.value, style: const TextStyle(fontSize: 14.5)),
                activeTrackColor: color,
                dense: true,
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildResultCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final result = _result!;
    final details = (result['details'] as Map<String, dynamic>?) ?? {};
    final totalCharged = (result['total_charged'] as num?)?.toDouble() ?? 0;
    final chargesMade = result['charges_made'] as int? ?? 0;
    final docsProcessed = result['docs_processed'] as int? ?? 0;

    return IosGlassCard(
      tintColor: green,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.check_circle_rounded,
                color: green,
                size: 38,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Начисление завершено',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: green,
                      ),
                    ),
                    Text(
                      '$chargesMade начислений по $docsProcessed документам',
                      style: TextStyle(
                          fontSize: 12.5, color: cs.onSurface.withAlpha(150)),
                    ),
                  ],
                ),
              ),
              Text(
                '${totalCharged.toStringAsFixed(2)} ₽',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: green,
                ),
              ),
            ],
          ),
          if (details.isNotEmpty) ...[
            Divider(
              height: 22,
              thickness: 0.75,
              color: AppTheme.glassBorder(context),
            ),
            Text(
              'Детализация по услугам',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13,
                color: cs.onSurface.withAlpha(180),
              ),
            ),
            const SizedBox(height: 8),
            ...details.entries.map((entry) {
              final svc = entry.key;
              final data = entry.value as Map<String, dynamic>;
              final color = serviceColors[svc] ?? Colors.grey;
              final icon = serviceIcons[svc] ?? Icons.monetization_on_rounded;
              return Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Row(
                  children: [
                    Icon(icon, size: 17, color: color),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(data['label'] ?? svc,
                          style: const TextStyle(fontSize: 13.5)),
                    ),
                    Text(
                      '${data['count']} шт.',
                      style: TextStyle(
                          fontSize: 12, color: cs.onSurface.withAlpha(140)),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      '${(data['total'] as num).toStringAsFixed(2)} ₽',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: color),
                    ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildClosePeriodResultCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = _closePeriodResult!;
    final created = r['created'] ?? 0;
    final skipped = r['skipped'] ?? 0;
    final nextPeriod = r['next_period']?.toString() ?? '';

    return IosGlassCard(
      tintColor: AppTheme.systemMint,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          const IosSquircleIcon(
            icon: Icons.event_available_rounded,
            color: AppTheme.systemMint,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Период закрыт',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.systemMint,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Новый период: $nextPeriod · создано $created, пропущено $skipped',
                  style: TextStyle(
                      fontSize: 13, color: cs.onSurface.withAlpha(160)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUndoResultCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);
    final r = _undoResult!;
    final undoneCount = r['undone_count'] as int? ?? 0;
    final totalUndone = (r['total_undone'] as num?)?.toDouble() ?? 0;

    return IosGlassCard(
      tintColor: orange,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          IosSquircleIcon(icon: Icons.undo_rounded, color: orange, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Начисления отменены',
                  style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: orange),
                ),
                Text(
                  '$undoneCount операций отменено',
                  style: TextStyle(
                      fontSize: 13, color: cs.onSurface.withAlpha(150)),
                ),
              ],
            ),
          ),
          Text(
            '-${totalUndone.toStringAsFixed(2)} ₽',
            style: TextStyle(
                fontSize: 18, fontWeight: FontWeight.w800, color: orange),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    return IosGlassCard(
      tintColor: red,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          IosSquircleIcon(
              icon: Icons.error_outline_rounded, color: red, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Ошибка начисления',
                    style:
                        TextStyle(fontWeight: FontWeight.w700, color: red)),
                const SizedBox(height: 3),
                Text(_error!,
                    style: TextStyle(
                        fontSize: 12.5, color: cs.onSurface.withAlpha(180))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeriodsCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    if (_loadingPeriods) {
      return const IosGlassCard(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_recentPeriods.isEmpty) {
      return IosGlassCard(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Text(
            'Нет данных о периодах',
            style: TextStyle(color: cs.onSurface.withAlpha(130)),
          ),
        ),
      );
    }
    final items = _recentPeriods.take(12).toList();
    return IosGroupedSection(
      dividerIndent: 56,
      children: items.map((p) {
        final periodStr = p['period'].toString();
        final dt = DateTime.tryParse(periodStr);
        final label = dt != null ? _formatPeriod(dt) : periodStr;
        final isSelected = dt != null &&
            dt.year == _selectedDate.year &&
            dt.month == _selectedDate.month;
        return IosNavTile(
          icon: Icons.date_range_rounded,
          iconColor: isSelected ? accent : Colors.blueGrey,
          title: label,
          trailing: isSelected
              ? Icon(Icons.check_circle_rounded, color: accent, size: 20)
              : null,
          showChevron: !isSelected,
          onTap: () {
            if (dt != null) {
              setState(() => _selectedDate = DateTime(dt.year, dt.month, 1));
            }
          },
        );
      }).toList(),
    );
  }

  Future<void> _selectLocation() async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/locations/',
          queryParameters: {'limit': 1000, 'assigned_only': true});
      if (resp.statusCode != 200) return;
      final locations = (resp.data as List).cast<Map<String, dynamic>>();

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) {
          final searchCtrl = TextEditingController();
          var filtered = locations;
          return StatefulBuilder(
            builder: (ctx, setDialogState) => AlertDialog(
              title: const Text('Выбор дома'),
              content: SizedBox(
                width: 400,
                height: 420,
                child: Column(
                  children: [
                    IosSearchBar(
                      controller: searchCtrl,
                      hintText: 'Поиск по адресу...',
                      onChanged: (q) {
                        setDialogState(() {
                          filtered = locations
                              .where((l) => (l['name'] ?? '')
                                  .toString()
                                  .toLowerCase()
                                  .contains(q.toLowerCase()))
                              .toList();
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: ListView(
                        children: [
                          ListTile(
                            leading: IosSquircleIcon(
                              icon: Icons.public_rounded,
                              color: AppTheme.accent(ctx),
                              size: 28,
                            ),
                            title: const Text('Все дома',
                                style: TextStyle(fontWeight: FontWeight.w600)),
                            trailing: _selectedLocationId == null
                                ? Icon(Icons.check_rounded,
                                    color: AppTheme.accent(ctx))
                                : null,
                            onTap: () {
                              setState(() {
                                _selectedLocationId = null;
                                _selectedLocationName = 'Все дома';
                              });
                              Navigator.pop(ctx);
                            },
                          ),
                          Divider(
                            height: 1,
                            thickness: 0.75,
                            color: AppTheme.glassBorder(ctx),
                          ),
                          ...filtered.map((l) => ListTile(
                                leading: IosSquircleIcon(
                                  icon: Icons.apartment_rounded,
                                  color: AppTheme.accent(ctx),
                                  size: 28,
                                ),
                                title: Text(l['name'] ?? 'ID: ${l['id']}',
                                    style: const TextStyle(fontSize: 14)),
                                trailing: l['id'] == _selectedLocationId
                                    ? Icon(Icons.check_rounded,
                                        color: AppTheme.accent(ctx))
                                    : null,
                                dense: true,
                                onTap: () {
                                  setState(() {
                                    _selectedLocationId = l['id'] as int;
                                    _selectedLocationName =
                                        l['name'] ?? 'ID: ${l['id']}';
                                  });
                                  Navigator.pop(ctx);
                                },
                              )),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Закрыть'),
                ),
              ],
            ),
          );
        },
      );
    } catch (e) {
      debugPrint('Ошибка загрузки домов: $e');
    }
  }
}
