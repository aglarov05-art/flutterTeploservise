import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../widgets/copyable_reasons.dart';
import '../widgets/ios_ui.dart';

/// Экран импорта XLS файла с лицевыми счетами и платёжными документами
class ImportXlsScreen extends ConsumerStatefulWidget {
  const ImportXlsScreen({super.key});

  @override
  ConsumerState<ImportXlsScreen> createState() => _ImportXlsScreenState();
}

class _ImportXlsScreenState extends ConsumerState<ImportXlsScreen> {
  String? _selectedFilePath;
  Uint8List? _selectedFileBytes;
  String? _selectedFileName;
  String? _selectedFile2Path;
  Uint8List? _selectedFile2Bytes;
  String? _selectedFile2Name;
  DateTime _selectedDate =
      DateTime(DateTime.now().year, DateTime.now().month, 1);
  bool _isImporting = false;
  Map<String, dynamic>? _importResult;
  String? _error;

  String _tariffService = 'auto';
  String _tariffServiceOdn = 'auto';
  String _updateMode = 'merge';
  int? _selectedBoilerHouseId;

  List<_BoilerHouseItem> _boilerHouses = [];
  bool _loadingBoilerHouses = true;

  @override
  void initState() {
    super.initState();
    _loadBoilerHouses();
  }

  Future<void> _loadBoilerHouses() async {
    try {
      final dio = ref.read(dioProvider);
      final response = await dio.get('/boiler-houses/', queryParameters: {
        'skip': 0,
        'limit': 500,
      });
      final list = (response.data as List)
          .map((e) => _BoilerHouseItem(
                id: e['id'] as int,
                address: e['address']?.toString() ?? '',
              ))
          .toList()
        ..sort((a, b) => a.address.compareTo(b.address));
      if (mounted) {
        setState(() {
          _boilerHouses = list;
          _loadingBoilerHouses = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingBoilerHouses = false);
    }
  }

  static const List<DropdownMenuItem<String>> _tariffServiceItems = [
    DropdownMenuItem(value: 'auto', child: Text('Определить автоматически')),
    DropdownMenuItem(value: 'off', child: Text('Не заводить тарифы')),
    DropdownMenuItem(value: 'maintenance', child: Text('Техобслуживание')),
    DropdownMenuItem(value: 'heating', child: Text('Отопление')),
    DropdownMenuItem(value: 'hot_water', child: Text('ГВС')),
    DropdownMenuItem(value: 'waste', child: Text('ТБО')),
    DropdownMenuItem(value: 'odn_electricity', child: Text('ОДН электричество')),
    DropdownMenuItem(value: 'odn_water', child: Text('ОДН вода')),
  ];

  Future<void> _pickFile() async {
    try {
      FilePickerResult? result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xls', 'xlsx'],
        withData: kIsWeb,
      );

      final picked = result?.files.single;
      if (picked != null && (kIsWeb ? picked.bytes != null : picked.path != null)) {
        setState(() {
          _selectedFilePath = kIsWeb ? null : picked.path;
          _selectedFileBytes = kIsWeb ? picked.bytes : null;
          _selectedFileName = picked.name;
          _importResult = null;
          _error = null;
        });
      }
    } catch (e) {
      setState(() => _error = 'Ошибка выбора файла: $e');
    }
  }

  Future<void> _pickFile2() async {
    try {
      FilePickerResult? result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xls', 'xlsx'],
        withData: kIsWeb,
      );

      final picked = result?.files.single;
      if (picked != null && (kIsWeb ? picked.bytes != null : picked.path != null)) {
        setState(() {
          _selectedFile2Path = kIsWeb ? null : picked.path;
          _selectedFile2Bytes = kIsWeb ? picked.bytes : null;
          _selectedFile2Name = picked.name;
          _importResult = null;
          _error = null;
        });
      }
    } catch (e) {
      setState(() => _error = 'Ошибка выбора второго файла: $e');
    }
  }

  Future<void> _selectPeriod() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime(2030, 12, 31),
      helpText: 'Выберите период (месяц)',
      fieldLabelText: 'Дата периода',
    );

    if (picked != null) {
      setState(() {
        _selectedDate = DateTime(picked.year, picked.month, 1);
      });
    }
  }

  Future<void> _startImport() async {
    if (_selectedFilePath == null && _selectedFileBytes == null) {
      setState(() => _error = 'Выберите XLS файл');
      return;
    }

    setState(() {
      _isImporting = true;
      _error = null;
      _importResult = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final periodStr =
          '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}-01';

      final formMap = <String, dynamic>{
        'file': _selectedFileBytes != null
            ? MultipartFile.fromBytes(
                _selectedFileBytes!,
                filename: _selectedFileName ?? 'import.xls',
              )
            : await MultipartFile.fromFile(
                _selectedFilePath!,
                filename: _selectedFileName ?? 'import.xls',
              ),
        'period_date': periodStr,
        'update_mode': _updateMode,
      };

      if (_selectedBoilerHouseId != null) {
        formMap['boiler_house_id'] = _selectedBoilerHouseId.toString();
      }

      if (_selectedFile2Path != null || _selectedFile2Bytes != null) {
        formMap['file2'] = _selectedFile2Bytes != null
            ? MultipartFile.fromBytes(
                _selectedFile2Bytes!,
                filename: _selectedFile2Name ?? 'import2.xlsx',
              )
            : await MultipartFile.fromFile(
                _selectedFile2Path!,
                filename: _selectedFile2Name ?? 'import2.xlsx',
              );
        formMap['tariff_service'] = _tariffService;
        formMap['tariff_service_odn'] = _tariffServiceOdn;
      }

      final formData = FormData.fromMap(formMap);

      final response = await dio.post(
        '/import/xls',
        data: formData,
        options: Options(
          contentType: 'multipart/form-data',
          receiveTimeout: const Duration(seconds: 120),
          sendTimeout: const Duration(seconds: 60),
        ),
      );

      if (response.statusCode == 200 && response.data != null) {
        final data = response.data is Map<String, dynamic>
            ? response.data as Map<String, dynamic>
            : <String, dynamic>{};

        if (data['status'] == 'success') {
          setState(() {
            _importResult = data;
            _isImporting = false;
          });
        } else {
          setState(() {
            _error = data['detail']?.toString() ?? 'Неизвестная ошибка импорта';
            _isImporting = false;
          });
        }
      } else {
        setState(() {
          _error = 'Ошибка сервера: ${response.statusCode}';
          _isImporting = false;
        });
      }
    } on DioException catch (e) {
      final data = e.response?.data;
      if (data is Map<String, dynamic> &&
          data['error_code'] == 'MISSING_DEPENDENCY') {
        setState(() => _isImporting = false);
        final packageName = data['package_name']?.toString() ?? 'xlrd';
        _showInstallDialog(packageName);
      } else {
        setState(() {
          _error = 'Ошибка: ${data is Map ? data['detail'] : e.message}';
          _isImporting = false;
        });
      }
    } catch (e) {
      setState(() {
        _error = 'Ошибка импорта: $e';
        _isImporting = false;
      });
    }
  }

  void _showInstallDialog(String packageName) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: IosSquircleIcon(
          icon: Icons.download_rounded,
          color: AppTheme.orange(ctx),
          size: 46,
        ),
        title: const Text('Зависимость не установлена'),
        content: Text(
          'На сервере отсутствует библиотека "$packageName".\n\nУстановить автоматически?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _installDependency(packageName);
            },
            icon: const Icon(Icons.install_desktop_rounded, size: 18),
            label: const Text('Установить'),
          ),
        ],
      ),
    );
  }

  Future<void> _installDependency(String packageName) async {
    setState(() {
      _isImporting = true;
      _error = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final formData = FormData.fromMap({'package_name': packageName});

      final response = await dio.post(
        '/import/install-dependency',
        data: formData,
        options: Options(receiveTimeout: const Duration(seconds: 130)),
      );

      if (response.statusCode == 200 && response.data?['status'] == 'success') {
        setState(() => _isImporting = false);
        if (!mounted) return;

        final retry = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            icon: IosSquircleIcon(
              icon: Icons.check_circle_rounded,
              color: AppTheme.green(ctx),
              size: 46,
            ),
            title: const Text('Установлено!'),
            content: Text(
                'Пакет "$packageName" успешно установлен.\n\nПовторить импорт?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Позже'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Повторить импорт'),
              ),
            ],
          ),
        );

        if (retry == true) {
          _startImport();
        }
      } else {
        setState(() {
          _error = 'Не удалось установить $packageName';
          _isImporting = false;
        });
      }
    } on DioException catch (e) {
      setState(() {
        _error = 'Ошибка установки: ${e.response?.data?['detail'] ?? e.message}';
        _isImporting = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Ошибка установки: $e';
        _isImporting = false;
      });
    }
  }

  Future<void> _showImportHistory() async {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        height: MediaQuery.of(ctx).size.height * 0.72,
        decoration: BoxDecoration(
          color: Theme.of(ctx).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppTheme.sheetCornerRadius),
          ),
        ),
        child: FutureBuilder<Response>(
          future: ref.read(dioProvider).get('/import/history'),
          builder: (ctx, snap) {
            final cs = Theme.of(ctx).colorScheme;
            return Column(
              children: [
                const IosSheetHeader(
                  title: 'История импортов',
                  icon: Icons.history_rounded,
                  iconColor: AppTheme.systemMint,
                ),
                Expanded(
                  child: snap.connectionState == ConnectionState.waiting
                      ? const Center(child: CircularProgressIndicator())
                      : snap.hasError
                          ? IosEmptyState(
                              icon: Icons.error_outline_rounded,
                              iconColor: AppTheme.red(ctx),
                              title: 'Ошибка загрузки',
                              subtitle: '${snap.error}',
                            )
                          : Builder(builder: (_) {
                              final items = (snap.data?.data as List? ?? [])
                                  .cast<Map<String, dynamic>>();
                              if (items.isEmpty) {
                                return const IosEmptyState(
                                  icon: Icons.history_rounded,
                                  iconColor: AppTheme.systemMint,
                                  title: 'Импортов ещё не было',
                                );
                              }
                              return ListView.separated(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 10, 16, 20),
                                itemCount: items.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 8),
                                itemBuilder: (_, i) {
                                  final row = items[i];
                                  final period =
                                      row['period_date']?.toString() ?? '—';
                                  final source =
                                      row['import_source']?.toString() ??
                                          'Без источника';
                                  final count = row['documents_count'] ?? 0;
                                  final updated =
                                      row['last_updated']?.toString();
                                  final updatedShort = updated != null &&
                                          updated.length >= 16
                                      ? updated
                                          .substring(0, 16)
                                          .replaceFirst('T', ' ')
                                      : (updated ?? '');
                                  return IosGlassCard(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 10),
                                    child: Row(
                                      children: [
                                        const IosSquircleIcon(
                                          icon: Icons.description_outlined,
                                          color: AppTheme.systemMint,
                                          size: 34,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                source,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w600,
                                                  color: cs.onSurface,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                'Период: $period${updatedShort.isNotEmpty ? ' · $updatedShort' : ''}',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: cs.onSurface
                                                      .withAlpha(140),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        IosStatusPill(
                                          label: '$count док.',
                                          color: AppTheme.systemMint,
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              );
                            }),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    const months = [
      '',
      'Январь',
      'Февраль',
      'Март',
      'Апрель',
      'Май',
      'Июнь',
      'Июль',
      'Август',
      'Сентябрь',
      'Октябрь',
      'Ноябрь',
      'Декабрь',
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Импорт XLS'),
        actions: [
          IosCircleIconButton(
            icon: Icons.history_rounded,
            tooltip: 'История импортов',
            onPressed: _showImportHistory,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Шаг 1: Выбор файла
                IosGlassCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.file_upload_outlined,
                            color: accent,
                            size: 34,
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Text(
                              '1. Выберите XLS файл',
                              style: TextStyle(
                                  fontSize: 16.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Формат: файл с данными лицевых счетов и платёжных документов (например baosna0826.XLS)',
                        style: TextStyle(
                            fontSize: 13, color: cs.onSurface.withAlpha(145)),
                      ),
                      const SizedBox(height: 14),
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: FilledButton.icon(
                          onPressed: _isImporting ? null : _pickFile,
                          icon: const Icon(Icons.folder_open_rounded),
                          label: Text(_selectedFileName ?? 'Выбрать файл'),
                        ),
                      ),
                      if (_selectedFileName != null) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Icon(Icons.check_circle_rounded,
                                color: green, size: 17),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _selectedFileName!,
                                style: TextStyle(
                                    color: green, fontWeight: FontWeight.w600),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Шаг 1.5: Второй файл (необязательный)
                IosGlassCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.file_copy_outlined,
                            color: AppTheme.systemPurple,
                            size: 34,
                          ),
                          SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Второй файл (необязательно)',
                              style: TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Файл детализации оплат (2BD9GISTOODN.xlsx). '
                        'Содержит тарифы, периоды, суммы оплат и ОДН.',
                        style: TextStyle(
                            fontSize: 13, color: cs.onSurface.withAlpha(145)),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        height: 44,
                        child: OutlinedButton.icon(
                          onPressed: _isImporting ? null : _pickFile2,
                          icon: const Icon(Icons.folder_open_rounded),
                          label: Text(_selectedFile2Name ?? 'Выбрать файл'),
                        ),
                      ),
                      if (_selectedFile2Name != null) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            const Icon(Icons.check_circle_rounded,
                                color: AppTheme.systemPurple, size: 17),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _selectedFile2Name!,
                                style: const TextStyle(
                                  color: AppTheme.systemPurple,
                                  fontWeight: FontWeight.w600,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            IosCircleIconButton(
                              icon: Icons.close_rounded,
                              size: 30,
                              iconSize: 16,
                              tooltip: 'Удалить файл',
                              onPressed: () => setState(() {
                                _selectedFile2Path = null;
                                _selectedFile2Bytes = null;
                                _selectedFile2Name = null;
                              }),
                            ),
                          ],
                        ),
                        const Divider(height: 24),
                        const Row(
                          children: [
                            Icon(Icons.price_change_outlined,
                                color: AppTheme.systemPurple, size: 20),
                            SizedBox(width: 8),
                            Expanded(
                              child: Text('Тарифы из файла',
                                  style: TextStyle(fontWeight: FontWeight.w700)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Тарифы заводятся только по домам, привязанным к '
                          'котельным. «Определить автоматически» — услуга '
                          'вычисляется по начислениям (площадь × тариф).',
                          style: TextStyle(
                              fontSize: 12, color: cs.onSurface.withAlpha(145)),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: _tariffService,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Колонка «tarif»',
                            isDense: true,
                          ),
                          items: _tariffServiceItems,
                          onChanged: _isImporting
                              ? null
                              : (v) =>
                                  setState(() => _tariffService = v ?? 'auto'),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: _tariffServiceOdn,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Колонка «tarif_odn»',
                            isDense: true,
                          ),
                          items: _tariffServiceItems,
                          onChanged: _isImporting
                              ? null
                              : (v) => setState(
                                  () => _tariffServiceOdn = v ?? 'auto'),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Шаг 2: Выбор периода
                IosGlassCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.calendar_today_rounded,
                            color: AppTheme.systemIndigo,
                            size: 34,
                          ),
                          const SizedBox(width: 12),
                          const Text(
                            '2. Укажите период',
                            style: TextStyle(
                                fontSize: 16.5, fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'За какой месяц/год данные в файле?',
                        style: TextStyle(
                            fontSize: 13, color: cs.onSurface.withAlpha(145)),
                      ),
                      const SizedBox(height: 14),
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: OutlinedButton.icon(
                          onPressed: _isImporting ? null : _selectPeriod,
                          icon: const Icon(Icons.edit_calendar_rounded),
                          label: Text(
                            '${months[_selectedDate.month]} ${_selectedDate.year}',
                            style: const TextStyle(fontSize: 15.5),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Шаг 3: Существующие лицевые счета
                IosGlassCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.merge_type_rounded,
                            color: AppTheme.orange(context),
                            size: 34,
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Text(
                              '3. Существующие лицевые счета',
                              style: TextStyle(
                                  fontSize: 16.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Счёт ищется по номеру, затем по дому и квартире. '
                        'Найденный счёт не дублируется.',
                        style: TextStyle(
                            fontSize: 13, color: cs.onSurface.withAlpha(145)),
                      ),
                      const SizedBox(height: 6),
                      RadioGroup<String>(
                        groupValue: _updateMode,
                        onChanged: (v) {
                          if (!_isImporting) {
                            setState(() => _updateMode = v ?? 'merge');
                          }
                        },
                        child: const Column(
                          children: [
                            RadioListTile<String>(
                              value: 'merge',
                              contentPadding: EdgeInsets.zero,
                              title: Text('Дополнить пустые поля'),
                              subtitle: Text('Ваши данные не затираются'),
                            ),
                            RadioListTile<String>(
                              value: 'full',
                              contentPadding: EdgeInsets.zero,
                              title: Text('Обновить поля из файла'),
                            ),
                            RadioListTile<String>(
                              value: 'skip',
                              contentPadding: EdgeInsets.zero,
                              title: Text('Не трогать счета'),
                              subtitle: Text('Загрузить только начисления'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Шаг 4: Котельная
                IosGlassCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.local_fire_department_rounded,
                            color: AppTheme.red(context),
                            size: 34,
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Text(
                              '4. Котельная для новых домов',
                              style: TextStyle(
                                  fontSize: 16.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Если адрес из файла не найден в базе — будет создан '
                        'новый дом. Выберите котельную, к которой привязать '
                        'такие дома. Без привязки тарифы не заведутся.',
                        style: TextStyle(
                            fontSize: 13, color: cs.onSurface.withAlpha(145)),
                      ),
                      const SizedBox(height: 14),
                      if (_loadingBoilerHouses)
                        const Center(
                          child: SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      else
                        DropdownButtonFormField<int?>(
                          initialValue: _selectedBoilerHouseId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Котельная',
                            isDense: true,
                          ),
                          items: [
                            DropdownMenuItem<int?>(
                              value: null,
                              child: Text('Не привязывать',
                                  style: TextStyle(
                                      color: cs.onSurface.withAlpha(135))),
                            ),
                            ..._boilerHouses.map((bh) => DropdownMenuItem<int?>(
                                  value: bh.id,
                                  child: Text(bh.address,
                                      overflow: TextOverflow.ellipsis),
                                )),
                          ],
                          onChanged: _isImporting
                              ? null
                              : (v) =>
                                  setState(() => _selectedBoilerHouseId = v),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // Кнопка импорта
                SizedBox(
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: _isImporting ||
                            (_selectedFilePath == null &&
                                _selectedFileBytes == null)
                        ? null
                        : _startImport,
                    icon: _isImporting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.cloud_upload_rounded),
                    label: Text(
                      _isImporting ? 'Импортирую...' : 'Начать импорт',
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),

                // Ошибка
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  IosGlassCard(
                    tintColor: red,
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(Icons.error_outline_rounded, color: red),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _error!,
                            style: TextStyle(color: red, fontSize: 13.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                // Результат
                if (_importResult != null) ...[
                  const SizedBox(height: 16),
                  _buildResultCard(context),
                  if (_importResult!['statistics_2bd9'] != null) ...[
                    const SizedBox(height: 12),
                    _build2bd9ResultCard(context),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResultCard(BuildContext context) {
    final stats = _importResult!['statistics'] as Map<String, dynamic>?;
    if (stats == null) return const SizedBox.shrink();

    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final errors = (stats['errors'] as List?)?.cast<String>() ?? [];

    return IosGlassCard(
      tintColor: green,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                  icon: Icons.check_circle_rounded, color: green, size: 34),
              const SizedBox(width: 12),
              Text(
                'Импорт завершён!',
                style: TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w700, color: green),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildStatRow('Всего строк', stats['total_rows']),
          const Divider(height: 12),
          _buildStatRow('Лицевых счетов создано', stats['accounts_created'],
              color: accent),
          _buildStatRow('Лицевых счетов обновлено', stats['accounts_updated'],
              color: orange),
          if ((stats['accounts_matched_by_address'] ?? 0) != 0)
            _buildStatRow('  из них найдено по дому и квартире',
                stats['accounts_matched_by_address'],
                color: Colors.blueGrey),
          const Divider(height: 12),
          _buildStatRow(
              'Платёжных документов создано', stats['payment_docs_created'],
              color: accent),
          _buildStatRow(
              'Платёжных документов обновлено', stats['payment_docs_updated'],
              color: orange),
          if (errors.isNotEmpty) ...[
            const SizedBox(height: 12),
            CopyableReasons(title: 'Ошибки', items: errors, accent: red),
          ],
        ],
      ),
    );
  }

  Widget _build2bd9ResultCard(BuildContext context) {
    final stats = _importResult!['statistics_2bd9'] as Map<String, dynamic>;
    final errors = (stats['errors'] as List?)?.cast<String>() ?? [];
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    return IosGlassCard(
      tintColor: AppTheme.systemPurple,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              IosSquircleIcon(
                icon: Icons.file_copy_rounded,
                color: AppTheme.systemPurple,
                size: 34,
              ),
              SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Второй файл (детализация)',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.systemPurple,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildStatRow('Всего строк', stats['total_rows']),
          _buildStatRow('Импортировано', stats['imported'], color: accent),
          _buildStatRow('Обновлено', stats['updated'], color: orange),
          _buildStatRow('Без счёта', stats['skipped_no_account'], color: red),
          ..._buildTariffBlock(context, stats['tariffs']),
          if (errors.isNotEmpty) ...[
            const SizedBox(height: 8),
            CopyableReasons(title: 'Ошибки', items: errors, accent: red),
          ],
        ],
      ),
    );
  }

  static const Map<String, String> _serviceLabels = {
    'maintenance': 'Техобслуживание',
    'heating': 'Отопление',
    'hot_water': 'ГВС',
    'waste': 'ТБО',
    'odn_electricity': 'ОДН электричество',
    'odn_water': 'ОДН вода',
  };

  List<Widget> _buildTariffBlock(BuildContext context, dynamic raw) {
    if (raw is! Map) return const [];
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final tariffs = raw.cast<String, dynamic>();

    final error = tariffs['error'];
    if (error != null) {
      return [
        const Divider(height: 18),
        Text('Тарифы не записаны: $error',
            style: TextStyle(fontSize: 12.5, color: red)),
      ];
    }

    final byService =
        (tariffs['by_service'] as Map?)?.cast<String, dynamic>() ?? {};
    final created = tariffs['created'] ?? 0;
    final updated = tariffs['updated'] ?? 0;
    final keptManual = tariffs['kept_manual'] ?? 0;
    final closed = tariffs['closed_previous'] ?? 0;
    final conflicts = (tariffs['conflicts'] as List?)?.cast<String>() ?? [];
    final note = tariffs['note'];

    return [
      const Divider(height: 22),
      const Row(
        children: [
          Icon(Icons.price_change_outlined,
              color: AppTheme.systemPurple, size: 20),
          SizedBox(width: 8),
          Text('Тарифы', style: TextStyle(fontWeight: FontWeight.w700)),
        ],
      ),
      const SizedBox(height: 4),
      if (byService.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
            'Тарифы не заводились. Возможные причины: услуга не '
            'определилась, выбрано «Не заводить», или у домов нет '
            'привязки к котельной.',
            style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(145)),
          ),
        )
      else
        ...byService.entries.map((e) => _buildStatRow(
              '  ${_serviceLabels[e.key] ?? e.key}',
              '${e.value} домов',
              color: AppTheme.systemPurple,
            )),
      if (created != 0) _buildStatRow('  Создано', created, color: green),
      if (updated != 0) _buildStatRow('  Обновлено', updated, color: orange),
      if (keptManual != 0)
        _buildStatRow('  Ваших сохранено', keptManual, color: Colors.blueGrey),
      if (closed != 0)
        _buildStatRow('  Закрыто прошлых', closed, color: Colors.blueGrey),
      _buildStatRow('  Домов в котельных', tariffs['houses_linked'] ?? 0),
      if (note != null) ...[
        const SizedBox(height: 4),
        Text('$note', style: TextStyle(fontSize: 11.5, color: orange)),
      ],
      if (conflicts.isNotEmpty)
        CopyableReasons(
          title: 'Разные ставки в файле',
          items: conflicts,
          accent: orange,
        ),
    ];
  }

  Widget _buildStatRow(String label, dynamic value, {Color? color}) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 13.5, color: cs.onSurface.withAlpha(195)))),
          Text(
            '${value ?? 0}',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: color ?? cs.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

/// Элемент списка котельных для dropdown.
class _BoilerHouseItem {
  final int id;
  final String address;
  const _BoilerHouseItem({required this.id, required this.address});
}
