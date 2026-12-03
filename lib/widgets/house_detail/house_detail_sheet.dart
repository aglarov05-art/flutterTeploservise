import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/api_models.dart';
import '../../models/boiler_house_models.dart';
import '../../models/incident_models.dart';
import '../../models/location_models.dart';
import '../../models/permission_key.dart';
import '../../providers/map_providers.dart';
import '../../screens/accounts_list_screen.dart';
import '../../screens/announcement_editor_screen.dart';
import '../../screens/house_structure_screen.dart';
import '../../services/permission_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../services/user_service.dart';
import '../../utils/app_theme.dart';
import '../house_incident_form_dialog.dart';
import '../ios_ui.dart';
import 'house_boiler_card.dart';
import 'house_incidents_card.dart';
import 'house_incidents_pdf_sheet.dart';
import 'house_info_card.dart';
import 'house_media_docs.dart';

/// Открывает карточку дома (Bottom Sheet) в стиле iOS 27.2.1 Liquid Glass.
Future<void> showHouseDetailSheet(
  BuildContext context, {
  required SavedLocationResponse initialLocation,
  required void Function(SavedLocationResponse loc) onEditLocation,
  required void Function(SavedLocationResponse loc) onDeleteLocation,
  required void Function(BoilerHouseResponse bh) onOpenBoilerIncidents,
  required void Function(SavedLocationResponse loc) onOpenLocationIncidents,
  void Function(BoilerHouseResponse bh)? onEditBoilerHouse,
  Future<void> Function(SavedLocationResponse loc)? onCreateIncident,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 1120),
    builder: (sheetCtx) => _HouseDetailSheet(
      initialLocation: initialLocation,
      onEditLocation: onEditLocation,
      onDeleteLocation: onDeleteLocation,
      onOpenBoilerIncidents: onOpenBoilerIncidents,
      onOpenLocationIncidents: onOpenLocationIncidents,
      onEditBoilerHouse: onEditBoilerHouse,
      onCreateIncident: onCreateIncident,
    ),
  );
}

class _HouseDetailSheet extends ConsumerStatefulWidget {
  final SavedLocationResponse initialLocation;
  final void Function(SavedLocationResponse loc) onEditLocation;
  final void Function(SavedLocationResponse loc) onDeleteLocation;
  final void Function(BoilerHouseResponse bh) onOpenBoilerIncidents;
  final void Function(SavedLocationResponse loc) onOpenLocationIncidents;
  final void Function(BoilerHouseResponse bh)? onEditBoilerHouse;
  final Future<void> Function(SavedLocationResponse loc)? onCreateIncident;

  const _HouseDetailSheet({
    required this.initialLocation,
    required this.onEditLocation,
    required this.onDeleteLocation,
    required this.onOpenBoilerIncidents,
    required this.onOpenLocationIncidents,
    this.onEditBoilerHouse,
    this.onCreateIncident,
  });

  @override
  ConsumerState<_HouseDetailSheet> createState() => _HouseDetailSheetState();
}

class _HouseDetailSheetState extends ConsumerState<_HouseDetailSheet> {
  bool _closedOnDelete = false;
  StreamSubscription<RealtimeDomainEvent>? _rtDeleteSub;

  SavedLocationResponse get initialLocation => widget.initialLocation;
  void Function(SavedLocationResponse loc) get onEditLocation => widget.onEditLocation;
  void Function(SavedLocationResponse loc) get onDeleteLocation => widget.onDeleteLocation;
  void Function(BoilerHouseResponse bh) get onOpenBoilerIncidents => widget.onOpenBoilerIncidents;
  void Function(SavedLocationResponse loc) get onOpenLocationIncidents => widget.onOpenLocationIncidents;
  void Function(BoilerHouseResponse bh)? get onEditBoilerHouse => widget.onEditBoilerHouse;
  Future<void> Function(SavedLocationResponse loc)? get onCreateIncident => widget.onCreateIncident;

  @override
  void initState() {
    super.initState();
    _rtDeleteSub = ref
        .read(realtimeEventBusProvider)
        .onEntity('saved_location', entityId: widget.initialLocation.id)
        .listen((event) {
      if (event.action == RealtimeAction.delete) {
        _closeDeletedHouse();
      }
    });
  }

  @override
  void dispose() {
    _rtDeleteSub?.cancel();
    super.dispose();
  }

  void _closeDeletedHouse() {
    if (_closedOnDelete || !mounted) return;
    _closedOnDelete = true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
    messenger?.showSnackBar(
      const SnackBar(content: Text('Дом был удалён на другом устройстве')),
    );
  }

  String _buildSubtitle(SavedLocationResponse loc) {
    final parts = <String>[];
    if (loc.floors != null && loc.floors! > 0) {
      parts.add('${loc.floors} эт.');
    }
    if (loc.residentsCount != null && loc.residentsCount! > 0) {
      parts.add('${loc.residentsCount} жил.');
    }
    final uk = loc.managementCompanyName?.trim() ?? '';
    if (uk.isNotEmpty) {
      parts.add(uk);
    }
    return parts.join(' • ');
  }

  Future<void> _handleCreateIncident(
    BuildContext sheetCtx,
    SavedLocationResponse loc,
  ) async {
    if (onCreateIncident != null) {
      await onCreateIncident!(loc);
      return;
    }
    final result = await showDialog<bool>(
      context: sheetCtx,
      builder: (dlgCtx) => HouseIncidentFormDialog(house: loc),
    );
    if (result == true && sheetCtx.mounted) {
      ScaffoldMessenger.of(sheetCtx).showSnackBar(
        const SnackBar(content: Text('Инцидент создан')),
      );
    }
  }

  void _copyAddress(BuildContext sheetCtx, String address) {
    Clipboard.setData(ClipboardData(text: address));
    ScaffoldMessenger.of(sheetCtx).showSnackBar(
      const SnackBar(
        content: Text('Адрес скопирован'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(mapDataProvider);

    SavedLocationResponse? liveLoc;
    for (final item in data.locations) {
      if (item.id == initialLocation.id) {
        liveLoc = item;
        break;
      }
    }
    if (liveLoc == null && !data.isLoading && !_closedOnDelete) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _closeDeletedHouse();
      });
    }
    final loc = liveLoc ?? initialLocation;

    BoilerHouseResponse? linkedBH;
    if (loc.boilerHouseId != null) {
      for (final bh in data.boilerHouses) {
        if (bh.id == loc.boilerHouseId) {
          linkedBH = bh;
          break;
        }
      }
    }

    final boilerActiveIncidents = linkedBH == null
        ? const <IncidentResponse>[]
        : data.incidents
            .where((inc) =>
                inc.boilerHouseId == linkedBH!.id &&
                inc.status != IncidentStatus.resolved &&
                inc.status != IncidentStatus.closed &&
                !inc.isScheduledLocal)
            .toList();

    final houseAllIncidents = data.incidents
        .where((inc) =>
            (inc.affectedHouseIds?.contains(loc.id) ?? false) ||
            (inc.affectedHouseDetails
                    ?.any((d) => d.savedLocationId == loc.id) ??
                false))
        .toList();

    final houseActiveIncidents = houseAllIncidents
        .where((inc) =>
            inc.status != IncidentStatus.resolved &&
            inc.status != IncidentStatus.closed &&
            !inc.isScheduledLocal)
        .toList();

    final hasCriticalActiveIncident = houseActiveIncidents.any((inc) =>
        inc.severity?.trim() == '1' ||
        inc.supplyFullyStopped == true ||
        inc.resourceHotWaterStopped == 1 ||
        inc.resourceHeatingStopped == 1);

    final usersMap =
        ref.watch(usersMapProvider).value ?? const <int, APIUserResponse>{};
    final userNamesMap = <int, String>{
      for (final entry in usersMap.entries)
        entry.key: entry.value.formattedDisplayName,
    };

    final accountsCount = loc.accountsCount ?? loc.accounts?.length ?? 0;
    final canCreateAnnouncement = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.announcementCreate);

    return DraggableScrollableSheet(
      initialChildSize: 0.9,
      minChildSize: 0.5,
      maxChildSize: 0.96,
      expand: false,
      builder: (sheetCtx, scrollController) {
        final glassBorder = AppTheme.glassBorder(sheetCtx);
        final subtitle = _buildSubtitle(loc);

        final houseIconColor = houseActiveIncidents.isNotEmpty
            ? (hasCriticalActiveIncident
                ? AppTheme.red(sheetCtx)
                : AppTheme.orange(sheetCtx))
            : AppTheme.green(sheetCtx);

        final infoCard = HouseInfoCard(
          location: loc,
          onEdit: () {
            Navigator.pop(sheetCtx);
            onEditLocation(loc);
          },
        );

        final incidentsCard = HouseIncidentsCard(
          location: loc,
          incidents: houseAllIncidents,
          boilerHouse: linkedBH,
          onCreateIncident: () => _handleCreateIncident(sheetCtx, loc),
          onOpenJournal: () {
            Navigator.pop(sheetCtx);
            onOpenLocationIncidents(loc);
          },
        );

        final quickActions = _buildQuickActions(
          sheetCtx,
          loc: loc,
          accountsCount: accountsCount,
          houseActiveIncidentsCount: houseActiveIncidents.length,
          houseTotalIncidentsCount: houseAllIncidents.length,
          canCreateAnnouncement: canCreateAnnouncement,
        );

        final boilerCard = linkedBH != null
            ? HouseBoilerCard(
                boilerHouse: linkedBH,
                location: loc,
                activeIncidents: boilerActiveIncidents,
                onOpenIncidents: () {
                  Navigator.pop(sheetCtx);
                  onOpenBoilerIncidents(linkedBH!);
                },
                onEditBoilerHouse: onEditBoilerHouse != null
                    ? () {
                        Navigator.pop(sheetCtx);
                        onEditBoilerHouse!(linkedBH!);
                      }
                    : null,
              )
            : null;

        final photosCard = HousePhotosCard(location: loc);

        return Container(
          decoration: BoxDecoration(
            color: Theme.of(sheetCtx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
            border: Border(
              top: BorderSide(color: glassBorder, width: 0.8),
              left: BorderSide(color: glassBorder, width: 0.6),
              right: BorderSide(color: glassBorder, width: 0.6),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              IosSheetHeader(
                title: loc.name,
                subtitle: subtitle.isNotEmpty ? subtitle : null,
                icon: Icons.home_rounded,
                iconColor: houseIconColor,
                onClose: () => Navigator.pop(sheetCtx),
                actions: [
                  IosCircleIconButton(
                    icon: Icons.warning_amber_rounded,
                    tooltip: 'Создать инцидент',
                    iconColor: AppTheme.orange(sheetCtx),
                    size: 32,
                    iconSize: 18,
                    onPressed: () => _handleCreateIncident(sheetCtx, loc),
                  ),
                  const SizedBox(width: 6),
                  IosCirclePopupMenuButton<String>(
                    icon: Icons.more_horiz_rounded,
                    tooltip: 'Действия',
                    size: 32,
                    iconSize: 18,
                    onSelected: (value) {
                      switch (value) {
                        case 'edit':
                          Navigator.pop(sheetCtx);
                          onEditLocation(loc);
                          break;
                        case 'copy_address':
                          _copyAddress(sheetCtx, loc.name);
                          break;
                        case 'incidents':
                          Navigator.pop(sheetCtx);
                          onOpenLocationIncidents(loc);
                          break;
                        case 'export_pdf':
                          showHouseIncidentsPdfSheet(
                            sheetCtx,
                            location: loc,
                            incidents: houseAllIncidents,
                            boilerHouse: linkedBH,
                            userNames: userNamesMap,
                          );
                          break;
                        case 'delete':
                          Navigator.pop(sheetCtx);
                          onDeleteLocation(loc);
                          break;
                      }
                    },
                    itemBuilder: (menuCtx) => [
                      const PopupMenuItem(
                        value: 'edit',
                        child: Row(
                          children: [
                            Icon(Icons.edit_rounded, size: 19),
                            SizedBox(width: 10),
                            Text('Редактировать дом'),
                          ],
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'copy_address',
                        child: Row(
                          children: [
                            Icon(Icons.copy_rounded, size: 19),
                            SizedBox(width: 10),
                            Text('Скопировать адрес'),
                          ],
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'incidents',
                        child: Row(
                          children: [
                            Icon(Icons.warning_amber_rounded, size: 19),
                            SizedBox(width: 10),
                            Text('Инциденты по дому'),
                          ],
                        ),
                      ),
                      if (houseAllIncidents.isNotEmpty)
                        const PopupMenuItem(
                          value: 'export_pdf',
                          child: Row(
                            children: [
                              Icon(Icons.picture_as_pdf_rounded, size: 19),
                              SizedBox(width: 10),
                              Text('Экспорт инцидентов в PDF'),
                            ],
                          ),
                        ),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(
                              Icons.delete_outline_rounded,
                              size: 19,
                              color: AppTheme.red(menuCtx),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              'Удалить дом',
                              style: TextStyle(color: AppTheme.red(menuCtx)),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (ctx, constraints) {
                    final isWide = constraints.maxWidth >= 860;
                    if (isWide) {
                      return ListView(
                        controller: scrollController,
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 11,
                                child: Column(
                                  children: [
                                    infoCard,
                                    const SizedBox(height: 16),
                                    quickActions,
                                  ],
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                flex: 10,
                                child: Column(
                                  children: [
                                    incidentsCard,
                                    if (boilerCard != null) ...[
                                      const SizedBox(height: 16),
                                      boilerCard,
                                    ],
                                    const SizedBox(height: 16),
                                    photosCard,
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      );
                    }

                    return ListView(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 36),
                      children: [
                        infoCard,
                        const SizedBox(height: 14),
                        incidentsCard,
                        const SizedBox(height: 14),
                        quickActions,
                        if (boilerCard != null) ...[
                          const SizedBox(height: 14),
                          boilerCard,
                        ],
                        const SizedBox(height: 14),
                        photosCard,
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildQuickActions(
    BuildContext sheetCtx, {
    required SavedLocationResponse loc,
    required int accountsCount,
    required int houseActiveIncidentsCount,
    required int houseTotalIncidentsCount,
    required bool canCreateAnnouncement,
  }) {
    final accent = AppTheme.accent(sheetCtx);
    final orange = AppTheme.orange(sheetCtx);
    final red = AppTheme.red(sheetCtx);

    return IosGroupedSection(
      header: 'Разделы',
      children: [
        IosNavTile(
          icon: Icons.people_rounded,
          iconColor: accent,
          title: 'Лицевые счета',
          trailing: IosStatusPill(
            label: '$accountsCount',
            color: accent,
          ),
          onTap: () {
            final navigator = Navigator.of(sheetCtx);
            navigator.pop();
            navigator.push(
              MaterialPageRoute(
                builder: (_) => AccountsListScreen(locationId: loc.id),
              ),
            );
          },
        ),
        IosNavTile(
          icon: Icons.folder_rounded,
          iconColor: AppTheme.systemIndigo,
          title: 'Документы дома',
          onTap: () => showHouseDocumentsSheet(
            sheetCtx,
            locationId: loc.id,
            houseName: loc.name,
          ),
        ),
        IosNavTile(
          icon: Icons.door_front_door_rounded,
          iconColor: AppTheme.systemTeal,
          title: 'Подъезды и лифты',
          trailingText:
              (loc.entrancesCount != null && loc.entrancesCount! > 0)
                  ? '${loc.entrancesCount}'
                  : null,
          onTap: () {
            final navigator = Navigator.of(sheetCtx);
            navigator.pop();
            navigator.push(
              MaterialPageRoute(
                builder: (_) => HouseStructureScreen(
                  locationId: loc.id,
                  houseName: loc.name,
                  houseFloors: loc.floors,
                  houseYearBuilt: loc.yearBuilt,
                ),
              ),
            );
          },
        ),
        if (canCreateAnnouncement)
          IosNavTile(
            icon: Icons.campaign_rounded,
            iconColor: orange,
            title: 'Объявление по дому',
            subtitle: 'Срочное уведомление всем жильцам этого дома',
            onTap: () {
              final navigator = Navigator.of(sheetCtx);
              navigator.pop();
              navigator.push(
                MaterialPageRoute(
                  builder: (_) => AnnouncementEditorScreen(
                    initialTargetType: 'location',
                    initialLocationId: loc.id,
                    initialLocationName: loc.name,
                  ),
                ),
              );
            },
          ),
        IosNavTile(
          icon: Icons.warning_amber_rounded,
          iconColor: houseActiveIncidentsCount > 0 ? red : orange,
          title: 'Инциденты по дому',
          trailing: houseActiveIncidentsCount > 0
              ? IosStatusPill(
                  label: houseTotalIncidentsCount > houseActiveIncidentsCount
                      ? '$houseActiveIncidentsCount / $houseTotalIncidentsCount'
                      : '$houseActiveIncidentsCount',
                  color: red,
                  showDot: true,
                )
              : houseTotalIncidentsCount > 0
                  ? IosStatusPill(
                      label: '$houseTotalIncidentsCount',
                      color: orange,
                    )
                  : null,
          onTap: () {
            Navigator.pop(sheetCtx);
            onOpenLocationIncidents(loc);
          },
        ),
      ],
    );
  }
}
