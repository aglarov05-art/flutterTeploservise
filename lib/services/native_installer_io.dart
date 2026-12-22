import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:universal_io/universal_io.dart';

import 'installer_downloads.dart';
import 'installer_http_io.dart';

const _channel = MethodChannel('pulse/installer');

Future<bool> canInstall() async {
  if (Platform.isAndroid) {
    return await _channel.invokeMethod<bool>('canInstallApk') == true;
  }
  if (!Platform.isWindows) return false;
  // Store packages are managed by Windows, not by the standalone installer.
  return !Platform.resolvedExecutable.toLowerCase().contains('\\windowsapps\\');
}

Future<void> _launch(File installer, String version) async {
  if (Platform.isAndroid) {
    final opened = await _channel.invokeMethod<bool>('installApk', {
      'path': installer.path,
      'version': version,
    });
    if (opened != true) throw PlatformException(code: 'install_failed');
  } else if (Platform.isWindows) {
    // Let Inno Setup close Pulse gracefully and launch the updated copy.
    await Process.start(installer.path, const [
      '/SP-',
      '/SILENT',
      '/NORESTART',
      '/CLOSEAPPLICATIONS',
      '/NOFORCECLOSEAPPLICATIONS',
      '/NORESTARTAPPLICATIONS',
      '/PulseUpdate=1',
    ], mode: ProcessStartMode.detached);
  } else {
    throw UnsupportedError('Платформа не поддерживается');
  }
}

Future<void> installUpdate(
  InstallerDownload file,
  CancelToken token,
  InstallerProgress progress,
) async {
  if (!await canInstall()) throw PlatformException(code: 'store_install');
  final client = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 40),
      followRedirects: false,
    ),
  );
  configureInstallerTls(client);
  try {
    await downloadVerifiedInstaller(
      file,
      token,
      progress,
      windows: Platform.isWindows,
      directory: await getTemporaryDirectory(),
      client: client,
      launch: _launch,
    );
  } finally {
    client.close(force: true);
  }
}

void _checkCancel(CancelToken token) {
  if (token.isCancelled) throw token.cancelError!;
}

/// Stream to a private temporary directory. Never execute a partial file or
/// trust an arbitrary download link from a tenant, redirect or cached login.
Future<void> downloadVerifiedInstaller(
  InstallerDownload file,
  CancelToken token,
  InstallerProgress progress, {
  required bool windows,
  required Directory directory,
  required Dio client,
  required Future<void> Function(File, String) launch,
}) async {
  final uri = file.uri;
  final version = file.version;
  final size = file.size;
  final platform = windows ? 'windows' : 'android';
  if (uri == null ||
      version == null ||
      file.sha256 == null ||
      size == null ||
      size <= 0 ||
      size > 512 * 1024 * 1024 ||
      uri.toString() !=
          'https://standart.teploservis05.ru/api/v1/downloads/$platform/latest?version=$version') {
    throw const FormatException('Нет данных для проверки файла');
  }
  _checkCancel(token);
  final redirect = await client.getUri<ResponseBody>(
    uri,
    cancelToken: token,
    options: Options(
      followRedirects: false,
      responseType: ResponseType.stream,
      validateStatus: (status) => status == 302,
    ),
  );
  final cdn = Uri.tryParse(redirect.headers.value('location') ?? '');
  await redirect.data!.stream.drain<void>();
  if (cdn == null ||
      cdn.scheme != 'https' ||
      cdn.port != 443 ||
      cdn.userInfo.isNotEmpty ||
      !const {
        'release-assets.githubusercontent.com',
        'objects.githubusercontent.com',
        'github-releases.githubusercontent.com',
      }.contains(cdn.host)) {
    throw const FormatException('Не удалось проверить источник обновления');
  }
  final root = await Directory(
    p.join(directory.path, 'pulse-updates'),
  ).create(recursive: true);
  // A system installer may continue reading the previous file after handoff.
  await for (final entry in root.list(followLinks: false)) {
    if (entry is! Directory ||
        !p.basename(entry.path).startsWith('pulse-update-')) {
      continue;
    }
    try {
      if (DateTime.now().difference((await entry.stat()).modified).inDays >=
          1) {
        await entry.delete(recursive: true);
      }
    } on FileSystemException {
      // A file can still be in use by the system installer.
    }
  }
  final folder = await root.createTemp('pulse-update-');
  final installer = File(
    p.join(folder.path, windows ? 'Pulse_Installer.exe' : 'Pulse.apk'),
  );
  var handedOff = false;
  try {
    final response = await client.getUri<ResponseBody>(
      cdn,
      cancelToken: token,
      options: Options(
        followRedirects: false,
        responseType: ResponseType.stream,
        validateStatus: (status) => status == 200,
      ),
    );
    final length = response.headers.value('content-length');
    if (length != null && int.tryParse(length) != size) {
      throw const FormatException('Размер не совпадает');
    }
    var received = 0;
    var percent = -1;
    final sink = await installer.open(mode: FileMode.writeOnly);
    try {
      await for (final bytes in response.data!.stream.timeout(
        const Duration(seconds: 40),
      )) {
        _checkCancel(token);
        received += bytes.length;
        if (received > size) {
          throw const FormatException('Файл больше ожидаемого');
        }
        await sink.writeFrom(bytes);
        if (received * 100 ~/ size != percent) {
          percent = received * 100 ~/ size;
          progress(InstallerStep.download, received / size);
        }
      }
    } finally {
      await sink.close();
    }
    _checkCancel(token);
    if (received != size) throw const FormatException('Размер не совпадает');
    progress(InstallerStep.verify, 0);
    var checked = 0;
    var checkedPercent = 0;
    final stream = installer.openRead().map((chunk) {
      _checkCancel(token);
      checked += chunk.length;
      if (checked > size) throw const FormatException('Размер не совпадает');
      if (checked * 100 ~/ size != checkedPercent) {
        checkedPercent = checked * 100 ~/ size;
        progress(InstallerStep.verify, checked / size);
      }
      return chunk;
    });
    if ((await sha256.bind(stream).single).toString() != file.sha256) {
      throw const FormatException('Контрольная сумма не совпадает');
    }
    _checkCancel(token);
    progress(InstallerStep.handoff, null);
    await launch(installer, version);
    handedOff = true;
  } finally {
    if (!handedOff) await folder.delete(recursive: true);
  }
}
