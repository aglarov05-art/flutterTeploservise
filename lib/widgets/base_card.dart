import 'package:flutter/material.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

class BaseCard extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsets? padding;

  const BaseCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    return IosGlassCard(
      onTap: onTap,
      padding: padding ?? const EdgeInsets.all(AppTheme.cardPadding),
      child: child,
    );
  }
}
