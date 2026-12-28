// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.

import 'package:flutter/widgets.dart';

import 'colors.dart';
import 'material.dart';
import 'tokens.dart';

class BusyBooksClamp extends StatelessWidget {
  const BusyBooksClamp({
    super.key,
    required this.child,
    this.maxWidth = 680,
    this.scrollable = true,
    this.center = true,
    this.padding = EdgeInsets.zero,
    this.margin = const EdgeInsets.all(BusyBooksSpacing.lg),
    this.controller,
  });

  final Widget child;
  final double maxWidth;
  final bool scrollable;
  final bool center;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final clamped = Container(
      constraints: BoxConstraints(maxWidth: maxWidth),
      margin: margin,
      padding: padding,
      child: child,
    );

    final body = center
        ? Align(alignment: Alignment.topCenter, child: clamped)
        : clamped;

    return scrollable
        ? SingleChildScrollView(controller: controller, child: body)
        : body;
  }
}

/// Semantic parent surfaces that can contain a grouped card.
enum BusyBooksSurfaceRole { window, view, sidebar, dialog, popover }

class BusyBooksSurfaceScope extends InheritedWidget {
  const BusyBooksSurfaceScope({
    super.key,
    required this.role,
    required super.child,
  });

  final BusyBooksSurfaceRole role;

  static BusyBooksSurfaceRole roleOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<BusyBooksSurfaceScope>()
            ?.role ??
        BusyBooksSurfaceRole.window;
  }

  @override
  bool updateShouldNotify(BusyBooksSurfaceScope oldWidget) {
    return role != oldWidget.role;
  }
}

Color busyBooksGroupedSurfaceColor(
  BuildContext context, {
  BusyBooksSurfaceRole? parentRole,
}) {
  final colors = BusyBooksSurfaceColors.of(context);
  final role = parentRole ?? BusyBooksSurfaceScope.roleOf(context);
  if (role == BusyBooksSurfaceRole.window) {
    return colors.card;
  }
  final parent = switch (role) {
    BusyBooksSurfaceRole.window => colors.window,
    BusyBooksSurfaceRole.view => colors.view,
    BusyBooksSurfaceRole.sidebar => colors.sidebar,
    BusyBooksSurfaceRole.dialog => colors.dialog,
    BusyBooksSurfaceRole.popover => colors.popover,
  };
  return Color.alphaBlend(colors.groupedSurface, parent);
}

class BusyBooksSurface extends StatelessWidget {
  const BusyBooksSurface({
    super.key,
    required this.child,
    this.filled = true,
    this.color,
    this.side,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;
  final bool filled;
  final Color? color;
  final BorderSide? side;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final cardTheme = CardTheme.of(context);
    final surfaceColors = BusyBooksSurfaceColors.of(context);
    final fallbackShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(BusyBooksRadius.lg),
    );
    final themedShape = cardTheme.shape;
    final ShapeBorder shape;
    if (themedShape is OutlinedBorder) {
      shape = side == null ? themedShape : themedShape.copyWith(side: side);
    } else if (themedShape != null && side == null) {
      shape = themedShape;
    } else {
      shape = fallbackShape.copyWith(side: side ?? BorderSide.none);
    }
    final surfaceColor = filled
        ? color ?? cardTheme.color ?? surfaceColors.card
        : Colors.transparent;
    if (filled) {
      final shadowShape = shape is OutlinedBorder
          ? shape.copyWith(side: BorderSide.none)
          : shape;
      return DecoratedBox(
        decoration: ShapeDecoration(
          shape: shadowShape,
          shadows: BusyBooksShadow.nativeCardShadowsFor(context),
        ),
        child: Card(
          margin: EdgeInsets.zero,
          semanticContainer: false,
          color: surfaceColor,
          shadowColor: Colors.transparent,
          shape: shape,
          clipBehavior: clipBehavior,
          child: child,
        ),
      );
    }
    return Material(
      color: Colors.transparent,
      elevation: 0,
      surfaceTintColor: cardTheme.surfaceTintColor ?? Colors.transparent,
      shape: shape,
      clipBehavior: clipBehavior,
      child: child,
    );
  }
}

/// The single semantic raised surface for grouped rows and cards.
class BusyBooksGroupedSurface extends StatelessWidget {
  const BusyBooksGroupedSurface({
    super.key,
    required this.child,
    this.clipBehavior = Clip.antiAlias,
    this.focused = false,
  });

  final Widget child;
  final Clip clipBehavior;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);
    return BusyBooksSurface(
      color: busyBooksGroupedSurfaceColor(context),
      side: focused
          ? BorderSide(
              color: Theme.of(context).colorScheme.primary,
              width: BusyBooksStroke.focus,
            )
          : highContrast
          ? BorderSide(color: Theme.of(context).colorScheme.outline)
          : null,
      clipBehavior: clipBehavior,
      child: child,
    );
  }
}
