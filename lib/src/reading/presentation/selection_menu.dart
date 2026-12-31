import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../annotations/presentation/annotation_presentation.dart';
import '../../app/busybooks_design.dart';
import '../../app/busybooks_glyphs.dart';
import '../../app/localization.dart';
import '../../library/domain/annotation_limits.dart';
import '../application/reader_controller.dart';

class ReadingSelectionChoice {
  const ReadingSelectionChoice(this.action, {this.color});
  final ReaderSelectionAction action;
  final String? color;
}

List<PopupMenuEntry<ReadingSelectionChoice>> readingSelectionMenuItems({
  required AppLocalizations l,
  required bool hasText,
  required bool bookmark,
  required String color,
  bool narration = true,
}) => [
  if (!bookmark) ...[
    BusyBooksPopupMenuItem(
      value: const ReadingSelectionChoice(ReaderSelectionAction.highlight),
      label: l.highlight,
    ),
    BusyBooksSubmenuItem(
      label: l.highlightColor,
      items: [
        for (final value in AnnotationColor.values)
          BusyBooksPopupMenuItem(
            value: ReadingSelectionChoice(
              ReaderSelectionAction.highlight,
              color: value.name,
            ),
            label: annotationColorLabel(l, value),
            checked: color == value.name,
            trailingCheck: true,
          ),
      ],
    ),
  ],
  BusyBooksPopupMenuItem(
    value: const ReadingSelectionChoice(ReaderSelectionAction.copy),
    label: l.copyShort,
    icon: BusyBooksGlyphs.copy,
    enabled: hasText,
  ),
  const PopupMenuDivider(),
  BusyBooksPopupMenuItem(
    value: const ReadingSelectionChoice(ReaderSelectionAction.search),
    label: l.searchThisBook,
    icon: BusyBooksGlyphs.search,
    enabled: hasText,
  ),
  BusyBooksPopupMenuItem(
    value: const ReadingSelectionChoice(ReaderSelectionAction.lookUp),
    label: l.lookUp,
    enabled: hasText,
  ),
  if (narration)
    BusyBooksPopupMenuItem(
      value: const ReadingSelectionChoice(ReaderSelectionAction.readAloud),
      label: l.readAloud,
      enabled: hasText,
    ),
];

Future<void> showReadingSelectionMenu(
  BuildContext context,
  ReaderController reader,
  ReaderSelectionTarget target, {
  required bool Function() isCurrent,
}) async {
  final menu = BusyBooksMenuSession();
  final owner = await reader.controls.prepareSelectionMenu(
    target,
    dismiss: menu.dismiss,
  );
  if (owner == null) return;
  try {
    if (!context.mounted ||
        !isCurrent() ||
        !reader.controls.ownsSelectionMenu(owner)) {
      return;
    }
    final annotation = reader.controls.selectionAnnotation(owner.target);
    final anchor =
        owner.target.rect ??
        Rect.fromLTWH(reader.viewport.center.dx, reader.viewport.top, 1, 1);
    if (!anchor.isFinite || anchor.isEmpty) return;
    final choice = await showBusyBooksMenu<ReadingSelectionChoice>(
      context: context,
      anchorRect: anchor,
      session: menu,
      focusFirst: true,
      preferAbove: true,
      items: readingSelectionMenuItems(
        l: context.l10n,
        hasText: owner.target.text.trim().isNotEmpty,
        bookmark: annotation?.kind == AnnotationKind.bookmark,
        narration: reader.capabilities.narration,
        color: annotation?.color.name ?? reader.highlightColor,
      ),
    );
    if (choice != null &&
        !menu.dismissed &&
        isCurrent() &&
        reader.controls.ownsSelectionMenu(owner)) {
      await reader.controls.selectionMenuAction(
        owner,
        choice.action,
        color: choice.color,
      );
    }
  } finally {
    reader.controls.finishSelectionMenu(owner, restoreFocus: isCurrent());
  }
}
