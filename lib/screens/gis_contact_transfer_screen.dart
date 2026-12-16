import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../database/offline_identity.dart';
import '../providers/connectivity_provider.dart';
import '../services/base_api_service.dart';
import '../services/gis_contact_transfer_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/upload_file.dart';
import '../utils/web_download.dart';
import '../widgets/account_phone_dialog.dart' show gisOwnerMatchHint;
import '../widgets/ios_ui.dart';

enum _Mode { download, upload }

class GisContactTransferScreen extends ConsumerStatefulWidget {
  const GisContactTransferScreen({
    super.key,
    this.onApplied,
    this.pickFile = _pickFile,
    this.saveFile = _saveFile,
  });

  final VoidCallback? onApplied;
  final Future<PlatformFile?> Function() pickFile;
  final Future<bool> Function(GisContactExport, String) saveFile;

  static bool available(WidgetRef ref) =>
      ref.watch(permissionStateProvider).canTransferGisContacts &&
      ref.watch(currentOrganizationProvider) != null;

  static Future<PlatformFile?> _pickFile() async {
    final result = await FilePicker.pickFiles(
      dialogTitle: 'Выберите выгрузку телефонов ГИС ЖКХ',
      type: FileType.custom,
      allowedExtensions: const ['csv', 'zip'],
      withData: false,
      withReadStream: kIsWeb,
    );
    return result?.files.single;
  }

  static Future<bool> _saveFile(GisContactExport file, String name) async {
    if (kIsWeb) {
      await triggerWebDownload(
        file.bytes,
        name,
        mimeType: file.extension == 'zip'
            ? 'application/zip'
            : 'text/csv;charset=utf-8',
      );
      return true;
    }
    // Записываем прямо в выбранный пользователем файл, без промежуточной
    // копии с телефонами в каталоге общих отчётов и без меню отправки.
    final path = await FilePicker.saveFile(
      dialogTitle: 'Сохранить телефоны ГИС ЖКХ',
      fileName: name,
      type: FileType.custom,
      allowedExtensions: [file.extension],
      bytes: file.bytes,
    );
    return path != null;
  }

  @override
  ConsumerState<GisContactTransferScreen> createState() =>
      _GisContactTransferScreenState();
}

class _GisContactTransferScreenState
    extends ConsumerState<GisContactTransferScreen> {
  CancelToken? _request;
  bool _expired = false;
  final _number = NumberFormat.decimalPattern('ru');
  late _Mode _mode;
  bool _authorized = false;
  bool _includeAccounts = false;
  bool _autoConfirm = false;
  String? _busy;
  String? _error;
  String? _saved;
  UploadFile? _file;
  GisContactReport? _report;

  @override
  void initState() {
    super.initState();
    _mode = ref.read(permissionStateProvider).canExportGisContacts
        ? _Mode.download
        : _Mode.upload;
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  void _reset() {
    _authorized = false;
    _includeAccounts = false;
    _autoConfirm = false;
    _saved = null;
    _error = null;
    _report = null;
    _file = null;
  }

  void _expire() {
    if (!mounted || _expired) return;
    _expired = true;
    _request?.cancel();
    setState(() {
      _reset();
      _busy = null;
    });
  }

  Future<UploadFile?> _chooseFile() async {
    final file = await widget.pickFile();
    if (file == null || !mounted || _expired) return null;
    if (!RegExp(r'\.(csv|zip)$', caseSensitive: false).hasMatch(file.name)) {
      throw 'Выберите файл CSV или ZIP';
    }
    if (file.size <= 0 || file.size > GisContactTransferService.maxFileBytes) {
      throw 'Выберите непустой файл размером до 60 МБ';
    }
    // Браузерный поток читаем после проверки размера. Сохраняем те же байты
    // для второго запроса. На остальных платформах Dio читает файл с диска.
    if (file.readStream case final stream?) {
      final bytes = Uint8List(file.size);
      var offset = 0;
      await for (final chunk in stream) {
        if (!mounted || _expired) return null;
        bytes.setRange(offset, offset + chunk.length, chunk);
        offset += chunk.length;
      }
      if (offset != file.size) throw 'Не удалось прочитать весь файл';
      return UploadFile(name: file.name, bytes: bytes);
    }
    if (file.bytes != null) {
      return UploadFile(name: file.name, bytes: file.bytes);
    }
    return UploadFile.fromPlatformFile(file) ??
        (throw 'Не удалось прочитать файл');
  }

  Future<void> _run({bool apply = false}) async {
    if (_busy != null ||
        !_authorized ||
        _expired ||
        ref.read(isOfflineProvider)) {
      return;
    }
    final org = ref.read(currentOrganizationProvider);
    final download = _mode == _Mode.download;
    final rights = ref.read(permissionStateProvider);
    if (org == null ||
        !(download
            ? rights.canExportGisContacts
            : rights.canImportGisContacts)) {
      _expire();
      return;
    }
    final token = apply ? _report?.previewToken : null;
    if (apply && (token == null || _file == null)) return;
    final service = GisContactTransferService(ref.read(dioProvider));
    final cancel = _request = CancelToken();
    setState(() {
      _error = _saved = null;
      _busy = download
          ? 'Готовим выгрузку…'
          : apply
          ? 'Сохраняем контакты…'
          : 'Проверяем файл и адреса…';
    });
    try {
      if (download) {
        final data = await service.export(
          cancel,
          includeAccounts: _includeAccounts,
        );
        if (cancel.isCancelled) return;
        final name =
            'gis_contacts_${org}_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.${data.extension}';
        final saved = await widget.saveFile(data, name);
        if (saved && !cancel.isCancelled) {
          _saved =
              '${kIsWeb ? 'Загрузка началась' : 'Файл сохранён'}'
              '${data.count == null ? '' : ' · всего строк ${_number.format(data.count)}'}'
              '${data.accountRows == null ? '' : ' · добавлено из лицевых счетов ${_number.format(data.accountRows)}'}';
          _authorized = false;
        }
      } else {
        final file = apply ? _file : await _chooseFile();
        if (file == null || !mounted || _expired) return;
        final report = await service.importFile(
          file,
          cancel,
          previewToken: token,
          autoConfirm: _autoConfirm,
        );
        if (cancel.isCancelled) return;
        _report = report;
        _file = report.applied || !report.hasChanges ? null : file;
        if (report.applied) widget.onApplied?.call();
      }
    } catch (error) {
      if (cancel.isCancelled) return;
      if (apply) _reset();
      _error = error is DioException && error.response?.statusCode == 409
          ? 'Данные изменились. Выберите файл заново и проверьте совпадения.'
          : error is DioException && error.response?.statusCode == 413
          ? 'Сервер отклонил слишком большой файл. Загрузите ZIP до 60 МБ.'
          : error is TypeError
          ? ErrorMessageMapper.badFormat
          : ErrorMessageMapper.map(error);
      if (apply && error is DioException && error.response == null) {
        _error =
            'Не удалось получить результат. Проверьте файл заново. Уже добавленные номера будут пропущены.';
        widget.onApplied?.call();
      }
    } finally {
      // CancelToken хранит RequestOptions и multipart-файл до освобождения.
      _request = null;
      if (mounted && !cancel.isCancelled) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Уже выбранный файл и предпросмотр не переходят в другую сессию.
    ref.listen(currentOrganizationProvider, (_, _) => _expire());
    ref.listen(offlineIdentityProvider, (_, _) => _expire());
    ref.listen(dioProvider, (_, _) => _expire());
    ref.listen(permissionStateProvider, (_, next) {
      if (!(_mode == _Mode.download
          ? next.canExportGisContacts
          : next.canImportGisContacts)) {
        _expire();
      }
    });
    final org = ref.watch(currentOrganizationProvider);
    final rights = ref.watch(permissionStateProvider);
    final download = _mode == _Mode.download;
    final allowed = download
        ? rights.canExportGisContacts
        : rights.canImportGisContacts;
    final blocked = _expired || org == null || !allowed;
    final orgName = blocked
        ? null
        : ref.watch(currentUserProvider).asData?.value.organizationName;
    final offline = ref.watch(isOfflineProvider);
    final enabled = _busy == null && !offline;
    final report = _report;
    final theme = Theme.of(context);
    return PopScope(
      canPop: _busy == null || report == null,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Телефоны из ГИС ЖКХ'),
          bottom: _busy == null
              ? null
              : PreferredSize(
                  preferredSize: const Size.fromHeight(34),
                  child: Column(
                    children: [
                      Text(_busy!, style: theme.textTheme.bodyMedium),
                      const SizedBox(height: 8),
                      const LinearProgressIndicator(),
                    ],
                  ),
                ),
        ),
        body: blocked
            ? const IosEmptyState(
                icon: Icons.lock_outline,
                title: 'Обмен недоступен',
                subtitle:
                    'Проверьте организацию и права доступа, затем откройте экран заново.',
              )
            : IosAdaptiveBody(
                maxWidth: 640,
                child: ListView(
                  key: ValueKey((_mode, report?.applied, _error, _saved)),
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (rights.canImportGisContacts &&
                        rights.canExportGisContacts) ...[
                      SegmentedButton<_Mode>(
                        segments: const [
                          ButtonSegment(
                            value: _Mode.download,
                            label: Text('Выгрузка'),
                            icon: Icon(Icons.download_rounded),
                          ),
                          ButtonSegment(
                            value: _Mode.upload,
                            label: Text('Загрузка'),
                            icon: Icon(Icons.upload_rounded),
                          ),
                        ],
                        showSelectedIcon: false,
                        selected: {_mode},
                        onSelectionChanged: _busy != null
                            ? null
                            : (selection) => setState(() {
                                _mode = selection.single;
                                _reset();
                              }),
                      ),
                      const SizedBox(height: 20),
                    ],
                    Text(
                      download ? 'Откуда выгружаем' : 'Куда добавим номера',
                      style: theme.textTheme.bodySmall,
                    ),
                    Text(
                      '${orgName?.isNotEmpty == true ? orgName : 'Организация'} №$org',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 16),
                    if (offline)
                      const Text('Для обмена нужно подключение к серверу.'),
                    if (_error != null || _saved != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Text(
                          _error ?? _saved!,
                          style: TextStyle(
                            color: _error != null
                                ? theme.colorScheme.error
                                : AppTheme.green(context),
                          ),
                        ),
                      ),
                    if (report == null)
                      _startCard(download, enabled)
                    else
                      _summary(report, enabled),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _startCard(bool download, bool enabled) {
    final theme = Theme.of(context);
    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            download ? 'Какие телефоны выгрузить' : 'Проверка адресов',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Text(
            !download
                ? 'Выберите CSV или ZIP до 60 МБ с этого сервера. Можно отобрать строки, сохранив значения и подписи. Сначала покажем совпадения.'
                : _includeAccounts
                ? 'В CSV v3 войдут телефоны из обращений ГИС ЖКХ и лицевых счетов. В столбце «Источник» указано, откуда взят номер.'
                : 'Только телефоны из обращений ГИС ЖКХ. В CSV v2 рядом с телефоном указано ФИО заявителя, если оно есть в обращении.',
          ),
          if (download) ...[
            SwitchListTile(
              key: const ValueKey('gis_contacts_include_accounts'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Добавить телефоны лицевых счетов'),
              value: _includeAccounts,
              onChanged: enabled
                  ? (on) => setState(() {
                      _reset();
                      _includeAccounts = on;
                    })
                  : null,
            ),
            Text(
              'Добавим основные и дополнительные номера действующих счетов за жилые помещения. Повторы в одной квартире и ФИО владельцев не переносим. Получателю нужно проверить эти номера вручную.',
              style: theme.textTheme.bodySmall,
            ),
            const Divider(height: 24),
            const Text(
              'В файле есть адрес, код ФИАС и квартира. Для обращений указываем дату, если она известна. Большие файлы сохраняются в ZIP.',
            ),
          ],
          const SizedBox(height: 10),
          Text(
            download
                ? 'Храните файл в защищённом месте. Для переноса войдите в другую организацию на этом сервере и откройте «Загрузку».'
                : 'При точном совпадении дома и квартиры с одним лицевым счётом добавим номер с ФИО заявителя или дополним ФИО у ранее перенесённого номера. Основной номер и ФИО владельца сохранятся.',
          ),
          if (!download) ...[
            const Divider(height: 24),
            SwitchListTile(
              key: const ValueKey('gis_contacts_auto_confirm'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Автоподтверждение по адресу и ФИО'),
              value: _autoConfirm,
              onChanged: enabled
                  ? (on) => setState(() {
                      _autoConfirm = on;
                      _error = null;
                    })
                  : null,
            ),
            Text(
              'Исключим номер из очереди ручной проверки, только если квартира определена однозначно и полное ФИО заявителя совпадает с ФИО собственника в лицевом счёте.',
              style: theme.textTheme.bodySmall,
            ),
            if (_autoConfirm) ...[
              const SizedBox(height: 6),
              Text(gisOwnerMatchHint, style: theme.textTheme.bodySmall),
            ],
            const Divider(height: 24),
          ],
          const SizedBox(height: 8),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(
              download
                  ? 'У меня есть право выгружать и передавать эти персональные данные'
                  : 'У меня есть право получать и обрабатывать эти персональные данные',
            ),
            value: _authorized,
            onChanged: !enabled
                ? null
                : (v) => setState(() => _authorized = v == true),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: enabled && _authorized ? _run : null,
            icon: Icon(
              download ? Icons.download_rounded : Icons.file_open_outlined,
            ),
            label: Text(download ? 'Скачать файл' : 'Выбрать и проверить файл'),
          ),
        ],
      ),
    );
  }

  Widget _summary(GisContactReport report, bool enabled) {
    final theme = Theme.of(context);
    final count = report.applied ? report.added : report.ready;
    final names = report.applied ? report.namesFilled : report.namesToFill;
    final confirmed = report.applied
        ? report.autoConfirmed
        : report.autoConfirmable;
    // Сервер учитывает и ранее перенесённые номера из этого же файла,
    // которые при повторной загрузке останутся без изменений.
    final review = report.autoConfirm && report.manualReview != null
        ? report.manualReview!
        : count + names + report.confirmationsOnly - confirmed;
    final sampleDate = DateFormat('dd.MM.yyyy');
    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            report.applied ? 'Перенос завершён' : 'Предпросмотр',
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text('Источник — организация №${report.sourceOrgId}'),
          if (_file != null)
            Text(_file!.name, style: theme.textTheme.bodySmall),
          if (_autoConfirm && !report.autoConfirm)
            Text(
              'Сервер не подтвердил режим автоподтверждения. Проверьте статусы номеров в лицевых счетах.',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          if (report.legacyFile) ...[
            const SizedBox(height: 8),
            const Text(
              'В старой выгрузке нет ФИО. Чтобы перенести имена, скачайте новый файл в организации-источнике.',
            ),
          ],
          const SizedBox(height: 12),
          for (final (text, value) in [
            ('Всего строк', report.total),
            ('Уже в лицевом счёте', report.alreadyPresent),
            ('Повторные строки по номеру', report.duplicates),
            ('Адрес не найден', report.unmatched),
            ('Неоднозначные совпадения', report.ambiguous),
            (
              report.applied
                  ? 'Обновлено лицевых счетов'
                  : 'Лицевых счетов для записи',
              report.accounts,
            ),
            (report.applied ? 'Добавлено номеров' : 'Новых номеров', count),
            if (names > 0)
              (
                report.applied
                    ? 'ФИО добавлено к имеющимся номерам'
                    : 'ФИО для имеющихся номеров',
                names,
              ),
            if (report.autoConfirm) ...[
              (
                report.applied
                    ? 'Подтверждено автоматически'
                    : 'Будут подтверждены автоматически',
                confirmed,
              ),
              if (report.confirmationsOnly > 0)
                ('Из них только смена статуса', report.confirmationsOnly),
              ('Для ручной проверки', review),
            ],
          ])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(child: Text(text)),
                  Text(
                    _number.format(value),
                    style: theme.textTheme.titleSmall,
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          if (report.samples.isNotEmpty)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Примеры совпадений'),
              initiallyExpanded: !report.applied && report.samples.length <= 3,
              children: [
                for (final sample in report.samples)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${sample.address}, кв. ${sample.apartment}'),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          [
                            'Л/С ${sample.account}',
                            sample.maskedPhone,
                            if (DateTime.tryParse(sample.date) case final date?)
                              sampleDate.format(date),
                          ].join(' · '),
                        ),
                        Text(
                          sample.fromAccount
                              ? 'Телефон из лицевого счёта'
                              : sample.applicantFio.isEmpty
                              ? 'ФИО заявителя не указано'
                              : sample.applicantCount > 1
                              ? 'Заявители — ${sample.applicantFio}'
                              : 'Заявитель — ${sample.applicantFio}',
                        ),
                        if (sample.confirmationOnly)
                          Text(
                            report.applied
                                ? 'Изменён только статус'
                                : 'Изменится только статус',
                            style: theme.textTheme.labelMedium,
                          )
                        else if (sample.nameOnly)
                          Text(
                            sample.autoConfirmed
                                ? (report.applied
                                      ? 'ФИО дополнено'
                                      : 'ФИО будет дополнено')
                                : (report.applied
                                      ? 'Добавлено только ФИО'
                                      : 'Добавится только ФИО'),
                            style: theme.textTheme.labelMedium,
                          ),
                        if (report.autoConfirm)
                          Text(
                            sample.autoConfirmed
                                ? 'Совпали адрес и полное ФИО'
                                : 'Нужна ручная проверка',
                            style: theme.textTheme.labelMedium,
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 12),
          if (report.applied && confirmed > 0) ...[
            const Text(
              'Автоматически подтверждённые номера доступны в карточках лицевых счетов и досье. Они исключены из очереди ручной проверки.',
            ),
            const SizedBox(height: 8),
          ],
          if ((report.applied || !report.hasChanges) && review > 0) ...[
            const Text(
              'Для ручной проверки выберите «Лицевые счета» → «Проверить телефоны ГИС», затем нажмите на телефон в карточке счёта.',
            ),
            const SizedBox(height: 8),
          ],
          Text(
            !report.hasChanges
                ? 'Добавлять нечего. Счета не изменены.'
                : report.autoConfirm
                ? 'ФИО владельца счёта не меняется. $gisOwnerMatchHint'
                : 'ФИО заявителя из ГИС ЖКХ не подтверждает, кому принадлежит номер. ФИО владельца счёта не меняется. До проверки эти контакты не участвуют в автоматических рассылках.',
          ),
          const SizedBox(height: 12),
          if (!report.applied && report.hasChanges)
            FilledButton(
              onPressed: enabled ? () => _run(apply: true) : null,
              child: Text(switch ((confirmed, count, names)) {
                (> 0, 0, 0) =>
                  'Подтвердить по адресу и ФИО (${_number.format(confirmed)})',
                (> 0, _, _) => 'Сохранить и подтвердить совпадения',
                (_, _, 0) => 'Добавить номера (${_number.format(count)})',
                (_, 0, _) => 'Дополнить ФИО (${_number.format(names)})',
                _ => 'Добавить номера и дополнить ФИО',
              }, textAlign: TextAlign.center),
            ),
          TextButton(
            onPressed: _busy != null ? null : () => setState(_reset),
            child: Text(
              !report.applied && report.hasChanges
                  ? 'Отменить'
                  : 'Проверить другой файл',
            ),
          ),
        ],
      ),
    );
  }
}
