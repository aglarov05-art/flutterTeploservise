import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/file_export_helper.dart';
import '../services/permission_service.dart';
import '../services/pulse_query_export.dart';
import '../services/pulse_search_service.dart';
import '../services/tenant_service.dart';
import '../utils/web_download.dart';

/// Personal data must not be written to shared temporary files or sent to
/// the share sheet. A null subject selects the private save path.
Future<void> savePulseResult(
  Uint8List bytes,
  QueryFile format, {
  String? publicSubject,
}) async {
  final name = 'Pulse_${DateTime.now().millisecondsSinceEpoch}.${format.name}';
  if (publicSubject != null) {
    await FileExportHelper.exportBytes(
      bytes: bytes,
      fileName: name,
      mimeType: format.mimeType,
      subject: publicSubject,
    );
  } else if (kIsWeb) {
    await triggerWebDownload(bytes, name, mimeType: format.mimeType);
  } else {
    await FilePicker.saveFile(
      dialogTitle: 'Сохранить результат',
      fileName: name,
      type: FileType.custom,
      allowedExtensions: [format.name],
      bytes: bytes,
    );
  }
}

/// One prompt per result. Its owner cancels it on scope or permission changes.
class PulseTableExport {
  DialogRoute<void>? _prompt;
  CancelToken? _request;

  void cancel() {
    _request?.cancel();
    final route = _prompt;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  Future<void> show(
    BuildContext owner, {
    required QueryFile format,
    required Future<Uint8List> Function(int? limit, CancelToken token) download,
    required VoidCallback onAccessLost,
    String? publicSubject,
  }) async {
    if (_prompt != null ||
        !owner.mounted ||
        ModalRoute.isCurrentOf(owner) != true) {
      return;
    }
    final session = TenantService.sessionGeneration;
    final scope = ProviderScope.containerOf(owner, listen: false);
    final permissions = scope.read(permissionStateProvider);
    final token = _request = CancelToken();
    final route = _prompt = DialogRoute<void>(
      context: owner,
      barrierDismissible: false,
      builder: (context) => _ExportDialog(
        format: format,
        personal: publicSubject == null,
        submit: (limit) async {
          bool active() =>
              owner.mounted &&
              context.mounted &&
              !token.isCancelled &&
              ModalRoute.isCurrentOf(context) == true &&
              session == TenantService.sessionGeneration &&
              identical(scope.read(permissionStateProvider), permissions);
          if (!active()) return;
          try {
            final bytes = await download(limit, token);
            if (active()) {
              await savePulseResult(
                bytes,
                format,
                publicSubject: publicSubject,
              );
            }
          } on DioException catch (error) {
            if (!active()) return;
            final response = error.response;
            if (response?.statusCode == 401 ||
                (response?.statusCode == 403 && _revoked(response?.data))) {
              onAccessLost();
              return;
            }
            rethrow;
          }
        },
      ),
    );
    try {
      await Navigator.of(owner).push(route);
    } finally {
      token.cancel();
      _request = null;
      _prompt = null;
    }
  }

  // Dio also delivers JSON errors as bytes on file endpoints.
  bool _revoked(Object? data) {
    if (data is List<int>) {
      try {
        data = jsonDecode(utf8.decode(data));
      } on FormatException {
        return false;
      }
    }
    return data is Map && data['detail'] == 'superadmin_required';
  }
}

class _ExportDialog extends StatefulWidget {
  const _ExportDialog({
    required this.format,
    required this.personal,
    required this.submit,
  });
  final QueryFile format;
  final bool personal;
  final Future<void> Function(int? limit) submit;

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  bool _all = false;
  bool _loading = false;
  String _count = '100';
  String? _error;
  int? get _limit => int.tryParse(_count);
  bool get _valid => (_limit ?? 0) >= 1 && _limit! <= 100;

  Future<void> _submit() async {
    if (_loading || (!_all && !_valid)) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.submit(_all ? null : _limit!);
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = switch (error) {
          DioException(:final response) when response?.statusCode == 403 =>
            'Недостаточно прав для выгрузки этих данных.',
          DioException() => pulseSearchError(error),
          _ => 'Не удалось сохранить ${widget.format.label}.',
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    scrollable: true,
    title: Text('Сохранить ${widget.format.label}?'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_loading) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 12),
          const Text('Готовим файл…'),
        ] else ...[
          RadioGroup<bool>(
            groupValue: _all,
            onChanged: (value) => setState(() {
              _all = value == true;
              _error = null;
            }),
            child: Column(
              children: [
                for (final all in [false, true])
                  RadioListTile<bool>(
                    value: all,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      all
                          ? 'Все результаты'
                          : _limit == 100
                          ? 'Первые 100 строк'
                          : 'Первые строки',
                    ),
                  ),
              ],
            ),
          ),
          if (!_all)
            TextFormField(
              key: const ValueKey('pulse_export_limit'),
              initialValue: _count,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText: 'Количество строк (1–100)',
                errorText: _valid ? null : 'Введите число от 1 до 100',
              ),
              onChanged: (value) => setState(() => _count = value),
            ),
          if (widget.personal) ...[
            const SizedBox(height: 12),
            const Text(
              'В выгрузке могут быть личные данные. Выберите защищённую папку.',
            ),
          ],
          if (_error case final message?) ...[
            const SizedBox(height: 8),
            Text(
              message,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      if (!_loading)
        FilledButton(
          onPressed: _all || _valid ? _submit : null,
          child: const Text('Продолжить'),
        ),
    ],
  );
}
