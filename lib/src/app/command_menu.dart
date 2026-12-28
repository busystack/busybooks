import 'package:flutter/widgets.dart';

import 'busybooks_design.dart';
import 'command_registry.dart';

/// Keep native accelerators, labels and availability tied to the effective
/// binding, including after a user reassigns or removes a shortcut.
extension CommandMenu on BusyBooksCommandRegistry {
  BusyBooksPopupMenuItem<String> menuItem(
    BuildContext context,
    String id, {
    String? label,
    IconData? icon,
    bool? checked,
  }) {
    final command = this[id]!;
    return BusyBooksPopupMenuItem(
      value: id,
      label: label ?? command.label(context),
      icon: icon,
      shortcut: command.shortcut?.label,
      gtkAccelerator: command.shortcut?.gtkAccelerator,
      enabled: command.canExecute,
      checked: checked ?? false,
      trailingCheck: checked != null,
      mutuallyExclusive: checked == null,
    );
  }
}
