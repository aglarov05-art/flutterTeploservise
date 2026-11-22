import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/api_models.dart';
import '../services/avatar_cache_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'user_avatar_widget.dart';

class UserProfileSheet extends StatelessWidget {
  final APIUserResponse user;

  const UserProfileSheet({super.key, required this.user});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final displayName = user.formattedDisplayName.split(' • ').first;

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      padding: const EdgeInsets.only(bottom: 28),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 10, bottom: 16),
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: onSurface.withAlpha(55),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),

            // Avatar — tap to view fullscreen
            GestureDetector(
              onTap: () => _showFullscreenAvatar(context),
              child: Hero(
                tag: 'profile_avatar_${user.id}',
                child: UserAvatarWidget(
                  avatarUrl: user.avatarUrl,
                  displayName: displayName,
                  userId: user.id,
                  radius: 42,
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Name & Position
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                displayName,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                  color: onSurface,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              user.position?.isNotEmpty == true ? user.position! : user.role.title,
              style: TextStyle(
                fontSize: 14,
                color: onSurface.withAlpha(155),
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),

            IosStatusPill(
              label: user.isActive ? 'Активен' : 'Неактивен',
              color: user.isActive ? AppTheme.green(context) : AppTheme.red(context),
              showDot: true,
            ),

            const SizedBox(height: 20),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: IosGroupedSection(
                dividerIndent: 44,
                children: [
                  if (user.phoneNumber?.isNotEmpty == true)
                    IosDetailRow(
                      icon: Icons.phone_rounded,
                      iconColor: AppTheme.green(context),
                      label: 'Телефон',
                      value: user.phoneNumber!,
                    ),
                  IosDetailRow(
                    icon: Icons.email_rounded,
                    iconColor: AppTheme.accent(context),
                    label: 'Email',
                    value: user.email,
                  ),
                  IosDetailRow(
                    icon: Icons.admin_panel_settings_rounded,
                    iconColor: AppTheme.systemIndigo,
                    label: 'Роль',
                    value: user.role.title,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showFullscreenAvatar(BuildContext context) {
    if (user.avatarUrl == null || user.avatarUrl!.isEmpty) return;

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
              body: Stack(
                children: [
                  GestureDetector(
                    onTap: () => Navigator.pop(context),
                    child: Center(
                      child: Hero(
                        tag: 'profile_avatar_${user.id}',
                        child: CachedNetworkImage(
                          imageUrl: fullUrl,
                          fit: BoxFit.contain,
                          placeholder: (ctx, url) => const CircularProgressIndicator(color: Colors.white),
                          errorWidget: (ctx, url, err) => const Icon(Icons.error, color: Colors.white, size: 48),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: MediaQuery.of(context).padding.top + 12,
                    right: 16,
                    child: IosCircleIconButton(
                      icon: Icons.close_rounded,
                      iconColor: Colors.white,
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
