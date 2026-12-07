import 'package:flutter/material.dart';

String announcementPriorityLabel(String priority) {
  switch (priority) {
    case 'urgent':
      return 'Срочное';
    case 'warning':
      return 'Важное';
    default:
      return 'Обычное';
  }
}

Color announcementPriorityColor(String priority) {
  switch (priority) {
    case 'urgent':
      return const Color(0xFFFF3B30);
    case 'warning':
      return const Color(0xFFFF9500);
    default:
      return const Color(0xFF007AFF);
  }
}

IconData announcementPriorityIcon(String priority) {
  switch (priority) {
    case 'urgent':
      return Icons.campaign_rounded;
    case 'warning':
      return Icons.warning_amber_rounded;
    default:
      return Icons.notifications_active_rounded;
  }
}

String formatRemainingTime(int seconds) {
  if (seconds <= 0) return 'завершено';
  final d = seconds ~/ 86400;
  final h = (seconds % 86400) ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  if (d > 0) return 'осталось $d дн. $h ч';
  if (h > 0) return 'осталось $h ч $m мин';
  return 'осталось ${m > 0 ? m : 1} мин';
}

class StaffAnnouncementItem {
  final int id;
  final String title;
  final String body;
  final String priority; // info | warning | urgent
  final String targetType; // all | location | account
  final List<int> targetLocationIds;
  final List<String> targetLocationNames;
  final int? targetAccountId;
  final String targetSummary;
  final DateTime startsAt;
  final DateTime expiresAt;
  final bool showOnEveryLaunch;
  final bool forceFullscreen;
  final bool isActive;
  final String status; // active | scheduled | expired
  final int remainingSeconds;
  final int viewsAccountsCount;
  final int viewsTotalCount;
  final DateTime createdAt;
  final String? updatedAt;

  const StaffAnnouncementItem({
    required this.id,
    required this.title,
    required this.body,
    required this.priority,
    required this.targetType,
    required this.targetLocationIds,
    required this.targetLocationNames,
    this.targetAccountId,
    required this.targetSummary,
    required this.startsAt,
    required this.expiresAt,
    required this.showOnEveryLaunch,
    required this.forceFullscreen,
    required this.isActive,
    required this.status,
    required this.remainingSeconds,
    required this.viewsAccountsCount,
    required this.viewsTotalCount,
    required this.createdAt,
    this.updatedAt,
  });

  factory StaffAnnouncementItem.fromJson(Map<String, dynamic> j) =>
      StaffAnnouncementItem(
        id: (j['id'] as num).toInt(),
        title: '${j['title'] ?? ''}',
        body: '${j['body'] ?? ''}',
        priority: '${j['priority'] ?? 'info'}',
        targetType: '${j['target_type'] ?? 'all'}',
        targetLocationIds: (j['target_location_ids'] as List? ?? const [])
            .map((e) => (e as num).toInt())
            .toList(),
        targetLocationNames: (j['target_location_names'] as List? ?? const [])
            .map((e) => '$e')
            .toList(),
        targetAccountId: (j['target_account_id'] as num?)?.toInt(),
        targetSummary: '${j['target_summary'] ?? 'Все дома'}',
        startsAt: DateTime.tryParse('${j['starts_at'] ?? ''}')?.toLocal() ??
            DateTime.now(),
        expiresAt: DateTime.tryParse('${j['expires_at'] ?? ''}')?.toLocal() ??
            DateTime.now(),
        showOnEveryLaunch: j['show_on_every_launch'] != false,
        forceFullscreen: j['force_fullscreen'] != false,
        isActive: j['is_active'] != false,
        status: '${j['status'] ?? 'active'}',
        remainingSeconds: (j['remaining_seconds'] as num?)?.toInt() ?? 0,
        viewsAccountsCount: (j['views_accounts_count'] as num?)?.toInt() ?? 0,
        viewsTotalCount: (j['views_total_count'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse('${j['created_at'] ?? ''}')?.toLocal() ??
            DateTime.now(),
        updatedAt: j['updated_at']?.toString(),
      );
}

class StaffAnnouncementsPage {
  final List<StaffAnnouncementItem> items;
  final int activeCount;
  final int scheduledCount;
  final int expiredCount;

  const StaffAnnouncementsPage({
    required this.items,
    required this.activeCount,
    required this.scheduledCount,
    required this.expiredCount,
  });

  factory StaffAnnouncementsPage.fromJson(Map<String, dynamic> j) {
    final counts = (j['counts'] as Map? ?? const {}).cast<String, dynamic>();
    return StaffAnnouncementsPage(
      items: (j['items'] as List? ?? const [])
          .map((e) => StaffAnnouncementItem.fromJson(
                (e as Map).cast<String, dynamic>(),
              ))
          .toList(),
      activeCount: (counts['active'] as num?)?.toInt() ?? 0,
      scheduledCount: (counts['scheduled'] as num?)?.toInt() ?? 0,
      expiredCount: (counts['expired'] as num?)?.toInt() ?? 0,
    );
  }
}

class AnnouncementViewItem {
  final int id;
  final int accountId;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final DateTime? firstSeenAt;
  final DateTime? lastSeenAt;
  final int viewsCount;

  const AnnouncementViewItem({
    required this.id,
    required this.accountId,
    this.accountNumber,
    this.fio,
    this.address,
    this.firstSeenAt,
    this.lastSeenAt,
    required this.viewsCount,
  });

  factory AnnouncementViewItem.fromJson(Map<String, dynamic> j) =>
      AnnouncementViewItem(
        id: (j['id'] as num).toInt(),
        accountId: (j['account_id'] as num).toInt(),
        accountNumber: j['account_number'] as String?,
        fio: j['fio'] as String?,
        address: j['address'] as String?,
        firstSeenAt:
            DateTime.tryParse('${j['first_seen_at'] ?? ''}')?.toLocal(),
        lastSeenAt: DateTime.tryParse('${j['last_seen_at'] ?? ''}')?.toLocal(),
        viewsCount: (j['views_count'] as num?)?.toInt() ?? 1,
      );
}

class AnnouncementViewsPage {
  final int announcementId;
  final String title;
  final int uniqueAccountsCount;
  final int totalViewsCount;
  final List<AnnouncementViewItem> items;

  const AnnouncementViewsPage({
    required this.announcementId,
    required this.title,
    required this.uniqueAccountsCount,
    required this.totalViewsCount,
    required this.items,
  });

  factory AnnouncementViewsPage.fromJson(Map<String, dynamic> j) =>
      AnnouncementViewsPage(
        announcementId: (j['announcement_id'] as num).toInt(),
        title: '${j['title'] ?? ''}',
        uniqueAccountsCount:
            (j['unique_accounts_count'] as num?)?.toInt() ?? 0,
        totalViewsCount: (j['total_views_count'] as num?)?.toInt() ?? 0,
        items: (j['items'] as List? ?? const [])
            .map((e) => AnnouncementViewItem.fromJson(
                  (e as Map).cast<String, dynamic>(),
                ))
            .toList(),
      );
}
