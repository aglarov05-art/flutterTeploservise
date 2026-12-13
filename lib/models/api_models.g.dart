// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'api_models.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

APIUserResponse _$APIUserResponseFromJson(Map<String, dynamic> json) =>
    APIUserResponse(
      id: (json['id'] as num).toInt(),
      username: json['username'] as String,
      email: json['email'] as String,
      fullName: json['full_name'] as String?,
      firstName: json['first_name'] as String?,
      lastName: json['last_name'] as String?,
      middleName: json['middle_name'] as String?,
      position: json['position'] as String?,
      phoneNumber: json['phone_number'] as String?,
      role: UserRole.fromJson(json['role'] as String?),
      isActive: json['is_active'] as bool? ?? true,
      isBlocked: json['is_blocked'] as bool?,
      isDeleted: json['is_deleted'] as bool?,
      createdAt: json['created_at'] as String,
      updatedAt: json['updated_at'] as String?,
      lastLoginAt: json['last_login_at'] as String?,
      isOnline: json['is_online'] as bool?,
      lastLatitude: (json['last_latitude'] as num?)?.toDouble(),
      lastLongitude: (json['last_longitude'] as num?)?.toDouble(),
      notes: json['notes'] as String?,
      canEditOffline: json['can_edit_offline'] as bool? ?? false,
      avatarUrl: json['avatar_url'] as String?,
      organizationId: (json['organization_id'] as num?)?.toInt(),
      organizationName: json['organization_name'] as String?,
      organizationFunction: json['organization_function'] as String?,
    );

Map<String, dynamic> _$APIUserResponseToJson(APIUserResponse instance) =>
    <String, dynamic>{
      'id': instance.id,
      'username': instance.username,
      'email': instance.email,
      'full_name': instance.fullName,
      'first_name': instance.firstName,
      'last_name': instance.lastName,
      'middle_name': instance.middleName,
      'position': instance.position,
      'phone_number': instance.phoneNumber,
      'role': APIUserResponse._roleToJson(instance.role),
      'is_active': instance.isActive,
      'is_blocked': instance.isBlocked,
      'is_deleted': instance.isDeleted,
      'created_at': instance.createdAt,
      'updated_at': instance.updatedAt,
      'last_login_at': instance.lastLoginAt,
      'is_online': instance.isOnline,
      'last_latitude': instance.lastLatitude,
      'last_longitude': instance.lastLongitude,
      'notes': instance.notes,
      'can_edit_offline': instance.canEditOffline,
      'avatar_url': instance.avatarUrl,
      'organization_id': instance.organizationId,
      'organization_name': instance.organizationName,
      'organization_function': instance.organizationFunction,
    };

APILoginResponse _$APILoginResponseFromJson(Map<String, dynamic> json) =>
    APILoginResponse(
      accessToken: json['access_token'] as String,
      refreshToken: json['refresh_token'] as String?,
      tokenType: json['token_type'] as String,
      organizationId: (json['organization_id'] as num?)?.toInt(),
      organizationName: json['organization_name'] as String?,
      organizationFunction: json['organization_function'] as String?,
      isSuperadmin: json['is_superadmin'] as bool? ?? false,
    );

Map<String, dynamic> _$APILoginResponseToJson(APILoginResponse instance) =>
    <String, dynamic>{
      'access_token': instance.accessToken,
      'refresh_token': instance.refreshToken,
      'token_type': instance.tokenType,
      'organization_id': instance.organizationId,
      'organization_name': instance.organizationName,
      'organization_function': instance.organizationFunction,
      'is_superadmin': instance.isSuperadmin,
    };
