import 'package:flutter/widgets.dart';

import 'busybooks_glyphs.dart';
import 'design/material.dart';
import 'design/menu_entry.dart';
import 'design/tokens.dart';

/// The navigator is inside SafeArea. Convert screen coordinates to its overlay.
Future<T?> showIPadMenu<T>(
  BuildContext context,
  Rect anchor,
  List<PopupMenuEntry<T>> items,
) {
  final overlay =
      Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
  return showMenu<T>(
    context: context,
    position: RelativeRect.fromRect(
      anchor.shift(-overlay.localToGlobal(Offset.zero)),
      Offset.zero & overlay.size,
    ),
    items: [
      for (final item in items)
        if (item is BusyBooksPopupMenuItem<T>)
          PopupMenuItem<T>(
            value: item.menuValue,
            enabled: item.enabled,
            child: Row(
              children: [
                if (item.icon != null) ...[
                  Icon(item.icon, size: BusyBooksSizes.iconSm),
                  const SizedBox(width: BusyBooksSpacing.md),
                ],
                Flexible(child: Text(item.label)),
                if (item.checked) ...[
                  const SizedBox(width: BusyBooksSpacing.md),
                  const Icon(BusyBooksGlyphs.check),
                ],
              ],
            ),
          )
        else if (item is PopupMenuDivider)
          item
        else
          throw UnsupportedError(
            'Unsupported iPad menu entry: ${item.runtimeType}',
          ),
    ],
  );
}
