import 'package:yaru/yaru.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/busybooks_design.dart';
import '../../app/busybooks_glyphs.dart';
import '../../app/product_actions.dart';
import '../../platform/app_platform.dart';
import '../../app/busybooks_search_field.dart';
import '../../app/command_registry.dart';
import '../../app/linux/linux_page_frame.dart';
import '../../app/localization.dart';
import '../../app/failure_messages.dart';
import '../../reading/application/reader_controller.dart';
import '../../reading/presentation/reader_screen.dart';
import '../../reading/presentation/reader_sidebar.dart';
import '../../search/book_search_session.dart';
import '../../search/book_search_widgets.dart';
import '../../workspace/workspace_controller.dart';
import '../application/book_sidebar_controller.dart';
import 'book_header.dart';

/// The same book element retains the reader while its sidebar changes.
class BookWorkspaceScreen extends ConsumerStatefulWidget {
  const BookWorkspaceScreen({
    super.key,
    required this.id,
    this.showAnnotations = false,
  });
  final String id;
  final bool showAnnotations;
  @override
  ConsumerState<BookWorkspaceScreen> createState() =>
      _BookWorkspaceScreenState();
}

class _BookWorkspaceScreenState extends ConsumerState<BookWorkspaceScreen> {
  Object? _error;
  bool _loading = true;
  int _loadRevision = 0;
  bool? _readerVisible;
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) unawaited(_load());
    });
  }

  @override
  void didUpdateWidget(covariant BookWorkspaceScreen old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) {
      unawaited(
        ref.read(readerControllerProvider.notifier).setWorkspaceVisible(false),
      );
      _readerVisible = null;
      _loading = true;
      Future.microtask(() {
        if (mounted) unawaited(_load());
      });
    }
    if (old.id == widget.id && !old.showAnnotations && widget.showAnnotations) {
      Future.microtask(_openRequestedSidebar);
    }
  }

  Future<void> _openRequestedSidebar() async {
    if (!mounted || !widget.showAnnotations) return;
    await ref
        .read(bookSidebarProvider(widget.id).notifier)
        .selectPanel(BookSidebarPanel.annotations);
  }

  Future<void> _load() async {
    final revision = ++_loadRevision, id = widget.id;
    _loading = true;
    _error = null;
    try {
      final workspace = ref.read(workspaceControllerProvider.notifier);
      if (ref.read(workspaceControllerProvider).openedBook?.id != id) {
        await workspace.loadBook(
          id,
          activate: true,
          isCurrent: () =>
              mounted && revision == _loadRevision && widget.id == id,
        );
      }
      if (!mounted || revision != _loadRevision) return;
      await _openRequestedSidebar();
    } catch (error) {
      if (mounted && revision == _loadRevision) _error = error;
    }
    if (mounted && revision == _loadRevision) setState(() => _loading = false);
  }

  static const _loadingIndicator = Center(
    child: YaruCircularProgressIndicator(),
  );

  Widget _ipadWorkspace(BuildContext context) {
    final workspace = ref.watch(workspaceControllerProvider);
    final book = workspace.bookById(widget.id);
    final l = context.l10n;
    final state = ref.watch(readerControllerProvider);
    final reader = ref.read(readerControllerProvider.notifier);
    final active = state.bookId == widget.id && reader.interactive;
    final position = state.location;
    final percent =
        (((position['progress'] as num?) ?? book?.progress ?? 0) * 100).round();
    final reference = switch (position['anchor']) {
      {'page': final int page} when book?.format == 'pdf' =>
        '${l.page} ${page + 1}',
      _ => position['reference'] as String? ?? '',
    };
    final label = [
      if (reference.isNotEmpty) reference,
      if (!reference.endsWith('%')) '$percent%',
    ].join(' · ');
    return Scaffold(
      body: Column(
        children: [
          Row(
            children: [
              BusyBooksHeaderIconButton(
                key: const ValueKey('book-home'),
                tooltip: l.home,
                icon: BusyBooksGlyphs.home,
                onPressed: () => closeWorkspace(context, ref),
              ),
              if (workspace.collectionId != null)
                BusyBooksHeaderIconButton(
                  tooltip: l.backToCollection,
                  icon: BusyBooksGlyphs.folder,
                  onPressed: () => returnToWorkspace(context, ref),
                ),
              Expanded(
                child: Text(
                  book?.title ?? l.reader,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              BusyBooksHeaderIconButton(
                tooltip: l.openBook,
                icon: BusyBooksGlyphs.documentOpen,
                onPressed: workspace.loading
                    ? null
                    : () => openPaths(context, ref),
              ),
              BusyBooksHeaderPopupMenuButton<String>(
                tooltip: l.moreActions,
                icon: BusyBooksGlyphs.menuVertical,
                itemBuilder: (_) => [
                  BusyBooksPopupMenuItem(value: 'locate', label: l.locateBook),
                ],
                onSelected: (_) =>
                    locateBook(context, ref, widget.id, entry: book),
              ),
            ],
          ),
          const Divider(height: 1),
          if (workspace.loading)
            BusyBooksBanner(
              title: l.loadingBook,
              actionLabel: l.cancel,
              onAction: () =>
                  ref.read(workspaceControllerProvider.notifier).cancel(),
            ),
          Expanded(
            child: _loading
                ? _loadingIndicator
                : _error != null
                ? Center(
                    child: BusyBooksBanner(
                      title: failureMessage(l, _error!),
                      actionLabel: l.retry,
                      onAction: () => setState(() => unawaited(_load())),
                    ),
                  )
                : ReadingContent(
                    key: ValueKey('reading-${widget.id}'),
                    id: widget.id,
                    active: true,
                    visible: true,
                    focusOnOpen: false,
                  ),
          ),
          const Divider(height: 1),
          Row(
            children: [
              BusyBooksHeaderIconButton(
                key: const ValueKey('reader-previous'),
                tooltip: l.previousPage,
                icon: BusyBooksGlyphs.headerBackFor(Directionality.of(context)),
                onPressed: active && state.canPrevious
                    ? () => runAppAction(context, () => reader.send('previous'))
                    : null,
              ),
              Expanded(
                child: Text(
                  active ? label : '',
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              BusyBooksHeaderIconButton(
                key: const ValueKey('reader-next'),
                tooltip: l.nextPage,
                icon: BusyBooksGlyphs.forwardFor(Directionality.of(context)),
                onPressed: active && state.canNext
                    ? () => runAppAction(context, () => reader.send('next'))
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _setReaderVisible(bool visible) {
    if (_readerVisible == visible) return;
    _readerVisible = visible;
    if (visible) return; // Measured bounds own every positive native reveal.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _readerVisible != false) return;
      await ref
          .read(readerControllerProvider.notifier)
          .setWorkspaceVisible(false);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (isIPad) return _ipadWorkspace(context);
    final sidebar = ref.watch(bookSidebarProvider(widget.id)),
        search = ref.watch(bookSearchSessionProvider),
        l = context.l10n;
    final narrow =
        MediaQuery.sizeOf(context).width <
        BusyBooksSizes.workspaceSidebarBreakpoint;
    final open = search.active || sidebar.open;
    final viewColor = BusyBooksSurfaceColors.of(context).view;
    final nativeReaderBehindFlutter =
        Theme.of(context).platform == TargetPlatform.linux;
    Widget content;
    if (_loading) {
      _setReaderVisible(false);
      content = _loadingIndicator;
    } else if (_error != null) {
      _setReaderVisible(false);
      content = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BusyBooksStatusBox(
              message: failureMessage(l, _error!),
              kind: BusyBooksStatusKind.error,
            ),
            BusyBooksPushButton.standard(
              onPressed: () => setState(() => unawaited(_load())),
              child: Text(l.retry),
            ),
          ],
        ),
      );
    } else {
      final visible = !(narrow && open);
      _setReaderVisible(visible);
      content = ReadingContent(
        key: ValueKey('reading-${widget.id}'),
        id: widget.id,
        active: true,
        visible: visible,
      );
    }
    return Scaffold(
      backgroundColor: nativeReaderBehindFlutter ? Colors.transparent : null,
      body: Focus(
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape &&
              !busyBooksTextInputComposing() &&
              ref.read(bookSearchSessionProvider).active) {
            ref.read(bookSearchSessionProvider.notifier).close();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: LinuxPageFrame(
          sidebarOverlay: narrow,
          sidebarAvailable: true,
          sidebarExpanded: open,
          sidebarTransitionGeneration: open ? 1 : 0,
          onSidebarDismiss: () =>
              BusyBooksCommandRegistryScope.read(context)
                  ?.execute(BusyBooksCommandIds.sidebar),
          sidebarHeader: const BusyBooksLinuxBrandHeader(),
          sidebarBody: BookSearchSidebarHost(
            child: Column(
              children: [
                ReadingSidebarHeader(bookId: widget.id),
                Expanded(child: ReadingSidebarBody(bookId: widget.id)),
              ],
            ),
          ),
          header: BookHeader(bookId: widget.id),
          body: ColoredBox(
            color: nativeReaderBehindFlutter && !_loading && _error == null
                ? Colors.transparent
                : viewColor,
            child: content,
          ),
        ),
      ),
    );
  }
}
