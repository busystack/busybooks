import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../annotations/application/annotation_drafts.dart';
import '../../annotations/domain/annotation_filter.dart';
import '../../annotations/domain/annotation_order.dart';
import '../../app/app_settings.dart';
import '../../reading/application/passage_navigation.dart'
    show AnnotationOpenRequest;
import '../../reading/domain/publication_outline.dart';
import '../../workspace/workspace_controller.dart';
import '../domain/book_sidebar_panel.dart';
import 'book_session_lifetime.dart';

export '../domain/book_sidebar_panel.dart';

/// Book-owned navigation state. Renderer metadata is a retained snapshot, not
/// an authority for stored marks, filters, expansion, selection or visibility.
class BookSidebarState {
  const BookSidebarState({
    this.panel = BookSidebarPanel.outline,
    this.open = false,
    this.temporaryOpen = false,
    this.expanded = const {},
    this.knownBranches = const {},
    this.scroll = const {},
    this.focusedOutline,
    this.selectedAnnotation,
    this.annotationRecovery,
    this.filter = AnnotationTypeFilter.all,
    this.sort = AnnotationSort.bookOrder,
    this.withNotes = false,
    this.reveal = 0,
    this.revealed = const {},
    this.outline = const PublicationOutline.empty(),
    this.outlineStatus = 'unavailable',
    this.pages = 0,
    this.labels = const [],
  });
  final BookSidebarPanel panel;
  final bool open, temporaryOpen, withNotes;
  bool visible(bool compact) => compact ? temporaryOpen : open;
  final Set<String> expanded, knownBranches;
  final Map<String, double> scroll;
  final String? focusedOutline, selectedAnnotation;
  final AnnotationOpenRequest? annotationRecovery;
  final AnnotationTypeFilter filter;
  final AnnotationSort sort;
  final int reveal;
  final Map<String, int> revealed;
  final PublicationOutline outline;
  final String outlineStatus;
  final int pages;
  final List<String> labels;
  BookSidebarState copy({
    BookSidebarPanel? panel,
    bool? open,
    bool? temporaryOpen,
    Set<String>? expanded,
    Set<String>? knownBranches,
    Map<String, double>? scroll,
    String? focusedOutline,
    String? selectedAnnotation,
    AnnotationOpenRequest? annotationRecovery,
    bool clearRecovery = false,
    AnnotationTypeFilter? filter,
    AnnotationSort? sort,
    bool clearAnnotation = false,
    bool? withNotes,
    int? reveal,
    Map<String, int>? revealed,
    PublicationOutline? outline,
    String? outlineStatus,
    int? pages,
    List<String>? labels,
  }) => BookSidebarState(
    panel: panel ?? this.panel,
    open: open ?? this.open,
    temporaryOpen: temporaryOpen ?? this.temporaryOpen,
    expanded: expanded ?? this.expanded,
    knownBranches: knownBranches ?? this.knownBranches,
    scroll: scroll ?? this.scroll,
    focusedOutline: focusedOutline ?? this.focusedOutline,
    selectedAnnotation: clearAnnotation
        ? null
        : selectedAnnotation ?? this.selectedAnnotation,
    annotationRecovery: clearRecovery
        ? null
        : annotationRecovery ?? this.annotationRecovery,
    filter: filter ?? this.filter,
    sort: sort ?? this.sort,
    withNotes: withNotes ?? this.withNotes,
    reveal: reveal ?? this.reveal,
    revealed: revealed ?? this.revealed,
    outline: outline ?? this.outline,
    outlineStatus: outlineStatus ?? this.outlineStatus,
    pages: pages ?? this.pages,
    labels: labels ?? this.labels,
  );
}

abstract interface class SidebarReader {
  String? get stateBookId;
  bool get interactive;
  Future<bool> prepareChromeChange();
  void requestThumbnailWindow(Iterable<int> pages);
}

class BookSidebarController extends Notifier<BookSidebarState> {
  BookSidebarController(
    this.bookId, {
    required SidebarReader Function(Ref) reader,
  }) : _reader = reader;
  final SidebarReader Function(Ref) _reader;
  final String bookId;
  @override
  BookSidebarState build() {
    retainActiveBookSession(ref, bookId);
    final settings = ref.read(appSettingsControllerProvider).data;
    final panel = BookSidebarPanel.fromPreference(settings['readerPanel']);
    final book = ref.read(workspaceControllerProvider).bookById(bookId);
    final records = book?.details.outline;
    final outline = records == null
        ? const PublicationOutline.empty()
        : PublicationOutline.fromRecords(records, pdf: book?.format == 'pdf');
    final branches = outline.ordered
        .where((n) => n.children.isNotEmpty)
        .map((n) => n.id)
        .toSet();
    ref.listen(workspaceControllerProvider.select((s) => s.bookById(bookId)), (
      _,
      book,
    ) {
      if (state.outlineStatus == 'unavailable' &&
          book?.details.outline != null) {
        publication(
          outline: PublicationOutline.fromRecords(
            book!.details.outline!,
            pdf: book.format == 'pdf',
          ),
          status: 'ready',
          pages: book.details.pages,
          labels: book.details.pageLabels,
        );
      }
    });
    ref.listen(
      workspaceControllerProvider.select((s) => s.annotations),
      (_, _) => _reconcileAnnotation(),
    );
    ref.listen(
      annotationDraftsProvider.select((s) => (s.drafts, s.sources)),
      (_, _) => _reconcileAnnotation(),
    );
    return BookSidebarState(
      panel: panel,
      open: settings['readerSidebar'] == true,
      outline: outline,
      outlineStatus: records == null ? 'unavailable' : 'ready',
      expanded: branches,
      knownBranches: branches,
      pages: book?.details.pages ?? 0,
      labels: book?.details.pageLabels ?? const [],
    );
  }

  bool available(BookSidebarPanel panel) {
    final workspace = ref.read(workspaceControllerProvider);
    return panel.available(
      pageBased: workspace.bookById(bookId)?.pageBased == true,
      collection: workspace.workspace?.editable == true,
    );
  }

  Future<void> selectPanel(
    BookSidebarPanel panel, {
    bool temporary = false,
  }) async {
    if (!available(panel)) return;
    final reader = _reader(ref);
    if (reader.stateBookId == bookId &&
        reader.interactive &&
        !await reader.prepareChromeChange()) {
      return;
    }
    if (!ref.mounted) return;
    state = state.copy(
      panel: panel,
      open: temporary ? null : true,
      temporaryOpen: temporary,
    );
    if (panel != BookSidebarPanel.thumbnails) {
      reader.requestThumbnailWindow(const []);
    }
    await _persist();
  }

  Future<void> toggleOpen() => setOpen(!state.open);

  Future<void> setOpen(
    bool open, {
    bool Function()? isCurrent,
    bool temporary = false,
  }) async {
    final reader = _reader(ref);
    if (reader.stateBookId == bookId && !await reader.prepareChromeChange()) {
      return;
    }
    if (!ref.mounted || isCurrent?.call() == false) return;
    state = temporary
        ? state.copy(temporaryOpen: open)
        : state.copy(open: open, temporaryOpen: false);
    if (!open) reader.requestThumbnailWindow(const []);
    if (!temporary) await _persist();
  }

  Future<void> _persist() async {
    try {
      await ref.read(appSettingsControllerProvider.notifier).update({
        'readerSidebar': state.open,
        'readerPanel': state.panel.name,
      });
    } catch (error) {
      debugPrint('Book sidebar preferences could not be saved: $error');
    }
  }

  void publication({
    required PublicationOutline outline,
    required String status,
    required int pages,
    required List<String> labels,
  }) {
    final structureChanged = !identical(state.outline.indices, outline.indices);
    state = state.copy(
      outline: outline,
      outlineStatus: status,
      pages: pages,
      labels: labels,
    );
    if (structureChanged) reconcile(outline);
  }

  void reconcile(PublicationOutline outline) {
    final branches = outline.ordered
        .where((n) => n.children.isNotEmpty)
        .map((n) => n.id)
        .toSet();
    // BusyMark initially expands branches. Later metadata never reopens a branch
    // that the user has collapsed, including an initially unresolved destination.
    final added = branches.difference(state.knownBranches);
    if (added.isEmpty) return;
    state = state.copy(
      expanded: {...state.expanded, ...added},
      knownBranches: {...state.knownBranches, ...branches},
    );
  }

  void toggle(String id) {
    final next = {...state.expanded};
    if (!next.remove(id)) next.add(id);
    state = state.copy(expanded: next, focusedOutline: id);
  }

  void focus(String id) => state = state.copy(focusedOutline: id);
  void reveal() => state = state.copy(reveal: state.reveal + 1);
  void acknowledgeReveal(String panel, int revision) =>
      state = state.copy(revealed: {...state.revealed, panel: revision});
  void scrolled(String panel, double offset) {
    if (offset.isFinite && offset >= 0) {
      state = state.copy(scroll: {...state.scroll, panel: offset});
    }
  }

  void sortAnnotations(AnnotationSort sort) => state = state.copy(sort: sort);

  void filter({AnnotationTypeFilter? type, bool? withNotes}) {
    state = state.copy(filter: type, withNotes: withNotes);
    _reconcileAnnotation();
  }

  void _reconcileAnnotation() {
    final id = state.selectedAnnotation;
    if (id == null) return;
    final notes = ref.read(annotationDraftsProvider);
    final annotation = notes.findAnnotation(
      bookId,
      id,
      ref.read(workspaceControllerProvider).annotations,
    );
    if (annotation == null ||
        !state.filter.includes(annotation) ||
        state.withNotes && notes.effectiveNote(annotation).trim().isEmpty) {
      state = state.copy(clearAnnotation: true);
    }
  }

  void selectAnnotation(String id) =>
      state = state.copy(selectedAnnotation: id);

  void recoverAnnotation(AnnotationOpenRequest request) {
    final annotation = request.annotation;
    if ((!state.open && !state.temporaryOpen) ||
        state.panel != BookSidebarPanel.annotations) {
      return;
    }
    final notes = ref.read(annotationDraftsProvider);
    state = state.copy(
      selectedAnnotation: annotation.id,
      filter: state.filter.includes(annotation)
          ? state.filter
          : AnnotationTypeFilter.all,
      withNotes:
          state.withNotes && notes.effectiveNote(annotation).trim().isNotEmpty,
      annotationRecovery: request,
    );
  }

  void finishAnnotationRecovery(AnnotationOpenRequest request) {
    if (identical(state.annotationRecovery, request)) {
      state = state.copy(clearRecovery: true);
    }
  }
}
