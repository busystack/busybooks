// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../platform/native_menu_service.dart';
import '../busybooks_glyphs.dart';
import 'buttons.dart';
import 'colors.dart';
import 'header_buttons.dart';
import 'material.dart';
import 'native_menu.dart';
import 'tokens.dart';

class BusyBooksHeaderPopupMenuButton<T> extends StatefulWidget {
  const BusyBooksHeaderPopupMenuButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.itemBuilder,
    required this.onSelected,
    this.onCanceled,
    this.onError,
    this.transparent = true,
    this.elevated = false,
    this.shortcut,
    this.foregroundColor,
    this.backgroundColor,
    this.borderRadius = BusyBooksRadius.headerButton,
    this.highlightWhenOpen = true,
    this.nativeMenuService = const NativeMenuService(),
    this.tooltipPositionDelegate,
  });

  final String tooltip;
  final IconData icon;
  final FutureOr<List<PopupMenuEntry<T>>> Function(BuildContext context)
  itemBuilder;
  final FutureOr<void> Function(T) onSelected;
  final FutureOr<void> Function(Object)? onError;
  final VoidCallback? onCanceled;
  final bool transparent;

  /// Uses the theme's physical button elevation.
  final bool elevated;
  final String? shortcut;
  final Color? foregroundColor;
  final WidgetStateProperty<Color?>? backgroundColor;
  final double borderRadius;
  final bool highlightWhenOpen;
  final NativeMenuService nativeMenuService;
  final TooltipPositionDelegate? tooltipPositionDelegate;

  @override
  State<BusyBooksHeaderPopupMenuButton<T>> createState() =>
      _BusyBooksHeaderPopupMenuButtonState<T>();
}

class _BusyBooksHeaderPopupMenuButtonState<T>
    extends State<BusyBooksHeaderPopupMenuButton<T>> {
  final _triggerKey = GlobalKey();
  BusyBooksMenuSession? _activeMenuSession;
  var _loading = false;
  var _open = false;

  @override
  void dispose() {
    final session = _activeMenuSession;
    _activeMenuSession = null;
    if (session != null) {
      unawaited(session.dismiss());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: _triggerKey,
      // A separate expanded node above the button can retain an old
      // window transform in the iPad accessibility bridge after rotation.
      child: BusyBooksHeaderIconButton(
        expanded: _open,
        tooltip: widget.tooltip,
        tooltipPositionDelegate: widget.tooltipPositionDelegate,
        icon: widget.icon,
        shortcut: widget.shortcut,
        selected: widget.highlightWhenOpen && (_loading || _open),
        transparent: widget.transparent,
        elevated: widget.elevated,
        foregroundColor: widget.foregroundColor,
        backgroundColor: widget.backgroundColor,
        borderRadius: widget.borderRadius,
        onPressed: _loadAndShowMenu,
      ),
    );
  }

  Future<void> _loadAndShowMenu() async {
    if (_loading || _open) {
      return;
    }
    setState(() => _loading = true);
    // A menu response belongs to the context in which it was opened. A
    // rebuilt caller may now represent another buffer or element.
    final onSelected = widget.onSelected;
    final onCanceled = widget.onCanceled;
    final onError = widget.onError;
    try {
      final items = await widget.itemBuilder(context);
      if (!mounted) return;
      if (items.isEmpty) throw StateError('The menu has no available items.');
      final triggerContext = _triggerKey.currentContext;
      if (triggerContext == null || !triggerContext.mounted) {
        return;
      }
      final session = BusyBooksMenuSession();
      _activeMenuSession = session;
      setState(() => _open = true);
      T? selection;
      try {
        selection = await showBusyBooksMenu<T>(
          context: triggerContext,
          anchorContext: triggerContext,
          items: List.unmodifiable(items),
          nativeMenuService: widget.nativeMenuService,
          session: session,
        );
      } finally {
        if (mounted && identical(_activeMenuSession, session)) {
          setState(() {
            _activeMenuSession = null;
            _open = false;
          });
        }
      }
      if (mounted && !session.dismissed) {
        if (selection != null) {
          await onSelected(selection);
        } else {
          onCanceled?.call();
        }
      }
    } catch (error) {
      if (!mounted) return;
      if (onError == null) rethrow;
      await onError(error);
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }
}

typedef BusyBooksMenuTriggerBuilder = Widget Function(
  BuildContext context,
  BusyBooksMenuTriggerDetails trigger,
);

@immutable
class BusyBooksMenuTriggerDetails {
  const BusyBooksMenuTriggerDetails._({
    required this.onPressed,
    required this.focusNode,
    required this.isOpen,
    required GlobalKey anchorKey,
  }) : _anchorKey = anchorKey;

  final VoidCallback? onPressed;
  final FocusNode focusNode;
  final bool isOpen;
  final GlobalKey _anchorKey;

  Widget anchor({required Widget child}) {
    return KeyedSubtree(key: _anchorKey, child: child);
  }
}

/// Compact, labeled toolbar control that opens the host toolkit's menu.
class BusyBooksToolbarMenuButton<T> extends StatelessWidget {
  const BusyBooksToolbarMenuButton({
    super.key,
    required this.label,
    required this.items,
    required this.onSelected,
    this.active = false,
  });

  final String label;
  final List<PopupMenuEntry<T>> items;
  final ValueChanged<T> onSelected;
  final bool active;

  @override
  Widget build(BuildContext context) => BusyBooksMenuButton<T>(
    tooltip: label,
    items: items,
    onSelected: onSelected,
    triggerBuilder: (context, trigger) => trigger.anchor(
      child: Semantics(
        selected: active,
        child: BusyBooksPushButton.standard(
          focusNode: trigger.focusNode,
          onPressed: trigger.onPressed,
          style: ButtonStyle(
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: BusyBooksSpacing.sm),
            ),
            backgroundColor: active || trigger.isOpen
                ? WidgetStatePropertyAll(
                    BusyBooksSurfaceColors.of(context).controlActive,
                  )
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label),
              const SizedBox(width: BusyBooksSpacing.xs),
              const Icon(
                BusyBooksGlyphs.downArrow,
                size: BusyBooksSizes.iconSm,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// A shared trigger for host-toolkit menus.
class BusyBooksMenuButton<T> extends StatefulWidget {
  const BusyBooksMenuButton({
    super.key,
    required this.tooltip,
    required this.items,
    required this.onSelected,
    required this.triggerBuilder,
    this.enabled = true,
    this.nativeMenuService = const NativeMenuService(),
  });

  final String tooltip;
  final List<PopupMenuEntry<T>> items;
  final ValueChanged<T> onSelected;
  final BusyBooksMenuTriggerBuilder triggerBuilder;
  final bool enabled;
  final NativeMenuService nativeMenuService;

  @override
  State<BusyBooksMenuButton<T>> createState() => _BusyBooksMenuButtonState<T>();
}

class _BusyBooksMenuButtonState<T> extends State<BusyBooksMenuButton<T>> {
  final _triggerKey = GlobalKey();
  final _anchorKey = GlobalKey();
  late final FocusNode _focusNode;
  BusyBooksMenuSession? _activeMenuSession;
  var _open = false;

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(
      debugLabel: 'BusyBooks menu trigger',
      onKeyEvent: _handleKeyEvent,
    );
  }

  @override
  void didUpdateWidget(covariant BusyBooksMenuButton<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled && _open) {
      _closeMenu();
    }
  }

  @override
  void dispose() {
    final session = _activeMenuSession;
    _activeMenuSession = null;
    if (session != null) {
      unawaited(session.dismiss());
    }
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final trigger = BusyBooksMenuTriggerDetails._(
      onPressed: widget.enabled ? _toggleMenu : null,
      focusNode: _focusNode,
      isOpen: _open,
      anchorKey: _anchorKey,
    );
    return KeyedSubtree(
      key: _triggerKey,
      child: widget.triggerBuilder(context, trigger),
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!widget.enabled || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (isBusyBooksContextMenuKeyEvent(event) ||
        event.logicalKey == LogicalKeyboardKey.arrowDown ||
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.space) {
      if (!_open) {
        unawaited(_openMenu(focusFirst: true));
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _open) {
      _closeMenu();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _toggleMenu() {
    if (_open) {
      _closeMenu();
      return;
    }
    unawaited(_openMenu());
  }

  Future<void> _openMenu({bool focusFirst = false}) async {
    final triggerContext = _triggerKey.currentContext;
    if (!widget.enabled ||
        _open ||
        triggerContext == null ||
        widget.items.isEmpty) {
      return;
    }
    final items = List<PopupMenuEntry<T>>.unmodifiable(widget.items);
    final onSelected = widget.onSelected;
    final session = BusyBooksMenuSession();
    _activeMenuSession = session;
    setState(() => _open = true);

    T? selection;
    try {
      final anchorContext = _anchorKey.currentContext ?? triggerContext;
      selection = await showBusyBooksMenu<T>(
        context: triggerContext,
        anchorContext: anchorContext,
        items: items,
        nativeMenuService: widget.nativeMenuService,
        session: session,
        focusFirst: focusFirst,
      );
    } finally {
      if (mounted && identical(_activeMenuSession, session)) {
        setState(() {
          _activeMenuSession = null;
          _open = false;
        });
      }
    }
    if (mounted && !session.dismissed && selection != null) {
      onSelected(selection);
    }
  }

  void _closeMenu() {
    final session = _activeMenuSession;
    if (session == null) {
      return;
    }
    setState(() {
      _activeMenuSession = null;
      _open = false;
    });
    unawaited(session.dismiss());
  }
}
