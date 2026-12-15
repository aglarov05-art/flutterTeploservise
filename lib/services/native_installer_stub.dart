import 'package:dio/dio.dart';

import 'installer_downloads.dart';

Future<bool> canInstall() async => false;

Future<void> installUpdate(
  InstallerDownload file,
  CancelToken token,
  void Function(double) progress,
) => throw UnsupportedError('Недоступно в браузере');
