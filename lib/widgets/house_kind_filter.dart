import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../models/location_models.dart';
import '../providers/house_directory_providers.dart';

/// Only use complete lists here. For a paged list the API computes this set.
Set<HouseBuildingKind> houseKindsOf(Iterable<SavedLocationResponse> houses) =>
    houses.map(resolveHouseBuildingKind).toSet();

/// A null selection includes every house, including those without a type.
class HouseKindFilter extends ConsumerStatefulWidget {
  const HouseKindFilter({
    super.key,
    required this.value,
    required this.onChanged,
    this.kinds,
    this.counts,
    this.showCounts = false,
    this.selectedColor,
    this.boilerHouseId,
    this.assignedOnly = false,
    this.unassignedOnly = false,
    this.padding = EdgeInsets.zero,
  });

  final HouseBuildingKind? value;
  final ValueChanged<HouseBuildingKind?> onChanged;

  final Set<HouseBuildingKind>? kinds;

  /// For complete local lists only. Paged directories share the summary
  /// request with the results counter, regardless of the current search.
  final Map<HouseBuildingKind, int>? counts;
  final bool showCounts;
  final Color? selectedColor;
  final int? boilerHouseId;
  final bool assignedOnly;
  final bool unassignedOnly;
  final EdgeInsetsGeometry padding;

  @override
  ConsumerState<HouseKindFilter> createState() => _HouseKindFilterState();
}

class _HouseKindFilterState extends ConsumerState<HouseKindFilter> {
  static const _labels = <HouseBuildingKind?, String>{
    null: 'Все',
    HouseBuildingKind.mkd: 'МКД',
    HouseBuildingKind.privateHouse: 'ИЖС',
    HouseBuildingKind.block: 'Блок. застр.',
    HouseBuildingKind.unknown: 'Без типа',
  };

  final _nodes = {for (final kind in _labels.keys) kind: FocusNode()};

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _revealSelection() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _nodes[widget.value]?.context;
      if (target == null || !target.mounted) return;
      final position = Scrollable.of(target, axis: Axis.horizontal).position;
      if (position.maxScrollExtent <= 0) return;
      final item = target.findRenderObject()!;
      final viewport = RenderAbstractViewport.of(item);
      // Avoid rearranging already visible choices under the pointer.
      if (viewport.getOffsetToReveal(item, 0).offset >= position.pixels &&
          viewport.getOffsetToReveal(item, 1).offset <= position.pixels) {
        return;
      }
      // Do not move an enclosing dialog, sheet, or vertical results list.
      position.ensureVisible(
        item,
        alignment: .5,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void didUpdateWidget(HouseKindFilter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _revealSelection();
  }

  @override
  Widget build(BuildContext context) {
    final counts =
        widget.counts ??
        (widget.kinds == null
            ? ref
                  .watch(
                    houseKindCountsProvider((
                      boilerHouseId: widget.boilerHouseId,
                      assignedOnly: widget.assignedOnly,
                      unassignedOnly: widget.unassignedOnly,
                    )),
                  )
                  .value
            : null);
    final available = widget.kinds ?? counts?.keys.toSet();
    if (available == null) return const SizedBox.shrink();
    final visible = available.where((kind) => kind.gisCode != null).length > 1;
    final value = widget.value;
    if (value != null && (!visible || !available.contains(value))) {
      // The selected type may have disappeared on refresh. Never leave a
      // hidden filter active, and never set state on the parent during build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.value == value) widget.onChanged(null);
      });
    }
    if (!visible) return const SizedBox.shrink();
    if (value != null &&
        available.contains(value) &&
        _nodes[value]?.context?.mounted != true) {
      _revealSelection();
    }
    final choices = <HouseBuildingKind?>[
      null,
      ..._labels.keys.where(available.contains),
    ];
    final rtl = Directionality.of(context) == TextDirection.rtl;
    void move(int step) {
      final next = choices.indexOf(value) + (rtl ? -step : step);
      if (next < 0 || next >= choices.length) return;
      final kind = choices[next];
      _nodes[kind]!.requestFocus();
      widget.onChanged(kind);
    }

    final behavior = ScrollConfiguration.of(context);
    final total = counts?.values.fold<int>(0, (a, b) => a + b);
    return Padding(
      padding: widget.padding,
      child: Semantics(
        container: true,
        label: 'Тип дома',
        child: ScrollConfiguration(
          behavior: behavior.copyWith(
            dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
            scrollbars: false,
          ),
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  move(-1),
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  move(1),
            },
            child: SingleChildScrollView(
              primary: false,
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  for (final kind in choices)
                    ExcludeFocusTraversal(
                      excluding: value != kind,
                      child: _KindChip(
                        focusNode: _nodes[kind]!,
                        kind: kind,
                        title: _labels[kind]!,
                        count: !widget.showCounts
                            ? null
                            : kind == null
                            ? total
                            : counts?[kind],
                        active: value == kind,
                        selectedColor:
                            widget.selectedColor ?? const Color(0xff1965ce),
                        onTap: () {
                          _nodes[kind]!.requestFocus();
                          if (widget.value != kind) widget.onChanged(kind);
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _KindChip extends StatelessWidget {
  const _KindChip({
    required this.focusNode,
    required this.kind,
    required this.title,
    required this.count,
    required this.active,
    required this.selectedColor,
    required this.onTap,
  });

  final FocusNode focusNode;
  final HouseBuildingKind? kind;
  final String title;
  final int? count;
  final bool active;
  final Color selectedColor;
  final VoidCallback onTap;
  static final _integer = NumberFormat.decimalPattern('ru');

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dot = switch (kind) {
      HouseBuildingKind.mkd => const Color(0xff388cf8),
      HouseBuildingKind.privateHouse => const Color(0xff19b77f),
      HouseBuildingKind.block => const Color(0xffff9037),
      HouseBuildingKind.unknown => const Color(0xff929baa),
      null => null,
    };
    final foreground = active ? Colors.white : colors.onSurface;
    return Semantics(
      button: true,
      selected: active,
      inMutuallyExclusiveGroup: true,
      child: Material(
        color: active ? selectedColor : colors.surface,
        shape: StadiumBorder(
          side: BorderSide(
            color: active ? selectedColor : colors.outlineVariant,
            width: .5,
          ),
        ),
        child: InkWell(
          focusNode: focusNode,
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 5,
                children: [
                  if (dot != null)
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: dot,
                        border: active
                            ? Border.all(color: Colors.white, width: 1)
                            : null,
                      ),
                    ),
                  Text(
                    title,
                    semanticsLabel: kind?.label ?? title,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: foreground,
                    ),
                  ),
                  if (count != null)
                    Text(
                      _integer.format(count),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        fontWeight: FontWeight.w500,
                        color: active
                            ? Colors.white.withValues(alpha: .9)
                            : colors.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
