import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';

/// Экран управления реквизитами организаций
class OrgRequisitesScreen extends ConsumerStatefulWidget {
  const OrgRequisitesScreen({super.key});

  @override
  ConsumerState<OrgRequisitesScreen> createState() =>
      _OrgRequisitesScreenState();
}

class _OrgRequisitesScreenState extends ConsumerState<OrgRequisitesScreen> {
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/org-requisites/');
      if (resp.statusCode == 200) {
        setState(() => _items = (resp.data as List).cast<Map<String, dynamic>>());
      }
    } catch (_) {}
    setState(() => _isLoading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Реквизиты организаций'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IosCircleIconButton(
              icon: Icons.add_rounded,
              tooltip: 'Добавить реквизиты',
              onPressed: () => _editRequisites(null),
            ),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? IosEmptyState(
                  icon: Icons.account_balance_rounded,
                  iconColor: AppTheme.accent(context),
                  title: 'Нет реквизитов',
                  subtitle: 'Добавьте банковские реквизиты организации для формирования квитанций',
                  action: FilledButton.icon(
                    onPressed: () => _editRequisites(null),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Добавить'),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 820),
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                        itemCount: _items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (ctx, i) => _buildCard(ctx, _items[i]),
                      ),
                    ),
                  ),
                ),
    );
  }

  Widget _buildCard(BuildContext context, Map<String, dynamic> item) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);
    final isDefault = item['is_default'] == 1;
    final details = [
      if (item['bik'] != null && item['bik'] != '') 'БИК: ${item['bik']}',
      if (item['account_number'] != null && item['account_number'] != '')
        'Р/с: ${item['account_number']}',
    ].join(' · ');

    return IosGlassCard(
      tintColor: isDefault ? green : null,
      onTap: () => _editRequisites(item),
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: isDefault ? Icons.star_rounded : Icons.business_rounded,
            color: isDefault ? green : accent,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        item['org_name'] ?? '',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    if (isDefault) ...[
                      const SizedBox(width: 8),
                      IosStatusPill(label: 'По умолчанию', color: green),
                    ],
                  ],
                ),
                if (details.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    details,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: cs.onSurface.withAlpha(140),
                    ),
                  ),
                ],
              ],
            ),
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_horiz_rounded, color: cs.onSurface.withAlpha(150)),
            onSelected: (v) {
              if (v == 'edit') _editRequisites(item);
              if (v == 'default') _setDefault(item['id']);
              if (v == 'delete') _delete(item['id']);
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'edit',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.edit_rounded),
                  title: Text('Редактировать'),
                ),
              ),
              if (!isDefault)
                PopupMenuItem(
                  value: 'default',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.star_rounded, color: green),
                    title: const Text('По умолчанию'),
                  ),
                ),
              PopupMenuItem(
                value: 'delete',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.delete_outline_rounded, color: AppTheme.red(context)),
                  title: const Text('Удалить'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _editRequisites(Map<String, dynamic>? existing) async {
    final isNew = existing == null;
    final orgCtrl = TextEditingController(text: existing?['org_name'] ?? '');
    final bikCtrl = TextEditingController(text: existing?['bik'] ?? '');
    final accCtrl = TextEditingController(text: existing?['account_number'] ?? '');
    final innCtrl = TextEditingController(text: existing?['inn'] ?? '');
    final ogrnCtrl = TextEditingController(text: existing?['ogrn'] ?? '');
    final kppCtrl = TextEditingController(text: existing?['kpp'] ?? '');
    final bankCtrl = TextEditingController(text: existing?['bank_name'] ?? '');
    final corrCtrl = TextEditingController(text: existing?['corr_account'] ?? '');
    final dirTitleCtrl = TextEditingController(
        text: existing?['director_title'] ?? 'Генеральный директор');
    final dirNameCtrl = TextEditingController(text: existing?['director_name'] ?? '');
    final cityCtrl = TextEditingController(text: existing?['city'] ?? 'г. Махачкала');
    final phoneCtrl = TextEditingController(text: existing?['phone'] ?? '');
    final addrCtrl = TextEditingController(text: existing?['address'] ?? '');

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.dialogCornerRadius),
        ),
        title: Text(isNew ? 'Новые реквизиты' : 'Редактирование реквизитов'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _field(orgCtrl, 'Название организации *', Icons.business_rounded),
                _field(bikCtrl, 'БИК', Icons.numbers_rounded),
                _field(accCtrl, 'Расчётный счёт', Icons.account_balance_rounded),
                _field(innCtrl, 'ИНН', Icons.badge_rounded),
                _field(ogrnCtrl, 'ОГРН', Icons.verified_rounded),
                _field(kppCtrl, 'КПП', Icons.badge_outlined),
                _field(bankCtrl, 'Название банка', Icons.account_balance_wallet_rounded),
                _field(corrCtrl, 'Корр. счёт', Icons.swap_horiz_rounded),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Divider(color: AppTheme.glassBorder(ctx)),
                ),
                _field(dirTitleCtrl, 'Должность руководителя', Icons.work_outline_rounded),
                _field(dirNameCtrl, 'ФИО руководителя', Icons.person_outline_rounded),
                _field(cityCtrl, 'Город', Icons.location_city_rounded),
                _field(phoneCtrl, 'Телефон', Icons.phone_outlined),
                _field(addrCtrl, 'Юр. адрес', Icons.home_outlined),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(isNew ? 'Создать' : 'Сохранить'),
          ),
        ],
      ),
    );

    if (result != true) return;

    final body = {
      'org_name': orgCtrl.text,
      'bik': bikCtrl.text,
      'account_number': accCtrl.text,
      'inn': innCtrl.text,
      'ogrn': ogrnCtrl.text,
      'kpp': kppCtrl.text,
      'bank_name': bankCtrl.text,
      'corr_account': corrCtrl.text,
      'director_title': dirTitleCtrl.text,
      'director_name': dirNameCtrl.text,
      'city': cityCtrl.text,
      'phone': phoneCtrl.text,
      'address': addrCtrl.text,
    };

    try {
      final dio = ref.read(dioProvider);
      if (isNew) {
        await dio.post('/org-requisites/', data: body);
      } else {
        await dio.put('/org-requisites/${existing['id']}', data: body);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Сохранено'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    }
  }

  Widget _field(TextEditingController ctrl, String label, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: ctrl,
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon, size: 19),
          isDense: true,
        ),
      ),
    );
  }

  Future<void> _setDefault(int id) async {
    try {
      final dio = ref.read(dioProvider);
      await dio.put('/org-requisites/$id', data: {'is_default': 1});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Установлено по умолчанию'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    }
  }

  Future<void> _delete(int id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.dialogCornerRadius),
        ),
        title: const Text('Удалить реквизиты?'),
        content: const Text('Реквизиты будут удалены безвозвратно.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    try {
      final dio = ref.read(dioProvider);
      await dio.delete('/org-requisites/$id');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Удалено'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    }
  }
}
