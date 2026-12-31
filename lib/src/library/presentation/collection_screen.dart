import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:yaru/yaru.dart';

import '../../app/app_settings.dart';
import '../../app/busybooks_design.dart';
import '../../app/busybooks_glyphs.dart';
import '../../app/busybooks_main_menu.dart';
import '../../app/command_menu.dart';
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
import '../../workspace/workspace_controller.dart';
import '../application/collection_view_controller.dart';
import '../domain/book.dart';

class CollectionScreen extends ConsumerWidget {
  const CollectionScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final path = ref.watch(
      workspaceControllerProvider.select((s) => s.workspace?.id),
    );
    return path == null
        ? const SizedBox.shrink()
        : _CollectionWorkspace(key: ValueKey(path), path: path);
  }
}

class _CollectionWorkspace extends ConsumerStatefulWidget {
  const _CollectionWorkspace({super.key, required this.path});
  final String path;
  @override
  ConsumerState<_CollectionWorkspace> createState() => _CollectionScreenState();
}

class _CollectionScreenState extends ConsumerState<_CollectionWorkspace> {
  late final ScrollController _scroll;
  CollectionViewController get view =>
      ref.read(collectionViewProvider(widget.path).notifier);
  @override
  void initState() {
    super.initState();
    final saved = ref.read(collectionViewProvider(widget.path));
    _scroll = ScrollController(initialScrollOffset: saved.scrollOffset);
    _scroll.addListener(_saveScroll);
  }

  void _saveScroll() {
    view.update(scrollOffset: _scroll.offset);
  }

  @override
  void dispose() {
    _scroll.removeListener(_saveScroll);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(
          workspaceControllerProvider.select(
            (s) => (
              workspace: s.workspace,
              loading: s.loading,
              progress: s.progress,
              availabilityFailure: s.availabilityFailure,
            ),
          ),
        ),
        settings = ref.watch(appSettingsControllerProvider),
        l = context.l10n;
    final searchActive =
        (hasDesktopHost || ref.exists(bookSearchSessionProvider)) &&
        ref.watch(bookSearchSessionProvider.select((s) => s.active));
    final presentation = ref.watch(
      collectionViewProvider(
        widget.path,
      ).select((s) => (s.filter, s.selectedBook, s.sort, s.sidebarOverlayOpen)),
    );
    final filter = presentation.$1;
    void open(Book book) {
      view.update(selectedBook: book.id);
      openBook(context, ref, book);
    }

    final workspace = data.workspace;
    final empty = workspace?.books.isEmpty ?? true;
    final books = ref.watch(visibleCollectionBooksProvider(widget.path));
    final sort = presentation.$3;
    final grid = settings.data['grid'] == true;
    final narrow =
        MediaQuery.sizeOf(context).width <
        BusyBooksSizes.workspaceSidebarBreakpoint;
    final sidebarVisible =
        searchActive ||
        (narrow ? presentation.$4 : settings.workspaceSidebarOpen);
    final registry =
        BusyBooksCommandRegistryScope.maybeOf(context) ??
        BusyBooksCommandCatalog.metadata;

    return Scaffold(
      body: LinuxPageFrame(
        sidebarOverlay: narrow,
        sidebarAvailable: true,
        sidebarExpanded: sidebarVisible,
        sidebarTransitionGeneration: sidebarVisible ? 1 : 0,
        onSidebarDismiss: () => registry.execute(BusyBooksCommandIds.sidebar),
        sidebarHeader: const BusyBooksLinuxBrandHeader(),
        sidebarBody: BookSearchSidebarHost(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BusyBooksSidebarPanelHeader(
                title: l.collection,
                contextLine: workspace?.name,
              ),
              Expanded(
                child: BusyBooksSidebarNavigation(
                  footer: BusyBooksSidebarNavigationTile(
                    title: Text(l.settings),
                    leading: const Icon(BusyBooksGlyphs.settings),
                    onTap: () => openSettings(context, ref),
                  ),
                  children: [
                    if (hasDesktopHost)
                      for (final item in [
                        ('all', l.allBooks, BusyBooksGlyphs.previewView),
                        ('unread', l.unread, BusyBooksGlyphs.document),
                        ('reading', l.reading, BusyBooksGlyphs.history),
                        ('finished', l.finished, BusyBooksGlyphs.check),
                      ])
                        BusyBooksSidebarNavigationTile(
                          selected: filter == item.$1,
                          leading: Icon(item.$3),
                          title: Text(item.$2),
                          onTap: () => view.update(
                            filter: item.$1,
                            sidebarOverlayOpen: narrow ? false : null,
                          ),
                        ),
                    if ((!isIPad || !searchActive) &&
                        canOpenPublications &&
                        workspace?.editable == true)
                      BusyBooksSidebarNavigationTile(
                        title: Text(l.addExistingBooks),
                        leading: const Icon(BusyBooksGlyphs.add),
                        onTap: () => addExistingBooks(context, ref),
                      ),
                    BusyBooksSidebarNavigationTile(
                      title: Text(l.renameCollection),
                      leading: const Icon(BusyBooksGlyphs.edit),
                      onTap: () => renameCollection(context, ref),
                    ),
                    BusyBooksSidebarNavigationTile(
                      title: Text(l.deleteCollection),
                      leading: const Icon(BusyBooksGlyphs.delete),
                      onTap: () => deleteCollection(context, ref),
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
                key: const ValueKey('collection-sidebar-toggle'),
                expanded: sidebarVisible,
              ),
              BusyBooksHeaderIconButton(
                key: const ValueKey('collection-home'),
                tooltip: l.home,
                icon: BusyBooksGlyphs.home,
                onPressed: () async {
                  await (registry[BusyBooksCommandIds.welcome]?.execute != null
                      ? registry.execute(BusyBooksCommandIds.welcome)
                      : closeWorkspace(context, ref));
                },
              ),
              if ((!isIPad || !searchActive) &&
                  canOpenPublications &&
                  workspace?.editable == true)
                BusyBooksHeaderIconButton(
                  tooltip: l.addExistingBooks,
                  icon: BusyBooksGlyphs.add,
                  onPressed: data.loading
                      ? null
                      : () => addExistingBooks(context, ref),
                ),
            ],
          ),
          centerAllocation:
              BusyBooksLinuxHeaderCenterAllocation.fillBetweenControls,
          title: searchActive
              ? const BookSearchHeaderField()
              : BusyBooksLinuxHeaderTitle(workspace?.name ?? l.collection),
          trailing: BusyBooksLinuxHeaderControlGroup(
            children: [
              BusyBooksHeaderIconButton(
                tooltip: l.search,
                shortcut: registry[BusyBooksCommandIds.searchCollection]
                    ?.shortcut
                    ?.label,
                icon: BusyBooksGlyphs.search,
                selected: searchActive,
                onPressed: isIPad && !searchActive
                    ? () =>
                          registry.execute(BusyBooksCommandIds.searchCollection)
                    : () => ref
                          .read(bookSearchSessionProvider.notifier)
                          .toggle(
                            actions: bookSearchActions(context, registry),
                          ),
              ),
              if (hasDesktopHost)
                BusyBooksHeaderPopupMenuButton<String>(
                  tooltip: l.collectionActions,
                  icon: BusyBooksGlyphs.collectionActions,
                  itemBuilder: (_) => [
                    registry.menuItem(
                      context,
                      BusyBooksCommandIds.refreshWorkspace,
                      label: l.refresh,
                    ),
                    registry.menuItem(
                      context,
                      BusyBooksCommandIds.closeWorkspace,
                      label: l.closeCollection,
                    ),
                  ],
                  onSelected: (id) => registry.execute(id),
                ),
              const BusyBooksMainMenuButton(),
            ],
          ),
        ),
        body: Padding(
          padding: EdgeInsetsDirectional.only(start: 0),
          child: ColoredBox(
            color: BusyBooksSurfaceColors.of(context).view,
            child: Column(
              children: [
                if (hasDesktopHost)
                  Padding(
                    padding: const EdgeInsets.all(BusyBooksSpacing.lg),
                    child: Row(
                      children: [
                        BusyBooksPopupSelector<String>(
                          value: sort,
                          label: switch (sort) {
                            'title' => l.title,
                            'author' => l.author,
                            'series' => l.series,
                            'read' => l.recentlyRead,
                            _ => l.recentlyAdded,
                          },
                          tooltip: l.sort,
                          options: [
                            for (final item in [
                              ('title', l.title),
                              ('author', l.author),
                              ('series', l.series),
                              ('read', l.recentlyRead),
                              ('added', l.recentlyAdded),
                            ])
                              BusyBooksPopupSelectorOption(
                                value: item.$1,
                                label: item.$2,
                              ),
                          ],
                          onSelected: (v) => view.update(sort: v),
                        ),
                        BusyBooksHeaderIconButton(
                          tooltip: grid ? l.list : l.grid,
                          icon: grid
                              ? BusyBooksGlyphs.listView
                              : BusyBooksGlyphs.gridView,
                          onPressed: () => ref
                              .read(appSettingsControllerProvider.notifier)
                              .update({'grid': !grid}),
                        ),
                      ],
                    ),
                  ),
                if (data.availabilityFailure case final failure?)
                  BusyBooksBanner(
                    key: const ValueKey('availability-failure'),
                    title: recoveryMessage(
                      l,
                      l.availabilityFailed,
                      failure.kind,
                    ),
                    actionLabel: l.retry,
                    onAction: () => ref
                        .read(workspaceControllerProvider.notifier)
                        .retryAvailability(failure),
                  ),
                if (data.loading) ...[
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
                Expanded(
                  child: !canOpenPublications
                      ? Center(
                          child: SingleChildScrollView(
                            padding: BusyBooksInsets.sectionLabel,
                            child: Text(
                              empty ? l.emptyCollectionSummary : l.unsupported,
                            ),
                          ),
                        )
                      : books.isEmpty
                      ? Center(
                          child: Padding(
                            padding: BusyBooksInsets.sectionLabel,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  empty
                                      ? isIPad
                                            ? l.emptyCollectionSummary
                                            : l.emptyCollection
                                      : l.emptySearchCollection,
                                ),
                                if (empty && workspace?.editable == true) ...[
                                  const SizedBox(height: BusyBooksSpacing.lg),
                                  BusyBooksPushButton.standard(
                                    onPressed: () =>
                                        addExistingBooks(context, ref),
                                    child: Text(l.addExistingBooks),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        )
                      : CustomScrollView(
                          controller: _scroll,
                          slivers: [
                            if (grid)
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(
                                  24,
                                  0,
                                  24,
                                  24,
                                ),
                                sliver: SliverGrid.builder(
                                  gridDelegate:
                                      const SliverGridDelegateWithMaxCrossAxisExtent(
                                        maxCrossAxisExtent: 215,
                                        mainAxisExtent: 308,
                                        crossAxisSpacing: 20,
                                        mainAxisSpacing: 20,
                                      ),
                                  itemCount: books.length,
                                  itemBuilder: (c, i) => _BookCard(
                                    book: books[i],
                                    selected: presentation.$2 == books[i].id,
                                    onOpen: () => open(books[i]),
                                  ),
                                ),
                              )
                            else
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  0,
                                  20,
                                  20,
                                ),
                                sliver: SliverList.builder(
                                  itemCount: books.length,
                                  itemBuilder: (c, i) => BookRow(
                                    book: books[i],
                                    selected: presentation.$2 == books[i].id,
                                    onOpen: () => open(books[i]),
                                  ),
                                ),
                              ),
                          ],
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 6,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      '${books.length} ${l.countBooks}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class BookCover extends StatefulWidget {
  const BookCover({
    super.key,
    required this.book,
    this.width = 100,
    this.height = 150,
  });
  final Book book;
  final double width, height;
  @override
  State<BookCover> createState() => _BookCoverState();
}

class _BookCoverState extends State<BookCover> {
  Uint8List? _bytes;
  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(BookCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.book.cover != widget.book.cover) _decode();
  }

  void _decode() {
    final cover = widget.book.cover;
    try {
      _bytes = cover == null
          ? null
          : base64Decode(cover.substring(cover.lastIndexOf(',') + 1));
    } on FormatException {
      _bytes = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final BookCover(:book, :width, :height) = widget;
    final cover = book.cover, bytes = _bytes;
    Widget image;
    try {
      image = cover == null || bytes == null
          ? const Icon(BusyBooksGlyphs.previewView, size: 48)
          : cover.startsWith('data:image/svg+xml')
          ? SvgPicture.memory(bytes, fit: BoxFit.contain)
          : Image.memory(
              bytes,
              fit: BoxFit.contain,
              cacheWidth: (width * MediaQuery.devicePixelRatioOf(context))
                  .round(),
              errorBuilder: (_, _, _) =>
                  const Icon(BusyBooksGlyphs.previewView, size: 48),
            );
    } catch (_) {
      image = const Icon(BusyBooksGlyphs.previewView, size: 48);
    }
    return Semantics(
      image: true,
      label: book.title,
      child: SizedBox(
        width: width,
        height: height,
        child: ColoredBox(
          color: BusyBooksSurfaceColors.of(context).panel,
          child: image,
        ),
      ),
    );
  }
}

class _BookCard extends ConsumerWidget {
  const _BookCard({
    required this.book,
    required this.onOpen,
    this.selected = false,
  });
  final Book book;
  final VoidCallback onOpen;
  final bool selected;
  @override
  Widget build(BuildContext context, WidgetRef ref) => Semantics(
    selected: selected,
    child: BusyBooksGroupedSurface(
      focused: selected,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: BusyBooksPushButton.standard(
              onPressed: onOpen,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    Expanded(
                      child: BookCover(book: book, width: 145, height: 195),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      book.author.isEmpty
                          ? context.l10n.unknownAuthor
                          : book.author,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    book.available || isIPad
                        ? '${book.format.toUpperCase()} · ${(book.progress * 100).round()}%'
                        : book.source.status == BookAvailability.unverified
                        ? context.l10n.checkingBook
                        : context.l10n.fileUnavailable,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                _BookMenu(book: book),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class BookRow extends StatelessWidget {
  const BookRow({
    super.key,
    required this.book,
    required this.onOpen,
    this.selected = false,
  });
  final Book book;
  final VoidCallback onOpen;
  final bool selected;
  @override
  Widget build(BuildContext context) => BusyBooksSidebarRecordRow<void>(
    selected: selected,
    icon: BusyBooksGlyphs.previewView,
    onTap: onOpen,
    content: Row(
      children: [
        BookCover(book: book, width: 42, height: 60),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(book.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(
                [
                  if (!isIPad && !book.available)
                    book.source.status == BookAvailability.unverified
                        ? context.l10n.checkingBook
                        : context.l10n.fileUnavailable,
                  book.author,
                  if (book.series.isNotEmpty)
                    '${book.series} ${book.seriesOrder}',
                  book.format.toUpperCase(),
                  '${(book.progress * 100).round()}%',
                ].where((x) => x.isNotEmpty).join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ],
    ),
    trailing: _BookMenu(book: book),
  );
}

class _BookMenu extends ConsumerWidget {
  const _BookMenu({required this.book});
  final Book book;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final (known, collectionId) = ref.watch(
      workspaceControllerProvider.select(
        (s) => (s.bookById(book.id) != null, s.collectionId),
      ),
    );
    return BusyBooksHeaderPopupMenuButton<String>(
      tooltip: l.moreActions,
      icon: BusyBooksGlyphs.menuVertical,
      itemBuilder: (_) => [
        if (known && isIPad) ...[
          BusyBooksPopupMenuItem(value: 'locate', label: l.locateBook),
          BusyBooksPopupMenuItem(value: 'markdown', label: l.exportAnnotations),
        ],
        if (known && hasDesktopHost) ...[
          BusyBooksPopupMenuItem(value: 'annotations', label: l.annotations),
          BusyBooksPopupMenuItem(value: 'move', label: l.moveBook),
          BusyBooksPopupMenuItem(value: 'properties', label: l.properties),
          BusyBooksPopupMenuItem(value: 'original', label: l.exportOriginal),
          BusyBooksPopupMenuItem(value: 'markdown', label: l.exportAnnotations),
          BusyBooksPopupMenuItem(value: 'locate', label: l.locateBook),
          for (final item in [
            ('unread', l.unread),
            ('reading', l.reading),
            ('finished', l.finished),
          ])
            BusyBooksPopupMenuItem(
              value: item.$1,
              label: item.$2,
              checked: book.reading.status.name == item.$1,
              trailingCheck: true,
            ),
        ],
        if (collectionId != null)
          BusyBooksPopupMenuItem(
            value: 'remove',
            label: l.removeReference,
            icon: BusyBooksGlyphs.delete,
          ),
      ],
      onSelected: (value) async {
        try {
          switch (value) {
            case 'annotations':
              await showAnnotations(context, ref, book.id);
            case 'move':
              await moveBook(context, ref, book);
            case 'properties':
              await bookProperties(context, ref, book);
            case 'original':
              await exportBook(context, ref, book, original: true);
            case 'markdown':
              await exportBook(context, ref, book);
            case 'locate':
              await locateBook(context, ref, book.id, entry: book);
            case 'unread':
            case 'reading':
            case 'finished':
              await ref
                  .read(workspaceControllerProvider.notifier)
                  .setReadingStatus(
                    book.id,
                    ReadingStatus.values.byName(value),
                  );
            case 'remove':
              if (collectionId == null) return;
              if (await confirm(
                    context,
                    l.removeReference,
                    l.removeReferenceHelp,
                    acceptLabel: l.removeReference,
                  ) &&
                  context.mounted) {
                await ref
                    .read(workspaceControllerProvider.notifier)
                    .removeBook(book, collectionId: collectionId);
              }
          }
        } catch (error) {
          if (context.mounted) await showError(context, error);
        }
      },
    );
  }
}
