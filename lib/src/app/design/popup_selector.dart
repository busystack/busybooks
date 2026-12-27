// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../busybooks_glyphs.dart';
import 'material.dart';
import 'menu_buttons.dart';
import 'native_menu.dart';
import 'tokens.dart';
import 'tooltip.dart';

class BusyBooksPopupSelectorOption<T> {
  const BusyBooksPopupSelectorOption({
    required this.value,
    required this.label,
    this.icon,
    this.iconColor,
    this.shortcut,
    this.gtkAccelerator,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Color? iconColor;
  final String? shortcut;
  final String? gtkAccelerator;
}

/// The shared desktop selector used by Settings-style control rows.
class BusyBooksPopupSelector<T> extends StatelessWidget {
  const BusyBooksPopupSelector({
    super.key,
    required this.value,
    required this.label,
    required this.tooltip,
    required this.options,
    required this.onSelected,
    this.enabled = true,
    this.buttonMaxWidth = BusyBooksSizes.languageButtonMaxWidth,
    this.leading,
    this.fullWidth = false,
    this.maxLabelLines = 1,
  });

  final T? value;
  final String label;
  final String tooltip;
  final List<BusyBooksPopupSelectorOption<T>> options;
  final ValueChanged<T> onSelected;
  final bool enabled;
  final double buttonMaxWidth;
  final Widget? leading;
  final bool fullWidth;
  final int maxLabelLines;
  @override
  Widget build(BuildContext context) {
    // Inherit borderless button geometry and interaction states while keeping
    // the neutral control foreground rather than an action-link accent.
    final neutralButtonStyle = Theme.of(context).outlinedButtonTheme.style;
    final selectorEnabled = enabled && options.isNotEmpty;
    return Align(
      widthFactor: fullWidth ? null : 1,
      alignment: AlignmentDirectional.centerEnd,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: fullWidth ? double.infinity : buttonMaxWidth,
        ),
        child: BusyBooksMenuButton<T>(
          tooltip: tooltip,
          enabled: selectorEnabled,
          onSelected: onSelected,
          items: [
            for (final option in options)
              BusyBooksPopupMenuItem<T>(
                value: option.value,
                label: option.label,
                icon: option.icon,
                iconColor: option.iconColor,
                shortcut: option.shortcut,
                gtkAccelerator: option.gtkAccelerator,
                checked: option.value == value,
                trailingCheck: true,
              ),
          ],
          triggerBuilder: (context, trigger) {
            return trigger.anchor(
              child: BusyBooksHeaderTooltip(
                message: tooltip,
                child: Semantics(
                  expanded: trigger.isOpen,
                  tooltip: tooltip,
                  child: TextButton(
                    style: ButtonStyle(
                      foregroundColor: neutralButtonStyle?.foregroundColor,
                      iconColor: neutralButtonStyle?.iconColor,
                    ),
                    onPressed: trigger.onPressed,
                    focusNode: trigger.focusNode,
                    child: Row(
                      mainAxisSize: fullWidth
                          ? MainAxisSize.max
                          : MainAxisSize.min,
                      children: [
                        if (leading != null) ...[
                          leading!,
                          const SizedBox(width: BusyBooksSpacing.sm),
                        ],
                        if (fullWidth)
                          Expanded(
                            child: Text(
                              label,
                              maxLines: maxLabelLines,
                              overflow: TextOverflow.ellipsis,
                              softWrap: maxLabelLines > 1,
                            ),
                          )
                        else
                          Flexible(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: math.max(
                                  0,
                                  buttonMaxWidth -
                                      BusyBooksSizes.iconButton -
                                      BusyBooksSpacing.smPlus,
                                ),
                              ),
                              child: Text(
                                label,
                                maxLines: maxLabelLines,
                                overflow: TextOverflow.ellipsis,
                                softWrap: maxLabelLines > 1,
                              ),
                            ),
                          ),
                        const SizedBox(width: BusyBooksSpacing.sm),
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
          },
        ),
      ),
    );
  }
}
