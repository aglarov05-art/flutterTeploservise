import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/auth_providers.dart';
import '../services/chat_hidden_users_service.dart';
import '../services/saved_credentials_service.dart';
import '../services/secure_storage_service.dart';
import '../services/user_cache_service.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';

/// Экран самостоятельного удаления аккаунта (App Store Review Guideline 5.1.1(v)).
///
/// Требует ввода текущего пароля, объясняет последствия деактивации учётной записи,
/// вызывает `POST /api/v1/users/me/delete`, и после успеха завершает локальную сессию.
class AccountDeletionScreen extends ConsumerStatefulWidget {
  const AccountDeletionScreen({super.key});

  @override
  ConsumerState<AccountDeletionScreen> createState() =>
      _AccountDeletionScreenState();
}

class _AccountDeletionScreenState extends ConsumerState<AccountDeletionScreen> {
  final _passwordCtrl = TextEditingController();
  final _reasonCtrl = TextEditingController();
  bool _obscurePassword = true;
  bool _acknowledged = false;
  bool _submitting = false;
  String? _errorText;

  @override
  void dispose() {
    _passwordCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  String _mapError(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      final detail = data is Map && data['detail'] != null
          ? data['detail'].toString()
          : (error.message ?? 'Не удалось удалить аккаунт');
      final lower = detail.toLowerCase();
      if (lower.contains('incorrect password') ||
          lower.contains('неверный пароль')) {
        return 'Неверный текущий пароль';
      }
      if (lower.contains('last active admin') ||
          lower.contains('последнего администратора')) {
        return 'Нельзя удалить единственного активного администратора организации. Сначала назначьте другого администратора.';
      }
      return detail;
    }
    return 'Не удалось удалить аккаунт: $error';
  }

  Future<void> _submitDeletion() async {
    final password = _passwordCtrl.text;
    if (password.trim().isEmpty) {
      setState(() => _errorText = 'Введите текущий пароль для подтверждения');
      return;
    }
    if (!_acknowledged) {
      setState(() => _errorText = 'Подтвердите понимание последствий удаления');
      return;
    }

    final confirmed = await showIosConfirmDialog(
      context,
      title: 'Удалить аккаунт?',
      message:
          'Ваша учётная запись будет деактивирована, доступ к приложению прекратится, а локальная сессия будет завершена.',
      confirmLabel: 'Удалить аккаунт',
      isDestructive: true,
      icon: Icons.person_remove_rounded,
    );
    if (!confirmed || !mounted) return;

    setState(() {
      _submitting = true;
      _errorText = null;
    });

    try {
      final cachedUser = await UserCacheService.getCachedUser();
      final currentUsername = cachedUser?.username;
      await ref.read(userServiceProvider).deleteMyAccount(
            password: password,
            reason: _reasonCtrl.text,
          );
      // Полная локальная очистка ключей, сохранённых логинов и настроек приватности
      try {
        await ref
            .read(secureStorageServiceProvider)
            .clearAiDataConsents()
            .timeout(const Duration(seconds: 2));
        await ref.read(chatHiddenUsersProvider.notifier).clearAll();
        if (currentUsername != null && currentUsername.isNotEmpty) {
          final savedSvc = ref.read(savedCredentialsServiceProvider);
          final allCreds = await savedSvc
              .getAll()
              .timeout(const Duration(seconds: 2));
          for (final cred in allCreds) {
            if (cred.username == currentUsername) {
              await savedSvc
                  .delete(cred.serverId, cred.username)
                  .timeout(const Duration(seconds: 2));
            }
          }
        }
      } catch (_) {}
      await ref.read(authProvider.notifier).logout();
      if (!mounted) return;
      setState(() => _submitting = false);
      Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorText = _mapError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final muted = onSurface.withAlpha(165);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Удаление аккаунта'),
        centerTitle: true,
      ),
      body: GestureDetector(
        onTap: () => FocusScope.of(context).unfocus(),
        child: Align(
          alignment: Alignment.topCenter,
          child: IosAdaptiveBody(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  IosGlassCard(
                    tintColor: red,
                    padding: const EdgeInsets.all(18),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        IosSquircleIcon(
                          icon: Icons.warning_amber_rounded,
                          color: red,
                          size: 46,
                          iconSize: 24,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Удаление учётной записи',
                                style: TextStyle(
                                  color: onSurface,
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'После подтверждения аккаунт будет отключён и вы сразу выйдете из приложения.',
                                style: TextStyle(
                                  color: muted,
                                  fontSize: 13,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  IosGlassCard(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Что произойдёт при удалении:',
                          style: TextStyle(
                            color: onSurface,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '• Доступ к учётной записи и вход в приложение будут заблокированы.\n'
                          '• Локальные токены авторизации и активная сессия на устройстве будут удалены.\n'
                          '• Служебные записи управляющей компании (журнал кассы, заявки ЖКХ и аудит) сохраняются на сервере УК согласно требованиям учёта.\n'
                          '• Единственный активный администратор организации не может удалить свой аккаунт до назначения нового администратора.',
                          style: TextStyle(
                            color: onSurface.withAlpha(185),
                            fontSize: 13,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  IosGlassCard(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          key: const ValueKey('delete_account_password_field'),
                          controller: _passwordCtrl,
                          obscureText: _obscurePassword,
                          enabled: !_submitting,
                          decoration: InputDecoration(
                            labelText: 'Текущий пароль',
                            prefixIcon: const Icon(Icons.lock_outline_rounded),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscurePassword
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined,
                              ),
                              onPressed: () => setState(
                                () => _obscurePassword = !_obscurePassword,
                              ),
                            ),
                          ),
                          onChanged: (_) {
                            if (_errorText != null) {
                              setState(() => _errorText = null);
                            }
                          },
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const ValueKey('delete_account_reason_field'),
                          controller: _reasonCtrl,
                          enabled: !_submitting,
                          maxLines: 2,
                          decoration: const InputDecoration(
                            labelText: 'Причина (необязательно)',
                            hintText: 'Например, увольнение или смена должности',
                            prefixIcon: Icon(Icons.notes_rounded),
                          ),
                        ),
                        const SizedBox(height: 12),
                        CheckboxListTile(
                          key: const ValueKey('delete_account_ack_checkbox'),
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _acknowledged,
                          onChanged: _submitting
                              ? null
                              : (v) => setState(() {
                                    _acknowledged = v == true;
                                    _errorText = null;
                                  }),
                          title: const Text(
                            'Я понимаю, что потеряю доступ к аккаунту после удаления',
                            style: TextStyle(fontSize: 13.5),
                          ),
                        ),
                        if (_errorText != null) ...[
                          const SizedBox(height: 8),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: red.withAlpha(22),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: red.withAlpha(90)),
                            ),
                            child: Text(
                              _errorText!,
                              key: const ValueKey('delete_account_error_text'),
                              style: TextStyle(
                                color: red,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    height: 50,
                    child: FilledButton.icon(
                      key: const ValueKey('delete_account_submit_btn'),
                      onPressed: _submitting ? null : _submitDeletion,
                      style: FilledButton.styleFrom(
                        backgroundColor: red,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: _submitting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.delete_forever_rounded),
                      label: Text(
                        _submitting ? 'Удаление...' : 'Удалить мой аккаунт',
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
