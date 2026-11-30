// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../platform/gtk_header_icon_service.dart';
import '../busybooks_design.dart';
import '../busybooks_glyphs.dart';
import '../command_registry.dart';
import '../localization.dart';
import 'linux_window_host.dart';

abstract final class BusyBooksLinuxHeaderStyle {
  static const double activeForegroundOpacity = 1;
  static const double inactiveForegroundOpacity = .50;
  static const double disabledActiveForegroundOpacity = .38;
  static const double disabledInactiveForegroundOpacity = .19;
  static const double hoverBackgroundStrength = .07;
  static const double pressedBackgroundStrength = .16;
  static const double selectedBackgroundStrength = .10;
  static const double selectedHoverBackgroundStrength = .13;
  static const double selectedPressedBackgroundStrength = .19;
}

class LinuxPageHeaderInsetsScope extends InheritedWidget {
  const LinuxPageHeaderInsetsScope({
    super.key,
    required this.leftObstruction,
    required this.rightObstruction,
    required super.child,
  });

  final double leftObstruction;
  final double rightObstruction;

  static const _fallback = LinuxPageHeaderInsetsScope(
    leftObstruction: 0,
    rightObstruction: 0,
    child: SizedBox.shrink(),
  );

  static LinuxPageHeaderInsetsScope of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<LinuxPageHeaderInsetsScope>() ??
      _fallback;

  @override
  bool updateShouldNotify(LinuxPageHeaderInsetsScope oldWidget) =>
      leftObstruction != oldWidget.leftObstruction ||
      rightObstruction != oldWidget.rightObstruction;
}

Color busyBooksLinuxHeaderForeground(
  BuildContext context, {
  bool disabled = false,
}) {
  final active = LinuxWindowMetricsScope.of(context).windowActive;
  final opacity = switch ((active, disabled)) {
    (true, false) => BusyBooksLinuxHeaderStyle.activeForegroundOpacity,
    (false, false) => BusyBooksLinuxHeaderStyle.inactiveForegroundOpacity,
    (true, true) => BusyBooksLinuxHeaderStyle.disabledActiveForegroundOpacity,
    (false, true) =>
      BusyBooksLinuxHeaderStyle.disabledInactiveForegroundOpacity,
  };
  final foreground = BusyBooksSurfaceColors.of(context).foreground;
  return foreground.withValues(alpha: foreground.a * opacity);
}

WidgetStateProperty<Color?> busyBooksLinuxHeaderControlBackground(
  BuildContext context,
) {
  final foreground = busyBooksLinuxHeaderForeground(context);
  Color layer(double strength) =>
      foreground.withValues(alpha: foreground.a * strength);
  return WidgetStateProperty.resolveWith((states) {
    if (states.contains(WidgetState.disabled)) {
      return BusyBooksLinuxPalette.transparent;
    }
    final selected = states.contains(WidgetState.selected);
    final pressed = states.contains(WidgetState.pressed);
    final hovered = states.contains(WidgetState.hovered);
    if (selected && pressed) {
      return layer(BusyBooksLinuxHeaderStyle.selectedPressedBackgroundStrength);
    }
    if (selected && hovered) {
      return layer(BusyBooksLinuxHeaderStyle.selectedHoverBackgroundStrength);
    }
    if (pressed) {
      return layer(BusyBooksLinuxHeaderStyle.pressedBackgroundStrength);
    }
    if (selected) {
      return layer(BusyBooksLinuxHeaderStyle.selectedBackgroundStrength);
    }
    if (hovered) {
      return layer(BusyBooksLinuxHeaderStyle.hoverBackgroundStrength);
    }
    return BusyBooksLinuxPalette.transparent;
  });
}

/// An application-header icon button with neutral GTK-style state layers.
///
/// Selection remains available to semantics and paints a subtle neutral
/// background, but never changes the symbolic icon to the accent color.
class BusyBooksLinuxHeaderIconButton extends StatelessWidget {
  const BusyBooksLinuxHeaderIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.nativeIcon,
    this.selected = false,
    this.shortcut,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final BusyBooksLinuxHeaderIcon? nativeIcon;
  final bool selected;
  final String? shortcut;

  @override
  Widget build(BuildContext context) {
    return BusyBooksHeaderIconButton(
      tooltip: tooltip,
      icon: icon,
      nativeIcon: nativeIcon,
      selected: selected,
      shortcut: shortcut,
      foregroundColor: busyBooksLinuxHeaderForeground(context),
      disabledForegroundColor: busyBooksLinuxHeaderForeground(
        context,
        disabled: true,
      ),
      backgroundColor: busyBooksLinuxHeaderControlBackground(context),
      overlayColor: const WidgetStatePropertyAll(
        BusyBooksLinuxPalette.transparent,
      ),
      onPressed: onPressed,
    );
  }
}

class BusyBooksLinuxSidebarToggle extends StatelessWidget {
  const BusyBooksLinuxSidebarToggle({super.key, required this.expanded});

  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final registry = BusyBooksCommandRegistryScope.maybeOf(context);
    final command = registry?[BusyBooksCommandIds.sidebar];
    return BusyBooksHeaderIconButton(
      tooltip: expanded ? context.l10n.hideSidebar : context.l10n.showSidebar,
      icon: BusyBooksGlyphs.sidebar,
      selected: expanded,
      shortcut: command?.shortcut?.label,
      onPressed: command?.canExecute == true
          ? () => registry!.execute(BusyBooksCommandIds.sidebar)
          : null,
    );
  }
}

class BusyBooksLinuxHeaderControlGroup extends StatelessWidget {
  const BusyBooksLinuxHeaderControlGroup({
    super.key,
    required this.children,
    this.tooltipPositionDelegate,
  });

  final List<Widget> children;
  final TooltipPositionDelegate? tooltipPositionDelegate;

  static double widthFor(int buttons, {double? additionalControlWidth}) {
    final controls = buttons + (additionalControlWidth == null ? 0 : 1);
    return BusyBooksSizes.iconButton * buttons +
        (additionalControlWidth ?? 0) +
        math.max(0, controls - 1) * BusyBooksSpacing.headerInset;
  }

  @override
  Widget build(BuildContext context) {
    return BusyBooksHeaderControlStyleScope(
      tooltipPositionDelegate:
          tooltipPositionDelegate ??
          (info) => BusyBooksTooltipStyle.belowHeader(context, info),
      foregroundColor: busyBooksLinuxHeaderForeground(context),
      disabledForegroundColor: busyBooksLinuxHeaderForeground(
        context,
        disabled: true,
      ),
      backgroundColor: busyBooksLinuxHeaderControlBackground(context),
      overlayColor: const WidgetStatePropertyAll(
        BusyBooksLinuxPalette.transparent,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var index = 0; index < children.length; index++) ...[
            if (index > 0) const SizedBox(width: BusyBooksSpacing.headerInset),
            children[index],
          ],
        ],
      ),
    );
  }
}

TextStyle busyBooksLinuxHeaderTitleStyle(BuildContext context) {
  return Theme.of(context).textTheme.titleSmall!.copyWith(
    fontWeight: FontWeight.w600,
    color: busyBooksLinuxHeaderForeground(context),
  );
}

TextStyle busyBooksLinuxHeaderBrandStyle(BuildContext context) =>
    busyBooksLinuxHeaderTitleStyle(context)
        .copyWith(fontWeight: FontWeight.w700);

enum _BusyBooksLinuxHeaderSlot { leading, title, trailing }

enum BusyBooksLinuxHeaderCenterAllocation {
  centeredBetweenControls,
  fillBetweenControls,
}

/// GTK-style application header geometry with an explicit center allocation.
class BusyBooksLinuxHeaderLayout extends StatelessWidget {
  const BusyBooksLinuxHeaderLayout({
    super.key,
    required this.leading,
    required this.title,
    required this.trailing,
    this.maxContentWidth,
    this.centerAllocation =
        BusyBooksLinuxHeaderCenterAllocation.centeredBetweenControls,
  });

  final Widget leading;
  final Widget title;
  final Widget trailing;
  final double? maxContentWidth;
  final BusyBooksLinuxHeaderCenterAllocation centerAllocation;

  @override
  Widget build(BuildContext context) {
    final insets = LinuxPageHeaderInsetsScope.of(context);
    final direction = Directionality.of(context);
    return SizedBox(
      height: BusyBooksSizes.toolbarHeight,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const LinuxTitlebarGestureRegion(child: SizedBox.expand()),
          CustomMultiChildLayout(
            delegate: _BusyBooksLinuxHeaderLayoutDelegate(
              direction: direction,
              leftObstruction: insets.leftObstruction,
              rightObstruction: insets.rightObstruction,
              maxContentWidth: maxContentWidth,
              centerAllocation: centerAllocation,
            ),
            children: [
              LayoutId(id: _BusyBooksLinuxHeaderSlot.leading, child: leading),
              LayoutId(id: _BusyBooksLinuxHeaderSlot.title, child: title),
              LayoutId(id: _BusyBooksLinuxHeaderSlot.trailing, child: trailing),
            ],
          ),
        ],
      ),
    );
  }
}

class _BusyBooksLinuxHeaderLayoutDelegate extends MultiChildLayoutDelegate {
  _BusyBooksLinuxHeaderLayoutDelegate({
    required this.direction,
    required this.leftObstruction,
    required this.rightObstruction,
    required this.maxContentWidth,
    required this.centerAllocation,
  });

  final TextDirection direction;
  final double leftObstruction;
  final double rightObstruction;
  final double? maxContentWidth;
  final BusyBooksLinuxHeaderCenterAllocation centerAllocation;

  @override
  void performLayout(Size size) {
    final centeredInset = maxContentWidth == null
        ? 0.0
        : math.max(0.0, (size.width - maxContentWidth!) / 2);
    final leftInset = math.max(
      leftObstruction + BusyBooksSpacing.headerInset,
      centeredInset,
    );
    final rightInset = math.max(
      rightObstruction + BusyBooksSpacing.headerInset,
      centeredInset,
    );
    final sideConstraints = BoxConstraints.loose(
      Size(math.max(0, size.width - leftInset - rightInset), size.height),
    );
    final leadingSize = layoutChild(
      _BusyBooksLinuxHeaderSlot.leading,
      sideConstraints,
    );
    final trailingSize = layoutChild(
      _BusyBooksLinuxHeaderSlot.trailing,
      sideConstraints,
    );

    late final Offset leadingOffset;
    late final Offset trailingOffset;
    late final double leftOccupiedEdge;
    late final double rightOccupiedEdge;
    if (direction == TextDirection.ltr) {
      leadingOffset = Offset(leftInset, (size.height - leadingSize.height) / 2);
      trailingOffset = Offset(
        size.width - rightInset - trailingSize.width,
        (size.height - trailingSize.height) / 2,
      );
      leftOccupiedEdge = leadingOffset.dx + leadingSize.width;
      rightOccupiedEdge = trailingOffset.dx;
    } else {
      leadingOffset = Offset(
        size.width - rightInset - leadingSize.width,
        (size.height - leadingSize.height) / 2,
      );
      trailingOffset = Offset(
        leftInset,
        (size.height - trailingSize.height) / 2,
      );
      leftOccupiedEdge = trailingOffset.dx + trailingSize.width;
      rightOccupiedEdge = leadingOffset.dx;
    }
    positionChild(_BusyBooksLinuxHeaderSlot.leading, leadingOffset);
    positionChild(_BusyBooksLinuxHeaderSlot.trailing, trailingOffset);

    final safeLeftEdge = leftOccupiedEdge + BusyBooksSpacing.headerInset;
    final safeRightEdge = rightOccupiedEdge - BusyBooksSpacing.headerInset;
    final availableWidth = math.max(0.0, safeRightEdge - safeLeftEdge);
    switch (centerAllocation) {
      case BusyBooksLinuxHeaderCenterAllocation.centeredBetweenControls:
        // Center in the actual control gap, including asymmetric button groups
        // and the space reserved for the window controls.
        final centerX = (safeLeftEdge + safeRightEdge) / 2;
        final titleSize = layoutChild(
          _BusyBooksLinuxHeaderSlot.title,
          BoxConstraints.loose(Size(availableWidth, size.height)),
        );
        positionChild(
          _BusyBooksLinuxHeaderSlot.title,
          Offset(
            centerX - titleSize.width / 2,
            (size.height - titleSize.height) / 2,
          ),
        );
      case BusyBooksLinuxHeaderCenterAllocation.fillBetweenControls:
        final titleSize = layoutChild(
          _BusyBooksLinuxHeaderSlot.title,
          BoxConstraints(
            minWidth: availableWidth,
            maxWidth: availableWidth,
            minHeight: 0,
            maxHeight: size.height,
          ),
        );
        positionChild(
          _BusyBooksLinuxHeaderSlot.title,
          Offset(safeLeftEdge, (size.height - titleSize.height) / 2),
        );
    }
  }

  @override
  bool shouldRelayout(_BusyBooksLinuxHeaderLayoutDelegate oldDelegate) =>
      direction != oldDelegate.direction ||
      leftObstruction != oldDelegate.leftObstruction ||
      rightObstruction != oldDelegate.rightObstruction ||
      maxContentWidth != oldDelegate.maxContentWidth ||
      centerAllocation != oldDelegate.centerAllocation;
}

class BusyBooksLinuxHeaderTitle extends StatelessWidget {
  const BusyBooksLinuxHeaderTitle(this.text, {super.key, this.brand = false});

  final String text;
  final bool brand;

  @override
  Widget build(BuildContext context) {
    return LinuxTitlebarGestureRegion(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: BusyBooksSpacing.md),
        child: Text(
          text,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: brand
              ? busyBooksLinuxHeaderBrandStyle(context)
              : busyBooksLinuxHeaderTitleStyle(context),
        ),
      ),
    );
  }
}
