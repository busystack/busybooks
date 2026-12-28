import 'dart:ui' as ui;

import '../../core/typography.dart';
import '../../core/operation_failure.dart';
import '../../library/domain/immutable_json.dart';
import '../domain/page_preview.dart';
import '../domain/publication_outline.dart';
import 'publication_search.dart';
import 'thumbnail_window.dart';

enum ReaderOperation {
  open,
  position,
  appearance,
  defaults,
  reconcile,
  delivery,
  viewport,
  controls,
  update;

  bool get retryable => this != controls && this != update;
}

/// Snapshot of the rejected edit, independent of the renderer's rollback.
final class AppearanceChange {
  AppearanceChange(Map<String, dynamic> value, {required this.reset})
    : value = immutableJson(value);
  final Map<String, dynamic> value;
  final bool reset;
}

final class ReaderFailure {
  const ReaderFailure(
    this.operation,
    this.kind,
    this.session, {
    this.change,
    this.destination,
  }) : assert((operation == ReaderOperation.open) == (destination != null));
  final ReaderOperation operation;
  final FailureKind kind;
  final String session;
  final AppearanceChange? change;
  // A restored route can already name a different book from the renderer.
  final String? destination;
}

/// Primary-window controls retain the reader session and presentation owner.
final class ReaderPanel {
  ReaderPanel({
    required this.bookId,
    required this.session,
    required this.presentation,
    this.term = '',
    Map<String, dynamic> lookup = const {'status': 'loading'},
  }) : lookup = immutableJson(lookup);
  final String bookId, session, term;
  final int presentation;
  final Map<String, dynamic> lookup;
}

/// Renderer capabilities can differ for page turns and continuous speech.
final class ReaderNavigation {
  const ReaderNavigation({
    this.back = false,
    this.forward = false,
    this.next = false,
    this.previous = false,
    bool? speechNext,
  }) : speechNext = speechNext ?? next;

  factory ReaderNavigation.fromEvent(Map<String, dynamic> event) =>
      ReaderNavigation(
        back: event['back'] == true,
        forward: event['forward'] == true,
        next: event['next'] == true,
        previous: event['previous'] == true,
        speechNext: event['speechNext'] as bool?,
      );

  final bool back, forward, next, previous, speechNext;
}

final class ReaderState {
  const ReaderState({
    String? bookId,
    bool ready = false,
    bool surfaceVisible = false,
    String? error,
    FailureKind? errorKind,
    String phase = 'idle',
    ReaderNavigation navigation = const ReaderNavigation(),
  }) : this._(
         bookId: bookId,
         ready: ready,
         surfaceVisible: surfaceVisible,
         error: error,
         errorKind: errorKind,
         phase: phase,
         navigation: navigation,
       );

  const ReaderState._({
    this.bookId,
    this.ready = false,
    this.surfaceVisible = false,
    this.modalFrame,
    this.error,
    this.failures = const {},
    this.panel,
    this.errorKind,
    this.phase = 'idle',
    this.selection,
    this.location = const {},
    this.navigation = const ReaderNavigation(),
    this.toc = const [],
    this.outline = const PublicationOutline.empty(),
    this.outlineStatus = 'loading',
    this.search = const PublicationSearchState(),
    this.fixed = false,
    this.regionAvailable = false,
    this.bookmarkPending = false,
    this.typography = TypographyCapabilities.none,
    this.pages = 0,
    this.labels = const [],
    this.previews = const ThumbnailState(),
  });
  final String? bookId, error;
  final FailureKind? errorKind;
  final Map<ReaderOperation, ReaderFailure> failures;
  Iterable<ReaderFailure> failuresFor(String id) =>
      failures.values.where((failure) => (failure.destination ?? bookId) == id);
  final ReaderPanel? panel;
  final ui.Image? modalFrame;
  final String phase;
  final bool ready, fixed, surfaceVisible, regionAvailable;
  final TypographyCapabilities typography;
  final bool bookmarkPending;
  bool get canBookmark {
    final anchor = location['anchor'];
    if (!ready || error != null || bookmarkPending || anchor is! Map) {
      return false;
    }
    return anchor['page'] is int && anchor['page'] >= 0 ||
        anchor['cfi'] is String &&
            (anchor['cfi'] as String).startsWith('epubcfi(');
  }

  final int pages;
  final Map<String, dynamic>? selection;
  final Map<String, dynamic> location;
  final ReaderNavigation navigation;
  bool get canBack => ready && navigation.back;
  bool get canForward => ready && navigation.forward;
  bool get canNext => ready && navigation.next;
  bool get canSpeakNext => ready && navigation.speechNext;
  bool get canPrevious => ready && navigation.previous;
  final List<Map<String, dynamic>> toc;
  final PublicationSearchState search;
  String get query => search.query;
  String get searchStatus => search.phase.name;
  bool get searching => search.searching;
  double get searchProgress => search.progress;
  int get currentMatch => search.current;
  int get searchTotal => search.total;
  int get searchOffset => search.offset;
  int get searchLimit => search.limit;
  List<Map<String, dynamic>> get matches => search.matches;
  final List<String> labels;
  final ThumbnailState previews;
  Map<int, PagePreview> get thumbnails => previews.images;
  Map<int, String> get thumbnailErrors => previews.errors;
  Set<int> get thumbnailPending => previews.pending;
  final PublicationOutline outline;
  final String outlineStatus;
  ReaderState copy({
    String? bookId,
    bool? ready,
    bool? surfaceVisible,
    ui.Image? modalFrame,
    bool clearModalFrame = false,
    String? error,
    Map<ReaderOperation, ReaderFailure>? failures,
    FailureKind? errorKind,
    String? phase,
    ReaderPanel? panel,
    bool clearPanel = false,
    Map<String, dynamic>? selection,
    bool clearSelection = false,
    Map<String, dynamic>? location,
    ReaderNavigation? navigation,
    List<Map<String, dynamic>>? toc,
    PublicationSearchState? search,
    bool? fixed,
    bool? regionAvailable,
    bool? bookmarkPending,
    TypographyCapabilities? typography,
    int? pages,
    List<String>? labels,
    ThumbnailState? previews,
    PublicationOutline? outline,
    String? outlineStatus,
  }) => ReaderState._(
    bookId: bookId ?? this.bookId,
    ready: ready ?? this.ready,
    surfaceVisible: surfaceVisible ?? this.surfaceVisible,
    modalFrame: clearModalFrame ? null : modalFrame ?? this.modalFrame,
    error: error ?? this.error,
    failures: failures == null ? this.failures : Map.unmodifiable(failures),
    panel: clearPanel ? null : panel ?? this.panel,
    errorKind: errorKind ?? this.errorKind,
    phase: phase ?? this.phase,
    selection: clearSelection
        ? null
        : selection == null
        ? this.selection
        : immutableJson(selection),
    location: location == null ? this.location : immutableJson(location),
    navigation: navigation ?? this.navigation,
    toc: toc == null || identical(toc, this.toc)
        ? this.toc
        : immutableRecords(toc),
    search: search ?? this.search,
    fixed: fixed ?? this.fixed,
    regionAvailable: regionAvailable ?? this.regionAvailable,
    bookmarkPending: bookmarkPending ?? this.bookmarkPending,
    typography: typography ?? this.typography,
    pages: pages ?? this.pages,
    labels: labels == null || identical(labels, this.labels)
        ? this.labels
        : List.unmodifiable(labels),
    previews: previews ?? this.previews,
    outline: outline ?? this.outline,
    outlineStatus: outlineStatus ?? this.outlineStatus,
  );
}
