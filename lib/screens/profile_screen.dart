import 'dart:io';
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
import '../services/auth_service.dart';
import '../services/device_id_service.dart';
import '../services/user_service.dart';
import '../services/avatar_cache_service.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../widgets/user_avatar_widget.dart';
import '../widgets/logout_confirm.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  APIUserResponse? _user;
  String? _deviceId;
  DeviceInfoData? _deviceInfo;
  Position? _lastPosition;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    try {
      final authService = ref.read(authServiceProvider);
      final deviceIdService = ref.read(deviceIdServiceProvider);

      final results = await Future.wait([
        authService.getCurrentUser(),
        deviceIdService.getDeviceId(),
        deviceIdService.getDeviceInfo(),
      ]);

      if (mounted) {
        setState(() {
          _user = results[0] as APIUserResponse;
          _deviceId = results[1] as String;
          _deviceInfo = results[2] as DeviceInfoData;
          _isLoading = false;
        });
      }
      
      // Загружаем GPS-координаты отдельно (может потребовать разрешений)
      try {
        final position = await Geolocator.getLastKnownPosition();
        if (mounted && position != null) {
          setState(() => _lastPosition = position);
        }
      } catch (_) {
        // GPS недоступен — не критично
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Ошибка загрузки профиля';
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _showChangePasswordDialog() async {
    final oldCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    bool obscureOld = true;
    bool obscureNew = true;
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
                  controller: oldCtrl,
                  obscureText: obscureOld,
                  decoration: InputDecoration(
                    labelText: 'Текущий пароль',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: IconButton(
                      icon: Icon(obscureOld ? Icons.visibility : Icons.visibility_off, size: 18),
                      onPressed: () => setDlgState(() => obscureOld = !obscureOld),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: newCtrl,
                  obscureText: obscureNew,
                  decoration: InputDecoration(
                    labelText: 'Новый пароль',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: IconButton(
                      icon: Icon(obscureNew ? Icons.visibility : Icons.visibility_off, size: 18),
                      onPressed: () => setDlgState(() => obscureNew = !obscureNew),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: confirmCtrl,
                  obscureText: obscureNew,
                  decoration: const InputDecoration(
                    labelText: 'Подтвердите новый пароль',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                if (localError != null) ...[
                  const SizedBox(height: 10),
                  Text(localError!, style: const TextStyle(color: AppTheme.errorRed, fontSize: 12)),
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
                      final oldPass = oldCtrl.text;
                      final newPass = newCtrl.text;
                      final confirm = confirmCtrl.text;
                      if (oldPass.isEmpty || newPass.isEmpty) {
                        setDlgState(() => localError = 'Заполните оба поля пароля');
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
                            const SnackBar(
                              content: Text('✅ Пароль успешно изменён'),
                              backgroundColor: AppTheme.successGreen,
                            ),
                          );
                        }
                      } on DioException catch (e) {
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
    oldCtrl.dispose();
    newCtrl.dispose();
    confirmCtrl.dispose();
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
    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 512,
      maxHeight: 512,
      imageQuality: 80,
    );
    if (picked == null) return;

    try {
      final userService = ref.read(userServiceProvider);
      final avatarService = ref.read(avatarCacheServiceProvider);

      // Инвалидируем старый кеш
      if (user.avatarUrl != null) {
        await avatarService.invalidateAvatar(user.avatarUrl!);
      }

      final updatedUser = await userService.uploadAvatar(
        user.id,
        File(picked.path),
      );

      // Инвалидируем новый URL тоже (чтобы перезагрузить)
      if (updatedUser.avatarUrl != null) {
        await avatarService.invalidateAvatar(updatedUser.avatarUrl!);
      }

      if (mounted) {
        setState(() {
          _user = updatedUser;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Аватар обновлён'),
            backgroundColor: AppTheme.successGreen,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка загрузки аватара: $e'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    }
  }

  String get _deviceName {
    // Используем реальную модель из DeviceInfoData, если доступна
    if (_deviceInfo != null) {
      return '${_deviceInfo!.deviceModel} (${_deviceInfo!.deviceOs})';
    }
    // Fallback — generic имена
    if (Platform.isIOS) return 'iPhone';
    if (Platform.isAndroid) return 'Android';
    if (Platform.isMacOS) return 'macOS';
    if (Platform.isWindows) return 'Windows';
    if (Platform.isLinux) return 'Linux';
    return 'Устройство';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios, color: Theme.of(context).colorScheme.onSurface, size: 20),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('Профиль',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w600)),
        centerTitle: true,
        actions: [
          TextButton(
            onPressed: _handleLogout,
            child: const Text(
              'Выйти',
              style: TextStyle(
                color: AppTheme.errorRed,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(
              child: CircularProgressIndicator(color: AppTheme.primaryBlue))
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.error_outline,
                          color: AppTheme.errorRed, size: 48),
                      const SizedBox(height: 16),
                      Text(_error!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 16)),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: () {
                          setState(() {
                            _isLoading = true;
                            _error = null;
                          });
                          _loadData();
                        },
                        child: const Text('Повторить'),
                      ),
                    ],
                  ),
                )
              : _buildContent(),
    );
  }

  Widget _buildContent() {
    final user = _user!;
    final role = user.role;

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),

          // ======== Аватар ========
          Center(
            child: Stack(
              children: [
                GestureDetector(
                  onTap: () => _showFullscreenAvatar(user),
                  child: Hero(
                    tag: 'avatar_${user.id}',
                    child: UserAvatarWidget(
                      avatarUrl: user.avatarUrl,
                      displayName: _buildFIO(user).isNotEmpty ? _buildFIO(user) : user.username,
                      userId: user.id,
                      radius: 40,
                    ),
                  ),
                ),
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: GestureDetector(
                    onTap: () => _pickAndUploadAvatar(user),
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: AppTheme.primaryBlue,
                        shape: BoxShape.circle,
                        border: Border.all(color: Theme.of(context).scaffoldBackgroundColor, width: 2),
                      ),
                      child: const Icon(Icons.camera_alt, color: Colors.white, size: 14),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // ======== Учетная запись ========
          _buildSectionHeader('Учетная запись'),
          const SizedBox(height: 8),
          _buildCard([
            _buildRow('Логин', user.username),
            if (_buildFIO(user).isNotEmpty) _buildRow('ФИО', _buildFIO(user)),
            if (user.position != null && user.position!.isNotEmpty)
              _buildRow('Должность', user.position!),
            _buildRow('Роль', role.title, valueColor: AppTheme.primaryBlue),
          ]),

          const SizedBox(height: 24),

          // ======== Устройство ========
          _buildSectionHeader('Устройство'),
          const SizedBox(height: 8),
          _buildCard([
            _buildRow('Модель', _deviceName),
            if (_deviceInfo != null)
              _buildRow('Тип', _deviceInfo!.deviceType),
            _buildDeviceIdRow(),
          ]),

          const SizedBox(height: 24),

          // ======== Последнее местонахождение ========
          if (_lastPosition != null) ...[
            _buildSectionHeader('Последнее местонахождение'),
            const SizedBox(height: 8),
            _buildLocationCard(),
          ],

          const SizedBox(height: 24),

          // ======== Ваши права и доступ ========
          _buildSectionHeader('Ваши права и доступ'),
          const SizedBox(height: 8),
          Builder(builder: (context) {
            final perms = ref.watch(permissionStateProvider);
            // «Запрещено» и «не удалось загрузить» — РАЗНЫЕ состояния.
            // Раньше они выглядели одинаково, поэтому пустой снэпшот прав
            // читался как «админу всё запрещено», и причину приходилось
            // искать по логам сервера.
            if (!perms.isLoaded) {
              return _buildCard([
                Row(children: [
                  Icon(Icons.cloud_off, size: 18, color: AppTheme.errorRed),
                  const SizedBox(width: 10),
                  const Expanded(child: Text(
                    'Права не загружены с сервера — показать их нечем',
                    style: TextStyle(fontSize: 14),
                  )),
                ]),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => ref
                        .read(permissionStateProvider.notifier)
                        .loadFromServer(),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Загрузить права'),
                  ),
                ),
              ]);
            }
            return _buildCard([
              _buildPermissionRow('Просмотр инцидентов', perms.hasPermission(PermissionKey.incidentRead)),
              _buildPermissionRow('Создание инцидентов', perms.hasPermission(PermissionKey.incidentCreate)),
              _buildPermissionRow('Редактирование инцидентов', perms.hasPermission(PermissionKey.incidentUpdate)),
              _buildPermissionRow('Удаление инцидентов', perms.hasPermission(PermissionKey.incidentDelete)),
              _buildPermissionRow('Создание котельных', perms.hasPermission(PermissionKey.boilerHouseCreate)),
              _buildPermissionRow('Управление пользователями', perms.hasPermission(PermissionKey.userManagePermissions)),
            ]);
          }),

          const SizedBox(height: 24),

          // ======== Смена пароля ========
          SizedBox(
            width: double.infinity,
            height: 50,
            child: OutlinedButton.icon(
              onPressed: _showChangePasswordDialog,
              icon: const Icon(Icons.lock_reset, size: 20),
              label: const Text('Сменить пароль',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.primaryBlue,
                side: BorderSide(color: AppTheme.primaryBlue.withAlpha(100)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),

          const SizedBox(height: 12),

          // ======== Кнопка Выйти (нижняя) ========
          SizedBox(
            width: double.infinity,
            height: 52,
            child: OutlinedButton.icon(
              onPressed: _handleLogout,
              icon: const Icon(Icons.logout, size: 20),
              label: const Text('Выйти из аккаунта',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.errorRed,
                side: BorderSide(color: AppTheme.errorRed.withAlpha(80)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),

          const SizedBox(height: 40),
        ],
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

  // ============================================================
  // UI Building Blocks
  // ============================================================

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        title,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _buildCard(List<Widget> children) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          for (int i = 0; i < children.length; i++) ...[
            children[i],
            if (i < children.length - 1)
              Divider(
                height: 1,
                color: Theme.of(context).colorScheme.onSurface.withAlpha(15),
                indent: 16,
                endIndent: 16,
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildRow(String label, String value, {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 16,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: valueColor ?? Theme.of(context).colorScheme.onSurface.withAlpha(140),
                fontSize: 16,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceIdRow() {
    final displayId = _deviceId ?? '—';
    // Truncate in middle like iOS: "4E347CCD-A178-…C-59B123C92749"
    String shortId = displayId;
    if (displayId.length > 24) {
      shortId =
          '${displayId.substring(0, 12)}…${displayId.substring(displayId.length - 12)}';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Text(
            'Device ID',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              shortId,
              textAlign: TextAlign.right,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 13),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () {
              Clipboard.setData(ClipboardData(text: displayId));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Device ID скопирован'),
                  duration: Duration(seconds: 1),
                ),
              );
            },
            child: Icon(
              Icons.info_outline,
              color: AppTheme.primaryBlue,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }

  /// Карточка «Последнее местонахождение» — тап открывает 2ГИС
  Widget _buildLocationCard() {
    final pos = _lastPosition!;
    final coordText = '${pos.latitude.toStringAsFixed(4)}, ${pos.longitude.toStringAsFixed(4)}';
    final timeText = TimeOfDay.fromDateTime(pos.timestamp).format(context);

    return GestureDetector(
      onTap: () => _open2GIS(pos.latitude, pos.longitude),
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          children: [
            // 📍 Координаты + время
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.location_on, color: Colors.red, size: 18),
                  const SizedBox(width: 8),
                  Text(coordText,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontFeatures: [const FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text('·', style: TextStyle(color: Colors.grey[400])),
                  const SizedBox(width: 6),
                  Text(timeText,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  Icon(Icons.map_outlined, size: 16, color: Colors.green[600]),
                ],
              ),
            ),
            Divider(height: 1, indent: 14, color: Colors.grey.withAlpha(40)),
            // 📱 Устройство
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.phone_iphone, color: Colors.blue, size: 18),
                  const SizedBox(width: 8),
                  Text('Устройство: ',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      _deviceInfo != null
                          ? '${_deviceInfo!.deviceModel} (${_deviceInfo!.deviceOs})'
                          : '—',
                      style: Theme.of(context).textTheme.bodyMedium,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Открывает координаты в 2ГИС.
  /// ВАЖНО: 2ГИС использует порядок "долгота, широта" в URL.
  Future<void> _open2GIS(double latitude, double longitude) async {
    // Deep link приложения 2ГИС
    final deepLink = Uri.parse('dgis://2gis.ru/geo/$longitude,$latitude');
    // Fallback на веб-версию
    final webFallback = Uri.parse('https://2gis.ru/geo/$longitude,$latitude');

    try {
      final launched = await launchUrl(deepLink, mode: LaunchMode.externalApplication);
      if (!launched) {
        await launchUrl(webFallback, mode: LaunchMode.externalApplication);
      }
    } catch (_) {
      // Если deep link не сработал — открываем веб
      await launchUrl(webFallback, mode: LaunchMode.externalApplication);
    }
  }

  Widget _buildPermissionRow(String label, bool allowed) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16),
            ),
          ),
          Text(
            allowed ? 'Разрешено' : 'Запрещено',
            style: TextStyle(
              color: allowed ? AppTheme.successGreen : AppTheme.errorRed,
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
