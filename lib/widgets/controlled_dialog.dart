import 'package:flutter/material.dart';

/// Transfers the supplied controllers to the dialog. The route's pop future
/// can complete while TextFields are still mounted for the reverse animation.
Future<T?> showControlledDialog<T>({
  required BuildContext context,
  required List<TextEditingController> controllers,
  required WidgetBuilder builder,
}) {
  final dialog = _ControlledDialog(controllers, builder);
  return showDialog<T>(context: context, builder: (_) => dialog);
}

class _ControlledDialog extends StatefulWidget {
  const _ControlledDialog(this.controllers, this.builder);

  final List<TextEditingController> controllers;
  final WidgetBuilder builder;

  @override
  State<_ControlledDialog> createState() => _ControlledDialogState();
}

class _ControlledDialogState extends State<_ControlledDialog> {
  @override
  Widget build(BuildContext context) => widget.builder(context);

  @override
  void dispose() {
    for (final controller in widget.controllers) {
      controller.dispose();
    }
    super.dispose();
  }
}
