import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/organization_models.dart';
import '../services/realtime_event_bus.dart';
import '../services/organization_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_conflict_guard.dart';
import '../widgets/organization_function_selector.dart';

/// Создание организации (с первым администратором) или правка существующей.
///
/// Офлайн-очереди здесь нет намеренно: организацию заводит суперадмин,
/// сервер создаёт её вместе с админом и его правами одной транзакцией.
/// Локально такое не воспроизвести, поэтому форма требует сети.
class OrganizationFormScreen extends ConsumerStatefulWidget {
  /// null — создание; иначе правка.
  final OrganizationResponse? organization;

  const OrganizationFormScreen({super.key, this.organization});

  @override
  ConsumerState<OrganizationFormScreen> createState() =>
      _OrganizationFormScreenState();
}

class _OrganizationFormScreenState
    extends ConsumerState<OrganizationFormScreen> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _nameController;
  late final TextEditingController _innController;
  late final TextEditingController _ogrnController;
  late final TextEditingController _requisitesController;

  final _adminUsernameController = TextEditingController();
  final _adminPasswordController = TextEditingController();
  final _adminEmailController = TextEditingController();
  final _adminFullNameController = TextEditingController();

  late final List<TextEditingController> _allControllers;
  final ValueNotifier<bool> _dirtyNotifier = ValueNotifier<bool>(false);
  String _initialSnapshot = '';

  bool _isSaving = false;
  bool _isActive = true;
  OrganizationFunction _organizationFunction = OrganizationFunction.both;
  bool _obscurePassword = true;
  LiveConflictController? _conflictCtrl;
  bool _suppressDirty = false;

  bool get _isEditing => widget.organization != null;

  @override
  void initState() {
    super.initState();
    final o = widget.organization;
    _nameController = TextEditingController(text: o?.name ?? '');
    _innController = TextEditingController(text: o?.inn ?? '');
    _ogrnController = TextEditingController(text: o?.ogrn ?? '');
    _requisitesController = TextEditingController(text: o?.requisites ?? '');
    _isActive = o?.isActive ?? true;
    _organizationFunction = o?.organizationFunction ?? OrganizationFunction.both;

    _allControllers = [
      _nameController,
      _innController,
      _ogrnController,
      _requisitesController,
      _adminFullNameController,
      _adminUsernameController,
      _adminEmailController,
      _adminPasswordController,
    ];
    for (final controller in _allControllers) {
      controller.addListener(_syncDirtyState);
    }
    _initialSnapshot = _snapshot();

    if (o != null) {
      _conflictCtrl = LiveConflictController(
        entityType: 'organization',
        entityId: o.id,
        initialVersion: o.updatedAt,
        onSilentPatchCleanField: _applyCleanField,
        onAcceptServerData: _applyServerData,
        readCurrentValues: () => {
          'name': _nameController.text,
          'inn': _innController.text,
          'ogrn': _ogrnController.text,
          'requisites': _requisitesController.text,
          'organization_function': _organizationFunction.apiValue,
          'is_active': _isActive,
        },
      )..attach(ref.read(realtimeEventBusProvider), ref: ref);
      _conflictCtrl!.addListener(_onConflictChanged);

      _nameController.addListener(() {
        if (!_suppressDirty) _conflictCtrl?.markDirty('name');
      });
      _innController.addListener(() {
        if (!_suppressDirty) _conflictCtrl?.markDirty('inn');
      });
      _ogrnController.addListener(() {
        if (!_suppressDirty) _conflictCtrl?.markDirty('ogrn');
      });
      _requisitesController.addListener(() {
        if (!_suppressDirty) _conflictCtrl?.markDirty('requisites');
      });
    }
  }

  void _onConflictChanged() {
    if (mounted) setState(() {});
  }

  void _applyCleanField(String field, dynamic value) {
    if (!mounted) return;
    _suppressDirty = true;
    try {
      switch (field) {
        case 'name':
          _nameController.text = value?.toString() ?? '';
          break;
        case 'inn':
          _innController.text = value?.toString() ?? '';
          break;
        case 'ogrn':
          _ogrnController.text = value?.toString() ?? '';
          break;
        case 'requisites':
          _requisitesController.text = value?.toString() ?? '';
          break;
        case 'organization_function':
          if (value != null) {
            setState(() {
              _organizationFunction = OrganizationFunction.fromApi(value);
            });
          }
          break;
        case 'is_active':
          if (value is bool) setState(() => _isActive = value);
          break;
      }
      _initialSnapshot = _snapshot();
      _syncDirtyState();
    } finally {
      _suppressDirty = false;
    }
  }

  void _applyServerData(Map<String, dynamic> data) {
    for (final entry in data.entries) {
      _applyCleanField(entry.key, entry.value);
    }
  }

  @override
  void dispose() {
    _conflictCtrl?.removeListener(_onConflictChanged);
    _conflictCtrl?.dispose();
    for (final controller in _allControllers) {
      controller.removeListener(_syncDirtyState);
    }
    _dirtyNotifier.dispose();
    _nameController.dispose();
    _innController.dispose();
    _ogrnController.dispose();
    _requisitesController.dispose();
    _adminUsernameController.dispose();
    _adminPasswordController.dispose();
    _adminEmailController.dispose();
    _adminFullNameController.dispose();
    super.dispose();
  }

  String _snapshot() => [
        _nameController.text,
        _innController.text,
        _ogrnController.text,
        _requisitesController.text,
        _organizationFunction.apiValue,
        '$_isActive',
        _adminFullNameController.text,
        _adminUsernameController.text,
        _adminEmailController.text,
        _adminPasswordController.text,
      ].join('\u0001');

  bool get _isDirty => _snapshot() != _initialSnapshot;

  void _syncDirtyState() {
    final dirty = _isDirty;
    if (_dirtyNotifier.value != dirty) {
      _dirtyNotifier.value = dirty;
    }
  }

  Future<bool> _confirmLeave() async {
    if (!_isDirty) return true;
    return showIosConfirmDialog(
      context,
      title: 'Выйти без сохранения?',
      message: _isEditing
          ? 'Изменения организации не сохранятся.'
          : 'Введённые данные организации и администратора будут потеряны.',
      cancelLabel: 'Продолжить правку',
      confirmLabel: 'Выйти',
      isDestructive: true,
      barrierDismissible: false,
      icon: Icons.warning_amber_rounded,
    );
  }

  Future<void> _copyToClipboard(String label, String text) async {
    final value = text.trim();
    if (value.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label скопирован: $value'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _generatePassword() {
    const upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
    const lower = 'abcdefghijkmnopqrstuvwxyz';
    const digits = '23456789';
    const special = '!@#%&*';
    const all = '$upper$lower$digits$special';
    final rng = Random.secure();
    final chars = <String>[
      upper[rng.nextInt(upper.length)],
      upper[rng.nextInt(upper.length)],
      lower[rng.nextInt(lower.length)],
      lower[rng.nextInt(lower.length)],
      digits[rng.nextInt(digits.length)],
      digits[rng.nextInt(digits.length)],
      special[rng.nextInt(special.length)],
      for (int i = 0; i < 5; i++) all[rng.nextInt(all.length)],
    ]..shuffle(rng);

    _adminPasswordController.text = chars.join();
    setState(() => _obscurePassword = false);
    _syncDirtyState();
  }

  Future<void> _copyAdminCredentials() async {
    final login = _adminUsernameController.text.trim();
    final password = _adminPasswordController.text;
    if (login.isEmpty && password.isEmpty) return;

    final parts = <String>[
      if (login.isNotEmpty) 'Логин: $login',
      if (password.isNotEmpty) 'Пароль: $password',
    ];
    await Clipboard.setData(ClipboardData(text: parts.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Логин и пароль скопированы в буфер обмена'),
        backgroundColor: AppTheme.green(context),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  /// Сервер отдаёт в `detail` машинные коды (`username_already_taken`).
  /// Показывать их пользователю нельзя — переводим в понятный текст,
  /// особенно для 409: занятый логин самая частая причина отказа, и надо
  /// объяснить, что логин уникален на всю систему, а не только внутри УК.
  static const _messages = <String, String>{
    'username_already_taken':
        'Логин уже занят. Он уникален для всей системы — выберите другой.',
    'email_already_taken': 'Этот email уже используется.',
    'superadmin_required': 'Нужны права суперадмина.',
    'organization_not_found': 'Организация не найдена.',
    'organization_inactive': 'Организация отключена.',
  };

  String _errorText(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      final detail = data is Map ? data['detail'] : null;
      final code = detail?.toString();

      if (code != null && _messages.containsKey(code)) return _messages[code]!;

      switch (e.response?.statusCode) {
        case 409:
          return 'Логин или email уже заняты.';
        case 403:
          return 'Нужны права суперадмина.';
        case 422:
          return 'Проверьте заполнение полей.';
      }
      if (code != null && code.isNotEmpty) return code;
      return e.message ?? 'Ошибка сети';
    }
    return e.toString();
  }

  Future<void> _save() async {
    if (_conflictCtrl != null && !_conflictCtrl!.canSave) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSaving = true);
    try {
      final service = ref.read(organizationServiceProvider);
      final String message;

      if (_isEditing) {
        final updated = await service.update(
          widget.organization!.id,
          OrganizationUpdate(
            name: _nameController.text.trim(),
            inn: _innController.text.trim(),
            ogrn: _ogrnController.text.trim(),
            requisites: _requisitesController.text.trim(),
            organizationFunction: _organizationFunction,
            isActive: _isActive,
          ),
          ifUnmodifiedSince: _conflictCtrl?.baseVersion,
        );
        _conflictCtrl?.resetDirty(newBaseVersion: updated.updatedAt);
        if (updated.id == TenantService.currentOrganizationId) {
          await TenantService.setOrganizationFunction(
            updated.organizationFunction,
          );
          ref
              .read(currentOrganizationFunctionProvider.notifier)
              .set(updated.organizationFunction);
        }
        message = 'Организация обновлена';
      } else {
        await service.create(
          OrganizationCreate(
            name: _nameController.text.trim(),
            inn: _innController.text.trim(),
            ogrn: _ogrnController.text.trim(),
            requisites: _requisitesController.text.trim(),
            organizationFunction: _organizationFunction,
            adminUsername: _adminUsernameController.text.trim(),
            adminPassword: _adminPasswordController.text,
            adminEmail: _adminEmailController.text.trim(),
            adminFullName: _adminFullNameController.text.trim(),
          ),
        );
        message = 'Организация создана. Админ может войти со своим логином.';
      }

      if (mounted) {
        final green = AppTheme.green(context);
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context, true);
        messenger.showSnackBar(
          SnackBar(content: Text(message), backgroundColor: green),
        );
      }
    } catch (e) {
      if (_conflictCtrl != null && _conflictCtrl!.handleHttpConflict(e)) {
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_errorText(e)),
            backgroundColor: AppTheme.red(context),
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWideCreate = !_isEditing && screenWidth >= 960;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _isSaving) return;
        final navigator = Navigator.of(context);
        if (await _confirmLeave()) navigator.pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: ValueListenableBuilder<bool>(
            valueListenable: _dirtyNotifier,
            builder: (context, isDirty, _) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _isEditing
                        ? 'Редактировать организацию'
                        : 'Новая организация',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    child: isDirty
                        ? Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: accent,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  'Есть изменения',
                                  style: TextStyle(
                                    color: accent,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              );
            },
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: (_isSaving ||
                        (_conflictCtrl != null && !_conflictCtrl!.canSave))
                    ? null
                    : _save,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(88, 36),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                ),
                child: _isSaving
                    ? Builder(
                        builder: (ctx) => SizedBox(
                          width: 17,
                          height: 17,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: IconTheme.of(ctx).color ?? cs.onPrimary,
                          ),
                        ),
                      )
                    : Text(_isEditing ? 'Сохранить' : 'Создать'),
              ),
            ),
          ],
        ),
        body: Form(
          key: _formKey,
          child: IosAdaptiveBody(
            maxWidth: isWideCreate ? 1040 : 740,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
              children: [
                if (_conflictCtrl != null)
                  LiveConflictBanner(
                    controller: _conflictCtrl!,
                    entityLabel: 'Организация',
                  ),
                _buildHeroCard(context),
                const SizedBox(height: 20),
                if (isWideCreate)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          children: [
                            _buildMainInfoSection(context),
                            const SizedBox(height: 20),
                            _buildFunctionSection(context),
                          ],
                        ),
                      ),
                      const SizedBox(width: 20),
                      Expanded(child: _buildFirstAdminSection(context)),
                    ],
                  )
                else ...[
                  _buildMainInfoSection(context),
                  const SizedBox(height: 20),
                  _buildFunctionSection(context),
                  if (_isEditing) ...[
                    const SizedBox(height: 20),
                    _buildStatusSection(context),
                  ],
                  if (!_isEditing) ...[
                    const SizedBox(height: 20),
                    _buildFirstAdminSection(context),
                  ],
                ],
                const SizedBox(height: 24),
                _buildBottomSaveButton(context, isWideCreate: isWideCreate),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeroCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);

    final heroColor = _isEditing
        ? (_isActive ? green : orange)
        : accent;

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      tintColor: _isEditing && !_isActive ? orange : null,
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.apartment_rounded,
            color: heroColor,
            size: 42,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _nameController,
              builder: (context, value, _) {
                final liveName = value.text.trim();
                final displayName = liveName.isNotEmpty
                    ? liveName
                    : (_isEditing ? 'Без названия' : 'Новая организация');
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      displayName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: liveName.isNotEmpty
                            ? cs.onSurface
                            : cs.onSurface.withAlpha(130),
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.25,
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (_isEditing)
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          IosStatusPill(
                            label: _isActive ? 'Активна' : 'Отключена',
                            color: _isActive ? green : orange,
                            showDot: true,
                          ),
                          IosStatusPill(
                            label: _organizationFunction.shortLabel,
                            color: organizationFunctionColor(
                              context,
                              _organizationFunction,
                            ),
                            icon: organizationFunctionIcon(
                              _organizationFunction,
                            ),
                          ),
                          IosStatusPill(
                            label: '${widget.organization!.usersCount} сотр.',
                            color: cs.onSurfaceVariant,
                            icon: Icons.people_outline_rounded,
                          ),
                        ],
                      )
                    else
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          IosStatusPill(
                            label: _organizationFunction.shortLabel,
                            color: organizationFunctionColor(
                              context,
                              _organizationFunction,
                            ),
                            icon: organizationFunctionIcon(
                              _organizationFunction,
                            ),
                          ),
                          Text(
                            'Новая компания + первый администратор',
                            style: TextStyle(
                              color: cs.onSurface.withAlpha(150),
                              fontSize: 13,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMainInfoSection(BuildContext context) {
    final accent = AppTheme.accent(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const IosSectionHeader('Основные сведения'),
        IosGlassCard(
          child: Column(
            children: [
              _IosGroupedFieldRow(
                icon: Icons.apartment_rounded,
                iconColor: accent,
                label: 'Название',
                requiredField: true,
                child: TextFormField(
                  controller: _nameController,
                  textCapitalization: TextCapitalization.sentences,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: (v) => (v == null || v.trim().length < 2)
                      ? 'Минимум 2 символа'
                      : null,
                  decoration: const InputDecoration(
                    hintText: 'ООО «Теплосервис»',
                  ),
                ),
              ),
              _hairlineDivider(context),
              _IosGroupedFieldRow(
                icon: Icons.tag_rounded,
                iconColor: AppTheme.systemIndigo,
                label: 'ИНН',
                trailing: _buildCopyPill(
                  controller: _innController,
                  label: 'ИНН',
                ),
                child: TextFormField(
                  controller: _innController,
                  keyboardType: TextInputType.number,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(12),
                  ],
                  validator: (v) {
                    final s = v?.trim() ?? '';
                    if (s.isEmpty) return null;
                    if (s.length > 12) return 'Не больше 12 цифр';
                    if (int.tryParse(s) == null) return 'Только цифры';
                    return null;
                  },
                  decoration: const InputDecoration(
                    hintText: '10 или 12 цифр',
                  ),
                ),
              ),
              _hairlineDivider(context),
              _IosGroupedFieldRow(
                icon: Icons.numbers_rounded,
                iconColor: AppTheme.systemMint,
                label: 'ОГРН',
                trailing: _buildCopyPill(
                  controller: _ogrnController,
                  label: 'ОГРН',
                ),
                child: TextFormField(
                  controller: _ogrnController,
                  keyboardType: TextInputType.number,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(15),
                  ],
                  validator: (v) {
                    final s = v?.trim() ?? '';
                    if (s.isEmpty) return null;
                    if (s.length > 15) return 'Не больше 15 цифр';
                    if (int.tryParse(s) == null) return 'Только цифры';
                    return null;
                  },
                  decoration: const InputDecoration(
                    hintText: '13 или 15 цифр',
                  ),
                ),
              ),
              _hairlineDivider(context),
              _IosGroupedFieldRow(
                icon: Icons.account_balance_rounded,
                iconColor: AppTheme.systemPurple,
                label: 'Реквизиты',
                child: TextFormField(
                  controller: _requisitesController,
                  minLines: 3,
                  maxLines: 5,
                  keyboardType: TextInputType.multiline,
                  decoration: const InputDecoration(
                    hintText: 'Банк, р/с, адрес — для квитанций',
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 14,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFunctionSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const IosSectionHeader('Функция организации'),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: OrganizationFunctionSelector(
            value: _organizationFunction,
            onChanged: (fn) {
              setState(() => _organizationFunction = fn);
              _conflictCtrl?.markDirty('organization_function');
              _syncDirtyState();
            },
          ),
        ),
      ],
    );
  }

  Widget _buildStatusSection(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const IosSectionHeader('Статус'),
        IosGlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              IosSquircleIcon(
                icon: _isActive
                    ? Icons.verified_user_rounded
                    : Icons.block_rounded,
                color: _isActive ? green : orange,
                size: 32,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Организация активна',
                      style: TextStyle(
                        color: cs.onSurface,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _isActive
                          ? 'Сотрудники могут входить в систему'
                          : 'Вход заблокирован для всех сотрудников этой организации',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.3,
                        color: _isActive
                            ? cs.onSurface.withAlpha(140)
                            : orange,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Switch.adaptive(
                value: _isActive,
                activeTrackColor: green,
                onChanged: (v) {
                  setState(() => _isActive = v);
                  _conflictCtrl?.markDirty('is_active');
                  _syncDirtyState();
                },
              ),
            ],
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          child: !_isActive
              ? Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: IosGlassCard(
                    tintColor: red,
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        IosSquircleIcon(
                          icon: Icons.warning_amber_rounded,
                          color: red,
                          size: 32,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Сотрудники организации не смогут войти в систему, '
                            'пока организация отключена.',
                            style: TextStyle(
                              color: red,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildFirstAdminSection(BuildContext context) {
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const IosSectionHeader('Первый администратор'),
        IosGlassCard(
          child: Column(
            children: [
              _IosGroupedFieldRow(
                icon: Icons.person_rounded,
                iconColor: AppTheme.systemIndigo,
                label: 'ФИО',
                child: TextFormField(
                  controller: _adminFullNameController,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    hintText: 'Иванов Иван Иванович',
                  ),
                ),
              ),
              _hairlineDivider(context),
              _IosGroupedFieldRow(
                icon: Icons.account_circle_rounded,
                iconColor: accent,
                label: 'Логин',
                requiredField: true,
                child: TextFormField(
                  controller: _adminUsernameController,
                  autocorrect: false,
                  enableSuggestions: false,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: (v) => (v == null || v.trim().length < 3)
                      ? 'Минимум 3 символа'
                      : null,
                  decoration: const InputDecoration(
                    hintText: 'admin_teplo',
                  ),
                ),
              ),
              _hairlineDivider(context),
              _IosGroupedFieldRow(
                icon: Icons.mail_rounded,
                iconColor: AppTheme.systemTeal,
                label: 'Email',
                requiredField: true,
                child: TextFormField(
                  controller: _adminEmailController,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: (v) {
                    final s = v?.trim() ?? '';
                    if (s.isEmpty) return 'Укажите email';
                    if (!s.contains('@') || !s.contains('.')) {
                      return 'Некорректный email';
                    }
                    return null;
                  },
                  decoration: const InputDecoration(
                    hintText: 'admin@teploservice.ru',
                  ),
                ),
              ),
              _hairlineDivider(context),
              _IosGroupedFieldRow(
                icon: Icons.lock_rounded,
                iconColor: orange,
                label: 'Пароль',
                requiredField: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFormField(
                      controller: _adminPasswordController,
                      obscureText: _obscurePassword,
                      autocorrect: false,
                      enableSuggestions: false,
                      autovalidateMode: AutovalidateMode.onUserInteraction,
                      validator: (v) => (v == null || v.length < 8)
                          ? 'Минимум 8 символов'
                          : null,
                      decoration: InputDecoration(
                        hintText: 'Минимум 8 символов',
                        suffixIcon: IconButton(
                          tooltip: _obscurePassword
                              ? 'Показать пароль'
                              : 'Скрыть пароль',
                          icon: Icon(
                            _obscurePassword
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    AnimatedBuilder(
                      animation: Listenable.merge([
                        _adminUsernameController,
                        _adminPasswordController,
                      ]),
                      builder: (context, _) {
                        final canCopy =
                            _adminUsernameController.text.trim().isNotEmpty ||
                                _adminPasswordController.text.isNotEmpty;
                        return Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _IosCompactActionChip(
                              icon: Icons.auto_awesome_rounded,
                              label: 'Сгенерировать',
                              color: accent,
                              onTap: _generatePassword,
                            ),
                            _IosCompactActionChip(
                              icon: Icons.copy_rounded,
                              label: 'Скопировать логин и пароль',
                              color: AppTheme.green(context),
                              onTap: canCopy ? _copyAdminCredentials : null,
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const IosSectionFooter(
          'Администратор получит полный набор прав и дальше сам создаст '
          'остальных сотрудников. Логин уникален для всей системы — '
          'по нему определяется организация при входе.',
        ),
      ],
    );
  }

  Widget _buildCopyPill({
    required TextEditingController controller,
    required String label,
  }) {
    final accent = AppTheme.accent(context);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        if (value.text.trim().isEmpty) return const SizedBox.shrink();
        return _IosCompactActionChip(
          icon: Icons.copy_rounded,
          label: 'Копировать',
          color: accent,
          onTap: () => _copyToClipboard(label, value.text),
        );
      },
    );
  }

  Widget _buildBottomSaveButton(
    BuildContext context, {
    required bool isWideCreate,
  }) {
    final cs = Theme.of(context).colorScheme;
    final button = SizedBox(
      height: 50,
      width: isWideCreate ? 320 : double.infinity,
      child: FilledButton.icon(
        onPressed: (_isSaving ||
                (_conflictCtrl != null && !_conflictCtrl!.canSave))
            ? null
            : _save,
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        icon: _isSaving
            ? Builder(
                builder: (ctx) => SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: IconTheme.of(ctx).color ?? cs.onPrimary,
                  ),
                ),
              )
            : Icon(
                _isEditing
                    ? Icons.check_rounded
                    : Icons.add_business_rounded,
                size: 20,
              ),
        label: Text(_isEditing ? 'Сохранить' : 'Создать организацию'),
      ),
    );

    if (isWideCreate) {
      return Align(alignment: Alignment.centerRight, child: button);
    }
    return button;
  }

  Widget _hairlineDivider(BuildContext context) {
    return Divider(
      height: 0.75,
      thickness: 0.75,
      color: AppTheme.glassBorder(context),
      indent: 56,
      endIndent: 14,
    );
  }
}

/// Строка ввода внутри Inset Grouped секции: squircle-иконка, чёткая подпись
/// (с опциональным действием справа) и поле ввода с радиусом 14.
class _IosGroupedFieldRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final bool requiredField;
  final Widget? trailing;
  final Widget child;

  const _IosGroupedFieldRow({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.child,
    this.requiredField = false,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: IosSquircleIcon(
              icon: icon,
              color: iconColor,
              size: 30,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: RichText(
                        text: TextSpan(
                          text: label,
                          style: TextStyle(
                            color: cs.onSurface.withAlpha(185),
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                          children: [
                            if (requiredField)
                              TextSpan(
                                text: ' *',
                                style: TextStyle(
                                  color: red,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (trailing != null) ...[
                      const SizedBox(width: 8),
                      trailing!,
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                child,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Компактная стеклянная капсула-кнопка для быстрых действий в форме
/// (генерация пароля, копирование реквизитов).
class _IosCompactActionChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;

  const _IosCompactActionChip({
    required this.icon,
    required this.label,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final effectiveColor = enabled ? color : cs.onSurface.withAlpha(90);

    return Material(
      color: enabled
          ? color.withAlpha(isDark ? 34 : 20)
          : AppTheme.subtleFill(context),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: enabled
                  ? color.withAlpha(isDark ? 80 : 55)
                  : AppTheme.glassBorder(context),
              width: 0.75,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: effectiveColor),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: effectiveColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
