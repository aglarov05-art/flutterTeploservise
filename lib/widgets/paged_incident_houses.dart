import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/incident_models.dart';
import '../providers/incident_form_controller.dart';
import '../services/base_api_service.dart';
import '../services/snapshot_pagination.dart';
import '../utils/compact_house_address.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'house_kind_filter.dart';
import 'paged_house_list.dart';
import '../models/location_models.dart';

/// Keep the result list reachable even when the keyboard or a downward
/// drag leaves less room than the search controls need.
class IncidentHouseSheet extends StatelessWidget {
  const IncidentHouseSheet({
    super.key,
    required this.controls,
    required this.results,
    this.initialChildSize = .75,
    this.maxChildSize = 1,
  });

  final Widget controls;
  final Widget Function(ScrollController) results;
  final double initialChildSize;
  final double maxChildSize;

  static Widget selectionButton(
    BuildContext context, {
    required String label,
    required VoidCallback? onPressed,
    bool busy = false,
  }) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    if (MediaQuery.sizeOf(context).width < 400 * scale) {
      return IconButton(
        onPressed: onPressed,
        tooltip: label,
        icon: Icon(busy ? Icons.hourglass_empty : Icons.select_all),
      );
    }
    return TextButton(onPressed: onPressed, child: Text(label));
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final compact = MediaQuery.sizeOf(context).height - keyboard < 420;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: SafeArea(
        top: false,
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: compact ? 1 : initialChildSize,
          maxChildSize: compact ? 1 : maxChildSize,
          builder: (_, scroll) => LayoutBuilder(
            builder: (_, box) => Column(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: box.maxHeight * .72),
                  child: SingleChildScrollView(primary: false, child: controls),
                ),
                Expanded(child: results(scroll)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The map can contain only geocoded houses. The incident picker must
/// still allow selecting houses without coordinates, including in bulk.
class PagedIncidentHouses extends ConsumerStatefulWidget {
  final IncidentResponse? incident;
  final int? boilerHouseId;
  final bool assignedOnly;
  final Map<int, String> boilerAddresses;

  const PagedIncidentHouses({
    super.key,
    required this.incident,
    required this.boilerHouseId,
    required this.assignedOnly,
    required this.boilerAddresses,
  });

  @override
  ConsumerState<PagedIncidentHouses> createState() =>
      _PagedIncidentHousesState();
}

class _PagedIncidentHousesState extends ConsumerState<PagedIncidentHouses> {
  final _search = TextEditingController();
  String _query = '';
  HouseBuildingKind? _kind;
  bool _selecting = false;
  int _revision = 0;

  void _filter(String query, HouseBuildingKind? kind) {
    if (_query == query && _kind == kind) return;
    setState(() {
      ++_revision;
      _query = query;
      _kind = kind;
      _selecting = false;
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _toggleAll() async {
    setState(() => _selecting = true);
    final revision = _revision;
    bool current() => mounted && revision == _revision;
    try {
      final rows = await readDirectoryRows(
        ref.read(dioProvider),
        '/locations/',
        assignedOnly: widget.assignedOnly,
        boilerHouseId: widget.boilerHouseId,
        houseKind: _kind,
        query: _query,
        isCurrent: current,
        pageSize: 2500,
      );
      if (!current()) return;
      ref
          .read(incidentFormControllerProvider(widget.incident).notifier)
          .toggleAllHouses([for (final row in rows) row['id'] as int]);
    } catch (_) {
      if (mounted && revision == _revision) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось загрузить список домов')),
        );
      }
    } finally {
      if (current()) setState(() => _selecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = incidentFormControllerProvider(widget.incident);
    final selected = ref.watch(form.select((s) => s.affectedHouseIds));
    return IncidentHouseSheet(
      controls: Column(
        children: [
          IosSheetHeader(
            title: 'Затронутые дома',
            subtitle: 'Выбрано ${selected.length}',
            icon: Icons.apartment_rounded,
            iconColor: AppTheme.accent(context),
            actions: [
              IncidentHouseSheet.selectionButton(
                context,
                onPressed: _selecting ? null : _toggleAll,
                label: _selecting ? 'Загрузка…' : 'Выбрать / снять все',
                busy: _selecting,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: IosSearchBar(
              controller: _search,
              hintText: 'Адрес, ФИАС или УК',
              onChanged: (v) => _filter(v.trim(), _kind),
              onClear: () => _filter('', _kind),
            ),
          ),
          HouseKindFilter(
            value: _kind,
            boilerHouseId: widget.boilerHouseId,
            assignedOnly: widget.assignedOnly,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            onChanged: (kind) => _filter(_query, kind),
          ),
        ],
      ),
      results: (scroll) => CustomScrollView(
        key: ValueKey(_revision),
        controller: scroll,
        slivers: [
          PagedHouseList(
            boilerHouseId: widget.boilerHouseId,
            assignedOnly: widget.assignedOnly,
            houseKind: _kind,
            query: _query,
            itemBuilder: (_, house) {
              final details = [
                houseRegistryLabel(house),
                if (widget.boilerHouseId == null)
                  ?widget.boilerAddresses[house.boilerHouseId],
                ?house.managementCompanyName,
                ?house.fiasHouseGuid,
              ];
              return SwitchListTile.adaptive(
                title: Text(
                  compactHouseAddress(house.name, query: _query).label,
                  semanticsLabel: house.name,
                ),
                subtitle: Text(details.join(' · ')),
                value: selected.contains(house.id),
                onChanged: (_) => ref.read(form.notifier).toggleHouse(house.id),
              );
            },
          ),
        ],
      ),
    );
  }
}
