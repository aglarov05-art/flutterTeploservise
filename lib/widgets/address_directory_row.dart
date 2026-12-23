import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/location_models.dart';
import '../utils/compact_house_address.dart';
import '../utils/money_format.dart';
import 'address_directory_controls.dart';
import 'house_type_illustration.dart';

typedef _Sort = HouseDirectorySort;
typedef _Kind = HouseBuildingKind;

// Shared by the fixed header and the lazily built rows. Avoid intrinsic
// measurements of the whole data set, including when labels wrap.
class AddressColumns {
  AddressColumns(double width, this.scale)
    : table = width >= 820 * scale,
      cadastral = width >= 1040 * scale;

  final bool table;
  final bool cadastral;
  final double scale;

  Widget line({
    required Widget address,
    required Widget kind,
    required Widget cadastre,
    required Widget area,
    required Widget floors,
    required Widget accounts,
  }) {
    Widget cell(Widget child, double width, {bool number = false}) => SizedBox(
      width: width * scale,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Align(
          alignment: number ? Alignment.centerRight : Alignment.centerLeft,
          child: child,
        ),
      ),
    );
    return Row(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: address,
          ),
        ),
        cell(kind, 150),
        if (cadastral) cell(cadastre, 202),
        cell(area, 132, number: true),
        cell(floors, 92, number: true),
        cell(accounts, 72, number: true),
      ],
    );
  }
}

class AddressDirectoryHeader extends StatelessWidget {
  const AddressDirectoryHeader({
    super.key,
    required this.columns,
    required this.sort,
    required this.onSort,
  });
  final AddressColumns columns;
  final HouseDirectorySort? sort;
  final ValueChanged<HouseDirectorySort?> onSort;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget header(String text, _Sort asc, _Sort desc) {
      final selected = sort == asc || sort == desc;
      return Semantics(
        button: true,
        value: selected
            ? (sort == asc ? 'По возрастанию' : 'По убыванию')
            : null,
        child: InkWell(
          onTap: () => onSort(
            sort == desc
                ? null
                : sort == asc
                ? desc
                : asc,
          ),
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    text,
                    style: selected ? TextStyle(color: colors.primary) : null,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  !selected
                      ? Icons.unfold_more_rounded
                      : sort == asc
                      ? Icons.arrow_upward_rounded
                      : Icons.arrow_downward_rounded,
                  size: 15,
                  color: selected ? colors.primary : colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Ink(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      padding: const EdgeInsets.only(left: 72, right: 56),
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.labelMedium!.copyWith(
          color: colors.onSurfaceVariant,
          fontWeight: FontWeight.w600,
          fontSize: 13,
        ),
        child: columns.line(
          address: header('Адрес', _Sort.nameAsc, _Sort.nameDesc),
          kind: const Text('Тип дома'),
          cadastre: const Text('Кадастровый номер'),
          area: header('Площадь, м²', _Sort.areaAsc, _Sort.areaDesc),
          floors: header('Этажи', _Sort.floorsAsc, _Sort.floorsDesc),
          accounts: const Tooltip(message: 'Лицевые счета', child: Text('ЛС')),
        ),
      ),
    );
  }
}

Color _accent(BuildContext context, _Kind kind) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return switch (kind) {
    _Kind.mkd => dark ? const Color(0xff9ec9ff) : const Color(0xff1557a8),
    _Kind.privateHouse =>
      dark ? const Color(0xff72dfb6) : const Color(0xff086949),
    _Kind.block => dark ? const Color(0xffffbd85) : const Color(0xff984c0e),
    _Kind.unknown => Theme.of(context).colorScheme.onSurfaceVariant,
  };
}

String _shortKind(_Kind kind) => switch (kind) {
  _Kind.block => 'Блок. застр.',
  _Kind.unknown => 'Без типа',
  _ => kind.label,
};

String? _value(String? text) =>
    (text ?? '').trim().isEmpty ? null : text!.trim();
String? _area(SavedLocationResponse house) {
  final n = house.totalArea;
  return n == null || !n.isFinite || n <= 0 ? null : directoryNumber.format(n);
}

/// The map and directory render identical type labels, measurements and
/// registry references. Only the map also reports residents and management.
class HouseAddressSummary extends StatelessWidget {
  const HouseAddressSummary({
    super.key,
    required this.house,
    required this.query,
    this.onMap = false,
    this.selecting = false,
    this.columns,
  });

  final SavedLocationResponse house;
  final String query;
  final bool onMap, selecting;
  final AddressColumns? columns;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final kind = resolveHouseBuildingKind(house);
    final accent = _accent(context, kind);
    final gis = _value(house.gisUniqueNumber);
    final cad = _value(house.cadastralNumber);
    final fias = _value(house.fiasHouseGuid);
    final company = _value(house.managementCompanyName);
    final area = _area(house);
    final floors = (house.floors ?? 0) > 0 ? house.floors : null;
    final accounts = house.accountsCount ?? house.accounts?.length;
    final table = columns?.table ?? false;
    final cadColumn = columns?.cadastral ?? false;
    final needle = query.trim().toLowerCase();
    bool matches(String? text) =>
        needle.isNotEmpty &&
        text != null &&
        text.toLowerCase().contains(needle);

    // Highlight literal matches only. A fuzzy result must keep its spelling.
    Widget mark(
      String value,
      TextStyle style, {
      int? maxLines,
      String? distinction,
    }) {
      final literal = needle.isEmpty ? -1 : value.toLowerCase().indexOf(needle);
      final hint = distinction == null ? -1 : value.indexOf(distinction);
      final overflow = maxLines == null ? null : TextOverflow.ellipsis;
      if (literal < 0 && hint < 0) {
        return Text(
          value,
          style: style,
          maxLines: maxLines,
          overflow: overflow,
        );
      }
      // A surname search should still distinguish Абдулхакима / Абдулхалима.
      final highlights = [
        if (literal >= 0) (literal, literal + needle.length),
        if (hint >= 0) (hint, hint + distinction!.length),
      ]..sort((a, b) => a.$1.compareTo(b.$1));
      final emphasis = TextStyle(
        color: colors.brightness == Brightness.dark
            ? const Color(0xff83c4ff)
            : const Color(0xff005ecc),
        fontWeight: FontWeight.w700,
      );
      final spans = <TextSpan>[];
      var cursor = 0;
      for (final (start, end) in highlights) {
        if (end <= cursor || end > value.length) continue;
        if (start > cursor) {
          spans.add(TextSpan(text: value.substring(cursor, start)));
          cursor = start;
        }
        spans.add(
          TextSpan(text: value.substring(cursor, end), style: emphasis),
        );
        cursor = end;
      }
      if (cursor < value.length) {
        spans.add(TextSpan(text: value.substring(cursor)));
      }
      return Text.rich(
        TextSpan(children: spans),
        style: style,
        maxLines: maxLines,
        overflow: overflow,
      );
    }

    final display = compactHouseAddress(house.name, query: needle);
    Widget address = mark(
      display.title,
      TextStyle(
        fontSize: table ? 15 : 15.5,
        fontWeight: FontWeight.w600,
        height: 1.24,
        letterSpacing: -.15,
        color: colors.onSurface,
      ),
      distinction: display.distinction,
    );
    if (display.title != house.name) {
      // A regular press still opens the full record. Preserve the existing
      // long-press gesture for selecting a row or locating it on the map.
      if (table) {
        address = Tooltip(
          message: house.name,
          triggerMode: TooltipTriggerMode.manual,
          child: address,
        );
      }
      address = Semantics(
        label: house.name,
        excludeSemantics: true,
        child: address,
      );
    }
    final secondary = TextStyle(
      fontSize: 12,
      height: 1.27,
      color: colors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final compact = !table && MediaQuery.sizeOf(context).width < 365;
    final badge = DecoratedBox(
      decoration: BoxDecoration(
        color: accent.withValues(alpha: .11),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: table ? 8 : 6,
          vertical: table ? 4 : 2,
        ),
        child: Text(
          compact && kind == _Kind.block ? 'Блок.' : _shortKind(kind),
          semanticsLabel: kind.label,
          style: secondary.copyWith(color: accent, fontWeight: FontWeight.w600),
        ),
      ),
    );

    const gap = ' · ';
    final facts = [
      if (area != null) '$area\u00a0м²',
      if (floors != null)
        compact
            ? '$floors\u00a0эт.'
            : pluralRu(
                floors,
                'этаж',
                'этажа',
                'этажей',
              ).replaceFirst(' ', '\u00a0'),
      if (accounts != null) '${directoryNumber.format(accounts)}\u00a0ЛС',
    ];

    // Keep the value separate from the label for exact clipboard copies.
    final (String, String)? reference;
    if (gis != null && matches(gis)) {
      reference = ('ГИС №', gis);
    } else if (fias != null && matches(fias)) {
      reference = ('ФИАС', fias);
    } else if (cad != null && !cadColumn && matches(cad)) {
      reference = ('Кад. №', cad);
    } else if (company != null && matches(company)) {
      reference = ('УК', company);
    } else if (gis != null) {
      reference = ('ГИС №', gis);
    } else if (!cadColumn && cad != null) {
      reference = ('Кад. №', cad);
    } else if (company != null) {
      reference = ('УК', company);
    } else {
      reference = null;
    }
    final mapInfo = [
      if (onMap && (house.residentsCount ?? 0) > 0)
        pluralRu(house.residentsCount!, 'жилец', 'жильца', 'жильцов'),
      if (onMap && company != null && reference?.$1 != 'УК') 'УК $company',
    ];
    final identity = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        address,
        if (!table) ...[
          const SizedBox(height: 4),
          if (facts.isEmpty)
            badge
          else
            Wrap(
              spacing: 7,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                badge,
                Text(
                  facts.join(gap),
                  style: secondary.copyWith(
                    color: colors.onSurface.withValues(alpha: .76),
                  ),
                ),
              ],
            ),
        ],
        if (reference != null ||
            display.locality.isNotEmpty ||
            mapInfo.isNotEmpty) ...[
          const SizedBox(height: 2),
          Wrap(
            spacing: 12,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (display.locality.isNotEmpty)
                ExcludeSemantics(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.place_outlined,
                        size: 14,
                        color: secondary.color,
                      ),
                      const SizedBox(width: 3),
                      Flexible(
                        child: mark(
                          display.locality,
                          secondary.copyWith(fontWeight: FontWeight.w500),
                        ),
                      ),
                    ],
                  ),
                ),
              if (reference != null)
                _AddressReference(
                  label: reference.$1,
                  value: reference.$2,
                  selecting: selecting,
                  child: mark(
                    '${reference.$1} ${reference.$2}',
                    secondary,
                    maxLines: 1,
                  ),
                ),
              if (mapInfo.isNotEmpty)
                Text(
                  mapInfo.join(gap),
                  style: secondary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ] else if (!table) ...[
          const SizedBox(height: 2),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 19),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('Номер ГИС не указан', style: secondary),
            ),
          ),
        ],
      ],
    );
    if (!table) return identity;
    Widget number(String? value) => Text(
      value ?? '—',
      textAlign: TextAlign.right,
      style: secondary.copyWith(
        fontSize: 14,
        color: value == null ? colors.onSurfaceVariant : colors.onSurface,
      ),
    );
    final cadText = mark(cad ?? '—', secondary.copyWith(fontSize: 14));
    return columns!.line(
      address: identity,
      kind: badge,
      cadastre: cad == null
          ? cadText
          : _AddressReference(
              label: 'Кад. №',
              value: cad,
              selecting: selecting,
              child: cadText,
            ),
      area: number(area),
      floors: number(floors?.toString()),
      accounts: number(
        accounts == null ? null : directoryNumber.format(accounts),
      ),
    );
  }
}

class _AddressReference extends StatelessWidget {
  const _AddressReference({
    required this.label,
    required this.value,
    required this.selecting,
    required this.child,
  });

  final String label, value;
  final bool selecting;
  final Widget child;

  Future<void> _copy(BuildContext context) async {
    var message = 'Скопировано';
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } on PlatformException {
      message = 'Не удалось скопировать';
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 1)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (selecting) {
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 19),
        child: Align(
          alignment: Alignment.centerLeft,
          widthFactor: 1,
          child: child,
        ),
      );
    }
    return GestureDetector(
      onLongPress: () => _copy(context),
      behavior: HitTestBehavior.opaque,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: child),
          Tooltip(
            message: 'Скопировать $label',
            triggerMode: TooltipTriggerMode.manual,
            child: InkResponse(
              radius: 16,
              onTap: () => _copy(context),
              child: SizedBox(
                width: 30,
                height: 19,
                child: Icon(
                  Icons.copy_rounded,
                  size: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class AddressDirectoryRow extends StatelessWidget {
  const AddressDirectoryRow({
    super.key,
    required this.house,
    required this.columns,
    required this.query,
    required this.selected,
    required this.selecting,
    required this.onOpen,
    required this.onSelect,
    required this.menu,
  });

  final SavedLocationResponse house;
  final AddressColumns columns;
  final String query;
  final bool selected, selecting;
  final VoidCallback onOpen, onSelect;
  final Widget menu;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final kind = resolveHouseBuildingKind(house);
    final table = columns.table;
    final small = !table && MediaQuery.sizeOf(context).width < 365;
    final side = table
        ? 44.0
        : small
        ? 40.0
        : 48.0;
    final alignTop = !table && columns.scale > 1.2;
    final topPadding = EdgeInsets.only(top: alignTop ? 13 : 0);
    return Semantics(
      selected: selected,
      container: true,
      child: Ink(
        color: selected ? colors.primary.withValues(alpha: .09) : null,
        child: InkWell(
          onTap: selecting ? onSelect : onOpen,
          onLongPress: onSelect,
          hoverColor: colors.primary.withValues(alpha: .045),
          child: Padding(
            padding: EdgeInsets.only(
              left: table ? 16 : 12,
              right: table ? 8 : 2,
            ),
            child: Row(
              crossAxisAlignment: alignTop
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                Padding(
                  padding: topPadding,
                  child: SizedBox.square(
                    dimension: side,
                    child: selecting
                        ? Checkbox(
                            value: selected,
                            onChanged: (_) => onSelect(),
                          )
                        : HouseTypeIllustration(kind: kind, size: side),
                  ),
                ),
                SizedBox(width: small ? 8 : 12),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: table ? 13 : 11),
                    child: HouseAddressSummary(
                      house: house,
                      query: query,
                      selecting: selecting,
                      columns: columns,
                    ),
                  ),
                ),
                Padding(
                  padding: topPadding,
                  child: SizedBox(
                    width: table ? 48 : 44,
                    child: selecting ? null : menu,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<bool> showAddressDetails(
  BuildContext context,
  SavedLocationResponse house,
) async {
  final kind = resolveHouseBuildingKind(house);
  final fields = <String, String>{
    'Адрес': house.name,
    'Номер ГИС ЖКХ': ?_value(house.gisUniqueNumber),
    'Кадастровый номер': ?_value(house.cadastralNumber),
    'ФИАС / ГАР': ?_value(house.fiasHouseGuid),
    'Управляющая компания': ?_value(house.managementCompanyName),
    if (house.additionalData?['notes'] case final String notes)
      'Примечание': ?_value(notes),
  };
  final facts = <String, String>{
    if (_area(house) case final area?) 'Площадь': '$area м²',
    if ((house.floors ?? 0) > 0) 'Этажей': '${house.floors}',
    if ((house.yearBuilt ?? 0) > 0) 'Год постройки': '${house.yearBuilt}',
    if ((house.rooms ?? 0) > 0) 'Квартир': '${house.rooms}',
    if (house.accountsCount case final n?) 'Лицевых счетов': '$n',
    if (house.tariffsCount case final n?) 'Тарифов': '$n',
  };
  return await showModalBottomSheet<bool>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        constraints: const BoxConstraints(maxWidth: 590),
        builder: (context) {
          final colors = Theme.of(context).colorScheme;
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 18, 16, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      HouseTypeIllustration(kind: kind, size: 54),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          kind == _Kind.unknown
                              ? 'Тип дома не указан'
                              : kind.label,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Закрыть',
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  for (final entry in fields.entries)
                    Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 7),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.key,
                                  style: TextStyle(
                                    color: colors.onSurfaceVariant,
                                    fontSize: 13,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                SelectableText(
                                  entry.value,
                                  style: TextStyle(
                                    fontSize: entry.key == 'Адрес' ? 18 : 15,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        _CopyValue(entry.key, entry.value),
                      ],
                    ),
                  if (facts.isNotEmpty) const Divider(height: 24),
                  for (final entry in facts.entries)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              entry.key,
                              style: TextStyle(color: colors.onSurfaceVariant),
                            ),
                          ),
                          Flexible(
                            child: Text(
                              entry.value,
                              textAlign: TextAlign.end,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: () => Navigator.pop(context, true),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Изменить'),
                  ),
                ],
              ),
            ),
          );
        },
      ) ??
      false;
}

class _CopyValue extends StatefulWidget {
  const _CopyValue(this.label, this.value);
  final String label, value;
  @override
  State<_CopyValue> createState() => _CopyValueState();
}

class _CopyValueState extends State<_CopyValue> {
  bool _copied = false;
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: _copied ? 'Скопировано' : 'Скопировать · ${widget.label}',
    icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded, size: 19),
    onPressed: () async {
      await Clipboard.setData(ClipboardData(text: widget.value));
      if (!mounted) return;
      setState(() => _copied = true);
      await Future<void>.delayed(const Duration(seconds: 1));
      if (mounted) setState(() => _copied = false);
    },
  );
}
