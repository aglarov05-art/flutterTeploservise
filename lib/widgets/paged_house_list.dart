import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/location_models.dart';
import '../services/location_service.dart';
import '../utils/realtime_screen_mixin.dart';

/// Used in place of building every house in a large boiler/organisation.
/// The loading row only mounts when the user reaches the end of a page.
class PagedHouseList extends ConsumerStatefulWidget {
  final int? boilerHouseId;
  final String query;
  final HouseBuildingKind? houseKind;
  final bool assignedOnly;
  final Widget Function(BuildContext, SavedLocationResponse) itemBuilder;

  const PagedHouseList({
    super.key,
    required this.boilerHouseId,
    required this.query,
    required this.itemBuilder,
    this.houseKind,
    this.assignedOnly = false,
  });

  @override
  ConsumerState<PagedHouseList> createState() => _PagedHouseListState();
}

class _PagedHouseListState extends ConsumerState<PagedHouseList>
    with RealtimeScreenMixin<PagedHouseList> {
  static const _limit = 100;
  final _houses = <SavedLocationResponse>[];
  final _ids = <int>{};
  Timer? _timer;
  bool _hasMore = true;
  bool _loading = false;
  bool _error = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _reset();
    subscribeRealtime(
      const {'saved_location', 'boiler_house', 'management_company'},
      readsFromServer: true,
      window: const Duration(milliseconds: 300),
      onEvents: (_) => setState(_reset),
    );
  }

  @override
  void didUpdateWidget(PagedHouseList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.boilerHouseId != oldWidget.boilerHouseId ||
        widget.houseKind != oldWidget.houseKind ||
        widget.assignedOnly != oldWidget.assignedOnly ||
        widget.query != oldWidget.query) {
      _reset();
    }
  }

  void _reset() {
    _timer?.cancel();
    _request++;
    _houses.clear();
    _ids.clear();
    _hasMore = true;
    _error = false;
    _loading = false;
    _timer = Timer(
      widget.query.isEmpty ? Duration.zero : const Duration(milliseconds: 300),
      _nextPage,
    );
  }

  Future<void> _nextPage() async {
    if (!mounted || !_hasMore || _loading || _timer?.isActive == true) return;
    _loading = true;
    if (_error) setState(() => _error = false);
    final request = ++_request;
    try {
      final rows = await ref
          .read(locationServiceProvider)
          .mapHousePage(
            boilerHouseId: widget.boilerHouseId,
            assignedOnly: widget.assignedOnly,
            houseKind: widget.houseKind,
            query: widget.query,
            skip: _houses.length,
            afterId: _houses.isEmpty ? 0 : _houses.last.id,
            limit: _limit,
          );
      if (!mounted || _request != request) return;
      if (rows.any((h) => _ids.contains(h.id))) {
        throw const FormatException('Repeated page of houses');
      }
      setState(() {
        _houses.addAll(rows);
        _ids.addAll(rows.map((h) => h.id));
        _hasMore = rows.length == _limit;
      });
    } catch (_) {
      if (mounted && _request == request) setState(() => _error = true);
    } finally {
      if (_request == request) _loading = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(locationServiceProvider, (_, _) => setState(_reset));
    return SliverList.builder(
      itemCount: _houses.length + (_hasMore || _houses.isEmpty ? 1 : 0),
      itemBuilder: (context, index) {
        if (index < _houses.length) {
          return widget.itemBuilder(context, _houses[index]);
        }
        if (_error) {
          return Center(
            child: TextButton.icon(
              onPressed: _houses.isEmpty ? _nextPage : () => setState(_reset),
              icon: const Icon(Icons.refresh),
              label: const Text('Повторить загрузку домов'),
            ),
          );
        }
        if (_hasMore) {
          final request = _request;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && request == _request) _nextPage();
          });
        }
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: _hasMore
                ? const CircularProgressIndicator(strokeWidth: 2)
                : const Text('Дома не найдены'),
          ),
        );
      },
    );
  }
}
