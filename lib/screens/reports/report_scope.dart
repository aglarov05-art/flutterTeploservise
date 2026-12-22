import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/base_api_service.dart';
import '../../services/tenant_service.dart';
import '../../utils/compact_house_address.dart';
import '../../utils/app_theme.dart';
import '../../widgets/ios_ui.dart';
import '../../utils/directory_search.dart';
import '../../widgets/document_house_options.dart';

const _balanceLabels = {
  'exclude': 'Исключить',
  'all': 'Все',
  'only': 'Только снятые',
};

/// В API location_id=0 означает счета без привязки. null снимает фильтр.
@immutable
class ReportScope {
  const ReportScope({
    this.locationId,
    this.locationName,
    this.boilerHouseId,
    this.boilerHouseName,
    this.offBalance = 'exclude',
  });

  final int? locationId;
  final String? locationName;
  final int? boilerHouseId;
  final String? boilerHouseName;
  final String offBalance;

  String get label {
    if (locationId == 0) return 'Без привязки к дому';
    if (locationId != null) return locationName ?? 'Дом №$locationId';
    if (boilerHouseId != null) {
      return 'Котельная · ${boilerHouseName ?? '№$boilerHouseId'}';
    }
    return 'Все дома';
  }

  String get balanceLabel => _balanceLabels[offBalance] ?? 'Исключить';

  String get balanceDescription => switch (offBalance) {
    'only' => 'Только снятые с баланса',
    'all' => 'Включая снятые с баланса',
    _ => 'Исключить снятые с баланса',
  };

  Map<String, dynamic> get query => {
    'location_id': ?locationId,
    if (locationId != 0) 'boiler_house_id': ?boilerHouseId,
    'off_balance': offBalance,
  };

  Map<String, dynamic> toJson() => {
    ...query,
    'location_name': ?locationName,
    'boiler_house_name': ?boilerHouseName,
  };

  factory ReportScope.fromJson(Map<String, dynamic> json) => ReportScope(
    locationId: (json['location_id'] as num?)?.toInt(),
    locationName: json['location_name'] as String?,
    boilerHouseId: (json['boiler_house_id'] as num?)?.toInt(),
    boilerHouseName: json['boiler_house_name'] as String?,
    offBalance: _balanceLabels.containsKey(json['off_balance'])
        ? json['off_balance'] as String
        : 'exclude',
  );
}

class ReportScopePicker extends ConsumerWidget {
  const ReportScopePicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final ReportScope value;
  final ValueChanged<ReportScope> onChanged;

  Future<void> _select(BuildContext context, WidgetRef ref) async {
    final hasRso = ref.read(currentOrganizationFunctionProvider).hasRso;
    try {
      final response = await ref
          .read(dioProvider)
          .get(reportHousePath, queryParameters: const {
            'skip': 0, 'limit': DocumentHouseOptions.pageSize,
          });
      if (!context.mounted) return;
      final data = response.data as Map;
      final result = await showModalBottomSheet<ReportScope>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        builder: (_) => _ObjectSheet(
          dio: ref.read(dioProvider),
          value: value,
          houses: (data['locations'] as List).cast<Map<String, dynamic>>(),
          boilers: hasRso
              ? (data['boiler_houses'] as List).cast<Map<String, dynamic>>()
              : const [],
        ),
      );
      if (result != null && context.mounted) onChanged(result);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось загрузить объекты. $error')),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final object = _field(
      context,
      'Объект',
      value.label,
      Icons.apartment_rounded,
      () => _select(context, ref),
    );
    final compact = MediaQuery.sizeOf(context).width < 520;
    final balance = PopupMenuButton<String>(
      tooltip: 'Снятые с баланса дома',
      initialValue: value.offBalance,
      itemBuilder: (_) => [
        for (final entry in _balanceLabels.entries)
          CheckedPopupMenuItem(
            checked: entry.key == value.offBalance,
            value: entry.key,
            child: Text(entry.value),
          ),
      ],
      onSelected: (key) {
        if (key == value.offBalance) return;
        onChanged(
          ReportScope.fromJson({...value.toJson(), 'off_balance': key}),
        );
      },
      child: _field(
        context,
        compact ? null : 'Снятые с баланса',
        compact ? value.balanceDescription : value.balanceLabel,
        Icons.balance,
        null,
      ),
    );
    if (compact) {
      return Column(
        children: [object, const SizedBox(height: 8), balance],
      );
    }
    return Row(
      children: [
        Expanded(flex: 5, child: object),
        const SizedBox(width: 8),
        Expanded(flex: 4, child: balance),
      ],
    );
  }

  Widget _field(
    BuildContext context,
    String? label,
    String text,
    IconData icon,
    VoidCallback? onTap,
  ) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: AppTheme.subtleFill(context),
          borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: AppTheme.accent(context)),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (label != null)
                    Text(label, style: const TextStyle(fontSize: 11)),
                  Text(
                    text,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                    maxLines: onTap == null ? null : 2,
                    overflow: onTap == null ? null : TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const Icon(Icons.unfold_more_rounded, size: 14),
          ],
        ),
      ),
    );
  }
}

class _ObjectSheet extends StatefulWidget {
  final Dio dio;
  const _ObjectSheet({
    required this.dio,
    required this.value,
    required this.houses,
    required this.boilers,
  });
  final ReportScope value;
  final List<Map<String, dynamic>> houses;
  final List<Map<String, dynamic>> boilers;

  @override
  State<_ObjectSheet> createState() => _ObjectSheetState();
}

class _ObjectSheetState extends State<_ObjectSheet> {
  final _search = TextEditingController();
  bool _flat = false;
  late final boilers = <int, String>{
    for (final boiler in widget.boilers)
      boiler['id'] as int: boiler['name']?.toString() ?? '№${boiler['id']}',
  };
  late final _options = DocumentHouseOptions(
    widget.dio, widget.houses, report: true, boilers: boilers,
  )..addListener(_refresh);

  void _refresh() => setState(() {});

  @override
  void dispose() {
    _options.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = widget.value;
    final query = _options.query;
    final kind = _options.selectedKind;
    final search = AddressSearchQuery(query);
    final groups = <int?, List<Map<String, dynamic>>>{};
    final houses = _options.rows;
    for (final house in houses) {
      final id = house['boiler_house_id'] as int?;
      groups.putIfAbsent(boilers.containsKey(id) ? id : null, () => []).add(house);
    }
    void choose({int? location, String? name, int? boiler}) {
      Navigator.pop(
        context,
        ReportScope(
          offBalance: scope.offBalance,
          locationId: location,
          locationName: name,
          boilerHouseId: boiler,
          boilerHouseName: boilers[boiler],
        ),
      );
    }

    Widget tile(Map<String, dynamic> house) {
      final id = house['id'] as int;
      final name = house['name']?.toString() ?? 'Дом №$id';
      final boilerId = house['boiler_house_id'] as int?;
      final boiler = boilers[boilerId];
      final subtitle = [
        if (_flat && boiler != null) boiler,
        if (house['is_off_balance'] == true) 'Снят с баланса',
      ].join(' · ');
      return ListTile(
        dense: true,
        title: Text(
          compactHouseAddress(name, query: query).label,
          semanticsLabel: name,
        ),
        subtitle: subtitle.isEmpty ? null : Text(subtitle),
        leading: const Icon(Icons.home_outlined),
        selected: scope.locationId == id,
        onTap: () => choose(
          location: id,
          name: name,
          boiler: boiler == null ? null : boilerId,
        ),
      );
    }

    final grouped = !_flat && boilers.isNotEmpty;
    final compact = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom < 420;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: compact ? 1 : .9,
        child: Column(
          children: [
            if (!compact) IosSheetHeader(
              title: 'Объект отчёта',
              icon: Icons.apartment,
              iconColor: AppTheme.accent(context),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: IosSearchBar(
                controller: _search,
                hintText: boilers.isEmpty
                    ? 'Поиск дома'
                    : 'Поиск дома или котельной',
                height: 38,
                onChanged: _options.search,
                onClear: () => _options.search(''),
              ),
            ),
            _options.kindFilter(padding: const EdgeInsets.fromLTRB(16, 0, 16, 6)),
            if (boilers.isNotEmpty && !compact)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: IosSegmentedControl<bool>(
                  segments: const {
                    false: 'Котельные и дома',
                    true: 'Список домов',
                  },
                  selected: _flat,
                  onChanged: (v) => setState(() => _flat = v),
                ),
              ),
            Expanded(
              child: CustomScrollView(
                key: ValueKey((query, kind, _flat)),
                slivers: [
                  SliverList.list(
                    children: [
                      if (kind == null) ListTile(
                        dense: true,
                        leading: const Icon(Icons.public_rounded),
                        title: const Text('Все дома'),
                        selected:
                            scope.locationId == null &&
                            scope.boilerHouseId == null,
                        onTap: () => choose(),
                      ),
                      if (kind == null) ListTile(
                        dense: true,
                        leading: const Icon(Icons.link_off_rounded),
                        title: const Text('Без привязки к дому'),
                        selected: scope.locationId == 0,
                        onTap: () =>
                            choose(location: 0, name: 'Без привязки к дому'),
                      ),
                      if (grouped)
                        for (final entry in boilers.entries)
                          if (groups.containsKey(entry.key) ||
                              (kind == null && search.matches(entry.value)))
                            ExpansionTile(
                              key: ValueKey((entry.key, query, kind)),
                              initiallyExpanded:
                                  query.isNotEmpty ||
                                  boilers.length <= 5 ||
                                  entry.key == scope.boilerHouseId,
                              title: Text(
                                entry.value,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                              trailing: kind != null ? null : TextButton(
                                onPressed: () => choose(boiler: entry.key),
                                child: Text(
                                  scope.locationId == null &&
                                          scope.boilerHouseId == entry.key
                                      ? 'Выбрана ✓'
                                      : 'Все дома',
                                ),
                              ),
                              children: [
                                for (final h in groups[entry.key] ?? const [])
                                  tile(h),
                              ],
                            ),
                      if (grouped && groups.containsKey(null))
                        const IosSectionHeader('Дома без котельной'),
                    ],
                  ),
                  SliverList.builder(
                    itemCount: grouped
                        ? (groups[null]?.length ?? 0)
                        : houses.length,
                    itemBuilder: (_, i) =>
                        tile(grouped ? groups[null]![i] : houses[i]),
                  ),
                  SliverToBoxAdapter(child: _options.footer),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
