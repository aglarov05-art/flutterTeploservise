import 'package:flutter/material.dart';

final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

/// Уведомление из кода без BuildContext (контроллеры, фоновые сервисы).
void showGlobalSnack(String message, {Color? color, Duration? duration}) {
  scaffoldMessengerKey.currentState?.showSnackBar(
    SnackBar(
      content: Text(message),
      backgroundColor: color,
      duration: duration ?? const Duration(milliseconds: 1500),
    ),
  );
}
