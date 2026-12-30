import 'package:yaru/yaru.dart';
import 'package:path/path.dart' as p;
// Composition adapted from BusyMark Welcome: recent filesystem resources in
// the full-height sidebar; independent create/open actions in grouped rows.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_settings.dart';
import '../../app/busybooks_design.dart';
import '../../app/busybooks_glyphs.dart';
import '../../app/busybooks_main_menu.dart';
import '../../app/command_registry.dart';
import '../../app/failure_messages.dart';
import '../../app/linux/linux_header_style.dart';
import '../../app/linux/linux_page_frame.dart';
import '../../app/localization.dart';
import '../../app/product_actions.dart';
import '../../book_workspace/presentation/book_navigation.dart';
import '../../platform/app_platform.dart';
import '../../search/book_search_session.dart';
import '../../search/book_search_widgets.dart';
import '../workspace_controller.dart';
import '../workspace_model.dart';

class WelcomeScreen extends ConsumerWidget {
  const WelcomeScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(workspaceControllerProvider), l = context.l10n;
    final recent = canOpenPublications
        ? data.recent
        : data.recent.where((resource) => !resource.isBook);
    final search = hasDesktopHost || ref.exists(bookSearchSessionProvider)
        ? ref.watch(bookSearchSessionProvider)
        : const BookSearchState();
    final narrow =
        MediaQuery.sizeOf(context).width <
        BusyBooksSizes.workspaceSidebarBreakpoint;
    final overlayOpen = ref.watch(welcomeSidebarOverlayProvider);
    final desktopOpen = ref.watch(
      appSettingsControllerProvider.select((s) => s.workspaceSidebarOpen),
    );
    final sidebarVisible =
        search.active || (narrow ? overlayOpen : desktopOpen);
    final registry = BusyBooksCommandRegistryScope.maybeOf(context);
    return Scaffold(
      body: LinuxPageFrame(
        sidebarAvailable: true,
        sidebarExpanded: sidebarVisible,
        sidebarTransitionGeneration: sidebarVisible ? 1 : 0,
        sidebarOverlay: narrow,
        onSidebarDismiss: () => registry?.execute(BusyBooksCommandIds.sidebar),
        sidebarHeader: const BusyBooksLinuxBrandHeader(),
        sidebarBody: BookSearchSidebarHost(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BusyBooksSidebarPanelHeader(title: l.recent),
              Expanded(
                child: BusyBooksSidebarNavigation(
                  children: [
                    if (recent.isEmpty)
                      Padding(
                        padding: BusyBooksInsets.sectionLabel,
                        child: Text(l.noRecent),
                      ),
                    for (final resource in recent)
                      _recentRow(
                        context,
                        ref,
                        resource,
                        data.recentTitle(resource),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        header: BusyBooksLinuxHeaderLayout(
          leading: BusyBooksLinuxHeaderControlGroup(
            children: [
              BusyBooksLinuxSidebarToggle(
                key: const ValueKey('welcome-sidebar-toggle'),
                expanded: sidebarVisible,
              ),
            ],
          ),
          centerAllocation: search.active
              ? BusyBooksLinuxHeaderCenterAllocation.fillBetweenControls
              : BusyBooksLinuxHeaderCenterAllocation.centeredBetweenControls,
          title: search.active
              ? const BookSearchHeaderField()
              : BusyBooksLinuxHeaderTitle(l.appTitle),
          trailing: BusyBooksLinuxHeaderControlGroup(
            children: [
              BusyBooksHeaderIconButton(
                tooltip: l.search,
                shortcut:
                    registry?[BusyBooksCommandIds.searchHome]?.shortcut?.label,
                icon: BusyBooksGlyphs.search,
                selected: search.active,
                onPressed: () {
                  if (search.active) {
                    ref.read(bookSearchSessionProvider.notifier).close();
                  } else {
                    registry?.execute(BusyBooksCommandIds.searchHome);
                  }
                },
              ),
              if (isIPad && !search.active)
                BusyBooksHeaderIconButton(
                  tooltip: l.settings,
                  icon: BusyBooksGlyphs.settings,
                  onPressed: () => openSettings(context, ref),
                ),
              const BusyBooksMainMenuButton(),
            ],
          ),
        ),
        body: ColoredBox(
          color: BusyBooksSurfaceColors.of(context).view,
          child: SingleChildScrollView(
            child: BusyBooksClamp(
              maxWidth: BusyBooksSizes.contentWidth,
              margin: EdgeInsets.zero,
              padding: BusyBooksInsets.welcomePage,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isIPad && MediaQuery.sizeOf(context).height >= 600) ...[
                    const SizedBox(height: BusyBooksSpacing.lg),
                    Image.asset(
                      'assets/branding/busybooks_logo.png',
                      height: 88,
                      excludeFromSemantics: true,
                    ),
                  ],
                  BusyBooksGroupedList(
                    title: l.open,
                    filled: true,
                    children: [
                      if (canOpenPublications)
                        BusyBooksActionRow(
                          key: const ValueKey('welcome-open-book'),
                          title: l.openBook,
                          subtitle: isIPad ? l.iPadBookHelp : l.openBookHelp,
                          leading: const Icon(BusyBooksGlyphs.document),
                          trailing: Icon(
                            BusyBooksGlyphs.forwardFor(
                              Directionality.of(context),
                            ),
                          ),
                          onTap: () => openPaths(context, ref),
                        ),
                      BusyBooksActionRow(
                        key: const ValueKey('welcome-open-collection'),
                        title: l.openCollection,
                        subtitle: l.openCollectionHelp,
                        leading: const Icon(BusyBooksGlyphs.folder),
                        trailing: Icon(
                          BusyBooksGlyphs.forwardFor(
                            Directionality.of(context),
                          ),
                        ),
                        onTap: () => openCollection(context, ref),
                      ),
                    ],
                  ),
                  if (hasDesktopHost)
                    const SizedBox(height: BusyBooksSpacing.lg),
                  BusyBooksGroupedList(
                    title: isIPad ? null : l.createCollection,
                    filled: true,
                    children: [
                      BusyBooksActionRow(
                        key: const ValueKey('welcome-create-collection'),
                        title: l.createCollection,
                        subtitle: isIPad ? null : l.createCollectionHelp,
                        leading: const Icon(BusyBooksGlyphs.add),
                        trailing: Icon(
                          BusyBooksGlyphs.forwardFor(
                            Directionality.of(context),
                          ),
                        ),
                        onTap: () => createCollection(context, ref),
                      ),
                    ],
                  ),
                  if (data.loading) ...[
                    const SizedBox(height: BusyBooksSpacing.lg),
                    const YaruLinearProgressIndicator(),
                    BusyBooksActionRow(
                      title: l.busy,
                      subtitle: data.progress.name,
                      trailing: BusyBooksPushButton.standard(
                        child: Text(l.cancel),
                        onPressed: () => ref
                            .read(workspaceControllerProvider.notifier)
                            .cancel(),
                      ),
                    ),
                  ],
                  if (hasDesktopHost)
                    for (final operation in data.moves)
                      BusyBooksActionRow(
                        title: l.pendingMove,
                        subtitle:
                            '${operation.source} → ${operation.destination} · ${operation.stage}',
                        onTap: () => resumeMove(context, ref, operation),
                      ),
                  if (data.error != null) ...[
                    const SizedBox(height: BusyBooksSpacing.lg),
                    BusyBooksStatusBox(
                      message: failureMessage(l, data.error!),
                      kind: BusyBooksStatusKind.error,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _recentRow(
    BuildContext context,
    WidgetRef ref,
    RecentResource resource,
    String title,
  ) {
    final l = context.l10n;
    final kind = resource.isBook ? l.book : l.collection;
    final subtitle = [
      kind,
      if (resource.path.isNotEmpty)
        isIPad ? p.basename(resource.path) : resource.path,
    ].join(' · ');
    final theme = Theme.of(context).textTheme;
    return BusyBooksSidebarRecordRow<String>(
      key: ValueKey((resource.kind, resource.resourceId)),
      comfortable: true,
      icon: resource.isBook ? BusyBooksGlyphs.document : BusyBooksGlyphs.folder,
      semanticsLabel: '$title · $subtitle',
      tooltip: '$title\n$subtitle',
      content: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              maxLines: isIPad ? 2 : 1,
              overflow: TextOverflow.ellipsis,
              style: theme.bodyMedium,
            ),
            Text(
              subtitle,
              maxLines: isIPad ? 2 : 1,
              overflow: TextOverflow.ellipsis,
              style: theme.bodySmall?.copyWith(
                color: BusyBooksSurfaceColors.of(context).mutedForeground,
              ),
            ),
          ],
        ),
      ),
      onTap: () => openRecent(context, ref, resource),
      menuTooltip: '${l.moreActions} · $title',
      menuItemsBuilder: (_) => [
        BusyBooksPopupMenuItem(value: 'open', label: l.open),
        if (resource.isBook) ...[
          if (hasDesktopHost)
            BusyBooksPopupMenuItem(value: 'annotations', label: l.annotations),
          BusyBooksPopupMenuItem(value: 'locate', label: l.locateBook),
          if (hasDesktopHost)
            BusyBooksPopupMenuItem(value: 'move', label: l.moveBook),
        ],
        BusyBooksPopupMenuItem(value: 'forget', label: l.removeRecent),
      ],
      onMenuSelected: (value) async {
        try {
          if (value == 'open') {
            await openRecent(context, ref, resource);
          }
          if (value == 'annotations' && context.mounted) {
            await showAnnotations(context, ref, resource.resourceId);
          }
          if (value == 'locate' && context.mounted) {
            await locateBook(context, ref, resource.resourceId);
          }
          if (value == 'move' && context.mounted) {
            final book = await ref
                .read(workspaceControllerProvider.notifier)
                .loadBook(resource.resourceId);
            if (context.mounted) {
              await moveBook(context, ref, book);
            }
          }
          if (value == 'forget') {
            await ref
                .read(workspaceControllerProvider.notifier)
                .forgetRecent(resource);
          }
        } catch (e) {
          if (context.mounted) await showError(context, e);
        }
      },
    );
  }
}
