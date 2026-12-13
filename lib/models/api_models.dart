import 'package:json_annotation/json_annotation.dart';
import 'user_role.dart';

part 'api_models.g.dart';

@JsonSerializable()
class APIUserResponse {
  final int id;
  final String username;
  final String email;
  @JsonKey(name: 'full_name')
  final String? fullName;
  @JsonKey(name: 'first_name')
  final String? firstName;
  @JsonKey(name: 'last_name')
  final String? lastName;
  @JsonKey(name: 'middle_name')
  final String? middleName;
  final String? position;
  @JsonKey(name: 'phone_number')
  final String? phoneNumber;
  @JsonKey(fromJson: UserRole.fromJson, toJson: _roleToJson)
  final UserRole role;
  @JsonKey(name: 'is_active')
  final bool isActive;
  @JsonKey(name: 'is_blocked')
  final bool? isBlocked;
  @JsonKey(name: 'is_deleted')
  final bool? isDeleted;
  @JsonKey(name: 'created_at')
  final String createdAt;
  @JsonKey(name: 'updated_at')
  final String? updatedAt;
  @JsonKey(name: 'last_login_at')
  final String? lastLoginAt;
  @JsonKey(name: 'is_online')
  final bool? isOnline;
  @JsonKey(name: 'last_latitude')
  final double? lastLatitude;
  @JsonKey(name: 'last_longitude')
  final double? lastLongitude;
  final String? notes;
  @JsonKey(name: 'can_edit_offline')
  final bool canEditOffline;
  @JsonKey(name: 'avatar_url')
  final String? avatarUrl;
  @JsonKey(name: 'organization_id')
  final int? organizationId;
  @JsonKey(name: 'organization_name')
  final String? organizationName;
  @JsonKey(name: 'organization_function')
  final String? organizationFunction;

  APIUserResponse({
    required this.id,
    required this.username,
    required this.email,
    this.fullName,
    this.firstName,
    this.lastName,
    this.middleName,
    this.position,
    this.phoneNumber,
    required this.role,
    this.isActive = true,
    this.isBlocked,
    this.isDeleted,
    required this.createdAt,
    this.updatedAt,
    this.lastLoginAt,
    this.isOnline,
    this.lastLatitude,
    this.lastLongitude,
    this.notes,
    this.canEditOffline = false,
    this.avatarUrl,
    this.organizationId,
    this.organizationName,
    this.organizationFunction,
  });

  factory APIUserResponse.fromJson(Map<String, dynamic> json) => _$APIUserResponseFromJson(json);
  Map<String, dynamic> toJson() => _$APIUserResponseToJson(this);

  static String _roleToJson(UserRole role) => role.toJson();

  // Derived property for UI parity with iOS
  String get formattedDisplayName {
    final first = firstName?.trim() ?? '';
    final last = lastName?.trim() ?? '';
    final middle = middleName?.trim() ?? '';
    final pos = position?.trim() ?? '';

    String namePart = username;
    final fioArray = [last, first, middle].where((s) => s.isNotEmpty).toList();
    
    if (fioArray.isNotEmpty) {
      namePart = fioArray.join(' ');
    } else if (fullName?.trim().isNotEmpty == true) {
      namePart = fullName!.trim();
    }

    final validPosition = pos.isNotEmpty ? pos : role.title;
    return "$namePart • $validPosition";
  }
}

@JsonSerializable()
class APILoginResponse {
  @JsonKey(name: 'access_token')
  final String accessToken;
  @JsonKey(name: 'refresh_token')
  final String? refreshToken;
  @JsonKey(name: 'token_type')
  final String tokenType;
  /// Организация (tenant) пользователя.
  ///
  /// Экран входа не меняется — компания не вводится руками, сервер
  /// определяет её по логину (логин глобально уникален). Клиенту id нужен,
  /// чтобы изолировать локальный кэш и отбрасывать push/realtime-события
  /// чужой организации.
  @JsonKey(name: 'organization_id')
  final int? organizationId;
  @JsonKey(name: 'organization_name')
  final String? organizationName;
  @JsonKey(name: 'organization_function')
  final String? organizationFunction;
  @JsonKey(name: 'is_superadmin', defaultValue: false)
  final bool isSuperadmin;

  APILoginResponse({
    required this.accessToken,
    this.refreshToken,
    required this.tokenType,
    this.organizationId,
    this.organizationName,
    this.organizationFunction,
    this.isSuperadmin = false,
  });

  factory APILoginResponse.fromJson(Map<String, dynamic> json) => _$APILoginResponseFromJson(json);
  Map<String, dynamic> toJson() => _$APILoginResponseToJson(this);
}
