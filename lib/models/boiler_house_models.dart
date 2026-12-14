import 'package:json_annotation/json_annotation.dart';
import '../utils/api_json.dart';
import 'incident_models.dart';

part 'boiler_house_models.g.dart';

@JsonSerializable(fieldRename: FieldRename.snake)
class BoilerHouseResponse {
  final int id;
  final String address;
  final double latitude;
  final double longitude;
  final String? managementCompanyId;
  final Map<String, dynamic>? additionalData;
  final int? createdBy;
  final int? updatedBy;
  final String createdAt;
  final String? updatedAt;
  final String? siteNumber;
  final String? siteManager;
  final int? siteManagerId;
  @JsonKey(name: 'boiler_house_uuid', readValue: readApiIdentifier)
  final String? boilerHouseUUID;
  final int? incidentCount;
  final List<PhotoInfo>? photos;
  final int? totalBoilersCount;

  BoilerHouseResponse({
    required this.id,
    required this.address,
    required this.latitude,
    required this.longitude,
    this.managementCompanyId,
    this.additionalData,
    this.createdBy,
    this.updatedBy,
    required this.createdAt,
    this.updatedAt,
    this.siteNumber,
    this.siteManager,
    this.siteManagerId,
    this.boilerHouseUUID,
    this.incidentCount,
    this.photos,
    this.totalBoilersCount,
  });

  factory BoilerHouseResponse.fromJson(Map<String, dynamic> json) =>
      _$BoilerHouseResponseFromJson(json['management_company_id'] is num
          ? {...json, 'management_company_id': json['management_company_id'].toString()}
          : json);
  Map<String, dynamic> toJson() => _$BoilerHouseResponseToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class BoilerHouseCreate {
  final String address;
  final double latitude;
  final double longitude;
  final String? managementCompanyId;
  final Map<String, dynamic>? additionalData;
  final String? siteNumber;
  final String? siteManager;
  final int? siteManagerId;
  @JsonKey(name: 'boiler_house_uuid', readValue: readApiIdentifier)
  final String? boilerHouseUUID;
  final int? totalBoilersCount;

  BoilerHouseCreate({
    required this.address,
    required this.latitude,
    required this.longitude,
    this.managementCompanyId,
    this.additionalData,
    this.siteNumber,
    this.siteManager,
    this.siteManagerId,
    this.boilerHouseUUID,
    this.totalBoilersCount,
  });

  factory BoilerHouseCreate.fromJson(Map<String, dynamic> json) => _$BoilerHouseCreateFromJson(json);
  Map<String, dynamic> toJson() => _$BoilerHouseCreateToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class BoilerHouseUpdate {
  final String? address;
  final double? latitude;
  final double? longitude;
  final String? managementCompanyId;
  final Map<String, dynamic>? additionalData;
  final String? siteNumber;
  final String? siteManager;
  final int? siteManagerId;
  final int? totalBoilersCount;

  BoilerHouseUpdate({
    this.address,
    this.latitude,
    this.longitude,
    this.managementCompanyId,
    this.additionalData,
    this.siteNumber,
    this.siteManager,
    this.siteManagerId,
    this.totalBoilersCount,
  });

  factory BoilerHouseUpdate.fromJson(Map<String, dynamic> json) => _$BoilerHouseUpdateFromJson(json);
  Map<String, dynamic> toJson() {
    final data = _$BoilerHouseUpdateToJson(this);
    // Drift не хранит идентификатор УК у котельной. Не отвязываем УК при
    // сохранении её контура и не обнуляем число котлов из старого кэша.
    if (additionalData?['building_polygon'] != null) {
      if (managementCompanyId == null) data.remove('management_company_id');
      if (totalBoilersCount == null) data.remove('total_boilers_count');
    }
    return data;
  }
}
