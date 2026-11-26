import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Переиспользуемая обёртка для полной изоляции прокрутки на Desktop и Web.
///
/// Решает проблему «утекания» (scroll chaining) колеса мыши, жестов трекпада
/// и клавиш навигации (`PageUp`/`PageDown`/`ArrowUp`/`ArrowDown`) из
/// вложенного списка в родительский `SingleChildScrollView` / `ListView`
/// при достижении верхнего или нижнего края (а также на пустых/коротких списках):
///
/// 1. **Колесо мыши (`PointerScrollEvent`)**: внешний `Listener` стоит между
///    внутренним `Scrollable` и родителем. В bubble-фазе, если внутренний
///    `Scrollable` на краю и не зарегистрировал обработчик в
///    `GestureBinding.instance.pointerSignalResolver`, внешний `Listener`
///    регистрирует пустой обработчик `(_) {}` — родитель событие не получает.
/// 2. **Трекпад / вертикальный pan (`AlwaysScrollableScrollPhysics` +
///    `ClampingScrollPhysics`)**: даже пустой/короткий список остаётся
///    вертикальным `Scrollable`, выигрывает арену жестов у родителя и гасит
///    уведомления через `NotificationListener<ScrollNotification>`.
/// 3. **Фокус и клавиатура**: при клике/наведении (если фокус не в `TextField`)
///    активная секция перехватывает `PageUp` / `PageDown` / `ArrowUp` / `ArrowDown`
///    / `Home` / `End` строго в пределах своего `ScrollController`.
/// 4. **Видимый `Scrollbar(thumbVisibility: true)`** на Desktop/Web.
///
/// При [isolate] == `false` (например, на Mobile `< 960px`) прозрачно отдаёт
/// дочерний виджет без блокировки нативного тач-скролла.
class IsolatedScrollArea extends StatefulWidget {
  /// Включить изоляцию прокрутки (Desktop/Web). На Mobile передавайте `false`.
  final bool isolate;

  /// Показывать видимый `Scrollbar(thumbVisibility: true)` в режиме изоляции.
  final bool showScrollbar;

  /// Обрабатывать клавиши `PageUp`/`PageDown`/`ArrowUp`/`ArrowDown`/`Home`/`End`.
  final bool enableKeyboardScroll;

  /// Активировать фокус секции при наведении курсора (если не редактируется текст).
  final bool focusOnHover;

  /// Внешний контроллер прокрутки (опционально; если не задан — создаётся внутренний).
  final ScrollController? controller;

  /// Внешний `FocusNode` секции (опционально).
  final FocusNode? focusNode;

  /// Скругление рамки при активном наведении/фокусе (если [showFocusOutline] = true).
  final BorderRadius? borderRadius;

  /// Показать тонкую подсветку активной секции при наведении/фокусе.
  final bool showFocusOutline;

  /// Строитель внутреннего прокручиваемого виджета (обязательно передавайте
  /// `controller: controller`, `primary: false`, `physics: physics`!).
  final Widget Function(
    BuildContext context,
    ScrollController controller,
    ScrollPhysics physics,
  ) builder;

  const IsolatedScrollArea({
    super.key,
    required this.builder,
    this.isolate = true,
    this.showScrollbar = true,
    this.enableKeyboardScroll = true,
    this.focusOnHover = true,
    this.controller,
    this.focusNode,
    this.borderRadius,
    this.showFocusOutline = false,
  });

  @override
  State<IsolatedScrollArea> createState() => _IsolatedScrollAreaState();
}

class _IsolatedScrollAreaState extends State<IsolatedScrollArea> {
  ScrollController? _ownController;
  FocusNode? _ownFocusNode;
  bool _isHovered = false;
  bool _isFocused = false;

  ScrollController get _controller =>
      widget.controller ?? (_ownController ??= ScrollController());

  FocusNode get _focusNode =>
      widget.focusNode ??
      (_ownFocusNode ??= FocusNode(debugLabel: 'IsolatedScrollArea'));

  @override
  void dispose() {
    _ownController?.dispose();
    _ownFocusNode?.dispose();
    super.dispose();
  }

  /// Проверяет, редактирует ли пользователь в данный момент текстовое поле.
  bool _isEditingText() {
    final primary = FocusManager.instance.primaryFocus;
    final ctx = primary?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// Проверяет, находится ли фокус внутри текстового поля, принадлежащего
  /// этой же секции (например, строка поиска внутри карточки истории).
  bool _hasFocusedEditableDescendant() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    final ctx = primary.context;
    if (ctx == null) return false;
    final isEditable = ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
    if (!isEditable) return false;
    return primary == _focusNode || _focusNode.descendants.contains(primary);
  }

  void _claimFocusIfSafe({bool allowStealFromText = false}) {
    if (!widget.isolate || !widget.enableKeyboardScroll || !mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (!allowStealFromText && _isEditingText()) return;
    if (!_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.isolate || !widget.enableKeyboardScroll) return;
    // Выполняем после текущего кадра, чтобы TextField внутри секции (если кликнули
    // именно по нему) успел получить фокус первым и мы его не перебили.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_hasFocusedEditableDescendant()) return;
      _claimFocusIfSafe(allowStealFromText: false);
    });
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (!widget.isolate) return;
    if (event is PointerScrollEvent ||
        event is PointerScrollInertiaCancelEvent) {
      // В bubble-фазе внутренний Scrollable уже зарегистрировал обработчик,
      // если у него было куда крутиться. Если он на краю или пуст — наша
      // пустая регистрация перехватывает событие и блокирует всплытие родителю.
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {});
      if (widget.enableKeyboardScroll && !_isEditingText()) {
        _claimFocusIfSafe(allowStealFromText: false);
      }
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!widget.isolate || !widget.enableKeyboardScroll) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // Если пользователь печатает в TextField (поиск, ввод суммы и т.п.), не мешаем.
    if (_isEditingText()) {
      return KeyEventResult.ignored;
    }
    if (!_controller.hasClients) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final pos = _controller.position;
    final double? target;
    if (key == LogicalKeyboardKey.arrowDown) {
      target = pos.pixels + 56.0;
    } else if (key == LogicalKeyboardKey.arrowUp) {
      target = pos.pixels - 56.0;
    } else if (key == LogicalKeyboardKey.pageDown) {
      target = pos.pixels + (pos.viewportDimension * 0.85).clamp(120.0, 900.0);
    } else if (key == LogicalKeyboardKey.pageUp) {
      target = pos.pixels - (pos.viewportDimension * 0.85).clamp(120.0, 900.0);
    } else if (key == LogicalKeyboardKey.home) {
      target = pos.minScrollExtent;
    } else if (key == LogicalKeyboardKey.end) {
      target = pos.maxScrollExtent;
    } else {
      return KeyEventResult.ignored;
    }

    final clamped = target.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if ((clamped - pos.pixels).abs() > 0.5) {
      if (event is KeyRepeatEvent) {
        _controller.jumpTo(clamped);
      } else {
        _controller.animateTo(
          clamped,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOut,
        );
      }
    }
    // Возвращаем handled даже на краю списка, чтобы клавиша не скроллила родителя.
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final ScrollPhysics physics = widget.isolate
        ? const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics())
        : const ClampingScrollPhysics();

    Widget child = widget.builder(context, _controller, physics);

    if (!widget.isolate) {
      return child;
    }

    if (widget.showScrollbar) {
      child = Scrollbar(
        controller: _controller,
        thumbVisibility: true,
        interactive: true,
        child: child,
      );
    }

    // Не пропускаем ScrollNotification / OverscrollNotification в родительский
    // Scrollable / RefreshIndicator.
    child = NotificationListener<ScrollNotification>(
      onNotification: (_) => true,
      child: child,
    );

    if (widget.showFocusOutline) {
      final active = _isHovered || _isFocused;
      final accent = Theme.of(context).colorScheme.primary;
      child = AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          borderRadius: widget.borderRadius ?? BorderRadius.circular(12),
          border: Border.all(
            color: active ? accent.withAlpha(70) : Colors.transparent,
            width: 1,
          ),
        ),
        child: child,
      );
    }

    child = Focus(
      focusNode: _focusNode,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (mounted && _isFocused != focused) {
          setState(() => _isFocused = focused);
        }
      },
      onKeyEvent: _handleKeyEvent,
      child: child,
    );

    child = MouseRegion(
      opaque: false,
      onEnter: (_) {
        if (mounted && !_isHovered) {
          setState(() => _isHovered = true);
        }
        if (widget.focusOnHover) {
          _claimFocusIfSafe(allowStealFromText: false);
        }
      },
      onExit: (_) {
        if (mounted && _isHovered) {
          setState(() => _isHovered = false);
        }
      },
      child: child,
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerSignal: _handlePointerSignal,
      child: child,
    );
  }
}
