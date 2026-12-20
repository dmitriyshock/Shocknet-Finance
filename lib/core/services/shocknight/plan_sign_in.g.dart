// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'plan_sign_in.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

PlanSession _$PlanSessionFromJson(Map<String, dynamic> json) => PlanSession(
  clientId: json['clientId'] as String,
  subject: json['subject'] as String,
  email: json['email'] as String?,
  access: json['access'] as String?,
  refresh: json['refresh'] as String?,
  idToken: json['idToken'] as String?,
  expires: json['expires'] == null
      ? null
      : DateTime.parse(json['expires'] as String),
  scopes:
      (json['scopes'] as List<dynamic>?)?.map((e) => e as String).toList() ??
      const [],
  acknowledged: json['acknowledged'] as bool? ?? false,
);

Map<String, dynamic> _$PlanSessionToJson(PlanSession instance) =>
    <String, dynamic>{
      'clientId': instance.clientId,
      'subject': instance.subject,
      'email': instance.email,
      'access': instance.access,
      'refresh': instance.refresh,
      'idToken': instance.idToken,
      'expires': instance.expires?.toIso8601String(),
      'scopes': instance.scopes,
      'acknowledged': instance.acknowledged,
    };
