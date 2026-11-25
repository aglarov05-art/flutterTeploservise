import 'package:flutter/foundation.dart';
import 'platform_info_io.dart'
    if (dart.library.js_interop) 'platform_info_web.dart' as impl;

/// Безопасная кроссплатформенная информация о платформе (работает и на Web, и на IO).
class AppPlatform {
  AppPlatform._();

  static bool get isWeb => kIsWeb;
  static bool get isIOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  static bool get isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get isMacOS =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
  static bool get isWindows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
  static bool get isLinux =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

  static bool get isMobile => isIOS || isAndroid;
  static bool get isDesktop => isMacOS || isWindows || isLinux;

  static String get pathSeparator => impl.pathSeparator;
  static String get localHostname => impl.localHostname;
  static String get operatingSystem => impl.operatingSystem;
  static String get operatingSystemVersion => impl.operatingSystemVersion;
  static String? environment(String key) => impl.environment(key);

  static bool directoryExistsSync(String path) => impl.directoryExistsSync(path);
  static bool fileExistsSync(String path) => impl.fileExistsSync(path);
  static Future<bool> fileExists(String path) => impl.fileExists(path);
  static Future<int?> fileLength(String path) => impl.fileLength(path);
  static Future<void> deleteFileIfExists(String path) =>
      impl.deleteFileIfExists(path);

  static Future<void> revealFileInExplorer(String path) =>
      impl.revealFileInExplorer(path);
  static Future<void> openFolderNative(String path) =>
      impl.openFolderNative(path);

  static void initGlobalHttpOverrides() => impl.initGlobalHttpOverrides();
  static Future<void> initMacOsWindow() => impl.initMacOsWindow();
}
