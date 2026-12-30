import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'design/material.dart';

import 'busybooks_glyphs.dart';
import 'design/colors.dart';
import 'design/menu_entry.dart';

/// A single route owns every depth. A late cancellation can never pop a
/// confirmation, a replacement menu or the next book's page.
Future<T?> showIPadMenu<T>(
  BuildContext context,
  Rect anchor,
  List<PopupMenuEntry<T>> items, {
  void Function(VoidCallback)? own,
}) async {
  final navigator = Navigator.of(context);
  final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final local = anchor.shift(-overlay.localToGlobal(Offset.zero));
  late final RawDialogRoute<T> route;
  void finish([T? value]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) navigator.removeRoute(route, value);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  route = RawDialogRoute<T>(
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black12,
    transitionDuration: Duration.zero,
    pageBuilder: (_, _, _) => IPadContextSurface(
      anchor: local,
      width: 322,
      child: _Menu(items, finish),
    ),
  );
  own?.call(finish);
  final result = await navigator.push(route);
  return context.mounted ? result : null;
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
  const _Menu(this.items, this.finish);
  final List<PopupMenuEntry<T>> items;
  final ValueChanged<T> finish;
  @override
  State<_Menu<T>> createState() => _MenuState<T>();
}

class _MenuState<T> extends State<_Menu<T>> {
  final levels = <BusyBooksSubmenuItem<T>>[];
  @override
  Widget build(BuildContext context) {
    final current = levels.lastOrNull;
    return ListView(
      key: ObjectKey(current),
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(vertical: 6),
      children: [
        if (current != null) ...[
          _row(
            current.label,
            () => setState(levels.removeLast),
            icon: BusyBooksGlyphs.back,
          ),
          const Divider(height: 1),
        ],
        for (final item in current?.items ?? widget.items)
          if (item is BusyBooksSubmenuItem<T>)
            _row(
              item.label,
              item.enabled ? () => setState(() => levels.add(item)) : null,
              trailing: const Icon(BusyBooksGlyphs.forward, size: 18),
            )
          else if (item is BusyBooksPopupMenuItem<T>)
            _row(
              item.label,
              item.enabled ? () => widget.finish(item.menuValue) : null,
              icon: item.icon,
              iconColor: item.iconColor,
              destructive: item.destructive,
              checked: item.trailingCheck || item.checked ? item.checked : null,
              trailing: item.checked
                  ? const Icon(BusyBooksGlyphs.check, size: 20)
                  : item.shortcut == null
                  ? null
                  : Text(item.shortcut!),
            )
          else if (item is PopupMenuDivider)
            const Divider(height: 1),
      ],
    );
  }

  Widget _row(
    String label,
    VoidCallback? tap, {
    IconData? icon,
    Color? iconColor,
    Widget? trailing,
    bool? checked,
    bool destructive = false,
  }) {
    final theme = Theme.of(context);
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
                child: Text(
                  label,
                  style: theme.textTheme.bodyLarge?.copyWith(color: color),
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 8), trailing],
            ],
          ),
        ),
      ),
    );
  }
}
