import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';

/// Экран управления жильцами — список, создание, редактирование, блокировка
class ResidentsManagementScreen extends ConsumerStatefulWidget {
  const ResidentsManagementScreen({super.key});

  @override
  ConsumerState<ResidentsManagementScreen> createState() => _ResidentsManagementScreenState();
}

class _ResidentsManagementScreenState extends ConsumerState<ResidentsManagementScreen> {
  List<Map<String, dynamic>> _residents = [];
  bool _isLoading = true;
  String? _error;
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  String _statusFilter = 'all'; // all, ACTIVE, BLOCKED

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() { _isLoading = true; _error = null; });
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{'limit': 500};
      if (_searchCtrl.text.trim().isNotEmpty) params['search'] = _searchCtrl.text.trim();
      if (_statusFilter != 'all') params['status'] = _statusFilter;

      final resp = await dio.get('/residents', queryParameters: params);
      if (resp.statusCode == 200) {
        setState(() => _residents = (resp.data as List).cast<Map<String, dynamic>>());
      }
    } catch (e) {
      setState(() => _error = '$e');
    }
    setState(() => _isLoading = false);
  }

  void _onSearchChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Управление жильцами'),
        actions: [
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _load,
          ),
          const SizedBox(width: 12),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editResident(null),
        icon: const Icon(Icons.person_add),
        label: const Text('Добавить'),
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: Column(
            children: [
              // Поиск
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: IosSearchBar(
                  controller: _searchCtrl,
                  hintText: 'Поиск по ФИО, логину, адресу, Л/С...',
                  onChanged: (_) {
                    setState(() {});
                    _onSearchChanged();
                  },
                  onClear: _load,
                ),
              ),
              // Фильтры
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: IosSegmentedControl<String>(
                        segments: const {
                          'all': 'Все',
                          'ACTIVE': 'Активные',
                          'BLOCKED': 'Блок.',
                        },
                        selected: _statusFilter,
                        onChanged: (v) {
                          setState(() => _statusFilter = v);
                          _load();
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    IosStatusPill(
                      label: '${_residents.length} чел.',
                      color: AppTheme.accent(context),
                    ),
                  ],
                ),
              ),
              // Список
              Expanded(
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? IosEmptyState(
                            icon: Icons.error_outline_rounded,
                            iconColor: AppTheme.red(context),
                            title: 'Ошибка загрузки',
                            subtitle: _error!,
                            action: FilledButton.icon(
                              onPressed: _load,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Повторить'),
                            ),
                          )
                        : _residents.isEmpty
                            ? IosEmptyState(
                                icon: Icons.people_outline_rounded,
                                iconColor: AppTheme.accent(context),
                                title: 'Нет жильцов',
                                subtitle: _searchCtrl.text.isNotEmpty
                                    ? 'Попробуйте изменить поисковый запрос'
                                    : 'Нажмите «Добавить», чтобы создать учётную запись жильца',
                              )
                            : RefreshIndicator(
                                onRefresh: _load,
                                child: ListView.builder(
                                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 92),
                                  itemCount: _residents.length,
                                  itemBuilder: (ctx, i) => _buildCard(_residents[i]),
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCard(Map<String, dynamic> r) {
    final cs = Theme.of(context).colorScheme;
    final fullName = r['full_name'] ?? r['username'] ?? '';
    final isBlocked = r['is_blocked'] == true;
    final isActive = r['is_active'] == true;
    final address = r['address'] ?? '';
    final apartment = r['apartment'] ?? '';
    final phone = r['phone_number'] ?? '';
    final account = r['account_number'] ?? '';
    final email = r['email'] ?? '';

    String subtitle = '';
    if (address.isNotEmpty || apartment.isNotEmpty) {
      subtitle = [address, if (apartment.isNotEmpty) 'кв. $apartment'].join(', ');
    }
    if (account.isNotEmpty) subtitle += subtitle.isNotEmpty ? ' | Л/С: $account' : 'Л/С: $account';

    final statusColor = isBlocked
        ? AppTheme.red(context)
        : !isActive
            ? cs.onSurface.withAlpha(110)
            : AppTheme.green(context);

    return IosGlassCard(
      margin: const EdgeInsets.symmetric(vertical: 4),
      tintColor: isBlocked ? AppTheme.red(context) : null,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        leading: IosSquircleIcon(
          icon: isBlocked ? Icons.block_rounded : Icons.person_rounded,
          color: statusColor,
          size: 38,
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                fullName,
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (isBlocked) ...[
              const SizedBox(width: 8),
              IosStatusPill(
                label: 'Заблокирован',
                color: AppTheme.red(context),
              ),
            ],
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (subtitle.isNotEmpty)
              Text(
                subtitle,
                style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(145)),
                overflow: TextOverflow.ellipsis,
              ),
            if (phone.isNotEmpty) Text('📱 $phone', style: const TextStyle(fontSize: 11.5)),
            if (email.isNotEmpty) Text('✉️ $email', style: const TextStyle(fontSize: 11.5)),
            if (r['promise_to_pay'] == true)
              Text(
                '🤝 Обещание оплатить${r['promise_date'] != null ? ' до ${r['promise_date']}' : ''}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppTheme.orange(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
        trailing: PopupMenuButton<String>(
          onSelected: (v) => _onAction(v, r),
          itemBuilder: (menuCtx) => [
            const PopupMenuItem(value: 'edit', child: ListTile(dense: true, leading: Icon(Icons.edit_rounded), title: Text('Редактировать'))),
            if (!isBlocked)
              PopupMenuItem(value: 'block', child: ListTile(dense: true, leading: Icon(Icons.block_rounded, color: AppTheme.red(menuCtx)), title: const Text('Заблокировать')))
            else
              PopupMenuItem(value: 'unblock', child: ListTile(dense: true, leading: Icon(Icons.check_circle_rounded, color: AppTheme.green(menuCtx)), title: const Text('Разблокировать'))),
            const PopupMenuItem(value: 'password', child: ListTile(dense: true, leading: Icon(Icons.lock_reset_rounded), title: Text('Сменить пароль'))),
            PopupMenuItem(value: 'delete', child: ListTile(dense: true, leading: Icon(Icons.delete_rounded, color: AppTheme.red(menuCtx)), title: Text('Удалить', style: TextStyle(color: AppTheme.red(menuCtx))))),
          ],
        ),
        onTap: () => _editResident(r),
      ),
    );
  }

  void _onAction(String action, Map<String, dynamic> r) {
    final id = r['id'];
    switch (action) {
      case 'edit': _editResident(r); break;
      case 'block': _blockResident(id, true); break;
      case 'unblock': _blockResident(id, false); break;
      case 'password': _changePassword(id); break;
      case 'delete': _deleteResident(id, r['full_name'] ?? r['username']); break;
    }
  }

  Future<void> _editResident(Map<String, dynamic>? existing) async {
    final isNew = existing == null;
    final usernameCtrl = TextEditingController(text: existing?['username'] ?? '');
    final emailCtrl = TextEditingController(text: existing?['email'] ?? '');
    final passwordCtrl = TextEditingController();
    final lastNameCtrl = TextEditingController(text: existing?['last_name'] ?? '');
    final firstNameCtrl = TextEditingController(text: existing?['first_name'] ?? '');
    final middleNameCtrl = TextEditingController(text: existing?['middle_name'] ?? '');
    final phoneCtrl = TextEditingController(text: existing?['phone_number'] ?? '');
    final addressCtrl = TextEditingController(text: existing?['address'] ?? '');
    final apartmentCtrl = TextEditingController(text: existing?['apartment'] ?? '');
    final accountCtrl = TextEditingController(text: existing?['account_number'] ?? '');
    final notesCtrl = TextEditingController(text: existing?['notes'] ?? '');

    final result = await showDialog<Map<String, dynamic>?>(
      context: context,
      builder: (ctx) => _ResidentEditDialog(
        isNew: isNew,
        usernameCtrl: usernameCtrl,
        emailCtrl: emailCtrl,
        passwordCtrl: passwordCtrl,
        lastNameCtrl: lastNameCtrl,
        firstNameCtrl: firstNameCtrl,
        middleNameCtrl: middleNameCtrl,
        phoneCtrl: phoneCtrl,
        addressCtrl: addressCtrl,
        apartmentCtrl: apartmentCtrl,
        accountCtrl: accountCtrl,
        notesCtrl: notesCtrl,
        dio: ref.read(dioProvider),
        initialPromiseToPay: existing?['promise_to_pay'] == true,
        initialPromiseDate: existing?['promise_date']?.toString(),
      ),
    );

    if (result == null) return;

    try {
      final dio = ref.read(dioProvider);
      final promiseData = {
        'promise_to_pay': result['promise_to_pay'] ?? false,
        if (result['promise_date'] != null) 'promise_date': result['promise_date'],
      };
      if (isNew) {
        await dio.post('/residents', data: {
          'username': usernameCtrl.text,
          'email': emailCtrl.text,
          'password': passwordCtrl.text,
          'last_name': lastNameCtrl.text,
          'first_name': firstNameCtrl.text,
          'middle_name': middleNameCtrl.text,
          'phone_number': phoneCtrl.text,
          'address': addressCtrl.text,
          'apartment': apartmentCtrl.text,
          'account_number': accountCtrl.text,
          'notes': notesCtrl.text,
          ...promiseData,
        });
      } else {
        await dio.put('/residents/${existing['id']}', data: {
          'last_name': lastNameCtrl.text,
          'first_name': firstNameCtrl.text,
          'middle_name': middleNameCtrl.text,
          'phone_number': phoneCtrl.text,
          'address': addressCtrl.text,
          'apartment': apartmentCtrl.text,
          'account_number': accountCtrl.text,
          'notes': notesCtrl.text,
          ...promiseData,
        });
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('✅ Сохранено'),
          backgroundColor: AppTheme.green(context),
        ));
      }
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('❌ Ошибка: $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }


  Future<void> _blockResident(int id, bool block) async {
    try {
      final dio = ref.read(dioProvider);
      await dio.post('/residents/$id/${block ? "block" : "unblock"}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(block ? '🚫 Заблокирован' : '✅ Разблокирован'),
          backgroundColor: block ? AppTheme.red(context) : AppTheme.green(context),
        ));
      }
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('❌ $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Future<void> _changePassword(int id) async {
    final ctrl = TextEditingController();
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Сменить пароль'),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Новый пароль'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сменить')),
        ],
      ),
    );
    if (result != true || ctrl.text.isEmpty) return;

    try {
      final dio = ref.read(dioProvider);
      await dio.post('/residents/$id/change-password', data: {'new_password': ctrl.text});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('✅ Пароль изменён'),
          backgroundColor: AppTheme.green(context),
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('❌ $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Future<void> _deleteResident(int id, String name) async {
    final ok = await showIosConfirmDialog(
      context,
      title: '🗑 Удалить жильца?',
      message: 'Удалить «$name»? Это действие нельзя отменить.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!ok) return;

    try {
      final dio = ref.read(dioProvider);
      await dio.delete('/residents/$id');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('🗑 Жилец удалён')));
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('❌ $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }
}

/// Диалог редактирования жильца с выбором дома/квартиры из списка
class _ResidentEditDialog extends StatefulWidget {
  final bool isNew;
  final TextEditingController usernameCtrl, emailCtrl, passwordCtrl;
  final TextEditingController lastNameCtrl, firstNameCtrl, middleNameCtrl;
  final TextEditingController phoneCtrl, addressCtrl, apartmentCtrl;
  final TextEditingController accountCtrl, notesCtrl;
  final dynamic dio;
  final bool initialPromiseToPay;
  final String? initialPromiseDate;

  const _ResidentEditDialog({
    required this.isNew,
    required this.usernameCtrl, required this.emailCtrl, required this.passwordCtrl,
    required this.lastNameCtrl, required this.firstNameCtrl, required this.middleNameCtrl,
    required this.phoneCtrl, required this.addressCtrl, required this.apartmentCtrl,
    required this.accountCtrl, required this.notesCtrl,
    required this.dio,
    this.initialPromiseToPay = false,
    this.initialPromiseDate,
  });

  @override
  State<_ResidentEditDialog> createState() => _ResidentEditDialogState();
}

class _ResidentEditDialogState extends State<_ResidentEditDialog> {
  List<Map<String, dynamic>> _locations = [];
  List<String> _apartments = [];
  Map<String, String> _aptAccountMap = {}; // кв → лицевой счёт
  int? _selectedLocationId;
  String? _selectedApartment;
  bool _loadingLocations = true;
  bool _loadingApartments = false;
  bool _manualAddress = false;
  late bool _promiseToPay;
  DateTime? _promiseDate;

  @override
  void initState() {
    super.initState();
    _promiseToPay = widget.initialPromiseToPay;
    if (widget.initialPromiseDate != null) {
      _promiseDate = DateTime.tryParse(widget.initialPromiseDate!);
    }
    _loadLocations();
  }

  Future<void> _loadLocations() async {
    try {
      final resp = await widget.dio.get('/payment-documents/locations');
      if (resp.statusCode == 200) {
        _locations = (resp.data as List).cast<Map<String, dynamic>>();

        // Если есть текущий адрес — пробуем найти совпадение
        final currentAddr = widget.addressCtrl.text;
        if (currentAddr.isNotEmpty) {
          for (final loc in _locations) {
            final name = (loc['name'] ?? '').toString();
            if (currentAddr.contains(name) || name.contains(currentAddr)) {
              _selectedLocationId = loc['id'];
              await _loadApartments(loc['id']);
              // Пробуем найти квартиру
              final currentApt = widget.apartmentCtrl.text;
              if (currentApt.isNotEmpty && _apartments.contains(currentApt)) {
                _selectedApartment = currentApt;
              }
              break;
            }
          }
        }
      }
    } catch (_) {}
    if (mounted) setState(() => _loadingLocations = false);
  }

  Future<void> _loadApartments(int locationId) async {
    setState(() { _loadingApartments = true; _apartments = []; _aptAccountMap = {}; _selectedApartment = null; });
    try {
      final resp = await widget.dio.get('/payment-documents/', queryParameters: {
        'location_id': locationId,
        'limit': 1000,
        'sort_by': 'apartment',
        'sort_order': 'asc',
      });
      if (resp.statusCode == 200) {
        final docs = resp.data['items'] as List? ?? resp.data as List? ?? [];
        final aptSet = <String>{};
        final aptAccMap = <String, String>{};
        for (final d in docs) {
          final addr = (d['address'] ?? '').toString();
          final accNum = (d['account_number'] ?? '').toString();
          // Извлечь квартиру из адреса "ул. X, д. Y, кв. Z"
          final match = RegExp(r'кв\.\s*(\S+)').firstMatch(addr);
          if (match != null) {
            final apt = match.group(1)!;
            aptSet.add(apt);
            if (accNum.isNotEmpty) aptAccMap[apt] = accNum;
          }
        }
        _apartments = aptSet.toList()
          ..sort((a, b) {
            final na = int.tryParse(a) ?? 0;
            final nb = int.tryParse(b) ?? 0;
            if (na != 0 && nb != 0) return na.compareTo(nb);
            return a.compareTo(b);
          });
        _aptAccountMap = aptAccMap;
      }
    } catch (_) {}
    if (mounted) setState(() => _loadingApartments = false);
  }

  Widget _field(TextEditingController ctrl, String label, IconData icon, {bool obscure = false, int maxLines = 1}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: ctrl,
        obscureText: obscure,
        maxLines: maxLines,
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon, size: 20),
          isDense: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.isNew ? '👤 Новый жилец' : '✏️ Редактирование'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.isNew) ...[
                _field(widget.usernameCtrl, 'Логин *', Icons.person),
                _field(widget.emailCtrl, 'Email *', Icons.email),
                _field(widget.passwordCtrl, 'Пароль *', Icons.lock, obscure: true),
                const Divider(),
              ],
              _field(widget.lastNameCtrl, 'Фамилия', Icons.badge),
              _field(widget.firstNameCtrl, 'Имя', Icons.badge_outlined),
              _field(widget.middleNameCtrl, 'Отчество', Icons.badge_outlined),
              const Divider(),
              _field(widget.phoneCtrl, 'Телефон', Icons.phone),

              // Адрес — выбор дома
              if (_manualAddress) ...[
                _field(widget.addressCtrl, 'Адрес (вручную)', Icons.home),
                _field(widget.apartmentCtrl, 'Квартира (вручную)', Icons.door_front_door),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    icon: const Icon(Icons.list, size: 16),
                    label: const Text('Выбрать из списка', style: TextStyle(fontSize: 12)),
                    onPressed: () => setState(() => _manualAddress = false),
                  ),
                ),
              ] else ...[
                // Выбор дома
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _loadingLocations
                      ? const LinearProgressIndicator()
                      : DropdownButtonFormField<int>(
                          initialValue: _selectedLocationId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Дом',
                            prefixIcon: Icon(Icons.home_rounded, size: 20),
                            isDense: true,
                          ),
                          items: _locations.map((loc) => DropdownMenuItem<int>(
                            value: loc['id'] as int,
                            child: Text(loc['name']?.toString() ?? '', overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                          )).toList(),
                          onChanged: (v) {
                            if (v == null) return;
                            _selectedLocationId = v;
                            final name = _locations.firstWhere((l) => l['id'] == v)['name']?.toString() ?? '';
                            widget.addressCtrl.text = name;
                            _loadApartments(v);
                          },
                        ),
                ),
                // Выбор квартиры
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _loadingApartments
                      ? const LinearProgressIndicator()
                      : _apartments.isEmpty
                          ? _field(widget.apartmentCtrl, 'Квартира', Icons.door_front_door)
                          : DropdownButtonFormField<String>(
                              initialValue: _selectedApartment,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Квартира',
                                prefixIcon: Icon(Icons.door_front_door_rounded, size: 20),
                                isDense: true,
                              ),
                              items: _apartments.map((apt) => DropdownMenuItem<String>(
                                value: apt,
                                child: Text('кв. $apt', style: const TextStyle(fontSize: 13)),
                              )).toList(),
                              onChanged: (v) {
                                if (v == null) return;
                                setState(() => _selectedApartment = v);
                                widget.apartmentCtrl.text = v;
                                // Автозаполнение лицевого счёта
                                final acc = _aptAccountMap[v];
                                if (acc != null && acc.isNotEmpty) {
                                  widget.accountCtrl.text = acc;
                                }
                              },
                            ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    icon: const Icon(Icons.edit, size: 16),
                    label: const Text('Ввести вручную', style: TextStyle(fontSize: 12)),
                    onPressed: () => setState(() => _manualAddress = true),
                  ),
                ),
              ],

              _field(widget.accountCtrl, 'Лицевой счёт', Icons.receipt),
              const Divider(),
              // Обещание оплатить
              SwitchListTile.adaptive(
                title: const Text('Обещание оплатить', style: TextStyle(fontSize: 14)),
                value: _promiseToPay,
                dense: true,
                contentPadding: EdgeInsets.zero,
                onChanged: (v) => setState(() => _promiseToPay = v),
              ),
              if (_promiseToPay)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _promiseDate ?? DateTime.now().add(const Duration(days: 7)),
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (picked != null) setState(() => _promiseDate = picked);
                    },
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'До какого числа',
                        prefixIcon: Icon(Icons.calendar_today_rounded, size: 19),
                        isDense: true,
                      ),
                      child: Text(
                        _promiseDate != null
                            ? '${_promiseDate!.day.toString().padLeft(2, '0')}.${_promiseDate!.month.toString().padLeft(2, '0')}.${_promiseDate!.year}'
                            : 'Выберите дату',
                        style: TextStyle(
                          fontSize: 14,
                          color: _promiseDate != null
                              ? null
                              : Theme.of(context).colorScheme.onSurface.withAlpha(120),
                        ),
                      ),
                    ),
                  ),
                ),
              const Divider(),
              _field(widget.notesCtrl, 'Заметки', Icons.note, maxLines: 2),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
        FilledButton(
          onPressed: () => Navigator.pop(context, {
            'promise_to_pay': _promiseToPay,
            'promise_date': _promiseDate != null
                ? '${_promiseDate!.year}-${_promiseDate!.month.toString().padLeft(2, '0')}-${_promiseDate!.day.toString().padLeft(2, '0')}'
                : null,
          }),
          child: Text(widget.isNew ? 'Создать' : 'Сохранить'),
        ),
      ],
    );
  }
}
