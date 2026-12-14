import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/database.dart';
import '../models/permission_key.dart';
import '../services/file_export_helper.dart';
import '../services/local_address_compare.dart';
import '../services/permission_service.dart';

class LocalAddressCompareScreen extends ConsumerStatefulWidget {
  const LocalAddressCompareScreen({
    super.key,
    this.filePickerOverride,
    this.compareApartments = false,
  });

  final Future<PlatformFile?> Function()? filePickerOverride;
  final bool compareApartments;

  @override
  ConsumerState<LocalAddressCompareScreen> createState() =>
      _LocalAddressCompareScreenState();
}

class _LocalAddressCompareScreenState
    extends ConsumerState<LocalAddressCompareScreen> {
  final _files = <(String, AddressTable)?>[null, null];
  late bool _apartments;
  bool _useHouses = false;
  bool _busy = false;
  bool _onlyIssues = false;
  List<LocalMatch> _results = [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _apartments = widget.compareApartments;
  }

  void _change(VoidCallback apply) {
    setState(() {
      apply();
      _results = [];
      _error = null;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (!mounted) return;
      _error = e is FormatException
          ? e.message
          : 'Не удалось обработать данные. Проверьте формат файла и доступ к хранилищу.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick(int index) => _run(() async {
    final file = widget.filePickerOverride == null
        ? (await FilePicker.pickFiles(
            type: FileType.custom,
            allowedExtensions: const ['csv', 'xlsx'],
            withData: true,
          ))?.files.singleOrNull
        : await widget.filePickerOverride!();
    if (file == null || !mounted) return;
    if (file.size > maxAddressFileBytes) {
      throw const FormatException('Файл больше 60 МБ');
    }
    final bytes = file.bytes ?? await file.xFile.readAsBytes();
    final parsed = await compute(readAddressTable, (file.name, bytes));
    if (mounted) _change(() => _files[index] = (file.name, parsed));
  });

  Future<List<String>> _houses() async {
    if (!ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.savedLocationRead)) {
      throw const FormatException('Нет права на просмотр домов');
    }
    final db = ref.read(databaseProvider);
    final t = db.savedLocations;
    final query = db.selectOnly(t)
      ..addColumns([t.name])
      ..where(t.isStub.equals(false));
    final names = await query
        .map((row) => row.read(t.name)?.trim() ?? '')
        .get();
    final houses = names.where((n) => n.isNotEmpty).toList();
    if (houses.isEmpty) {
      throw const FormatException(
        'В базе устройства нет домов. Скачайте их при подключении или выберите второй файл.',
      );
    }
    return houses;
  }

  Future<void> _compare() => _run(() async {
    // Сверка с домами временно игнорирует квартиры, сохраняя выбор для файлов.
    final apartments = !_useHouses && _apartments;
    final source = _files.first!.$2.addresses(apartments);
    final reference = _useHouses
        ? await _houses()
        : _files.last!.$2.addresses(apartments);
    if (source.isEmpty || reference.isEmpty) {
      throw const FormatException('В списке нет адресов');
    }
    final accounts = apartments ? _files.last!.$2.accountNumbers : null;
    final results = await compute(
      (input) => compareLocalAddresses((
        input.$1,
        input.$2,
        input.$3,
      ), referenceAccounts: input.$4),
      (source, reference, apartments, accounts),
    );
    if (!mounted) return;
    if (_useHouses &&
        !ref
            .read(permissionStateProvider)
            .hasPermission(PermissionKey.savedLocationRead)) {
      return;
    }
    _results = results;
    _onlyIssues = false;
  });

  Future<void> _export() => _run(() async {
    final bytes = await compute(exportLocalMatches, _results);
    if (!mounted) return;
    final permissions = ref.read(permissionStateProvider);
    if (!permissions.hasPermission(PermissionKey.dataExport) ||
        (_useHouses &&
            !permissions.hasPermission(PermissionKey.savedLocationRead))) {
      throw const FormatException('Нет права на экспорт');
    }
    await FileExportHelper.exportBytes(
      bytes: bytes,
      fileName: 'Сверка адресов.csv',
      mimeType: 'text/csv;charset=utf-8',
    );
  });

  Widget _file(int index) {
    final file = _files[index];
    final table = file?.$2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        OutlinedButton.icon(
          key: ValueKey('local_file_$index'),
          onPressed: _busy ? null : () => _pick(index),
          icon: const Icon(Icons.file_open_outlined),
          label: Text(
            file?.$1 ?? (index == 0 ? 'Выбрать список' : 'Выбрать эталон'),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (table != null) ...[
          DropdownButton<int>(
            isExpanded: true,
            value: table.column,
            items: [
              for (int i = 0; i < table.width; i++)
                DropdownMenuItem(
                  value: i,
                  child: Text(
                    'Столбец ${i + 1} · ${table.rows.first.elementAtOrNull(i) ?? ""}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _busy ? null : (i) => _change(() => table.column = i!),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Первая строка содержит заголовки'),
            value: table.header,
            onChanged: _busy ? null : (v) => _change(() => table.header = v!),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canRead = perms.hasPermission(PermissionKey.savedLocationRead);
    final canCompare =
        _files.first != null && (_useHouses ? canRead : _files.last != null);
    final visible = _useHouses && !canRead ? const <LocalMatch>[] : _results;
    final issues = visible
        .where((r) => r.status != AddressMatch.equal)
        .toList();
    final shown = _onlyIssues ? issues : visible;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Сверка на устройстве')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 850),
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.all(16),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'CSV или первый видимый лист XLSX. В выгрузке ЛС ГИС ЖКХ используется лист «Помещения». Сверка учитывает улицу, дом, литеру, корпус и строение. Файлы останутся на устройстве.',
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Что проверяем',
                          style: theme.textTheme.titleMedium,
                        ),
                        _file(0),
                        const Divider(height: 28),
                        Text(
                          'С чем сравниваем',
                          style: theme.textTheme.titleMedium,
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('Второй файл'),
                              selected: !_useHouses,
                              onSelected: _busy
                                  ? null
                                  : (_) => _change(() => _useHouses = false),
                            ),
                            if (canRead)
                              ChoiceChip(
                                label: const Text('Дома на устройстве'),
                                selected: _useHouses,
                                onSelected: _busy
                                    ? null
                                    : (_) => _change(() => _useHouses = true),
                              ),
                          ],
                        ),
                        if (!_useHouses) ...[
                          _file(1),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Учитывать номер квартиры'),
                            subtitle: _apartments
                                ? const Text(
                                    'Укажите номер в обоих файлах в адресе или отдельном столбце.',
                                  )
                                : null,
                            value: _apartments,
                            onChanged: _busy
                                ? null
                                : (v) => _change(() => _apartments = v),
                          ),
                        ] else
                          const Text(
                            'Сверка по сохранённым домам, включая снятые с баланса. Номера квартир пропускаются.',
                          ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 12,
                          children: [
                            FilledButton.icon(
                              onPressed: _busy || !canCompare ? null : _compare,
                              icon: const Icon(Icons.compare_arrows),
                              label: const Text('Сверить адреса'),
                            ),
                            if (visible.isNotEmpty &&
                                perms.hasPermission(PermissionKey.dataExport))
                              TextButton.icon(
                                onPressed: _busy ? null : _export,
                                icon: const Icon(Icons.download_outlined),
                                label: const Text('Сохранить все строки в CSV'),
                              ),
                          ],
                        ),
                        if (_busy) const LinearProgressIndicator(),
                        if (_error != null)
                          Text(
                            _error!,
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        if (visible.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Text(
                            'Совпало ${visible.length - issues.length} из ${visible.length}',
                            style: theme.textTheme.titleMedium,
                          ),
                          FilterChip(
                            selected: _onlyIssues,
                            label: Text('Требуют проверки · ${issues.length}'),
                            onSelected: (v) => setState(() => _onlyIssues = v),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                SliverList.builder(
                  itemCount: shown.length,
                  itemBuilder: (_, i) {
                    final row = shown[i];
                    final match = row.status == AddressMatch.equal;
                    return ListTile(
                      leading: Icon(
                        match ? Icons.check_circle_outline : Icons.help_outline,
                        color: match
                            ? theme.colorScheme.primary
                            : theme.colorScheme.error,
                      ),
                      title: Text(
                        row.source.isEmpty ? 'Пустая строка' : row.source,
                      ),
                      subtitle: Text(
                        [
                          row.label,
                          if (row.reference.isNotEmpty) row.reference,
                        ].join(' · '),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
