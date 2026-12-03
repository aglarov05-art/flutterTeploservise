import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_list_patcher.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/month_year_picker_dialog.dart';

/// Экран показаний счётчиков — аналог pokas.SCX, BT12, BE9 из FoxPro.
/// Ввод и просмотр показаний приборов учёта (газ, электричество, вода).
class MeterReadingsScreen extends ConsumerStatefulWidget {
  const MeterReadingsScreen({super.key});

  @override
  ConsumerState<MeterReadingsScreen> createState() =>
      _MeterReadingsScreenState();
}

class _MeterReadingsScreenState extends ConsumerState<MeterReadingsScreen>
    with RealtimeScreenMixin<MeterReadingsScreen> {
  List<Map<String, dynamic>> _readings = [];
  bool _isLoading = true;
  String? _error;
  String? _filterType;

  static const Map<String, String> meterLabels = {
    'gas': 'Газ',
    'electricity': 'Электричество',
    'hot_water': 'Горячая вода',
    'cold_water': 'Холодная вода',
  };
  static const Map<String, IconData> meterIcons = {
    'gas': Icons.local_fire_department_rounded,
    'electricity': Icons.bolt_rounded,
    'hot_water': Icons.water_drop_rounded,
    'cold_water': Icons.water_rounded,
  };

  Color _meterColor(BuildContext context, String? type) {
    return switch (type) {
      'gas' => AppTheme.orange(context),
      'electricity' => Colors.amber,
      'hot_water' => AppTheme.red(context),
      'cold_water' => AppTheme.accent(context),
      _ => Colors.blueGrey,
    };
  }

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      const {'meter_reading', 'account'},
      onEvents: (events) {
        final onlyMeters = events.isNotEmpty &&
            events.every((e) => e.entityType == 'meter_reading' && !e.isBulkReload);
        if (onlyMeters) {
          var current = _readings;
          var ok = true;
          for (final ev in events) {
            final patched = RealtimeListPatcher.applyMaps(
              current,
              ev,
              matchesFilter: _filterType == null
                  ? null
                  : (m) => m['meter_type'] == _filterType,
            );
            if (patched == null) {
              ok = false;
              break;
            }
            current = patched;
          }
          if (ok) {
            setState(() => _readings = current);
            return;
          }
        }
        _load(silent: true);
      },
    );
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{'limit': 500};
      if (_filterType != null) params['meter_type'] = _filterType;
      final resp = await dio.get('/meter-readings/', queryParameters: params);
      if (!mounted) return;
      if (resp.statusCode == 200) {
        setState(
            () => _readings = (resp.data as List).cast<Map<String, dynamic>>());
      }
    } catch (e) {
      if (!mounted) return;
      if (!silent || _readings.isEmpty) setState(() => _error = '$e');
    }
    if (mounted) setState(() => _isLoading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Показания счётчиков'),
        actions: [
          IosCircleIconButton(
            icon: Icons.add_rounded,
            tooltip: 'Внести показание',
            onPressed: () => _edit(null),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: Column(
            children: [
              SizedBox(
                height: 52,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  children: [
                    _chip(null, 'Все', Icons.grid_view_rounded),
                    ...meterLabels.entries
                        .map((e) => _chip(e.key, e.value, meterIcons[e.key]!)),
                  ],
                ),
              ),
              Expanded(child: _buildBody(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String? type, String label, IconData icon) {
    final cs = Theme.of(context).colorScheme;
    final selected = _filterType == type;
    final color =
        type != null ? _meterColor(context, type) : AppTheme.accent(context);
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: FilterChip(
        selected: selected,
        showCheckmark: false,
        label: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 15, color: selected ? Colors.white : color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? Colors.white : cs.onSurface.withAlpha(200),
            ),
          ),
        ]),
        selectedColor: color,
        backgroundColor: AppTheme.subtleFill(context),
        side: BorderSide(
          color: selected ? color : AppTheme.glassBorder(context),
          width: 0.75,
        ),
        onSelected: (_) {
          setState(() => _filterType = selected ? null : type);
          _load();
        },
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return IosEmptyState(
        icon: Icons.error_outline_rounded,
        iconColor: AppTheme.red(context),
        title: 'Ошибка загрузки',
        subtitle: _error!,
        action: FilledButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Повторить'),
        ),
      );
    }
    if (_readings.isEmpty) {
      return IosEmptyState(
        icon: Icons.speed_rounded,
        iconColor: AppTheme.accent(context),
        title: 'Нет показаний',
        subtitle: 'Внесите показания приборов учёта по лицевому счёту',
        action: FilledButton.icon(
          onPressed: () => _edit(null),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Внести показание'),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        itemCount: _readings.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) => _card(context, _readings[i]),
      ),
    );
  }

  Widget _card(BuildContext context, Map<String, dynamic> r) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final type = r['meter_type'] as String? ?? '';
    final label = r['meter_type_label'] ?? meterLabels[type] ?? type;
    final color = _meterColor(context, type);
    final icon = meterIcons[type] ?? Icons.speed_rounded;
    final consumption = (r['consumption'] as num?)?.toDouble();
    final amount = (r['amount'] as num?)?.toDouble();
    final current = (r['current_reading'] as num?)?.toDouble() ?? 0;
    final prev = (r['previous_reading'] as num?)?.toDouble();

    return IosGlassCard(
      onTap: () => _edit(r),
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: color, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Text(label,
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14.5,
                          color: cs.onSurface)),
                  if (r['meter_number'] != null) ...[
                    const SizedBox(width: 6),
                    Text('№${r['meter_number']}',
                        style: TextStyle(
                            fontSize: 11.5, color: cs.onSurface.withAlpha(135))),
                  ],
                ]),
                const SizedBox(height: 2),
                Text(
                  '${r['fio'] ?? ''} · ЛС: ${r['account_number'] ?? ''}',
                  style: TextStyle(
                      fontSize: 12.5, color: cs.onSurface.withAlpha(145)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  'Период: ${r['period_date'] ?? '?'}',
                  style: TextStyle(
                      fontSize: 11.5, color: cs.onSurface.withAlpha(130)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                current.toStringAsFixed(1),
                style: TextStyle(
                    fontSize: 16.5, fontWeight: FontWeight.w700, color: color),
              ),
              if (prev != null)
                Text(
                  'пред: ${prev.toStringAsFixed(1)}',
                  style: TextStyle(
                      fontSize: 10.5, color: cs.onSurface.withAlpha(135)),
                ),
              if (consumption != null) ...[
                const SizedBox(height: 3),
                IosStatusPill(
                  label:
                      '${consumption.toStringAsFixed(1)}${amount != null ? ' (${amount.toStringAsFixed(0)} ₽)' : ''}',
                  color: color,
                ),
              ],
            ],
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_horiz_rounded,
                color: cs.onSurface.withAlpha(150)),
            onSelected: (v) {
              if (v == 'edit') _edit(r);
              if (v == 'delete') _delete(r['id'] as int);
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'edit',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.edit_rounded, size: 20),
                  title: Text('Редактировать'),
                ),
              ),
              PopupMenuItem(
                value: 'delete',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading:
                      Icon(Icons.delete_outline_rounded, size: 20, color: red),
                  title: Text('Удалить', style: TextStyle(color: red)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<Map<String, dynamic>?> _fetchPreviousReading(
      int accountId, String meterType) async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/meter-readings/', queryParameters: {
        'account_id': accountId,
        'meter_type': meterType,
        'limit': 1,
      });
      final list = resp.data as List?;
      if (list != null && list.isNotEmpty) {
        return Map<String, dynamic>.from(list.first);
      }
    } catch (_) {}
    return null;
  }

  Future<double?> _fetchRate(String meterType) async {
    try {
      final dio = ref.read(dioProvider);
      final serviceType = switch (meterType) {
        'hot_water' => 'hot_water',
        'heating' => 'heating',
        _ => meterType,
      };
      final resp = await dio.get('/tariffs/', queryParameters: {
        'service_type': serviceType,
        'is_active': true,
        'limit': 1,
      });
      final items = resp.data?['items'] as List?;
      if (items != null && items.isNotEmpty) {
        return (items.first['rate'] as num?)?.toDouble();
      }
    } catch (_) {}
    return null;
  }

  Future<void> _edit(Map<String, dynamic>? existing) async {
    final isNew = existing == null;
    String meterType = (existing?['meter_type'] as String?) ?? 'gas';
    final currentCtrl =
        TextEditingController(text: existing?['current_reading']?.toString() ?? '');
    final prevCtrl =
        TextEditingController(text: existing?['previous_reading']?.toString() ?? '');
    final numberCtrl =
        TextEditingController(text: existing?['meter_number'] ?? '');
    final rateCtrl =
        TextEditingController(text: existing?['rate']?.toString() ?? '');
    final periodCtrl = TextEditingController(
      text: existing?['period_date'] ??
          DateTime(DateTime.now().year, DateTime.now().month, 1)
              .toIso8601String()
              .substring(0, 10),
    );
    final noteCtrl = TextEditingController(text: existing?['note'] ?? '');
    int? accountId = existing?['account_id'] as int?;
    String accountLabel = existing != null
        ? '${existing['fio'] ?? ''} (ЛС: ${existing['account_number'] ?? ''})'
        : 'Выберите ЛС';

    double? liveConsumption;
    double? liveAmount;
    bool isFetchingPrev = false;

    void recalc(void Function(void Function()) ss) {
      final prev = double.tryParse(prevCtrl.text.replaceAll(',', '.'));
      final curr = double.tryParse(currentCtrl.text.replaceAll(',', '.'));
      final rate = double.tryParse(rateCtrl.text.replaceAll(',', '.'));
      if (prev != null && curr != null) {
        liveConsumption = double.parse((curr - prev).toStringAsFixed(2));
        liveAmount = (rate != null && liveConsumption != null)
            ? double.parse((liveConsumption! * rate).toStringAsFixed(2))
            : null;
      } else {
        liveConsumption = null;
        liveAmount = null;
      }
      ss(() {});
    }

    Future<void> autoFetchPrev(void Function(void Function()) ss) async {
      if (accountId == null) return;
      ss(() => isFetchingPrev = true);
      final prev = await _fetchPreviousReading(accountId!, meterType);
      if (prev != null) {
        final prevReading = prev['current_reading'];
        if (prevReading != null) {
          prevCtrl.text = prevReading.toString();
          if (prev['meter_number'] != null && numberCtrl.text.isEmpty) {
            numberCtrl.text = prev['meter_number'];
          }
        }
      }
      if (rateCtrl.text.isEmpty) {
        final rate = await _fetchRate(meterType);
        if (rate != null) rateCtrl.text = rate.toString();
      }
      ss(() => isFetchingPrev = false);
      recalc(ss);
    }

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, ss) {
          final green = AppTheme.green(ctx);
          final red = AppTheme.red(ctx);
          return AlertDialog(
            title: Text(isNew ? 'Новое показание' : 'Редактирование показания'),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isNew) ...[
                      InkWell(
                        borderRadius:
                            BorderRadius.circular(AppTheme.fieldCornerRadius),
                        onTap: () => _pickAccount(ctx, (id, label) {
                          ss(() {
                            accountId = id;
                            accountLabel = label;
                          });
                          autoFetchPrev(ss);
                        }),
                        child: InputDecorator(
                          decoration: const InputDecoration(
                            labelText: 'Лицевой счёт *',
                            isDense: true,
                            prefixIcon: Icon(Icons.person_rounded, size: 19),
                            suffixIcon:
                                Icon(Icons.chevron_right_rounded, size: 19),
                          ),
                          child: Text(accountLabel,
                              style: const TextStyle(fontSize: 14),
                              overflow: TextOverflow.ellipsis),
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: meterType,
                        decoration: const InputDecoration(
                          labelText: 'Тип счётчика',
                          isDense: true,
                          prefixIcon: Icon(Icons.speed_rounded, size: 19),
                        ),
                        items: meterLabels.entries
                            .map((e) => DropdownMenuItem(
                                  value: e.key,
                                  child: Row(children: [
                                    Icon(meterIcons[e.key],
                                        size: 18, color: _meterColor(ctx, e.key)),
                                    const SizedBox(width: 8),
                                    Text(e.value),
                                  ]),
                                ))
                            .toList(),
                        onChanged: (v) {
                          ss(() => meterType = v!);
                          if (accountId != null) autoFetchPrev(ss);
                        },
                      ),
                      const SizedBox(height: 12),
                    ],
                    TextField(
                      controller: periodCtrl,
                      readOnly: true,
                      onTap: () async {
                        final d = await showMonthYearPickerDialog(
                          context: ctx,
                          initialDate:
                              DateTime.tryParse(periodCtrl.text) ?? DateTime.now(),
                          firstYear: 2020,
                          lastYear: 2100,
                          title: 'Период показаний',
                        );
                        if (d != null) {
                          periodCtrl.text = DateTime(d.year, d.month, 1)
                              .toIso8601String()
                              .substring(0, 10);
                        }
                      },
                      decoration: const InputDecoration(
                        labelText: 'Период',
                        isDense: true,
                        prefixIcon: Icon(Icons.calendar_month_rounded, size: 19),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: numberCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Номер прибора',
                        isDense: true,
                        prefixIcon: Icon(Icons.tag_rounded, size: 19),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: prevCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => recalc(ss),
                      decoration: InputDecoration(
                        labelText: 'Предыдущее показание',
                        isDense: true,
                        prefixIcon: const Icon(Icons.history_rounded, size: 19),
                        suffixIcon: isFetchingPrev
                            ? const Padding(
                                padding: EdgeInsets.all(12),
                                child: SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                ),
                              )
                            : null,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: currentCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => recalc(ss),
                      decoration: const InputDecoration(
                        labelText: 'Текущее показание *',
                        isDense: true,
                        prefixIcon: Icon(Icons.speed_rounded, size: 19),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: rateCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => recalc(ss),
                      decoration: const InputDecoration(
                        labelText: 'Тариф (₽)',
                        isDense: true,
                        prefixIcon: Icon(Icons.payments_rounded, size: 19),
                      ),
                    ),
                    if (liveConsumption != null) ...[
                      const SizedBox(height: 12),
                      IosGlassCard(
                        tintColor: liveConsumption! >= 0 ? green : red,
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            Icon(Icons.analytics_rounded,
                                size: 20,
                                color: liveConsumption! >= 0 ? green : red),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Расход: ${liveConsumption!.toStringAsFixed(2)}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: liveConsumption! >= 0 ? green : red,
                                    ),
                                  ),
                                  if (liveAmount != null)
                                    Text(
                                      'Сумма: ${liveAmount!.toStringAsFixed(2)} ₽',
                                      style: TextStyle(fontSize: 13, color: green),
                                    ),
                                ],
                              ),
                            ),
                            if (liveConsumption! < 0)
                              Tooltip(
                                message: 'Текущее показание меньше предыдущего!',
                                child: Icon(Icons.warning_amber_rounded,
                                    color: red, size: 20),
                              ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: noteCtrl,
                      maxLines: 2,
                      decoration: const InputDecoration(
                          labelText: 'Примечание', isDense: true),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Отмена')),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(isNew ? 'Внести' : 'Сохранить'),
              ),
            ],
          );
        },
      ),
    );
    if (result != true) return;
    if (isNew && accountId == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('Выберите ЛС'),
          backgroundColor: AppTheme.red(context),
        ));
      }
      return;
    }
    final currentVal = double.tryParse(currentCtrl.text.replaceAll(',', '.'));
    if (currentVal == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('Укажите текущее показание'),
          backgroundColor: AppTheme.red(context),
        ));
      }
      return;
    }

    final body = <String, dynamic>{
      'current_reading': currentVal,
      'meter_number': numberCtrl.text.isEmpty ? null : numberCtrl.text,
      'note': noteCtrl.text.isEmpty ? null : noteCtrl.text,
    };
    if (prevCtrl.text.isNotEmpty) {
      body['previous_reading'] =
          double.tryParse(prevCtrl.text.replaceAll(',', '.'));
    }
    if (rateCtrl.text.isNotEmpty) {
      body['rate'] = double.tryParse(rateCtrl.text.replaceAll(',', '.'));
    }
    if (isNew) {
      body['account_id'] = accountId;
      body['meter_type'] = meterType;
      body['period_date'] = periodCtrl.text;
    }

    try {
      final dio = ref.read(dioProvider);
      if (isNew) {
        final resp = await dio.post('/meter-readings/', data: body);
        final consumption = resp.data?['consumption'];
        final amount = resp.data?['amount'];
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'Показание внесено${consumption != null ? ' · Расход: $consumption' : ''}${amount != null ? ' · $amount ₽' : ''}'),
            backgroundColor: AppTheme.green(context),
          ));
        }
      } else {
        await dio.put('/meter-readings/${existing['id']}', data: body);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: const Text('Обновлено'),
            backgroundColor: AppTheme.green(context),
          ));
        }
      }
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('$e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Future<void> _pickAccount(
      BuildContext ctx, void Function(int, String) onPick) async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/accounts/', queryParameters: {'limit': 500});
      if (resp.statusCode != 200 || !ctx.mounted) return;
      final accounts = (resp.data as List).cast<Map<String, dynamic>>();
      final searchCtrl = TextEditingController();
      var filtered = accounts;
      await showDialog(
        context: ctx,
        builder: (dlg) => StatefulBuilder(
          builder: (dlg, ss) => AlertDialog(
            title: const Text('Выбор лицевого счёта'),
            content: SizedBox(
              width: 400,
              height: 420,
              child: Column(
                children: [
                  IosSearchBar(
                    controller: searchCtrl,
                    hintText: 'Поиск по ФИО, Л/С, адресу...',
                    onChanged: (q) {
                      ss(() => filtered = accounts
                          .where((a) =>
                              '${a['fio']} ${a['account_number']} ${a['address']}'
                                  .toLowerCase()
                                  .contains(q.toLowerCase()))
                          .toList());
                    },
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: ListView(
                      children: filtered
                          .map((a) => ListTile(
                                dense: true,
                                title: Text(
                                    '${a['fio'] ?? ''} (ЛС: ${a['account_number'] ?? ''})',
                                    style: const TextStyle(fontSize: 13.5)),
                                subtitle: Text(a['address'] ?? '',
                                    style: const TextStyle(fontSize: 11.5)),
                                onTap: () {
                                  onPick(a['id'] as int,
                                      '${a['fio']} (ЛС: ${a['account_number']})');
                                  Navigator.pop(dlg);
                                },
                              ))
                          .toList(),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(dlg),
                  child: const Text('Закрыть')),
            ],
          ),
        ),
      );
    } catch (_) {}
  }

  Future<void> _delete(int id) async {
    final ok = await showIosConfirmDialog(
      context,
      title: 'Удалить показание?',
      message: 'Запись показания счётчика будет удалена безвозвратно.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!ok) return;
    try {
      final dio = ref.read(dioProvider);
      await dio.delete('/meter-readings/$id');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('Удалено'),
          backgroundColor: AppTheme.green(context),
        ));
      }
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('$e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }
}
