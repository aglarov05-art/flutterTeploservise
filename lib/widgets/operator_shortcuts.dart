import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Inside MaterialApp.builder, above all routes of the signed-in employee.
/// A slash typed in a text field must remain a character.
class OperatorShortcuts extends StatelessWidget {
  const OperatorShortcuts({
    super.key,
    required this.openPalette,
    required this.child,
  });

  final VoidCallback openPalette;
  final Widget child;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      for (final meta in [false, true])
        SingleActivator(
          LogicalKeyboardKey.keyK,
          control: !meta,
          meta: meta,
          includeRepeats: false,
        ): openPalette,
    },
    child: Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        const slash = SingleActivator(
          LogicalKeyboardKey.slash,
          includeRepeats: false,
        );
        if (!slash.accepts(event, HardwareKeyboard.instance)) {
          return KeyEventResult.ignored;
        }
        final focus = FocusManager.instance.primaryFocus?.context;
        if (focus?.findAncestorWidgetOfExactType<EditableText>() != null) {
          return KeyEventResult.ignored;
        }
        openPalette();
        return KeyEventResult.handled;
      },
      child: child,
    ),
  );
}

/// Bind the same guarded callback as the primary button. Key repeat and
/// shortcuts outside the form (e.g. in a covering dialog) never commit data.
class SubmitShortcut extends StatelessWidget {
  const SubmitShortcut({
    super.key,
    required this.onSubmit,
    required this.child,
  });

  final VoidCallback? onSubmit;
  final Widget child;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      for (final meta in [false, true])
        SingleActivator(
          LogicalKeyboardKey.enter,
          control: !meta,
          meta: meta,
          includeRepeats: false,
        ): () {
          if (ModalRoute.isCurrentOf(context) == true) onSubmit?.call();
        },
    },
    child: child,
  );
}
