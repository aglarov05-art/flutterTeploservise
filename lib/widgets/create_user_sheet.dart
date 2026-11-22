import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/user_role.dart';
import '../providers/user_presence_provider.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';

/// Нормализует телефон в E.164-совместимый формат для бэкенда (`^\+?[1-9]\d{1,14}$`).
/// Превращает `8 (999) 123-45-67` → `+79991234567`, `+7 999 123-45-67` → `+79991234567`.
String normalizePhoneForRegister(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final hasPlus = trimmed.startsWith('+');
  final digits = trimmed.replaceAll(RegExp(r'\D'), '');
  if (digits.isEmpty) return '';
  if (!hasPlus && digits.length == 11 && digits.startsWith('8')) {
    return '+7${digits.substring(1)}';
  }
  return hasPlus ? '+$digits' : digits;
}

/// Генерирует криптостойкий пароль (≥ 8 символов, латиница в обоих регистрах + цифры).
String generateStrongPassword({int length = 10}) {
  const upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
  const lower = 'abcdefghijkmnopqrstuvwxyz';
  const digits = '23456789';
  const all = '$upper$lower$digits';
  final rng = Random.secure();
  final chars = <String>[
    upper[rng.nextInt(upper.length)],
    lower[rng.nextInt(lower.length)],
    digits[rng.nextInt(digits.length)],
    for (int i = 3; i < length; i++) all[rng.nextInt(all.length)],
  ];
  chars.shuffle(rng);
  return chars.join();
}

/// Переводит типичные ошибки POST /auth/register в понятный русский текст.
String formatRegisterError(Object error) {
  if (error is DioException) {
    final data = error.response?.data;
    if (data is Map) {
      final errors = data['errors'];
      if (errors is List && errors.isNotEmpty) {
        final parts = errors.whereType<Map>().map((e) {
          final field = e['field']?.toString() ?? '';
          final msg = e['message']?.toString() ?? '';
          return field.isNotEmpty ? '$field: $msg' : msg;
        }).where((s) => s.isNotEmpty);
        if (parts.isNotEmpty) return parts.join('\n');
      }
      final detail = data['detail']?.toString() ?? '';
      if (detail.isNotEmpty) {
        final lower = detail.toLowerCase();
        if (lower.contains('username already registered') || lower.contains('username_already_taken')) {
          return 'Такой логин уже занят. Укажите другой логин.';
        }
        if (lower.contains('email already registered') || lower.contains('email_already_taken')) {
          return 'Этот Email уже используется другим пользователем.';
        }
        return detail;
      }
    }
    if (error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.connectionTimeout) {
      return 'Нет связи с сервером. Проверьте подключение.';
    }
    return error.message ?? 'Ошибка сервера';
  }
  return error.toString();
}

/// Открывает современную форму создания сотрудника в виде modal bottom sheet.
/// Возвращает логин созданного пользователя или `null` при отмене.
Future<String?> showCreateUserSheet(BuildContext context) {
  return showModalBottomSheet<String?>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const CreateUserSheet(),
  );
}

class CreateUserSheet extends ConsumerStatefulWidget {
  const CreateUserSheet({super.key});

  @override
  ConsumerState<CreateUserSheet> createState() => _CreateUserSheetState();
}

class _CreateUserSheetState extends ConsumerState<CreateUserSheet> {
  final _formKey = GlobalKey<FormState>();
  final _usernameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _lastNameCtrl = TextEditingController();
  final _firstNameCtrl = TextEditingController();
  final _middleNameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _positionCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  UserRole _selectedRole = UserRole.viewer;
  bool _obscurePassword = true;
  bool _isSaving = false;
  bool _submittedOnce = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _passwordCtrl.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _lastNameCtrl.dispose();
    _firstNameCtrl.dispose();
    _middleNameCtrl.dispose();
    _phoneCtrl.dispose();
    _positionCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  bool get _passMinLen => _passwordCtrl.text.length >= 8;
  bool get _passHasLatin => RegExp(r'[a-zA-Z]').hasMatch(_passwordCtrl.text);
  bool get _passHasDigit => RegExp(r'\d').hasMatch(_passwordCtrl.text);

  static IconData _roleIcon(UserRole role) {
    return switch (role) {
      UserRole.admin => Icons.admin_panel_settings_outlined,
      UserRole.manager => Icons.engineering_outlined,
      UserRole.dispatcher => Icons.headset_mic_outlined,
      UserRole.officeWorker => Icons.work_outline,
      UserRole.operatorUser => Icons.local_fire_department_outlined,
      UserRole.viewer => Icons.visibility_outlined,
      UserRole.guest => Icons.person_outline,
    };
  }

  static Color _roleColor(UserRole role) {
    return switch (role) {
      UserRole.admin => Colors.redAccent,
      UserRole.manager => Colors.deepOrange,
      UserRole.dispatcher => Colors.purpleAccent,
      UserRole.officeWorker => Colors.indigoAccent,
      UserRole.operatorUser => Colors.teal,
      UserRole.viewer => AppTheme.primaryBlue,
      UserRole.guest => Colors.blueGrey,
    };
  }

  static String _roleDescription(UserRole role) {
    return switch (role) {
      UserRole.admin => 'Полный доступ, управление пользователями и матрицей прав',
      UserRole.manager => 'Объекты участка, лицевые счета, инциденты, согласование',
      UserRole.dispatcher => 'Координация заявок, карта, инциденты и жильцы',
      UserRole.officeWorker => 'Отчёты, аналитика, журналы, экспорт, работа с жильцами',
      UserRole.operatorUser => 'Работа на объектах, фотофиксация, ведение инцидентов',
      UserRole.viewer => 'Просмотр данных и отчётов без изменений',
      UserRole.guest => 'Минимальный базовый доступ',
    };
  }

  Future<void> _pickRole() async {
    final picked = await showModalBottomSheet<UserRole>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 10, bottom: 8),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Theme.of(ctx).colorScheme.onSurface.withAlpha(50),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Выберите роль сотрудника',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: UserRole.values.length,
                separatorBuilder: (_, _) => const Divider(height: 1, indent: 64),
                itemBuilder: (_, i) {
                  final role = UserRole.values[i];
                  final selected = role == _selectedRole;
                  final color = _roleColor(role);
                  return ListTile(
                    leading: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: color.withAlpha(28),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(_roleIcon(role), color: color, size: 20),
                    ),
                    title: Text(
                      role.title,
                      style: TextStyle(
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                    subtitle: Text(
                      _roleDescription(role),
                      style: const TextStyle(fontSize: 12),
                    ),
                    trailing: selected
                        ? const Icon(Icons.check_circle, color: AppTheme.primaryBlue)
                        : null,
                    onTap: () => Navigator.pop(ctx, role),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() => _selectedRole = picked);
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

  Future<void> _submit() async {
    setState(() {
      _submittedOnce = true;
      _errorMessage = null;
    });
    if (!_formKey.currentState!.validate()) return;

    final username = _usernameCtrl.text.trim();
    final email = _emailCtrl.text.trim();
    final password = _passwordCtrl.text;
    final phoneNormalized = normalizePhoneForRegister(_phoneCtrl.text);

    setState(() => _isSaving = true);
    try {
      await ref.read(userServiceProvider).registerUser(
            username: username,
            email: email,
            password: password,
            lastName: _lastNameCtrl.text.trim(),
            firstName: _firstNameCtrl.text.trim(),
            middleName: _middleNameCtrl.text.trim(),
            phoneNumber: phoneNormalized,
            position: _positionCtrl.text.trim(),
            notes: _notesCtrl.text.trim(),
            role: _selectedRole.serverValue,
          );
      // Обновляем таблицу пользователей сразу.
      ref.read(usersWithPresenceProvider.notifier).refresh();
      if (mounted) Navigator.pop(context, username);
    } catch (e) {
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
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final roleColor = _roleColor(_selectedRole);

    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 560,
          maxHeight: MediaQuery.of(context).size.height * 0.92,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Drag handle
              Container(
                margin: const EdgeInsets.only(top: 10, bottom: 6),
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: cs.onSurface.withAlpha(45),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 6, 12, 12),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: AppTheme.primaryBlue.withAlpha(28),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.person_add_alt_1_rounded,
                        color: AppTheme.primaryBlue,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Новый пользователь',
                            style: TextStyle(
                              color: cs.onSurface,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            'Сотрудник текущей организации',
                            style: TextStyle(
                              color: cs.onSurface.withAlpha(130),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: _isSaving ? null : () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),

              // Body
              Flexible(
                child: Form(
                  key: _formKey,
                  autovalidateMode: _submittedOnce
                      ? AutovalidateMode.onUserInteraction
                      : AutovalidateMode.disabled,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Inline error banner
                        if (_errorMessage != null)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            margin: const EdgeInsets.only(bottom: 14),
                            decoration: BoxDecoration(
                              color: AppTheme.errorRed.withAlpha(24),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: AppTheme.errorRed.withAlpha(80)),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(Icons.error_outline, color: AppTheme.errorRed, size: 20),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    _errorMessage!,
                                    style: const TextStyle(color: AppTheme.errorRed, fontSize: 13),
                                  ),
                                ),
                              ],
                            ),
                          ),

                        // Section 1: Role
                        _sectionLabel('РОЛЬ И ПРАВА ДОСТУПА'),
                        const SizedBox(height: 6),
                        Material(
                          color: cs.surface,
                          borderRadius: BorderRadius.circular(14),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: _isSaving ? null : _pickRole,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                              child: Row(
                                children: [
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: roleColor.withAlpha(28),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Icon(_roleIcon(_selectedRole), color: roleColor, size: 20),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _selectedRole.title,
                                          style: TextStyle(
                                            color: cs.onSurface,
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          _roleDescription(_selectedRole),
                                          style: TextStyle(
                                            color: cs.onSurface.withAlpha(135),
                                            fontSize: 12,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Icon(Icons.unfold_more, color: cs.onSurface.withAlpha(110), size: 20),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),

                        // Section 2: Credentials
                        _sectionLabel('УЧЁТНЫЕ ДАННЫЕ'),
                        const SizedBox(height: 6),
                        _groupCard(cs, [
                          _buildInput(
                            controller: _usernameCtrl,
                            label: 'Логин *',
                            hint: 'например, ivanov',
                            icon: Icons.alternate_email,
                            textInputAction: TextInputAction.next,
                            autocapitalize: false,
                            validator: (v) {
                              final t = v?.trim() ?? '';
                              if (t.isEmpty) return 'Укажите логин';
                              if (t.length < 3) return 'Минимум 3 символа';
                              if (t.contains(' ')) return 'Логин не должен содержать пробелы';
                              return null;
                            },
                          ),
                          _groupDivider(cs),
                          _buildInput(
                            controller: _emailCtrl,
                            label: 'Email *',
                            hint: 'user@company.ru',
                            icon: Icons.mail_outline,
                            keyboardType: TextInputType.emailAddress,
                            textInputAction: TextInputAction.next,
                            autocapitalize: false,
                            validator: (v) {
                              final t = v?.trim() ?? '';
                              if (t.isEmpty) return 'Укажите Email';
                              if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(t)) {
                                return 'Некорректный формат Email';
                              }
                              return null;
                            },
                          ),
                          _groupDivider(cs),
                          _buildInput(
                            controller: _passwordCtrl,
                            label: 'Пароль *',
                            hint: 'Минимум 8 символов (латиница + цифра)',
                            icon: Icons.lock_outline,
                            keyboardType: TextInputType.visiblePassword,
                            textInputAction: TextInputAction.next,
                            obscure: _obscurePassword,
                            autocapitalize: false,
                            suffix: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_passwordCtrl.text.isNotEmpty)
                                  IconButton(
                                    icon: const Icon(Icons.copy_rounded, size: 18),
                                    tooltip: 'Скопировать пароль',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _copyPassword,
                                  ),
                                IconButton(
                                  icon: Icon(
                                    _obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                                    size: 19,
                                  ),
                                  tooltip: _obscurePassword ? 'Показать' : 'Скрыть',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                                ),
                              ],
                            ),
                            validator: (v) {
                              final p = v ?? '';
                              if (p.isEmpty) return 'Укажите пароль';
                              if (p.length < 8) return 'Минимум 8 символов';
                              if (!RegExp(r'[a-zA-Z]').hasMatch(p)) return 'Добавьте хотя бы одну латинскую букву';
                              if (!RegExp(r'\d').hasMatch(p)) return 'Добавьте хотя бы одну цифру';
                              return null;
                            },
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                _reqChip('≥ 8 симв.', _passMinLen),
                                _reqChip('Латиница', _passHasLatin),
                                _reqChip('Цифра', _passHasDigit),
                                InkWell(
                                  onTap: _isSaving ? null : _generatePassword,
                                  borderRadius: BorderRadius.circular(8),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: AppTheme.primaryBlue.withAlpha(25),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.auto_fix_high, size: 13, color: AppTheme.primaryBlue),
                                        SizedBox(width: 4),
                                        Text(
                                          'Сгенерировать',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: AppTheme.primaryBlue,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ]),
                        const SizedBox(height: 18),

                        // Section 3: Personal info (optional)
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _sectionLabel('ЛИЧНЫЕ ДАННЫЕ'),
                            Text(
                              'необязательно',
                              style: TextStyle(
                                fontSize: 11,
                                color: cs.onSurface.withAlpha(105),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        _groupCard(cs, [
                          IntrinsicHeight(
                            child: Row(
                              children: [
                                Expanded(
                                  child: _buildInput(
                                    controller: _lastNameCtrl,
                                    label: 'Фамилия',
                                    icon: Icons.badge_outlined,
                                    keyboardType: TextInputType.name,
                                    textInputAction: TextInputAction.next,
                                  ),
                                ),
                                VerticalDivider(width: 1, color: cs.onSurface.withAlpha(18)),
                                Expanded(
                                  child: _buildInput(
                                    controller: _firstNameCtrl,
                                    label: 'Имя',
                                    keyboardType: TextInputType.name,
                                    textInputAction: TextInputAction.next,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          _groupDivider(cs),
                          _buildInput(
                            controller: _middleNameCtrl,
                            label: 'Отчество',
                            icon: Icons.person_outline,
                            keyboardType: TextInputType.name,
                            textInputAction: TextInputAction.next,
                          ),
                          _groupDivider(cs),
                          _buildInput(
                            controller: _phoneCtrl,
                            label: 'Телефон',
                            hint: '+7 999 123-45-67',
                            icon: Icons.phone_outlined,
                            keyboardType: TextInputType.phone,
                            textInputAction: TextInputAction.next,
                            autocapitalize: false,
                            validator: (v) {
                              final norm = normalizePhoneForRegister(v ?? '');
                              if (norm.isEmpty) return null;
                              if (!RegExp(r'^\+?[1-9]\d{6,14}$').hasMatch(norm)) {
                                return 'Укажите корректный номер (напр. +79991234567)';
                              }
                              return null;
                            },
                          ),
                          _groupDivider(cs),
                          _buildInput(
                            controller: _positionCtrl,
                            label: 'Должность',
                            hint: 'Инженер, бухгалтер...',
                            icon: Icons.work_outline,
                            textInputAction: TextInputAction.next,
                          ),
                          _groupDivider(cs),
                          _buildInput(
                            controller: _notesCtrl,
                            label: 'Заметки',
                            icon: Icons.notes_outlined,
                            keyboardType: TextInputType.multiline,
                            maxLines: 2,
                          ),
                        ]),
                      ],
                    ),
                  ),
                ),
              ),

              // Sticky submit footer (lifts cleanly above keyboard)
              Container(
                padding: EdgeInsets.fromLTRB(16, 12, 16, 14 + bottomInset),
                decoration: BoxDecoration(
                  color: theme.scaffoldBackgroundColor,
                  border: Border(top: BorderSide(color: cs.onSurface.withAlpha(18))),
                ),
                child: SafeArea(
                  top: false,
                  child: SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: FilledButton.icon(
                      onPressed: _isSaving ? null : _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.primaryBlue,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      icon: _isSaving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.check_rounded, size: 20),
                      label: Text(
                        _isSaving ? 'Создание...' : 'Создать пользователя',
                        style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: Theme.of(context).colorScheme.onSurface.withAlpha(135),
        ),
      ),
    );
  }

  Widget _groupCard(ColorScheme cs, List<Widget> children) {
    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }

  Widget _groupDivider(ColorScheme cs) {
    return Divider(height: 1, indent: 44, endIndent: 14, color: cs.onSurface.withAlpha(16));
  }

  Widget _reqChip(String label, bool ok) {
    final color = ok ? AppTheme.successGreen : Theme.of(context).colorScheme.onSurface.withAlpha(110);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(ok ? Icons.check_circle : Icons.radio_button_unchecked, size: 13, color: color),
        const SizedBox(width: 3),
        Text(label, style: TextStyle(fontSize: 11, color: color)),
      ],
    );
  }

  Widget _buildInput({
    required TextEditingController controller,
    required String label,
    String? hint,
    IconData? icon,
    TextInputType keyboardType = TextInputType.text,
    TextInputAction? textInputAction,
    bool obscure = false,
    bool autocapitalize = true,
    int maxLines = 1,
    Widget? suffix,
    String? Function(String?)? validator,
  }) {
    final cs = Theme.of(context).colorScheme;
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      obscureText: obscure,
      maxLines: obscure ? 1 : maxLines,
      autocorrect: autocapitalize,
      textCapitalization: autocapitalize ? TextCapitalization.words : TextCapitalization.none,
      style: TextStyle(color: cs.onSurface, fontSize: 15),
      validator: validator,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        hintStyle: TextStyle(color: cs.onSurface.withAlpha(80), fontSize: 14),
        labelStyle: TextStyle(color: cs.onSurface.withAlpha(140), fontSize: 14),
        prefixIcon: icon != null ? Icon(icon, size: 19, color: cs.onSurface.withAlpha(130)) : null,
        suffixIcon: suffix,
        border: InputBorder.none,
        contentPadding: EdgeInsets.symmetric(
          horizontal: icon != null ? 8 : 14,
          vertical: 12,
        ),
        errorStyle: const TextStyle(fontSize: 11.5),
      ),
    );
  }
}
