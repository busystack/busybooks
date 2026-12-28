import 'dart:async';

import '../domain/page_preview.dart';

final class ThumbnailState {
  const ThumbnailState({
    this.images = const {},
    this.errors = const {},
    this.pending = const {},
  });
  final Map<int, PagePreview> images;
  final Map<int, String> errors;
  final Set<int> pending;

  ThumbnailState copy({
    Map<int, PagePreview>? images,
    Map<int, String>? errors,
    Set<int>? pending,
  }) => ThumbnailState(
    images: images == null ? this.images : Map.unmodifiable(images),
    errors: errors == null ? this.errors : Map.unmodifiable(errors),
    pending: pending == null ? this.pending : Set.unmodifiable(pending),
  );
}

/// Requests only the visible pages and keeps a bounded cache around them.
final class ThumbnailWindow {
  ThumbnailWindow({
    required this.send,
    required this.read,
    required this.publish,
    required this.failure,
  });
  final Future<void> Function(String, Map<String, dynamic>) send;
  final ThumbnailState Function() read;
  final void Function(ThumbnailState) publish;
  final String Function() failure;
  int _revision = 0;
  Set<int> _window = {};

  void reset() {
    ++_revision;
    _window = {};
  }

  void request(
    Iterable<int> pages, {
    required int count,
    required bool enabled,
    required bool interactive,
  }) {
    final next = pages
        .where((page) => page >= 0 && page < count)
        .take(12)
        .toSet();
    if ((!enabled || !interactive) && next.isNotEmpty) return;
    if (next.length == _window.length && next.containsAll(_window)) return;
    _window = next;
    final revision = ++_revision;
    final state = read();
    final needed = next
        .where(
          (p) => !state.images.containsKey(p) && !state.errors.containsKey(p),
        )
        .toSet();
    publish(state.copy(pending: needed));
    if (!enabled) return;
    _request('thumbnailWindow', {'pages': needed.toList()}, needed, revision);
  }

  void retry(int page) {
    final state = read();
    if (!_window.contains(page) || state.pending.contains(page)) return;
    publish(
      state.copy(
        images: {...state.images}..remove(page),
        errors: {...state.errors}..remove(page),
        pending: {...state.pending, page},
      ),
    );
    _request('thumbnail', {'page': page}, {page}, _revision);
  }

  void _request(
    String action,
    Map<String, dynamic> args,
    Set<int> pages,
    int revision,
  ) {
    unawaited(
      send(action, {...args, 'request': revision}).catchError((Object error) {
        if (revision == _revision) _failed(pages);
      }),
    );
  }

  void _failed(Set<int> pages) {
    final state = read();
    publish(
      state.copy(
        errors: {...state.errors, for (final p in pages) p: failure()},
        pending: {...state.pending}..removeAll(pages),
      ),
    );
  }

  bool accept(Map<String, dynamic> event) {
    final page = event['page'];
    if (page is! int ||
        event['request'] != _revision ||
        !_window.contains(page)) {
      return false;
    }
    final preview = event['type'] == 'thumbnail'
        ? PagePreview.fromEvent(event)
        : null;
    if (preview == null) {
      _failed({page});
      return event['type'] == 'thumbnailError';
    }
    final state = read();
    final images = {...state.images, page: preview};
    while (images.length > 32 ||
        images.values.fold<int>(0, (n, p) => n + p.data.length) >
            8 * 1024 * 1024) {
      final victim = images.keys.firstWhere(
        (p) => !_window.contains(p),
        orElse: () => images.keys.first,
      );
      images.remove(victim);
    }
    publish(
      state.copy(images: images, pending: {...state.pending}..remove(page)),
    );
    return true;
  }
}
