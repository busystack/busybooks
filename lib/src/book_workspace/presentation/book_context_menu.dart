import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/busybooks_design.dart';
import '../../app/busybooks_glyphs.dart';
import '../../app/command_menu.dart';
import '../../app/command_registry.dart';
import '../../app/localization.dart';
import '../../reading/application/reader_controller.dart';

class BookContextMenu extends ConsumerWidget {
  const BookContextMenu({
    super.key,
    required this.reading,
    required this.readingControlsVisible,
    required this.pageControlsVisible,
  });
  final bool reading, readingControlsVisible, pageControlsVisible;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final registry =
            BusyBooksCommandRegistryScope.maybeOf(context) ??
            BusyBooksCommandCatalog.metadata,
        l = context.l10n;
    final reader = ref.watch(readerControllerProvider);
    return BusyBooksHeaderPopupMenuButton<String>(
      tooltip: l.bookActions,
      icon: BusyBooksGlyphs.bookActions,
      itemBuilder: (_) => [
        registry.menuItem(
          context,
          BusyBooksCommandIds.bookProperties,
          icon: BusyBooksGlyphs.info,
        ),
        const PopupMenuDivider(),
        if (reading) ...[
          if (!pageControlsVisible) ...[
            registry.menuItem(
              context,
              BusyBooksCommandIds.previous,
              icon: BusyBooksGlyphs.back,
            ),
            registry.menuItem(
              context,
              BusyBooksCommandIds.next,
              icon: BusyBooksGlyphs.forward,
            ),
          ],
          if (!readingControlsVisible) ...[
            registry.menuItem(
              context,
              BusyBooksCommandIds.bookmark,
              icon: BusyBooksGlyphs.bookmark,
            ),
            registry.menuItem(
              context,
              BusyBooksCommandIds.appearance,
              icon: reader.fixed
                  ? BusyBooksGlyphs.fitWidth
                  : BusyBooksGlyphs.font,
            ),
          ],
          registry.menuItem(context, BusyBooksCommandIds.back),
          registry.menuItem(context, BusyBooksCommandIds.forward),
          if (registry[BusyBooksCommandIds.readAloud]?.visible() == true)
            registry.menuItem(
              context,
              BusyBooksCommandIds.readAloud,
              icon: BusyBooksGlyphs.play,
            ),
          if (registry[BusyBooksCommandIds.dictionary]?.visible() == true)
            registry.menuItem(context, BusyBooksCommandIds.dictionary),
          if (registry[BusyBooksCommandIds.addRegion]?.visible() == true)
            registry.menuItem(
              context,
              BusyBooksCommandIds.addRegion,
              icon: BusyBooksGlyphs.annotations,
            ),
          const PopupMenuDivider(),
        ],
        if (registry[BusyBooksCommandIds.backToCollection]?.visible() == true)
          registry.menuItem(
            context,
            BusyBooksCommandIds.backToCollection,
            icon: BusyBooksGlyphs.folder,
          ),
        registry.menuItem(
          context,
          BusyBooksCommandIds.export,
          icon: BusyBooksGlyphs.exportPdf,
        ),
        registry.menuItem(
          context,
          BusyBooksCommandIds.moveBook,
          icon: BusyBooksGlyphs.folder,
        ),
        registry.menuItem(
          context,
          BusyBooksCommandIds.locateBook,
          icon: BusyBooksGlyphs.documentOpen,
        ),
      ],
      onSelected: (id) => registry.execute(id),
    );
  }
}
