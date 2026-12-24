// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'incident_models.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

NotificationConfig _$NotificationConfigFromJson(Map<String, dynamic> json) =>
    NotificationConfig(
      type: AudienceType.fromAny(json['type']),
      roleIds: (json['role_ids'] as List<dynamic>?)
          ?.map((e) => e as String)
          .toList(),
      userIds: (json['user_ids'] as List<dynamic>?)
          ?.map((e) => (e as num).toInt())
          .toList(),
    );

Map<String, dynamic> _$NotificationConfigToJson(NotificationConfig instance) =>
    <String, dynamic>{
      'type': _$AudienceTypeEnumMap[instance.type]!,
      'role_ids': instance.roleIds,
      'user_ids': instance.userIds,
    };

const _$AudienceTypeEnumMap = {
  AudienceType.broadcast: 'broadcast',
  AudienceType.roleBased: 'role_based',
  AudienceType.userBased: 'user_based',
};

SavedLocationInfo _$SavedLocationInfoFromJson(Map<String, dynamic> json) =>
    SavedLocationInfo(
      id: SavedLocationInfo._idFromJson(json['id']),
      name: json['name'] as String,
      latitude: (json['latitude'] as num).toDouble(),
      longitude: (json['longitude'] as num).toDouble(),
      floors: (json['floors'] as num?)?.toInt(),
      rooms: (json['rooms'] as num?)?.toInt(),
      totalArea: (json['total_area'] as num?)?.toDouble(),
      residentsCount: (json['residents_count'] as num?)?.toInt(),
      yearBuilt: (json['year_built'] as num?)?.toInt(),
    );

Map<String, dynamic> _$SavedLocationInfoToJson(SavedLocationInfo instance) =>
    <String, dynamic>{
      'id': instance.id,
      'name': instance.name,
      'latitude': instance.latitude,
      'longitude': instance.longitude,
      'floors': instance.floors,
      'rooms': instance.rooms,
      'total_area': instance.totalArea,
      'residents_count': instance.residentsCount,
      'year_built': instance.yearBuilt,
    };

AffectedHouseDetail _$AffectedHouseDetailFromJson(Map<String, dynamic> json) =>
    AffectedHouseDetail(
      savedLocationId: (json['saved_location_id'] as num).toInt(),
      area: (json['area'] as num?)?.toDouble(),
      status: json['status'] as String?,
      residentsCount: (json['residents_count'] as num?)?.toInt(),
      notes: json['notes'] as String?,
      savedLocation: json['saved_location'] == null
          ? null
          : SavedLocationInfo.fromJson(
              json['saved_location'] as Map<String, dynamic>,
            ),
    );

Map<String, dynamic> _$AffectedHouseDetailToJson(
  AffectedHouseDetail instance,
) => <String, dynamic>{
  'saved_location_id': instance.savedLocationId,
  'area': instance.area,
  'status': instance.status,
  'residents_count': instance.residentsCount,
  'notes': instance.notes,
  'saved_location': instance.savedLocation,
};

BoilerHouseSummary _$BoilerHouseSummaryFromJson(Map<String, dynamic> json) =>
    BoilerHouseSummary(
      id: (json['id'] as num).toInt(),
      address: json['address'] as String,
      latitude: (json['latitude'] as num).toDouble(),
      longitude: (json['longitude'] as num).toDouble(),
      activeIncidentsCount: (json['active_incidents_count'] as num).toInt(),
      hasActiveIncidents: (json['has_active_incidents'] as num).toInt(),
      siteNumber: json['site_number'] as String?,
      siteManager: json['site_manager'] as String?,
      totalBoilersCount: (json['total_boilers_count'] as num?)?.toInt(),
      boilerHouseColorStatus: json['boiler_house_color_status'] as String?,
    );

Map<String, dynamic> _$BoilerHouseSummaryToJson(BoilerHouseSummary instance) =>
    <String, dynamic>{
      'id': instance.id,
      'address': instance.address,
      'latitude': instance.latitude,
      'longitude': instance.longitude,
      'active_incidents_count': instance.activeIncidentsCount,
      'has_active_incidents': instance.hasActiveIncidents,
      'site_number': instance.siteNumber,
      'site_manager': instance.siteManager,
      'total_boilers_count': instance.totalBoilersCount,
      'boiler_house_color_status': instance.boilerHouseColorStatus,
    };

IncidentResponse _$IncidentResponseFromJson(
  Map<String, dynamic> json,
) => IncidentResponse(
  id: (json['id'] as num).toInt(),
  boilerHouseId: (json['boiler_house_id'] as num?)?.toInt(),
  title: json['title'] as String?,
  description: json['description'] as String?,
  status: IncidentStatus.fromAny(json['status']),
  severity: json['severity'] as String?,
  resourceHotWaterStopped: (json['resource_hot_water_stopped'] as num?)
      ?.toInt(),
  resourceHeatingStopped: (json['resource_heating_stopped'] as num?)?.toInt(),
  reportedBy: (json['reported_by'] as num?)?.toInt(),
  assignedTo: (json['assigned_to'] as num?)?.toInt(),
  createdAt: json['created_at'] as String?,
  updatedAt: json['updated_at'] as String?,
  resolvedAt: json['resolved_at'] as String?,
  startedAt: json['started_at'] as String?,
  finishedAt: json['finished_at'] as String?,
  isScheduled: json['is_scheduled'] as bool? ?? false,
  localUUID: json['local_uuid'] as String?,
  localPendingAck: json['local_pending_ack'] as bool?,
  affectedHouseIds: (json['affected_house_ids'] as List<dynamic>?)
      ?.map((e) => (e as num).toInt())
      .toList(),
  affectedHouseDetails: (json['affected_house_details'] as List<dynamic>?)
      ?.map((e) => AffectedHouseDetail.fromJson(e as Map<String, dynamic>))
      .toList(),
  boilerHouse: json['boiler_house'] == null
      ? null
      : BoilerHouseSummary.fromJson(
          json['boiler_house'] as Map<String, dynamic>,
        ),
  photos: (json['photos'] as List<dynamic>?)
      ?.map((e) => PhotoInfo.fromJson(e as Map<String, dynamic>))
      .toList(),
  notificationConfig: json['notification_config'] == null
      ? null
      : NotificationConfig.fromJson(
          json['notification_config'] as Map<String, dynamic>,
        ),
  inactiveBoilerNumbers: (json['inactive_boiler_numbers'] as List<dynamic>?)
      ?.map((e) => (e as num).toInt())
      .toList(),
  supplyFullyStopped: json['supply_fully_stopped'] as bool?,
  colorStatus: json['color_status'] as String?,
  autoResolveOnFinish: json['auto_resolve_on_finish'] as bool? ?? false,
  lastComment: json['last_comment'] == null
      ? null
      : IncidentComment.fromJson(json['last_comment'] as Map<String, dynamic>),
  gisAppealGuid: json['gis_appeal_guid'] as String?,
  gisAppealNumber: json['gis_appeal_number'] as String?,
  gisAppealDate: json['gis_appeal_date'] as String?,
  gisThemeCode: json['gis_theme_code'] as String?,
  gisThemeName: json['gis_theme_name'] as String?,
  gisAddress: json['gis_address'] as String?,
  gisPremisesNumber: json['gis_premises_number'] as String?,
  gisApplicantLastName: json['gis_applicant_last_name'] as String?,
  gisApplicantFirstName: json['gis_applicant_first_name'] as String?,
  gisApplicantMiddleName: json['gis_applicant_middle_name'] as String?,
  gisApplicantOrg: json['gis_applicant_org'] as String?,
  gisApplicantEmail: json['gis_applicant_email'] as String?,
  gisApplicantPhone: json['gis_applicant_phone'] as String?,
  gisAppealStatus: json['gis_appeal_status'] as String?,
  gisText: json['gis_text'] as String?,
  gisTopic: json['gis_topic'] as String?,
  gisSummary: json['gis_summary'] as String?,
  gisBriefSource: json['gis_brief_source'] as String?,
  gisDueDate: json['gis_due_date'] as String?,
  gisAnswerNotRequired: json['gis_answer_not_required'] as bool? ?? false,
  gisCollective: json['gis_collective'] as String?,
  gisAnswerText: json['gis_answer_text'] as String?,
  gisAnswerExecutorGuid: json['gis_answer_executor_guid'] as String?,
  gisAnswerExecutorName: json['gis_answer_executor_name'] as String?,
  gisAnswerMarkDone: json['gis_answer_mark_done'] as bool?,
  gisAnswerAutoSend: json['gis_answer_auto_send'] as bool?,
  gisAnswerAt: json['gis_answer_at'] as String?,
  accountId: (json['account_id'] as num?)?.toInt(),
  gisAnswerPretrialEnabled:
      json['gis_answer_pretrial_enabled'] as bool? ?? false,
  gisAnswerPretrialAttachmentId:
      (json['gis_answer_pretrial_attachment_id'] as num?)?.toInt(),
  gisAnswerPretrialDebtNoticeId:
      (json['gis_answer_pretrial_debt_notice_id'] as num?)?.toInt(),
  gisAnswerPretrialDeadline: json['gis_answer_pretrial_deadline'] as String?,
  gisAnswerPretrialAmount: asDoubleOrNull(json['gis_answer_pretrial_amount']),
  gisAnswerPretrialText: json['gis_answer_pretrial_text'] as String?,
  gisAnswerPretrialGeneratedAt:
      json['gis_answer_pretrial_generated_at'] as String?,
  gisAnswerFullText: json['gis_answer_full_text'] as String?,
  gisAnswerPretrialIncludeBreakdown:
      json['gis_answer_pretrial_include_breakdown'] as bool? ?? true,
  gisAnswerPretrialPeriodDate:
      json['gis_answer_pretrial_period_date'] as String?,
  gisAnswerPretrialPdfSha256: json['gis_answer_pretrial_pdf_sha256'] as String?,
  gisAnswerPretrialStatus: json['gis_answer_pretrial_status'] as String?,
  pipeSegmentId: (json['pipe_segment_id'] as num?)?.toInt(),
  networkNodeId: (json['network_node_id'] as num?)?.toInt(),
  defectLatitude: (json['defect_latitude'] as num?)?.toDouble(),
  defectLongitude: (json['defect_longitude'] as num?)?.toDouble(),
  isTemporaryRepair: json['is_temporary_repair'] as bool? ?? false,
  temporaryRepairType: json['temporary_repair_type'] as String?,
  temporaryRepairResolvedAt: json['temporary_repair_resolved_at'] as String?,
  equipmentUnitId: (json['equipment_unit_id'] as num?)?.toInt(),
  boilerStopped: json['boiler_stopped'] as bool? ?? false,
  powerLossPercent: (json['power_loss_percent'] as num?)?.toDouble(),
  powerLossMw: (json['power_loss_mw'] as num?)?.toDouble(),
  powerLossGcalH: (json['power_loss_gcal_h'] as num?)?.toDouble(),
  boilerOperatingMode: json['boiler_operating_mode'] as String?,
  rootCauseSummary: json['root_cause_summary'] as String?,
  equipmentUnit: json['equipment_unit'] == null
      ? null
      : EquipmentUnitBrief.fromJson(
          json['equipment_unit'] as Map<String, dynamic>,
        ),
  equipmentUnitImpacts:
      (json['equipment_unit_impacts'] as List<dynamic>?)
          ?.map(
            (e) =>
                IncidentEquipmentUnitImpact.fromJson(e as Map<String, dynamic>),
          )
          .toList() ??
      [],
  equipmentDefects:
      (json['equipment_defects'] as List<dynamic>?)
          ?.map(
            (e) => IncidentEquipmentDefectModel.fromJson(
              e as Map<String, dynamic>,
            ),
          )
          .toList() ??
      [],
);

Map<String, dynamic> _$IncidentResponseToJson(
  IncidentResponse instance,
) => <String, dynamic>{
  'id': instance.id,
  'boiler_house_id': instance.boilerHouseId,
  'title': instance.title,
  'description': instance.description,
  'status': _$IncidentStatusEnumMap[instance.status],
  'severity': instance.severity,
  'resource_hot_water_stopped': instance.resourceHotWaterStopped,
  'resource_heating_stopped': instance.resourceHeatingStopped,
  'reported_by': instance.reportedBy,
  'assigned_to': instance.assignedTo,
  'created_at': instance.createdAt,
  'updated_at': instance.updatedAt,
  'resolved_at': instance.resolvedAt,
  'started_at': instance.startedAt,
  'finished_at': instance.finishedAt,
  'is_scheduled': instance.isScheduled,
  'local_uuid': instance.localUUID,
  'local_pending_ack': instance.localPendingAck,
  'affected_house_ids': instance.affectedHouseIds,
  'affected_house_details': instance.affectedHouseDetails,
  'boiler_house': instance.boilerHouse,
  'photos': instance.photos,
  'notification_config': instance.notificationConfig,
  'inactive_boiler_numbers': instance.inactiveBoilerNumbers,
  'supply_fully_stopped': instance.supplyFullyStopped,
  'color_status': instance.colorStatus,
  'auto_resolve_on_finish': instance.autoResolveOnFinish,
  'last_comment': instance.lastComment,
  'gis_appeal_guid': instance.gisAppealGuid,
  'gis_appeal_number': instance.gisAppealNumber,
  'gis_appeal_date': instance.gisAppealDate,
  'gis_theme_code': instance.gisThemeCode,
  'gis_theme_name': instance.gisThemeName,
  'gis_address': instance.gisAddress,
  'gis_premises_number': instance.gisPremisesNumber,
  'gis_applicant_last_name': instance.gisApplicantLastName,
  'gis_applicant_first_name': instance.gisApplicantFirstName,
  'gis_applicant_middle_name': instance.gisApplicantMiddleName,
  'gis_applicant_org': instance.gisApplicantOrg,
  'gis_applicant_email': instance.gisApplicantEmail,
  'gis_applicant_phone': instance.gisApplicantPhone,
  'gis_appeal_status': instance.gisAppealStatus,
  'gis_text': instance.gisText,
  'gis_topic': instance.gisTopic,
  'gis_summary': instance.gisSummary,
  'gis_brief_source': instance.gisBriefSource,
  'gis_due_date': instance.gisDueDate,
  'gis_answer_not_required': instance.gisAnswerNotRequired,
  'gis_collective': instance.gisCollective,
  'gis_answer_text': instance.gisAnswerText,
  'gis_answer_executor_guid': instance.gisAnswerExecutorGuid,
  'gis_answer_executor_name': instance.gisAnswerExecutorName,
  'gis_answer_mark_done': instance.gisAnswerMarkDone,
  'gis_answer_auto_send': instance.gisAnswerAutoSend,
  'gis_answer_at': instance.gisAnswerAt,
  'account_id': instance.accountId,
  'gis_answer_pretrial_enabled': instance.gisAnswerPretrialEnabled,
  'gis_answer_pretrial_attachment_id': instance.gisAnswerPretrialAttachmentId,
  'gis_answer_pretrial_debt_notice_id': instance.gisAnswerPretrialDebtNoticeId,
  'gis_answer_pretrial_deadline': instance.gisAnswerPretrialDeadline,
  'gis_answer_pretrial_amount': instance.gisAnswerPretrialAmount,
  'gis_answer_pretrial_text': instance.gisAnswerPretrialText,
  'gis_answer_pretrial_generated_at': instance.gisAnswerPretrialGeneratedAt,
  'gis_answer_full_text': instance.gisAnswerFullText,
  'gis_answer_pretrial_include_breakdown':
      instance.gisAnswerPretrialIncludeBreakdown,
  'gis_answer_pretrial_period_date': instance.gisAnswerPretrialPeriodDate,
  'gis_answer_pretrial_pdf_sha256': instance.gisAnswerPretrialPdfSha256,
  'gis_answer_pretrial_status': instance.gisAnswerPretrialStatus,
  'pipe_segment_id': instance.pipeSegmentId,
  'network_node_id': instance.networkNodeId,
  'defect_latitude': instance.defectLatitude,
  'defect_longitude': instance.defectLongitude,
  'is_temporary_repair': instance.isTemporaryRepair,
  'temporary_repair_type': instance.temporaryRepairType,
  'temporary_repair_resolved_at': instance.temporaryRepairResolvedAt,
  'equipment_unit_id': instance.equipmentUnitId,
  'boiler_stopped': instance.boilerStopped,
  'power_loss_percent': instance.powerLossPercent,
  'power_loss_mw': instance.powerLossMw,
  'power_loss_gcal_h': instance.powerLossGcalH,
  'boiler_operating_mode': instance.boilerOperatingMode,
  'root_cause_summary': instance.rootCauseSummary,
  'equipment_unit': instance.equipmentUnit,
  'equipment_unit_impacts': instance.equipmentUnitImpacts,
  'equipment_defects': instance.equipmentDefects,
};

const _$IncidentStatusEnumMap = {
  IncidentStatus.open: 'open',
  IncidentStatus.inProgress: 'in_progress',
  IncidentStatus.resolved: 'resolved',
  IncidentStatus.closed: 'closed',
};

PhotoInfo _$PhotoInfoFromJson(Map<String, dynamic> json) => PhotoInfo(
  id: (json['id'] as num).toInt(),
  url: json['url'] as String,
  thumbnailUrl: json['thumbnail_url'] as String?,
  createdAt: json['created_at'] as String?,
);

Map<String, dynamic> _$PhotoInfoToJson(PhotoInfo instance) => <String, dynamic>{
  'id': instance.id,
  'url': instance.url,
  'thumbnail_url': instance.thumbnailUrl,
  'created_at': instance.createdAt,
};

AffectedHouseCreate _$AffectedHouseCreateFromJson(Map<String, dynamic> json) =>
    AffectedHouseCreate(
      savedLocationId: (json['saved_location_id'] as num).toInt(),
      area: (json['area'] as num?)?.toDouble(),
      status: json['status'] as String?,
      residentsCount: (json['residents_count'] as num?)?.toInt(),
      notes: json['notes'] as String?,
    );

Map<String, dynamic> _$AffectedHouseCreateToJson(
  AffectedHouseCreate instance,
) => <String, dynamic>{
  'saved_location_id': instance.savedLocationId,
  'area': instance.area,
  'status': instance.status,
  'residents_count': instance.residentsCount,
  'notes': instance.notes,
};

IncidentCreate _$IncidentCreateFromJson(
  Map<String, dynamic> json,
) => IncidentCreate(
  boilerHouseId: (json['boiler_house_id'] as num?)?.toInt(),
  title: json['title'] as String,
  description: json['description'] as String?,
  status: $enumDecodeNullable(_$IncidentStatusEnumMap, json['status']),
  severity: json['severity'] as String?,
  resourceHotWaterStopped: (json['resource_hot_water_stopped'] as num?)
      ?.toInt(),
  resourceHeatingStopped: (json['resource_heating_stopped'] as num?)?.toInt(),
  assignedTo: (json['assigned_to'] as num?)?.toInt(),
  affectedHouseIds: (json['affected_house_ids'] as List<dynamic>?)
      ?.map((e) => (e as num).toInt())
      .toList(),
  affectedHouseDetails: (json['affected_house_details'] as List<dynamic>?)
      ?.map((e) => AffectedHouseCreate.fromJson(e as Map<String, dynamic>))
      .toList(),
  notificationConfig: json['notification_config'] == null
      ? null
      : NotificationConfig.fromJson(
          json['notification_config'] as Map<String, dynamic>,
        ),
  createdAt: json['created_at'] as String?,
  inactiveBoilerNumbers: (json['inactive_boiler_numbers'] as List<dynamic>?)
      ?.map((e) => (e as num).toInt())
      .toList(),
  supplyFullyStopped: json['supply_fully_stopped'] as bool?,
  startedAt: json['started_at'] as String?,
  finishedAt: json['finished_at'] as String?,
  autoResolveOnFinish: json['auto_resolve_on_finish'] as bool?,
  pipeSegmentId: (json['pipe_segment_id'] as num?)?.toInt(),
  networkNodeId: (json['network_node_id'] as num?)?.toInt(),
  pipeSegmentLocalUuid: json['pipe_segment_local_uuid'] as String?,
  networkNodeLocalUuid: json['network_node_local_uuid'] as String?,
  defectLatitude: (json['defect_latitude'] as num?)?.toDouble(),
  defectLongitude: (json['defect_longitude'] as num?)?.toDouble(),
  isTemporaryRepair: json['is_temporary_repair'] as bool?,
  temporaryRepairType: json['temporary_repair_type'] as String?,
  temporaryRepairResolvedAt: json['temporary_repair_resolved_at'] as String?,
  equipmentUnitId: (json['equipment_unit_id'] as num?)?.toInt(),
  equipmentUnitLocalUuid: json['equipment_unit_local_uuid'] as String?,
  boilerStopped: json['boiler_stopped'] as bool?,
  powerLossPercent: (json['power_loss_percent'] as num?)?.toDouble(),
  powerLossMw: (json['power_loss_mw'] as num?)?.toDouble(),
  powerLossGcalH: (json['power_loss_gcal_h'] as num?)?.toDouble(),
  boilerOperatingMode: json['boiler_operating_mode'] as String?,
  rootCauseSummary: json['root_cause_summary'] as String?,
  equipmentUnitImpacts: (json['equipment_unit_impacts'] as List<dynamic>?)
      ?.map(
        (e) => IncidentEquipmentUnitImpact.fromJson(e as Map<String, dynamic>),
      )
      .toList(),
  equipmentDefects: (json['equipment_defects'] as List<dynamic>?)
      ?.map(
        (e) => IncidentEquipmentDefectDraft.fromJson(e as Map<String, dynamic>),
      )
      .toList(),
);

Map<String, dynamic> _$IncidentCreateToJson(IncidentCreate instance) =>
    <String, dynamic>{
      'boiler_house_id': instance.boilerHouseId,
      'title': instance.title,
      'description': instance.description,
      'status': _$IncidentStatusEnumMap[instance.status],
      'severity': instance.severity,
      'resource_hot_water_stopped': instance.resourceHotWaterStopped,
      'resource_heating_stopped': instance.resourceHeatingStopped,
      'assigned_to': instance.assignedTo,
      'affected_house_ids': instance.affectedHouseIds,
      'affected_house_details': instance.affectedHouseDetails,
      'notification_config': instance.notificationConfig,
      'created_at': instance.createdAt,
      'inactive_boiler_numbers': instance.inactiveBoilerNumbers,
      'supply_fully_stopped': instance.supplyFullyStopped,
      'started_at': instance.startedAt,
      'finished_at': instance.finishedAt,
      'auto_resolve_on_finish': instance.autoResolveOnFinish,
      'pipe_segment_id': instance.pipeSegmentId,
      'network_node_id': instance.networkNodeId,
      'pipe_segment_local_uuid': instance.pipeSegmentLocalUuid,
      'network_node_local_uuid': instance.networkNodeLocalUuid,
      'defect_latitude': instance.defectLatitude,
      'defect_longitude': instance.defectLongitude,
      'is_temporary_repair': instance.isTemporaryRepair,
      'temporary_repair_type': instance.temporaryRepairType,
      'temporary_repair_resolved_at': instance.temporaryRepairResolvedAt,
      'equipment_unit_id': instance.equipmentUnitId,
      'equipment_unit_local_uuid': instance.equipmentUnitLocalUuid,
      'boiler_stopped': instance.boilerStopped,
      'power_loss_percent': instance.powerLossPercent,
      'power_loss_mw': instance.powerLossMw,
      'power_loss_gcal_h': instance.powerLossGcalH,
      'boiler_operating_mode': instance.boilerOperatingMode,
      'root_cause_summary': instance.rootCauseSummary,
      'equipment_unit_impacts': instance.equipmentUnitImpacts,
      'equipment_defects': instance.equipmentDefects,
    };

IncidentUpdate _$IncidentUpdateFromJson(
  Map<String, dynamic> json,
) => IncidentUpdate(
  id: (json['id'] as num?)?.toInt(),
  boilerHouseId: (json['boiler_house_id'] as num?)?.toInt(),
  accountId: (json['account_id'] as num?)?.toInt(),
  gisAnswerPretrialEnabled: json['gis_answer_pretrial_enabled'] as bool?,
  gisAnswerPretrialDeadline: json['gis_answer_pretrial_deadline'] as String?,
  gisAnswerPretrialIncludeBreakdown:
      json['gis_answer_pretrial_include_breakdown'] as bool?,
  gisAnswerPretrialRegenerate: json['gis_answer_pretrial_regenerate'] as bool?,
  gisAnswerPretrialConfirmRecipient:
      json['gis_answer_pretrial_confirm_recipient'] as bool?,
  gisAnswerPretrialExpectedTextSha256:
      json['gis_answer_pretrial_expected_text_sha256'] as String?,
  title: json['title'] as String?,
  description: json['description'] as String?,
  status: $enumDecodeNullable(_$IncidentStatusEnumMap, json['status']),
  severity: json['severity'] as String?,
  resourceHotWaterStopped: (json['resource_hot_water_stopped'] as num?)
      ?.toInt(),
  resourceHeatingStopped: (json['resource_heating_stopped'] as num?)?.toInt(),
  assignedTo: (json['assigned_to'] as num?)?.toInt(),
  affectedHouseIds: (json['affected_house_ids'] as List<dynamic>?)
      ?.map((e) => (e as num).toInt())
      .toList(),
  affectedHouseDetails: (json['affected_house_details'] as List<dynamic>?)
      ?.map((e) => AffectedHouseCreate.fromJson(e as Map<String, dynamic>))
      .toList(),
  notificationConfig: json['notification_config'] == null
      ? null
      : NotificationConfig.fromJson(
          json['notification_config'] as Map<String, dynamic>,
        ),
  createdAt: json['created_at'] as String?,
  resolvedAt: json['resolved_at'] as String?,
  inactiveBoilerNumbers: (json['inactive_boiler_numbers'] as List<dynamic>?)
      ?.map((e) => (e as num).toInt())
      .toList(),
  supplyFullyStopped: json['supply_fully_stopped'] as bool?,
  startedAt: json['started_at'] as String?,
  finishedAt: json['finished_at'] as String?,
  autoResolveOnFinish: json['auto_resolve_on_finish'] as bool?,
  gisAnswerText: json['gis_answer_text'] as String?,
  gisAnswerExecutorGuid: json['gis_answer_executor_guid'] as String?,
  gisAnswerExecutorName: json['gis_answer_executor_name'] as String?,
  gisAnswerMarkDone: json['gis_answer_mark_done'] as bool?,
  gisAnswerAutoSend: json['gis_answer_auto_send'] as bool?,
  gisAnswerDraftOnly: json['gis_answer_draft_only'] as bool?,
  pipeSegmentId: (json['pipe_segment_id'] as num?)?.toInt(),
  networkNodeId: (json['network_node_id'] as num?)?.toInt(),
  pipeSegmentLocalUuid: json['pipe_segment_local_uuid'] as String?,
  networkNodeLocalUuid: json['network_node_local_uuid'] as String?,
  defectLatitude: (json['defect_latitude'] as num?)?.toDouble(),
  defectLongitude: (json['defect_longitude'] as num?)?.toDouble(),
  isTemporaryRepair: json['is_temporary_repair'] as bool?,
  temporaryRepairType: json['temporary_repair_type'] as String?,
  temporaryRepairResolvedAt: json['temporary_repair_resolved_at'] as String?,
  equipmentUnitId: (json['equipment_unit_id'] as num?)?.toInt(),
  equipmentUnitLocalUuid: json['equipment_unit_local_uuid'] as String?,
  boilerStopped: json['boiler_stopped'] as bool?,
  powerLossPercent: (json['power_loss_percent'] as num?)?.toDouble(),
  powerLossMw: (json['power_loss_mw'] as num?)?.toDouble(),
  powerLossGcalH: (json['power_loss_gcal_h'] as num?)?.toDouble(),
  boilerOperatingMode: json['boiler_operating_mode'] as String?,
  rootCauseSummary: json['root_cause_summary'] as String?,
  equipmentUnitImpacts: (json['equipment_unit_impacts'] as List<dynamic>?)
      ?.map(
        (e) => IncidentEquipmentUnitImpact.fromJson(e as Map<String, dynamic>),
      )
      .toList(),
  equipmentDefects: (json['equipment_defects'] as List<dynamic>?)
      ?.map(
        (e) => IncidentEquipmentDefectDraft.fromJson(e as Map<String, dynamic>),
      )
      .toList(),
);

Map<String, dynamic> _$IncidentUpdateToJson(IncidentUpdate instance) =>
    <String, dynamic>{
      'id': ?instance.id,
      'boiler_house_id': ?instance.boilerHouseId,
      'title': ?instance.title,
      'description': ?instance.description,
      'status': ?_$IncidentStatusEnumMap[instance.status],
      'severity': ?instance.severity,
      'resource_hot_water_stopped': ?instance.resourceHotWaterStopped,
      'resource_heating_stopped': ?instance.resourceHeatingStopped,
      'assigned_to': ?instance.assignedTo,
      'affected_house_ids': ?instance.affectedHouseIds,
      'affected_house_details': ?instance.affectedHouseDetails,
      'notification_config': ?instance.notificationConfig,
      'created_at': ?instance.createdAt,
      'resolved_at': ?instance.resolvedAt,
      'inactive_boiler_numbers': ?instance.inactiveBoilerNumbers,
      'supply_fully_stopped': ?instance.supplyFullyStopped,
      'started_at': ?instance.startedAt,
      'finished_at': ?instance.finishedAt,
      'auto_resolve_on_finish': ?instance.autoResolveOnFinish,
      'account_id': ?instance.accountId,
      'gis_answer_pretrial_enabled': ?instance.gisAnswerPretrialEnabled,
      'gis_answer_pretrial_deadline': ?instance.gisAnswerPretrialDeadline,
      'gis_answer_pretrial_include_breakdown':
          ?instance.gisAnswerPretrialIncludeBreakdown,
      'gis_answer_pretrial_regenerate': ?instance.gisAnswerPretrialRegenerate,
      'gis_answer_pretrial_confirm_recipient':
          ?instance.gisAnswerPretrialConfirmRecipient,
      'gis_answer_pretrial_expected_text_sha256':
          ?instance.gisAnswerPretrialExpectedTextSha256,
      'gis_answer_text': ?instance.gisAnswerText,
      'gis_answer_executor_guid': ?instance.gisAnswerExecutorGuid,
      'gis_answer_executor_name': ?instance.gisAnswerExecutorName,
      'gis_answer_mark_done': ?instance.gisAnswerMarkDone,
      'gis_answer_auto_send': ?instance.gisAnswerAutoSend,
      'gis_answer_draft_only': ?instance.gisAnswerDraftOnly,
      'pipe_segment_id': ?instance.pipeSegmentId,
      'network_node_id': ?instance.networkNodeId,
      'pipe_segment_local_uuid': ?instance.pipeSegmentLocalUuid,
      'network_node_local_uuid': ?instance.networkNodeLocalUuid,
      'defect_latitude': ?instance.defectLatitude,
      'defect_longitude': ?instance.defectLongitude,
      'is_temporary_repair': ?instance.isTemporaryRepair,
      'temporary_repair_type': ?instance.temporaryRepairType,
      'temporary_repair_resolved_at': ?instance.temporaryRepairResolvedAt,
      'equipment_unit_id': ?instance.equipmentUnitId,
      'equipment_unit_local_uuid': ?instance.equipmentUnitLocalUuid,
      'boiler_stopped': ?instance.boilerStopped,
      'power_loss_percent': ?instance.powerLossPercent,
      'power_loss_mw': ?instance.powerLossMw,
      'power_loss_gcal_h': ?instance.powerLossGcalH,
      'boiler_operating_mode': ?instance.boilerOperatingMode,
      'root_cause_summary': ?instance.rootCauseSummary,
      'equipment_unit_impacts': ?instance.equipmentUnitImpacts,
      'equipment_defects': ?instance.equipmentDefects,
    };

IncidentCommentAuthor _$IncidentCommentAuthorFromJson(
  Map<String, dynamic> json,
) => IncidentCommentAuthor(
  id: (json['id'] as num).toInt(),
  fullName: json['full_name'] as String?,
  firstName: json['first_name'] as String?,
  lastName: json['last_name'] as String?,
  middleName: json['middle_name'] as String?,
  avatarUrl: json['avatar_url'] as String?,
);

Map<String, dynamic> _$IncidentCommentAuthorToJson(
  IncidentCommentAuthor instance,
) => <String, dynamic>{
  'id': instance.id,
  'full_name': instance.fullName,
  'first_name': instance.firstName,
  'last_name': instance.lastName,
  'middle_name': instance.middleName,
  'avatar_url': instance.avatarUrl,
};

IncidentComment _$IncidentCommentFromJson(Map<String, dynamic> json) =>
    IncidentComment(
      id: (json['id'] as num).toInt(),
      incidentId: (json['incident_id'] as num).toInt(),
      text: json['text'] as String,
      createdAt: json['created_at'] as String,
      updatedAt: json['updated_at'] as String?,
      userId: (json['user_id'] as num?)?.toInt(),
      author: json['author'] == null
          ? null
          : IncidentCommentAuthor.fromJson(
              json['author'] as Map<String, dynamic>,
            ),
      residentAuthor: json['resident_author'] == null
          ? null
          : IncidentCommentAuthor.fromJson(
              json['resident_author'] as Map<String, dynamic>,
            ),
      residentId: (json['resident_id'] as num?)?.toInt(),
      senderName: json['sender_name'] as String?,
      isSystemMessage: json['is_system_message'] as bool? ?? false,
      clientMessageId: json['client_message_id'] as String?,
      attachmentUrl: json['attachment_url'] as String?,
      attachmentName: json['attachment_name'] as String?,
      attachmentSize: (json['attachment_size'] as num?)?.toInt(),
      attachmentContentType: json['attachment_content_type'] as String?,
    );

Map<String, dynamic> _$IncidentCommentToJson(IncidentComment instance) =>
    <String, dynamic>{
      'id': instance.id,
      'incident_id': instance.incidentId,
      'text': instance.text,
      'created_at': instance.createdAt,
      'updated_at': instance.updatedAt,
      'user_id': instance.userId,
      'author': instance.author,
      'resident_author': instance.residentAuthor,
      'resident_id': instance.residentId,
      'sender_name': instance.senderName,
      'is_system_message': instance.isSystemMessage,
      'client_message_id': instance.clientMessageId,
      'attachment_url': instance.attachmentUrl,
      'attachment_name': instance.attachmentName,
      'attachment_size': instance.attachmentSize,
      'attachment_content_type': instance.attachmentContentType,
    };
