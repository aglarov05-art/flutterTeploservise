import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/realtime_event_bus.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/network_errors.dart';
import '../utils/offline_write.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_conflict_guard.dart';

/// Экран управления реквизитами организаций в стиле iOS 27.2.1 Liquid Glass.
class OrgRequisitesScreen extends ConsumerStatefulWidget {
  const OrgRequisitesScreen({super.key});

  @override
  ConsumerState<OrgRequisitesScreen> createState() =>
      _OrgRequisitesScreenState();
}

class _OrgRequisitesScreenState extends ConsumerState<OrgRequisitesScreen>
    with RealtimeScreenMixin<OrgRequisitesScreen> {
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      {'org_requisites'},
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
    );
  }

  int _liveRequest = 0;

  Future<void> _load({bool silent = false}) async {
    final load = ++_liveRequest;
    if (!silent) {
      setState(() {
        _isLoading = true;
        if (_items.isEmpty) {
          _error = null;
        }
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/org-requisites/');
      if (!mounted || load != _liveRequest) return;
      if (resp.statusCode == 200 && resp.data is List) {
        final rawList = resp.data as List;
        setState(() {
          _items = rawList
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          _error = null;
          _isLoading = false;
        });
      } else {
        final message = 'Неожиданный ответ сервера (${resp.statusCode})';
        setState(() {
          _error = message;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted || load != _liveRequest) return;
      final message = _formatApiError(e);
      if (_items.isNotEmpty) {
        setState(() => _isLoading = false);
        _showSnackBar(message, isError: true);
      } else {
        setState(() {
          _error = message;
          _isLoading = false;
        });
      }
    }
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor:
            isError ? AppTheme.red(context) : AppTheme.green(context),
      ),
    );
  }

  Future<void> _openForm(Map<String, dynamic>? existing) async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _OrgRequisitesFormDialog(existing: existing),
    );
    if (saved == true && mounted) {
      _showSnackBar(
        existing == null ? 'Реквизиты созданы' : 'Реквизиты сохранены',
      );
      _load();
    }
  }

  Future<void> _setDefault(Map<String, dynamic> item) async {
    try {
      final dio = ref.read(dioProvider);
      await dio.put(
        '/org-requisites/${item['id']}',
        data: {'is_default': 1},
        options: offlineWriteOptions(ifUnmodifiedSince: serverVersionOf(item)),
      );
      if (!mounted) return;
      _showSnackBar('Установлены реквизиты по умолчанию');
      _load();
    } catch (e) {
      _showSnackBar(_formatApiError(e), isError: true);
    }
  }

  Future<void> _delete(Map<String, dynamic> item) async {
    final id = item['id'];
    if (id is! int) return;
    final orgName = _str(item['org_name']);
    final ok = await showIosConfirmDialog(
      context,
      title: 'Удалить реквизиты?',
      message: orgName.isNotEmpty
          ? 'Реквизиты организации «$orgName» будут удалены безвозвратно.'
          : 'Реквизиты будут удалены безвозвратно.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!ok || !mounted) return;

    try {
      final dio = ref.read(dioProvider);
      await dio.delete('/org-requisites/$id');
      if (!mounted) return;
      _showSnackBar('Реквизиты удалены');
      _load();
    } catch (e) {
      _showSnackBar(_formatApiError(e), isError: true);
    }
  }

  Future<void> _copyRequisites(Map<String, dynamic> item) async {
    final text = _buildClipboardText(item);
    await Clipboard.setData(ClipboardData(text: text));
    _showSnackBar('Реквизиты скопированы в буфер обмена');
  }

  Future<void> _openExternalUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      _showSnackBar('Некорректная ссылка', isError: true);
      return;
    }
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        _showSnackBar('Не удалось открыть ссылку', isError: true);
      }
    } catch (_) {
      if (mounted) {
        _showSnackBar('Не удалось открыть ссылку', isError: true);
      }
    }
  }

  String _buildClipboardText(Map<String, dynamic> item) {
    final lines = <String>[];
    void addLine(String label, String value) {
      if (value.isNotEmpty) lines.add('$label: $value');
    }

    final orgName = _str(item['org_name']);
    if (orgName.isNotEmpty) lines.add(orgName);
    addLine('ИНН', _str(item['inn']));
    addLine('КПП', _str(item['kpp']));
    addLine('ОГРН', _str(item['ogrn']));
    addLine('Банк', _str(item['bank_name']));
    addLine('БИК', _str(item['bik']));
    addLine('Р/с', _str(item['account_number']));
    addLine('К/с', _str(item['corr_account']));

    final dirTitle = _str(item['director_title']);
    final dirName = _str(item['director_name']);
    if (dirName.isNotEmpty) {
      addLine(dirTitle.isNotEmpty ? dirTitle : 'Руководитель', dirName);
    }

    addLine('Телефон', _str(item['phone']));
    addLine('АДС', _str(item['emergency_phone']));
    addLine('E-mail', _str(item['public_email']));
    addLine('Режим работы', _str(item['working_hours']));
    addLine('Город', _str(item['city']));
    addLine('Юр. адрес', _str(item['address']));
    addLine('Страница организации', _str(item['public_requisites_url']));
    return lines.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final width = MediaQuery.sizeOf(context).width;
    final isWideAppBar = width >= 800;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Flexible(
              child: Text(
                'Реквизиты организаций',
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (!_isLoading && _items.isNotEmpty) ...[
              const SizedBox(width: 8),
              IosStatusPill(
                label: '${_items.length}',
                color: accent,
              ),
            ],
          ],
        ),
        actions: [
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _isLoading ? null : _load,
          ),
          const SizedBox(width: 8),
          if (isWideAppBar)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton.icon(
                onPressed: () => _openForm(null),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Добавить'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  shape: const StadiumBorder(),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: IosCircleIconButton(
                icon: Icons.add_rounded,
                tooltip: 'Добавить реквизиты',
                iconColor: accent,
                onPressed: () => _openForm(null),
              ),
            ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);

    if (_isLoading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null && _items.isEmpty) {
      return IosEmptyState(
        icon: Icons.cloud_off_rounded,
        iconColor: red,
        title: 'Не удалось загрузить реквизиты',
        subtitle: _error,
        action: FilledButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Повторить'),
        ),
      );
    }

    if (_items.isEmpty) {
      return IosEmptyState(
        icon: Icons.account_balance_rounded,
        iconColor: accent,
        title: 'Нет реквизитов',
        subtitle:
            'Добавьте банковские реквизиты организации для формирования квитанций и документов',
        action: FilledButton.icon(
          onPressed: () => _openForm(null),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Добавить реквизиты'),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final hPad = AppTheme.pageHorizontalPadding(width);
        final columns = width >= 1360
            ? 3
            : width >= 880
                ? 2
                : 1;
        final rowCount = (_items.length / columns).ceil();

        return RefreshIndicator(
          onRefresh: _load,
          child: IosAdaptiveBody(
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 28),
              itemCount: rowCount,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (ctx, index) {
                if (columns == 1) {
                  return _buildCard(ctx, _items[index]);
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (int col = 0; col < columns; col++) ...[
                      if (col > 0) const SizedBox(width: 12),
                      Expanded(
                        child: (index * columns + col) < _items.length
                            ? _buildCard(ctx, _items[index * columns + col])
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildCard(BuildContext context, Map<String, dynamic> item) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final isDefault = item['is_default'] == 1 || item['is_default'] == true;

    final orgName = _str(item['org_name']);
    final inn = _str(item['inn']);
    final kpp = _str(item['kpp']);
    final ogrn = _str(item['ogrn']);
    final bankName = _str(item['bank_name']);
    final bik = _str(item['bik']);
    final accountNumber = _str(item['account_number']);
    final corrAccount = _str(item['corr_account']);
    final dirTitle = _str(item['director_title']);
    final dirName = _str(item['director_name']);
    final cashierName = _str(item['cashier_name']);
    final city = _str(item['city']);
    final phone = _str(item['phone']);
    final address = _str(item['address']);
    final channelName = _str(item['channel_name']);
    final channelUrl = _str(item['channel_url']);
    final publicSlug = _str(item['public_slug']);
    final publicDescription = _strMultiline(item['public_description']);
    final workingHours = _str(item['working_hours']);
    final emergencyPhone = _str(item['emergency_phone']);
    final publicEmail = _str(item['public_email']);
    final publicRequisitesUrl = _str(item['public_requisites_url']).isNotEmpty
        ? _str(item['public_requisites_url'])
        : (publicSlug.isNotEmpty
            ? 'https://standart.teploservis05.ru/$publicSlug'
            : '');

    final idChips = <(String, String)>[
      if (inn.isNotEmpty) ('ИНН', inn),
      if (kpp.isNotEmpty) ('КПП', kpp),
      if (ogrn.isNotEmpty) ('ОГРН', ogrn),
    ];

    final bankRows = <(IconData, String, String, bool)>[
      if (bankName.isNotEmpty)
        (Icons.account_balance_wallet_rounded, 'Банк', bankName, false),
      if (bik.isNotEmpty) (Icons.numbers_rounded, 'БИК', bik, true),
      if (accountNumber.isNotEmpty)
        (Icons.account_balance_rounded, 'Р/с', accountNumber, true),
      if (corrAccount.isNotEmpty)
        (Icons.swap_horiz_rounded, 'К/с', corrAccount, true),
    ];

    final directorDisplay = dirName.isNotEmpty
        ? (dirTitle.isNotEmpty ? '$dirTitle · $dirName' : dirName)
        : '';

    final locationDisplay = _combineLocation(city, address);

    final contactRows = <(IconData, String, String)>[
      if (directorDisplay.isNotEmpty)
        (Icons.person_outline_rounded, 'Руководитель', directorDisplay),
      if (cashierName.isNotEmpty)
        (Icons.badge_outlined, 'Кассир', 'Кассир (для чеков) · $cashierName'),
      if (phone.isNotEmpty) (Icons.phone_outlined, 'Телефон', phone),
      if (emergencyPhone.isNotEmpty)
        (Icons.emergency_outlined, 'АДС', 'АДС: $emergencyPhone'),
      if (publicEmail.isNotEmpty)
        (Icons.email_outlined, 'E-mail', publicEmail),
      if (workingHours.isNotEmpty)
        (Icons.schedule_outlined, 'Режим работы', workingHours),
      if (locationDisplay.isNotEmpty)
        (Icons.location_on_outlined, 'Адрес', locationDisplay),
      if (publicDescription.isNotEmpty)
        (
          Icons.info_outline_rounded,
          'О компании',
          publicDescription.replaceAll('\n', ' '),
        ),
    ];

    final qrLinkRows = <(IconData, String, String, String?)>[
      if (channelUrl.isNotEmpty)
        (
          Icons.campaign_outlined,
          channelName.isNotEmpty ? channelName : 'Канал УК',
          channelUrl,
          channelUrl,
        ),
      if (publicRequisitesUrl.isNotEmpty)
        (
          Icons.qr_code_2_rounded,
          'Визитка и реквизиты УК',
          publicRequisitesUrl,
          publicRequisitesUrl,
        ),
    ];

    return IosGlassCard(
      tintColor: isDefault ? green : null,
      onTap: () => _openForm(item),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Шапка карточки
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IosSquircleIcon(
                icon: isDefault
                    ? Icons.star_rounded
                    : Icons.account_balance_rounded,
                color: isDefault ? green : accent,
                size: 40,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      orgName.isNotEmpty ? orgName : 'Без названия',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15.5,
                        letterSpacing: -0.2,
                        color: cs.onSurface,
                        height: 1.25,
                      ),
                    ),
                    if (isDefault) ...[
                      const SizedBox(height: 6),
                      IosStatusPill(
                        label: 'По умолчанию',
                        color: green,
                        showDot: true,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IosCircleIconButton(
                icon: Icons.copy_rounded,
                tooltip: 'Копировать реквизиты',
                size: 34,
                iconSize: 17,
                onPressed: () => _copyRequisites(item),
              ),
              const SizedBox(width: 6),
              IosCirclePopupMenuButton<String>(
                icon: Icons.more_horiz_rounded,
                tooltip: 'Действия',
                size: 34,
                iconSize: 18,
                onSelected: (action) {
                  if (action == 'edit') _openForm(item);
                  if (action == 'default' && item['id'] is int) {
                    _setDefault(item);
                  }
                  if (action == 'copy') _copyRequisites(item);
                  if (action == 'delete') _delete(item);
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'edit',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.edit_rounded),
                      title: Text('Редактировать'),
                    ),
                  ),
                  if (!isDefault)
                    PopupMenuItem(
                      value: 'default',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.star_rounded, color: green),
                        title: const Text('Сделать по умолчанию'),
                      ),
                    ),
                  PopupMenuItem(
                    value: 'copy',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.copy_rounded, color: accent),
                      title: const Text('Копировать реквизиты'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.delete_outline_rounded, color: red),
                      title: Text(
                        'Удалить',
                        style: TextStyle(
                          color: red,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),

          // Пилюли ИНН / КПП / ОГРН
          if (idChips.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final chip in idChips)
                  _RequisitePill(label: chip.$1, value: chip.$2),
              ],
            ),
          ],

          // Банковские реквизиты в стеклянном inset-блоке
          if (bankRows.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: AppTheme.glassBorder(context),
                  width: 0.7,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (int i = 0; i < bankRows.length; i++) ...[
                    _BankInfoRow(
                      icon: bankRows[i].$1,
                      label: bankRows[i].$2,
                      value: bankRows[i].$3,
                      tabular: bankRows[i].$4,
                    ),
                    if (i < bankRows.length - 1)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Divider(
                          height: 0.75,
                          thickness: 0.75,
                          color: AppTheme.glassBorder(context),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ],

          // Руководитель, телефон, адрес
          if (contactRows.isNotEmpty) ...[
            const SizedBox(height: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (int i = 0; i < contactRows.length; i++) ...[
                  if (i > 0) const SizedBox(height: 5),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1.5),
                        child: Icon(
                          contactRows[i].$1,
                          size: 15,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          contactRows[i].$3,
                          style: TextStyle(
                            fontSize: 13,
                            color: cs.onSurface.withAlpha(205),
                            height: 1.3,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ],

          // QR-ссылки в чеках (канал организации и публичная страница реквизитов)
          if (qrLinkRows.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: accent.withAlpha(14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: accent.withAlpha(55),
                  width: 0.7,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (int i = 0; i < qrLinkRows.length; i++) ...[
                    if (i > 0) const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(qrLinkRows[i].$1, size: 15, color: accent),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                qrLinkRows[i].$2,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                              Text(
                                qrLinkRows[i].$3,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: accent,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (qrLinkRows[i].$4 != null) ...[
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            tooltip: 'Открыть ссылку',
                            icon: Icon(Icons.open_in_new_rounded, color: accent),
                            onPressed: () => _openExternalUrl(qrLinkRows[i].$4!),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            tooltip: 'Копировать ссылку',
                            icon: Icon(Icons.copy_rounded, color: accent),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: qrLinkRows[i].$4!),
                              );
                              _showSnackBar('Ссылка скопирована');
                            },
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _combineLocation(String city, String address) {
    if (city.isEmpty) return address;
    if (address.isEmpty) return city;
    final cleanCity = city.replaceFirst(RegExp(r'^г\.?\s*', caseSensitive: false), '');
    if (cleanCity.isNotEmpty &&
        address.toLowerCase().contains(cleanCity.toLowerCase())) {
      return address;
    }
    return '$city, $address';
  }
}

class _RequisitePill extends StatelessWidget {
  final String label;
  final String value;

  const _RequisitePill({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: 0.7,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label ',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: cs.onSurfaceVariant,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _BankInfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final bool tabular;

  const _BankInfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.tabular = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 15, color: cs.onSurfaceVariant),
        ),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
              fontFeatures:
                  tabular ? const [FontFeature.tabularFigures()] : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// Диалог создания и редактирования реквизитов организации в стиле iOS 27.2.1.
class _OrgRequisitesFormDialog extends ConsumerStatefulWidget {
  final Map<String, dynamic>? existing;

  const _OrgRequisitesFormDialog({this.existing});

  @override
  ConsumerState<_OrgRequisitesFormDialog> createState() =>
      _OrgRequisitesFormDialogState();
}

class _OrgRequisitesFormDialogState
    extends ConsumerState<_OrgRequisitesFormDialog> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _orgNameCtrl;
  late final TextEditingController _innCtrl;
  late final TextEditingController _kppCtrl;
  late final TextEditingController _ogrnCtrl;
  late final TextEditingController _bankNameCtrl;
  late final TextEditingController _bikCtrl;
  late final TextEditingController _accountNumberCtrl;
  late final TextEditingController _corrAccountCtrl;
  late final TextEditingController _directorTitleCtrl;
  late final TextEditingController _directorNameCtrl;
  late final TextEditingController _cashierNameCtrl;
  late final TextEditingController _cityCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _addressCtrl;
  late final TextEditingController _channelNameCtrl;
  late final TextEditingController _channelUrlCtrl;
  late final TextEditingController _publicSlugCtrl;
  late final TextEditingController _publicDescriptionCtrl;
  late final TextEditingController _workingHoursCtrl;
  late final TextEditingController _emergencyPhoneCtrl;
  late final TextEditingController _publicEmailCtrl;

  late final List<TextEditingController> _allControllers;
  late String _initialSnapshot;

  LiveConflictController? _conflictCtrl;
  bool _suppressDirty = false;
  late final Map<String, TextEditingController> _fieldControllers;

  bool _isDirty = false;
  bool _isSaving = false;
  String? _submitError;

  bool get _isNew => widget.existing == null;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _orgNameCtrl = TextEditingController(text: _str(e?['org_name']));
    _innCtrl = TextEditingController(text: _str(e?['inn']));
    _kppCtrl = TextEditingController(text: _str(e?['kpp']));
    _ogrnCtrl = TextEditingController(text: _str(e?['ogrn']));
    _bankNameCtrl = TextEditingController(text: _str(e?['bank_name']));
    _bikCtrl = TextEditingController(text: _str(e?['bik']));
    _accountNumberCtrl =
        TextEditingController(text: _str(e?['account_number']));
    _corrAccountCtrl = TextEditingController(text: _str(e?['corr_account']));
    _directorTitleCtrl = TextEditingController(
      text: e?['director_title'] != null
          ? '${e!['director_title']}'
          : 'Генеральный директор',
    );
    _directorNameCtrl = TextEditingController(text: _str(e?['director_name']));
    _cashierNameCtrl = TextEditingController(text: _str(e?['cashier_name']));
    _cityCtrl = TextEditingController(
      text: e?['city'] != null ? '${e!['city']}' : 'г. Махачкала',
    );
    _phoneCtrl = TextEditingController(text: _str(e?['phone']));
    _addressCtrl = TextEditingController(text: _str(e?['address']));
    _channelNameCtrl = TextEditingController(text: _str(e?['channel_name']));
    _channelUrlCtrl = TextEditingController(text: _str(e?['channel_url']));
    _publicSlugCtrl = TextEditingController(text: _str(e?['public_slug']));
    _publicDescriptionCtrl =
        TextEditingController(text: _strMultiline(e?['public_description']));
    _workingHoursCtrl = TextEditingController(text: _str(e?['working_hours']));
    _emergencyPhoneCtrl =
        TextEditingController(text: _str(e?['emergency_phone']));
    _publicEmailCtrl = TextEditingController(text: _str(e?['public_email']));

    _fieldControllers = {
      'org_name': _orgNameCtrl,
      'inn': _innCtrl,
      'kpp': _kppCtrl,
      'ogrn': _ogrnCtrl,
      'bank_name': _bankNameCtrl,
      'bik': _bikCtrl,
      'account_number': _accountNumberCtrl,
      'corr_account': _corrAccountCtrl,
      'director_title': _directorTitleCtrl,
      'director_name': _directorNameCtrl,
      'cashier_name': _cashierNameCtrl,
      'city': _cityCtrl,
      'phone': _phoneCtrl,
      'address': _addressCtrl,
      'channel_name': _channelNameCtrl,
      'channel_url': _channelUrlCtrl,
      'public_slug': _publicSlugCtrl,
      'public_description': _publicDescriptionCtrl,
      'working_hours': _workingHoursCtrl,
      'emergency_phone': _emergencyPhoneCtrl,
      'public_email': _publicEmailCtrl,
    };

    _allControllers = _fieldControllers.values.toList();

    _initialSnapshot = _snapshot();
    for (final entry in _fieldControllers.entries) {
      entry.value.addListener(() {
        if (!_suppressDirty) {
          _conflictCtrl?.markDirty(entry.key);
          _handleFieldChange();
        }
      });
    }

    if (!_isNew && e?['id'] != null) {
      _conflictCtrl = LiveConflictController(
        entityType: 'org_requisites',
        reloadSnapshot: () async {
          final response = await ref.read(dioProvider).get('/org-requisites/');
          final row = (response.data as List).whereType<Map>()
              .where((row) => row['id'] == e['id']).firstOrNull;
          return row == null ? null : Map<String, dynamic>.from(row);
        },
        entityId: e!['id'],
        initialVersion: serverVersionOf(e),
        onSilentPatchCleanField: _applyCleanField,
        onAcceptServerData: _applyServerData,
        readCurrentValues: () => {
          for (final entry in _fieldControllers.entries)
            entry.key: entry.value.text,
        },
      )..attach(ref.read(realtimeEventBusProvider), ref: ref);
      _conflictCtrl!.addListener(_onConflictChanged);
    }
  }

  void _onConflictChanged() {
    if (mounted) setState(() {});
  }

  void _applyCleanField(String field, dynamic value) {
    final ctrl = _fieldControllers[field];
    if (ctrl == null || !mounted) return;
    _suppressDirty = true;
    try {
      ctrl.text = field == 'public_description'
          ? _strMultiline(value)
          : _str(value);
      _initialSnapshot = _snapshot();
    } finally {
      _suppressDirty = false;
    }
  }

  void _applyServerData(Map<String, dynamic> data) {
    if (!mounted) return;
    _suppressDirty = true;
    try {
      for (final entry in data.entries) {
        final ctrl = _fieldControllers[entry.key];
        if (ctrl != null) {
          ctrl.text = entry.key == 'public_description'
              ? _strMultiline(entry.value)
              : _str(entry.value);
        }
      }
      _initialSnapshot = _snapshot();
      setState(() {
        _isDirty = false;
        _submitError = null;
      });
    } finally {
      _suppressDirty = false;
    }
  }

  @override
  void dispose() {
    _conflictCtrl?.removeListener(_onConflictChanged);
    _conflictCtrl?.dispose();
    for (final ctrl in _allControllers) {
      ctrl.dispose();
    }
    super.dispose();
  }

  String _snapshot() => _allControllers.map((c) => c.text).join('\u0001');

  void _handleFieldChange() {
    final dirtyNow = _snapshot() != _initialSnapshot;
    if (dirtyNow != _isDirty) {
      setState(() => _isDirty = dirtyNow);
    }
  }

  Future<bool> _confirmLeave() async {
    if (!_isDirty) return true;
    return showIosConfirmDialog(
      context,
      title: 'Выйти без сохранения?',
      message: _isNew
          ? 'Введённые реквизиты организации не будут сохранены.'
          : 'Несохранённые изменения будут потеряны.',
      cancelLabel: 'Продолжить',
      confirmLabel: 'Выйти',
      isDestructive: true,
      barrierDismissible: false,
      icon: Icons.warning_amber_rounded,
    );
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    if (_conflictCtrl != null && !_conflictCtrl!.canSave) return;
    final valid = _formKey.currentState?.validate() ?? false;
    if (!valid) return;

    setState(() {
      _isSaving = true;
      _submitError = null;
    });

    final rawChannelUrl = _channelUrlCtrl.text.trim();
    final normalizedChannelUrl = rawChannelUrl.isEmpty
        ? ''
        : (RegExp(r'^https?://', caseSensitive: false).hasMatch(rawChannelUrl)
            ? rawChannelUrl
            : 'https://$rawChannelUrl');
    final normalizedSlug =
        _publicSlugCtrl.text.trim().toLowerCase().replaceAll('_', '-');

    final body = <String, dynamic>{
      'org_name': _orgNameCtrl.text.trim(),
      'bik': _bikCtrl.text.trim(),
      'account_number': _accountNumberCtrl.text.trim(),
      'inn': _innCtrl.text.trim(),
      'ogrn': _ogrnCtrl.text.trim(),
      'kpp': _kppCtrl.text.trim(),
      'bank_name': _bankNameCtrl.text.trim(),
      'corr_account': _corrAccountCtrl.text.trim(),
      'director_title': _directorTitleCtrl.text.trim(),
      'director_name': _directorNameCtrl.text.trim(),
      'cashier_name': _cashierNameCtrl.text.trim(),
      'city': _cityCtrl.text.trim(),
      'phone': _phoneCtrl.text.trim(),
      'address': _addressCtrl.text.trim(),
      'channel_name': _channelNameCtrl.text.trim(),
      'channel_url': normalizedChannelUrl,
      'public_slug': normalizedSlug,
      'public_description': _strMultiline(_publicDescriptionCtrl.text),
      'working_hours': _workingHoursCtrl.text.trim(),
      'emergency_phone': _emergencyPhoneCtrl.text.trim(),
      'public_email': _publicEmailCtrl.text.trim(),
    };

    try {
      final dio = ref.read(dioProvider);
      if (_isNew) {
        await dio.post('/org-requisites/', data: body);
      } else {
        final headers = _conflictCtrl?.buildConcurrencyHeaders();
        await dio.put(
          '/org-requisites/${widget.existing!['id']}',
          data: body,
          options: headers != null && headers.isNotEmpty
              ? Options(headers: headers)
              : null,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      if (_conflictCtrl != null && _conflictCtrl!.handleHttpConflict(e)) {
        setState(() {
          _isSaving = false;
          _submitError = null;
        });
        return;
      }
      setState(() {
        _isSaving = false;
        _submitError = _formatApiError(e);
      });
    }
  }

  String? _validateOrgName(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return 'Укажите название организации';
    if (v.length < 2) return 'Минимум 2 символа';
    return null;
  }

  static const Set<String> _reservedPublicSlugs = {
    'api',
    'jkh',
    'privacy',
    'support',
    'terms',
    'health',
    'aglarov',
    'tiles',
    'uploads',
    'canvaskit',
    'assets',
    'icons',
    'org',
    'ws',
    'static',
    'docs',
    'redoc',
    'openapi',
    'admin',
    'login',
    'register',
    'manifest',
    'version',
    'favicon',
    'robots',
    'sitemap',
  };

  String? _validateChannelUrl(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return null;
    if (v.length > 512) return 'Ссылка слишком длинная (максимум 512 символов)';
    if (RegExp(r'\s').hasMatch(v)) {
      return 'Ссылка не должна содержать пробелы';
    }
    final lower = v.toLowerCase();
    if (lower.startsWith('javascript:') ||
        lower.startsWith('data:') ||
        lower.startsWith('vbscript:')) {
      return 'Недопустимая схема ссылки. Используйте https://';
    }
    final hasScheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(v);
    if (hasScheme && !RegExp(r'^https?://', caseSensitive: false).hasMatch(v)) {
      return 'Поддерживаются только ссылки http:// или https://';
    }
    final normalized = hasScheme ? v : 'https://$v';
    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        uri.host.isEmpty ||
        !uri.host.contains('.') ||
        uri.host.startsWith('.') ||
        uri.host.endsWith('.')) {
      return 'Укажите корректную ссылку (например https://max.ru/...)';
    }
    return null;
  }

  String? _validatePublicSlug(String? value) {
    final v = (value ?? '').trim().toLowerCase().replaceAll('_', '-');
    if (v.isEmpty) return null;
    if (_reservedPublicSlugs.contains(v)) {
      return 'Адрес «$v» зарезервирован системой. Выберите другое имя.';
    }
    if (!RegExp(r'^[a-z0-9][a-z0-9-]{0,118}[a-z0-9]$').hasMatch(v)) {
      return 'От 2 до 120 символов: латиница, цифры и дефис «-»';
    }
    return null;
  }

  String? _validatePublicEmail(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return null;
    if (v.length > 120) return 'Максимум 120 символов';
    final emailRe = RegExp(
      r'^[a-zA-Z0-9а-яА-ЯёЁ._%+-]+@(?:[a-zA-Z0-9а-яА-ЯёЁ](?:[a-zA-Z0-9а-яА-ЯёЁ-]{0,61}[a-zA-Z0-9а-яА-ЯёЁ])?\.)+(?:[a-zA-Zа-яА-ЯёЁ]{2,24}|xn--[a-zA-Z0-9]{2,59})$',
    );
    if (!emailRe.hasMatch(v)) {
      return 'Укажите корректный адрес электронной почты';
    }
    return null;
  }

  String? _validateDigits(
    String? value, {
    required List<int> allowedLengths,
    required String label,
  }) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return null;
    if (!RegExp(r'^\d+$').hasMatch(v)) {
      return '$label: только цифры';
    }
    if (!allowedLengths.contains(v.length)) {
      final lenText = allowedLengths.length == 1
          ? '${allowedLengths.first} цифр'
          : '${allowedLengths.join(' или ')} цифр';
      return '$label: требуется $lenText (сейчас ${v.length})';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _isSaving) return;
        final navigator = Navigator.of(context);
        if (await _confirmLeave()) {
          navigator.pop(false);
        }
      },
      child: IosDialogShell(
        maxWidth: 740,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Шапка диалога
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
              child: Row(
                children: [
                  IosCircleIconButton(
                    icon: Icons.close_rounded,
                    tooltip: 'Закрыть',
                    onPressed: _isSaving
                        ? null
                        : () => Navigator.maybePop(context),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _isNew
                              ? 'Новые реквизиты'
                              : 'Редактировать реквизиты',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: cs.onSurface,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.25,
                          ),
                        ),
                        if (_isDirty) ...[
                          const SizedBox(height: 2),
                          Text(
                            'Есть изменения',
                            style: TextStyle(
                              color: orange,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: (_isSaving ||
                            (_conflictCtrl != null && !_conflictCtrl!.canSave))
                        ? null
                        : _submit,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(96, 36),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      shape: const StadiumBorder(),
                    ),
                    child: _isSaving
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: cs.onPrimary,
                            ),
                          )
                        : Text(
                            _isNew ? 'Создать' : 'Сохранить',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                  ),
                ],
              ),
            ),
            Divider(
              height: 0.75,
              thickness: 0.75,
              color: AppTheme.glassBorder(context),
            ),

            // Содержимое формы
            Flexible(
              child: LayoutBuilder(
                builder: (ctx, constraints) {
                  final isWideForm = constraints.maxWidth >= 560;
                  return SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                    child: Form(
                      key: _formKey,
                      autovalidateMode: AutovalidateMode.onUserInteraction,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_conflictCtrl != null)
                            LiveConflictBanner(
                              controller: _conflictCtrl!,
                              entityLabel: 'Реквизиты организации',
                            ),
                          if (_submitError != null)
                            IosGlassCard(
                              tintColor: red,
                              borderRadius: 16,
                              margin: const EdgeInsets.only(bottom: 14),
                              padding: const EdgeInsets.all(12),
                              child: Row(
                                children: [
                                  IosSquircleIcon(
                                    icon: Icons.error_outline_rounded,
                                    color: red,
                                    size: 30,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      _submitError!,
                                      style: TextStyle(
                                        color: red,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  IosCircleIconButton(
                                    icon: Icons.close_rounded,
                                    tooltip: 'Скрыть',
                                    size: 28,
                                    iconSize: 15,
                                    onPressed: () =>
                                        setState(() => _submitError = null),
                                  ),
                                ],
                              ),
                            ),

                          // Памятка: чьи реквизиты вводятся в каждый блок
                          IosGlassCard(
                            tintColor: AppTheme.accent(context),
                            borderRadius: 16,
                            margin: const EdgeInsets.only(bottom: 16),
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                IosSquircleIcon(
                                  icon: Icons.info_outline_rounded,
                                  color: AppTheme.accent(context),
                                  size: 32,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Чьи реквизиты заполнять',
                                        style: TextStyle(
                                          color: cs.onSurface,
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '• Раздел «Ваша организация» — ИНН, КПП, ОГРН вашей УК/РСО (получателя платежей), НЕ банка.\n'
                                        '• Раздел «Банк и счёт» — Название, БИК и К/с (30101…) принадлежат банку, а Р/с (40702…) — расчётный счёт вашей организации в этом банке.\n'
                                        '• Эти данные автоматически попадают в квитанции, QR-коды оплаты и претензии.',
                                        style: TextStyle(
                                          color: cs.onSurface.withAlpha(190),
                                          fontSize: 12,
                                          height: 1.4,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),

                          // Секция 1 — Ваша организация (получатель платежей)
                          const IosSectionHeader(
                            'Ваша организация (получатель платежей)',
                          ),
                          IosGlassCard(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              children: [
                                _buildInputField(
                                  controller: _orgNameCtrl,
                                  label: 'Название организации *',
                                  hint: 'ООО «Теплосервис»',
                                  helperText:
                                      'Получатель платежей в квитанциях и QR-кодах',
                                  icon: Icons.business_rounded,
                                  textInputAction: TextInputAction.next,
                                  validator: _validateOrgName,
                                ),
                                const SizedBox(height: 12),
                                _responsivePair(
                                  isWide: isWideForm,
                                  first: _buildInputField(
                                    controller: _innCtrl,
                                    label: 'ИНН организации',
                                    hint: '10 или 12 цифр',
                                    helperText:
                                        'ИНН вашей организации (не банка)',
                                    icon: Icons.badge_rounded,
                                    keyboardType: TextInputType.number,
                                    textInputAction: TextInputAction.next,
                                    inputFormatters: [
                                      _SoftDigitsFormatter(maxLength: 12),
                                    ],
                                    validator: (v) => _validateDigits(
                                      v,
                                      allowedLengths: const [10, 12],
                                      label: 'ИНН',
                                    ),
                                  ),
                                  second: _buildInputField(
                                    controller: _kppCtrl,
                                    label: 'КПП организации',
                                    hint: '9 цифр',
                                    helperText:
                                        'КПП вашей организации (для ИП — пусто)',
                                    icon: Icons.badge_outlined,
                                    keyboardType: TextInputType.number,
                                    textInputAction: TextInputAction.next,
                                    inputFormatters: [
                                      _SoftDigitsFormatter(maxLength: 9),
                                    ],
                                    validator: (v) => _validateDigits(
                                      v,
                                      allowedLengths: const [9],
                                      label: 'КПП',
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _buildInputField(
                                  controller: _ogrnCtrl,
                                  label: 'ОГРН / ОГРНИП организации',
                                  hint: '13 или 15 цифр',
                                  helperText:
                                      'Регистрационный номер вашей организации',
                                  icon: Icons.verified_rounded,
                                  keyboardType: TextInputType.number,
                                  textInputAction: TextInputAction.next,
                                  inputFormatters: [
                                    _SoftDigitsFormatter(maxLength: 15),
                                  ],
                                  validator: (v) => _validateDigits(
                                    v,
                                    allowedLengths: const [13, 15],
                                    label: 'ОГРН',
                                  ),
                                ),
                              ],
                            ),
                          ),

                          const SizedBox(height: 16),

                          // Секция 2 — Банк и счёт организации
                          const IosSectionHeader(
                            'Банк и расчётный счёт организации',
                          ),
                          IosGlassCard(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              children: [
                                _responsivePair(
                                  isWide: isWideForm,
                                  firstFlex: 3,
                                  secondFlex: 2,
                                  first: _buildInputField(
                                    controller: _bankNameCtrl,
                                    label: 'Название банка',
                                    hint: 'ПАО Сбербанк',
                                    helperText:
                                        'Банк, где открыт счёт вашей организации',
                                    icon: Icons.account_balance_wallet_rounded,
                                    textInputAction: TextInputAction.next,
                                  ),
                                  second: _buildInputField(
                                    controller: _bikCtrl,
                                    label: 'БИК банка',
                                    hint: '04… (9 цифр)',
                                    helperText: 'Код самого банка',
                                    icon: Icons.numbers_rounded,
                                    keyboardType: TextInputType.number,
                                    textInputAction: TextInputAction.next,
                                    inputFormatters: [
                                      _SoftDigitsFormatter(maxLength: 9),
                                    ],
                                    validator: (v) => _validateDigits(
                                      v,
                                      allowedLengths: const [9],
                                      label: 'БИК',
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _responsivePair(
                                  isWide: isWideForm,
                                  first: _buildInputField(
                                    controller: _accountNumberCtrl,
                                    label: 'Расчётный счёт организации (Р/с)',
                                    hint: '40702… (20 цифр)',
                                    helperText:
                                        'Счёт вашей организации для приёма оплат',
                                    icon: Icons.account_balance_rounded,
                                    keyboardType: TextInputType.number,
                                    textInputAction: TextInputAction.next,
                                    inputFormatters: [
                                      _SoftDigitsFormatter(maxLength: 20),
                                    ],
                                    validator: (v) => _validateDigits(
                                      v,
                                      allowedLengths: const [20],
                                      label: 'Р/с',
                                    ),
                                  ),
                                  second: _buildInputField(
                                    controller: _corrAccountCtrl,
                                    label: 'Корр. счёт банка (К/с)',
                                    hint: '30101… (20 цифр)',
                                    helperText:
                                        'Корреспондентский счёт самого банка',
                                    icon: Icons.swap_horiz_rounded,
                                    keyboardType: TextInputType.number,
                                    textInputAction: TextInputAction.next,
                                    inputFormatters: [
                                      _SoftDigitsFormatter(maxLength: 20),
                                    ],
                                    validator: (v) => _validateDigits(
                                      v,
                                      allowedLengths: const [20],
                                      label: 'К/с',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),

                          const SizedBox(height: 16),

                          // Секция 3 — Руководитель и контакты организации
                          const IosSectionHeader(
                            'Руководитель и контакты организации',
                          ),
                          IosGlassCard(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              children: [
                                _responsivePair(
                                  isWide: isWideForm,
                                  first: _buildInputField(
                                    controller: _directorTitleCtrl,
                                    label: 'Должность руководителя',
                                    hint: 'Генеральный директор',
                                    helperText:
                                        'Для подписи в претензиях и письмах',
                                    icon: Icons.work_outline_rounded,
                                    textInputAction: TextInputAction.next,
                                  ),
                                  second: _buildInputField(
                                    controller: _directorNameCtrl,
                                    label: 'ФИО руководителя',
                                    hint: 'Иванов Иван Иванович',
                                    helperText: 'Руководитель вашей организации',
                                    icon: Icons.person_outline_rounded,
                                    textInputAction: TextInputAction.next,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _buildInputField(
                                  controller: _cashierNameCtrl,
                                  label: 'ФИО кассира (для чеков, по желанию)',
                                  hint: 'Например: Иванова Мария Петровна',
                                  helperText:
                                      'Печатается в чеках и квитанциях. Оставьте пустым, чтобы не указывать кассира.',
                                  icon: Icons.badge_outlined,
                                  textInputAction: TextInputAction.next,
                                ),
                                const SizedBox(height: 12),
                                _responsivePair(
                                  isWide: isWideForm,
                                  first: _buildInputField(
                                    controller: _cityCtrl,
                                    label: 'Город организации',
                                    hint: 'г. Махачкала',
                                    icon: Icons.location_city_rounded,
                                    textInputAction: TextInputAction.next,
                                  ),
                                  second: _buildInputField(
                                    controller: _phoneCtrl,
                                    label: 'Телефон организации',
                                    hint: '+7 (999) 000-00-00',
                                    helperText:
                                        'Контактный телефон для жильцов в квитанции',
                                    icon: Icons.phone_outlined,
                                    keyboardType: TextInputType.phone,
                                    textInputAction: TextInputAction.next,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _buildInputField(
                                  controller: _addressCtrl,
                                  label: 'Юридический адрес организации',
                                  hint: 'ул. Ленина, д. 1, офис 10',
                                  helperText:
                                      'Адрес вашей организации (не банка)',
                                  icon: Icons.location_on_outlined,
                                  minLines: 1,
                                  maxLines: 2,
                                  textInputAction: TextInputAction.next,
                                ),
                              ],
                            ),
                          ),

                          const SizedBox(height: 16),

                          // Секция 4 — QR-коды в чеках и публичная страница реквизитов
                          const IosSectionHeader(
                            'QR-коды в чеках и канал организации',
                          ),
                          IosGlassCard(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _responsivePair(
                                  isWide: isWideForm,
                                  firstFlex: 2,
                                  secondFlex: 3,
                                  first: _buildInputField(
                                    controller: _channelNameCtrl,
                                    label: 'Название канала',
                                    hint: 'Например: Канал УК / Telegram',
                                    helperText:
                                        'Подпись под вторым QR-кодом в чеках',
                                    icon: Icons.campaign_outlined,
                                    textInputAction: TextInputAction.next,
                                  ),
                                  second: _buildInputField(
                                    controller: _channelUrlCtrl,
                                    label: 'Ссылка на канал',
                                    hint: 'https://max.ru/id500048586_biz',
                                    helperText:
                                        'Telegram, MAX или сайт — откроется по QR',
                                    icon: Icons.link_rounded,
                                    keyboardType: TextInputType.url,
                                    textInputAction: TextInputAction.next,
                                    validator: _validateChannelUrl,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _buildInputField(
                                  controller: _publicSlugCtrl,
                                  label:
                                      'Адрес страницы полных реквизитов (slug)',
                                  hint: 'Оставьте пустым для автогенерации',
                                  helperText:
                                      'Третий QR-код откроет страницу с полными реквизитами вашей УК',
                                  icon: Icons.qr_code_2_rounded,
                                  textInputAction: TextInputAction.done,
                                  validator: _validatePublicSlug,
                                ),
                                const SizedBox(height: 10),
                                AnimatedBuilder(
                                  animation: _publicSlugCtrl,
                                  builder: (ctx, _) {
                                    final slug = _publicSlugCtrl.text
                                        .trim()
                                        .toLowerCase()
                                        .replaceAll('_', '-');
                                    final previewUrl = slug.isNotEmpty
                                        ? 'https://standart.teploservis05.ru/$slug'
                                        : (_str(widget.existing?[
                                                    'public_requisites_url'])
                                                .isNotEmpty
                                            ? _str(widget.existing![
                                                'public_requisites_url'])
                                            : 'https://standart.teploservis05.ru/<авто-адрес>');
                                    final accent = AppTheme.accent(ctx);
                                    return Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 9,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppTheme.subtleFill(ctx),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: AppTheme.glassBorder(ctx),
                                          width: 0.7,
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'В каждом чеке автоматически печатаются 3 QR-кода (даже без долга):',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            '1. Кабинет жильца (персональный QR Л/С): https://standart.teploservis05.ru/jkh/?r=<токен>\n'
                                            '2. Канал организации (если указана ссылка выше)\n'
                                            '3. Визитка и реквизиты УК: $previewUrl',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: accent,
                                              height: 1.4,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                          ),

                          const SizedBox(height: 16),

                          // Секция 5 — Публичная страница-визитка организации
                          const IosSectionHeader(
                            'Публичная визитка организации (веб-страница)',
                          ),
                          IosGlassCard(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _responsivePair(
                                  isWide: isWideForm,
                                  first: _buildInputField(
                                    controller: _emergencyPhoneCtrl,
                                    label: 'Телефон АДС (аварийная служба)',
                                    hint: '+7 (8722) 91-12-12',
                                    helperText:
                                        'Выделяется на визитке в блоке экстренной связи',
                                    icon: Icons.emergency_outlined,
                                    keyboardType: TextInputType.phone,
                                    textInputAction: TextInputAction.next,
                                  ),
                                  second: _buildInputField(
                                    controller: _publicEmailCtrl,
                                    label: 'Официальная почта для обращений',
                                    hint: 'info@uk18.ru',
                                    helperText:
                                        'Отображается кликабельной ссылкой на странице УК',
                                    icon: Icons.email_outlined,
                                    keyboardType: TextInputType.emailAddress,
                                    textInputAction: TextInputAction.next,
                                    validator: _validatePublicEmail,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _buildInputField(
                                  controller: _workingHoursCtrl,
                                  label: 'Режим работы и часы приёма',
                                  hint: 'Пн–Пт 09:00–18:00, перерыв 13:00–14:00',
                                  helperText:
                                      'График работы офиса и приёма жильцов',
                                  icon: Icons.schedule_outlined,
                                  textInputAction: TextInputAction.next,
                                ),
                                const SizedBox(height: 12),
                                _buildInputField(
                                  controller: _publicDescriptionCtrl,
                                  label: 'О компании (описание для визитки)',
                                  hint:
                                      'Кратко расскажите о вашей УК/ТСН, опыте и услугах…',
                                  helperText:
                                      'Если оставить пустым — на странице отобразится аккуратный текст по умолчанию',
                                  icon: Icons.description_outlined,
                                  minLines: 2,
                                  maxLines: 5,
                                  keyboardType: TextInputType.multiline,
                                  textInputAction: TextInputAction.newline,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _responsivePair({
    required bool isWide,
    required Widget first,
    required Widget second,
    int firstFlex = 1,
    int secondFlex = 1,
  }) {
    if (!isWide) {
      return Column(
        children: [
          first,
          const SizedBox(height: 12),
          second,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: firstFlex, child: first),
        const SizedBox(width: 12),
        Expanded(flex: secondFlex, child: second),
      ],
    );
  }

  Widget _buildInputField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    String? helperText,
    TextInputType? keyboardType,
    TextInputAction? textInputAction,
    List<TextInputFormatter>? inputFormatters,
    String? Function(String?)? validator,
    int minLines = 1,
    int maxLines = 1,
  }) {
    final cs = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppTheme.fieldCornerRadius);

    return TextFormField(
      controller: controller,
      enabled: !_isSaving,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      inputFormatters: inputFormatters,
      validator: validator,
      minLines: minLines,
      maxLines: maxLines,
      style: TextStyle(
        fontSize: 14.5,
        color: cs.onSurface,
        fontFeatures: keyboardType == TextInputType.number
            ? const [FontFeature.tabularFigures()]
            : null,
      ),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helperText,
        helperMaxLines: 2,
        helperStyle: TextStyle(
          fontSize: 11.5,
          color: cs.onSurfaceVariant.withAlpha(185),
          height: 1.25,
        ),
        prefixIcon: Icon(icon, size: 19, color: cs.onSurfaceVariant),
        isDense: true,
        border: OutlineInputBorder(borderRadius: radius),
        enabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(
            color: AppTheme.glassBorder(context),
            width: 0.9,
          ),
        ),
      ),
    );
  }
}

/// Мягкий форматтер цифр: фильтрует ввод пользователя без поломки
/// уже сохранённых на сервере значений при открытии или редактировании.
class _SoftDigitsFormatter extends TextInputFormatter {
  final int maxLength;

  const _SoftDigitsFormatter({required this.maxLength});

  static final RegExp _digitsOnly = RegExp(r'^\d*$');
  static final RegExp _nonDigits = RegExp(r'\D');

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    // Если на сервере уже были нецифровые символы или длина больше лимита,
    // позволяем свободно редактировать и удалять без принудительной перезаписи.
    if (!_digitsOnly.hasMatch(oldValue.text) ||
        oldValue.text.length > maxLength) {
      return newValue;
    }
    final cleaned = newValue.text.replaceAll(_nonDigits, '');
    final truncated =
        cleaned.length > maxLength ? cleaned.substring(0, maxLength) : cleaned;
    final rawCursor =
        newValue.selection.extentOffset.clamp(0, newValue.text.length);
    final beforeCursor = newValue.text.substring(0, rawCursor);
    final cleanedBeforeCursor = beforeCursor.replaceAll(_nonDigits, '').length;
    final nextOffset = cleanedBeforeCursor.clamp(0, truncated.length);
    return TextEditingValue(
      text: truncated,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
  }
}

String _str(dynamic value) {
  if (value == null) return '';
  return '$value'
      .replaceAll('\r', '')
      .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]+'), '')
      .replaceAll(RegExp(r'[\t\n]+'), ' ')
      .trim();
}

String _strMultiline(dynamic value) {
  if (value == null) return '';
  final normalized = '$value'
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]+'), '');
  final lines = normalized
      .split('\n')
      .map((ln) => ln.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
      .toList();
  return lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}

String _formatApiError(Object error) {
  if (isNetworkError(error)) {
    return 'Нет связи с сервером. Проверьте подключение к сети.';
  }
  return ErrorMessageMapper.map(error);
}
