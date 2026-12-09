/// Бейджи статуса поверки (светофор) и синхронизации прибора учёта с ГИС ЖКХ.
library;

import 'package:flutter/material.dart';

import '../../models/meter_models.dart';
import '../../utils/app_theme.dart';

class MeterVerificationBadge extends StatelessWidget {
  final String status; // ok | expiring | expired | unknown
  final int? daysLeft;
  final String? nextVerificationDate;
  final bool compact;

  const MeterVerificationBadge({
    super.key,
    required this.status,
    this.daysLeft,
    this.nextVerificationDate,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final (color, icon, label) = switch (status) {
      'ok' => (
          AppTheme.green(context),
          Icons.verified_rounded,
          nextVerificationDate != null && !compact
              ? 'Поверка до ${MeterUiHelper.formatIsoDateRu(nextVerificationDate)}'
              : 'Поверка ОК',
        ),
      'expiring' => (
          AppTheme.orange(context),
          Icons.schedule_rounded,
          MeterUiHelper.verificationShortLabel(status, daysLeft),
        ),
      'expired' => (
          AppTheme.red(context),
          Icons.error_outline_rounded,
          MeterUiHelper.verificationShortLabel(status, daysLeft),
        ),
      _ => (
          Colors.blueGrey,
          Icons.help_outline_rounded,
          'Нет поверки',
        ),
    };

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 2 : 3,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(24),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withAlpha(90), width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 11.5 : 13, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 10.5 : 11.5,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class MeterGisBadge extends StatelessWidget {
  final bool hasGisNumber;
  final String gisSyncStatus;
  final bool gisArchivePending;
  final bool compact;

  const MeterGisBadge({
    super.key,
    required this.hasGisNumber,
    required this.gisSyncStatus,
    this.gisArchivePending = false,
    this.compact = true,
  });

  @override
  Widget build(BuildContext context) {
    final Color color;
    final IconData icon;
    final String label;

    if (gisArchivePending) {
      color = AppTheme.orange(context);
      icon = Icons.archive_outlined;
      label = 'Архив в ГИС';
    } else if (gisSyncStatus == 'error') {
      color = AppTheme.red(context);
      icon = Icons.cloud_off_rounded;
      label = 'Ошибка ГИС';
    } else if (hasGisNumber) {
      color = AppTheme.systemIndigo;
      icon = Icons.cloud_done_rounded;
      label = 'В ГИС';
    } else {
      color = Colors.blueGrey;
      icon = Icons.cloud_queue_rounded;
      label = 'Нет номера ГИС';
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 2 : 3,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(22),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withAlpha(80), width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 11.5 : 13, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 10.5 : 11.5,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
