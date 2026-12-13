/// Шторка выбора конечного узла участка теплотрассы (iOS 27 Liquid Glass).
///
/// Адаптивна для Mobile / Web / macOS / Windows:
/// - собственный `Material` с фоном → видимые hover / нажатие, курсор-«рука» на десктопе;
/// - прокрутка и ограничение высоты → все 7 типов узлов доступны на узких экранах;
/// - явная кнопка «Отмена».
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/heating_network_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/heating_network_styles.dart';

/// Вариант конечного узла участка.
class SegmentEndNodeOption {
  final NetworkNodeType type;
  final IconData icon;
  final Color? iconColor;
  final String title;
  final String subtitle;

  const SegmentEndNodeOption({
    required this.type,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.iconColor,
  });
}

const List<SegmentEndNodeOption> kSegmentEndNodeOptions = [
  SegmentEndNodeOption(
    type: NetworkNodeType.heatChamber,
    icon: Icons.crop_square_rounded,
    title: 'Тепловая камера (ТК)',
    subtitle: 'Подземная ж/б камера с задвижками и ветвлением',
  ),
  SegmentEndNodeOption(
    type: NetworkNodeType.junction,
    icon: Icons.change_history_rounded,
    title: 'Узел перехода / Стык смены трубы',
    subtitle: 'Смена диаметра, материала или ремонтная врезка',
  ),
  SegmentEndNodeOption(
    type: NetworkNodeType.tee,
    icon: Icons.call_split_rounded,
    title: 'Бескамерный тройник (ответвление)',
    subtitle: 'Ответвление в грунте без строительства камеры',
  ),
  SegmentEndNodeOption(
    type: NetworkNodeType.ctp,
    icon: Icons.apartment_rounded,
    iconColor: HeatingNetworkPalette.steelPpm,
    title: 'ЦТП (Центральный тепловой пункт)',
    subtitle: 'Узел преобразования и распределения теплоносителя',
  ),
  SegmentEndNodeOption(
    type: NetworkNodeType.pns,
    icon: Icons.settings_rounded,
    iconColor: HeatingNetworkPalette.stainlessOrPp,
    title: 'ПНС (Повысительная насосная станция)',
    subtitle: 'Станция поддержания напора в магистрали',
  ),
  SegmentEndNodeOption(
    type: NetworkNodeType.fixedSupport,
    icon: Icons.anchor_rounded,
    iconColor: HeatingNetworkPalette.steelBare,
    title: 'Неподвижная опора (НО)',
    subtitle: 'Жёсткая фиксация трубопровода',
  ),
  SegmentEndNodeOption(
    type: NetworkNodeType.compensator,
    icon: Icons.u_turn_right_rounded,
    iconColor: HeatingNetworkPalette.steelPpuOc,
    title: 'Компенсатор',
    subtitle: 'Сальниковый, сильфонный или П-образный',
  ),
];

/// Показывает шторку выбора конечного узла. Возвращает выбранный тип или `null` при отмене.
Future<NetworkNodeType?> showSegmentEndNodePicker(BuildContext context) {
  return showModalBottomSheet<NetworkNodeType>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (ctx) => const SegmentEndNodePickerSheet(),
  );
}

class SegmentEndNodePickerSheet extends StatelessWidget {
  const SegmentEndNodePickerSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final maxH = MediaQuery.sizeOf(context).height * 0.86;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxH),
      child: Material(
        key: const ValueKey('segment_end_picker_sheet'),
        color: theme.scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 8),
              Center(
                child: Container(
                  width: 38,
                  height: 4.5,
                  decoration: BoxDecoration(
                    color: cs.onSurface.withAlpha(55),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
                child: Text(
                  'Чем заканчивается этот участок?',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                child: Text(
                  'Выберите тип конечного узла — дальше откроется карточка участка',
                  style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(150)),
                ),
              ),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
                  itemCount: kSegmentEndNodeOptions.length,
                  separatorBuilder: (_, _) => Divider(
                    height: 1,
                    indent: 58,
                    color: AppTheme.glassBorder(context),
                  ),
                  itemBuilder: (ctx, i) => _OptionRow(option: kSegmentEndNodeOptions[i]),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
                child: OutlinedButton(
                  key: const ValueKey('segment_end_picker_cancel'),
                  onPressed: () => Navigator.pop(context),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(44),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  child: const Text('Отмена'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OptionRow extends StatelessWidget {
  final SegmentEndNodeOption option;

  const _OptionRow({required this.option});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final iconColor = option.iconColor ?? cs.onSurface.withAlpha(190);

    return InkWell(
      key: ValueKey('segment_end_option_${option.type.wire}'),
      borderRadius: BorderRadius.circular(14),
      mouseCursor: SystemMouseCursors.click,
      hoverColor: accent.withValues(alpha: 0.08),
      splashColor: accent.withValues(alpha: 0.14),
      onTap: () {
        HapticFeedback.selectionClick();
        Navigator.pop(context, option.type);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(option.icon, size: 19, color: iconColor),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    option.title,
                    softWrap: true,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    option.subtitle,
                    softWrap: true,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.2,
                      color: cs.onSurface.withAlpha(150),
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 20, color: cs.onSurface.withAlpha(90)),
          ],
        ),
      ),
    );
  }
}
