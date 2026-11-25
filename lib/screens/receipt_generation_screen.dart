import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/file_export_helper.dart';
import '../utils/platform_info.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';

/// Экран генерации квитанций — аналог kvitadr, kvitban, pr_kvit из FoxPro.
/// Массовая генерация PDF квитанций по дому, по ЛС, с QR-кодами.
class ReceiptGenerationScreen extends ConsumerStatefulWidget {
  const ReceiptGenerationScreen({super.key});

  @override
  ConsumerState<ReceiptGenerationScreen> createState() =>
      _ReceiptGenerationScreenState();
}

class _ReceiptGenerationScreenState
    extends ConsumerState<ReceiptGenerationScreen> {
  List<Map<String, dynamic>> _allLocations = [];
  Map<String, dynamic>? _selectedLocation;
  String? _selectedPeriod;
  List<String> _periods = [];
  Map<String, dynamic> _stats = {};
  bool _isGenerating = false;
  String _generationType = 'by_house'; // by_house, by_account

  List<Map<String, dynamic>> _orgs = [];
  Map<String, dynamic>? _selectedOrg;
  List<Map<String, dynamic>> _templates = [];
  String _selectedTemplate = 'standard';

  final _accountIdCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadLocations();
    _loadPeriods();
    _loadOrgs();
    _loadTemplates();
  }

  Future<void> _loadTemplates() async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/receipts/templates');
      if (mounted && resp.data is List) {
        final list = (resp.data as List).cast<Map<String, dynamic>>();
        setState(() {
          _templates = list;
          if (list.isNotEmpty &&
              !list.any((t) => t['key'] == _selectedTemplate)) {
            _selectedTemplate = list.first['key']?.toString() ?? 'standard';
          }
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _accountIdCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadLocations() async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/locations/',
          queryParameters: {'limit': 1000, 'assigned_only': true});
      if (mounted) {
        final data = resp.data;
        List<Map<String, dynamic>> locs;
        if (data is List) {
          locs = List<Map<String, dynamic>>.from(data);
        } else if (data is Map && data.containsKey('items')) {
          locs = List<Map<String, dynamic>>.from(data['items']);
        } else {
          locs = [];
        }
        for (var loc in locs) {
          loc['address'] ??= loc['name'] ?? 'Дом #${loc['id']}';
        }
        locs.sort((a, b) =>
            (a['address'] as String).compareTo(b['address'] as String));
        setState(() {
          _allLocations = locs;
        });
      }
    } catch (e) {
      debugPrint('Error loading locations: $e');
    }
  }

  Future<void> _loadOrgs() async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/org-requisites/');
      if (mounted) {
        final list = List<Map<String, dynamic>>.from(resp.data);
        setState(() {
          _orgs = list;
          _selectedOrg = list.firstWhere(
            (o) => o['is_default'] == 1,
            orElse: () => list.isNotEmpty ? list.first : <String, dynamic>{},
          );
          if (_selectedOrg != null && _selectedOrg!.isEmpty) {
            _selectedOrg = null;
          }
        });
      }
    } catch (e) {
      debugPrint('Error loading orgs: $e');
    }
  }

  void _showHouseSearch() {
    final searchCtrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        List<Map<String, dynamic>> filtered = List.from(_allLocations);
        return StatefulBuilder(
          builder: (ctx, ss) {
            final accent = AppTheme.accent(ctx);
            final cs = Theme.of(ctx).colorScheme;
            return Container(
              height: MediaQuery.of(ctx).size.height * 0.76,
              decoration: BoxDecoration(
                color: Theme.of(ctx).scaffoldBackgroundColor,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AppTheme.sheetCornerRadius),
                ),
              ),
              child: Column(
                children: [
                  IosSheetHeader(
                    title: 'Выбор дома',
                    subtitle: '${filtered.length} домов (подключены к котельным)',
                    icon: Icons.apartment_rounded,
                    iconColor: accent,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                    child: IosSearchBar(
                      controller: searchCtrl,
                      hintText: 'Поиск дома...',
                      onChanged: (v) {
                        ss(() {
                          final query = v.toLowerCase();
                          filtered = _allLocations.where((loc) {
                            final addr =
                                (loc['address'] as String? ?? '').toLowerCase();
                            final name =
                                (loc['name'] as String? ?? '').toLowerCase();
                            return addr.contains(query) || name.contains(query);
                          }).toList();
                        });
                      },
                    ),
                  ),
                  Expanded(
                    child: filtered.isEmpty
                        ? const IosEmptyState(
                            icon: Icons.search_off_rounded,
                            title: 'Дома не найдены',
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                            itemCount: filtered.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 6),
                            itemBuilder: (_, i) {
                              final loc = filtered[i];
                              final isSelected = _selectedLocation != null &&
                                  _selectedLocation!['id'] == loc['id'];
                              return IosGlassCard(
                                tintColor: isSelected ? accent : null,
                                onTap: () {
                                  setState(() => _selectedLocation = loc);
                                  _loadStats();
                                  Navigator.pop(ctx);
                                },
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 11),
                                child: Row(
                                  children: [
                                    IosSquircleIcon(
                                      icon: Icons.apartment_rounded,
                                      color: isSelected
                                          ? accent
                                          : AppTheme.systemIndigo,
                                      size: 32,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            loc['address'] ?? '',
                                            style: TextStyle(
                                              fontSize: 14.5,
                                              fontWeight: isSelected
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                              color: cs.onSurface,
                                            ),
                                          ),
                                          if (loc['accounts_count'] != null)
                                            Text(
                                              '${loc['accounts_count']} Л/С',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color:
                                                    cs.onSurface.withAlpha(135),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    if (isSelected)
                                      Icon(Icons.check_circle_rounded,
                                          color: accent, size: 22),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _loadPeriods() async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/payment-documents/periods');
      if (mounted) {
        setState(() {
          _periods = List<String>.from(resp.data);
          if (_periods.isNotEmpty) _selectedPeriod = _periods.first;
        });
        _loadStats();
      }
    } catch (_) {}
  }

  Future<void> _loadStats() async {
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{};
      if (_selectedLocation != null) {
        params['location_id'] = _selectedLocation!['id'];
      }
      if (_selectedPeriod != null) params['period'] = _selectedPeriod;
      final resp = await dio.get('/receipts/stats', queryParameters: params);
      if (mounted) {
        setState(() => _stats = Map<String, dynamic>.from(resp.data));
      }
    } catch (_) {}
  }

  Future<void> _generateReceipts() async {
    setState(() => _isGenerating = true);

    try {
      final dio = ref.read(dioProvider);
      late Response resp;

      if (_generationType == 'by_account') {
        final accountId = _accountIdCtrl.text.trim();
        if (accountId.isEmpty) {
          _showError('Укажите номер лицевого счёта');
          return;
        }
        final params = <String, dynamic>{};
        if (_selectedPeriod != null) params['period'] = _selectedPeriod;
        if (_selectedOrg != null) params['org_id'] = _selectedOrg!['id'];
        resp = await dio.get(
          '/receipts/by-account/$accountId',
          queryParameters: params.isNotEmpty ? params : null,
          options: Options(
            responseType: ResponseType.bytes,
            receiveTimeout: const Duration(minutes: 5),
          ),
        );
      } else {
        if (_selectedLocation == null) {
          _showError('Выберите дом');
          return;
        }
        final params = <String, dynamic>{};
        if (_selectedPeriod != null) params['period'] = _selectedPeriod;
        if (_selectedOrg != null) params['org_id'] = _selectedOrg!['id'];
        resp = await dio.get(
          '/receipts/by-location/${_selectedLocation!['id']}',
          queryParameters: params.isNotEmpty ? params : null,
          options: Options(
            responseType: ResponseType.bytes,
            receiveTimeout: const Duration(minutes: 5),
          ),
        );
      }

      final filename = _generationType == 'by_account'
          ? 'receipt_${_accountIdCtrl.text}.pdf'
          : 'receipts_${_selectedLocation?['address'] ?? 'house'}.pdf';
      final safeName = filename.replaceAll(RegExp(r'[^\w\-. а-яА-ЯёЁ]'), '_');

      if (mounted) setState(() => _isGenerating = false);

      if (kIsWeb) {
        await FileExportHelper.exportBytes(
          bytes: Uint8List.fromList(resp.data as List<int>),
          fileName: safeName,
          mimeType: 'application/pdf',
          subject: 'Квитанции ЖКУ',
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Скачано: $safeName'),
              backgroundColor: AppTheme.green(context),
            ),
          );
        }
        return;
      }

      if (AppPlatform.isDesktop) {
        String downloadsPath;
        if (AppPlatform.isWindows) {
          downloadsPath = '${AppPlatform.environment('USERPROFILE')}\\Downloads';
        } else {
          downloadsPath = '${AppPlatform.environment('HOME')}/Downloads';
        }
        final outFile = File('$downloadsPath/$safeName');
        await outFile.writeAsBytes(resp.data);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Сохранено: ${outFile.path}'),
              backgroundColor: AppTheme.green(context),
              action: SnackBarAction(
                label: 'Открыть',
                textColor: Colors.white,
                onPressed: () {
                  if (AppPlatform.isWindows) {
                    Process.run('explorer', [outFile.path]);
                  } else if (AppPlatform.isMacOS) {
                    Process.run('open', [outFile.path]);
                  } else {
                    Process.run('xdg-open', [outFile.path]);
                  }
                },
              ),
            ),
          );
        }
      } else {
        final dir = await getTemporaryDirectory();
        final file = File('${dir.path}/$safeName');
        await file.writeAsBytes(resp.data);

        if (!mounted) return;
        final box = context.findRenderObject() as RenderBox?;
        final origin = box != null
            ? box.localToGlobal(Offset.zero) & box.size
            : const Rect.fromLTWH(0, 0, 100, 100);

        SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path)],
            subject: 'Квитанции ЖКУ',
            sharePositionOrigin: origin,
          ),
        );
      }
    } catch (e) {
      _showError('$e');
    } finally {
      if (mounted) setState(() => _isGenerating = false);
    }
  }

  void _showError(String msg) {
    if (mounted) {
      setState(() => _isGenerating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppTheme.red(context)),
      );
    }
  }

  static const _monthNames = [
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

  String _formatPeriod(String period) {
    try {
      final parts = period.split('-');
      final year = parts[0];
      final month = int.parse(parts[1]);
      return '${_monthNames[month]} $year';
    } catch (_) {
      return period;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Квитанции')),
      body: Center(
        child: IosAdaptiveBody(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              if (_stats.isNotEmpty) ...[
                _buildStatsCard(context),
                const SizedBox(height: 18),
              ],
              const IosSectionHeader('Тип формирования'),
              IosGlassCard(
                padding: const EdgeInsets.all(14),
                child: IosSegmentedControl<String>(
                  segments: const {
                    'by_house': 'По дому',
                    'by_account': 'По Л/С',
                  },
                  selected: _generationType,
                  onChanged: (v) => setState(() => _generationType = v),
                ),
              ),
              const SizedBox(height: 18),
              const IosSectionHeader('Параметры квитанции'),
              IosGlassCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: _selectedPeriod,
                      decoration: const InputDecoration(
                        labelText: 'Период',
                        prefixIcon: Icon(Icons.calendar_month_rounded),
                      ),
                      items: _periods
                          .map((p) => DropdownMenuItem(
                              value: p, child: Text(_formatPeriod(p))))
                          .toList(),
                      onChanged: (v) {
                        setState(() => _selectedPeriod = v);
                        _loadStats();
                      },
                    ),
                    const SizedBox(height: 12),
                    if (_orgs.isNotEmpty) ...[
                      DropdownButtonFormField<int>(
                        initialValue: _selectedOrg?['id'] as int?,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Организация',
                          prefixIcon: Icon(Icons.business_rounded),
                        ),
                        items: _orgs
                            .map((o) => DropdownMenuItem<int>(
                                  value: o['id'] as int,
                                  child: Text(o['org_name'] ?? 'Без имени',
                                      overflow: TextOverflow.ellipsis),
                                ))
                            .toList(),
                        onChanged: (v) {
                          setState(() => _selectedOrg =
                              _orgs.firstWhere((o) => o['id'] == v));
                        },
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (_templates.isNotEmpty) ...[
                      DropdownButtonFormField<String>(
                        initialValue: _selectedTemplate,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Шаблон квитанции',
                          prefixIcon: Icon(Icons.description_outlined),
                        ),
                        items: _templates
                            .map((t) => DropdownMenuItem<String>(
                                  value: t['key']?.toString() ?? 'standard',
                                  child: Text(
                                    '${t['label'] ?? t['key']} — ${t['description'] ?? ''}',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ))
                            .toList(),
                        onChanged: (v) {
                          if (v != null) setState(() => _selectedTemplate = v);
                        },
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (_generationType == 'by_house') ...[
                      InkWell(
                        onTap: _showHouseSearch,
                        borderRadius:
                            BorderRadius.circular(AppTheme.fieldCornerRadius),
                        child: InputDecorator(
                          decoration: const InputDecoration(
                            labelText: 'Дом',
                            prefixIcon: Icon(Icons.apartment_rounded),
                            suffixIcon: Icon(Icons.search_rounded),
                          ),
                          child: Text(
                            _selectedLocation != null
                                ? '${_selectedLocation!['address']}'
                                : 'Выберите дом (${_allLocations.length})',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: _selectedLocation != null
                                  ? cs.onSurface
                                  : cs.onSurface.withAlpha(115),
                            ),
                          ),
                        ),
                      ),
                    ] else ...[
                      TextField(
                        controller: _accountIdCtrl,
                        keyboardType: TextInputType.text,
                        decoration: const InputDecoration(
                          labelText: 'Номер лицевого счёта',
                          prefixIcon: Icon(Icons.credit_card_rounded),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 22),
              SizedBox(
                height: 52,
                child: FilledButton.icon(
                  onPressed: _isGenerating ? null : _generateReceipts,
                  icon: _isGenerating
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.picture_as_pdf_rounded, size: 22),
                  label: Text(
                    _isGenerating ? 'Формирование...' : 'Сформировать PDF',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatsCard(BuildContext context) {
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final total = _stats['total_accounts'] ?? 0;
    final withDebt = _stats['with_debt'] ?? 0;
    final totalDebt = (_stats['total_debt'] as num?)?.toDouble() ?? 0;

    return IosGlassCard(
      tintColor: accent,
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
      child: Row(
        children: [
          _statCol(context, '$total', 'Всего Л/С', accent),
          Container(width: 0.75, height: 38, color: AppTheme.glassBorder(context)),
          _statCol(context, '$withDebt', 'С задолж.', orange),
          Container(width: 0.75, height: 38, color: AppTheme.glassBorder(context)),
          _statCol(context, '${totalDebt.toStringAsFixed(0)} ₽', 'Общий долг',
              totalDebt > 0 ? red : AppTheme.green(context)),
        ],
      ),
    );
  }

  Widget _statCol(
      BuildContext context, String val, String label, Color color) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: Column(
        children: [
          Text(
            val,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 19,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: TextStyle(
              color: cs.onSurface.withAlpha(140),
              fontSize: 11.5,
            ),
          ),
        ],
      ),
    );
  }
}
