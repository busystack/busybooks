import 'package:flutter/widgets.dart';

import 'material.dart';

/// Typed metadata for desktop menu serialization and iPad popup rows.
class BusyBooksPopupMenuItem<T> extends PopupMenuEntry<T> {
  const BusyBooksPopupMenuItem({
    super.key,
    required T value,
    required String label,
    IconData? icon,
    Color? iconColor,
    String? shortcut,
    this.gtkAccelerator,
    this.enabled = true,
    this.destructive = false,
    bool checked = false,
    bool trailingCheck = false,
    bool mutuallyExclusive = true,
  }) : label = label,
       menuValue = value,
       icon = icon,
       iconColor = iconColor,
       shortcut = shortcut,
       checked = checked,
       trailingCheck = trailingCheck,
       mutuallyExclusive = mutuallyExclusive;

  final String label;
  final T menuValue;
  final IconData? icon;
  final Color? iconColor;
  final String? shortcut;
  final String? gtkAccelerator;
  final bool enabled, destructive;
  final bool checked;
  final bool trailingCheck;
  final bool mutuallyExclusive;
  @override
  double get height => 0;
  @override
  bool represents(T? value) => value == menuValue;
  @override
  State<BusyBooksPopupMenuItem<T>> createState() =>
      _BusyBooksMenuMetadataState<T>();
}

class _BusyBooksMenuMetadataState<T> extends State<BusyBooksPopupMenuItem<T>> {
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// A real nested menu; its label is never a selectable command.
class BusyBooksSubmenuItem<T> extends PopupMenuEntry<T> {
  const BusyBooksSubmenuItem({
    super.key,
    required this.label,
    required this.items,
    this.enabled = true,
  });
  final String label;
  final List<PopupMenuEntry<T>> items;
  final bool enabled;
  @override
  double get height => kMinInteractiveDimension;
  @override
  bool represents(T? value) => false;
  @override
  State<BusyBooksSubmenuItem<T>> createState() =>
      _BusyBooksSubmenuItemState<T>();
}

class _BusyBooksSubmenuItemState<T> extends State<BusyBooksSubmenuItem<T>> {
  @override
  Widget build(BuildContext context) => Text(widget.label);
}
