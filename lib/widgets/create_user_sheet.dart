import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/api_models.dart';
import '../models/user_role.dart';
import '../services/realtime_event_bus.dart';
import '../providers/user_presence_provider.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'live_conflict_guard.dart';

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

/// Переводит типичные ошибки API создания/обновления пользователей и жильцов
/// в понятный русский текст.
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
      final rawDetail = data['detail'];
      if (rawDetail is List && rawDetail.isNotEmpty) {
        final parts = rawDetail.whereType<Map>().map((e) {
          final msg = e['msg']?.toString() ?? '';
          return msg.replaceFirst(RegExp(r'^Value error,\s*'), '');
        }).where((s) => s.isNotEmpty);
        if (parts.isNotEmpty) return parts.join('\n');
      }
      final detail = rawDetail?.toString() ?? '';
      if (detail.isNotEmpty) {
        final lower = detail.toLowerCase();
        if (lower.contains('username already registered') ||
            lower.contains('username already exists') ||
            lower.contains('username_already_taken')) {
          return 'Такой логин уже занят. Укажите другой логин.';
        }
        if (lower.contains('email already registered') ||
            lower.contains('email already exists') ||
            lower.contains('email_already_taken')) {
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

// ═════════════════════════════════════════════════════════════════════════════
// Общие iOS-примитивы для модальных форм (сотрудники и жильцы)
// ═════════════════════════════════════════════════════════════════════════════

/// Единая оболочка modal bottom sheet в стиле iOS 27.2.1:
/// ограничение 640px, скругление сверху, `IosSheetHeader`, скроллируемое тело
/// и липкая кнопка отправки, поднимающаяся над клавиатурой.
class IosFormSheetShell extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData icon;
  final Color? iconColor;
  final bool isSaving;
  final VoidCallback? onClose;
  final Widget body;
  final String submitLabel;
  final String savingLabel;
  final IconData submitIcon;
  final Color? submitColor;
  final bool canSubmit;
  final VoidCallback onSubmit;

  const IosFormSheetShell({
    super.key,
    required this.title,
    this.subtitle,
    required this.icon,
    this.iconColor,
    required this.isSaving,
    this.canSubmit = true,
    this.onClose,
    required this.body,
    required this.submitLabel,
    required this.savingLabel,
    this.submitIcon = Icons.check_rounded,
    this.submitColor,
    required this.onSubmit,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final accent = submitColor ?? AppTheme.accent(context);

    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 640,
          maxHeight: MediaQuery.of(context).size.height * 0.92,
        ),
        child: Container(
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
                title: title,
                subtitle: subtitle,
                icon: icon,
                iconColor: iconColor ?? AppTheme.accent(context),
                closeEnabled: !isSaving,
                onClose: isSaving ? null : (onClose ?? () => Navigator.pop(context)),
              ),
              Flexible(child: body),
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
                      onPressed: (isSaving || !canSubmit) ? null : onSubmit,
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: isSaving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Icon(submitIcon, size: 20),
                      label: Text(
                        isSaving ? savingLabel : submitLabel,
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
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
}

/// Inline-баннер ошибки внутри формы.
class IosFormErrorBanner extends StatelessWidget {
  final String message;

  const IosFormErrorBanner({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: red.withAlpha(24),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: red.withAlpha(80)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, color: red, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: red, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

/// Заголовок секции формы (с опциональным правым виджетом или подписью).
class IosFormSectionLabel extends StatelessWidget {
  final String text;
  final String? trailingHint;
  final Widget? trailing;

  const IosFormSectionLabel(
    this.text, {
    super.key,
    this.trailingHint,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final header = IosSectionHeader(
      text,
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 2),
    );
    if (trailing == null && trailingHint == null) return header;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Flexible(child: header),
        if (trailing != null)
          trailing!
        else if (trailingHint != null)
          Text(
            trailingHint!,
            style: TextStyle(
              fontSize: 11,
              color: cs.onSurface.withAlpha(105),
            ),
          ),
      ],
    );
  }
}

/// Сгруппированная стеклянная карточка полей ввода.
class IosFormGroupCard extends StatelessWidget {
  final List<Widget> children;

  const IosFormGroupCard({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return IosGlassCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }
}

/// Разделитель между полями внутри [IosFormGroupCard].
class IosFormGroupDivider extends StatelessWidget {
  final double indent;

  const IosFormGroupDivider({super.key, this.indent = 44});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Divider(
      height: 1,
      indent: indent,
      endIndent: 14,
      color: cs.onSurface.withAlpha(16),
    );
  }
}

/// Единое безрамочное текстовое поле внутри [IosFormGroupCard].
class IosFormInput extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final String? hint;
  final IconData? icon;
  final TextInputType keyboardType;
  final TextInputAction? textInputAction;
  final bool obscure;
  final bool autocapitalize;
  final int maxLines;
  final Widget? suffix;
  final List<TextInputFormatter>? inputFormatters;
  final String? Function(String?)? validator;

  const IosFormInput({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.icon,
    this.keyboardType = TextInputType.text,
    this.textInputAction,
    this.obscure = false,
    this.autocapitalize = true,
    this.maxLines = 1,
    this.suffix,
    this.inputFormatters,
    this.validator,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      obscureText: obscure,
      maxLines: obscure ? 1 : maxLines,
      autocorrect: autocapitalize,
      textCapitalization:
          autocapitalize ? TextCapitalization.words : TextCapitalization.none,
      inputFormatters: inputFormatters,
      style: TextStyle(color: cs.onSurface, fontSize: 15),
      validator: validator,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        hintStyle: TextStyle(color: cs.onSurface.withAlpha(80), fontSize: 14),
        labelStyle: TextStyle(color: cs.onSurface.withAlpha(140), fontSize: 14),
        prefixIcon: icon != null
            ? Icon(icon, size: 19, color: cs.onSurface.withAlpha(130))
            : null,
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

/// Поле пароля с копированием, переключением видимости, чипами требований и генератором.
class IosPasswordFieldBlock extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final bool obscure;
  final bool isSaving;
  final TextInputAction textInputAction;
  final VoidCallback onToggleObscure;
  final VoidCallback onGenerate;
  final VoidCallback onCopy;

  const IosPasswordFieldBlock({
    super.key,
    required this.controller,
    this.label = 'Пароль *',
    required this.obscure,
    required this.isSaving,
    this.textInputAction = TextInputAction.next,
    required this.onToggleObscure,
    required this.onGenerate,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final text = controller.text;
    final passMinLen = text.length >= 8;
    final passHasLatin = RegExp(r'[a-zA-Z]').hasMatch(text);
    final passHasDigit = RegExp(r'\d').hasMatch(text);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IosFormInput(
          controller: controller,
          label: label,
          hint: 'Минимум 8 символов (латиница + цифра)',
          icon: Icons.lock_outline,
          keyboardType: TextInputType.visiblePassword,
          textInputAction: textInputAction,
          obscure: obscure,
          autocapitalize: false,
          suffix: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (text.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  tooltip: 'Скопировать пароль',
                  visualDensity: VisualDensity.compact,
                  onPressed: onCopy,
                ),
              IconButton(
                icon: Icon(
                  obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 19,
                ),
                tooltip: obscure ? 'Показать' : 'Скрыть',
                visualDensity: VisualDensity.compact,
                onPressed: onToggleObscure,
              ),
            ],
          ),
          validator: (v) {
            final p = v ?? '';
            if (p.isEmpty) return 'Укажите пароль';
            if (p.length < 8) return 'Минимум 8 символов';
            if (!RegExp(r'[a-zA-Z]').hasMatch(p)) {
              return 'Добавьте хотя бы одну латинскую букву';
            }
            if (!RegExp(r'\d').hasMatch(p)) {
              return 'Добавьте хотя бы одну цифру';
            }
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
              _reqChip(context, '≥ 8 симв.', passMinLen),
              _reqChip(context, 'Латиница', passHasLatin),
              _reqChip(context, 'Цифра', passHasDigit),
              InkWell(
                onTap: isSaving ? null : onGenerate,
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: accent.withAlpha(25),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.auto_fix_high, size: 13, color: accent),
                      const SizedBox(width: 4),
                      Text(
                        'Сгенерировать',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: accent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _reqChip(BuildContext context, String label, bool ok) {
    final color = ok
        ? AppTheme.green(context)
        : Theme.of(context).colorScheme.onSurface.withAlpha(110);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          ok ? Icons.check_circle : Icons.radio_button_unchecked,
          size: 13,
          color: color,
        ),
        const SizedBox(width: 3),
        Text(label, style: TextStyle(fontSize: 11, color: color)),
      ],
    );
  }
}

/// Общие валидаторы полей учётной записи (единые для сотрудников и жильцов).
String? validateFormUsername(String? v) {
  final t = v?.trim() ?? '';
  if (t.isEmpty) return 'Укажите логин';
  if (t.length < 3) return 'Минимум 3 символа';
  if (t.contains(' ')) return 'Логин не должен содержать пробелы';
  return null;
}

String? validateFormEmail(String? v) {
  final t = v?.trim() ?? '';
  if (t.isEmpty) return 'Укажите Email';
  if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(t)) {
    return 'Некорректный формат Email';
  }
  return null;
}

String? validateFormOptionalPhone(String? v) {
  final norm = normalizePhoneForRegister(v ?? '');
  if (norm.isEmpty) return null;
  if (!RegExp(r'^\+?[1-9]\d{6,14}$').hasMatch(norm)) {
    return 'Укажите корректный номер (напр. +79991234567)';
  }
  return null;
}

// ═════════════════════════════════════════════════════════════════════════════
// Хелперы ролей сотрудников (общие для CreateUserSheet и EditUserSheet)
// ═════════════════════════════════════════════════════════════════════════════

IconData _userRoleIcon(UserRole role) {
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

Color _userRoleColor(BuildContext context, UserRole role) {
  return switch (role) {
    UserRole.admin => AppTheme.red(context),
    UserRole.manager => AppTheme.orange(context),
    UserRole.dispatcher => Colors.purpleAccent,
    UserRole.officeWorker => Colors.indigoAccent,
    UserRole.operatorUser => Colors.teal,
    UserRole.viewer => AppTheme.accent(context),
    UserRole.guest => Colors.blueGrey,
  };
}

String _userRoleDescription(UserRole role) {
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

Future<UserRole?> _pickUserRoleSheet(
  BuildContext context,
  UserRole currentRole,
) {
  return showModalBottomSheet<UserRole>(
    context: context,
    showDragHandle: false,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IosSheetHeader(
            title: 'Выберите роль сотрудника',
            icon: Icons.admin_panel_settings_rounded,
            iconColor: AppTheme.accent(ctx),
            onClose: () => Navigator.pop(ctx),
          ),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: UserRole.values.length,
              separatorBuilder: (_, _) => const Divider(height: 1, indent: 64),
              itemBuilder: (_, i) {
                final role = UserRole.values[i];
                final selected = role == currentRole;
                final color = _userRoleColor(ctx, role);
                return ListTile(
                  leading: IosSquircleIcon(
                    icon: _userRoleIcon(role),
                    color: color,
                    size: 36,
                  ),
                  title: Text(
                    role.title,
                    style: TextStyle(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                  subtitle: Text(
                    _userRoleDescription(role),
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: selected
                      ? Icon(Icons.check_rounded, color: AppTheme.accent(ctx))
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
}

Widget _buildRoleSelectorCard(
  BuildContext context, {
  required UserRole selectedRole,
  required bool enabled,
  required VoidCallback onTap,
}) {
  final cs = Theme.of(context).colorScheme;
  final roleColor = _userRoleColor(context, selectedRole);
  return IosGlassCard(
    onTap: enabled ? onTap : null,
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    child: Row(
      children: [
        IosSquircleIcon(
          icon: _userRoleIcon(selectedRole),
          color: roleColor,
          size: 38,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                selectedRole.title,
                style: TextStyle(
                  color: cs.onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                _userRoleDescription(selectedRole),
                style: TextStyle(
                  color: cs.onSurface.withAlpha(135),
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
        Icon(
          Icons.unfold_more_rounded,
          color: cs.onSurface.withAlpha(110),
          size: 20,
        ),
      ],
    ),
  );
}

// ═════════════════════════════════════════════════════════════════════════════
// 1. Создание пользователя (CreateUserSheet)
// ═════════════════════════════════════════════════════════════════════════════

// Закрытие через крестик и системную кнопку блокируется только на время
// записи сотрудника. Перетаскивание модального листа обходит PopScope,
// поэтому в этих двух формах оно отключено на уровне маршрута.
Widget _guardEmployeeForm(IosFormSheetShell sheet) => PopScope(
  canPop: !sheet.isSaving,
  child: ExcludeFocus(
    excluding: sheet.isSaving,
    child: AbsorbPointer(absorbing: sheet.isSaving, child: sheet),
  ),
);

/// Открывает современную форму создания сотрудника в виде modal bottom sheet.
/// Возвращает логин созданного пользователя или `null` при отмене.
Future<String?> showCreateUserSheet(BuildContext context) {
  return showModalBottomSheet<String?>(
    context: context,
    isScrollControlled: true,
    enableDrag: false,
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
  final _scroll = ScrollController();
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
    _scroll.dispose();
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

  Future<void> _pickRole() async {
    final picked = await _pickUserRoleSheet(context, _selectedRole);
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
    if (_isSaving) return;
    setState(() {
      _submittedOnce = true;
      _errorMessage = null;
    });
    if (!_formKey.currentState!.validate()) return;

    final username = _usernameCtrl.text.trim();
    final email = _emailCtrl.text.trim();
    final password = _passwordCtrl.text;
    final phoneNormalized = normalizePhoneForRegister(_phoneCtrl.text);

    FocusScope.of(context).unfocus();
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
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);

    return _guardEmployeeForm(IosFormSheetShell(
      title: 'Новый пользователь',
      subtitle: 'Сотрудник текущей организации',
      icon: Icons.person_add_alt_1_rounded,
      iconColor: accent,
      isSaving: _isSaving,
      submitLabel: 'Создать пользователя',
      savingLabel: 'Создание...',
      onSubmit: _submit,
      body: Form(
        key: _formKey,
        autovalidateMode: _submittedOnce
            ? AutovalidateMode.onUserInteraction
            : AutovalidateMode.disabled,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_errorMessage != null)
                IosFormErrorBanner(message: _errorMessage!),

              // Section 1: Role
              const IosFormSectionLabel('РОЛЬ И ПРАВА ДОСТУПА'),
              const SizedBox(height: 6),
              _buildRoleSelectorCard(
                context,
                selectedRole: _selectedRole,
                enabled: !_isSaving,
                onTap: _pickRole,
              ),
              const SizedBox(height: 18),

              // Section 2: Credentials
              const IosFormSectionLabel('УЧЁТНЫЕ ДАННЫЕ'),
              const SizedBox(height: 6),
              IosFormGroupCard(
                children: [
                  IosFormInput(
                    controller: _usernameCtrl,
                    label: 'Логин *',
                    hint: 'например, ivanov',
                    icon: Icons.alternate_email,
                    textInputAction: TextInputAction.next,
                    autocapitalize: false,
                    validator: validateFormUsername,
                  ),
                  const IosFormGroupDivider(),
                  IosFormInput(
                    controller: _emailCtrl,
                    label: 'Email *',
                    hint: 'user@company.ru',
                    icon: Icons.mail_outline,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    autocapitalize: false,
                    validator: validateFormEmail,
                  ),
                  const IosFormGroupDivider(),
                  IosPasswordFieldBlock(
                    controller: _passwordCtrl,
                    obscure: _obscurePassword,
                    isSaving: _isSaving,
                    onToggleObscure: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                    onGenerate: _generatePassword,
                    onCopy: _copyPassword,
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // Section 3: Personal info (optional)
              const IosFormSectionLabel(
                'ЛИЧНЫЕ ДАННЫЕ',
                trailingHint: 'необязательно',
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
                    hint: '+7 999 123-45-67',
                    icon: Icons.phone_outlined,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    autocapitalize: false,
                    validator: validateFormOptionalPhone,
                  ),
                  const IosFormGroupDivider(),
                  IosFormInput(
                    controller: _positionCtrl,
                    label: 'Должность',
                    hint: 'Инженер, бухгалтер...',
                    icon: Icons.work_outline,
                    textInputAction: TextInputAction.next,
                  ),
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
    ));
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// 2. Редактирование пользователя (EditUserSheet) — единый UX/UI с CreateUserSheet
// ═════════════════════════════════════════════════════════════════════════════

/// Открывает форму редактирования сотрудника в едином iOS 27.2.1 стиле.
/// Возвращает обновлённого [APIUserResponse] или `null` при отмене.
Future<APIUserResponse?> showEditUserSheet(
  BuildContext context,
  APIUserResponse user,
) {
  return showModalBottomSheet<APIUserResponse?>(
    context: context,
    isScrollControlled: true,
    enableDrag: false,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => EditUserSheet(user: user),
  );
}

class EditUserSheet extends ConsumerStatefulWidget {
  final APIUserResponse user;

  const EditUserSheet({super.key, required this.user});

  @override
  ConsumerState<EditUserSheet> createState() => _EditUserSheetState();
}

class _EditUserSheetState extends ConsumerState<EditUserSheet> {
  final _formKey = GlobalKey<FormState>();
  final _scroll = ScrollController();
  late final TextEditingController _usernameCtrl;
  late final TextEditingController _emailCtrl;
  late final TextEditingController _lastNameCtrl;
  late final TextEditingController _firstNameCtrl;
  late final TextEditingController _middleNameCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _positionCtrl;
  late final TextEditingController _notesCtrl;

  late UserRole _selectedRole;
  late bool _canEditOffline;
  bool _isSaving = false;
  bool _submittedOnce = false;
  String? _errorMessage;
  late final LiveConflictController _conflictCtrl;
  bool _suppressDirty = false;
  late String _serverUsername;
  late String _serverEmail;
  late String _serverNotes;
  late UserRole _serverRole;
  late bool _serverCanEditOffline;

  @override
  void initState() {
    super.initState();
    final u = widget.user;
    _serverUsername = u.username;
    _serverEmail = u.email;
    _serverNotes = u.notes ?? '';
    _serverRole = u.role;
    _serverCanEditOffline = u.canEditOffline;

    _usernameCtrl = TextEditingController(text: u.username);
    _emailCtrl = TextEditingController(text: u.email);
    _lastNameCtrl = TextEditingController(text: u.lastName ?? '');
    _firstNameCtrl = TextEditingController(text: u.firstName ?? '');
    _middleNameCtrl = TextEditingController(text: u.middleName ?? '');
    _phoneCtrl = TextEditingController(text: u.phoneNumber ?? '');
    _positionCtrl = TextEditingController(text: u.position ?? '');
    _notesCtrl = TextEditingController(text: u.notes ?? '');
    _selectedRole = u.role;
    _canEditOffline = u.canEditOffline;

    _conflictCtrl = LiveConflictController(
      entityType: 'user',
      entityId: u.id,
      initialVersion: u.updatedAt,
      onSilentPatchCleanField: _applyCleanField,
      onAcceptServerData: _applyServerData,
      readCurrentValues: () => {
        'username': _usernameCtrl.text,
        'email': _emailCtrl.text,
        'last_name': _lastNameCtrl.text,
        'first_name': _firstNameCtrl.text,
        'middle_name': _middleNameCtrl.text,
        'phone_number': _phoneCtrl.text,
        'position': _positionCtrl.text,
        'notes': _notesCtrl.text,
        'role': _selectedRole.serverValue,
        'can_edit_offline': _canEditOffline,
      },
    )..attach(ref.read(realtimeEventBusProvider), ref: ref);
    _conflictCtrl.addListener(_onConflictStateChanged);

    _usernameCtrl.addListener(() {
      if (!_suppressDirty) _conflictCtrl.markDirty('username');
    });
    _emailCtrl.addListener(() {
      if (!_suppressDirty) _conflictCtrl.markDirty('email');
    });
    _lastNameCtrl.addListener(() {
      if (!_suppressDirty) _conflictCtrl.markDirty('last_name');
    });
    _firstNameCtrl.addListener(() {
      if (!_suppressDirty) _conflictCtrl.markDirty('first_name');
    });
    _middleNameCtrl.addListener(() {
      if (!_suppressDirty) _conflictCtrl.markDirty('middle_name');
    });
    _phoneCtrl.addListener(() {
      if (!_suppressDirty) _conflictCtrl.markDirty('phone_number');
    });
    _positionCtrl.addListener(() {
      if (!_suppressDirty) _conflictCtrl.markDirty('position');
    });
    _notesCtrl.addListener(() {
      if (!_suppressDirty) _conflictCtrl.markDirty('notes');
    });
  }

  void _onConflictStateChanged() {
    if (mounted) setState(() {});
  }

  void _applyCleanField(String field, dynamic value) {
    if (!mounted) return;
    _suppressDirty = true;
    try {
      switch (field) {
        case 'username':
          final s = value?.toString() ?? '';
          _serverUsername = s;
          _usernameCtrl.text = s;
          break;
        case 'email':
          final s = value?.toString() ?? '';
          _serverEmail = s;
          _emailCtrl.text = s;
          break;
        case 'last_name':
          _lastNameCtrl.text = value?.toString() ?? '';
          break;
        case 'first_name':
          _firstNameCtrl.text = value?.toString() ?? '';
          break;
        case 'middle_name':
          _middleNameCtrl.text = value?.toString() ?? '';
          break;
        case 'phone_number':
          _phoneCtrl.text = value?.toString() ?? '';
          break;
        case 'position':
          _positionCtrl.text = value?.toString() ?? '';
          break;
        case 'notes':
          final s = value?.toString() ?? '';
          _serverNotes = s;
          _notesCtrl.text = s;
          break;
        case 'role':
          if (value != null) {
            final parsed = UserRole.fromJson(value.toString());
            setState(() {
              _serverRole = parsed;
              _selectedRole = parsed;
            });
          }
          break;
        case 'can_edit_offline':
          if (value is bool) {
            setState(() {
              _serverCanEditOffline = value;
              _canEditOffline = value;
            });
          }
          break;
      }
    } finally {
      _suppressDirty = false;
    }
  }

  void _applyServerData(Map<String, dynamic> data) {
    for (final entry in data.entries) {
      _applyCleanField(entry.key, entry.value);
    }
    if (mounted) setState(() => _errorMessage = null);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _conflictCtrl.removeListener(_onConflictStateChanged);
    _conflictCtrl.dispose();
    _usernameCtrl.dispose();
    _emailCtrl.dispose();
    _lastNameCtrl.dispose();
    _firstNameCtrl.dispose();
    _middleNameCtrl.dispose();
    _phoneCtrl.dispose();
    _positionCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickRole() async {
    final picked = await _pickUserRoleSheet(context, _selectedRole);
    if (picked != null && mounted) {
      setState(() => _selectedRole = picked);
      _conflictCtrl.markDirty('role');
    }
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    if (!_conflictCtrl.canSave) return;
    setState(() {
      _submittedOnce = true;
      _errorMessage = null;
    });
    if (!_formKey.currentState!.validate()) return;

    final u = widget.user;
    final username = _usernameCtrl.text.trim();
    final email = _emailCtrl.text.trim();
    final phoneNormalized = normalizePhoneForRegister(_phoneCtrl.text);
    final notesTrimmed = _notesCtrl.text.trim();

    FocusScope.of(context).unfocus();
    setState(() => _isSaving = true);
    try {
      final updated = await ref.read(userServiceProvider).updateUserByAdmin(
            userId: u.id,
            username: username != _serverUsername ? username : null,
            email: email != _serverEmail ? email : null,
            lastName: _lastNameCtrl.text.trim(),
            firstName: _firstNameCtrl.text.trim(),
            middleName: _middleNameCtrl.text.trim(),
            phoneNumber: phoneNormalized,
            position: _positionCtrl.text.trim(),
            notes: notesTrimmed != _serverNotes ? notesTrimmed : null,
            role: _selectedRole != _serverRole ? _selectedRole.serverValue : null,
            canEditOffline:
                _canEditOffline != _serverCanEditOffline ? _canEditOffline : null,
            ifUnmodifiedSince: _conflictCtrl.baseVersion,
          );
      _conflictCtrl.resetDirty(newBaseVersion: updated.updatedAt);
      ref.read(usersWithPresenceProvider.notifier).refresh();
      if (mounted) Navigator.pop(context, updated);
    } catch (e) {
      if (_conflictCtrl.handleHttpConflict(e)) {
        if (mounted) {
          setState(() {
            _isSaving = false;
            _errorMessage = null;
          });
          if (_scroll.hasClients) _scroll.jumpTo(0);
        }
        return;
      }
      if (mounted) {
        setState(() {
          _isSaving = false;
          _errorMessage = formatRegisterError(e);
        });
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final u = widget.user;

    return _guardEmployeeForm(IosFormSheetShell(
      title: 'Редактировать пользователя',
      subtitle: '@${u.username}',
      icon: Icons.manage_accounts_rounded,
      iconColor: accent,
      isSaving: _isSaving,
      canSubmit: _conflictCtrl.canSave,
      submitLabel: 'Сохранить изменения',
      savingLabel: 'Сохранение...',
      onSubmit: _submit,
      body: Form(
        key: _formKey,
        autovalidateMode: _submittedOnce
            ? AutovalidateMode.onUserInteraction
            : AutovalidateMode.disabled,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LiveConflictBanner(
                controller: _conflictCtrl,
                entityLabel: 'Пользователь',
              ),
              if (_errorMessage != null)
                IosFormErrorBanner(message: _errorMessage!),

              // Section 1: Role & offline access
              const IosFormSectionLabel('РОЛЬ И ПРАВА ДОСТУПА'),
              const SizedBox(height: 6),
              _buildRoleSelectorCard(
                context,
                selectedRole: _selectedRole,
                enabled: !_isSaving,
                onTap: _pickRole,
              ),
              const SizedBox(height: 10),
              IosGlassCard(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    IosSquircleIcon(
                      icon: Icons.offline_bolt_rounded,
                      color: _canEditOffline
                          ? AppTheme.green(context)
                          : cs.onSurface.withAlpha(110),
                      size: 36,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Запись без интернета',
                            style: TextStyle(
                              color: cs.onSurface,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            'Чтение доступно в пределах прав сотрудника',
                            style: TextStyle(
                              color: cs.onSurface.withAlpha(135),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch.adaptive(
                      value: _canEditOffline,
                      activeThumbColor: AppTheme.accent(context),
                      onChanged: _isSaving
                          ? null
                          : (v) {
                              setState(() => _canEditOffline = v);
                              _conflictCtrl.markDirty('can_edit_offline');
                            },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // Section 2: Credentials
              const IosFormSectionLabel('УЧЁТНЫЕ ДАННЫЕ'),
              const SizedBox(height: 6),
              IosFormGroupCard(
                children: [
                  IosFormInput(
                    controller: _usernameCtrl,
                    label: 'Логин *',
                    hint: 'например, ivanov',
                    icon: Icons.alternate_email,
                    textInputAction: TextInputAction.next,
                    autocapitalize: false,
                    validator: validateFormUsername,
                  ),
                  const IosFormGroupDivider(),
                  IosFormInput(
                    controller: _emailCtrl,
                    label: 'Email *',
                    hint: 'user@company.ru',
                    icon: Icons.mail_outline,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    autocapitalize: false,
                    validator: validateFormEmail,
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // Section 3: Personal info
              const IosFormSectionLabel('ЛИЧНЫЕ ДАННЫЕ'),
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
                    hint: '+7 999 123-45-67',
                    icon: Icons.phone_outlined,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    autocapitalize: false,
                    validator: validateFormOptionalPhone,
                  ),
                  const IosFormGroupDivider(),
                  IosFormInput(
                    controller: _positionCtrl,
                    label: 'Должность',
                    hint: 'Инженер, бухгалтер...',
                    icon: Icons.work_outline,
                    textInputAction: TextInputAction.next,
                  ),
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
    ));
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// 3. Единый sheet смены пароля (для сотрудников и жильцов)
// ═════════════════════════════════════════════════════════════════════════════

/// Открывает форму смены пароля (для сотрудника или жильца) в едином iOS-стиле.
/// Возвращает `true`, если пароль успешно изменён.
Future<bool> showAdminChangePasswordSheet(
  BuildContext context, {
  required String subtitle,
  required Future<void> Function(String newPassword) onSave,
}) async {
  final res = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => AdminChangePasswordSheet(
      subtitle: subtitle,
      onSave: onSave,
    ),
  );
  return res == true;
}

class AdminChangePasswordSheet extends StatefulWidget {
  final String subtitle;
  final Future<void> Function(String newPassword) onSave;

  const AdminChangePasswordSheet({
    super.key,
    required this.subtitle,
    required this.onSave,
  });

  @override
  State<AdminChangePasswordSheet> createState() =>
      _AdminChangePasswordSheetState();
}

class _AdminChangePasswordSheetState extends State<AdminChangePasswordSheet> {
  final _formKey = GlobalKey<FormState>();
  final _passwordCtrl = TextEditingController();
  bool _obscure = true;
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
    _passwordCtrl.dispose();
    super.dispose();
  }

  void _generate() {
    _passwordCtrl.text = generateStrongPassword();
    setState(() => _obscure = false);
  }

  Future<void> _copy() async {
    if (_passwordCtrl.text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _passwordCtrl.text));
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

    setState(() => _isSaving = true);
    try {
      await widget.onSave(_passwordCtrl.text);
      if (mounted) Navigator.pop(context, true);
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
    final orange = AppTheme.orange(context);
    return IosFormSheetShell(
      title: 'Сменить пароль',
      subtitle: widget.subtitle,
      icon: Icons.vpn_key_rounded,
      iconColor: orange,
      isSaving: _isSaving,
      submitLabel: 'Сменить пароль',
      savingLabel: 'Сохранение...',
      submitColor: orange,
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
              if (_errorMessage != null)
                IosFormErrorBanner(message: _errorMessage!),
              const IosFormSectionLabel('НОВЫЙ ПАРОЛЬ'),
              const SizedBox(height: 6),
              IosFormGroupCard(
                children: [
                  IosPasswordFieldBlock(
                    controller: _passwordCtrl,
                    label: 'Новый пароль *',
                    obscure: _obscure,
                    isSaving: _isSaving,
                    textInputAction: TextInputAction.done,
                    onToggleObscure: () =>
                        setState(() => _obscure = !_obscure),
                    onGenerate: _generate,
                    onCopy: _copy,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
