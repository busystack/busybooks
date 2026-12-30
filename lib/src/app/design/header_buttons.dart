// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.

import 'package:flutter/widgets.dart';
import 'package:yaru/yaru.dart';

import '../../platform/app_platform.dart';
import '../../platform/gtk_header_icon_service.dart';
import 'colors.dart';
import 'material.dart';
import 'tokens.dart';
import 'tooltip.dart';

ButtonStyle busyBooksHeaderIconButtonStyle({
  Color? foregroundColor,
  Color? disabledForegroundColor,
  WidgetStateProperty<Color?>? backgroundColor,
  WidgetStateProperty<Color?>? overlayColor,
  double borderRadius = BusyBooksRadius.headerButton,
}) {
  return ButtonStyle(
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    foregroundColor: foregroundColor == null
        ? null
        : WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled) &&
                disabledForegroundColor != null) {
              return disabledForegroundColor;
            }
            return foregroundColor;
          }),
    backgroundColor: backgroundColor,
    overlayColor: overlayColor,
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(borderRadius)),
    ),
  );
}

WidgetStateProperty<Color?> busyBooksHeaderButtonBackground(
  BuildContext context,
) {
  return Theme.of(context).filledButtonTheme.style?.backgroundColor ??
      WidgetStatePropertyAll(BusyBooksSurfaceColors.of(context).control);
}

class BusyBooksHeaderControlStyleScope extends InheritedWidget {
  const BusyBooksHeaderControlStyleScope({
    super.key,
    required this.foregroundColor,
    required this.disabledForegroundColor,
    required this.backgroundColor,
    required this.overlayColor,
    this.tooltipPositionDelegate,
    required super.child,
  });

  final Color foregroundColor;
  final Color disabledForegroundColor;
  final WidgetStateProperty<Color?> backgroundColor;
  final WidgetStateProperty<Color?> overlayColor;
  final TooltipPositionDelegate? tooltipPositionDelegate;

  static BusyBooksHeaderControlStyleScope? maybeOf(
    BuildContext context,
  ) => context
      .dependOnInheritedWidgetOfExactType<BusyBooksHeaderControlStyleScope>();

  @override
  bool updateShouldNotify(BusyBooksHeaderControlStyleScope oldWidget) =>
      foregroundColor != oldWidget.foregroundColor ||
      disabledForegroundColor != oldWidget.disabledForegroundColor ||
      backgroundColor != oldWidget.backgroundColor ||
      overlayColor != oldWidget.overlayColor ||
      tooltipPositionDelegate != oldWidget.tooltipPositionDelegate;
}

class BusyBooksHeaderIconButton extends StatelessWidget {
  const BusyBooksHeaderIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.nativeIcon,
    this.selected = false,
    this.expanded,
    this.accented = false,
    this.transparent = true,
    this.elevated = false,
    this.shortcut,
    this.foregroundColor,
    this.disabledForegroundColor,
    this.backgroundColor,
    this.overlayColor,
    this.borderRadius = BusyBooksRadius.headerButton,
    this.tooltipPositionDelegate,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final BusyBooksLinuxHeaderIcon? nativeIcon;
  final bool selected;
  final bool? expanded;
  final bool accented;
  final bool transparent;

  /// Uses the theme's physical button elevation without drawing a custom
  /// shadow surface around the control.
  final bool elevated;
  final String? shortcut;
  final Color? foregroundColor;
  final Color? disabledForegroundColor;
  final WidgetStateProperty<Color?>? backgroundColor;
  final WidgetStateProperty<Color?>? overlayColor;
  final double borderRadius;
  final TooltipPositionDelegate? tooltipPositionDelegate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final colors = BusyBooksSurfaceColors.of(context);
    final controlStyle = BusyBooksHeaderControlStyleScope.maybeOf(context),
        inheritedStyle = accented ? null : controlStyle,
        tooltipPosition =
            tooltipPositionDelegate ?? controlStyle?.tooltipPositionDelegate;
    final semanticStyle = busyBooksHeaderIconButtonStyle(
      foregroundColor:
          foregroundColor ??
          (accented ? colorScheme.onPrimary : inheritedStyle?.foregroundColor),
      disabledForegroundColor:
          disabledForegroundColor ??
          inheritedStyle?.disabledForegroundColor ??
          colors.disabledForeground,
      backgroundColor:
          backgroundColor ??
          (accented
              ? WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.disabled)) {
                    return colors.disabledControl;
                  }
                  return colorScheme.primary;
                })
              : inheritedStyle?.backgroundColor ??
                    (elevated || !transparent
                        ? busyBooksHeaderButtonBackground(context)
                        : null)),
      overlayColor: overlayColor ?? inheritedStyle?.overlayColor,
      borderRadius: borderRadius,
    );
    final style = elevated
        ? semanticStyle.copyWith(
            elevation: WidgetStatePropertyAll(
              theme.cardTheme.elevation ?? BusyBooksElevation.surface,
            ),
            shadowColor: WidgetStatePropertyAll(colorScheme.shadow),
            surfaceTintColor: const WidgetStatePropertyAll(
              BusyBooksLinuxPalette.transparent,
            ),
          )
        : semanticStyle;
    // YaruIconButton merges its defaults as the receiver, so non-null default
    // colors win over caller-supplied semantic colors. Compose the styles in
    // the opposite direction and give the result directly to IconButton.
    final yaruDefaults = YaruIconButton(
      icon: const SizedBox.shrink(),
      iconSize: BusyBooksSizes.iconButton,
    ).defaultStyleOf(context);
    final button = IconButton(
      isSelected: selected,
      // Native accessibility bridges do not consistently expose tooltip
      // metadata as a name. Keep one explicit name and a separate shortcut
      // hint; MSAA otherwise announces the label and tooltip twice.
      icon: Semantics(
        label: tooltip,
        expanded: expanded,
        hint: shortcut,
        child: isIPad
            ? Icon(icon, size: 20)
            : BusyBooksGtkHeaderIcon(icon, nativeIcon: nativeIcon),
      ),
      padding: EdgeInsets.zero,
      style: isIPad
          ? style
                .merge(yaruDefaults)
                .copyWith(
                  fixedSize: const WidgetStatePropertyAll(Size.square(44)),
                  minimumSize: const WidgetStatePropertyAll(Size.square(44)),
                  maximumSize: const WidgetStatePropertyAll(Size.square(44)),
                  visualDensity: VisualDensity.standard,
                )
          : style.merge(yaruDefaults),
      onPressed: onPressed,
    );
    // A stable boundary keeps transient tooltip semantics from being
    // reparented when workspace controls are replaced during search.
    final labeledButton = Semantics(
      container: true,
      child: BusyBooksHeaderTooltip(
        message: shortcut == null ? tooltip : '$tooltip ($shortcut)',
        excludeFromSemantics: true,
        positionDelegate: tooltipPosition,
        child: button,
      ),
    );
    return YaruTheme.maybeOf(context)?.focusBorders == true
        ? YaruFocusBorder.primary(
            borderRadius: BorderRadius.circular(BusyBooksRadius.pill),
            child: labeledButton,
          )
        : labeledButton;
  }
}

/// A compact icon action that keeps Yaru's interaction and focus behavior.
///
/// Compact controls are appropriate inside dense editor affordances, where a
/// full title-bar item would consume too much document space.
class BusyBooksCompactIconButton extends StatelessWidget {
  const BusyBooksCompactIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.size = BusyBooksSizes.compactIconButton,
    this.glyphSize = BusyBooksSizes.compactIcon,
    this.foregroundColor,
    this.focusNode,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final double size;
  final double glyphSize;
  final Color? foregroundColor;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final colors = BusyBooksSurfaceColors.of(context);
    final semanticStyle = ButtonStyle(
      foregroundColor: foregroundColor == null
          ? null
          : WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.disabled)) {
                return colors.disabledForeground;
              }
              return foregroundColor;
            }),
    );
    final yaruDefaults = YaruIconButton(
      icon: const SizedBox.shrink(),
      iconSize: size,
    ).defaultStyleOf(context);
    final button = IconButton(
      icon: Icon(icon, size: glyphSize, semanticLabel: tooltip),
      constraints: BoxConstraints.tightFor(
        width: isIPad ? 44 : size,
        height: isIPad ? 44 : size,
      ),
      padding: EdgeInsets.zero,
      style: semanticStyle.merge(yaruDefaults),
      focusNode: focusNode,
      onPressed: onPressed,
    );
    final labeledButton = Semantics(
      container: true,
      child: BusyBooksHeaderTooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: button,
      ),
    );
    return YaruTheme.maybeOf(context)?.focusBorders == true
        ? YaruFocusBorder.primary(
            borderRadius: BorderRadius.circular(BusyBooksRadius.pill),
            child: labeledButton,
          )
        : labeledButton;
  }
}
