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
  final bool enabled;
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
