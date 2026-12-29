import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/app_platform.dart';
import 'app_navigation.dart';
import 'busybooks_about_dialog.dart';
import 'busybooks_design.dart';
import 'busybooks_glyphs.dart';
import 'busybooks_toast.dart';
import 'command_menu.dart';
import 'command_registry.dart';
import 'localization.dart';
import 'window_control_service.dart';

class BusyBooksMainMenuButton extends ConsumerWidget {
  const BusyBooksMainMenuButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final registry =
            BusyBooksCommandRegistryScope.maybeOf(context) ??
            BusyBooksCommandCatalog.metadata,
        l = context.l10n;
    ref.watch(appLocationProvider);
    final path = ref
        .read(appRouterProvider)
        .routeInformationProvider
        .value
        .uri
        .path;
    final fullScreen =
        hasDesktopHost &&
        ref.watch(windowControlServiceProvider.select((s) => s.isFullScreen));
    bool current() =>
        ref.read(appRouterProvider).routeInformationProvider.value.uri.path ==
        path;
    return BusyBooksHeaderPopupMenuButton<String>(
      tooltip: l.mainMenu,
      icon: BusyBooksGlyphs.mainMenu,
      onError: (error) {
        debugPrint('Main menu presentation failed: $error');
        if (context.mounted) {
          BusyBooksToastOverlay.show(context, message: l.menuOpenFailed);
        }
      },
      itemBuilder: (_) => [
        if (canOpenPublications)
          registry.menuItem(
            context,
            BusyBooksCommandIds.open,
            icon: BusyBooksGlyphs.documentOpen,
          ),
        registry.menuItem(
          context,
          BusyBooksCommandIds.openCollection,
          icon: BusyBooksGlyphs.folderOpen,
        ),
        registry.menuItem(
          context,
          BusyBooksCommandIds.createCollection,
          icon: BusyBooksGlyphs.add,
        ),
        if (hasDesktopHost) ...[
          const PopupMenuDivider(),
          registry.menuItem(
            context,
            BusyBooksCommandIds.fullScreen,
            icon: BusyBooksGlyphs.fullScreen,
            checked: fullScreen,
          ),
        ],
        const PopupMenuDivider(),
        registry.menuItem(
          context,
          BusyBooksCommandIds.settings,
          icon: BusyBooksGlyphs.settings,
        ),
        BusyBooksPopupMenuItem(
          value: 'about',
          label: l.aboutBusyBooks,
          icon: BusyBooksGlyphs.about,
        ),
      ],
      onSelected: (value) async {
        if (!current()) return;
        if (value != 'about') {
          await registry.execute(value);
          return;
        }
        await showBusyBooksAboutDialog(context);
      },
    );
  }
}
