import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import '../services/base_api_service.dart';
import '../widgets/copyable_reasons.dart';

/// Экран импорта XLS файла с лицевыми счетами и платежными документами
class ImportXlsScreen extends ConsumerStatefulWidget {
  const ImportXlsScreen({super.key});

  @override
  ConsumerState<ImportXlsScreen> createState() => _ImportXlsScreenState();
}

class _ImportXlsScreenState extends ConsumerState<ImportXlsScreen> {
  String? _selectedFilePath;
  String? _selectedFileName;
  String? _selectedFile2Path;
  String? _selectedFile2Name;
  DateTime _selectedDate = DateTime(DateTime.now().year, DateTime.now().month, 1);
  bool _isImporting = false;
  Map<String, dynamic>? _importResult;
  String? _error;

  /// Услуга для тарифов из второго файла. `auto` — определить по
  /// начислениям, `off` — не заводить, иначе код услуги.
  String _tariffService = 'auto';
  String _tariffServiceOdn = 'auto';

  /// Что делать с найденным лицевым счётом: `full` — обновить поля,
  /// `merge` — дополнить только пустые, `skip` — только начисления.
  /// Коды совпадают с `UPDATE_MODE_*` на бэкенде.
  String _updateMode = 'merge';

  /// Котельная для привязки НОВЫХ домов (null = без привязки).
  int? _selectedBoilerHouseId;

  /// Список котельных для dropdown.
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

  /// Варианты для обоих выпадающих списков. Коды должны совпадать с
  /// `_TARIFF_SERVICE_CHOICES` на бэкенде, иначе импорт ответит 400.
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
      );

      if (result != null && result.files.single.path != null) {
        setState(() {
          _selectedFilePath = result.files.single.path;
          _selectedFileName = result.files.single.name;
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
      );

      if (result != null && result.files.single.path != null) {
        setState(() {
          _selectedFile2Path = result.files.single.path;
          _selectedFile2Name = result.files.single.name;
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
    if (_selectedFilePath == null) {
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
      final file = File(_selectedFilePath!);
      final periodStr = '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}-01';
      
      final formMap = <String, dynamic>{
        'file': await MultipartFile.fromFile(
          file.path,
          filename: _selectedFileName ?? 'import.xls',
        ),
        'period_date': periodStr,
        'update_mode': _updateMode,
      };

      // Котельная для привязки новых домов
      if (_selectedBoilerHouseId != null) {
        formMap['boiler_house_id'] = _selectedBoilerHouseId.toString();
      }

      // Второй файл (необязательный)
      if (_selectedFile2Path != null) {
        final file2 = File(_selectedFile2Path!);
        formMap['file2'] = await MultipartFile.fromFile(
          file2.path,
          filename: _selectedFile2Name ?? 'import2.xlsx',
        );
        // Услуги для тарифов отправляем только со вторым файлом: без
        // него тарифов не будет, а лишние поля только путают лог.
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
      if (data is Map<String, dynamic> && data['error_code'] == 'MISSING_DEPENDENCY') {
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        icon: const Icon(Icons.download_rounded, size: 40, color: Colors.orange),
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
            icon: const Icon(Icons.install_desktop, size: 18),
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
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            icon: const Icon(Icons.check_circle, size: 40, color: Colors.green),
            title: const Text('Установлено!'),
            content: Text('Пакет "$packageName" успешно установлен.\n\nПовторить импорт?'),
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
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.7,
        child: FutureBuilder<Response>(
          future: ref.read(dioProvider).get('/import/history'),
          builder: (ctx, snap) {
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
                  child: Row(
                    children: [
                      const Icon(Icons.history, color: Colors.teal),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'История импортов',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: snap.connectionState == ConnectionState.waiting
                      ? const Center(child: CircularProgressIndicator())
                      : snap.hasError
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Text('Ошибка загрузки: ${snap.error}'),
                              ),
                            )
                          : Builder(builder: (_) {
                              final items = (snap.data?.data as List? ?? [])
                                  .cast<Map<String, dynamic>>();
                              if (items.isEmpty) {
                                return const Center(
                                  child: Text('Импортов ещё не было', style: TextStyle(color: Colors.grey)),
                                );
                              }
                              return ListView.separated(
                                padding: const EdgeInsets.all(12),
                                itemCount: items.length,
                                separatorBuilder: (_, _) => const Divider(height: 1),
                                itemBuilder: (_, i) {
                                  final row = items[i];
                                  final period = row['period_date']?.toString() ?? '—';
                                  final source = row['import_source']?.toString() ?? 'Без источника';
                                  final count = row['documents_count'] ?? 0;
                                  final updated = row['last_updated']?.toString();
                                  final updatedShort = updated != null && updated.length >= 16
                                      ? updated.substring(0, 16).replaceFirst('T', ' ')
                                      : (updated ?? '');
                                  return ListTile(
                                    dense: true,
                                    leading: CircleAvatar(
                                      backgroundColor: Colors.teal.withAlpha(30),
                                      child: const Icon(Icons.description_outlined, color: Colors.teal, size: 18),
                                    ),
                                    title: Text(source, maxLines: 1, overflow: TextOverflow.ellipsis),
                                    subtitle: Text('Период: $period${updatedShort.isNotEmpty ? ' · $updatedShort' : ''}'),
                                    trailing: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: Colors.teal.withAlpha(25),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        '$count док.',
                                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.teal),
                                      ),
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
    final theme = Theme.of(context);
    const months = [
      '', 'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь',
      'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь'
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Импорт XLS'),
        actions: [
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: 'История импортов',
            onPressed: _showImportHistory,
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Шаг 1: Выбор файла
            Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              elevation: 2,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.file_upload_outlined, color: theme.colorScheme.primary, size: 28),
                        const SizedBox(width: 12),
                        const Text('1. Выберите XLS файл', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Формат: файл с данными лицевых счетов и платежных документов (например baosna0826.XLS)',
                      style: TextStyle(fontSize: 13, color: Colors.grey),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      onPressed: _isImporting ? null : _pickFile,
                      icon: const Icon(Icons.folder_open),
                      label: Text(_selectedFileName ?? 'Выбрать файл'),
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                    if (_selectedFileName != null) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Icon(Icons.check_circle, color: Colors.green, size: 16),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _selectedFileName!,
                              style: const TextStyle(color: Colors.green, fontWeight: FontWeight.w500),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),

            // Шаг 1.5: Второй файл (необязательный)
            Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              elevation: 1,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.file_copy_outlined, color: Colors.deepPurple, size: 28),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text('Второй файл (необязательно)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Файл детализации оплат (2BD9GISTOODN.xlsx). '
                      'Содержит тарифы, периоды, суммы оплат и ОДН.',
                      style: TextStyle(fontSize: 13, color: Colors.grey),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _isImporting ? null : _pickFile2,
                      icon: const Icon(Icons.folder_open),
                      label: Text(_selectedFile2Name ?? 'Выбрать файл'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                    if (_selectedFile2Name != null) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Icon(Icons.check_circle, color: Colors.deepPurple, size: 16),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _selectedFile2Name!,
                              style: const TextStyle(color: Colors.deepPurple, fontWeight: FontWeight.w500),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () => setState(() {
                              _selectedFile2Path = null;
                              _selectedFile2Name = null;
                            }),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ],
                      ),
                      // Выбор услуги для тарифов — только когда второй
                      // файл выбран: без него тарифам взяться неоткуда.
                      const SizedBox(height: 16),
                      const Divider(height: 1),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Icon(Icons.price_change_outlined,
                              color: Colors.deepPurple, size: 20),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text('Тарифы из файла',
                                style: TextStyle(fontWeight: FontWeight.w600)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Тарифы заводятся только по домам, привязанным к '
                        'котельным. «Определить автоматически» — услуга '
                        'вычисляется по начислениям (площадь × тариф).',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: _tariffService,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Колонка «tarif»',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: _tariffServiceItems,
                        onChanged: _isImporting
                            ? null
                            : (v) => setState(() => _tariffService = v ?? 'auto'),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: _tariffServiceOdn,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Колонка «tarif_odn»',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: _tariffServiceItems,
                        onChanged: _isImporting
                            ? null
                            : (v) => setState(() => _tariffServiceOdn = v ?? 'auto'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),

            // Шаг 2: Выбор периода
            Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              elevation: 2,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.calendar_today, color: theme.colorScheme.primary, size: 28),
                        const SizedBox(width: 12),
                        const Text('2. Укажите период', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'За какой месяц/год данные в файле?',
                      style: TextStyle(fontSize: 13, color: Colors.grey),
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: _isImporting ? null : _selectPeriod,
                      icon: const Icon(Icons.edit_calendar),
                      label: Text(
                        '${months[_selectedDate.month]} ${_selectedDate.year}',
                        style: const TextStyle(fontSize: 16),
                      ),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),

            // Шаг 3: Что делать с уже существующими лицевыми счетами
            Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              elevation: 2,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.merge_type, color: theme.colorScheme.primary, size: 28),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text('3. Существующие лицевые счета',
                              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Счёт ищется по номеру, затем по дому и квартире. '
                      'Найденный счёт не дублируется.',
                      style: TextStyle(fontSize: 13, color: Colors.grey),
                    ),
                    RadioGroup<String>(
                      groupValue: _updateMode,
                      onChanged: (v) {
                        if (!_isImporting) setState(() => _updateMode = v ?? 'merge');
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
            ),
            const SizedBox(height: 16),

            // Шаг 4: Привязка к котельной
            Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              elevation: 2,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.local_fire_department,
                            color: theme.colorScheme.primary, size: 28),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text('4. Котельная для новых домов',
                              style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Если адрес из файла не найден в базе — будет создан '
                      'новый дом. Выберите котельную, к которой привязать '
                      'такие дома. Без привязки тарифы не заведутся.',
                      style: TextStyle(fontSize: 13, color: Colors.grey),
                    ),
                    const SizedBox(height: 16),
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
                        value: _selectedBoilerHouseId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Котельная',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          const DropdownMenuItem<int?>(
                            value: null,
                            child: Text('Не привязывать',
                                style: TextStyle(color: Colors.grey)),
                          ),
                          ..._boilerHouses.map((bh) =>
                              DropdownMenuItem<int?>(
                                value: bh.id,
                                child: Text(bh.address,
                                    overflow: TextOverflow.ellipsis),
                              )),
                        ],
                        onChanged: _isImporting
                            ? null
                            : (v) => setState(
                                () => _selectedBoilerHouseId = v),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),

            // Кнопка импорта
            ElevatedButton.icon(
              onPressed: _isImporting || _selectedFilePath == null ? null : _startImport,
              icon: _isImporting
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.cloud_upload),
              label: Text(
                _isImporting ? 'Импортирую...' : 'Начать импорт',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              style: ElevatedButton.styleFrom(
                minimumSize: const Size.fromHeight(56),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                backgroundColor: theme.colorScheme.primary,
                foregroundColor: theme.colorScheme.onPrimary,
              ),
            ),

            // Ошибка
            if (_error != null) ...[
              const SizedBox(height: 16),
              Card(
                color: Colors.red.shade50,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      const Icon(Icons.error_outline, color: Colors.red),
                      const SizedBox(width: 12),
                      Expanded(child: Text(_error!, style: const TextStyle(color: Colors.red))),
                    ],
                  ),
                ),
              ),
            ],

            // Результат
            if (_importResult != null) ...[
              const SizedBox(height: 16),
              _buildResultCard(),
              if (_importResult!['statistics_2bd9'] != null) ...[
                const SizedBox(height: 12),
                _build2bd9ResultCard(),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildResultCard() {
    final stats = _importResult!['statistics'] as Map<String, dynamic>?;
    if (stats == null) return const SizedBox.shrink();

    final errors = (stats['errors'] as List?)?.cast<String>() ?? [];

    return Card(
      color: Colors.green.shade50,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.check_circle, color: Colors.green, size: 28),
                const SizedBox(width: 12),
                const Text('Импорт завершён!', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.green)),
              ],
            ),
            const SizedBox(height: 16),
            _buildStatRow('Всего строк', stats['total_rows']),
            const Divider(height: 12),
            _buildStatRow('Лицевых счетов создано', stats['accounts_created'], color: Colors.blue),
            _buildStatRow('Лицевых счетов обновлено', stats['accounts_updated'], color: Colors.orange),
            if ((stats['accounts_matched_by_address'] ?? 0) != 0)
              _buildStatRow('  из них найдено по дому и квартире',
                  stats['accounts_matched_by_address'], color: Colors.blueGrey),
            const Divider(height: 12),
            _buildStatRow('Платежных документов создано', stats['payment_docs_created'], color: Colors.blue),
            _buildStatRow('Платежных документов обновлено', stats['payment_docs_updated'], color: Colors.orange),

            if (errors.isNotEmpty) ...[
              const SizedBox(height: 12),
              // Все строки с поиском и копированием: раньше показывались
              // первые 20, и при сотнях ошибок разобрать файл было нельзя.
              CopyableReasons(title: 'Ошибки', items: errors, accent: Colors.red),
            ],
          ],
        ),
      ),
    );
  }

  Widget _build2bd9ResultCard() {
    final stats = _importResult!['statistics_2bd9'] as Map<String, dynamic>;
    final errors = (stats['errors'] as List?)?.cast<String>() ?? [];

    return Card(
      color: Colors.deepPurple.shade50,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.file_copy, color: Colors.deepPurple, size: 28),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Второй файл (детализация)',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.deepPurple),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _buildStatRow('Всего строк', stats['total_rows']),
            _buildStatRow('Импортировано', stats['imported'], color: Colors.blue),
            _buildStatRow('Обновлено', stats['updated'], color: Colors.orange),
            _buildStatRow('Без счёта', stats['skipped_no_account'], color: Colors.red),

            ..._buildTariffBlock(stats['tariffs']),

            if (errors.isNotEmpty) ...[
              const SizedBox(height: 8),
              CopyableReasons(title: 'Ошибки', items: errors, accent: Colors.red),
            ],
          ],
        ),
      ),
    );
  }

  /// Итог по тарифам: за какие услуги и сколько домов.
  ///
  /// Показываем ИМЕННО услуги: жалоба была в том, что тарифы завелись
  /// за отопление вместо техобслуживания, и по прежнему отчёту
  /// («создано N») этого было не видно.
  static const Map<String, String> _serviceLabels = {
    'maintenance': 'Техобслуживание',
    'heating': 'Отопление',
    'hot_water': 'ГВС',
    'waste': 'ТБО',
    'odn_electricity': 'ОДН электричество',
    'odn_water': 'ОДН вода',
  };

  List<Widget> _buildTariffBlock(dynamic raw) {
    if (raw is! Map) return const [];
    final tariffs = raw.cast<String, dynamic>();

    final error = tariffs['error'];
    if (error != null) {
      return [
        const SizedBox(height: 8),
        const Divider(height: 1),
        const SizedBox(height: 8),
        Text('Тарифы не записаны: $error',
            style: const TextStyle(fontSize: 12, color: Colors.red)),
      ];
    }

    final byService = (tariffs['by_service'] as Map?)?.cast<String, dynamic>() ?? {};
    final created = tariffs['created'] ?? 0;
    final updated = tariffs['updated'] ?? 0;
    final keptManual = tariffs['kept_manual'] ?? 0;
    final closed = tariffs['closed_previous'] ?? 0;
    final conflicts = (tariffs['conflicts'] as List?)?.cast<String>() ?? [];
    final note = tariffs['note'];

    return [
      const SizedBox(height: 12),
      const Divider(height: 1),
      const SizedBox(height: 8),
      Row(
        children: const [
          Icon(Icons.price_change_outlined, color: Colors.deepPurple, size: 20),
          SizedBox(width: 8),
          Text('Тарифы', style: TextStyle(fontWeight: FontWeight.bold)),
        ],
      ),
      const SizedBox(height: 4),
      if (byService.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 4),
          child: Text(
            'Тарифы не заводились. Возможные причины: услуга не '
            'определилась, выбрано «Не заводить», или у домов нет '
            'привязки к котельной.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        )
      else
        ...byService.entries.map((e) => _buildStatRow(
              '  ${_serviceLabels[e.key] ?? e.key}',
              '${e.value} домов',
              color: Colors.deepPurple,
            )),
      if (created != 0) _buildStatRow('  Создано', created, color: Colors.green),
      if (updated != 0) _buildStatRow('  Обновлено', updated, color: Colors.orange),
      if (keptManual != 0)
        _buildStatRow('  Ваших сохранено', keptManual, color: Colors.blueGrey),
      if (closed != 0)
        _buildStatRow('  Закрыто прошлых', closed, color: Colors.blueGrey),
      _buildStatRow('  Домов в котельных', tariffs['houses_linked'] ?? 0),
      if (note != null) ...[
        const SizedBox(height: 4),
        Text('$note',
            style: const TextStyle(fontSize: 11, color: Colors.orange)),
      ],
      if (conflicts.isNotEmpty)
        CopyableReasons(
          title: 'Разные ставки в файле',
          items: conflicts,
          accent: Colors.orange,
        ),
    ];
  }

  Widget _buildStatRow(String label, dynamic value, {Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 14)),
          Text(
            '${value ?? 0}',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: color),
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
