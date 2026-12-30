import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';

import 'design/material.dart';

import 'busybooks_glyphs.dart';
import 'design/colors.dart';
import 'design/menu_entry.dart';

/// Invalidates every pending answer when the workspace changes publication.
class IPadMenuOwner extends InheritedWidget {
  const IPadMenuOwner({
    super.key,
    required this.revision,
    required super.child,
  });
  final ValueNotifier<int> revision;
  @override
  bool updateShouldNotify(IPadMenuOwner oldWidget) =>
      oldWidget.revision != revision;
}

/// A single route owns every depth. A late cancellation can never pop a
/// confirmation, a replacement menu or the next book's page.
Future<T?> showIPadMenu<T>(
  BuildContext context,
  Rect anchor,
  List<PopupMenuEntry<T>> items, {
  void Function(VoidCallback)? own,
  bool focusFirst = false,
}) async {
  final navigator = Navigator.of(context);
  final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final local = anchor.shift(-overlay.localToGlobal(Offset.zero));
  late final RawDialogRoute<T> route;
  final previous = FocusManager.instance.primaryFocus;
  final origin = ModalRoute.of(context);
  final owner = context
      .getInheritedWidgetOfExactType<IPadMenuOwner>()
      ?.revision;
  final revision = owner?.value;
  var cancelled = false, finishing = false;
  bool current() => !cancelled && context.mounted && owner?.value == revision;
  void finish([T? value]) {
    if (finishing) return;
    finishing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) {
        navigator.removeRoute(
          route,
          current() && route.isCurrent ? value : null,
        );
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void cancel() {
    cancelled = true;
    finish();
  }

  route = RawDialogRoute<T>(
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black12,
    transitionDuration: Duration.zero,
    pageBuilder: (menuContext, _, _) => IPadContextSurface(
      anchor: local,
      width: MediaQuery.textScalerOf(menuContext).scale(16) > 21 ? 440 : 322,
      child: _Menu(items, finish, cancel, focusFirst),
    ),
  );
  owner?.addListener(cancel);
  own?.call(cancel);
  try {
    final result = await navigator.push(route);
    if (context.mounted &&
        origin?.isCurrent == true &&
        owner?.value == revision &&
        previous?.context?.mounted == true &&
        previous!.canRequestFocus) {
      previous.requestFocus();
    }
    return current() ? result : null;
  } finally {
    owner?.removeListener(cancel);
  }
}

/// Coordinates are local to the safe-area navigator. Keyboard occlusion is
/// applied once here, independent of the document's viewport.
class IPadContextSurface extends StatelessWidget {
  const IPadContextSurface({
    super.key,
    required this.anchor,
    required this.width,
    required this.child,
  });
  final Rect anchor;
  final double width;
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: CustomSingleChildLayout(
      delegate: _Position(anchor, width),
      child: Material(
        color: BusyBooksSurfaceColors.of(context).popover,
        elevation: 10,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    ),
  );
}

class _Position extends SingleChildLayoutDelegate {
  const _Position(this.anchor, this.width);
  final Rect anchor;
  final double width;
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final w = math.max(0.0, constraints.maxWidth - 16);
    return BoxConstraints.tightFor(
      width: constraints.maxWidth < 560 ? w : math.min(width, w),
    ).copyWith(maxHeight: math.max(0, constraints.maxHeight - 16));
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final bottom = size.height - childSize.height - 8;
    if (size.width < 560) return Offset(8, math.max(0, bottom));
    final x = anchor.center.dx - childSize.width / 2;
    final y = anchor.bottom + 6 <= bottom
        ? anchor.bottom + 6
        : anchor.top - childSize.height - 6;
    return Offset(
      x.clamp(8, math.max(8, size.width - childSize.width - 8)),
      y.clamp(8, math.max(8, bottom)),
    );
  }

  @override
  bool shouldRelayout(_Position old) =>
      anchor != old.anchor || width != old.width;
}

class _Menu<T> extends StatefulWidget {
  const _Menu(this.items, this.finish, this.cancel, this.focusFirst);
  final VoidCallback cancel;
  final bool focusFirst;
  final List<PopupMenuEntry<T>> items;
  final ValueChanged<T> finish;
  @override
  State<_Menu<T>> createState() => _MenuState<T>();
}

class _MenuState<T> extends State<_Menu<T>> {
  final levels = <BusyBooksSubmenuItem<T>>[];
  final _nodes = <PopupMenuEntry<T>, FocusNode>{};
  final _scope = FocusNode(skipTraversal: true);
  FocusNode _node(PopupMenuEntry<T> item) => _nodes.putIfAbsent(
    item,
    () => FocusNode(
      debugLabel: switch (item) {
        BusyBooksPopupMenuItem<T> i => i.label,
        BusyBooksSubmenuItem<T> i => i.label,
        _ => null,
      },
    ),
  );
  List<PopupMenuEntry<T>> get items => levels.lastOrNull?.items ?? widget.items;
  List<PopupMenuEntry<T>> get enabled => items
      .where(
        (item) =>
            item is BusyBooksPopupMenuItem<T> && item.enabled ||
            item is BusyBooksSubmenuItem<T> && item.enabled,
      )
      .toList();

  @override
  void initState() {
    super.initState();
    _focus(widget.focusFirst ? enabled.firstOrNull : null);
  }

  @override
  void dispose() {
    _scope.dispose();
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _focus(PopupMenuEntry<T>? item) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final target = item == null ? _scope : _node(item);
      final row = target.context;
      if (row == null) return;
      target.requestFocus();
      if (item != null) Scrollable.ensureVisible(row, alignment: .5);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _back() {
    if (levels.isEmpty) {
      widget.cancel();
      return;
    }
    final parent = levels.last;
    setState(levels.removeLast);
    _focus(parent);
  }

  void _activate(PopupMenuEntry<T> item) {
    if (item is BusyBooksSubmenuItem<T> && item.enabled) {
      setState(() => levels.add(item));
      _focus(enabled.firstOrNull);
    } else if (item is BusyBooksPopupMenuItem<T> && item.enabled) {
      widget.finish(item.menuValue);
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final rows = enabled;
    final index = rows.indexWhere((i) => _node(i).hasFocus);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    if (key == LogicalKeyboardKey.escape ||
        key ==
            (rtl
                ? LogicalKeyboardKey.arrowRight
                : LogicalKeyboardKey.arrowLeft)) {
      if (event is KeyDownEvent) _back();
    } else if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.home ||
        key == LogicalKeyboardKey.end) {
      if (rows.isNotEmpty) {
        final next = key == LogicalKeyboardKey.home
            ? 0
            : key == LogicalKeyboardKey.end
            ? rows.length - 1
            : key == LogicalKeyboardKey.arrowDown
            ? (index + 1) % rows.length
            : index < 1
            ? rows.length - 1
            : index - 1;
        _focus(rows[next]);
      }
    } else if (index >= 0 &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.space ||
            key ==
                    (rtl
                        ? LogicalKeyboardKey.arrowLeft
                        : LogicalKeyboardKey.arrowRight) &&
                rows[index] is BusyBooksSubmenuItem<T>)) {
      if (event is KeyDownEvent) _activate(rows[index]);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final current = levels.lastOrNull;
    return Focus(
      focusNode: _scope,
      onKeyEvent: _key,
      child: SingleChildScrollView(
        key: ObjectKey(current),
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (current != null) ...[
              _row(current.label, _back, icon: BusyBooksGlyphs.back),
              const Divider(height: 1),
            ],
            for (final item in items)
              if (item is BusyBooksSubmenuItem<T>)
                _row(
                  item.label,
                  item.enabled ? () => _activate(item) : null,
                  node: _node(item),
                  trailing: const Icon(BusyBooksGlyphs.forward, size: 18),
                )
              else if (item is BusyBooksPopupMenuItem<T>)
                _row(
                  item.label,
                  item.enabled ? () => _activate(item) : null,
                  node: _node(item),
                  icon: item.icon,
                  iconColor: item.iconColor,
                  destructive: item.destructive,
                  checked: item.trailingCheck || item.checked
                      ? item.checked
                      : null,
                  trailing: item.checked
                      ? const Icon(BusyBooksGlyphs.check, size: 20)
                      : item.shortcut == null
                      ? null
                      : Text(item.shortcut!),
                )
              else if (item is PopupMenuDivider)
                const Divider(height: 1),
          ],
        ),
      ),
    );
  }

  Widget _row(
    String label,
    VoidCallback? tap, {
    FocusNode? node,
    IconData? icon,
    Color? iconColor,
    Widget? trailing,
    bool? checked,
    bool destructive = false,
  }) {
    final theme = Theme.of(context);
    final stacked =
        trailing is Text && MediaQuery.textScalerOf(context).scale(16) > 21;
    final color = tap == null
        ? theme.disabledColor
        : destructive
        ? theme.colorScheme.error
        : theme.colorScheme.onSurface;
    return Semantics(
      button: true,
      enabled: tap != null,
      checked: checked,
      child: InkWell(
        focusNode: node,
        canRequestFocus: tap != null,
        onTap: tap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, color: iconColor ?? color, size: 20),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.bodyLarge?.copyWith(color: color),
                    ),
                    if (stacked)
                      DefaultTextStyle.merge(
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: color,
                        ),
                        child: trailing,
                      ),
                  ],
                ),
              ),
              if (trailing != null && !stacked) ...[
                const SizedBox(width: 8),
                trailing,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
