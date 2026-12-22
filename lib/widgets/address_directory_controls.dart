import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/location_models.dart';
import '../utils/money_format.dart';
import 'house_kind_filter.dart';

const directoryBlue = Color(0xff1965ce);
final directoryNumber = NumberFormat('#,##0.##', 'ru');

enum _SortOption {
  standard('По умолчанию', null),
  address('Адрес от А до Я', HouseDirectorySort.nameAsc),
  reversed('Адрес от Я до А', HouseDirectorySort.nameDesc),
  smaller('Сначала меньшая площадь', HouseDirectorySort.areaAsc),
  larger('Сначала большая площадь', HouseDirectorySort.areaDesc),
  lower('Сначала малоэтажные', HouseDirectorySort.floorsAsc),
  higher('Сначала многоэтажные', HouseDirectorySort.floorsDesc);

  const _SortOption(this.title, this.sort);
  final String title;
  final HouseDirectorySort? sort;

  String get column => switch (sort) {
    HouseDirectorySort.nameAsc || HouseDirectorySort.nameDesc => 'Адрес',
    HouseDirectorySort.areaAsc || HouseDirectorySort.areaDesc => 'Площадь',
    HouseDirectorySort.floorsAsc || HouseDirectorySort.floorsDesc => 'Этажи',
    null => '',
  };

  bool get ascending => switch (sort) {
    HouseDirectorySort.nameAsc ||
    HouseDirectorySort.areaAsc ||
    HouseDirectorySort.floorsAsc => true,
    _ => false,
  };
}

class AddressHouseSearchField extends StatelessWidget {
  const AddressHouseSearchField({
    super.key,
    required this.controller,
    required this.onSearch,
    required this.onSubmit,
    required this.wide,
    this.compact = false,
    this.focus,
    this.hintText,
    this.onClear,
    this.clearTooltip = 'Очистить',
  });

  final TextEditingController controller;
  final FocusNode? focus;
  final ValueChanged<String> onSearch;
  final VoidCallback onSubmit;
  final VoidCallback? onClear;
  final bool wide, compact;
  final String? hintText;
  final String clearTooltip;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      builder: (_, constraints) {
        final width = constraints.maxWidth / scale;
        return TextField(
          focusNode: focus,
          controller: controller,
          onChanged: onSearch,
          onSubmitted: (_) => onSubmit(),
          textInputAction: TextInputAction.search,
          autocorrect: false,
          enableSuggestions: false,
          style: TextStyle(fontSize: 15, color: colors.onSurface),
          decoration: InputDecoration(
            filled: true,
            fillColor: colors.surface,
            hintText:
                hintText ??
                (wide && width >= 365
                    ? 'Адрес, кадастр, ФИАС, номер ГИС или УК'
                    : width >= 250
                    ? 'Адрес, кадастр или ФИАС'
                    : 'Поиск дома'),
            hintMaxLines: 1,
            hintStyle: TextStyle(color: colors.onSurfaceVariant, fontSize: 14),
            contentPadding: EdgeInsets.symmetric(
              vertical: compact ? 6 : 11,
              horizontal: 12,
            ),
            isDense: true,
            prefixIcon: const Icon(Icons.search_rounded, size: 22),
            prefixIconConstraints: const BoxConstraints(
              minHeight: 44,
              minWidth: 42,
            ),
            suffixIconConstraints: const BoxConstraints(minHeight: 44),
            suffixIcon: ValueListenableBuilder(
              valueListenable: controller,
              builder: (_, value, _) => value.text.isEmpty
                  ? const SizedBox.shrink()
                  : IconButton(
                      tooltip: clearTooltip,
                      onPressed: () {
                        controller.clear();
                        if (onClear != null) {
                          onClear!();
                        } else {
                          onSearch('');
                        }
                        focus?.requestFocus();
                      },
                      icon: const Icon(Icons.cancel_rounded, size: 19),
                    ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(13),
              borderSide: BorderSide(color: colors.outlineVariant),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(13),
              borderSide: const BorderSide(color: directoryBlue, width: 1.6),
            ),
          ),
        );
      },
    );
  }
}

class AddressDirectoryControls extends StatelessWidget {
  const AddressDirectoryControls({
    super.key,
    required this.controller,
    required this.focus,
    required this.kind,
    required this.sort,
    required this.count,
    required this.partial,
    required this.onSearch,
    required this.onSubmit,
    required this.onKind,
    required this.onSort,
    required this.onReset,
    required this.wide,
    required this.compact,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final HouseBuildingKind? kind;
  final HouseDirectorySort? sort;
  final int? count;
  final bool partial, wide, compact;
  final ValueChanged<String> onSearch;
  final ValueChanged<HouseBuildingKind?> onKind;
  final ValueChanged<HouseDirectorySort?> onSort;
  final VoidCallback onSubmit, onReset;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final filtered = kind != null || controller.text.trim().isNotEmpty;
    final order = _SortOption.values.firstWhere((item) => item.sort == sort);
    final sortMenu = Material(
      color: sort == null ? colors.surface : directoryBlue,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(13),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: PopupMenuButton<_SortOption>(
        tooltip: sort == null ? 'Сортировка' : 'Сортировка · ${order.title}',
        icon: Icon(
          Icons.swap_vert_rounded,
          color: sort == null ? colors.onSurface : Colors.white,
        ),
        constraints: const BoxConstraints(minWidth: 214, maxWidth: 310),
        padding: EdgeInsets.zero,
        position: PopupMenuPosition.under,
        onSelected: (option) => onSort(option.sort),
        itemBuilder: (_) => [
          for (final option in _SortOption.values)
            CheckedPopupMenuItem(
              value: option,
              checked: option == order,
              child: Text(
                option.sort == null && controller.text.trim().isNotEmpty
                    ? 'По совпадению'
                    : option.title,
              ),
            ),
        ],
      ),
    );
    final search = AddressHouseSearchField(
      controller: controller,
      focus: focus,
      onSearch: onSearch,
      onSubmit: onSubmit,
      wide: wide,
      compact: compact,
    );
    final filter = HouseKindFilter(
      value: kind,
      showCounts: true,
      selectedColor: directoryBlue,
      padding: wide
          ? const EdgeInsets.only(left: 14)
          : EdgeInsets.only(top: compact ? 4 : 8),
      onChanged: onKind,
    );
    String result() {
      if (count == null) return '';
      final title = pluralRu(
        count!,
        'дом',
        'дома',
        'домов',
      ).replaceFirst(count.toString(), directoryNumber.format(count));
      return partial ? 'Загружено · $title' : title;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        LayoutBuilder(
          builder: (_, constraints) => Row(
            children: [
              Expanded(child: search),
              if (wide)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.min(640, constraints.maxWidth * .58),
                  ),
                  child: filter,
                ),
              const SizedBox(width: 8),
              SizedBox.square(dimension: 44, child: sortMenu),
            ],
          ),
        ),
        if (!wide) filter,
        if (!compact || sort != null || filtered)
          _DirectorySummary(
            result: result(),
            filtered: filtered,
            order: order,
            compact: compact,
            clearSort: () => onSort(null),
            reset: onReset,
          )
        else
          const SizedBox(height: 6),
      ],
    );
  }
}

class _DirectorySummary extends StatelessWidget {
  const _DirectorySummary({
    required this.result,
    required this.filtered,
    required this.order,
    required this.compact,
    required this.clearSort,
    required this.reset,
  });

  final String result;
  final bool filtered, compact;
  final _SortOption order;
  final VoidCallback clearSort, reset;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 3, vertical: compact ? 0 : 3),
      child: LayoutBuilder(
        builder: (_, constraints) {
          // Preserve room for the active sort even with accessibility fonts.
          // Keep the search and type intact when only the sort is dismissed.
          final iconReset =
              constraints.maxWidth < 220 * scale ||
              (order.sort != null && constraints.maxWidth < 280 * scale);
          return Row(
            children: [
              Expanded(
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        result,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (order.sort != null) _sortChip(context),
                  ],
                ),
              ),
              if (filtered) ...[
                Container(
                  height: 18,
                  width: 1,
                  margin: const EdgeInsets.only(left: 10, right: 3),
                  color: colors.outlineVariant,
                ),
                if (iconReset)
                  IconButton(
                    tooltip: 'Сбросить',
                    icon: const Icon(Icons.restart_alt_rounded, size: 21),
                    color: colors.primary,
                    onPressed: reset,
                    constraints: const BoxConstraints.tightFor(
                      width: 40,
                      height: 40,
                    ),
                  )
                else
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(40, 40),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: reset,
                    child: const Text(
                      'Сбросить',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
              ] else
                const SizedBox(height: 40),
            ],
          );
        },
      ),
    );
  }

  Widget _sortChip(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = dark ? const Color(0xffa4caff) : directoryBlue;
    return Semantics(
      value: order.title,
      child: Tooltip(
        message: 'Сбросить сортировку',
        child: TextButton(
          onPressed: clearSort,
          style: TextButton.styleFrom(
            foregroundColor: color,
            backgroundColor: color.withValues(alpha: dark ? .15 : .09),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            minimumSize: const Size(40, 32),
            visualDensity: VisualDensity.standard,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: const StadiumBorder(),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                order.ascending
                    ? Icons.arrow_upward_rounded
                    : Icons.arrow_downward_rounded,
                size: 16,
              ),
              const SizedBox(width: 3),
              Flexible(
                child: Text(
                  order.column,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.close_rounded, size: 16),
            ],
          ),
        ),
      ),
    );
  }
}
