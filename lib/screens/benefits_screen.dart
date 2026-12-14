import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../utils/offline_write.dart';
import '../utils/realtime_list_patcher.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/controlled_dialog.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_billing_form.dart';
import '../widgets/live_conflict_guard.dart';

/// Экран управления льготами — аналог blgot, blgotn из FoxPro.
/// Позволяет просматривать, создавать, редактировать и удалять льготы абонентов.
class BenefitsScreen extends ConsumerStatefulWidget {
  const BenefitsScreen({super.key});

  @override
  ConsumerState<BenefitsScreen> createState() => _BenefitsScreenState();
}

class _BenefitsScreenState extends ConsumerState<BenefitsScreen>
    with RealtimeScreenMixin<BenefitsScreen> {
  List<Map<String, dynamic>> _benefits = [];
  List<Map<String, dynamic>> _categories = [];
  bool _isLoading = true;
  String? _error;
  String? _filterCategory;

  static const Map<String, IconData> categoryIcons = {
    'veteran': Icons.military_tech_rounded,
    'veteran_war': Icons.star_rounded,
    'disabled_1': Icons.accessible_rounded,
    'disabled_2': Icons.accessible_rounded,
    'disabled_3': Icons.accessible_rounded,
    'disabled_child': Icons.child_care_rounded,
    'large_family': Icons.family_restroom_rounded,
    'chernobyl': Icons.warning_amber_rounded,
    'repressed': Icons.gavel_rounded,
    'hero': Icons.emoji_events_rounded,
    'single_parent': Icons.person_rounded,
    'orphan': Icons.person_outline_rounded,
    'other': Icons.category_rounded,
  };

  @override
  void initState() {
    super.initState();
    _loadCategories();
    _load();
    subscribeRealtime(
      const {'benefit', 'account'},
      readsFromServer: true,
      onEvents: (events) {
        final onlyBenefits = events.isNotEmpty &&
            events.every((e) => e.entityType == 'benefit' && !e.isBulkReload);
        if (onlyBenefits) {
          var current = _benefits;
          var ok = true;
          for (final ev in events) {
            final patched = RealtimeListPatcher.applyMaps(
              current,
              ev,
              matchesFilter: _filterCategory == null
                  ? null
                  : (m) => m['category'] == _filterCategory,
            );
            if (patched == null) {
              ok = false;
              break;
            }
            current = patched;
          }
          if (ok && !_isLoading) {
            ++_loadVersion;
            setState(() => _benefits = current);
            return;
          }
        }
        _load(silent: true);
      },
    );
  }

  Future<void> _loadCategories() async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/benefits/categories');
      if (resp.statusCode == 200 && mounted) {
        setState(() =>
            _categories = (resp.data as List).cast<Map<String, dynamic>>());
      }
    } catch (_) {}
  }

  int _loadVersion = 0;
  Future<void> _load({bool silent = false}) async {
    final version = ++_loadVersion;
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{'limit': 500};
      if (_filterCategory != null) params['category'] = _filterCategory;
      final resp = await dio.get('/benefits/', queryParameters: params);
      if (!mounted || version != _loadVersion) return;
      if (resp.statusCode == 200) {
        setState(
            () => _benefits = (resp.data as List).cast<Map<String, dynamic>>());
      }
    } catch (e) {
      if (!mounted || version != _loadVersion) return;
      if (!silent || _benefits.isEmpty) setState(() => _error = '$e');
    }
    if (mounted && version == _loadVersion) setState(() => _isLoading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Льготы'),
        actions: [
          IosCircleIconButton(
            icon: Icons.add_rounded,
            tooltip: 'Добавить льготу',
            onPressed: () => _edit(null),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: Column(
            children: [
              if (_categories.isNotEmpty)
                SizedBox(
                  height: 52,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    children: [
                      _chip(null, 'Все', Icons.grid_view_rounded),
                      ..._categories.map((c) {
                        final code = c['code'] as String;
                        return _chip(code, c['label'] as String,
                            categoryIcons[code] ?? Icons.category_rounded);
                      }),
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

  Widget _chip(String? code, String label, IconData icon) {
    final cs = Theme.of(context).colorScheme;
    final selected = _filterCategory == code;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: FilterChip(
        selected: selected,
        showCheckmark: false,
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 15,
                color: selected ? Colors.white : AppTheme.systemMint),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? Colors.white : cs.onSurface.withAlpha(200),
              ),
            ),
          ],
        ),
        selectedColor: AppTheme.systemMint,
        backgroundColor: AppTheme.subtleFill(context),
        side: BorderSide(
          color:
              selected ? AppTheme.systemMint : AppTheme.glassBorder(context),
          width: 0.75,
        ),
        onSelected: (_) {
          setState(() => _filterCategory = selected ? null : code);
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
    if (_benefits.isEmpty) {
      return IosEmptyState(
        icon: Icons.card_giftcard_rounded,
        iconColor: AppTheme.systemMint,
        title: 'Нет льгот',
        subtitle: 'Добавьте льготу для абонента и укажите размер скидки',
        action: FilledButton.icon(
          onPressed: () => _edit(null),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Добавить'),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        itemCount: _benefits.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) => _card(context, _benefits[i]),
      ),
    );
  }

  Widget _card(BuildContext context, Map<String, dynamic> b) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final cat = b['category'] as String? ?? '';
    final catLabel = b['category_label'] ?? cat;
    final pct = (b['discount_percent'] as num?)?.toDouble() ?? 0;
    final isActive = b['is_active'] == true;
    final icon = categoryIcons[cat] ?? Icons.category_rounded;

    return Opacity(
      opacity: isActive ? 1.0 : 0.65,
      child: IosGlassCard(
        onTap: () => _edit(b),
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
        child: Row(
          children: [
            IosSquircleIcon(
              icon: icon,
              color: isActive ? AppTheme.systemMint : Colors.blueGrey,
              size: 38,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    catLabel,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14.5,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${b['fio'] ?? ''} · ЛС: ${b['account_number'] ?? ''}',
                    style: TextStyle(
                        fontSize: 12.5, color: cs.onSurface.withAlpha(145)),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      IosStatusPill(
                        label: '${pct.toStringAsFixed(0)}%',
                        color: AppTheme.systemMint,
                      ),
                      Text(
                        'с ${b['effective_from'] ?? '?'}${b['effective_to'] != null ? ' по ${b['effective_to']}' : ''}',
                        style: TextStyle(
                            fontSize: 11.5, color: cs.onSurface.withAlpha(135)),
                      ),
                      if (!isActive)
                        IosStatusPill(label: 'Неактивна', color: red),
                    ],
                  ),
                ],
              ),
            ),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz_rounded,
                  color: cs.onSurface.withAlpha(150)),
              onSelected: (v) {
                if (v == 'edit') _edit(b);
                if (v == 'delete') _delete(b['id'] as int);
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
      ),
    );
  }

  Future<void> _edit(Map<String, dynamic>? existing) async {
    final isNew = existing == null;
    String category = (existing?['category'] as String?) ?? 'veteran';
    final pctCtrl =
        TextEditingController(text: existing?['discount_percent']?.toString() ?? '50');
    final countCtrl = TextEditingController(
        text: existing?['beneficiaries_count']?.toString() ?? '1');
    final docNumCtrl =
        TextEditingController(text: existing?['document_number'] ?? '');
    final fromCtrl = TextEditingController(
        text: existing?['effective_from'] ??
            DateTime.now().toIso8601String().substring(0, 10));
    final toCtrl = TextEditingController(text: existing?['effective_to'] ?? '');
    final noteCtrl = TextEditingController(text: existing?['note'] ?? '');
    int? accountId = existing?['account_id'] as int?;
    String accountLabel = existing != null
        ? '${existing['fio'] ?? ''} (ЛС: ${existing['account_number'] ?? ''})'
        : 'Выберите ЛС';
    String? normFormula;
    bool calculatingNorms = false;

    bool saving = false;
    Future<void> save(BuildContext ctx, LiveConflictController guard) async {
      if (isNew && accountId == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: const Text('Выберите лицевой счёт'),
            backgroundColor: AppTheme.red(context),
          ));
        }
        return;
      }

      final body = <String, dynamic>{
        'category': category,
        'discount_percent': double.tryParse(pctCtrl.text) ?? 50,
        'beneficiaries_count': int.tryParse(countCtrl.text) ?? 1,
        'document_number': docNumCtrl.text.isEmpty ? null : docNumCtrl.text,
        'effective_from': fromCtrl.text,
        'note': noteCtrl.text.isEmpty ? null : noteCtrl.text,
      };
      if (!isNew || toCtrl.text.isNotEmpty) {
        body['effective_to'] = toCtrl.text.isEmpty ? null : toCtrl.text;
      }
      if (isNew) body['account_id'] = accountId;

      try {
        final dio = ref.read(dioProvider);
        if (isNew) {
          await dio.post('/benefits/', data: body);
        } else {
          await dio.put('/benefits/${existing['id']}', data: body,
            options: offlineWriteOptions(ifUnmodifiedSince: guard.baseVersion));
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(isNew ? 'Льгота создана' : 'Обновлено'),
            backgroundColor: AppTheme.green(context),
          ));
        }
        if (ctx.mounted) Navigator.pop(ctx, true);
        if (mounted) _load();
      } catch (e) {
        if (ctx.mounted && guard.handleHttpConflict(e)) return;
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('$e'),
            backgroundColor: AppTheme.red(context),
          ));
        }
      }
    }

    await showControlledDialog<bool>(
      controllers: [pctCtrl, countCtrl, docNumCtrl, fromCtrl, toCtrl, noteCtrl],
      context: context,
      builder: (ctx) => LiveBillingForm(
        entity: 'benefit',
        path: 'benefits',
        record: existing,
        fields: {'discount_percent': pctCtrl, 'beneficiaries_count': countCtrl, 'document_number': docNumCtrl, 'effective_from': fromCtrl, 'effective_to': toCtrl, 'note': noteCtrl},
        selection: () => {'category': category},
        applySelection: (values) {
          if (values['category'] != null) category = values['category'];
        },
        builder: (ctx, ss, guard) => AlertDialog(
          title: Text(isNew ? 'Новая льгота' : 'Редактирование льготы'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (guard.hasWarning) LiveConflictBanner(controller: guard),
                  if (isNew) ...[
                    InkWell(
                      borderRadius:
                          BorderRadius.circular(AppTheme.fieldCornerRadius),
                      onTap: () => _pickAccount(
                        ctx,
                        (id, label) => ss(() {
                          accountId = id;
                          accountLabel = label;
                          normFormula = null;
                        }),
                      ),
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
                  ],
                  DropdownButtonFormField<String>(
                    initialValue: category,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Категория',
                      isDense: true,
                      prefixIcon: Icon(Icons.category_rounded, size: 19),
                    ),
                    items: _categories
                        .map((c) => DropdownMenuItem(
                              value: c['code'] as String,
                              child: Text(c['label'] as String,
                                  style: const TextStyle(fontSize: 14)),
                            ))
                        .toList(),
                    onChanged: (v) => ss(() {
                      category = v!;
                      normFormula = null;
                    }),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: (accountId == null || calculatingNorms)
                          ? null
                          : () async {
                              ss(() => calculatingNorms = true);
                              try {
                                final dio = ref.read(dioProvider);
                                final resp = await dio.post(
                                  '/benefits/calculate-by-norms',
                                  queryParameters: {
                                    'account_id': accountId,
                                    'category': category,
                                  },
                                );
                                if (!ctx.mounted) return;
                                final data = resp.data as Map<String, dynamic>;
                                final discount = data['discount_percent'];
                                if (discount != null) {
                                  pctCtrl.text = discount.toString();
                                }
                                ss(() {
                                  normFormula = data['formula']?.toString();
                                  calculatingNorms = false;
                                });
                              } catch (e) {
                                if (!ctx.mounted) return;
                                ss(() => calculatingNorms = false);
                                ScaffoldMessenger.of(ctx).showSnackBar(
                                  SnackBar(
                                    content: Text('Ошибка расчёта: $e'),
                                    backgroundColor: AppTheme.red(ctx),
                                  ),
                                );
                              }
                            },
                      icon: calculatingNorms
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.calculate_outlined, size: 18),
                      label: const Text('Рассчитать по соц. нормам'),
                    ),
                  ),
                  if (normFormula != null && normFormula!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    IosGlassCard(
                      tintColor: AppTheme.systemMint,
                      padding: const EdgeInsets.all(10),
                      child: SizedBox(
                        width: double.infinity,
                        child: Text(normFormula!,
                            style: const TextStyle(fontSize: 12)),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: pctCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Процент льготы (%)',
                      isDense: true,
                      prefixIcon: Icon(Icons.percent_rounded, size: 19),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: countCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Кол-во льготников',
                      isDense: true,
                      prefixIcon: Icon(Icons.people_rounded, size: 19),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: docNumCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Номер документа',
                      isDense: true,
                      prefixIcon: Icon(Icons.description_outlined, size: 19),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: fromCtrl,
                        readOnly: true,
                        onTap: () async {
                          final d = await showDatePicker(
                            context: ctx,
                            initialDate:
                                DateTime.tryParse(fromCtrl.text) ?? DateTime.now(),
                            firstDate: DateTime(2000),
                            lastDate: DateTime(2100),
                          );
                          if (ctx.mounted && d != null) {
                            fromCtrl.text = d.toIso8601String().substring(0, 10);
                          }
                        },
                        decoration:
                            const InputDecoration(labelText: 'С', isDense: true),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: toCtrl,
                        readOnly: true,
                        onTap: () async {
                          final d = await showDatePicker(
                            context: ctx,
                            initialDate:
                                DateTime.tryParse(toCtrl.text) ?? DateTime.now(),
                            firstDate: DateTime(2000),
                            lastDate: DateTime(2100),
                          );
                          if (ctx.mounted && d != null) {
                            toCtrl.text = d.toIso8601String().substring(0, 10);
                          }
                        },
                        decoration: InputDecoration(
                          labelText: 'По',
                          isDense: true,
                          hintText: 'Бессрочно',
                          suffixIcon: toCtrl.text.isNotEmpty
                              ? IconButton(
                                  icon:
                                      const Icon(Icons.clear_rounded, size: 16),
                                  onPressed: () => ss(() => toCtrl.clear()),
                                )
                              : null,
                        ),
                      ),
                    ),
                  ]),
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
                onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton(
              onPressed: !guard.canSave || guard.hasConflict || saving ? null : () async {
                ss(() => saving = true);
                try {
                  await save(ctx, guard);
                } finally {
                  if (ctx.mounted) ss(() => saving = false);
                }
              },
              child: Text(isNew ? 'Создать' : 'Сохранить'),
            ),
          ],
        ),
      ),
    );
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
      await showControlledDialog(
        controllers: [searchCtrl],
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
      title: 'Удалить льготу?',
      message: 'Запись о льготе будет удалена безвозвратно.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!ok || !mounted) return;
    try {
      final dio = ref.read(dioProvider);
      await dio.delete('/benefits/$id');
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Удалено')));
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
