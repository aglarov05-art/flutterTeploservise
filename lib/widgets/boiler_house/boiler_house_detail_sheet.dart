/// Полная карточка котельной (Шаг 2 двухшагового UX) в стиле iOS Liquid Glass.
///
/// Offline-First: читает живые данные из `mapDataProvider` (Drift),
/// отображает все паспортные поля, `additionalData`, фото, блок «Тепловая сеть котельной»,
/// список обслуживаемых домов и инцидентов, а также RBAC-защищённые действия.
library;

import '../paged_house_list.dart';
import '../house_kind_filter.dart';
import '../offline_photo_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/boiler_house_models.dart';
import '../../models/equipment_models.dart';
import '../../models/incident_models.dart';
import '../../models/location_models.dart';
import '../../models/permission_key.dart';
import '../../models/telemetry_models.dart';
import '../../providers/boiler_digital_twin_provider.dart';
import '../../providers/map_providers.dart';
import '../../repositories/sync_repository.dart';
import '../../services/realtime_event_bus.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../screens/boiler_digital_twin_screen.dart';
import '../../services/equipment_service.dart';
import '../../services/file_export_helper.dart';
import '../../services/permission_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/heating_network_geometry.dart';
import '../../utils/heating_network_styles.dart';
import '../base_card.dart';
import '../equipment/equipment_unit_detail_sheet.dart';
import '../fullscreen_image_viewer.dart';
import '../ios_ui.dart';
import 'boiler_house_mini_card.dart';
import '../../utils/compact_house_address.dart';
import '../../utils/directory_search.dart';

/// Проверяет, является ли ключ `additionalData` внутренним техническим полем
/// 3D-геометрии карты (контур, высота, источник автоподбора OSM), которое не
/// должно отображаться пользователю в паспорте котельной.
bool isTechnicalAdditionalDataKey(String key) {
  final normalized = key.trim().toLowerCase();
  if (normalized.isEmpty || normalized.startsWith('_')) return true;
  if (normalized.startsWith('building_footprint')) return true;
  return normalized == kBoilerBuildingPolygonKey ||
      normalized == kBoilerBuildingHeightMKey ||
      normalized == kHouseBuildingKindKey;
}

/// Открывает полную карточку котельной в модальной шторке (адаптивно для Mobile и Web).
Future<void> showBoilerHouseDetailSheet(
  BuildContext context, {
  required BoilerHouseResponse initialBoilerHouse,
  required void Function(SavedLocationResponse loc) onOpenHouse,
  required void Function(BoilerHouseResponse bh) onEditBoilerHouse,
  required void Function(BoilerHouseResponse bh) onDeleteBoilerHouse,
  required void Function(BoilerHouseResponse bh) onShowNetworkOnMap,
  void Function(BoilerHouseResponse bh)? onOpenNetworkEditor,
  void Function(BoilerHouseResponse bh)? onDraw3DBuilding,
  void Function(BoilerHouseResponse bh)? onOpenDigitalTwin,
  void Function(BoilerHouseResponse bh)? onCreateIncident,
  void Function(IncidentResponse incident)? onOpenIncident,
  void Function(BoilerHouseResponse bh)? onOpenAllIncidents,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 1080),
    builder: (sheetCtx) => BoilerHouseDetailSheet(
      initialBoilerHouse: initialBoilerHouse,
      onOpenHouse: onOpenHouse,
      onEditBoilerHouse: onEditBoilerHouse,
      onDeleteBoilerHouse: onDeleteBoilerHouse,
      onShowNetworkOnMap: onShowNetworkOnMap,
      onOpenNetworkEditor: onOpenNetworkEditor,
      onDraw3DBuilding: onDraw3DBuilding,
      onOpenDigitalTwin: onOpenDigitalTwin,
      onCreateIncident: onCreateIncident,
      onOpenIncident: onOpenIncident,
      onOpenAllIncidents: onOpenAllIncidents,
    ),
  );
}

class BoilerHouseDetailSheet extends ConsumerStatefulWidget {
  final BoilerHouseResponse initialBoilerHouse;
  final void Function(SavedLocationResponse loc) onOpenHouse;
  final void Function(BoilerHouseResponse bh) onEditBoilerHouse;
  final void Function(BoilerHouseResponse bh) onDeleteBoilerHouse;
  final void Function(BoilerHouseResponse bh) onShowNetworkOnMap;
  final void Function(BoilerHouseResponse bh)? onOpenNetworkEditor;
  final void Function(BoilerHouseResponse bh)? onDraw3DBuilding;
  final void Function(BoilerHouseResponse bh)? onOpenDigitalTwin;
  final void Function(BoilerHouseResponse bh)? onCreateIncident;
  final void Function(IncidentResponse incident)? onOpenIncident;
  final void Function(BoilerHouseResponse bh)? onOpenAllIncidents;

  const BoilerHouseDetailSheet({
    super.key,
    required this.initialBoilerHouse,
    required this.onOpenHouse,
    required this.onEditBoilerHouse,
    required this.onDeleteBoilerHouse,
    required this.onShowNetworkOnMap,
    this.onOpenNetworkEditor,
    this.onDraw3DBuilding,
    this.onOpenDigitalTwin,
    this.onCreateIncident,
    this.onOpenIncident,
    this.onOpenAllIncidents,
  });

  @override
  ConsumerState<BoilerHouseDetailSheet> createState() =>
      _BoilerHouseDetailSheetState();
}

class _BoilerHouseDetailSheetState
    extends ConsumerState<BoilerHouseDetailSheet>
    with RealtimeScreenMixin<BoilerHouseDetailSheet> {
  @override
  void initState() {
    super.initState();
    subscribeRealtimeEntity(
      'boiler_house',
      entityId: widget.initialBoilerHouse.id,
      onEvent: (event) {
        if (event.entityType != 'boiler_house' || event.action != RealtimeAction.delete) return;
        final route = ModalRoute.of(context);
        if (route != null && route.isActive && !route.isFirst) {
          Navigator.of(context).removeRoute(route);
        }
      },
    );
  }

  String _houseQuery = '';
  HouseBuildingKind? _houseKind;
  bool _showAllHouses = false;
  bool _exportingPassport = false;

  Future<void> _exportEquipmentPassportXlsx(int boilerHouseId) async {
    if (_exportingPassport) return;
    setState(() => _exportingPassport = true);
    try {
      final bytes = await ref
          .read(equipmentServiceProvider)
          .downloadBoilerHousePassportXlsx(boilerHouseId);
      await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: 'boiler_house_${boilerHouseId}_equipment_passport.xlsx',
        mimeType:
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        subject: 'Паспорт оборудования котельной #$boilerHouseId',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Excel-паспорт оборудования готов')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка выгрузки Excel-паспорта: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingPassport = false);
    }
  }

  static const Map<String, String> _additionalFieldLabels = {
    'fuel_type': 'Вид топлива',
    'fuel': 'Вид топлива',
    'thermal_power_gcal': 'Тепловая мощность (Гкал/ч)',
    'power': 'Мощность',
    'capacity': 'Мощность',
    'commission_year': 'Год ввода в эксплуатацию',
    'year_built': 'Год постройки',
    'equipment': 'Оборудование',
    'boilers': 'Котлы',
    'phone': 'Телефон',
    'contacts': 'Контакты',
    'contact_phone': 'Контактный телефон',
    'address_comment': 'Комментарий к адресу',
    'notes': 'Примечания',
    'comment': 'Примечания',
    'description': 'Описание',
  };

  void _copyText(String value, String message) {
    if (value.trim().isEmpty) return;
    Clipboard.setData(ClipboardData(text: value.trim()));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _open2Gis(double lat, double lon) async {
    final uri = Uri.parse('https://2gis.ru/geo/$lon,$lat');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  String _formatIsoDate(String? raw) {
    if (raw == null || raw.isEmpty) return '—';
    final dt = DateTime.tryParse(raw)?.toLocal();
    if (dt == null) return raw;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.day)}.${two(dt.month)}.${dt.year} ${two(dt.hour)}:${two(dt.minute)}';
  }

  String _humanizeAdditionalKey(String key) {
    final mapped = _additionalFieldLabels[key.toLowerCase()];
    if (mapped != null) return mapped;
    return key.replaceAll('_', ' ');
  }

  String _formatAdditionalValue(dynamic val) {
    if (val == null) return '—';
    if (val is bool) return val ? 'Да' : 'Нет';
    if (val is List) return val.map(_formatAdditionalValue).join(', ');
    if (val is Map) {
      return val.entries
          .map((e) => '${_humanizeAdditionalKey('${e.key}')}: ${_formatAdditionalValue(e.value)}')
          .join('; ');
    }
    return val.toString();
  }

  @override
  Widget build(BuildContext context) {
    final mapData = ref.watch(mapDataProvider);
    final perms = ref.watch(permissionStateProvider);

    BoilerHouseResponse bh = widget.initialBoilerHouse;
    for (final candidate in mapData.boilerHouses) {
      if (candidate.id == bh.id) {
        bh = candidate;
        break;
      }
    }

    final metrics = BoilerHouseMetrics.fromMapData(bh, mapData);
    final bhPhotos =
        ref.watch(boilerPhotosProvider(bh.id)).asData?.value ?? bh.photos ?? const <PhotoInfo>[];

    final canEditBh = perms.hasPermission(PermissionKey.boilerHouseUpdate);
    final canDeleteBh = perms.hasPermission(PermissionKey.boilerHouseDelete);
    final canCreateInc = perms.hasPermission(PermissionKey.incidentCreate);
    final canReadNetwork = perms.hasPermission(PermissionKey.heatingNetworkRead);
    final canWriteNetwork = perms.hasPermission(PermissionKey.heatingNetworkWrite);
    final canReadEquipment = perms.hasPermission(PermissionKey.equipmentRead) ||
        perms.hasPermission(PermissionKey.boilerHouseRead);
    final canWriteEquipment = perms.hasPermission(PermissionKey.equipmentWrite);
    final eqSummaryAsync = canReadEquipment
        ? ref.watch(boilerHouseEquipmentSummaryProvider(bh.id))
        : const AsyncValue<BoilerHouseEquipmentSummaryModel>.loading();
    final eqSummary = eqSummaryAsync.asData?.value;
    final liveOverview = canReadEquipment
        ? ref.watch(telemetryOverviewProvider.select((items) => items[bh.id]))
        : null;

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final statusColor = switch (metrics.colorStatus) {
      'full' => AppTheme.red(context),
      'partial' => AppTheme.orange(context),
      _ => AppTheme.green(context),
    };
    final statusLabel = switch (metrics.colorStatus) {
      'full' => 'Авария / полная остановка',
      'partial' => 'Активные инциденты',
      _ => 'Работает штатно',
    };

    final extraEntries = (bh.additionalData ?? const <String, dynamic>{})
        .entries
        .where(
          (e) =>
              !isTechnicalAdditionalDataKey(e.key) &&
              e.value != null &&
              e.value.toString().trim().isNotEmpty,
        )
        .toList();

    final byKind = _houseKind == null
        ? metrics.linkedHouses
        : metrics.linkedHouses.where((h) => resolveHouseBuildingKind(h) == _houseKind).toList();
    final filteredHouses = _houseQuery.trim().isEmpty
        ? byKind
        : AddressSearchQuery(_houseQuery).houses(byKind);
    final displayedHouses = _showAllHouses
        ? filteredHouses
        : filteredHouses.take(10).toList();

    Widget houseTile(SavedLocationResponse loc) {
      final locColorStatus = mapData.colorStatusForLocation(loc.id);
      final locHasInc = locColorStatus != 'normal';
      final inGraph = mapData.connectedLocationIds.contains(loc.id);
      return ListTile(
        dense: true,
        leading: Icon(
          Icons.home_rounded,
          size: 20,
          color: locHasInc
              ? (locColorStatus == 'full'
                  ? AppTheme.red(context)
                  : AppTheme.orange(context))
              : AppTheme.green(context),
        ),
        title: Text(
          compactHouseAddress(loc.name, query: _houseQuery).label,
          semanticsLabel: loc.name,
          softWrap: true,
          style: const TextStyle(
            fontSize: 12.8,
            height: 1.2,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          [
            houseRegistryLabel(loc),
            if (loc.residentsCount != null && loc.residentsCount! > 0)
              'Жильцов: ${loc.residentsCount}',
            if (inGraph) 'В графе сети',
            if (loc.isOffBalance == true) 'Вне баланса',
          ].join(' • '),
          style: TextStyle(
            fontSize: 11.5,
            color: cs.onSurface.withAlpha(150),
          ),
        ),
        trailing: const Icon(Icons.chevron_right_rounded, size: 18),
        onTap: () {
          Navigator.of(context).pop();
          widget.onOpenHouse(loc);
        },
      );
    }

    final recentIncidents = <IncidentResponse>[
      ...metrics.activeIncidents,
      ...metrics.allIncidents
          .where((i) => !metrics.activeIncidents.any((a) => a.id == i.id))
          .take(5),
    ];

    return DraggableScrollableSheet(
      initialChildSize: 0.84,
      minChildSize: 0.48,
      maxChildSize: 0.96,
      expand: false,
      builder: (ctx, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
          ),
          child: Column(
            children: [
              // Верхняя ручка и шапка
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 4),
                child: Container(
                  width: 38,
                  height: 4.5,
                  decoration: BoxDecoration(
                    color: cs.onSurface.withAlpha(55),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 12, 10),
                child: Row(
                  children: [
                    IosSquircleIcon(
                      icon: Icons.factory_rounded,
                      color: statusColor,
                      size: 38,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                boilerHouseDisplayTitle(bh),
                                softWrap: true,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  height: 1.2,
                                ),
                              ),
                              IosStatusPill(
                                label: statusLabel,
                                color: statusColor,
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            bh.address,
                            softWrap: true,
                            style: theme.textTheme.bodySmall?.copyWith(
                              height: 1.22,
                              color: cs.onSurface.withAlpha(175),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (canEditBh)
                      IosCircleIconButton(
                        key: const ValueKey('boiler_detail_edit_btn'),
                        icon: Icons.edit_rounded,
                        tooltip: 'Редактировать котельную',
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onEditBoilerHouse(bh);
                        },
                      ),
                    const SizedBox(width: 6),
                    IosCircleIconButton(
                      icon: Icons.close_rounded,
                      tooltip: 'Закрыть',
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: AppTheme.glassBorder(context)),

              // Прокручиваемое содержимое полной карточки
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
                  children: [
                    // ── 1. Ключевые показатели ──
                    Row(
                      children: [
                        Expanded(
                          child: _KpiBox(
                            icon: Icons.home_work_outlined,
                            color: AppTheme.accent(context),
                            label: 'Домов',
                            value: '${metrics.housesCount}',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _KpiBox(
                            icon: Icons.people_outline_rounded,
                            color: AppTheme.systemIndigo,
                            label: 'Жильцов',
                            value: '${metrics.totalResidents}',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _KpiBox(
                            icon: Icons.local_fire_department_rounded,
                            color: AppTheme.orange(context),
                            label: 'Котлов',
                            value: '${eqSummary?.boilersTotal ?? bh.totalBoilersCount ?? 1}',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _KpiBox(
                            icon: Icons.warning_amber_rounded,
                            color: metrics.hasActiveIncidents
                                ? statusColor
                                : AppTheme.green(context),
                            label: 'Аварий',
                            value: '${metrics.activeIncidentsCount}',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // ── 1.5. Вход в Цифровой двойник и онлайн-телеметрию ──
                    if (canReadEquipment) ...[
                      IosGlassCard(
                        key: const ValueKey('boiler_detail_digital_twin_card'),
                        tintColor: liveOverview != null
                            ? TelemetryFormat.statusColor(
                                liveOverview.overallStatus,
                                theme.brightness,
                              )
                            : const Color(0xFF0D9488),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        onTap: () {
                          final nav = Navigator.of(context);
                          nav.pop();
                          if (widget.onOpenDigitalTwin != null) {
                            widget.onOpenDigitalTwin!(bh);
                          } else {
                            nav.push(
                              MaterialPageRoute(
                                builder: (_) => BoilerDigitalTwinScreen(
                                  boilerHouseId: bh.id,
                                  initialTitle: boilerHouseDisplayTitle(bh),
                                ),
                              ),
                            );
                          }
                        },
                        child: Row(
                          children: [
                            IosSquircleIcon(
                              icon: Icons.hub_rounded,
                              color: liveOverview != null
                                  ? TelemetryFormat.statusColor(
                                      liveOverview.overallStatus,
                                      theme.brightness,
                                    )
                                  : const Color(0xFF0D9488),
                              size: 38,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Flexible(
                                        child: Text(
                                          'Цифровой двойник',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      if (liveOverview?.isOnline == true) ...[
                                        const SizedBox(width: 6),
                                        IosStatusPill(
                                          showDot: true,
                                          color: TelemetryFormat.statusColor(
                                            liveOverview!.overallStatus,
                                            theme.brightness,
                                          ),
                                          label: liveOverview.sourceLabel,
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    liveOverview != null
                                        ? [
                                            if (!liveOverview.isOnline) liveOverview.sourceLabel,
                                            if (liveOverview.supplyTempC != null)
                                              'Подача ${TelemetryFormat.numRu(liveOverview.supplyTempC)}°C',
                                            if (liveOverview.returnTempC != null)
                                              'Обратка ${TelemetryFormat.numRu(liveOverview.returnTempC)}°C',
                                            if (liveOverview.thermalPowerGcalH != null)
                                              '${TelemetryFormat.numRu(liveOverview.thermalPowerGcalH)} Гкал/ч',
                                            if (liveOverview.efficiencyPct != null)
                                              'КПД ${TelemetryFormat.numRu(liveOverview.efficiencyPct, decimals: 0)}%',
                                          ].join(' • ')
                                        : 'Схема котлов (1..N, Н, П, Г, Э), телеметрия, тренды и тренажёр',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.8,
                                      color: cs.onSurface.withAlpha(175),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 20,
                              color: cs.onSurface.withAlpha(140),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],

                    // Предупреждение по отключённым жильцам при активной аварии
                    if (metrics.residentsWithoutHeating > 0 ||
                        metrics.residentsWithoutHotWater > 0) ...[
                      IosGlassCard(
                        tintColor: AppTheme.red(context),
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            IosSquircleIcon(
                              icon: Icons.report_problem_rounded,
                              color: AppTheme.red(context),
                              size: 30,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (metrics.residentsWithoutHeating > 0)
                                    Text(
                                      'Без отопления: ${metrics.residentsWithoutHeating} чел.',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.red(context),
                                      ),
                                    ),
                                  if (metrics.residentsWithoutHotWater > 0)
                                    Text(
                                      'Без ГВС: ${metrics.residentsWithoutHotWater} чел.',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.red(context),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],

                    // ── 2. Паспортные и технические характеристики котельной ──
                    BaseCard(
                      padding: EdgeInsets.zero,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _CardHeaderRow(
                            icon: Icons.info_outline_rounded,
                            color: AppTheme.accent(context),
                            title: 'Паспорт и характеристики',
                            trailing: TextButton.icon(
                              onPressed: () => _open2Gis(bh.latitude, bh.longitude),
                              icon: const Icon(Icons.directions_rounded, size: 16),
                              label: const Text('2ГИС'),
                            ),
                          ),
                          Divider(height: 1, color: AppTheme.glassBorder(context)),
                          IosDetailRow(
                            icon: Icons.location_on_rounded,
                            iconColor: AppTheme.orange(context),
                            label: 'Адрес',
                            value: bh.address.trim().isNotEmpty ? bh.address : 'Не указан',
                            onTap: () => _copyText(bh.address, 'Адрес котельной скопирован'),
                          ),
                          _insetDivider(context),
                          IosDetailRow(
                            icon: Icons.my_location_rounded,
                            iconColor: AppTheme.accent(context),
                            label: 'Координаты',
                            value:
                                '${bh.latitude.toStringAsFixed(6)}, ${bh.longitude.toStringAsFixed(6)}',
                            onTap: () => _copyText(
                              '${bh.latitude.toStringAsFixed(6)}, ${bh.longitude.toStringAsFixed(6)}',
                              'Координаты скопированы',
                            ),
                          ),
                          _insetDivider(context),
                          IosDetailRow(
                            icon: Icons.tag_rounded,
                            label: 'Номер участка',
                            value: bh.siteNumber?.trim().isNotEmpty == true
                                ? bh.siteNumber!.trim()
                                : 'Не указан',
                          ),
                          _insetDivider(context),
                          IosDetailRow(
                            icon: Icons.person_outline_rounded,
                            iconColor: AppTheme.systemIndigo,
                            label: 'Начальник участка',
                            value: bh.siteManager?.trim().isNotEmpty == true
                                ? bh.siteManager!.trim()
                                : 'Не назначен',
                          ),
                          _insetDivider(context),
                          IosDetailRow(
                            icon: Icons.local_fire_department_rounded,
                            iconColor: AppTheme.orange(context),
                            label: 'Количество котлов',
                            value: '${bh.totalBoilersCount ?? 1} шт.',
                          ),
                          for (final entry in extraEntries) ...[
                            _insetDivider(context),
                            IosDetailRow(
                              icon: Icons.tune_rounded,
                              label: _humanizeAdditionalKey(entry.key),
                              value: _formatAdditionalValue(entry.value),
                            ),
                          ],
                          if (bh.updatedAt != null || bh.createdAt.isNotEmpty) ...[
                            _insetDivider(context),
                            IosDetailRow(
                              icon: Icons.schedule_rounded,
                              label: bh.updatedAt != null ? 'Обновлена' : 'Создана',
                              value: _formatIsoDate(bh.updatedAt ?? bh.createdAt),
                            ),
                          ],
                          if (bh.boilerHouseUUID != null &&
                              bh.boilerHouseUUID!.isNotEmpty) ...[
                            _insetDivider(context),
                            IosDetailRow(
                              icon: Icons.fingerprint_rounded,
                              label: 'UUID',
                              value: bh.boilerHouseUUID!,
                              onTap: () => _copyText(bh.boilerHouseUUID!, 'UUID скопирован'),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Фотографии котельной (если есть)
                    if (bhPhotos.isNotEmpty) ...[
                      BaseCard(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Фотографии котельной (${bhPhotos.length})',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              height: 76,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: bhPhotos.length,
                                separatorBuilder: (_, _) => const SizedBox(width: 8),
                                itemBuilder: (_, idx) {
                                  final p = bhPhotos[idx];
                                  final thumb = (p.thumbnailUrl != null &&
                                          p.thumbnailUrl!.isNotEmpty)
                                      ? p.thumbnailUrl!
                                      : p.url;
                                  return GestureDetector(
                                    onTap: () {
                                      final changes = ref.read(syncRepositoryProvider).watchBoilerPhotos(bh.id);
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => FullscreenImageViewer(
                                            photos: bhPhotos,
                                            changes: changes,
                                            initialIndex: idx,
                                            title: boilerHouseDisplayTitle(bh),
                                          ),
                                        ),
                                      );
                                    },
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(10),
                                      child: OfflinePhotoImage(
                                        thumb,
                                        width: 76,
                                        height: 76,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, _, _) => Container(
                                          width: 76,
                                          height: 76,
                                          color: cs.surfaceContainerHighest,
                                          child: const Icon(
                                            Icons.broken_image_outlined,
                                            size: 20,
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],

                    // ── 2.5. Котлы, общекотельное оборудование и баланс мощности ──
                    if (canReadEquipment) ...[
                      _BoilerHouseEquipmentCard(
                        boilerHouseId: bh.id,
                        summary: eqSummary,
                        isLoading: eqSummaryAsync.isLoading && eqSummary == null,
                        canWrite: canWriteEquipment,
                        exportingXlsx: _exportingPassport,
                        onExportXlsx: () => _exportEquipmentPassportXlsx(bh.id),
                        onRefresh: () => ref.invalidate(
                          boilerHouseEquipmentSummaryProvider(bh.id),
                        ),
                        onCreateUnit: () async {
                          final created = await showCreateEquipmentUnitDialog(
                            context,
                            boilerHouseId: bh.id,
                          );
                          if (created != null) {
                            ref.invalidate(
                              boilerHouseEquipmentSummaryProvider(bh.id),
                            );
                          }
                        },
                        onOpenUnit: (unit) {
                          if (unit.id == null) return;
                          showEquipmentUnitDetailSheet(
                            context,
                            unitId: unit.id!,
                            boilerHouseId: bh.id,
                            onChanged: () => ref.invalidate(
                              boilerHouseEquipmentSummaryProvider(bh.id),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 14),
                    ],

                    // ── 3. Новый блок «Тепловая сеть котельной» ──
                    if (canReadNetwork) ...[
                      BaseCard(
                        padding: EdgeInsets.zero,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const _CardHeaderRow(
                              icon: Icons.timeline_rounded,
                              color: HeatingNetworkPalette.steelPpuPe,
                              title: 'Тепловая сеть котельной',
                            ),
                            Divider(height: 1, color: AppTheme.glassBorder(context)),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: _NetworkStatCell(
                                          label: 'Узлы / ТК',
                                          value:
                                              '${metrics.nodesCount} (ТК: ${metrics.chambersCount})',
                                          color: HeatingNetworkPalette.steelPpuOc,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: _NetworkStatCell(
                                          label: 'Участков',
                                          value: '${metrics.segmentsCount}',
                                          color: HeatingNetworkPalette.steelPpuPe,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: _NetworkStatCell(
                                          label: 'Протяжённость (в 1-тр)',
                                          value:
                                              '${formatNetworkLength(metrics.totalLengthM)} (${formatNetworkLength(metrics.singlePipeLengthM)})',
                                          color: HeatingNetworkPalette.steelPpm,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: _NetworkStatCell(
                                          label: 'Проблемных (ветхих / 3 г.)',
                                          value: '${metrics.problematicSegmentsCount}',
                                          color: metrics.problematicSegmentsCount > 0
                                              ? HeatingNetworkPalette.ageDilapidated
                                              : HeatingNetworkPalette.ageNew,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      OutlinedButton.icon(
                                        key: const ValueKey('boiler_detail_filter_network_btn'),
                                        onPressed: () {
                                          Navigator.of(context).pop();
                                          widget.onShowNetworkOnMap(bh);
                                        },
                                        icon: const Icon(Icons.filter_alt_outlined, size: 17),
                                        label: const Text('Показать сеть на карте'),
                                      ),
                                      if (canWriteNetwork && widget.onOpenNetworkEditor != null)
                                        FilledButton.icon(
                                          key: const ValueKey('boiler_detail_edit_network_btn'),
                                          style: FilledButton.styleFrom(
                                            backgroundColor: HeatingNetworkPalette.steelPpuPe,
                                          ),
                                          onPressed: () {
                                            Navigator.of(context).pop();
                                            widget.onOpenNetworkEditor!(bh);
                                          },
                                          icon: const Icon(Icons.edit_road_rounded, size: 17),
                                          label: const Text('Редактировать сеть'),
                                        ),
                                      if ((canEditBh || canWriteNetwork) &&
                                          widget.onDraw3DBuilding != null)
                                        OutlinedButton.icon(
                                          key: const ValueKey('boiler_detail_draw_3d_btn'),
                                          onPressed: () {
                                            Navigator.of(context).pop();
                                            widget.onDraw3DBuilding!(bh);
                                          },
                                          icon: const Icon(
                                            Icons.view_in_ar_rounded,
                                            size: 17,
                                            color: HeatingNetworkPalette.boiler3dNormal,
                                          ),
                                          label: Text(
                                            parseBoilerBuildingPolygon(bh.additionalData) != null
                                                ? 'Обновить 3D-здание'
                                                : 'Нарисовать 3D-здание',
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],

                    // ── 4. Инциденты котельной ──
                    BaseCard(
                      padding: EdgeInsets.zero,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _CardHeaderRow(
                            icon: Icons.warning_amber_rounded,
                            color: metrics.hasActiveIncidents
                                ? statusColor
                                : AppTheme.orange(context),
                            title:
                                'Инциденты (${metrics.activeIncidentsCount} акт. / ${metrics.allIncidents.length} всего)',
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (canCreateInc && widget.onCreateIncident != null)
                                  TextButton.icon(
                                    key: const ValueKey('boiler_detail_create_inc_btn'),
                                    onPressed: () {
                                      Navigator.of(context).pop();
                                      widget.onCreateIncident!(bh);
                                    },
                                    icon: const Icon(Icons.add_rounded, size: 17),
                                    label: const Text('Создать'),
                                  ),
                                if (widget.onOpenAllIncidents != null)
                                  TextButton(
                                    onPressed: () {
                                      Navigator.of(context).pop();
                                      widget.onOpenAllIncidents!(bh);
                                    },
                                    child: const Text('Все'),
                                  ),
                              ],
                            ),
                          ),
                          Divider(height: 1, color: AppTheme.glassBorder(context)),
                          if (recentIncidents.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(14),
                              child: Text(
                                'Инцидентов по этой котельной не зафиксировано.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurface.withAlpha(150),
                                ),
                              ),
                            )
                          else
                            ...recentIncidents.map((inc) {
                              final dotColor = inc.isActiveNow
                                  ? (inc.colorStatus == 'full'
                                      ? AppTheme.red(context)
                                      : AppTheme.orange(context))
                                  : inc.isScheduledLocal
                                      ? AppTheme.systemIndigo
                                      : AppTheme.green(context);
                              return ListTile(
                                dense: true,
                                leading: Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: dotColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                title: Text(
                                  inc.title ?? 'Инцидент #${inc.id}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  '${inc.journalStatusTitle ?? ''} • ${_formatIsoDate(inc.createdAt)}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: cs.onSurface.withAlpha(150),
                                  ),
                                ),
                                trailing: widget.onOpenIncident != null
                                    ? const Icon(Icons.chevron_right_rounded, size: 18)
                                    : null,
                                onTap: widget.onOpenIncident == null
                                    ? null
                                    : () {
                                        Navigator.of(context).pop();
                                        widget.onOpenIncident!(inc);
                                      },
                              );
                            }),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // ── 5. Обслуживаемые дома ──
                    BaseCard(
                      padding: EdgeInsets.zero,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _CardHeaderRow(
                            icon: Icons.apartment_rounded,
                            color: AppTheme.systemIndigo,
                            title: 'Обслуживаемые дома (${metrics.housesCount})',
                          ),
                          Divider(height: 1, color: AppTheme.glassBorder(context)),
                          if (metrics.housesCount > 6)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                              child: TextField(
                                decoration: InputDecoration(
                                  hintText: 'Поиск дома по адресу…',
                                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                                  isDense: true,
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onChanged: (v) => setState(() => _houseQuery = v),
                              ),
                            ),
                          if (metrics.housesCount > 1 || _houseKind != null)
                            HouseKindFilter(
                              value: _houseKind,
                              boilerHouseId: bh.id,
                              kinds: mapData.directory == null ? houseKindsOf(metrics.linkedHouses) : null,
                              padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                              onChanged: (value) => setState(() {
                                _houseKind = value;
                                _showAllHouses = false;
                              }),
                            ),
                          if (mapData.directory != null)
                            SizedBox(
                              height: 320,
                              child: CustomScrollView(
                                primary: false,
                                slivers: [
                                  PagedHouseList(
                                    boilerHouseId: bh.id,
                                    houseKind: _houseKind,
                                    query: _houseQuery.trim(),
                                    itemBuilder: (_, loc) => houseTile(loc),
                                  ),
                                ],
                              ),
                            )
                          else if (displayedHouses.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(14),
                              child: Text(
                                metrics.housesCount == 0
                                    ? 'К этой котельной дома ещё не привязаны.'
                                    : 'По запросу дома не найдены.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurface.withAlpha(150),
                                ),
                              ),
                            )
                          else ...[
                            ...displayedHouses.map(houseTile),
                            if (filteredHouses.length > 10 && !_showAllHouses)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                                child: TextButton(
                                  onPressed: () => setState(() => _showAllHouses = true),
                                  child: Text(
                                    'Показать все дома (${filteredHouses.length})',
                                  ),
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),

                    // ── 6. Удаление котельной (только под RBAC) ──
                    if (canDeleteBh) ...[
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.red(context),
                          side: BorderSide(
                            color: AppTheme.red(context).withValues(alpha: 0.45),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onDeleteBoilerHouse(bh);
                        },
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: const Text('Удалить котельную'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _insetDivider(BuildContext context) {
    return Divider(
      height: 0.75,
      thickness: 0.75,
      indent: 44,
      endIndent: 16,
      color: AppTheme.glassBorder(context),
    );
  }
}

class _CardHeaderRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final Widget? trailing;

  const _CardHeaderRow({
    required this.icon,
    required this.color,
    required this.title,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 11, 10, 10),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: color, size: 30),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _KpiBox extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String value;

  const _KpiBox({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17, color: color),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: cs.onSurface,
            ),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              color: cs.onSurface.withAlpha(155),
            ),
          ),
        ],
      ),
    );
  }
}

class _NetworkStatCell extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _NetworkStatCell({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: cs.onSurface.withAlpha(160),
            ),
          ),
        ],
      ),
    );
  }
}

class _BoilerHouseEquipmentCard extends StatelessWidget {
  final int boilerHouseId;
  final BoilerHouseEquipmentSummaryModel? summary;
  final bool isLoading;
  final bool canWrite;
  final bool exportingXlsx;
  final VoidCallback onExportXlsx;
  final VoidCallback onRefresh;
  final VoidCallback onCreateUnit;
  final void Function(BoilerEquipmentUnitModel unit) onOpenUnit;

  const _BoilerHouseEquipmentCard({
    required this.boilerHouseId,
    required this.summary,
    required this.isLoading,
    required this.canWrite,
    required this.exportingXlsx,
    required this.onExportXlsx,
    required this.onRefresh,
    required this.onCreateUnit,
    required this.onOpenUnit,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = summary;

    return BaseCard(
      key: const ValueKey('boiler_detail_equipment_card'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _CardHeaderRow(
            icon: Icons.local_fire_department_rounded,
            color: const Color(0xFF0D9488),
            title: s == null
                ? 'Котлы и оборудование'
                : 'Котлы (${s.boilersTotal}) и группы (${s.groupsCount})',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Обновить сводку',
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  onPressed: onRefresh,
                ),
                IconButton(
                  key: const ValueKey('boiler_detail_export_xlsx_btn'),
                  tooltip: 'Паспорт оборудования Excel (.xlsx)',
                  icon: exportingXlsx
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.table_view_rounded, size: 18),
                  onPressed: exportingXlsx ? null : onExportXlsx,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: AppTheme.glassBorder(context)),
          if (isLoading)
            const Padding(
              padding: EdgeInsets.all(18),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (s == null)
            const Padding(
              padding: EdgeInsets.all(14),
              child: Text('Нет данных по оборудованию.'),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Разбивка статусов котлов
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final entry in const [
                        ('active', 'В работе'),
                        ('standby', 'В резерве'),
                        ('maintenance', 'В ремонте'),
                        ('faulty', 'Авария'),
                        ('decommissioned', 'Выведены'),
                      ])
                        if ((s.boilersByStatus[entry.$1] ?? 0) > 0)
                          IosStatusPill(
                            label:
                                '${entry.$2}: ${s.boilersByStatus[entry.$1]}',
                            color: EquipmentCatalogs.unitStatusColor(entry.$1),
                          ),
                      if (s.faultyComponentsCount > 0)
                        IosStatusPill(
                          label: 'Неисправных деталей: ${s.faultyComponentsCount}',
                          color: const Color(0xFFDC2626),
                        ),
                      if (s.verificationsOverdueCount > 0)
                        IosStatusPill(
                          label:
                              'Поверок просрочено: ${s.verificationsOverdueCount}',
                          color: const Color(0xFFDC2626),
                        )
                      else if (s.verificationsDue30dCount > 0)
                        IosStatusPill(
                          label: 'Поверок ≤30д: ${s.verificationsDue30dCount}',
                          color: const Color(0xFFD97706),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // Баланс мощности: установленная / располагаемая / нагрузка домов
                  Row(
                    children: [
                      Expanded(
                        child: _NetworkStatCell(
                          label: 'Установленная',
                          value:
                              '${s.installedThermalPowerMw.toStringAsFixed(2)} МВт (${s.installedThermalPowerGcalH.toStringAsFixed(2)} Гкал/ч)',
                          color: const Color(0xFF2563EB),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _NetworkStatCell(
                          label: 'Располагаемая',
                          value:
                              '${s.availableThermalPowerMw.toStringAsFixed(2)} МВт (${s.availableThermalPowerGcalH.toStringAsFixed(2)} Гкал/ч)',
                          color: s.hasPowerDeficit
                              ? const Color(0xFFDC2626)
                              : const Color(0xFF0D9488),
                        ),
                      ),
                    ],
                  ),
                  if (s.housesTotalHeatLoadGcalH > 0) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: (s.hasPowerDeficit
                                ? const Color(0xFFDC2626)
                                : s.needsStandbyStart
                                    ? const Color(0xFFD97706)
                                    : const Color(0xFF0D9488))
                            .withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Нагрузка домов (${s.connectedHousesCount}): ${s.housesTotalHeatLoadGcalH.toStringAsFixed(2)} Гкал/ч',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Text(
                                s.hasPowerDeficit
                                    ? 'Дефицит ${s.powerMarginGcalH.toStringAsFixed(2)} Гкал/ч'
                                    : s.needsStandbyStart
                                        ? 'Нужно растопить резерв'
                                        : 'Запас +${s.powerMarginGcalH.toStringAsFixed(2)} Гкал/ч',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  color: s.hasPowerDeficit
                                      ? const Color(0xFFDC2626)
                                      : s.needsStandbyStart
                                          ? const Color(0xFFD97706)
                                          : const Color(0xFF0D9488),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              minHeight: 6,
                              value: s.availableThermalPowerGcalH > 0
                                  ? (s.housesTotalHeatLoadGcalH /
                                          s.availableThermalPowerGcalH)
                                      .clamp(0.0, 1.0)
                                  : 1.0,
                              color: s.hasPowerDeficit
                                  ? const Color(0xFFDC2626)
                                  : s.needsStandbyStart
                                      ? const Color(0xFFD97706)
                                      : const Color(0xFF0D9488),
                              backgroundColor:
                                  cs.surfaceContainerHighest.withValues(alpha: 0.7),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: 10),
                  // Список котлов и общекотельных групп (кликабельно → карточка котла)
                  for (final u in s.units) ...[
                    InkWell(
                      key: ValueKey('boiler_detail_unit_tile_${u.id ?? u.localUuid}'),
                      borderRadius: BorderRadius.circular(11),
                      onTap: () => onOpenUnit(u),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 7,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: EquipmentCatalogs.unitStatusColor(u.status)
                                    .withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(9),
                              ),
                              child: Icon(
                                EquipmentCatalogs.unitTypeIcon(u.unitType),
                                size: 17,
                                color: EquipmentCatalogs.unitStatusColor(u.status),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          u.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      IosStatusPill(
                                        label: EquipmentCatalogs
                                                .unitStatusLabels[u.status] ??
                                            u.status,
                                        color: EquipmentCatalogs.unitStatusColor(
                                          u.status,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    [
                                      if (u.model != null && u.model!.isNotEmpty)
                                        u.model!,
                                      if (u.effectivePowerMw > 0)
                                        '${u.effectivePowerMw.toStringAsFixed(2)} МВт',
                                      'Узлов: ${u.componentsCount}',
                                      if (u.faultyComponentsCount > 0)
                                        'Неиспр.: ${u.faultyComponentsCount}',
                                    ].join(' • '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: u.faultyComponentsCount > 0
                                          ? const Color(0xFFDC2626)
                                          : cs.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(Icons.chevron_right_rounded, size: 18),
                          ],
                        ),
                      ),
                    ),
                    Divider(height: 1, color: AppTheme.glassBorder(context)),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (canWrite)
                        FilledButton.tonalIcon(
                          key: const ValueKey('boiler_detail_add_unit_btn'),
                          onPressed: onCreateUnit,
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: const Text('Добавить котёл / группу'),
                        ),
                      OutlinedButton.icon(
                        onPressed: exportingXlsx ? null : onExportXlsx,
                        icon: const Icon(Icons.download_rounded, size: 17),
                        label: const Text('Паспорт Excel'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
