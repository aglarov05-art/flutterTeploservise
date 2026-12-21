import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/incident_models.dart';
import '../providers/incident_form_controller.dart';
import '../services/base_api_service.dart';
import '../services/snapshot_pagination.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'paged_house_list.dart';
import '../models/location_models.dart';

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
  bool _selecting = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _toggleAll() async {
    setState(() => _selecting = true);
    final query = _query;
    try {
      final rows = await readDirectoryRows(
        ref.read(dioProvider),
        '/locations/',
        assignedOnly: widget.assignedOnly,
        boilerHouseId: widget.boilerHouseId,
        query: query,
        isCurrent: () => mounted && query == _query,
        pageSize: 2500,
      );
      if (!mounted || query != _query) return;
      ref
          .read(incidentFormControllerProvider(widget.incident).notifier)
          .toggleAllHouses([for (final row in rows) row['id'] as int]);
    } catch (_) {
      if (mounted && query == _query) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось загрузить список домов')),
        );
      }
    } finally {
      if (mounted) setState(() => _selecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = incidentFormControllerProvider(widget.incident);
    final selected = ref.watch(form.select((s) => s.affectedHouseIds));
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      builder: (context, scroll) => Column(
        children: [
          IosSheetHeader(
            title: 'Затронутые дома',
            subtitle: 'Выбрано ${selected.length}',
            icon: Icons.apartment_rounded,
            iconColor: AppTheme.accent(context),
            actions: [
              TextButton(
                onPressed: _selecting ? null : _toggleAll,
                child: Text(_selecting ? 'Загрузка…' : 'Выбрать / снять все'),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: IosSearchBar(
              controller: _search,
              hintText: 'Адрес, ФИАС или УК',
              onChanged: (v) => setState(() => _query = v.trim()),
              onClear: () => setState(() => _query = ''),
            ),
          ),
          Expanded(
            child: CustomScrollView(
              controller: scroll,
              slivers: [
                PagedHouseList(
                  boilerHouseId: widget.boilerHouseId,
                  assignedOnly: widget.assignedOnly,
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
                      title: Text(house.name),
                      subtitle: Text(details.join(' · ')),
                      value: selected.contains(house.id),
                      onChanged: (_) =>
                          ref.read(form.notifier).toggleHouse(house.id),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
