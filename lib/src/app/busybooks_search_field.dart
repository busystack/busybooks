// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:yaru/yaru.dart';

import '../platform/app_platform.dart';
import 'busybooks_design.dart';

/// Identifies local query input to the application's early keyboard route.
/// No ancestor lookup is needed while focus detaches during navigation.
class BusyBooksSearchFocusNode extends FocusNode {
  BusyBooksSearchFocusNode()
    : super(debugLabel: 'BusyBooksSearchField text entry');
}

/// Ancestor dismissal and command handlers must leave composition keys local.
bool busyBooksTextInputComposing() {
  final target = FocusManager.instance.primaryFocus?.context;
  final field = target?.findAncestorWidgetOfExactType<TextField>();
  final editable = target?.widget is EditableText
      ? target!.widget as EditableText
      : target?.findAncestorWidgetOfExactType<EditableText>();
  final range = (field?.controller ?? editable?.controller)?.value.composing;
  return range != null && range.isValid && !range.isCollapsed;
}

/// Keep input editing local without shadowing application navigation (for
/// example Alt+Left) with a second complete platform shortcut map.
class BusyBooksLocalTextEditingShortcuts extends StatelessWidget {
  const BusyBooksLocalTextEditingShortcuts({super.key, required this.child});

  final Widget child;
  static const bindings = <ShortcutActivator, Intent>{
    SingleActivator(LogicalKeyboardKey.keyA, control: true):
        SelectAllTextIntent(SelectionChangedCause.keyboard),
    SingleActivator(LogicalKeyboardKey.keyC, control: true):
        CopySelectionTextIntent.copy,
    SingleActivator(LogicalKeyboardKey.insert, control: true):
        CopySelectionTextIntent.copy,
    SingleActivator(LogicalKeyboardKey.keyX, control: true):
        CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
    SingleActivator(LogicalKeyboardKey.delete, shift: true):
        CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
    SingleActivator(LogicalKeyboardKey.keyV, control: true): PasteTextIntent(
      SelectionChangedCause.keyboard,
    ),
    SingleActivator(LogicalKeyboardKey.insert, shift: true): PasteTextIntent(
      SelectionChangedCause.keyboard,
    ),
    SingleActivator(LogicalKeyboardKey.keyZ, control: true): UndoTextIntent(
      SelectionChangedCause.keyboard,
    ),
    SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true):
        RedoTextIntent(SelectionChangedCause.keyboard),
  };

  @override
  Widget build(BuildContext context) =>
      Shortcuts(shortcuts: bindings, child: child);
}

/// Flutter counterpart to BusyBooks's native Linux `GtkSearchEntry`.
///
/// The native entry cannot be embedded in Flutter-owned layouts. This uses the
/// Yaru input theme shared by the rest of the application instead of
/// [YaruSearchField], whose borderless pill geometry is intended for Flutter
/// title bars rather than GTK-style entries inside a sidebar.
class BusyBooksSearchField extends StatefulWidget {
  const BusyBooksSearchField({
    super.key,
    this.controller,
    this.hintText,
    this.autofocus = false,
    this.focusRequest = 0,
    this.onChanged,
    this.onSubmitted,
    this.onMoveSelection,
    this.onClear,
    this.onEscape,
    this.clearButtonSemanticLabel,
    this.clearOnEscape = true,
    this.tooltipPositionDelegate,
  });

  final TextEditingController? controller;
  final String? hintText;
  final bool autofocus;

  /// Increment this value to focus the themed text entry again.
  final int focusRequest;

  final ValueChanged<String>? onChanged;
  final ValueChanged<String?>? onSubmitted;
  final ValueChanged<int>? onMoveSelection;
  final VoidCallback? onClear;
  final VoidCallback? onEscape;
  final String? clearButtonSemanticLabel;
  final bool clearOnEscape;
  final TooltipPositionDelegate? tooltipPositionDelegate;

  @override
  State<BusyBooksSearchField> createState() => _BusyBooksSearchFieldState();
}

class _BusyBooksSearchFieldState extends State<BusyBooksSearchField> {
  late TextEditingController _controller;
  late bool _textIsEmpty;
  final _focusNode = BusyBooksSearchFocusNode();

  @override
  void initState() {
    super.initState();
    _attachController();
    if (widget.autofocus || widget.focusRequest > 0) _requestTextFocus();
  }

  @override
  void didUpdateWidget(covariant BusyBooksSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _controller.removeListener(_handleControllerChanged);
      if (oldWidget.controller == null) {
        _controller.dispose();
      }
      _attachController();
    }
    if (oldWidget.focusRequest != widget.focusRequest) {
      _requestTextFocus();
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_handleControllerChanged);
    if (widget.controller == null) {
      _controller.dispose();
    }
    _focusNode.dispose();
    super.dispose();
  }

  void _attachController() {
    _controller = widget.controller ?? TextEditingController();
    _textIsEmpty = _controller.text.isEmpty;
    _controller.addListener(_handleControllerChanged);
  }

  void _handleControllerChanged() {
    final textIsEmpty = _controller.text.isEmpty;
    if (textIsEmpty != _textIsEmpty) {
      setState(() => _textIsEmpty = textIsEmpty);
    }
  }

  void _requestTextFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
      }
    });
  }

  void _clear() {
    final hadText = _controller.text.isNotEmpty;
    final onClear = widget.onClear;
    if (onClear != null) {
      onClear();
    }
    _controller.clear();
    if (onClear == null && hadText) {
      // TextField does not report programmatic controller changes through
      // onChanged, so keep onChanged-only search owners in sync.
      widget.onChanged?.call('');
    }
  }

  @override
  Widget build(BuildContext context) {
    _focusNode.onKeyEvent = (_, event) {
      if ((event is! KeyDownEvent && event is! KeyRepeatEvent) ||
          (_controller.value.composing.isValid &&
              !_controller.value.composing.isCollapsed)) {
        return KeyEventResult.ignored;
      }
      final keyboard = HardwareKeyboard.instance;
      if (keyboard.isControlPressed ||
          keyboard.isAltPressed ||
          keyboard.isMetaPressed ||
          keyboard.isShiftPressed) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.enter &&
          widget.onSubmitted != null) {
        widget.onSubmitted!(_controller.text);
        return KeyEventResult.handled;
      }
      if ((event.logicalKey == LogicalKeyboardKey.arrowDown ||
              event.logicalKey == LogicalKeyboardKey.arrowUp) &&
          widget.onMoveSelection != null) {
        widget.onMoveSelection!(
          event.logicalKey == LogicalKeyboardKey.arrowDown ? 1 : -1,
        );
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };
    final theme = Theme.of(context);
    final clearLabel =
        widget.clearButtonSemanticLabel ??
        MaterialLocalizations.of(context).clearButtonTooltip;
    return Focus(
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            !(_controller.value.composing.isValid &&
                !_controller.value.composing.isCollapsed)) {
          if (widget.clearOnEscape) _clear();
          widget.onEscape?.call();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: SizedBox(
        height: isIPad
            ? math.max(
                44.0,
                MediaQuery.textScalerOf(
                          context,
                        ).scale(theme.textTheme.titleMedium?.fontSize ?? 16) *
                        1.5 +
                    12,
              )
            : kYaruTitleBarItemHeight,
        // Query editing stays local even if an application command acquires
        // one of the platform's ordinary text-editing combinations.
        child: BusyBooksLocalTextEditingShortcuts(
          child: TextField(
            contextMenuBuilder: busyBooksTextContextMenu,
            controller: _controller,
            focusNode: _focusNode,
            autofocus: widget.autofocus,
            textInputAction: TextInputAction.search,
            textAlignVertical: TextAlignVertical.center,
            cursorWidth: 1,
            onChanged: widget.onChanged,
            onSubmitted: widget.onSubmitted,
            decoration: InputDecoration(
              hintText: widget.hintText,
              filled: true,
              fillColor: theme.colorScheme.surface,
              prefixIcon: const Icon(YaruIcons.search),
              prefixIconConstraints: BoxConstraints.tightFor(
                width: isIPad ? 44.0 : kYaruTitleBarItemHeight,
              ),
              suffixIcon: _textIsEmpty
                  ? null
                  : BusyBooksHeaderTooltip(
                      message: clearLabel,
                      positionDelegate: widget.tooltipPositionDelegate,
                      child: IconButton(
                        onPressed: _clear,
                        icon: Semantics(
                          label: clearLabel,
                          child: const Icon(YaruIcons.edit_clear),
                        ),
                      ),
                    ),
              suffixIconConstraints: BoxConstraints.tightFor(
                width: isIPad ? 44.0 : kYaruTitleBarItemHeight,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
