import 'package:universal_io/universal_io.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/api_models.dart';
import '../models/permission_key.dart';
import '../providers/auth_providers.dart';
import '../providers/connectivity_provider.dart';
import '../services/device_id_service.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';
import '../services/avatar_cache_service.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../utils/media_permission_helper.dart';
import '../utils/platform_info.dart';
import '../widgets/ios_ui.dart';
import '../widgets/user_avatar_widget.dart';
import '../widgets/logout_confirm.dart';
import 'account_deletion_screen.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  String? _deviceId;
  DeviceInfoData? _deviceInfo;
  Position? _lastPosition;

  @override
  void initState() {
    super.initState();
    final device = ref.read(deviceIdServiceProvider);
    _loadOptional(device.getDeviceId, (id) => _deviceId = id);
    _loadOptional(device.getDeviceInfo, (info) => _deviceInfo = info);
    _loadOptional(Geolocator.getLastKnownPosition, (pos) => _lastPosition = pos);
  }

  // У браузера может не быть GPS или доступа к хранилищу устройства.
  // Эти поля не должны задерживать или блокировать показ самого профиля.
  Future<void> _loadOptional<T>(
    Future<T> Function() load,
    ValueChanged<T> apply,
  ) async {
    final T value;
    try {
      value = await load();
    } catch (_) {
      return;
    }
    if (mounted) setState(() => apply(value));
  }

  Future<void> _showChangePasswordDialog() async {
    var oldPass = '';
    var newPass = '';
    var confirm = '';
    bool obscureOld = true;
    bool obscureNew = true;
    bool obscureConfirmation = true;
    bool saving = false;
    String? localError;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Смена пароля'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  onChanged: (value) => oldPass = value,
                  obscureText: obscureOld,
                  decoration: InputDecoration(
                    labelText: 'Текущий пароль',
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: obscureOld ? 'Показать текущий пароль' : 'Скрыть текущий пароль',
                      icon: Icon(obscureOld ? Icons.visibility : Icons.visibility_off, size: 18),
                      onPressed: () => setDlgState(() => obscureOld = !obscureOld),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  onChanged: (value) => newPass = value,
                  obscureText: obscureNew,
                  decoration: InputDecoration(
                    labelText: 'Новый пароль',
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: obscureNew ? 'Показать новый пароль' : 'Скрыть новый пароль',
                      icon: Icon(obscureNew ? Icons.visibility : Icons.visibility_off, size: 18),
                      onPressed: () => setDlgState(() => obscureNew = !obscureNew),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  onChanged: (value) => confirm = value,
                  obscureText: obscureConfirmation,
                  decoration: InputDecoration(
                    labelText: 'Подтвердите новый пароль',
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: obscureConfirmation ? 'Показать подтверждение' : 'Скрыть подтверждение',
                      icon: Icon(obscureConfirmation ? Icons.visibility : Icons.visibility_off, size: 18),
                      onPressed: () => setDlgState(() => obscureConfirmation = !obscureConfirmation),
                    ),
                  ),
                ),
                if (localError != null) ...[
                  const SizedBox(height: 10),
                  Text(localError!, style: TextStyle(color: AppTheme.red(ctx), fontSize: 12)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      if (oldPass.isEmpty || newPass.isEmpty || confirm.isEmpty) {
                        setDlgState(() => localError = oldPass.isEmpty
                            ? 'Введите текущий пароль'
                            : newPass.isEmpty
                                ? 'Введите новый пароль'
                                : 'Повторите новый пароль');
                        return;
                      }
                      if (newPass != confirm) {
                        setDlgState(() => localError = 'Новый пароль и подтверждение не совпадают');
                        return;
                      }
                      setDlgState(() {
                        saving = true;
                        localError = null;
                      });
                      try {
                        await ref.read(userServiceProvider).changeMyPassword(
                              oldPassword: oldPass,
                              newPassword: newPass,
                            );
                        if (!ctx.mounted) return;
                        Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: const Text('✅ Пароль успешно изменён'),
                              backgroundColor: AppTheme.green(context),
                            ),
                          );
                        }
                      } on DioException catch (e) {
                        if (!ctx.mounted) return;
                        final data = e.response?.data;
                        final detail = data is Map && data['detail'] != null
                            ? data['detail'].toString()
                            : (e.message ?? 'Ошибка смены пароля');
                        setDlgState(() {
                          saving = false;
                          localError = detail == 'Incorrect old password'
                              ? 'Неверный текущий пароль'
                              : detail;
                        });
                      } catch (e) {
                        if (!ctx.mounted) return;
                        setDlgState(() {
                          saving = false;
                          localError = e.toString();
                        });
                      }
                    },
              child: saving
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleLogout() async {
    // OFFLINE: предупреждает, если есть неотправленные изменения.
    final confirmed = await confirmLogout(context, ref);

    if (confirmed == true && mounted) {
      await ref.read(authProvider.notifier).logout();
      if (mounted) Navigator.pop(context);
    }
  }

  Future<void> _showFullscreenAvatar(APIUserResponse user) async {
    if (user.avatarUrl == null || user.avatarUrl!.isEmpty) {
      // Нет аватарки — сразу открываем пикер
      _pickAndUploadAvatar(user);
      return;
    }
    
    final fullUrl = AvatarCacheService.buildAvatarUrl(user.avatarUrl!);
    
    Navigator.of(context).push(
      PageRouteBuilder(
        opaque: false,
        barrierDismissible: true,
        barrierColor: Colors.black87,
        pageBuilder: (context, animation, secondaryAnimation) {
          return FadeTransition(
            opacity: animation,
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: GestureDetector(
                onTap: () => Navigator.pop(context),
                child: Center(
                  child: Hero(
                    tag: 'avatar_${user.id}',
                    child: CachedNetworkImage(
                      imageUrl: fullUrl,
                      fit: BoxFit.contain,
                      placeholder: (ctx, url) => const CircularProgressIndicator(color: Colors.white),
                      errorWidget: (ctx, url, err) => const Icon(Icons.error, color: Colors.white, size: 48),
                    ),
                  ),
                ),
              ),
              floatingActionButton: FloatingActionButton(
                mini: true,
                backgroundColor: Colors.white24,
                onPressed: () => Navigator.pop(context),
                child: const Icon(Icons.close, color: Colors.white),
              ),
              floatingActionButtonLocation: FloatingActionButtonLocation.endTop,
            ),
          );
        },
      ),
    );
  }

  Future<void> _pickAndUploadAvatar(APIUserResponse user) async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 80,
      );
      if (picked == null) return;

      final userService = ref.read(userServiceProvider);
      final avatarService = ref.read(avatarCacheServiceProvider);

      // Инвалидируем старый кеш
      if (user.avatarUrl != null) {
        await avatarService.invalidateAvatar(user.avatarUrl!);
      }

      final updatedUser = AppPlatform.isWeb
          ? await userService.uploadAvatarBytes(
              user.id,
              await picked.readAsBytes(),
              picked.name.isNotEmpty ? picked.name : 'avatar.jpg',
            )
          : await userService.uploadAvatar(
              user.id,
              File(picked.path),
            );

      // Инвалидируем новый URL тоже (чтобы перезагрузить)
      if (updatedUser.avatarUrl != null) {
        await avatarService.invalidateAvatar(updatedUser.avatarUrl!);
      }

      if (mounted) {
        ref.invalidate(currentUserProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Аватар обновлён'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        handleMediaPickerError(context, e, fallbackPrefix: 'Ошибка загрузки аватара');
      }
    }
  }

  String get _deviceName {
    // Используем реальную модель из DeviceInfoData, если доступна
    if (_deviceInfo != null) {
      return '${_deviceInfo!.deviceModel} (${_deviceInfo!.deviceOs})';
    }
    // Fallback — generic имена
    if (AppPlatform.isWeb) return 'Веб-браузер';
    if (AppPlatform.isIOS) return 'iPhone';
    if (AppPlatform.isAndroid) return 'Android';
    if (AppPlatform.isMacOS) return 'macOS';
    if (AppPlatform.isWindows) return 'Windows';
    if (AppPlatform.isLinux) return 'Linux';
    return 'Устройство';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Профиль'),
        actions: [
          TextButton(
            onPressed: _handleLogout,
            child: Text(
              'Выйти',
              style: TextStyle(
                color: AppTheme.red(context),
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      body: ref.watch(currentUserProvider).when(
        data: _buildContent,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stack) {
          final offline = ref.watch(isOfflineProvider);
          return IosEmptyState(
            icon: offline ? Icons.cloud_off_rounded : Icons.error_outline_rounded,
            iconColor: offline ? AppTheme.orange(context) : AppTheme.red(context),
            title: offline
                ? 'На устройстве нет сохранённого профиля'
                : 'Не удалось загрузить профиль',
            subtitle: offline ? 'Подключитесь к сети, чтобы загрузить данные.' : null,
            action: FilledButton(
              onPressed: () => ref.invalidate(currentUserProvider),
              child: const Text('Повторить'),
            ),
          );
        },
      ),
    );
  }

  Widget _buildContent(APIUserResponse user) {
    final offline = ref.watch(isOfflineProvider);
    final role = user.role;
    final fio = _buildFIO(user);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);

    return Align(
      alignment: Alignment.topCenter,
      child: IosAdaptiveBody(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 40),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Hero Avatar & Name ──
              IosGlassCard(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
                child: Column(
                  children: [
                    Center(
                      child: Stack(
                        children: [
                          GestureDetector(
                            onTap: () => _showFullscreenAvatar(user),
                            child: Hero(
                              tag: 'avatar_${user.id}',
                              child: UserAvatarWidget(
                                avatarUrl: user.avatarUrl,
                                displayName: fio.isNotEmpty ? fio : user.username,
                                userId: user.id,
                                radius: 44,
                              ),
                            ),
                          ),
                          if (!offline)
                            Positioned(
                              bottom: 0,
                              right: 0,
                              child: GestureDetector(
                                onTap: () => _pickAndUploadAvatar(user),
                                child: Container(
                                  padding: const EdgeInsets.all(6),
                                  decoration: BoxDecoration(
                                    color: accent,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Theme.of(context).colorScheme.surface,
                                      width: 2.5,
                                    ),
                                  ),
                                  child: const Icon(Icons.camera_alt_rounded,
                                      color: Colors.white, size: 14),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      fio.isNotEmpty ? fio : user.username,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      user.position?.isNotEmpty == true
                          ? '${user.username} · ${user.position}'
                          : user.username,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: onSurface.withAlpha(145),
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 10),
                    IosStatusPill(
                      label: role.title,
                      color: accent,
                      icon: Icons.verified_user_rounded,
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 22),

              // ── Учетная запись ──
              IosGroupedSection(
                header: 'Учётная запись',
                dividerIndent: 16,
                children: [
                  IosDetailRow(label: 'Логин', value: user.username),
                  if (fio.isNotEmpty) IosDetailRow(label: 'ФИО', value: fio),
                  if (user.position != null && user.position!.isNotEmpty)
                    IosDetailRow(label: 'Должность', value: user.position!),
                  IosDetailRow(label: 'Роль', value: role.title, valueColor: accent),
                ],
              ),

              const SizedBox(height: 22),

              // ── Устройство ──
              IosGroupedSection(
                header: 'Устройство',
                dividerIndent: 16,
                children: [
                  IosDetailRow(label: 'Модель', value: _deviceName),
                  if (_deviceInfo != null)
                    IosDetailRow(label: 'Тип', value: _deviceInfo!.deviceType),
                  _buildDeviceIdRow(),
                ],
              ),

              // ── Последнее местонахождение ──
              if (_lastPosition != null) ...[
                const SizedBox(height: 22),
                const IosSectionHeader('Последнее местонахождение'),
                _buildLocationCard(),
              ],

              const SizedBox(height: 22),

              // ── Ваши права и доступ ──
              Builder(builder: (context) {
                final perms = ref.watch(permissionStateProvider);
                if (!perms.isLoaded) {
                  return IosGroupedSection(
                    header: 'Ваши права и доступ',
                    dividerIndent: 16,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Icon(Icons.cloud_off_rounded,
                                  size: 18, color: AppTheme.red(context)),
                              const SizedBox(width: 10),
                              const Expanded(
                                child: Text(
                                  'Список прав появится после синхронизации',
                                  style: TextStyle(fontSize: 14),
                                ),
                              ),
                            ]),
                            if (!offline) ...[
                              const SizedBox(height: 10),
                              FilledButton.tonalIcon(
                                onPressed: () => ref
                                    .read(permissionStateProvider.notifier)
                                    .loadFromServer(),
                                icon: const Icon(Icons.refresh_rounded, size: 18),
                                label: const Text('Загрузить права'),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  );
                }
                final orgFn = ref.watch(currentOrganizationFunctionProvider);
                return IosGroupedSection(
                  header: 'Ваши права и доступ',
                  dividerIndent: 16,
                  children: [
                    _buildPermissionRow('Просмотр инцидентов',
                        perms.hasPermission(PermissionKey.incidentRead)),
                    _buildPermissionRow('Создание инцидентов',
                        perms.hasPermission(PermissionKey.incidentCreate)),
                    _buildPermissionRow('Редактирование инцидентов',
                        perms.hasPermission(PermissionKey.incidentUpdate)),
                    _buildPermissionRow('Удаление инцидентов',
                        perms.hasPermission(PermissionKey.incidentDelete)),
                    if (orgFn.hasRso)
                      _buildPermissionRow('Создание котельных',
                          perms.hasPermission(PermissionKey.boilerHouseCreate)),
                    _buildPermissionRow('Управление пользователями',
                        perms.hasPermission(PermissionKey.userManagePermissions)),
                  ],
                );
              }),

              const SizedBox(height: 22),

              // ── Безопасность и выход ──
              IosGroupedSection(
                header: 'Безопасность',
                children: [
                  IosNavTile(
                    icon: Icons.lock_reset_rounded,
                    iconColor: accent,
                    title: 'Сменить пароль',
                    subtitle: offline
                        ? 'Требуется интернет'
                        : 'Обновить пароль входа в систему',
                    showChevron: !offline,
                    onTap: offline ? null : _showChangePasswordDialog,
                  ),
                  IosNavTile(
                    icon: Icons.person_remove_outlined,
                    iconColor: AppTheme.red(context),
                    title: 'Удаление аккаунта',
                    subtitle: offline
                        ? 'Требуется интернет'
                        : 'Деактивировать и удалить учётную запись',
                    showChevron: !offline,
                    onTap: offline ? null : () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const AccountDeletionScreen(),
                        ),
                      );
                    },
                  ),
                  IosNavTile(
                    icon: Icons.logout_rounded,
                    iconColor: AppTheme.red(context),
                    title: 'Выйти из аккаунта',
                    isDestructive: true,
                    showChevron: false,
                    onTap: _handleLogout,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _buildFIO(APIUserResponse user) {
    final parts = [
      user.lastName,
      user.firstName,
      user.middleName,
    ].where((s) => s != null && s.trim().isNotEmpty).map((s) => s!.trim());
    if (parts.isNotEmpty) return parts.join(' ');
    if (user.fullName != null && user.fullName!.trim().isNotEmpty) {
      return user.fullName!.trim();
    }
    return '';
  }

  Widget _buildDeviceIdRow() {
    final rawId = _deviceId?.trim();
    final hasId = rawId != null && rawId.isNotEmpty;
    final displayId = hasId ? rawId : 'Не определён';
    String shortId = displayId;
    if (hasId && displayId.length > 24) {
      shortId =
          '${displayId.substring(0, 12)}…${displayId.substring(displayId.length - 12)}';
    }
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return InkWell(
      onTap: !hasId
          ? null
          : () async {
              try {
                await Clipboard.setData(ClipboardData(text: rawId));
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Device ID скопирован'),
                    duration: Duration(seconds: 2),
                  ),
                );
              } catch (_) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: const Text('Не удалось скопировать Device ID'),
                    backgroundColor: AppTheme.red(context),
                  ),
                );
              }
            },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Text('Device ID',
                style: TextStyle(color: onSurface.withAlpha(145), fontSize: 14.5)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                shortId,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: hasId ? onSurface : onSurface.withAlpha(120),
                  fontSize: 13,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (hasId) ...[
              const SizedBox(width: 8),
              Icon(Icons.copy_rounded, color: AppTheme.accent(context), size: 17),
            ],
          ],
        ),
      ),
    );
  }

  /// Карточка «Последнее местонахождение» — тап открывает 2ГИС
  Widget _buildLocationCard() {
    final pos = _lastPosition!;
    final coordText = '${pos.latitude.toStringAsFixed(4)}, ${pos.longitude.toStringAsFixed(4)}';
    final timeText = TimeOfDay.fromDateTime(pos.timestamp).format(context);

    return IosGroupedSection(
      dividerIndent: 44,
      children: [
        IosDetailRow(
          icon: Icons.location_on_rounded,
          iconColor: AppTheme.red(context),
          label: 'Координаты',
          value: '$coordText · $timeText',
          onTap: () => _open2GIS(pos.latitude, pos.longitude),
        ),
        IosDetailRow(
          icon: Icons.phone_iphone_rounded,
          iconColor: AppTheme.accent(context),
          label: 'Устройство',
          value: _deviceInfo != null
              ? '${_deviceInfo!.deviceModel} (${_deviceInfo!.deviceOs})'
              : '—',
        ),
      ],
    );
  }

  /// Открывает координаты в 2ГИС.
  /// ВАЖНО: 2ГИС использует порядок "долгота, широта" в URL.
  Future<void> _open2GIS(double latitude, double longitude) async {
    final deepLink = Uri.parse('dgis://2gis.ru/geo/$longitude,$latitude');
    final webFallback = Uri.parse('https://2gis.ru/geo/$longitude,$latitude');

    try {
      final launched = await launchUrl(deepLink, mode: LaunchMode.externalApplication);
      if (!launched) {
        await launchUrl(webFallback, mode: LaunchMode.externalApplication);
      }
    } catch (_) {
      await launchUrl(webFallback, mode: LaunchMode.externalApplication);
    }
  }

  Widget _buildPermissionRow(String label, bool allowed) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 14.5,
              ),
            ),
          ),
          IosStatusPill(
            label: allowed ? 'Разрешено' : 'Запрещено',
            color: allowed ? AppTheme.green(context) : AppTheme.red(context),
          ),
        ],
      ),
    );
  }
}
