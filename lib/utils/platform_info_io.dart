import 'package:universal_io/universal_io.dart';
import 'package:window_manager/window_manager.dart';
import 'secure_http.dart';

String get pathSeparator => Platform.pathSeparator;
String get localHostname => Platform.localHostname;
String get operatingSystem => Platform.operatingSystem;
String get operatingSystemVersion => Platform.operatingSystemVersion;
String? environment(String key) => Platform.environment[key];

bool directoryExistsSync(String path) {
  try {
    return Directory(path).existsSync();
  } catch (_) {
    return false;
  }
}

bool fileExistsSync(String path) {
  try {
    return File(path).existsSync();
  } catch (_) {
    return false;
  }
}

Future<bool> fileExists(String path) async {
  try {
    return await File(path).exists();
  } catch (_) {
    return false;
  }
}

Future<int?> fileLength(String path) async {
  try {
    return await File(path).length();
  } catch (_) {
    return null;
  }
}

Future<void> deleteFileIfExists(String path) async {
  try {
    final f = File(path);
    if (await f.exists()) {
      await f.delete();
    }
  } catch (_) {}
}

Future<void> revealFileInExplorer(String path) async {
  if (Platform.isWindows) {
    try {
      final winPath = path.replaceAll('/', '\\');
      await Process.run('explorer.exe', ['/select,$winPath']);
    } catch (_) {}
  }
}

Future<void> openFolderNative(String path) async {
  try {
    if (Platform.isWindows) {
      final winPath = path.replaceAll('/', '\\');
      await Process.run('explorer.exe', [winPath]);
    } else if (Platform.isMacOS) {
      await Process.run('open', [path]);
    }
  } catch (_) {}
}

void initGlobalHttpOverrides() {
  HttpOverrides.global = SecureHttpOverrides();
}

Future<void> initMacOsWindow() async {
  if (!Platform.isMacOS) return;
  await windowManager.ensureInitialized();
  windowManager.waitUntilReadyToShow(const WindowOptions(), () async {
    await windowManager.show();
    await windowManager.setHasShadow(true);
    await windowManager.focus();
  });
}
