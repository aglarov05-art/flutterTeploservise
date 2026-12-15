import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

bool get _nativeMac => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

/// Глобальный [ScaffoldMessenger], который превращает все [SnackBar] приложения
/// в компактные ненавязчивые плашки внизу экрана:
/// - держатся на экране 3 секунды ([defaultDuration]) по умолчанию, а при явной
///   длительности в [SnackBar.duration] (до 12 с) уважают её и не обрезают
///   длинные сообщения;
/// - при включённом дикторе текст и действие доступны до явного закрытия;
/// - не копятся в очередь при серии действий — новое уведомление сразу заменяет
///   предыдущее;
/// - не растягиваются на всю ширину экрана (компактная ширина до 400 px по центру),
///   не перекрывают кнопки по бокам;
/// - мгновенно скрываются по тапу (если нет кнопки действия) или свайпом вниз.
class AutoDismissScaffoldMessenger extends ScaffoldMessenger {
  const AutoDismissScaffoldMessenger({
    super.key,
    required super.child,
    this.defaultDuration = const Duration(milliseconds: 3000),
    this.actionDuration = const Duration(milliseconds: 6000),
  });

  /// Сколько времени обычное уведомление держится на экране до ухода вниз.
  final Duration defaultDuration;

  /// Сколько времени держится уведомление с кнопкой действия ([SnackBarAction]).
  final Duration actionDuration;

  @override
  ScaffoldMessengerState createState() => AutoDismissScaffoldMessengerState();
}

class AutoDismissScaffoldMessengerState extends ScaffoldMessengerState {
  static const Duration _enterDuration = Duration(milliseconds: 190);
  static const Duration _exitDuration = Duration(milliseconds: 250);
  static const AnimationStyle _instantShellAnimation = AnimationStyle(
    duration: Duration(milliseconds: 1),
    reverseDuration: Duration(milliseconds: 1),
  );

  static const Duration _flutterDefaultDuration = Duration(milliseconds: 4000);
  static const Duration _maxExplicitDuration = Duration(seconds: 12);

  @override
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBar(
    SnackBar snackBar, {
    AnimationStyle? snackBarAnimationStyle,
  }) {
    final config = widget as AutoDismissScaffoldMessenger;
    final hasAction = snackBar.action != null;
    final accessibleNavigation =
        context
            .getInheritedWidgetOfExactType<MediaQuery>()
            ?.data
            .accessibleNavigation ??
        WidgetsBinding
            .instance
            .platformDispatcher
            .accessibilityFeatures
            .accessibleNavigation;
    final baseDuration = hasAction
        ? config.actionDuration
        : config.defaultDuration;
    // S21: уважаем явную длительность, заданную экраном (например, 6 с для
    // «Вернуть как было» при откате бэкапа), и не обрезаем важные уведомления.
    final Duration displayDuration;
    if (snackBar.duration != _flutterDefaultDuration) {
      final clamped = snackBar.duration > _maxExplicitDuration
          ? _maxExplicitDuration
          : snackBar.duration;
      displayDuration = hasAction && clamped < baseDuration
          ? baseDuration
          : clamped;
    } else {
      displayDuration = baseDuration;
    }

    // Не копим очередь уведомлений при быстрых действиях пользователя.
    removeCurrentSnackBar(reason: SnackBarClosedReason.remove);

    final totalShellDuration =
        _enterDuration +
        displayDuration +
        _exitDuration +
        const Duration(milliseconds: 200);

    final wrapped = SnackBar(
      key: snackBar.key,
      backgroundColor: Colors.transparent,
      elevation: 0,
      behavior: SnackBarBehavior.floating,
      shape: const Border(),
      padding: EdgeInsets.zero,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      hitTestBehavior: HitTestBehavior.deferToChild,
      clipBehavior: Clip.none,
      dismissDirection: snackBar.dismissDirection ?? DismissDirection.down,
      duration: totalShellDuration,
      // На Mac решение принимает таймер самого уведомления после ответа
      // AppKit. Второй таймер Scaffold не должен сработать раньше него.
      persist: accessibleNavigation || _nativeMac,
      onVisible: snackBar.onVisible,
      content: _SlideDownToastBody(
        content: snackBar.content,
        backgroundColor: snackBar.backgroundColor,
        elevation: snackBar.elevation,
        shape: snackBar.shape,
        action: snackBar.action,
        accessibleNavigation: accessibleNavigation,
        showCloseIcon: snackBar.showCloseIcon,
        closeIconColor: snackBar.closeIconColor,
        enterDuration: _enterDuration,
        displayDuration: displayDuration,
        exitDuration: _exitDuration,
      ),
    );

    return super.showSnackBar(
      wrapped,
      snackBarAnimationStyle: _instantShellAnimation,
    );
  }
}

class _SlideDownToastBody extends StatefulWidget {
  const _SlideDownToastBody({
    required this.content,
    required this.accessibleNavigation,
    required this.enterDuration,
    required this.displayDuration,
    required this.exitDuration,
    this.backgroundColor,
    this.elevation,
    this.shape,
    this.action,
    this.showCloseIcon,
    this.closeIconColor,
  });

  final Widget content;
  final Color? backgroundColor;
  final double? elevation;
  final ShapeBorder? shape;
  final SnackBarAction? action;
  final bool? showCloseIcon;
  final Color? closeIconColor;
  final bool accessibleNavigation;
  final Duration enterDuration;
  final Duration displayDuration;
  final Duration exitDuration;

  @override
  State<_SlideDownToastBody> createState() => _SlideDownToastBodyState();
}

class _SlideDownToastBodyState extends State<_SlideDownToastBody>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<Offset> _slideAnimation;
  late final Animation<double> _fadeAnimation;
  Timer? _hideTimer;
  bool _exiting = false;
  bool _voiceOver = false;

  // На macOS accessibleNavigation может быть false при активном VoiceOver.
  // В свою очередь, семантику может включить и обычный инспектор интерфейса.
  static const _accessibility = MethodChannel('pulse/accessibility');

  Future<void> _checkVoiceOver() async {
    bool enabled;
    try {
      enabled =
          await _accessibility.invokeMethod<bool>('isVoiceOverEnabled') ??
          false;
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
    if (!enabled || !mounted || _exiting) return;
    _hideTimer?.cancel();
    setState(() => _voiceOver = true);
    final content = widget.content;
    if (content is! Text || !MediaQuery.supportsAnnounceOf(context)) return;
    final message =
        content.semanticsLabel ??
        content.data ??
        content.textSpan?.toPlainText();
    if (message == null || message.trim().isEmpty) return;
    final action = widget.action;
    await SemanticsService.sendAnnouncement(
      View.of(context),
      action == null
          ? message
          : '$message Доступно действие «${action.label}».',
      Directionality.of(context),
    );
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.enterDuration,
      reverseDuration: widget.exitDuration,
    );
    _slideAnimation =
        Tween<Offset>(begin: const Offset(0, 1.35), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _controller,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ),
        );
    _fadeAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );

    _controller.forward().whenComplete(() {
      if (!mounted || _exiting) return;
      if (_nativeMac) unawaited(_checkVoiceOver());
      if (widget.accessibleNavigation || _voiceOver) return;
      _hideTimer = Timer(
        widget.displayDuration,
        () => _startSlideDownExit(reason: SnackBarClosedReason.timeout),
      );
    });
  }

  void _startSlideDownExit({required SnackBarClosedReason reason}) {
    if (!mounted || _exiting) return;
    _hideTimer?.cancel();
    _hideTimer = null;
    setState(() => _exiting = true);
    _controller.reverse().whenComplete(() {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar(reason: reason);
    });
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final snackTheme = theme.snackBarTheme;
    final bg =
        widget.backgroundColor ??
        snackTheme.backgroundColor ??
        (theme.brightness == Brightness.dark
            ? const Color(0xFF2C2C2E)
            : const Color(0xFF1C1C1E));
    final shape =
        widget.shape ??
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Colors.white.withAlpha(24), width: 0.75),
        );
    final textStyle =
        snackTheme.contentTextStyle ??
        const TextStyle(
          color: Colors.white,
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        );
    final showClose =
        _voiceOver ||
        widget.accessibleNavigation ||
        (widget.showCloseIcon ?? snackTheme.showCloseIcon ?? false);

    final pill = Material(
      color: bg,
      elevation: widget.elevation ?? 4,
      shadowColor: Colors.black.withAlpha(70),
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.action == null
            ? () => _startSlideDownExit(reason: SnackBarClosedReason.dismiss)
            : null,
        child: Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: (widget.action != null || showClose) ? 8 : 16,
            top: 10,
            bottom: 10,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: SingleChildScrollView(
                    child: DefaultTextStyle(
                      style: textStyle,
                      child: Semantics(
                        // Прокрутка отделяет текст от liveRegion самого SnackBar.
                        container: true,
                        liveRegion: !_nativeMac,
                        child: widget.content,
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.action != null) ...[
                const SizedBox(width: 8),
                widget.action!,
              ],
              if (showClose)
                Tooltip(
                  message: 'Закрыть уведомление',
                  excludeFromSemantics: true,
                  child: IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 28,
                      minHeight: 28,
                    ),
                    icon: Icon(
                      Icons.close_rounded,
                      semanticLabel: 'Закрыть уведомление',
                      size: 18,
                      color:
                          widget.closeIconColor ?? Colors.white.withAlpha(220),
                    ),
                    onPressed: () => _startSlideDownExit(
                      reason: SnackBarClosedReason.dismiss,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1.0,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: IgnorePointer(
          ignoring: _exiting,
          child: SlideTransition(
            position: _slideAnimation,
            child: FadeTransition(opacity: _fadeAnimation, child: pill),
          ),
        ),
      ),
    );
  }
}
