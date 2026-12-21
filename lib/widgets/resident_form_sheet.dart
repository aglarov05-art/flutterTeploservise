import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/base_api_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import '../utils/ru_phone_formatter.dart';
import 'create_user_sheet.dart';
import 'ios_ui.dart';
import 'live_conflict_guard.dart';
import '../utils/directory_search.dart';
import '../widgets/document_house_options.dart';

/// Открывает форму создания или редактирования жильца в едином iOS 27.2.1 стиле
/// (полностью идентичном [CreateUserSheet] / [EditUserSheet]).
/// Возвращает данные сохранённого жильца или `null` при отмене.
Future<Map<String, dynamic>?> showResidentFormSheet(
  BuildContext context, {
  Map<String, dynamic>? existing,
}) {
  return showModalBottomSheet<Map<String, dynamic>?>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => ResidentFormSheet(existing: existing),
  );
}

class ResidentFormSheet extends ConsumerStatefulWidget {
  final Map<String, dynamic>? existing;

  const ResidentFormSheet({super.key, this.existing});

  bool get isNew => existing == null;

  @override
  ConsumerState<ResidentFormSheet> createState() => _ResidentFormSheetState();
}

class _ResidentFormSheetState extends ConsumerState<ResidentFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _usernameCtrl;
  late final TextEditingController _emailCtrl;
  final _passwordCtrl = TextEditingController();
  late final TextEditingController _lastNameCtrl;
  late final TextEditingController _firstNameCtrl;
  late final TextEditingController _middleNameCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _addressCtrl;
  late final TextEditingController _apartmentCtrl;
  late final TextEditingController _accountCtrl;
  late final TextEditingController _notesCtrl;

  List<Map<String, dynamic>> _locations = [];
  List<String> _apartments = [];
  Map<String, String> _aptAccountMap = {};
  int? _selectedLocationId;
  String? _selectedLocationName;
  String? _selectedApartment;
  bool _loadingLocations = true;
  bool _loadingApartments = false;
  bool _manualAddress = false;

  bool _obscurePassword = true;
  bool _isSaving = false;
  bool _submittedOnce = false;
  String? _errorMessage;

  late bool _promiseToPay;
  DateTime? _promiseDate;
  LiveConflictController? _conflictCtrl;
  bool _suppressDirty = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _usernameCtrl = TextEditingController(text: e?['username']?.toString() ?? '');
    _emailCtrl = TextEditingController(text: e?['email']?.toString() ?? '');
    _lastNameCtrl = TextEditingController(text: e?['last_name']?.toString() ?? '');
    _firstNameCtrl = TextEditingController(text: e?['first_name']?.toString() ?? '');
    _middleNameCtrl = TextEditingController(text: e?['middle_name']?.toString() ?? '');
    _phoneCtrl = TextEditingController(
      text: formatRuPhoneDisplay(e?['phone_number']?.toString()),
    );
    _addressCtrl = TextEditingController(text: e?['address']?.toString() ?? '');
    _apartmentCtrl = TextEditingController(text: e?['apartment']?.toString() ?? '');
    _accountCtrl = TextEditingController(text: e?['account_number']?.toString() ?? '');
    _notesCtrl = TextEditingController(text: e?['notes']?.toString() ?? '');

    _promiseToPay = e?['promise_to_pay'] == true;
    final rawPromiseDate = e?['promise_date']?.toString();
    if (rawPromiseDate != null && rawPromiseDate.isNotEmpty) {
      _promiseDate = DateTime.tryParse(rawPromiseDate);
    }

    if (e != null && e['id'] != null) {
      final ctrlMap = <String, TextEditingController>{
        'username': _usernameCtrl,
        'email': _emailCtrl,
        'last_name': _lastNameCtrl,
        'first_name': _firstNameCtrl,
        'middle_name': _middleNameCtrl,
        'phone_number': _phoneCtrl,
        'address': _addressCtrl,
        'apartment': _apartmentCtrl,
        'account_number': _accountCtrl,
        'notes': _notesCtrl,
      };
      _conflictCtrl = LiveConflictController(
        entityType: 'resident',
        entityId: e['id'],
        initialVersion: e['updated_at']?.toString(),
        readCurrentValues: () => {
          for (final entry in ctrlMap.entries)
            entry.key: entry.key == 'phone_number'
                ? (normalizeRuPhoneForApi(entry.value.text) ?? '')
                : entry.value.text.trim(),
          'promise_to_pay': _promiseToPay,
          'promise_date': _formattedPromiseDateIso,
        },
        onSilentPatchCleanField: (field, val) {
          if (!mounted) return;
          _suppressDirty = true;
          try {
            final ctrl = ctrlMap[field];
            if (ctrl != null) {
              final raw = (val ?? '').toString();
              ctrl.text =
                  field == 'phone_number' ? formatRuPhoneDisplay(raw) : raw;
            } else if (field == 'promise_to_pay' && val is bool) {
              setState(() => _promiseToPay = val);
            } else if (field == 'promise_date') {
              setState(() => _promiseDate = val != null ? DateTime.tryParse('$val') : null);
            }
          } finally {
            _suppressDirty = false;
          }
        },
        onAcceptServerData: (data) {
          if (!mounted) return;
          _suppressDirty = true;
          try {
            for (final entry in ctrlMap.entries) {
              if (data.containsKey(entry.key)) {
                final raw = (data[entry.key] ?? '').toString();
                entry.value.text = entry.key == 'phone_number'
                    ? formatRuPhoneDisplay(raw)
                    : raw;
              }
            }
            setState(() {
              if (data['promise_to_pay'] is bool) {
                _promiseToPay = data['promise_to_pay'] as bool;
              }
              if (data.containsKey('promise_date')) {
                _promiseDate = data['promise_date'] != null
                    ? DateTime.tryParse('${data['promise_date']}')
                    : null;
              }
            });
          } finally {
            _suppressDirty = false;
          }
        },
      )..attach(ref.read(realtimeEventBusProvider), ref: ref);

      for (final entry in ctrlMap.entries) {
        entry.value.addListener(() {
          if (!_suppressDirty) _conflictCtrl?.markDirty(entry.key);
        });
      }
    }

    _passwordCtrl.addListener(() {
      if (mounted) setState(() {});
    });
    _loadLocations();
  }

  @override
  void dispose() {
    _conflictCtrl?.dispose();
    _usernameCtrl.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _lastNameCtrl.dispose();
    _firstNameCtrl.dispose();
    _middleNameCtrl.dispose();
    _phoneCtrl.dispose();
    _addressCtrl.dispose();
    _apartmentCtrl.dispose();
    _accountCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadLocations() async {
    try {
      final dio = ref.read(dioProvider);
      _locations = await DocumentHouseOptions.firstPage(dio);
      if (!mounted) return;
      if (_locations.isNotEmpty) {
        final currentAddr = _addressCtrl.text.trim();
        if (currentAddr.isNotEmpty) {
          final candidates = _locations.length == DocumentHouseOptions.pageSize
              ? await DocumentHouseOptions.firstPage(dio, query: currentAddr)
              : _locations;
          if (!mounted) return;
          Map<String, dynamic>? matched;
          for (final loc in candidates) {
            final name = (loc['name'] ?? '').toString().trim();
            if (name.isEmpty) continue;
            if (currentAddr.toLowerCase() == name.toLowerCase() ||
                currentAddr.toLowerCase().contains(name.toLowerCase()) ||
                name.toLowerCase().contains(currentAddr.toLowerCase())) {
              matched = loc;
              break;
            }
          }
          if (matched != null) {
            _selectedLocationId = matched['id'] as int?;
            _selectedLocationName = matched['name']?.toString();
            if (_selectedLocationId != null) {
              await _loadApartments(_selectedLocationId!, preserveCurrent: true);
            }
          } else {
            // Адрес был введён вручную и отсутствует в списке домов — сразу показываем ручной режим.
            _manualAddress = true;
          }
        }
      }
    } catch (_) {
      // Если список домов недоступен, пользователь может ввести адрес вручную.
    }
    if (mounted) setState(() => _loadingLocations = false);
  }

  Future<void> _loadApartments(
    int locationId, {
    bool preserveCurrent = false,
  }) async {
    if (mounted) {
      setState(() {
        _loadingApartments = true;
        _apartments = [];
        _aptAccountMap = {};
        if (!preserveCurrent) _selectedApartment = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/payment-documents/', queryParameters: {
        'location_id': locationId,
        'limit': 1000,
        'sort_by': 'apartment',
        'sort_order': 'asc',
      });
      if (resp.statusCode == 200) {
        final raw = resp.data;
        final docs = raw is Map
            ? (raw['items'] as List? ?? const [])
            : (raw is List ? raw : const []);
        final aptSet = <String>{};
        final aptAccMap = <String, String>{};
        for (final d in docs) {
          if (d is! Map) continue;
          final addr = (d['address'] ?? '').toString();
          final accNum = (d['account_number'] ?? '').toString().trim();
          final match = RegExp(r'кв\.\s*(\S+)').firstMatch(addr);
          if (match != null) {
            final apt = match.group(1)!.replaceAll(RegExp(r'[,;]+$'), '');
            if (apt.isNotEmpty) {
              aptSet.add(apt);
              if (accNum.isNotEmpty) aptAccMap[apt] = accNum;
            }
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
        if (preserveCurrent) {
          final currentApt = _apartmentCtrl.text.trim();
          if (currentApt.isNotEmpty && _apartments.contains(currentApt)) {
            _selectedApartment = currentApt;
          }
        }
      }
    } catch (_) {}
    if (mounted) setState(() => _loadingApartments = false);
  }

  Future<void> _pickHouse() async {
    if (_locations.isEmpty) {
      setState(() => _manualAddress = true);
      return;
    }
    final picked = await pickDocumentHouse(
      context, ref.read(dioProvider), _locations,
      selectedId: _selectedLocationId, title: 'Выберите дом',
    );
    if (picked != null && mounted) {
      final id = picked['id'] as int?;
      final name = picked['name']?.toString() ?? '';
      setState(() {
        _selectedLocationId = id;
        _selectedLocationName = name;
        _selectedApartment = null;
      });
      _addressCtrl.text = name;
      if (id != null) {
        await _loadApartments(id);
      }
    }
  }

  Future<void> _pickApartment() async {
    if (_apartments.isEmpty) return;
    final picked = await _showSearchablePickerSheet<String>(
      context: context,
      title: 'Выберите квартиру',
      subtitle: _selectedLocationName,
      icon: Icons.door_front_door_rounded,
      searchHint: 'Номер квартиры или Л/С...',
      items: _apartments,
      labelOf: (apt) => 'кв. $apt',
      subtitleOf: (apt) {
        final acc = _aptAccountMap[apt];
        return (acc != null && acc.isNotEmpty) ? 'Л/С: $acc' : null;
      },
      searchTargetOf: (apt) => '$apt ${_aptAccountMap[apt] ?? ''}',
      isSelected: (apt) => apt == _selectedApartment,
    );
    if (picked != null && mounted) {
      setState(() => _selectedApartment = picked);
      _apartmentCtrl.text = picked;
      final acc = _aptAccountMap[picked];
      if (acc != null && acc.isNotEmpty) {
        _accountCtrl.text = acc;
      }
    }
  }

  void _generatePassword() {
    final pwd = generateStrongPassword();
    _passwordCtrl.text = pwd;
    setState(() => _obscurePassword = false);
  }

  Future<void> _copyPassword() async {
    final pwd = _passwordCtrl.text;
    if (pwd.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: pwd));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Пароль скопирован в буфер обмена'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _pickPromiseDate() async {
    final now = DateTime.now();
    final initial = _promiseDate ?? now.add(const Duration(days: 7));
    final firstDate = initial.isBefore(now) ? initial : now;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: firstDate,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (picked != null && mounted) {
      setState(() => _promiseDate = picked);
    }
  }

  String? get _formattedPromiseDateIso {
    if (_promiseDate == null) return null;
    final d = _promiseDate!;
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  String get _formattedPromiseDateDisplay {
    if (_promiseDate == null) return 'Выберите дату';
    final d = _promiseDate!;
    return '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
  }

  Future<void> _submit() async {
    if (_conflictCtrl != null && !_conflictCtrl!.canSave) return;
    setState(() {
      _submittedOnce = true;
      _errorMessage = null;
    });
    if (!_formKey.currentState!.validate()) return;

    final dio = ref.read(dioProvider);
    final username = _usernameCtrl.text.trim();
    final email = _emailCtrl.text.trim();
    final phoneNormalized = normalizeRuPhoneForApi(_phoneCtrl.text) ?? '';
    final promiseDateIso = _promiseToPay ? _formattedPromiseDateIso : null;

    setState(() => _isSaving = true);
    try {
      Map<String, dynamic> saved;
      if (widget.isNew) {
        final resp = await dio.post('/residents', data: {
          'username': username,
          'email': email,
          'password': _passwordCtrl.text,
          'last_name': _lastNameCtrl.text.trim(),
          'first_name': _firstNameCtrl.text.trim(),
          'middle_name': _middleNameCtrl.text.trim(),
          'phone_number': phoneNormalized,
          'address': _addressCtrl.text.trim(),
          'apartment': _apartmentCtrl.text.trim(),
          'account_number': _accountCtrl.text.trim(),
          'notes': _notesCtrl.text.trim(),
        });
        saved = resp.data is Map
            ? Map<String, dynamic>.from(resp.data as Map)
            : {'username': username};

        // POST /residents не принимает promise_to_pay — сохраняем следом через PUT.
        final newId = saved['id'];
        if (_promiseToPay && newId != null) {
          final putResp = await dio.put('/residents/$newId', data: {
            'promise_to_pay': true,
            'promise_date': ?promiseDateIso,
          });
          if (putResp.data is Map) {
            saved = Map<String, dynamic>.from(putResp.data as Map);
          }
        }
      } else {
        final existing = widget.existing!;
        final payload = <String, dynamic>{
          if (username != (existing['username']?.toString() ?? ''))
            'username': username,
          if (email != (existing['email']?.toString() ?? '')) 'email': email,
          'last_name': _lastNameCtrl.text.trim(),
          'first_name': _firstNameCtrl.text.trim(),
          'middle_name': _middleNameCtrl.text.trim(),
          'phone_number': phoneNormalized,
          'address': _addressCtrl.text.trim(),
          'apartment': _apartmentCtrl.text.trim(),
          'account_number': _accountCtrl.text.trim(),
          'notes': _notesCtrl.text.trim(),
          'promise_to_pay': _promiseToPay,
          'promise_date': ?promiseDateIso,
        };
        final headers = _conflictCtrl?.buildConcurrencyHeaders() ?? const {};
        final resp = await dio.put(
          '/residents/${existing['id']}',
          data: payload,
          options: headers.isNotEmpty ? Options(headers: headers) : null,
        );
        saved = resp.data is Map
            ? Map<String, dynamic>.from(resp.data as Map)
            : {'id': existing['id'], 'username': username};
      }

      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (_conflictCtrl?.handleHttpConflict(e) == true) {
        if (mounted) setState(() => _isSaving = false);
        return;
      }
      if (mounted) {
        setState(() {
          _isSaving = false;
          _errorMessage = formatRegisterError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final isNew = widget.isNew;
    final existingUsername = widget.existing?['username']?.toString() ?? '';

    return IosFormSheetShell(
      title: isNew ? 'Новый жилец' : 'Редактировать жильца',
      subtitle: isNew
          ? 'Учётная запись для личного кабинета'
          : (existingUsername.isNotEmpty ? '@$existingUsername' : null),
      icon: isNew
          ? Icons.person_add_alt_1_rounded
          : Icons.manage_accounts_rounded,
      iconColor: accent,
      isSaving: _isSaving,
      submitLabel: isNew ? 'Создать жильца' : 'Сохранить изменения',
      savingLabel: isNew ? 'Создание...' : 'Сохранение...',
      onSubmit: _submit,
      body: Form(
        key: _formKey,
        autovalidateMode: _submittedOnce
            ? AutovalidateMode.onUserInteraction
            : AutovalidateMode.disabled,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_conflictCtrl != null)
                LiveConflictBanner(
                  controller: _conflictCtrl!,
                  entityLabel: 'Карточка жильца',
                  onCloseDeleted: () => Navigator.of(context).pop(),
                ),
              if (_errorMessage != null)
                IosFormErrorBanner(message: _errorMessage!),

              // Section 1: Credentials
              const IosFormSectionLabel('УЧЁТНЫЕ ДАННЫЕ'),
              const SizedBox(height: 6),
              IosFormGroupCard(
                children: [
                  IosFormInput(
                    controller: _usernameCtrl,
                    label: 'Логин *',
                    hint: 'например, petrov_kv12',
                    icon: Icons.alternate_email,
                    textInputAction: TextInputAction.next,
                    autocapitalize: false,
                    validator: validateFormUsername,
                  ),
                  const IosFormGroupDivider(),
                  IosFormInput(
                    controller: _emailCtrl,
                    label: 'Email *',
                    hint: 'resident@mail.ru',
                    icon: Icons.mail_outline,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    autocapitalize: false,
                    validator: validateFormEmail,
                  ),
                  if (isNew) ...[
                    const IosFormGroupDivider(),
                    IosPasswordFieldBlock(
                      controller: _passwordCtrl,
                      obscure: _obscurePassword,
                      isSaving: _isSaving,
                      onToggleObscure: () => setState(
                          () => _obscurePassword = !_obscurePassword),
                      onGenerate: _generatePassword,
                      onCopy: _copyPassword,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 18),

              // Section 2: Personal info
              IosFormSectionLabel(
                'ЛИЧНЫЕ ДАННЫЕ',
                trailingHint: isNew ? 'необязательно' : null,
              ),
              const SizedBox(height: 6),
              IosFormGroupCard(
                children: [
                  IntrinsicHeight(
                    child: Row(
                      children: [
                        Expanded(
                          child: IosFormInput(
                            controller: _lastNameCtrl,
                            label: 'Фамилия',
                            icon: Icons.badge_outlined,
                            keyboardType: TextInputType.name,
                            textInputAction: TextInputAction.next,
                          ),
                        ),
                        VerticalDivider(
                          width: 1,
                          color: cs.onSurface.withAlpha(18),
                        ),
                        Expanded(
                          child: IosFormInput(
                            controller: _firstNameCtrl,
                            label: 'Имя',
                            keyboardType: TextInputType.name,
                            textInputAction: TextInputAction.next,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const IosFormGroupDivider(),
                  IosFormInput(
                    controller: _middleNameCtrl,
                    label: 'Отчество',
                    icon: Icons.person_outline,
                    keyboardType: TextInputType.name,
                    textInputAction: TextInputAction.next,
                  ),
                  const IosFormGroupDivider(),
                  IosFormInput(
                    controller: _phoneCtrl,
                    label: 'Телефон',
                    hint: '+7 (999) 123-45-67',
                    icon: Icons.phone_outlined,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    autocapitalize: false,
                    inputFormatters: const [RuPhoneInputFormatter()],
                    validator: validateRuPhoneOptional,
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // Section 3: Address & Account
              IosFormSectionLabel(
                'АДРЕС И ЛИЦЕВОЙ СЧЁТ',
                trailing: InkWell(
                  onTap: _isSaving
                      ? null
                      : () => setState(() => _manualAddress = !_manualAddress),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _manualAddress
                              ? Icons.list_rounded
                              : Icons.edit_outlined,
                          size: 14,
                          color: accent,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _manualAddress
                              ? 'Выбрать из списка'
                              : 'Ввести вручную',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              IosFormGroupCard(
                children: [
                  if (_manualAddress) ...[
                    IosFormInput(
                      controller: _addressCtrl,
                      label: 'Адрес',
                      hint: 'ул. Ленина, д. 10',
                      icon: Icons.home_outlined,
                      textInputAction: TextInputAction.next,
                    ),
                    const IosFormGroupDivider(),
                    IosFormInput(
                      controller: _apartmentCtrl,
                      label: 'Квартира',
                      hint: 'например, 15',
                      icon: Icons.door_front_door_outlined,
                      textInputAction: TextInputAction.next,
                      autocapitalize: false,
                    ),
                  ] else ...[
                    _buildPickerRow(
                      context,
                      icon: Icons.home_outlined,
                      label: 'Дом',
                      value: _selectedLocationName ??
                          (_addressCtrl.text.trim().isNotEmpty
                              ? _addressCtrl.text.trim()
                              : null),
                      placeholder: _loadingLocations
                          ? 'Загрузка списка домов...'
                          : (_locations.isEmpty
                              ? 'Нет домов — нажмите для ручного ввода'
                              : 'Выберите дом'),
                      loading: _loadingLocations,
                      onTap: _isSaving || _loadingLocations ? null : _pickHouse,
                    ),
                    const IosFormGroupDivider(),
                    if (_loadingApartments)
                      _buildPickerRow(
                        context,
                        icon: Icons.door_front_door_outlined,
                        label: 'Квартира',
                        value: null,
                        placeholder: 'Загрузка квартир...',
                        loading: true,
                        onTap: null,
                      )
                    else if (_apartments.isNotEmpty)
                      _buildPickerRow(
                        context,
                        icon: Icons.door_front_door_outlined,
                        label: 'Квартира',
                        value: _selectedApartment != null
                            ? 'кв. $_selectedApartment'
                            : (_apartmentCtrl.text.trim().isNotEmpty
                                ? 'кв. ${_apartmentCtrl.text.trim()}'
                                : null),
                        placeholder: 'Выберите квартиру',
                        loading: false,
                        onTap: _isSaving ? null : _pickApartment,
                      )
                    else
                      IosFormInput(
                        controller: _apartmentCtrl,
                        label: 'Квартира',
                        hint: 'например, 15',
                        icon: Icons.door_front_door_outlined,
                        textInputAction: TextInputAction.next,
                        autocapitalize: false,
                      ),
                  ],
                  const IosFormGroupDivider(),
                  IosFormInput(
                    controller: _accountCtrl,
                    label: 'Лицевой счёт',
                    hint: 'например, 00103500100',
                    icon: Icons.receipt_long_outlined,
                    textInputAction: TextInputAction.next,
                    autocapitalize: false,
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // Section 4: Payment promise & notes
              const IosFormSectionLabel('ОПЛАТА И ЗАМЕТКИ'),
              const SizedBox(height: 6),
              IosFormGroupCard(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        IosSquircleIcon(
                          icon: Icons.handshake_outlined,
                          color: _promiseToPay
                              ? AppTheme.orange(context)
                              : cs.onSurface.withAlpha(110),
                          size: 34,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Обещание оплатить',
                                style: TextStyle(
                                  color: cs.onSurface,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                _promiseToPay && _promiseDate != null
                                    ? 'Оплата обещана до $_formattedPromiseDateDisplay'
                                    : 'Отметка о договорённости по оплате',
                                style: TextStyle(
                                  color: cs.onSurface.withAlpha(135),
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch.adaptive(
                          value: _promiseToPay,
                          activeThumbColor: AppTheme.orange(context),
                          onChanged: _isSaving
                              ? null
                              : (v) => setState(() => _promiseToPay = v),
                        ),
                      ],
                    ),
                  ),
                  if (_promiseToPay) ...[
                    const IosFormGroupDivider(),
                    InkWell(
                      onTap: _isSaving ? null : _pickPromiseDate,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                        child: Row(
                          children: [
                            Icon(
                              Icons.calendar_today_rounded,
                              size: 19,
                              color: cs.onSurface.withAlpha(130),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'До какого числа',
                                    style: TextStyle(
                                      color: cs.onSurface.withAlpha(140),
                                      fontSize: 12,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _formattedPromiseDateDisplay,
                                    style: TextStyle(
                                      color: _promiseDate != null
                                          ? cs.onSurface
                                          : cs.onSurface.withAlpha(105),
                                      fontSize: 15,
                                      fontWeight: _promiseDate != null
                                          ? FontWeight.w500
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (_promiseDate != null)
                              IconButton(
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: 18,
                                  color: cs.onSurface.withAlpha(120),
                                ),
                                tooltip: 'Сбросить дату',
                                visualDensity: VisualDensity.compact,
                                onPressed: _isSaving
                                    ? null
                                    : () => setState(() => _promiseDate = null),
                              )
                            else
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 20,
                                color: cs.onSurface.withAlpha(100),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const IosFormGroupDivider(),
                  IosFormInput(
                    controller: _notesCtrl,
                    label: 'Заметки',
                    icon: Icons.notes_outlined,
                    keyboardType: TextInputType.multiline,
                    maxLines: 2,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPickerRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String? value,
    required String placeholder,
    required bool loading,
    required VoidCallback? onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    final hasValue = value != null && value.isNotEmpty;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
        child: Row(
          children: [
            Icon(icon, size: 19, color: cs.onSurface.withAlpha(130)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: cs.onSurface.withAlpha(140),
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hasValue ? value : placeholder,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color:
                          hasValue ? cs.onSurface : cs.onSurface.withAlpha(100),
                      fontSize: 15,
                    ),
                  ),
                ],
              ),
            ),
            if (loading)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Icon(
                Icons.unfold_more_rounded,
                size: 20,
                color: cs.onSurface.withAlpha(110),
              ),
          ],
        ),
      ),
    );
  }
}

/// Универсальный iOS-пикер с поиском для выбора дома или квартиры.
Future<T?> _showSearchablePickerSheet<T>({
  required BuildContext context,
  required String title,
  String? subtitle,
  required IconData icon,
  required String searchHint,
  required List<T> items,
  required String Function(T) labelOf,
  String? Function(T)? subtitleOf,
  String Function(T)? searchTargetOf,
  required bool Function(T) isSelected,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _SearchablePickerSheet<T>(
      title: title,
      subtitle: subtitle,
      icon: icon,
      searchHint: searchHint,
      items: items,
      labelOf: labelOf,
      subtitleOf: subtitleOf,
      searchTargetOf: searchTargetOf,
      isSelected: isSelected,
    ),
  );
}

class _SearchablePickerSheet<T> extends StatefulWidget {
  final String title;
  final String? subtitle;
  final IconData icon;
  final String searchHint;
  final List<T> items;
  final String Function(T) labelOf;
  final String? Function(T)? subtitleOf;
  final String Function(T)? searchTargetOf;
  final bool Function(T) isSelected;

  const _SearchablePickerSheet({
    required this.title,
    this.subtitle,
    required this.icon,
    required this.searchHint,
    required this.items,
    required this.labelOf,
    this.subtitleOf,
    this.searchTargetOf,
    required this.isSelected,
  });

  @override
  State<_SearchablePickerSheet<T>> createState() =>
      _SearchablePickerSheetState<T>();
}

class _SearchablePickerSheetState<T> extends State<_SearchablePickerSheet<T>> {
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchCtrl.text.trim().toLowerCase();
    final search = AddressSearchQuery(query, identifierMinLength: 1);
    final filtered = query.isEmpty
        ? widget.items
        : widget.items.where((item) {
            final target =
                (widget.searchTargetOf?.call(item) ?? widget.labelOf(item))
                    .toLowerCase();
            return target.contains(query) || search.matches(widget.labelOf(item));
          }).toList();

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = AppTheme.accent(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 640,
          maxHeight: MediaQuery.of(context).size.height * 0.78,
        ),
        child: Container(
          padding: EdgeInsets.only(bottom: bottomInset),
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
            border: Border(
              top: BorderSide(color: AppTheme.glassBorder(context), width: 0.9),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IosSheetHeader(
                title: widget.title,
                subtitle: widget.subtitle,
                icon: widget.icon,
                iconColor: accent,
                onClose: () => Navigator.pop(context),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: IosSearchBar(
                  controller: _searchCtrl,
                  hintText: widget.searchHint,
                  onChanged: (_) => setState(() {}),
                  onClear: () => setState(() {}),
                ),
              ),
              Flexible(
                child: filtered.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'Ничего не найдено',
                          style: TextStyle(color: cs.onSurface.withAlpha(130)),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) =>
                            const Divider(height: 1, indent: 16),
                        itemBuilder: (_, i) {
                          final item = filtered[i];
                          final selected = widget.isSelected(item);
                          final sub = widget.subtitleOf?.call(item);
                          return ListTile(
                            title: Text(
                              widget.labelOf(item),
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                            subtitle: sub != null
                                ? Text(
                                    sub,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: cs.onSurface.withAlpha(135),
                                    ),
                                  )
                                : null,
                            trailing: selected
                                ? Icon(Icons.check_rounded, color: accent)
                                : null,
                            onTap: () => Navigator.pop(context, item),
                          );
                        },
                      ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}
