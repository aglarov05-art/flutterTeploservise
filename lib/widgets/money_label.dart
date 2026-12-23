import 'package:flutter/material.dart';

/// Сначала переносим сумму целиком, уменьшаем только если даже на отдельной
/// строке она шире карточки. Сам по себе NBSP не исключает аварийный перенос.
class MoneyLabel extends StatelessWidget {
  const MoneyLabel(
    this.amount, {
    super.key,
    this.label,
    required this.style,
    this.labelStyle,
  });

  final String? label;
  final String amount;
  final TextStyle style;
  final TextStyle? labelStyle;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Wrap(
      spacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (label != null) Text(label!, style: labelStyle ?? style),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(amount, maxLines: 1, softWrap: false, style: style),
        ),
      ],
    ),
  );
}
