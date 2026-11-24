import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'app_theme.dart';
import 'error_message_mapper.dart';

/// Единая обработка ошибок выбора фото/камеры (App Store Guideline 5.1.1(iv)).
///
/// Если пользователь отказал в доступе к камере или фотогалерее на iOS/Android
/// (`camera_access_denied` / `photo_access_denied`), приложение не падает и не
/// блокирует работу, а показывает спокойное пояснение с кнопкой «Настройки».
void handleMediaPickerError(
  BuildContext context,
  Object error, {
  String fallbackPrefix = 'Не удалось открыть медиа',
}) {
  if (!context.mounted) return;

  final isPermissionError = isMediaPermissionDeniedError(error);
  if (isPermissionError) {
    final isCamera = _isCameraDenied(error);
    final message = isCamera
        ? 'Нет доступа к камере. Вы можете разрешить его в настройках устройства.'
        : 'Нет доступа к фотогалерее. Вы можете разрешить его в настройках устройства.';

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppTheme.orange(context),
        action: SnackBarAction(
          label: 'Настройки',
          textColor: Colors.white,
          onPressed: () {
            Geolocator.openAppSettings();
          },
        ),
      ),
    );
    return;
  }

  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text('$fallbackPrefix: ${ErrorMessageMapper.map(error)}'),
      backgroundColor: AppTheme.red(context),
    ),
  );
}

bool isMediaPermissionDeniedError(Object error) {
  if (error is PlatformException) {
    final code = error.code.toLowerCase();
    final msg = (error.message ?? '').toLowerCase();
    if (code.contains('camera_access_denied') ||
        code.contains('photo_access_denied') ||
        code.contains('permission') ||
        code.contains('denied') ||
        msg.contains('denied') ||
        msg.contains('access')) {
      return true;
    }
  }
  final text = error.toString().toLowerCase();
  return text.contains('camera_access_denied') ||
      text.contains('photo_access_denied');
}

bool _isCameraDenied(Object error) {
  if (error is PlatformException) {
    return error.code.toLowerCase().contains('camera');
  }
  return error.toString().toLowerCase().contains('camera');
}
