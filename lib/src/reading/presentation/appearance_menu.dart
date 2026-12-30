import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../app/busybooks_design.dart';
import '../../app/localization.dart';
import '../../core/appearance_rules.dart';
import '../../platform/app_platform.dart';
import '../application/reader_controller.dart';
import 'appearance_labels.dart';

/// A quick preference transaction or entry into the existing Reading Settings.
class ReadingAppearanceChoice {
  const ReadingAppearanceChoice.change(this.changes) : more = false;
  const ReadingAppearanceChoice.more() : changes = const {}, more = true;
  final Map<String, dynamic> changes;
  final bool more;
}

/// Semantic menu rows shared by every invocation of the appearance command.
List<PopupMenuEntry<ReadingAppearanceChoice>> readingAppearanceMenuItems({
  required AppLocalizations l,
  required Map<String, dynamic> preferences,
  required AppearanceRules rules,
  bool noText = false,
}) {
  final p = preferences;
  BusyBooksPopupMenuItem<ReadingAppearanceChoice> choice(
    String key,
    Object value,
    String label,
  ) => BusyBooksPopupMenuItem(
    value: ReadingAppearanceChoice.change(appearanceChange(key, value)),
    label: label,
    trailingCheck: true,
    checked: p[key] == value,
  );
  BusyBooksSubmenuItem<ReadingAppearanceChoice> choices(
    AppearanceOption field,
  ) => BusyBooksSubmenuItem(
    label: field.title(l),
    items: [
      for (final value in field.choices)
        choice(field.name, value, field.label(l, value)),
    ],
  );

  BusyBooksSubmenuItem<ReadingAppearanceChoice> numbers(
    AppearanceMetric field,
  ) => BusyBooksSubmenuItem(
    label: field.title(l),
    items: [
      for (final value in field.choices(p[field.name] as num))
        choice(field.name, value, field.label(l, value)),
    ],
  );

  BusyBooksPopupMenuItem<ReadingAppearanceChoice> toggle(
    String key,
    String label,
  ) => BusyBooksPopupMenuItem(
    value: ReadingAppearanceChoice.change(
      appearanceChange(key, p[key] != true),
    ),
    label: label,
    trailingCheck: true,
    checked: p[key] == true,
    mutuallyExclusive: false,
  );

  return [
    if (rules.profile == ReadingProfile.pdf && noText) ...[
      BusyBooksPopupMenuItem(
        value: const ReadingAppearanceChoice.change({}),
        label: l.noTextPageStatus,
        enabled: false,
      ),
      const PopupMenuDivider(),
    ],
    if (rules.pageColor) choices(AppearanceOption.color),
    if (isIPad && rules.typography.fontFamily)
      BusyBooksSubmenuItem(
        label: l.fontFamily,
        items: [
          choice('font', 'serif', l.serifFont),
          choice('font', 'sans-serif', l.sansFont),
          choice('font', 'monospace', l.monoFont),
        ],
      ),
    if (rules.typography.textMetrics) ...[
      numbers(AppearanceMetric.size),
      numbers(AppearanceMetric.line),
      numbers(AppearanceMetric.width),
      numbers(AppearanceMetric.margin),
      toggle('publisher', l.publisher),
    ],
    if (rules.zoom) ...[
      choices(AppearanceOption.zoom),
      if (rules.rotation)
        BusyBooksSubmenuItem(
          label: l.rotation,
          items: [
            for (final value in pageRotations)
              choice('rotation', value, '$value°'),
          ],
        ),
      toggle('spread', l.twoPages),
      if (rules.direction) choices(AppearanceOption.direction),
    ],
    const PopupMenuDivider(),
    BusyBooksPopupMenuItem(
      value: const ReadingAppearanceChoice.more(),
      label: l.moreReadingSettings,
    ),
  ];
}

Future<void> showReadingAppearanceMenu(
  BuildContext context,
  ReaderController reader, {
  required bool Function() isCurrent,
}) async {
  final menu = BusyBooksMenuSession();
  final previousFocus = FocusManager.instance.primaryFocus;
  final owner = await reader.controls.prepareAppearanceMenu(
    dismiss: menu.dismiss,
  );
  if (owner == null) return;
  Future<void>? applying;
  try {
    if (!context.mounted ||
        !isCurrent() ||
        !reader.controls.ownsAppearanceMenu(owner)) {
      return;
    }
    // Evaluate the live trigger only after sealing/dismissing the old surface
    // and settling any feedback layout. Overflow and keyboard commands share it.
    final anchor =
        reader.controls.appearanceAnchor?.call() ??
        Rect.fromLTWH(reader.viewport.right - 48, reader.viewport.top, 1, 1);
    if (!anchor.isFinite || anchor.isEmpty) return;
    final selection = await showBusyBooksMenu<ReadingAppearanceChoice>(
      context: context,
      anchorRect: anchor,
      session: menu,
      items: readingAppearanceMenuItems(
        l: context.l10n,
        preferences: reader.appearance,
        rules: reader.appearanceRules,
        noText: reader.currentPageHasNoText,
      ),
      focusFirst: true,
    );
    if (selection == null ||
        menu.dismissed ||
        !isCurrent() ||
        !reader.controls.ownsAppearanceMenu(owner)) {
      return;
    }
    if (selection.more) {
      reader.controls.openAppearanceSettings(owner);
    } else {
      // Capture the existing transaction synchronously while this owner is
      // current; release menu input ownership before waiting for render/SQL.
      applying = reader.setAppearance(selection.changes);
    }
  } finally {
    final restore = isCurrent() && reader.controls.ownsAppearanceMenu(owner);
    reader.controls.finishAppearanceMenu(owner);
    if (restore && previousFocus?.context?.mounted == true) {
      previousFocus!.requestFocus();
    }
  }
  // The transaction restores rendering and provides existing localized feedback
  // if the write fails. Do not layer a second error dialog on it.
  try {
    await applying;
  } catch (_) {}
}
