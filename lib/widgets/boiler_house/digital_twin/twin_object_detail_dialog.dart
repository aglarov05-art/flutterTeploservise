/// Подробная «Карточка объекта» Цифрового двойника котельной
/// (котёл `1..N`, сетевой насос `Н`, подпитка `П`, ГРУ `Г`, электрощит `Э`):
/// - Кнопка возврата `К оборудованию` и `×`;
/// - Шапка с иконкой типа агрегата, названием, бейджем состояния, адресом котельной и быстрыми действиями;
/// - Левая карточка **«Цифровой паспорт»**: 6 ключевых полей (Инвентарный №, Модель, Год ввода,
///   Наработка, Техническое состояние, Связь с АСУ ТП) + 2 цветные плашки ТО
///   (Последнее техническое обслуживание, Следующее обслуживание);
/// - Правая карточка **«Текущие параметры»** (подсвеченные плашки живых показаний с автообновлением)
///   + блок **«Диагностика»** (результат контроля, рекомендация и кнопка создания инцидента);
/// - Прямой переход к полному 4-вкладочному паспорту запчастей/схем (`EquipmentUnitDetailSheet`),
///   если агрегат связан с `BoilerEquipmentUnit`.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/equipment_models.dart';
import '../../../models/telemetry_models.dart';
import '../../../providers/boiler_digital_twin_provider.dart';
import '../../../services/equipment_service.dart';
import '../../../utils/app_theme.dart';
import 'twin_node_popover.dart';

/// Открывает подробную «Карточку объекта» поверх Цифрового двойника котельной.
Future<void> showTwinObjectDetailDialog(
  BuildContext context, {
  required int boilerHouseId,
  required String boilerHouseAddress,
  required UnitTelemetryModel initialUnit,
  required BoilerTelemetryLatestModel initialLatest,
  List<BoilerTelemetryEventModel> initialActiveEvents = const [],
  void Function(String? nodeKey, String title)? onShowTrend,
  void Function(int equipmentUnitId)? onOpenFullEquipmentPassport,
  void Function(BoilerTelemetryEventModel event)? onCreateOrOpenIncident,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Карточка объекта',
    barrierColor: Colors.black.withValues(alpha: 0.45),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (ctx, _, _) {
      return TwinObjectDetailView(
        boilerHouseId: boilerHouseId,
        boilerHouseAddress: boilerHouseAddress,
        initialUnit: initialUnit,
        initialLatest: initialLatest,
        initialActiveEvents: initialActiveEvents,
        onShowTrend: onShowTrend,
        onOpenFullEquipmentPassport: onOpenFullEquipmentPassport,
        onCreateOrOpenIncident: onCreateOrOpenIncident,
      );
    },
    transitionBuilder: (ctx, anim, _, child) {
      final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class TwinObjectDetailView extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final String boilerHouseAddress;
  final UnitTelemetryModel initialUnit;
  final BoilerTelemetryLatestModel initialLatest;
  final List<BoilerTelemetryEventModel> initialActiveEvents;
  final void Function(String? nodeKey, String title)? onShowTrend;
  final void Function(int equipmentUnitId)? onOpenFullEquipmentPassport;
  final void Function(BoilerTelemetryEventModel event)? onCreateOrOpenIncident;

  const TwinObjectDetailView({
    super.key,
    required this.boilerHouseId,
    required this.boilerHouseAddress,
    required this.initialUnit,
    required this.initialLatest,
    this.initialActiveEvents = const [],
    this.onShowTrend,
    this.onOpenFullEquipmentPassport,
    this.onCreateOrOpenIncident,
  });

  @override
  ConsumerState<TwinObjectDetailView> createState() => _TwinObjectDetailViewState();
}

class _TwinObjectDetailViewState extends ConsumerState<TwinObjectDetailView> {
  EquipmentUnitDetailModel? _equipmentDetail;

  @override
  void initState() {
    super.initState();
    _loadEquipmentDetailIfLinked();
  }

  Future<void> _loadEquipmentDetailIfLinked() async {
    final eqId = widget.initialUnit.equipmentUnitId;
    if (eqId == null) return;
    try {
      final detail = await ref.read(equipmentServiceProvider).getUnitDetail(eqId);
      if (mounted) {
        setState(() => _equipmentDetail = detail);
      }
    } catch (_) {
      // В офлайне или без прав чтения оборудования карточка полностью работает по данным телеметрии.
    }
  }

  UnitTelemetryModel _resolveLiveUnit(BoilerDigitalTwinState twinState) {
    final liveUnits = twinState.twin?.latest?.units;
    if (liveUnits != null) {
      for (final u in liveUnits) {
        if (u.nodeKey == widget.initialUnit.nodeKey) return u;
      }
    }
    return widget.initialUnit;
  }

  BoilerTelemetryEventModel? _findMatchingEvent(
    List<BoilerTelemetryEventModel> events,
    UnitTelemetryModel unit,
  ) {
    return TelemetryAlertResolver.matchEventForUnit(unit, events);
  }

  IconData _unitIcon(String kind) {
    switch (kind) {
      case 'boiler':
        return Icons.hot_tub_rounded;
      case 'network_pump':
      case 'makeup_pump':
        return Icons.cyclone_rounded;
      case 'gas_unit':
        return Icons.local_fire_department_rounded;
      case 'electrical_panel':
        return Icons.electric_bolt_rounded;
      case 'heat_exchanger':
        return Icons.swap_horiz_rounded;
      case 'water_treatment':
        return Icons.water_drop_rounded;
      default:
        return Icons.precision_manufacturing_rounded;
    }
  }

  String _resolveModelName(UnitTelemetryModel unit) {
    if (unit.modelName != null && unit.modelName!.trim().isNotEmpty) {
      return unit.modelName!.trim();
    }
    final eq = _equipmentDetail?.unit;
    if (eq != null) {
      final parts = [
        if (eq.manufacturer != null && eq.manufacturer!.trim().isNotEmpty) eq.manufacturer!.trim(),
        if (eq.model != null && eq.model!.trim().isNotEmpty) eq.model!.trim(),
      ];
      if (parts.isNotEmpty) return parts.join(' ');
    }
    return '—';
  }

  String _resolveCommissionedYear() {
    final year = _equipmentDetail?.unit.commissionedYear;
    return year == null ? '—' : '$year';
  }

  String _resolveTechnicalCondition(UnitTelemetryModel unit) {
    if (unit.isFault) return 'Авария';
    if (unit.isWarning) return 'Внимание';
    final eq = _equipmentDetail?.unit;
    if (eq == null || eq.componentsCount == 0) return '—';
    return 'Неисправно узлов: ${eq.faultyComponentsCount} из ${eq.componentsCount}';
  }

  DateTime? _resolveLastMaintenanceDate(UnitTelemetryModel unit) {
    if (unit.lastMaintenanceAt != null) return unit.lastMaintenanceAt;
    final logs = _equipmentDetail?.changeLogs;
    if (logs != null) {
      for (final log in logs) {
        if (log.eventType == 'maintenance') {
          final rawTs = log.performedAt.isNotEmpty ? log.performedAt : (log.createdAt ?? '');
          final parsed = DateTime.tryParse(rawTs);
          if (parsed != null) return parsed;
        }
      }
    }
    return null;
  }

  String _resolveNextMaintenanceLabel(UnitTelemetryModel unit) {
    if (unit.nextMaintenanceHoursLeft != null) {
      final hours = unit.nextMaintenanceHoursLeft!;
      if (hours < 0) return 'Просрочено на ${hours.abs()} ч';
      return hours == 0 ? 'Срок наступил' : 'через $hours ч';
    }
    if (unit.nextInspectionAt != null) {
      return TwinNodePopoverCard.formatDateRu(unit.nextInspectionAt);
    }
    final eqNext = _equipmentDetail?.unit.nextInspectionAt;
    if (eqNext != null && eqNext.isNotEmpty) {
      final parsed = DateTime.tryParse(eqNext);
      return parsed != null ? TwinNodePopoverCard.formatDateRu(parsed) : eqNext;
    }
    return '—';
  }

  @override
  Widget build(BuildContext context) {
    final twinState = ref.watch(boilerDigitalTwinProvider(widget.boilerHouseId));
    final latest = twinState.twin?.latest ?? widget.initialLatest;
    final activeEvents = twinState.twin?.activeEvents ?? widget.initialActiveEvents;
    final unit = _resolveLiveUnit(twinState);
    final address = (twinState.twin?.boilerHouseAddress.isNotEmpty == true)
        ? twinState.twin!.boilerHouseAddress
        : widget.boilerHouseAddress;
    final matchedEvent = _findMatchingEvent(activeEvents, unit);

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final screenW = MediaQuery.sizeOf(context).width;
    final isWide = screenW >= 780;
    final isCompact = screenW < 640;

    final pageBg = isDark ? const Color(0xFF0E1624) : const Color(0xFFF1F5F8);
    final cardBg = isDark ? const Color(0xFF162032) : Colors.white;
    final cardBorder = isDark
        ? Colors.white.withValues(alpha: 0.09)
        : const Color(0xFFE2E8F0);

    final invNumber = TwinNodePopoverCard.fallbackInventoryNumber(unit);
    final modelName = _resolveModelName(unit);
    final commissionedYear = _resolveCommissionedYear();
    final techCondition = _resolveTechnicalCondition(unit);
    final lastMaintDate = _resolveLastMaintenanceDate(unit);
    final nextMaintLabel = _resolveNextMaintenanceLabel(unit);
    final effectiveSev = TelemetryAlertResolver.resolveUnitSeverity(unit, activeEvents);
    final isEffectiveFault = effectiveSev == 'critical';
    final isEffectiveWarning = effectiveSev == 'warning';
    final nextMaintUrgent = isEffectiveFault ||
        (unit.nextMaintenanceHoursLeft != null && unit.nextMaintenanceHoursLeft! <= 150);

    final statusBg = isEffectiveFault
        ? (isDark ? const Color(0xFF451A1D) : const Color(0xFFFEE2E2))
        : (isEffectiveWarning
            ? (isDark ? const Color(0xFF422A11) : const Color(0xFFFEF3C7))
            : (unit.state == 'running'
                ? (isDark ? const Color(0xFF0F3530) : const Color(0xFFD1FAE5))
                : (isDark ? const Color(0xFF1E293B) : const Color(0xFFE2E8F0))));
    final statusFg = isEffectiveFault
        ? (isDark ? const Color(0xFFFF8A80) : const Color(0xFFDC2626))
        : (isEffectiveWarning
            ? (isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309))
            : (unit.state == 'running'
                ? (isDark ? const Color(0xFF34D399) : const Color(0xFF047857))
                : onSurface.withValues(alpha: 0.72)));
    final statusBadgeText = isEffectiveFault && !unit.isFault
        ? 'Авария'
        : (isEffectiveWarning && !unit.isWarning ? 'Внимание' : unit.stateLabel);

    final passportCard = _buildPassportCard(
      cardBg: cardBg,
      cardBorder: cardBorder,
      isDark: isDark,
      onSurface: onSurface,
      invNumber: invNumber,
      modelName: modelName,
      commissionedYear: commissionedYear,
      operatingHours: TelemetryFormat.hoursRu(unit.operatingHours),
      techCondition: techCondition,
      latest: latest,
      lastMaintStr: TwinNodePopoverCard.formatDateRu(lastMaintDate),
      nextMaintStr: nextMaintLabel,
      nextMaintUrgent: nextMaintUrgent,
      unit: unit,
    );

    final paramsCard = _buildParamsAndDiagnosticsCard(
      context: context,
      cardBg: cardBg,
      cardBorder: cardBorder,
      isDark: isDark,
      onSurface: onSurface,
      unit: unit,
      latest: latest,
      matchedEvent: matchedEvent,
    );

    return SafeArea(
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(isCompact ? 8 : 20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120, maxHeight: 860),
            child: Material(
              key: ValueKey('twin_object_detail_dialog_${unit.nodeKey}'),
              color: pageBg,
              elevation: 18,
              borderRadius: BorderRadius.circular(isCompact ? 20 : 24),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // ── Верхняя навигационная строка: «К оборудованию» и «×» ──
                  Padding(
                    padding: EdgeInsets.fromLTRB(isCompact ? 14 : 24, 16, isCompact ? 14 : 20, 6),
                    child: Row(
                      children: [
                        Material(
                          color: cardBg,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(11),
                            side: BorderSide(color: cardBorder),
                          ),
                          child: InkWell(
                            key: const ValueKey('twin_object_back_btn'),
                            borderRadius: BorderRadius.circular(11),
                            onTap: () {
                              HapticFeedback.selectionClick();
                              Navigator.of(context).pop();
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                              child: Text(
                                'К оборудованию',
                                style: TextStyle(
                                  fontSize: 13.2,
                                  fontWeight: FontWeight.w600,
                                  color: onSurface.withValues(alpha: 0.85),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const Spacer(),
                        if (widget.onShowTrend != null) ...[
                          Material(
                            color: cardBg,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(11),
                              side: BorderSide(color: cardBorder),
                            ),
                            child: InkWell(
                              key: const ValueKey('twin_object_trend_btn'),
                              borderRadius: BorderRadius.circular(11),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                widget.onShowTrend!(unit.nodeKey, unit.label);
                              },
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: isCompact ? 10 : 12,
                                  vertical: 8,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.show_chart_rounded,
                                      size: 16,
                                      color: AppTheme.accent(context),
                                    ),
                                    if (!isCompact) ...[
                                      const SizedBox(width: 5),
                                      Text(
                                        'Тренд',
                                        style: TextStyle(
                                          fontSize: 12.8,
                                          fontWeight: FontWeight.w600,
                                          color: onSurface.withValues(alpha: 0.85),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Material(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.08)
                              : Colors.black.withValues(alpha: 0.055),
                          borderRadius: BorderRadius.circular(10),
                          child: InkWell(
                            key: const ValueKey('twin_object_close_btn'),
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              HapticFeedback.selectionClick();
                              Navigator.of(context).pop();
                            },
                            child: SizedBox(
                              width: 34,
                              height: 34,
                              child: Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: onSurface.withValues(alpha: 0.72),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // ── Шапка объекта: иконка, название, бейдж состояния, адрес ──
                  Padding(
                    padding: EdgeInsets.fromLTRB(isCompact ? 14 : 24, 6, isCompact ? 14 : 24, 14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: isCompact ? 42 : 48,
                          height: isCompact ? 42 : 48,
                          decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFF0D9488).withValues(alpha: 0.18)
                                : const Color(0xFFE6F4F1),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            _unitIcon(unit.kind),
                            color: const Color(0xFF0D9488),
                            size: isCompact ? 22 : 25,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 10,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    unit.label,
                                    style: TextStyle(
                                      fontSize: isCompact ? 20 : 24,
                                      fontWeight: FontWeight.w800,
                                      color: onSurface,
                                      letterSpacing: -0.4,
                                      height: 1.15,
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: statusBg,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      statusBadgeText,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: statusFg,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${unit.kindSubtitle} · $invNumber · $address',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.8,
                                  color: onSurface.withValues(alpha: 0.56),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  // ── Прокручиваемое 2-колоночное тело (Цифровой паспорт | Текущие параметры + Диагностика) ──
                  Flexible(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                        isCompact ? 14 : 24,
                        2,
                        isCompact ? 14 : 24,
                        isCompact ? 16 : 24,
                      ),
                      child: isWide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 11, child: passportCard),
                                const SizedBox(width: 18),
                                Expanded(flex: 9, child: paramsCard),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                paramsCard,
                                const SizedBox(height: 14),
                                passportCard,
                              ],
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

  String? _sourceLabel(BoilerTelemetryLatestModel latest) => switch (latest.source) {
    'passport' => 'Паспорт',
    'manual_shift' => 'Замер смены',
    'simulator' => 'Тренажёр',
    _ => null,
  };

  bool _isOnline(BoilerTelemetryLatestModel latest) =>
      _sourceLabel(latest) == null && latest.isOnline && latest.overallStatus != 'offline';

  // Проверяем только показания данного узла. Состояние из паспорта,
  // наработка и наличие канала не являются замерами.
  bool _hasReadings(UnitTelemetryModel unit) => switch (unit.kind) {
    'boiler' => unit.loadPct != null || unit.powerGcalH != null ||
        unit.efficiencyPct != null || unit.flameOn != null || unit.outletTempC != null ||
        unit.flueGasTempC != null || unit.gasRampPressureKpa != null,
    'network_pump' || 'makeup_pump' => unit.vfdHz != null || unit.flowM3H != null ||
        unit.powerKw != null || unit.headM != null || unit.currentA != null ||
        unit.vibrationMmS != null,
    'gas_unit' => unit.gasPressureKgf != null || unit.gasFlowM3H != null ||
        unit.valveOpen != null || (unit.ch4Alarm != null && unit.coAlarm != null),
    'electrical_panel' => unit.inputSource != null || unit.voltageV != null || unit.powerKw != null,
    _ => false,
  };

  Widget _buildPassportCard({
    required Color cardBg,
    required Color cardBorder,
    required bool isDark,
    required Color onSurface,
    required String invNumber,
    required String modelName,
    required String commissionedYear,
    required String operatingHours,
    required String techCondition,
    required BoilerTelemetryLatestModel latest,
    required String lastMaintStr,
    required String nextMaintStr,
    required bool nextMaintUrgent,
    required UnitTelemetryModel unit,
  }) {
    final source = _sourceLabel(latest);
    final isOnline = _isOnline(latest);
    final dividerColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : const Color(0xFFF1F5F9);

    return Container(
      key: const ValueKey('twin_object_passport_card'),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: cardBorder),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.035),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Цифровой паспорт',
            style: TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w800,
              color: onSurface,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 16),

          _PassportPairRow(
            leftLabel: 'Инвентарный номер',
            leftValue: invNumber,
            rightLabel: 'Модель',
            rightValue: modelName,
            dividerColor: dividerColor,
          ),
          _PassportPairRow(
            leftLabel: 'Год ввода',
            leftValue: commissionedYear,
            rightLabel: 'Наработка',
            rightValue: operatingHours,
            dividerColor: dividerColor,
          ),
          _PassportPairRow(
            leftLabel: 'Техническое состояние',
            leftValue: techCondition,
            rightLabel: source != null ? 'Источник данных' : 'Связь с АСУ ТП',
            rightValue: source ?? (isOnline ? 'Онлайн' : 'Офлайн'),
            rightValueColor: source != null ? null : isOnline
                ? (isDark ? const Color(0xFF34D399) : const Color(0xFF0F766E))
                : const Color(0xFFDC2626),
            dividerColor: dividerColor,
            showDivider: false,
          ),

          const SizedBox(height: 16),

          // Плашка: Последнее техническое обслуживание (бирюзовая полоска слева)
          _AccentCalloutTile(
            label: 'Последнее техническое обслуживание',
            value: lastMaintStr,
            barColor: const Color(0xFF0D9488),
            backgroundColor: isDark
                ? const Color(0xFF0D9488).withValues(alpha: 0.14)
                : const Color(0xFFECFDF5),
            valueColor: onSurface,
          ),
          const SizedBox(height: 10),

          // Плашка: Следующее обслуживание (красная/коралловая при срочном ТО или аварии)
          _AccentCalloutTile(
            label: 'Следующее обслуживание',
            value: nextMaintStr,
            barColor: nextMaintUrgent
                ? const Color(0xFFDC2626)
                : const Color(0xFF0D9488),
            backgroundColor: nextMaintUrgent
                ? (isDark
                    ? const Color(0xFFDC2626).withValues(alpha: 0.16)
                    : const Color(0xFFFEF2F2))
                : (isDark
                    ? const Color(0xFF0D9488).withValues(alpha: 0.14)
                    : const Color(0xFFF0FDFA)),
            valueColor: nextMaintUrgent
                ? (isDark ? const Color(0xFFFF8A80) : const Color(0xFFB91C1C))
                : onSurface,
          ),

          // Переход к полному 4-вкладочному паспорту запчастей и схем котла
          if (unit.equipmentUnitId != null &&
              widget.onOpenFullEquipmentPassport != null) ...[
            const SizedBox(height: 14),
            Material(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.05)
                  : const Color(0xFFF8FAFC),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: cardBorder),
              ),
              child: InkWell(
                key: const ValueKey('twin_object_open_full_passport_btn'),
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  HapticFeedback.selectionClick();
                  final eqId = unit.equipmentUnitId!;
                  Navigator.of(context).pop();
                  widget.onOpenFullEquipmentPassport!(eqId);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.build_circle_outlined,
                        size: 18,
                        color: Color(0xFF0D9488),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          'Запчасти, схема и история замен',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: onSurface,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 19,
                        color: onSurface.withValues(alpha: 0.45),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildParamsAndDiagnosticsCard({
    required BuildContext context,
    required Color cardBg,
    required Color cardBorder,
    required bool isDark,
    required Color onSurface,
    required UnitTelemetryModel unit,
    required BoilerTelemetryLatestModel latest,
    required BoilerTelemetryEventModel? matchedEvent,
  }) {
    final isEffectiveFault = unit.isFault || matchedEvent?.isSevere == true;
    final isEffectiveWarning = !isEffectiveFault &&
        (unit.isWarning || (matchedEvent != null && matchedEvent.severity == 'warning'));
    final rows = _buildParameterRows(unit, latest, isDark, isEffectiveFault: isEffectiveFault);

    final String diagnosticVerdict;
    final Color diagBar;
    final Color diagBg;
    final Color diagText;
    if (isEffectiveFault) {
      final reason = (unit.faultText != null && unit.faultText!.isNotEmpty)
          ? unit.faultText!
          : (matchedEvent?.title ?? '');
      diagnosticVerdict = reason.isNotEmpty
          ? '${unit.isFault ? 'Аварийная остановка' : 'Авария'} — $reason'
          : 'Аварийная остановка агрегата';
      diagBar = const Color(0xFFDC2626);
      diagBg = isDark
          ? const Color(0xFFDC2626).withValues(alpha: 0.16)
          : const Color(0xFFFEF2F2);
      diagText = isDark ? const Color(0xFFFF8A80) : const Color(0xFFB91C1C);
    } else if (isEffectiveWarning) {
      final reason = (unit.faultText != null && unit.faultText!.isNotEmpty)
          ? unit.faultText!
          : (matchedEvent?.title ?? '');
      diagnosticVerdict = reason.isNotEmpty
          ? 'Отклонение от нормы — $reason'
          : 'Зафиксировано предупреждение по режиму работы';
      diagBar = const Color(0xFFD97706);
      diagBg = isDark
          ? const Color(0xFFD97706).withValues(alpha: 0.16)
          : const Color(0xFFFFFBEB);
      diagText = isDark ? const Color(0xFFFCD34D) : const Color(0xFFB45309);
    } else {
      if (latest.source == 'passport') {
        diagnosticVerdict = 'Данные паспорта. Онлайн-измерений нет.';
      } else if (latest.source == 'simulator') {
        diagnosticVerdict = 'Учебные данные тренажёра.';
      } else if (latest.source == 'manual_shift') {
        diagnosticVerdict = 'Замер смены. Онлайн-измерений нет.';
      } else if (!_isOnline(latest)) {
        diagnosticVerdict = 'Нет связи. Текущие параметры неизвестны.';
      } else if (unit.state == 'offline' || !_hasReadings(unit)) {
        diagnosticVerdict = 'Показаний агрегата нет. Оценить режим работы нельзя.';
      } else if (rows.any((row) => row.alert)) {
        diagnosticVerdict = 'Проверьте выделенные параметры.';
      } else {
        diagnosticVerdict = 'Показания получены. Активных тревог по агрегату нет.';
      }
      diagBar = const Color(0xFF2563EB);
      diagBg = isDark
          ? const Color(0xFF2563EB).withValues(alpha: 0.15)
          : const Color(0xFFEFF6FF);
      diagText = isDark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8);
    }

    return Container(
      key: const ValueKey('twin_object_params_card'),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: cardBorder),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.035),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _isOnline(latest) || (latest.source == 'simulator' && latest.isOnline)
                ? 'Текущие параметры' : 'Параметры агрегата',
            style: TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w800,
              color: onSurface,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 14),

          for (int i = 0; i < rows.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _LiveParamPillRow(
              label: rows[i].label,
              value: rows[i].value,
              alert: rows[i].alert,
              positive: rows[i].positive,
              isDark: isDark,
              onSurface: onSurface,
            ),
          ],

          const SizedBox(height: 18),
          Text(
            'Диагностика',
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w800,
              color: onSurface,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 10),
          _AccentCalloutTile(
            label: 'Результат контроля',
            value: diagnosticVerdict,
            barColor: diagBar,
            backgroundColor: diagBg,
            valueColor: diagText,
          ),

          if (matchedEvent?.recommendation != null &&
              matchedEvent!.recommendation!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.05)
                    : const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: cardBorder),
              ),
              child: Text(
                'Рекомендация: ${matchedEvent.recommendation}',
                style: TextStyle(
                  fontSize: 12.2,
                  fontWeight: FontWeight.w600,
                  color: onSurface.withValues(alpha: 0.82),
                  height: 1.32,
                ),
              ),
            ),
          ],

          if (matchedEvent != null && widget.onCreateOrOpenIncident != null) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 40,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: unit.isFault
                      ? const Color(0xFFDC2626)
                      : const Color(0xFF0D9488),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: () {
                  Navigator.of(context).pop();
                  widget.onCreateOrOpenIncident!(matchedEvent);
                },
                icon: Icon(
                  matchedEvent.linkedIncidentId != null
                      ? Icons.open_in_new_rounded
                      : Icons.add_alert_rounded,
                  size: 16,
                ),
                label: Text(
                  matchedEvent.linkedIncidentId != null
                      ? 'Открыть инцидент #${matchedEvent.linkedIncidentId}'
                      : 'Создать инцидент по аварии',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<({String label, String value, bool alert, bool positive})> _buildParameterRows(
    UnitTelemetryModel unit,
    BoilerTelemetryLatestModel latest,
    bool isDark, {
    bool isEffectiveFault = false,
  }) {
    final isFault = unit.isFault || isEffectiveFault;
    final training = latest.source == 'simulator';
    final source = training ? null : _sourceLabel(latest);
    final isOnline = training ? latest.isOnline : _isOnline(latest);
    final channelRow = (
      label: training ? 'Канал тренажёра'
          : source != null ? 'Источник данных' : 'Состояние канала данных',
      value: source ?? (isOnline ? 'Доступен' : 'Нет связи'),
      alert: source == null && !isOnline,
      positive: isOnline,
    );

    switch (unit.kind) {
      case 'boiler':
        final burnerLabel = switch (unit.flameOn) {
          true => 'Горит',
          false => isFault ? 'Погашена' : 'Выключена',
          null => '—',
        };
        final outletTemp = unit.outletTempC;
        return [
          (
            label: 'Нагрузка',
            value: unit.loadPct != null
                ? '${TelemetryFormat.numRu(unit.loadPct, decimals: 0)}%'
                : '—',
            alert: isFault,
            positive: false,
          ),
          (
            label: 'Мощность',
            value: unit.powerGcalH != null
                ? '${TelemetryFormat.numRu(unit.powerGcalH, decimals: 1)} Гкал/ч'
                : '—',
            alert: isFault,
            positive: false,
          ),
          (
            label: 'КПД',
            value: unit.efficiencyPct != null
                ? '${TelemetryFormat.numRu(unit.efficiencyPct, decimals: 1)}%'
                : '—',
            alert: isFault || (unit.efficiencyPct != null && unit.efficiencyPct! < 85),
            positive: !isFault && unit.efficiencyPct != null && unit.efficiencyPct! >= 88,
          ),
          (
            label: 'Горелка',
            value: burnerLabel,
            alert: isFault || (unit.isRunning && unit.flameOn == false),
            positive: unit.flameOn == true,
          ),
          (
            label: 'Температура на выходе',
            value: outletTemp != null ? '${TelemetryFormat.numRu(outletTemp)}°C' : '—',
            alert: isFault,
            positive: false,
          ),
          if (unit.flueGasTempC != null)
            (
              label: 'Дымовые газы',
              value: '${TelemetryFormat.numRu(unit.flueGasTempC)}°C',
              alert: unit.flueGasTempC! > 220,
              positive: false,
            ),
          if (unit.gasRampPressureKpa != null)
            (
              label: 'Давление газа на рампе',
              value: '${TelemetryFormat.numRu(unit.gasRampPressureKpa, decimals: 2)} кПа',
              alert: isFault,
              positive: false,
            ),
          channelRow,
        ];

      case 'network_pump':
      case 'makeup_pump':
        return [
          (
            label: 'Частота ПЧ',
            value: unit.vfdHz != null ? '${TelemetryFormat.numRu(unit.vfdHz)} Гц' : '—',
            alert: isFault,
            positive: unit.isRunning,
          ),
          (
            label: 'Подача',
            value: unit.flowM3H != null ? '${TelemetryFormat.numRu(unit.flowM3H)} м³/ч' : '—',
            alert: isFault,
            positive: false,
          ),
          (
            label: 'Мощность',
            value: unit.powerKw != null ? '${TelemetryFormat.numRu(unit.powerKw)} кВт' : '—',
            alert: isFault,
            positive: false,
          ),
          if (unit.headM != null)
            (
              label: 'Напор',
              value: '${TelemetryFormat.numRu(unit.headM)} м',
              alert: false,
              positive: false,
            ),
          if (unit.currentA != null)
            (
              label: 'Ток двигателя',
              value: '${TelemetryFormat.numRu(unit.currentA)} А',
              alert: false,
              positive: false,
            ),
          if (unit.vibrationMmS != null)
            (
              label: 'Вибрация',
              value: '${TelemetryFormat.numRu(unit.vibrationMmS, decimals: 2)} мм/с',
              alert: unit.vibrationMmS! > 4.5,
              positive: false,
            ),
          channelRow,
        ];

      case 'gas_unit':
        return [
          (
            label: 'Давление газа',
            value: unit.gasPressureKgf != null
                ? '${TelemetryFormat.numRu(unit.gasPressureKgf, decimals: 2)} кгс/см²'
                : '—',
            alert: isFault,
            positive: false,
          ),
          (
            label: 'Расход газа',
            value: unit.gasFlowM3H != null ? '${TelemetryFormat.numRu(unit.gasFlowM3H)} м³/ч' : '—',
            alert: false,
            positive: false,
          ),
          (
            label: 'Отсечной клапан ГРУ',
            value: TelemetryFormat.valveLabel(unit.valveOpen),
            alert: unit.valveOpen == false,
            positive: unit.valveOpen == true,
          ),
          (
            label: 'Датчик CH₄ / CO',
            value: (unit.ch4Alarm == true || unit.coAlarm == true)
                ? 'ТРЕВОГА'
                : (unit.ch4Alarm == false && unit.coAlarm == false ? 'Нет тревоги' : '—'),
            alert: unit.ch4Alarm == true || unit.coAlarm == true,
            positive: unit.ch4Alarm == false && unit.coAlarm == false,
          ),
          channelRow,
        ];

      case 'electrical_panel':
        final inputLabel = TelemetryFormat.inputLabel(unit.inputSource);
        return [
          (
            label: 'Источник ввода',
            value: inputLabel,
            alert: unit.inputSource == 'off',
            positive: unit.inputSource == 'main',
          ),
          (
            label: 'Напряжение сети',
            value: unit.voltageV != null ? '${TelemetryFormat.numRu(unit.voltageV, decimals: 0)} В' : '—',
            alert: isFault,
            positive: false,
          ),
          (
            label: 'Потребляемая мощность',
            value: unit.powerKw != null ? '${TelemetryFormat.numRu(unit.powerKw)} кВт' : '—',
            alert: false,
            positive: false,
          ),
          channelRow,
        ];

      default:
        return [
          (
            label: 'Состояние',
            value: unit.stateLabel,
            alert: isFault,
            positive: unit.isRunning,
          ),
          channelRow,
        ];
    }
  }
}

class _PassportPairRow extends StatelessWidget {
  final String leftLabel;
  final String leftValue;
  final String rightLabel;
  final String rightValue;
  final Color? rightValueColor;
  final Color dividerColor;
  final bool showDivider;

  const _PassportPairRow({
    required this.leftLabel,
    required this.leftValue,
    required this.rightLabel,
    required this.rightValue,
    this.rightValueColor,
    required this.dividerColor,
    this.showDivider = true,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    Widget cell(String label, String value, Color? valueColor) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: onSurface.withValues(alpha: 0.52),
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: valueColor ?? onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: cell(leftLabel, leftValue, null)),
              const SizedBox(width: 18),
              Expanded(child: cell(rightLabel, rightValue, rightValueColor)),
            ],
          ),
        ),
        if (showDivider) Divider(height: 1, color: dividerColor),
      ],
    );
  }
}

class _AccentCalloutTile extends StatelessWidget {
  final String label;
  final String value;
  final Color barColor;
  final Color backgroundColor;
  final Color valueColor;

  const _AccentCalloutTile({
    required this.label,
    required this.value,
    required this.barColor,
    required this.backgroundColor,
    required this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        decoration: BoxDecoration(
          color: backgroundColor,
          border: Border(
            left: BorderSide(color: barColor, width: 3.5),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                color: onSurface.withValues(alpha: 0.58),
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              value,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: valueColor,
                height: 1.25,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LiveParamPillRow extends StatelessWidget {
  final String label;
  final String value;
  final bool alert;
  final bool positive;
  final bool isDark;
  final Color onSurface;

  const _LiveParamPillRow({
    required this.label,
    required this.value,
    required this.alert,
    required this.positive,
    required this.isDark,
    required this.onSurface,
  });

  @override
  Widget build(BuildContext context) {
    final Color bg;
    final Color border;
    final Color valColor;
    if (alert) {
      bg = isDark
          ? const Color(0xFFDC2626).withValues(alpha: 0.16)
          : const Color(0xFFFEF2F2);
      border = isDark
          ? const Color(0xFFEF4444).withValues(alpha: 0.48)
          : const Color(0xFFFCA5A5);
      valColor = isDark ? const Color(0xFFFF8A80) : const Color(0xFFDC2626);
    } else {
      bg = isDark
          ? Colors.white.withValues(alpha: 0.055)
          : const Color(0xFFF4F7FA);
      border = isDark
          ? Colors.white.withValues(alpha: 0.08)
          : const Color(0xFFE8EEF4);
      valColor = positive
          ? (isDark ? const Color(0xFF34D399) : const Color(0xFF0F766E))
          : onSurface;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border, width: 1.0),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.2,
                fontWeight: FontWeight.w500,
                color: onSurface.withValues(alpha: 0.68),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            value,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
              color: valColor,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
